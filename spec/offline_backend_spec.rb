# frozen_string_literal: true

RSpec.describe OfflineBackend do
  let(:provider) { Lain::Provider::Mock.new(responses: []) }

  it "needs a root, because a default would read the real checkout" do
    expect { described_class.over(provider) }.to raise_error(ArgumentError, /root/)
  end

  it "is a backend that answers with the given provider" do
    backend = described_class.over(provider, root: Dir.tmpdir)

    expect([backend.is_a?(Lain::CLI::Backend), backend.provider]).to eq([true, provider])
  end

  it "lets options override the defaults" do
    backend = described_class.over(provider, root: Dir.tmpdir, options: { provider: "anthropic" })

    expect(backend.run_profile.provider).to eq("anthropic")
  end
end
