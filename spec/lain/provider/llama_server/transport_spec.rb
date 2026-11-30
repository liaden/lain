# frozen_string_literal: true

require "socket"

RSpec.describe Lain::Provider::LlamaServer::Transport do
  let(:base) { "http://127.0.0.1:8099" }
  let(:chat_url) { "#{base}/v1/chat/completions" }
  let(:json) { { "Content-Type" => "application/json" } }
  let(:sse) { { "Content-Type" => "text/event-stream" } }

  def config_with(**attrs)
    zero_retry_config.tap { |config| attrs.each { |name, value| config.public_send(:"#{name}=", value) } }
  end

  def transport_for(config = config_with)
    described_class.new(config)
  end

  it "declares its own base option and requires nothing" do
    expect(described_class.configuration_options).to eq(%i[llama_server_api_base])
    expect(described_class.configuration_requirements).to be_empty
  end

  it "defaults to the loopback base and sends no authorization" do
    transport = transport_for

    expect([transport.api_base, transport.headers, transport.local?]).to eq([base, {}, true])
  end

  it "dials a configured base" do
    expect(transport_for(config_with(llama_server_api_base: "http://10.0.0.5:9000")).api_base)
      .to eq("http://10.0.0.5:9000")
  end

  describe "a sync post", :webmock do
    it "reaches the chat path with a JSON body and returns the parsed response" do
      stub = stub_request(:post, chat_url).with(body: { model: "m" }.to_json)
                                          .to_return(status: 200, headers: json, body: '{"choices":[]}')

      response = transport_for.sync_post({ model: "m" })

      expect(response.body).to eq({ "choices" => [] })
      expect(stub).to have_been_requested
    end

    it "raises the typed error for a non-2xx and carries the body's message" do
      stub_request(:post, chat_url).to_return(status: 404, headers: json,
                                              body: '{"error":{"code":404,"message":"model not loaded"}}')

      expect { transport_for.sync_post({}) }
        .to raise_error(Lain::Provider::HTTP::Error, /model not loaded/)
    end
  end

  describe "a stream", :webmock do
    it "hands every byte, in order, to the block and returns when the server closes" do
      stub_request(:post, chat_url).to_return(status: 200, headers: sse,
                                              body: "data: one\n\ndata: two\n\ndata: [DONE]\n\n")
      received = +""

      transport_for.stream({}) { |chunk| received << chunk }

      expect(received).to eq("data: one\n\ndata: two\n\ndata: [DONE]\n\n")
    end

    # An error frame on a 200 is stream content: the assembler, not the transport, decides it is a failure.
    it "passes an error frame on a 200 through untouched" do
      frame = "data: {\"error\":{\"message\":\"slot unavailable\"}}\n\n"
      stub_request(:post, chat_url).to_return(status: 200, headers: sse, body: frame)
      received = +""

      expect { transport_for.stream({}) { |chunk| received << chunk } }.not_to raise_error
      expect(received).to eq(frame)
    end
  end

  # WebMock coalesces a body into one chunk, so the split cases need a real socket.
  describe "a non-2xx stream over a loopback socket", :seam do
    def serve(replies)
      server = TCPServer.new("127.0.0.1", 0)
      thread = Thread.new { replies.each { |reply| answer(server.accept, **reply) } }
      thread.report_on_exception = false
      NetworkAccess.permit_loopback(server.addr[1]) { yield "http://127.0.0.1:#{server.addr[1]}" }
    ensure
      thread&.kill
      server&.close
    end

    def answer(socket, status:, chunks:)
      socket.gets("\r\n\r\n")
      socket.write("HTTP/1.1 #{status} X\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n")
      chunks.each do |bytes|
        socket.write("#{bytes.bytesize.to_s(16)}\r\n#{bytes}\r\n")
        socket.flush
        sleep 0.01
      end
      socket.write("0\r\n\r\n")
    ensure
      socket.close
    end

    let(:body) { '{"error":{"code":400,"message":"prompt exceeds the context"}}' }

    def failure_of(base_url)
      transport_for(config_with(llama_server_api_base: base_url)).stream({}) { |_chunk| nil }
    rescue Lain::Provider::HTTP::Error => e
      e
    end

    it "keeps the body's message at every split of it" do
      (1...body.length).step(7) do |cut|
        serve([{ status: 400, chunks: [body[0...cut], body[cut..]] }]) do |url|
          expect(failure_of(url).message).to include("prompt exceeds the context")
        end
      end
    end

    it "keeps the last attempt's message when a retried status was replayed through the handler" do
      retry_body = '{"error":{"code":503,"message":"loading model"}}'
      serve([{ status: 503, chunks: [retry_body] }, { status: 400, chunks: [body[0...20], body[20..]] }]) do |url|
        expect(failure_of(url).message).to include("prompt exceeds the context")
      end
    end
  end

  # A frame that records the whole protocol, so order and the terminator are asserted, not just the end state.
  describe "spooling into a WAL frame", :webmock do
    def recording_frame(log)
      Class.new do
        define_method(:append) { |bytes| log << [:append, bytes] and self }
        define_method(:close) { |complete:| log << [:close, complete] and nil }
        define_method(:rotate) { log << [:rotate] and self }
      end.new
    end

    let(:log) { [] }
    let(:frame) { recording_frame(log) }
    let(:wire) { "data: one\n\ndata: two\n\n" }

    it "tees the raw sync body and closes complete" do
      stub_request(:post, chat_url).to_return(status: 200, headers: json, body: '{"choices":[]}')

      transport_for.sync_post({}, frame:)

      expect(log).to eq([[:append, '{"choices":[]}'], [:close, true]])
    end

    it "closes aborted when the sync round trip raises" do
      stub_request(:post, chat_url).to_return(status: 404, body: "nope")

      expect { transport_for.sync_post({}, frame:) }.to raise_error(Lain::Provider::HTTP::Error)
      expect(log.last).to eq([:close, false])
    end

    it "appends each streamed chunk before the block sees it, then closes complete" do
      stub_request(:post, chat_url).to_return(status: 200, headers: sse, body: wire)

      transport_for.stream({}, frame:) { |chunk| log << [:block, chunk] }

      expect(log.first(2)).to eq([[:append, wire], [:block, wire]])
      expect(log.last).to eq([:close, true])
    end

    it "closes aborted when the streaming round trip raises" do
      stub_request(:post, chat_url).to_return(status: 404, body: "nope")

      expect { transport_for.stream({}, frame:) { |_chunk| nil } }.to raise_error(Lain::Provider::HTTP::Error)
      expect(log.last).to eq([:close, false])
    end

    it "does not tee a failed response's body into the frame" do
      stub_request(:post, chat_url).to_return(status: 500, body: "upstream exploded")

      expect { transport_for.stream({}, frame:) { |_chunk| nil } }.to raise_error(Lain::Provider::HTTP::Error)
      expect(log.select { |entry| entry.first == :append }).to be_empty
    end

    # A real retry, because only a retried env hands the block the request context.
    it "puts the attempt and the frame on the request context of a retried sync post" do
      seen = nil
      stub_request(:post, chat_url).to_raise(Faraday::ConnectionFailed).then
                                   .to_return(status: 200, headers: json, body: "{}")
      config = config_with(retry_block: ->(env:, **) { seen = env[:request].context.dup })
      attempt = Lain::Provider::Ollama::RetryTap::Attempt.new

      transport_for(config).sync_post({}, attempt:, frame:)

      expect(seen).to include(retry_attempt: attempt, wal_frame: frame)
    end

    it "puts the attempt, the frame and the failure on the request context of a retried stream" do
      seen = nil
      stub_request(:post, chat_url).to_raise(Faraday::ConnectionFailed).then
                                   .to_return(status: 200, headers: sse, body: wire)
      config = config_with(retry_block: ->(env:, **) { seen = env[:request].context.dup })
      attempt = Lain::Provider::Ollama::RetryTap::Attempt.new

      transport_for(config).stream({}, attempt:, frame:) { |_chunk| nil }

      expect(seen).to include(retry_attempt: attempt, wal_frame: frame,
                              streamed_failure: be_a(Lain::Provider::Ollama::StreamedFailure))
    end
  end

  describe "naming a streamed failure", :webmock do
    let(:error_body) { '{"error":{"code":400,"message":"prompt exceeds the context"}}' }

    # The env's body is gone by the time the middleware asks, so the only place
    # the message survives is the failure kept on the request context.
    it "answers parse_error from the failure the stream kept, for a response whose own body is empty" do
      failure = Lain::Provider::Ollama::StreamedFailure.new(transport_for).tap { |kept| kept.feed(error_body) }
      response = Struct.new(:request, :body, :status).new(Struct.new(:context).new({ streamed_failure: failure }),
                                                          "", 400)

      expect(transport_for.parse_error(response)).to eq("prompt exceeds the context")
    end

    it "answers parse_error nil when no failure was kept" do
      response = Struct.new(:request, :body, :status).new(Struct.new(:context).new({}), "", 400)

      expect(transport_for.parse_error(response)).to be_nil
    end

    it "raises a streamed non-2xx with the kept message and the response's own status" do
      stub_request(:post, chat_url).to_return(status: 400, headers: json, body: error_body)

      expect { transport_for.stream({}) { |_chunk| nil } }
        .to raise_error(Lain::Provider::HTTP::Error, /prompt exceeds the context/) { |e| expect(e.response.status).to eq(400) }
    end
  end

  describe "the probes", :webmock do
    it "reads health, props, slots and models from their own paths" do
      { health: "health", props: "props", slots: "slots", models: "v1/models" }.each do |probe, path|
        stub = stub_request(:get, "#{base}/#{path}").to_return(status: 200, headers: json, body: "{}")

        transport_for.public_send(probe)

        expect(stub).to have_been_requested
      end
    end

    it "skips the operator's http middleware, which a metadata probe never needs" do
      calls = []
      recorder = Class.new(Faraday::Middleware) { define_method(:call) { |env| calls << env.url.path and @app.call(env) } }
      stub_request(:get, "#{base}/props").to_return(status: 200, headers: json, body: "{}")
      config = config_with(http_middleware: [[recorder, {}].freeze].freeze)
      transport = transport_for(config)

      transport.props
      transport.sync_post({}) if stub_request(:post, chat_url).to_return(status: 200, headers: json, body: "{}")

      expect(calls).to eq(["/v1/chat/completions"])
    end

    it "uses the short probe budget with no retries" do
      config = transport_for.send(:probe_config)

      expect([config.request_timeout, config.max_retries]).to eq([2, 0])
      expect(described_class::PROBE_TIMEOUT_SECONDS).to eq(2)
    end

    it "does not retry a probe that gets no answer" do
      stub = stub_request(:get, "#{base}/props").to_timeout

      expect { transport_for(config_with(max_retries: 3)).props }.to raise_error(Faraday::ConnectionFailed)
      expect(stub).to have_been_requested.once
    end
  end
end
