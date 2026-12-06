# frozen_string_literal: true

require "socket"

# The offline default and the skip-not-fail probe of the :llama_server tier. They are
# untagged on purpose: a spec tagged :llama_server is excluded by default and would
# prove nothing about the default posture.
RSpec.describe "the :llama_server tag's offline default" do
  # One ephemeral loopback port answering every request with `status`; the real
  # 8099 is never touched, whatever is or is not listening there.
  def with_stand_in(status)
    server = TCPServer.new("127.0.0.1", 0)
    thread = Thread.new { answer(server, status) }
    begin
      yield "http://127.0.0.1:#{server.addr[1]}"
    ensure
      thread.kill
      server.close
    end
  end

  def answer(server, status)
    Thread.current.report_on_exception = false
    Kernel.loop do
      session = server.accept
      session.each_line.take_while { |line| line != "\r\n" }
      session.write("HTTP/1.1 #{status}\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")
      session.close
    end
  end

  def unused_port
    server = TCPServer.new("127.0.0.1", 0)
    server.addr[1].tap { server.close }
  end

  it "excludes :llama_server examples unless LAIN_LLAMA_SERVER=1" do
    skip "LAIN_LLAMA_SERVER=1 opts :llama_server examples in" if LLAMA_SERVER_ENABLED

    expect(RSpec.configuration.exclusion_filter[:llama_server]).to be(true)
  end

  it "blocks a loopback llama-server call from any untagged example" do
    expect { Net::HTTP.get(URI.join(LLAMA_SERVER_API_BASE, "/health")) }
      .to raise_error(VCR::Errors::UnhandledHTTPRequestError)
  end

  describe LlamaServerTestServer do
    it "has no reason to skip when /health answers 200" do
      with_stand_in("200 OK") do |base|
        port = URI(base).port

        expect(NetworkAccess.permit_loopback(port) { described_class.unreachable_reason(base:) }).to be_nil
      end
    end

    it "skips with the start command when nothing is listening" do
      port = unused_port
      reason = NetworkAccess.permit_loopback(port) do
        described_class.unreachable_reason(base: "http://127.0.0.1:#{port}")
      end

      expect(reason).to include("bin/llama-rdna start")
    end

    it "skips while the server still answers 503 loading" do
      with_stand_in("503 Service Unavailable") do |base|
        port = URI(base).port
        reason = NetworkAccess.permit_loopback(port) { described_class.unreachable_reason(base:) }

        expect(reason).to include("bin/llama-rdna start")
      end
    end
  end

  describe LlamaServerTagPosture do
    it "does not probe a cassette-backed example" do
      expect(described_class.unreachable_reason({ vcr: true })).to be_nil
    end
  end
end

# LAIN_RECORD names a provider and arms only that provider's cassettes; llama-server is
# the third owner, and a name it does not know still refuses.
RSpec.describe VcrRecording, "for llama-server" do
  it "reads llama-server as its own provider" do
    expect(described_class.provider("llama-server")).to eq(:llama_server)
  end

  it "arms the cassettes llama-server owns, and nothing else" do
    expect(described_class.record_mode(owner: :llama_server, requested: "llama-server")).to eq(:new_episodes)
    expect(%i[anthropic ollama].map { |owner| described_class.record_mode(owner:, requested: "llama-server") })
      .to eq(%i[none none])
  end

  it "leaves llama-server's cassettes at :none when another provider is recorded" do
    expect(%w[ollama 1].map { |requested| described_class.record_mode(owner: :llama_server, requested:) })
      .to eq(%i[none none])
  end

  it "hands a llama-server-owned example the mode its pass earns" do
    expect(described_class.cassette_options({ vcr: {}, records: :llama_server }, "llama-server"))
      .to include(record: :new_episodes)
  end

  it "refuses a name it does not know, listing llama-server among the valid ones" do
    expect { described_class.provider("llama-srv") }
      .to raise_error(ArgumentError, /llama-srv.*anthropic.*ollama.*llama-server/m)
  end

  it "lists the historical 1 only as a tail, never among the spellings" do
    expect { described_class.provider("llama-srv") }
      .to raise_error(ArgumentError, /llama-server \(or the historical 1\)/)
  end

  it "asks for no credential, the server being local" do
    expect(described_class.missing_credential("llama-server", {})).to be_nil
  end
end

# llama-server streams `text/event-stream`, which WebMock's recorder hands over as ASCII-8BIT;
# left alone VCR writes it as a base64 `!binary` block that the repo's YAML check cannot load.
RSpec.describe "the VCR before_record hook's body encoding" do
  def recorded(body)
    request = VCR::Request.new(:post, "http://127.0.0.1:8099/v1/chat/completions", "", {})
    response = VCR::Response.new(VCR::ResponseStatus.new(200, "OK"), {}, body, "1.1")
    interaction = VCR::HTTPInteraction::HookAware.new(VCR::HTTPInteraction.new(request, response, Time.now))
    VCR.configuration.send(:invoke_hook, :before_record, interaction, Struct.new(:tags).new([]))
    interaction.response.body
  end

  it "writes a binary body that is valid UTF-8 as UTF-8 text" do
    body = recorded("data: café — done".b)

    expect([body.encoding, body]).to eq([Encoding::UTF_8, "data: café — done"])
  end

  it "leaves a body that is not valid UTF-8 binary" do
    expect(recorded("\xFF\xFE".b).encoding).to eq(Encoding::ASCII_8BIT)
  end
end
