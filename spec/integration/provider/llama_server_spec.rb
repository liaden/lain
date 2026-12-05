# frozen_string_literal: true

# Hits a REAL patched llama-server. Skipped unless LAIN_LLAMA_SERVER=1, and skipped
# (never failed) when nothing answers /health -- see spec/support/llama_server_tag.rb.
#
#   bin/llama-rdna start
#   LAIN_LLAMA_SERVER=1 bundle exec rspec spec/integration/provider/llama_server_spec.rb
RSpec.describe Lain::Provider::LlamaServer, :llama_server do
  subject(:provider) { described_class.new(api_base: LLAMA_SERVER_API_BASE) }

  def chat(prompt, **overrides)
    request = Lain::Request.new(
      model: described_class::DEFAULT_MODEL, max_tokens: 256, stream: false,
      extra: { "temperature" => 0 },
      messages: [{ "role" => "user", "content" => prompt }],
      **overrides
    )
    provider.complete(request)
  end

  it "answers a one sentence greedy prompt with end_turn text" do
    response = chat("In one short sentence, describe what a compiler does.")

    expect(response).to stop_with(:end_turn)
    expect(response.text).not_to be_empty
  end

  it "answers a one tool prompt with a tool_use block whose arguments are parsed" do
    response = chat('Use the echo tool to echo back the word "pong". You must call the echo tool.',
                    tools: [EchoTool.new.to_schema])

    tool_use = response.content.find { |block| block["type"] == "tool_use" }

    expect(tool_use).not_to be_nil
    expect(tool_use["name"]).to eq("echo")
    expect(tool_use["input"]).to be_a(Hash)
  end
end
