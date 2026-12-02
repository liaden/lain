# frozen_string_literal: true

# A response-log frame holds the bytes a provider teed off its own wire, so the
# frame is reassembled by the decoder of the provider that wrote it. Frames here
# are written by the real providers through a real ResponseWal wherever the
# bytes matter, so what is proved is that a recovered Response equals what the
# live call returned.
RSpec.describe Lain::Provider::Reassembly do
  around { |example| Dir.mktmpdir("reassembly") { |dir| @wal_path = File.join(dir, "session.wal") and example.run } }

  def wal = Lain::Provider::ResponseWal.new(@wal_path)
  def frame = wal.frames.to_a.last
  def text(body) = [{ "type" => "text", "text" => body }]

  let(:canned) do
    Lain::Response.new(id: "msg_1", model: "claude-opus-4-8", stop_reason: :end_turn,
                       content: text("recovered!"), usage: Lain::Usage.new(input_tokens: 10, output_tokens: 4))
  end

  def ollama_line(done:, **message)
    tail = done ? { "done_reason" => "stop", "prompt_eval_count" => 5, "eval_count" => 2 } : {}
    "#{JSON.generate({ "model" => "qwen3:4b", "message" => { "role" => "assistant" }.merge(message),
                       "done" => done }.merge(tail))}\n"
  end

  def ollama_request(stream: true)
    Lain::Request.new(model: "qwen3:4b", max_tokens: 64, messages: [{ role: "user", content: "hi" }], stream:)
  end

  def spool_ollama(body, stream: true)
    content_type = stream ? "application/x-ndjson" : "application/json"
    stub_request(:post, %r{/api/chat}).to_return(status: 200, headers: { "Content-Type" => content_type }, body:)
    Lain::Provider::Ollama.new(config: zero_retry_config, spool: wal).complete(ollama_request(stream:))
  end

  def anthropic_request(stream: true)
    Lain::Request.new(model: "claude-opus-4-8", max_tokens: 64, messages: [{ role: "user", content: "hi" }], stream:)
  end

  def spool_anthropic(body, stream: true)
    content_type = stream ? "text/event-stream" : "application/json"
    stub_request(:post, "https://api.anthropic.com/v1/messages")
      .to_return(status: 200, body:, headers: { "Content-Type" => content_type })
    Lain::Provider::Anthropic.new(spool: wal, api_key: "test").complete(anthropic_request(stream:))
  end

  describe "an ollama frame" do
    let(:lines) do
      [ollama_line(done: false, "content" => "hello ", "thinking" => "hm"),
       ollama_line(done: true, "content" => "world")].join
    end

    it "reassembles a streamed frame into the thinking and text the live call returned" do
      live = spool_ollama(lines)

      response = described_class.call(frame, ceiling: 64)

      expect(response.content).to eq([{ "type" => "thinking", "thinking" => "hm" }, *text("hello world")])
      expect(response.content).to eq(live.content)
      expect(response.stop_reason).to eq(:end_turn)
    end

    # Pretty-printed, so a body routed to the NDJSON decoder by mistake would
    # fail line by line rather than parse as one line that happens to be whole.
    it "reassembles a non-streaming body the same way" do
      message = { "role" => "assistant", "content" => "hello world" }
      body = JSON.pretty_generate("model" => "qwen3:4b", "message" => message, "done" => true,
                                  "done_reason" => "stop", "prompt_eval_count" => 5, "eval_count" => 2)
      spool_ollama(body, stream: false)

      expect(frame.wire).to eq("ollama-json")
      expect(described_class.call(frame, ceiling: 64).content).to eq(text("hello world"))
    end

    # The bytes the QA reproduction wrote for an ollama-cloud session, which
    # salvage once committed as an empty assistant turn.
    it "recovers the cloud reproduction's frame with its content" do
      bytes = [%({"model":"m","message":{"role":"assistant","content":"hello "},"done":false}\n),
               %({"model":"m","message":{"role":"assistant","content":"world"},"done":true,"done_reason":"stop",),
               %("prompt_eval_count":5,"eval_count":2}\n)].join
      entry = Lain::Provider::ResponseWal::Entry.new(request_digest: "blake3:abc", bytes: bytes.b, complete: true,
                                                     wire: "ollama-ndjson")

      expect(described_class.call(entry, ceiling: nil).content).to eq(text("hello world"))
    end

    it "reads a reply that stopped short of the request's ceiling as a full window" do
      cut = "#{JSON.generate("model" => "qwen3:4b", "message" => { "role" => "assistant", "content" => "par" },
                             "done" => true, "done_reason" => "length", "eval_count" => 10)}\n"
      spool_ollama(cut)

      expect(described_class.call(frame, ceiling: 64).stop_reason).to eq(:context_full)
    end

    # The live decode journals a prose tool call; a reassembly has no session
    # record to write to and must not need one.
    it "decodes a prose tool call without a journal to write to" do
      prose = "<function=bash><parameter=command>ls</parameter></function>"
      spool_ollama(ollama_line(done: true, "content" => prose))

      response = described_class.call(frame, ceiling: 64)

      expect(response.malformed).to eq(:prose_tool_call)
      expect(response.stop_reason).to eq(:malformed)
    end
  end

  describe "an anthropic frame" do
    it "reassembles a streamed frame into the Response the shared wire decoder builds" do
      spool_anthropic(AnthropicSSE.body(canned))

      response = described_class.call(frame, ceiling: 64)

      expect(response.content).to eq(canned.content)
      expect(response.stop_reason).to eq(canned.stop_reason)
      expect(response.usage).to eq(canned.usage)
    end

    it "reassembles a non-streaming body" do
      body = JSON.generate("id" => "msg_1", "model" => "claude-opus-4-8", "stop_reason" => "end_turn",
                           "content" => text("recovered!"), "usage" => { "input_tokens" => 10, "output_tokens" => 4 })
      spool_anthropic(body, stream: false)

      response = described_class.call(frame, ceiling: 64)

      expect(frame.wire).to eq("anthropic-json")
      expect(response.content).to eq(text("recovered!"))
      expect(response.usage).to eq(Lain::Usage.new(input_tokens: 10, output_tokens: 4))
      expect(response.id).to eq("msg_1")
      expect(response.stop_reason).to eq(:end_turn)
    end
  end

  describe "a llama-server frame" do
    let(:fixtures) { Pathname(__dir__).join("../../fixtures/llama_server") }
    let(:stream) { fixtures.join("chat_tool_stream.sse").binread }

    def spool_llama(bytes, wire:, complete: true)
      wal.open_frame(request_digest: "blake3:abc", wire:).tap { _1.append(bytes) }.close(complete:)
    end

    def assembled_body(bytes) = Lain::Provider::LlamaServer::StreamAssembler.new.feed(bytes).result

    it "reassembles a streamed frame into what the folded stream decodes to, tool_use blocks included" do
      spool_llama(stream, wire: "llama-server-sse")
      expected = Class.new { include Lain::Provider::LlamaServer::Decoding }.new
                      .send(:build_response, assembled_body(stream), 64, [])

      response = described_class.call(frame, ceiling: 64)

      expect(response.content.map { _1["type"] }).to include("tool_use")
      expect([response.content, response.stop_reason, response.usage, response.id, response.model, response.malformed])
        .to eq([expected.content, expected.stop_reason, expected.usage, expected.id, expected.model,
                expected.malformed])
    end

    it "reassembles a non-streaming body" do
      spool_llama(fixtures.join("chat_tool_sync.json").binread, wire: "llama-server-json")

      response = described_class.call(frame, ceiling: 64)

      expect(response.content.map { _1["type"] }).to eq(%w[tool_use])
      expect(response.stop_reason).to eq(:tool_use)
    end

    it "gives a stream cut after whole lines mid tool call the stop_reason truncated" do
      spool_llama(stream.lines.first(4).join, wire: "llama-server-sse", complete: false)

      response = described_class.call(frame, ceiling: 64)

      expect(response.stop_reason).to eq(:truncated)
      expect(response.malformed).to eq(:unparsable_tool_arguments)
    end

    it "refuses a stream cut inside a line rather than decoding it" do
      spool_llama(stream.lines.first(4).join + stream.lines[4][0, 40], wire: "llama-server-sse", complete: false)

      expect { described_class.call(frame, ceiling: 64) }.to raise_error(JSON::ParserError)
    end

    describe "a reply that finished on length" do
      def length_stream
        chunk = { "choices" => [{ "index" => 0, "delta" => { "content" => "par" }, "finish_reason" => "length" }],
                  "model" => "m", "usage" => { "completion_tokens" => 10, "prompt_tokens" => 5 } }
        "data: #{JSON.generate(chunk)}\n\ndata: [DONE]\n\n"
      end

      it "reads a stream stopping short of the ceiling as a full window and one at the ceiling as a spent cap" do
        spool_llama(length_stream, wire: "llama-server-sse")

        expect([11, 10].map { described_class.call(frame, ceiling: _1).stop_reason }).to eq(%i[context_full max_tokens])
      end

      it "reads a non-streaming body the same way" do
        spool_llama(fixtures.join("chat_length.json").binread, wire: "llama-server-json")

        expect([9, 8].map { described_class.call(frame, ceiling: _1).stop_reason }).to eq(%i[context_full max_tokens])
      end
    end
  end

  it "refuses a frame whose wire was never recorded, and says so" do
    entry = Lain::Provider::ResponseWal::Entry.new(request_digest: "d", bytes: "raw".b, complete: true, wire: nil)

    expect { described_class.call(entry, ceiling: nil) }
      .to raise_error(described_class::Unknown, /no wire was recorded/)
  end

  it "refuses a wire it has no decoder for" do
    entry = Lain::Provider::ResponseWal::Entry.new(request_digest: "d", bytes: "".b, complete: true,
                                                   wire: "carrier-pigeon")

    expect { described_class.call(entry, ceiling: nil) }.to raise_error(described_class::Unknown, /carrier-pigeon/)
  end
end
