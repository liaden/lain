# frozen_string_literal: true

RSpec.describe Lain::CLI::Backend::BaseClaim do
  # WHOSE --api-base it is. A pure function of two names; Backend applies it and
  # passes each tier only the base that survives. The first version of the rule
  # -- "the tier whose name is the chat's" -- is the one this table exists to stop
  # coming back: it silently moved every LOCAL summarizer beside an anthropic
  # chat off the host --api-base named.
  describe ".claims?" do
    [
      ["ollama", "ollama", true, "one ollama arm, and it is the chat's"],
      ["ollama", "anthropic", true, "the only ollama arm there is"],
      ["ollama", nil, true, "no chat provider named at all"],
      ["ollama", "", true, "an empty chat provider owns no base either"],
      ["ollama-cloud", "ollama-cloud", true, "the cloud arm IS the chat's"],
      ["ollama-cloud", "ollama", false, "--provider named the other ollama arm, and it has the base"],
      ["ollama", "ollama-cloud", false, "likewise, the other way round"],
      ["ollama", "llama-server", false, "--provider names llama-server, which owns the base"],
      ["ollama-cloud", "llama-server", false, "likewise for the cloud arm"],
      ["llama-server", "llama-server", true, "llama-server IS the chat's"],
      ["llama-server", "anthropic", true, "the only base-owning arm there is"],
      ["llama-server", "ollama", false, "--provider named ollama, which has the base"]
    ].each do |name, chat_provider, expected, why|
      it "is #{expected} for #{name.inspect} beside --provider #{chat_provider.inspect} (#{why})" do
        expect(described_class.claims?(name, chat_provider)).to be(expected)
      end
    end

    it "always leaves the base claimed by the chat's own arm when it denies another" do
      chats = described_class::ARMS
      expect(chats.map { |chat| described_class.claims?(chat, chat) }).to all(be(true))
    end
  end
end
