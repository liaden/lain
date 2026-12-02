# frozen_string_literal: true

RSpec.describe Lain::CLI::Recorded do
  let(:arms_from_header) { Lain::CLI::Arms.method(:from_header) }

  describe ".over with no header" do
    it "keeps the typed profile and compaction as typed" do
      profile = Lain::CLI::RunProfile.from_options({ provider: "ollama", model: "m" })
      compaction = Lain::CLI::CompactionProfile.typed({ compact_keep: 8 })

      expect(described_class.over(typed: profile, header: {}, from_header: Lain::CLI::RunProfile.method(:from_header)))
        .to equal(profile)
      expect(described_class.over(typed: compaction, header: {},
                                  from_header: Lain::CLI::CompactionProfile.method(:from_header)))
        .to equal(compaction)
    end

    it "lays typed arms over the fresh defaults" do
      typed = Lain::CLI::Arms.from({ confine: "reader" }, Lain::CLI::Arms::UNSET)

      arms = described_class.over(typed:, header: {}, from_header: arms_from_header, fresh: Lain::CLI::Arms::DEFAULT)

      expect(arms).to eq(Lain::CLI::Arms::DEFAULT.with(confine: :reader))
    end
  end

  describe ".over with a recorded header" do
    let(:header) do
      { "provider" => "ollama", "model" => "recorded", "compact_keep" => 4,
        "arms" => { "confine" => "classes", "judge_facts" => "facts", "tripwire" => "observe" } }
    end

    it "keeps the one arm typed and every other field as recorded" do
      typed = Lain::CLI::Arms.from({ judge_facts: "request" }, Lain::CLI::Arms::UNSET)

      arms = described_class.over(typed:, header:, from_header: arms_from_header, fresh: Lain::CLI::Arms::DEFAULT)

      expect(arms).to eq(Lain::CLI::Arms.new(confine: :classes, judge_facts: :request, tripwire: :observe,
                                             judge_denials: :off, boundary: :ladder,
                                             judge_history: :off))
    end

    it "keeps a typed compaction field over the recorded one, and the rest as recorded" do
      typed = Lain::CLI::CompactionProfile.typed({ compact_keep: 8 })

      resolved = described_class.over(typed:, header:,
                                      from_header: Lain::CLI::CompactionProfile.method(:from_header))

      expect(resolved).to have_attributes(keep: 8)
    end

    it "raises out of a header that records no profile, for the door to refuse" do
      typed = Lain::CLI::RunProfile.from_options({})

      expect do
        described_class.over(typed:, header: { "model" => "m" }, from_header: Lain::CLI::RunProfile.method(:from_header))
      end.to raise_error(Lain::Bench::Session::Corrupt)
    end

    it "takes an untyped profile field from the header" do
      typed = Lain::CLI::RunProfile.from_options({})

      resolved = described_class.over(typed:, header:, from_header: Lain::CLI::RunProfile.method(:from_header))

      expect(resolved).to have_attributes(model: "recorded")
    end
  end
end
