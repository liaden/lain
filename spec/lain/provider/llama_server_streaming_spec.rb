# frozen_string_literal: true

require "json"

RSpec.describe Lain::Provider::LlamaServer, "streaming" do
  let(:fixtures) { Pathname(__dir__).join("../../fixtures/llama_server") }
  let(:chat_url) { "http://127.0.0.1:8099/v1/chat/completions" }
  let(:sse) { { "Content-Type" => "text/event-stream" } }

  def request(**overrides)
    Lain::Request.new(model: "m", max_tokens: 64, stream: true,
                      messages: [{ role: "user", content: "hi" }], **overrides)
  end

  # Records the protocol of one frame, so order is asserted and not only the end state.
  def recording_spool(log)
    frame = Class.new do
      define_method(:append) { |bytes| log << bytes and self }
      define_method(:close) { |complete:| log << [:close, complete] and nil }
      define_method(:rotate) { log << [:rotate] and self }
    end.new
    Class.new { define_method(:open_frame) { |**| frame } }.new
  end

  describe "a streamed round trip with a tool call", :webmock do
    it "returns the tool_use block and stops on tool_use, with the chunks in the frame in order" do
      body = fixtures.join("chat_tool_stream.sse").read
      stub_request(:post, chat_url).to_return(status: 200, headers: sse, body:)
      log = []

      response = described_class.new(config: zero_retry_config, spool: recording_spool(log)).complete(request)

      expect(response).to stop_with(:tool_use)
      expect(response.tool_uses.map(&:name)).to eq(["lookup_zorbel_price"])
      expect(log.grep(String).join).to eq(body)
      expect(log.last).to eq([:close, true])
    end
  end

  describe "a stream cut before its finish frame", :webmock do
    it "journals a TruncatedStream and stops as truncated" do
      cut = fixtures.join("chat_tool_stream.sse").read.lines.first(5).join
      stub_request(:post, chat_url).to_return(status: 200, headers: sse, body: cut)
      journal = []

      response = described_class.new(config: zero_retry_config, journal:).complete(request)

      expect(response).to stop_with(:truncated)
      expect(journal.grep(Lain::Telemetry::TruncatedStream).size).to eq(1)
      expect(journal.grep(Lain::Telemetry::TruncatedStream).first.request_digest).to eq(request.digest)
    end
  end

  describe "a retried stream", :seam do
    around do |example|
      Dir.mktmpdir("llama-wal") { |dir| @wal_path = File.join(dir, "session.wal") and example.run }
    end

    it "rotates the frame and builds the Response from the second attempt alone" do
      lines = fixtures.join("chat_tool_stream.sse").read.split("\n\n").map { |frame| "#{frame}\n\n" }
      wal = Lain::Provider::ResponseWal.new(@wal_path)
      script = StreamingUpstream.script
      response = nil

      StreamingUpstream.sse(
        script.chunks(*lines.first(2)).sever,
        script.chunks(*lines).close
      ) do |upstream|
        config = zero_retry_config.tap { |settings| settings.llama_server_api_base = upstream.url }
        response = described_class.new(config:, spool: wal).complete(request)
      end

      frames = Lain::Provider::ResponseWal.new(@wal_path).frames.to_a
      expect(frames.map(&:complete?)).to eq([false, true])
      expect(frames.map(&:wire).uniq).to eq(%w[llama-server-sse])
      expect(response).to stop_with(:tool_use)
      expect(response.tool_uses.map(&:input)).to eq([{ "market" => "Quillfen" }])
    end
  end

  describe "a stream that fails then recovers", :webmock do
    let(:body) { fixtures.join("chat_stream.sse").read }

    it "retries a 503 once and journals one ProviderRetry" do
      stub = stub_request(:post, chat_url).to_return(status: 503, body: "busy").then
                                          .to_return(status: 200, headers: sse, body:)
      journal = []

      response = described_class.new(config: zero_retry_config, journal:).complete(request)

      expect(response).to stop_with(:end_turn)
      expect(stub).to have_been_requested.twice
      expect(journal.grep(Lain::Telemetry::ProviderRetry).map(&:attempt)).to eq([1])
    end

    it "journals the exhaustion when every attempt fails" do
      stub_request(:post, chat_url).to_return(status: 503, body: "busy")
      journal = []

      expect { described_class.new(config: zero_retry_config(max_retries: 1), journal:).complete(request) }
        .to raise_error(described_class::APIError)

      retries = journal.grep(Lain::Telemetry::ProviderRetry)
      expect(retries.map(&:will_retry_in)).to eq([0.0, nil])
    end
  end

  describe "a corrupt event line", :webmock do
    it "raises APIError with the parse error as its cause" do
      stub_request(:post, chat_url).to_return(status: 200, headers: sse, body: "data: {not json\n\n")

      expect { described_class.new(config: zero_retry_config).complete(request) }
        .to raise_error(described_class::APIError) { |error| expect(error.cause).to be_a(JSON::ParserError) }
    end
  end
end
