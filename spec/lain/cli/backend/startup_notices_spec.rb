# frozen_string_literal: true

RSpec.describe Lain::CLI::Backend::StartupNotices do
  def notices(provider: "anthropic", model: "claude-opus-4-8", max_cost: nil, effort_rejected: false,
              compacting: true, summarizer: provider, summarizer_model: model, **profile)
    described_class.new(provider:, model:, profile: Lain::CLI::RunProfile.from_options({ provider:, **profile }),
                        max_cost:, effort_rejected:, compacting:, summarizer:, summarizer_model:)
  end

  describe "#hosted" do
    it "says nothing for a plain anthropic chat" do
      expect(notices.hosted([])).to eq([])
    end

    it "names the sampling flags the model refuses" do
      expect(notices.hosted(%w[temperature seed]))
        .to contain_exactly(/claude-opus-4-8 takes no --temperature and --seed .*: not sent/)
    end

    it "says the base reaches only the ollama summarizer" do
      expect(notices(api_base: "http://h:11434", summarizer: "ollama", summarizer_model: "qwen3:4b").hosted([]))
        .to include("--api-base reaches the ollama summarizer only, not the anthropic chat")
    end

    it "says the base reaches nothing when nothing compacts" do
      expect(notices(api_base: "http://h:11434", compacting: false).hosted([]).join)
        .to include("--api-base reaches nothing")
    end

    it "says an effort the model rejects is not sent" do
      expect(notices(effort: "max", effort_rejected: true).hosted([]))
        .to eq(["--effort max is ignored by claude-opus-4-8 and is not sent"])
    end
  end

  describe "#ollama on a llama-server chat" do
    def llama(**) = notices(provider: "llama-server", model: "qwen3.8:27b", **)

    it "says nothing for a plain chat" do
      expect(llama.ollama([])).to eq([])
    end

    it "says the chat ignores --effort, by provider name" do
      expect(llama(effort: "high").ollama([]))
        .to eq(["--effort high is ignored by the llama-server chat and is not sent"])
    end

    it "says --num-batch is ignored, because the container sets the batch size at start" do
      expect(llama(num_batch: 512).ollama([]))
        .to eq(["--num-batch 512 is ignored by the llama-server chat: " \
                "the container sets the batch size when it starts"])
    end

    it "says --keep-alive is ignored, because a llama-server has no keep_alive" do
      expect(llama(keep_alive: "5m").ollama([]))
        .to eq(["--keep-alive 5m is ignored by the llama-server chat: it has no keep_alive"])
    end

    it "says nothing about --num-batch on an ollama chat, which sends it" do
      expect(notices(provider: "ollama", model: "qwen3:4b", num_batch: 512).ollama([])).to eq([])
    end

    it "says nothing about --api-base, which the chat's own arm uses" do
      expect(llama(api_base: "http://127.0.0.1:9000").ollama([])).to eq([])
    end

    it "names a differing summarizer" do
      expect(llama(summarizer: "ollama", summarizer_model: "qwen3:4b").ollama([]))
        .to eq(["summaries run on ollama (qwen3:4b), not the llama-server chat's qwen3.8:27b"])
    end
  end

  describe "the summarizer line" do
    it "names the tier when it differs from the chat's provider" do
      expect(notices(summarizer: "ollama", summarizer_model: "qwen3:4b").hosted([]))
        .to include("summaries run on ollama (qwen3:4b), not the anthropic chat's claude-opus-4-8")
    end

    it "names the tier when only the model differs" do
      said = notices(summarizer: "anthropic", summarizer_model: "claude-haiku-5-5").hosted([])

      expect(said).to include("summaries run on anthropic (claude-haiku-5-5), not the anthropic chat's claude-opus-4-8")
    end

    it "says nothing when the summarizer follows the chat" do
      expect(notices(summarizer: "anthropic", summarizer_model: "claude-opus-4-8").hosted([])).to eq([])
    end

    it "says nothing when nothing compacts, even if the tier differs" do
      expect(notices(compacting: false, summarizer: "ollama", summarizer_model: "qwen3:4b").hosted([])).to eq([])
    end

    it "names the tier when the model name is the same under a different provider" do
      said = notices(summarizer: "ollama-cloud", summarizer_model: "claude-opus-4-8").hosted([])

      expect(said).to eq(["summaries run on ollama-cloud (claude-opus-4-8), not the anthropic chat's claude-opus-4-8"])
    end

    it "is said for an ollama chat too" do
      said = notices(provider: "ollama", model: "gpt-oss:20b", summarizer: "anthropic",
                     summarizer_model: "claude-opus-4-8").ollama([])

      expect(said).to eq(["summaries run on anthropic (claude-opus-4-8), not the ollama chat's gpt-oss:20b"])
    end
  end

  describe "#ollama" do
    it "follows the tier's own notices with the unpriced ceiling and the dropped effort" do
      said = notices(provider: "ollama", model: "qwen3:4b", max_cost: 1, effort: "low").ollama(["tier says"])

      expect(said).to match(["tier says", /--max-cost cannot bind.*qwen3:4b/,
                             "--effort low is ignored by the ollama chat and is not sent"])
    end
  end
end
