# frozen_string_literal: true

RSpec.describe Lain::Provider::LlamaServer::Deployment do
  subject(:deployment) { described_class.local }

  it "states the local envelope" do
    expect(deployment).to have_attributes(
      request_timeout: 300,
      max_retries: 3,
      stream_stall_timeout: 300 - Lain::Provider::Ollama::Deployment::STALL_MARGIN,
      capabilities: %i[streaming structured_output],
      cache_profile: Lain::CacheProfile::NO_CACHING
    )
  end

  it "sends no Authorization header" do
    expect(deployment.headers).to eq({})
  end

  it "dials the transport's default base" do
    expect(deployment.api_base).to eq(Lain::Provider::LlamaServer::Transport::DEFAULT_API_BASE)
  end

  it "holds no reachable mutable state" do
    expect(Ractor.shareable?(deployment)).to be(true)
  end

  describe "#apply" do
    let(:config) { Lain::Provider::HTTP::Configuration.new }

    it "writes the base and the envelope onto the configuration" do
      deployment.apply(config)

      expect(config).to have_attributes(llama_server_api_base: "http://127.0.0.1:8099", request_timeout: 300,
                                        max_retries: 3, stream_stall_timeout: 295)
    end

    it "returns the configuration so a caller can keep composing" do
      expect(deployment.apply(config)).to be(config)
    end

    it "leaves an operator's stall timeout alone when the environment sets one" do
      config.stream_stall_timeout = 7
      stub_const("ENV", ENV.to_h.merge(Lain::Provider::Ollama::Deployment::STALL_ENV => "7"))

      expect(deployment.apply(config).stream_stall_timeout).to eq(7)
    end
  end
end
