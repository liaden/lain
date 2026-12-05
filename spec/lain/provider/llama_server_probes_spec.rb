# frozen_string_literal: true

require "json"

RSpec.describe Lain::Provider::LlamaServer, "probes", :webmock do
  let(:fixtures) { Pathname(__dir__).join("../../fixtures/llama_server") }
  let(:base) { "http://127.0.0.1:8099" }
  let(:json) { { "Content-Type" => "application/json" } }
  let(:model) { "qwen3.8:27b" }
  let(:blob) { "/models/sha256-f5f1dd8920d417aac2718b0bda3403da274301efdd6760b4f0f4b864ff2ad57d" }
  let(:provider) { described_class.new(config: zero_retry_config) }

  def fixture(name) = fixtures.join(name).read

  def stub_get(path, status: 200, body: "{}")
    stub_request(:get, "#{base}/#{path}").to_return(status:, headers: json, body:)
  end

  def props_without_switch
    JSON.generate(JSON.parse(fixture("props.json")).merge("chat_template" => "{{ messages }}"))
  end

  describe "#window_probe" do
    it "answers the served window and asks for no trained maximum" do
      stub_get("health", body: fixture("health_ready.json"))
      stub_get("props", body: fixture("props.json"))
      show = stub_get("v1/models", body: fixture("models.json"))

      expect([provider.context_window_tokens(model), provider.window_probe(model)])
        .to eq([32_768, Lain::Provider::WindowProbe.resident(32_768)])
      expect(show).not_to have_been_requested
    end

    it "is UNREACHABLE when nothing answers" do
      stub_request(:get, "#{base}/health").to_timeout

      expect(provider.window_probe(model)).to eq(Lain::Provider::WindowProbe::UNREACHABLE)
    end

    it "is NONE_RESIDENT while the server is still loading" do
      stub_get("health", status: 503, body: fixture("health_loading.json"))
      props = stub_get("props", status: 503, body: fixture("health_loading.json"))

      expect(provider.window_probe(model)).to eq(Lain::Provider::WindowProbe::NONE_RESIDENT)
      expect(props).not_to have_been_requested
    end

    it "is NONE_RESIDENT when props states no window" do
      stub_get("health", body: fixture("health_ready.json"))
      stub_get("props", body: '{"default_generation_settings":{"n_ctx":"big"}}')

      expect(provider.window_probe(model)).to eq(Lain::Provider::WindowProbe::NONE_RESIDENT)
    end
  end

  it "never invents a trained maximum" do
    expect(provider.trained_context_tokens(model)).to be_nil
  end

  describe "#serves?" do
    it "says NOT_SERVED when the models list names a different blob" do
      stub_get("v1/models", body: fixture("models.json"))

      expect(provider.serves?("/models/sha256-0000")).to eq(Lain::Provider::Serving::NOT_SERVED)
    end

    it "says SERVED for the blob the server holds, by path or by basename" do
      stub_get("v1/models", body: fixture("models.json"))

      expect([provider.serves?(blob), provider.serves?(File.basename(blob))])
        .to all(eq(Lain::Provider::Serving::SERVED))
    end

    it "says UNKNOWN for a tag the server never names" do
      stub_get("v1/models", body: fixture("models.json"))

      expect(provider.serves?(model)).to eq(Lain::Provider::Serving::UNKNOWN)
    end

    it "says UNKNOWN when nothing answers" do
      stub_request(:get, "#{base}/v1/models").to_timeout

      expect(provider.serves?(blob)).to eq(Lain::Provider::Serving::UNKNOWN)
    end
  end

  describe "#model_identity" do
    it "carries the blob's digest word and the quant the server states" do
      stub_get("props", body: fixture("props.json"))

      expect(provider.model_identity(model))
        .to have_attributes(digest: "sha256-f5f1dd8920d417aac2718b0bda3403da274301efdd6760b4f0f4b864ff2ad57d",
                            quant: "Q4_K - Medium")
    end

    it "is unrecorded when nothing answers" do
      stub_request(:get, "#{base}/props").to_timeout

      expect(provider.model_identity(model))
        .to have_attributes(digest: Lain::Provider::ModelIdentity::UNRECORDED,
                            quant: Lain::Provider::ModelIdentity::UNRECORDED)
    end
  end

  describe "#thinking_levels" do
    it "answers on and off when the served template takes enable_thinking" do
      stub_get("props", body: fixture("props.json"))

      expect(provider.thinking_levels(model)).to eq(%w[on off])
    end

    it "reads props once per provider" do
      props = stub_get("props", body: fixture("props.json"))

      2.times { provider.thinking_levels(model) }

      expect(props).to have_been_requested.times(1)
    end

    it "answers nil for a template with no switch" do
      stub_get("props", body: props_without_switch)

      expect(provider.thinking_levels(model)).to be_nil
    end

    it "answers nil when nothing answers" do
      stub_request(:get, "#{base}/props").to_timeout

      expect(provider.thinking_levels(model)).to be_nil
    end
  end

  describe "a server still loading at the first ask" do
    it "gives the levels and identity on a later ask, since a failed read is not kept" do
      stub_request(:get, "#{base}/props")
        .to_return({ status: 503, headers: json, body: fixture("health_loading.json") },
                   { status: 200, headers: json, body: fixture("props.json") })

      first = provider.thinking_levels(model)
      second = [provider.thinking_levels(model), provider.model_identity(model).quant]

      expect([first, second]).to eq([nil, [%w[on off], "Q4_K - Medium"]])
    end
  end

  describe "a --think launch over this provider" do
    def thinking_for(provider)
      backend = Struct.new(:provider, :model).new(provider, model)
      Lain::CLI::Backend::Thinking.new(level: "on", backend:)
    end

    it "is refused as unchecked, not a NoMethodError, when the template has no switch" do
      stub_get("props", body: props_without_switch)

      expect { thinking_for(provider).extra }
        .to raise_error(Lain::CLI::Backend::Thinking::Invalid, /cannot be checked/)
    end

    it "passes when the template takes the switch" do
      stub_get("props", body: fixture("props.json"))

      expect(thinking_for(provider).extra).to eq({ Lain::Provider::Ollama::Encoding::THINK_KEY => "on" })
    end
  end
end
