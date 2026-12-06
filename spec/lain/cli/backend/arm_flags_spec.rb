# frozen_string_literal: true

RSpec.describe Lain::CLI::Backend::ArmFlags do
  def flags(provider, model: "m", think: {}, **options)
    profile = Lain::CLI::RunProfile.from_options({ provider:, **options })
    backend = Struct.new(:run_profile, :model, :thinking, :keep_alive)
                    .new(profile, model, Struct.new(:extra).new(think), nil)
    described_class.new(options:, backend:)
  end

  describe "#sampler_extra" do
    it "sends a llama-server only temperature, seed and the think switch" do
      chat = flags("llama-server", temperature: 0, seed: 42, num_batch: 512, think: { "think" => "off" })

      expect(chat.sampler_extra).to eq("temperature" => 0, "seed" => 42, "think" => "off")
    end

    it "keeps a zero seed and a zero temperature" do
      expect(flags("llama-server", temperature: 0, seed: 0).sampler_extra).to eq("temperature" => 0, "seed" => 0)
    end

    it "fills an ollama chat's batch size" do
      expect(flags("ollama").sampler_extra).to include("num_batch" => Lain::CLI::Backend::DEFAULT_NUM_BATCH)
    end

    it "drops the sampling a hosted model refuses" do
      expect(flags("anthropic", model: "claude-opus-4-8", seed: 1).sampler_extra).not_to have_key("seed")
    end
  end

  describe "#dropped" do
    it "names the hosted flags that were typed and refused" do
      expect(flags("anthropic", model: "claude-opus-4-8", seed: 1).dropped).to eq(["seed"])
    end
  end

  describe "#refuse_num_ctx" do
    it "refuses a window a llama-server cannot take, naming the flag and -c" do
      expect { flags("llama-server").refuse_num_ctx(65_536) }
        .to raise_error(described_class::UnsendableNumCtx, /--num-ctx 65536.*-c flag/)
    end

    it "lets an unset flag and every other arm through" do
      expect([flags("llama-server").refuse_num_ctx(nil), flags("ollama").refuse_num_ctx(65_536)]).to eq([nil, nil])
    end
  end
end
