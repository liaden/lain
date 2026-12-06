# frozen_string_literal: true

# Expected bodies follow the documented OpenAI-compatible shape and the research
# driver's request; the stream_options and tool-call arms await recorded fixtures.
RSpec.describe Lain::Provider::LlamaServer::Encoding do
  def encoder
    Class.new { include Lain::Provider::LlamaServer::Encoding }.new
  end

  def request(**overrides)
    Lain::Request.new(model: "qwen3.6-27b", max_tokens: 300, stream: false,
                      messages: [{ role: "user", content: "hi" }], **overrides)
  end

  it "encodes a plain chat request" do
    encoded = encoder.encode(request(system: "be brief",
                                     messages: [{ role: "user", content: "a" }, { role: "assistant", content: "b" },
                                                { role: "user", content: "c" }, { role: "assistant", content: "d" }],
                                     extra: { "temperature" => 0, "seed" => 42 }))

    expect(encoded).to eq(
      "model" => "qwen3.6-27b",
      "messages" => [{ "role" => "system", "content" => "be brief" },
                     { "role" => "user", "content" => "a" }, { "role" => "assistant", "content" => "b" },
                     { "role" => "user", "content" => "c" }, { "role" => "assistant", "content" => "d" }],
      "max_tokens" => 300, "temperature" => 0, "seed" => 42, "stream" => false
    )
  end

  it "asks a streaming request to report usage" do
    encoded = encoder.encode(request(stream: true))

    expect(encoded).to include("stream" => true, "stream_options" => { "include_usage" => true })
  end

  it "sends no stream_options on a non-streaming request" do
    expect(encoder.encode(request)).not_to have_key("stream_options")
  end

  describe "a tool round trip" do
    let(:tool) do
      { "name" => "read", "description" => "read a file",
        "input_schema" => { "type" => "object", "properties" => { "path" => { "type" => "string" } } } }
    end
    let(:encoded) do
      encoder.encode(request(
                       tools: [tool],
                       messages: [{ role: "user", content: "go" },
                                  { role: "assistant",
                                    content: [{ "type" => "tool_use", "id" => "call_1", "name" => "read",
                                                "input" => { "path" => "a" } }] },
                                  { role: "user",
                                    content: [{ "type" => "tool_result", "tool_use_id" => "call_1",
                                                "content" => "contents" }] }]
                     ))
    end

    it "declares the tool as a function" do
      expect(encoded["tools"]).to eq([{ "type" => "function",
                                        "function" => { "name" => "read", "description" => "read a file",
                                                        "parameters" => tool["input_schema"] } }])
    end

    it "carries the call with its id and arguments as a JSON String" do
      call = encoded["messages"][1]["tool_calls"].first

      expect(call).to eq("id" => "call_1", "type" => "function",
                         "function" => { "name" => "read", "arguments" => '{"path":"a"}' })
    end

    it "answers the call with a tool message naming its id" do
      expect(encoded["messages"][2]).to eq("role" => "tool", "tool_call_id" => "call_1", "content" => "contents")
    end
  end

  it "sends thinking as a chat template switch with no top-level think key" do
    encoded = encoder.encode(request(extra: { "think" => false }))

    expect(encoded).to include("chat_template_kwargs" => { "enable_thinking" => false })
    expect(encoded).not_to have_key("think")
  end

  it "switches thinking on and off but sends no switch for a nil think" do
    kwargs = [true, false, nil].map do |value|
      encoder.encode(request(extra: { "think" => value }))["chat_template_kwargs"]
    end

    expect(kwargs).to eq([{ "enable_thinking" => true }, { "enable_thinking" => false }, nil])
  end

  it "maps the on and off levels onto the template switch" do
    kwargs = %w[on off].map do |level|
      encoder.encode(request(extra: { "think" => level }))["chat_template_kwargs"]
    end

    expect(kwargs).to eq([{ "enable_thinking" => true }, { "enable_thinking" => false }])
  end

  it "refuses any other think value, naming it" do
    expect { encoder.encode(request(extra: { "think" => "high" })) }
      .to raise_error(ArgumentError, /"high"/)
  end

  it "withholds the knobs a llama-server cannot take per request" do
    encoded = encoder.encode(request(extra: { "num_batch" => 2048, "num_ctx" => 8192, "keep_alive" => -1 }))

    expect(encoded.keys).not_to include("num_batch", "num_ctx", "keep_alive", "options")
  end

  describe "structured output" do
    let(:schema) { { "type" => "object", "properties" => { "answer" => { "type" => "string" } } } }

    it "sends the marker's schema as a strict json_schema response_format named for its tool" do
      encoded = encoder.encode(request(extra: { "structured_output" => { "schema" => schema, "tool" => "answer" } }))

      expect(encoded["response_format"]).to eq(
        "type" => "json_schema", "json_schema" => { "name" => "answer", "schema" => schema, "strict" => true }
      )
    end

    it "falls back to a fixed name when the marker names no tool" do
      encoded = encoder.encode(request(extra: { "structured_output" => { "schema" => schema } }))

      expect(encoded.dig("response_format", "json_schema", "name")).to eq("response")
    end

    it "sends nothing for a nil marker or one with no schema" do
      [nil, { "tool" => "answer" }].each do |marker|
        expect(encoder.encode(request(extra: { "structured_output" => marker }))).not_to have_key("response_format")
      end
    end

    it "refuses a marker that is not a Hash, naming the key" do
      expect { encoder.encode(request(extra: { "structured_output" => "answer" })) }
        .to raise_error(Lain::Error, /structured_output/)
    end

    it "replaces characters a name cannot carry" do
      encoded = encoder.encode(request(extra: { "structured_output" => { "schema" => schema, "tool" => "a.b c" } }))

      expect(encoded.dig("response_format", "json_schema", "name")).to eq("a_b_c")
    end

    it "clips a long name to 64 characters" do
      encoded = encoder.encode(request(extra: { "structured_output" => { "schema" => schema, "tool" => "x" * 90 } }))

      expect(encoded.dig("response_format", "json_schema", "name")).to eq("x" * 64)
    end

    it "falls back to the default for an empty name" do
      encoded = encoder.encode(request(extra: { "structured_output" => { "schema" => schema, "tool" => "" } }))

      expect(encoded.dig("response_format", "json_schema", "name")).to eq("response")
    end

    it "refuses a format beside tools by name" do
      tool = { "name" => "read", "description" => "d", "input_schema" => {} }
      marked = request(tools: [tool], extra: { "structured_output" => { "schema" => schema } })

      expect { encoder.encode(marked) }.to raise_error(Lain::Error, /structured_output.*tools/)
    end
  end

  describe "images" do
    let(:picture) do
      { "type" => "image", "source" => { "type" => "base64", "media_type" => "image/png", "data" => "aGk=" } }
    end

    it "refuses a message carrying an image rather than dropping it" do
      with_image = request(messages: [{ role: "user", content: [picture, { "type" => "text", "text" => "x" }] }])

      expect { encoder.encode(with_image) }.to raise_error(Lain::Error, /llama-server takes no images/)
    end

    it "refuses a tool result carrying an image" do
      result = { "type" => "tool_result", "tool_use_id" => "c", "content" => [picture] }

      expect { encoder.encode(request(messages: [{ role: "user", content: [result] }])) }
        .to raise_error(Lain::Error, /llama-server takes no images/)
    end
  end

  describe "a tool result with text beside it" do
    let(:encoded) do
      blocks = [{ "type" => "text", "text" => "reminder" },
                { "type" => "tool_result", "tool_use_id" => "c", "content" => "out" }]
      encoder.encode(request(messages: [{ role: "user", content: blocks }]))
    end

    it "becomes a tool message and then a user message, in that order" do
      expect(encoded["messages"]).to eq([{ "role" => "tool", "tool_call_id" => "c", "content" => "out" },
                                         { "role" => "user", "content" => "reminder" }])
    end
  end

  it "keeps cache and workspace markers off the body" do
    blocks = [{ "type" => "text", "text" => "a", "cache" => true },
              { "type" => "text", "text" => "b", Lain::Workspace::WORKSPACE_MARKER => true }]
    encoded = encoder.encode(request(messages: [{ role: "user", content: blocks }]))

    expect(Lain::Canonical.dump(encoded)).not_to match(/cache|workspace/)
  end

  it "encodes the same request to the same digest" do
    digests = Array.new(2) { Lain::Canonical.digest(encoder.encode(request(extra: { "seed" => 1, "think" => true }))) }

    expect(digests.uniq.size).to eq(1)
  end
end
