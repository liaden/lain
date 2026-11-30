# frozen_string_literal: true

RSpec.describe Lain::Provider::LlamaServer do
  it "loads as a Provider class" do
    expect(described_class).to be_a(Class).and(have_attributes(ancestors: include(Lain::Provider)))
  end

  describe "#complete" do
    let(:request) do
      Lain::Request.new(model: "m", max_tokens: 8, messages: [{ role: "user", content: "hi" }])
    end

    it "refuses a round trip by name, holding no card id" do
      expect { described_class.allocate.complete(request) }
        .to raise_error(NotImplementedError, "Provider::LlamaServer#complete is not built yet")
    end
  end
end
