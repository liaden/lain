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
