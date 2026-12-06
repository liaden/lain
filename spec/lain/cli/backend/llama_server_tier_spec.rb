# frozen_string_literal: true

# What `--provider llama-server` means: one patched server on the loopback, no
# credential, one default model. Which `--api-base` is its to use is decided by
# {Lain::CLI::Backend::BaseClaim.claims?}, the one rule both arms share;
# backend_spec.rb pins that the launch path reaches this tier.
RSpec.describe Lain::CLI::Backend::LlamaServerTier do
  def build(**overrides)
    described_class.new(**overrides)
                   .provider(channel: Lain::Channel::Null.instance, queue: true, journal: Lain::Channel::Null.instance)
  end

  def endpoint_of(provider) = provider.admission_endpoint

  it "answers to the name --provider spells" do
    expect(described_class::NAME).to eq("llama-server")
    expect(Lain::CLI::Backend::PROVIDERS).to include(described_class::NAME)
  end

  it "defaults the model to the provider's own" do
    expect(described_class.default_model).to eq("qwen3.8:27b")
  end

  describe "#concurrency" do
    it "says one server answers one request at a time, as its admission does" do
      expect(described_class.new.concurrency)
        .to eq("serves 1 request at a time (one server, one model), so spawn researchers one at a time")
    end
  end

  it "builds a Provider::LlamaServer on the loopback port" do
    provider = build

    expect(provider).to be_a(Lain::Provider::LlamaServer)
    expect(endpoint_of(provider)).to eq("http://127.0.0.1:8099")
  end

  it "dials the base it is handed" do
    expect(endpoint_of(build(api_base: "http://127.0.0.1:9000"))).to eq("http://127.0.0.1:9000")
  end

  it "forwards the journal and the middleware entries" do
    journal = []
    entry = [Lain::Provider::HTTP::EgressGuard, { journal: }]
    provider = described_class.new.provider(channel: Lain::Channel::Null.instance, queue: false, journal:,
                                            http_middleware: [entry])

    expect(provider.send(:wait_journal)).to equal(journal)
    expect(provider.instance_variable_get(:@config).http_middleware).to eq([entry])
  end
end
