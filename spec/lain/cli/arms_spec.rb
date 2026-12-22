# frozen_string_literal: true

RSpec.describe Lain::CLI::Arms do
  describe ".from" do
    it "parses the three flags into symbols" do
      arms = described_class.from({ confine: "off", judge_facts: "facts", tripwire: "observe" })

      expect([arms.confine, arms.judge_facts, arms.tripwire]).to eq(%i[off facts observe])
    end

    it "runs the safe arms when no flag was typed, and keeps judge facts off" do
      arms = described_class.from({})

      expect([arms.confine, arms.tripwire, arms.judge_facts]).to eq(%i[workspace observe off])
    end

    it "takes workspace as the one arm that builds a sandbox" do
      expect(described_class.from({ confine: "workspace" }).confine).to eq(:workspace)
      expect(described_class::CONFINE).to eq(%i[off workspace])
    end

    it "turns the confine arm off when its flag says off, and the tripwire stays observing" do
      expect(described_class.from({ confine: "off" })).to eq(described_class::OFF.with(boundary: :sandbox))
    end

    it "refuses a confine value outside the set, naming the allowed values" do
      expect { described_class.from({ confine: "sideways" }) }
        .to raise_error(described_class::Unknown, /sideways.*off, workspace/)
    end

    %w[classes reader].each do |retired|
      it "refuses the retired confine value #{retired} by name" do
        expect { described_class.from({ confine: retired }) }
          .to raise_error(described_class::Unknown, /--confine value "#{retired}", expected one of off, workspace/)
      end
    end

    it "takes stop as the tripwire arm stronger than observe" do
      expect(described_class.from({ tripwire: "stop" }).tripwire).to eq(:stop)
      expect(described_class::TRIPWIRE).to eq(%i[observe stop])
    end

    it "refuses a tripwire of off, naming observe and stop" do
      expect { described_class.from({ tripwire: "off" }) }
        .to raise_error(described_class::Unknown, /--tripwire.*off.*observe, stop/)
    end

    it "refuses an unknown judge_facts and an unknown tripwire" do
      expect { described_class.from({ judge_facts: "all" }) }.to raise_error(described_class::Unknown, /judge.facts/)
      expect { described_class.from({ tripwire: "kill" }) }.to raise_error(described_class::Unknown, /tripwire/)
    end

    it "parses the judge-denial arm, off unless typed, and refuses a value outside its set" do
      expect(described_class::JUDGE_DENIALS).to eq(%i[off escalate_only])
      expect(described_class.from({}).judge_denials).to eq(:off)
      expect(described_class.from({ judge_denials: "escalate_only" }).judge_denials).to eq(:escalate_only)
      expect { described_class.from({ judge_denials: "breaker" }) }
        .to raise_error(described_class::Unknown, /--judge-denials.*off, escalate_only/)
    end

    it "parses the judge-history arm, off unless typed, and refuses a value outside its set" do
      expect(described_class::JUDGE_HISTORY).to eq(%i[off calls calls_and_grants])
      expect(described_class.from({}).judge_history?).to be(false)
      expect(described_class.from({ judge_history: "calls" }).judge_history?).to be(true)
      expect(described_class.from({ judge_history: "calls_and_grants" }).judge_history_grants?).to be(true)
      expect(described_class.from({ judge_history: "calls" }).to_header).to include("judge_history" => "calls")
      expect { described_class.from({ judge_history: "all" }) }
        .to raise_error(described_class::Unknown, /--judge-history.*off, calls, calls_and_grants/)
    end

    it "takes an unset arm from the arms it is laid over, and a typed one wins" do
      recorded = described_class.new(confine: :workspace, judge_facts: :facts, tripwire: :stop,
                                     judge_denials: :escalate_only, boundary: :ladder,
                                     judge_history: :off)

      expect(described_class.from({}, recorded)).to eq(recorded)
      expect(described_class.from({ confine: "off" }, recorded))
        .to eq(described_class.new(confine: :off, judge_facts: :facts, tripwire: :stop, judge_denials: :escalate_only,
                                   boundary: :ladder,
                                   judge_history: :off))
    end
  end

  describe "differs_from_default" do
    it "names an off confine as weaker than the workspace default" do
      expect(described_class.from({ confine: "off" }).differs_from_default).to eq([:confine])
    end
  end

  describe "the retired round budget and round dedup arms" do
    it "are no arm: no member, no set, no flag value, no header key, no policy builder" do
      expect(described_class.members).not_to include(:round_budget, :round_dedup)
      expect(described_class::SETS).not_to include(:round_budget, :round_dedup)
      expect(%i[ROUND_BUDGET ROUND_DEDUP].map { described_class.const_defined?(_1) }).to eq([false, false])
      expect(described_class.from({}).to_header.keys).not_to include("round_budget", "round_dedup")
      expect(described_class.from({}).respond_to?(:round_budget_policy)).to be(false)
    end

    it "are ignored in an old header rather than read back" do
      header = { "arms" => { "round_budget" => "static", "round_dedup" => "on", "confine" => "off" } }

      expect(described_class.from_header(header).to_h).to eq(confine: :off, judge_facts: :off, tripwire: :observe,
                                                             judge_denials: :off, boundary: :ladder,
                                                             judge_history: :off)
    end
  end

  describe "the retired judge_opaque arm" do
    it "is no arm: no member, no set, no flag value, no header key" do
      expect(described_class.members).not_to include(:judge_opaque)
      expect(described_class::SETS).not_to have_key(:judge_opaque)
      expect(described_class.const_defined?(:JUDGE_OPAQUE)).to be(false)
      expect(described_class.from({}).to_header.keys).not_to include("judge_opaque")
      expect(described_class.from_header({ "arms" => { "judge_opaque" => "on" } }).to_h).not_to have_key(:judge_opaque)
    end
  end

  describe "the boundary arm" do
    it "is the sandbox unless --boundary names the ladder" do
      expect(described_class.from({})).to have_attributes(boundary: :sandbox, sandbox_boundary?: true)
      expect(described_class.from({ boundary: "ladder" }))
        .to have_attributes(boundary: :ladder, sandbox_boundary?: false)
    end

    it "names the sandbox as the default in the --boundary help" do
      expect(Lain::CLI::Exe::ExecFlags::ARM_BOUNDARY).to include("default sandbox")
    end

    it "refuses a value outside its set, naming the allowed values" do
      expect { described_class.from({ boundary: "moat" }) }
        .to raise_error(described_class::Unknown, /--boundary.*moat.*ladder, sandbox/)
    end

    it "is always written to the header, the ladder included" do
      expect(described_class.from({}).to_header).to include("boundary" => "sandbox")
      expect(described_class.from({ boundary: "ladder" }).to_header).to include("boundary" => "ladder")
    end

    it "reads as the ladder from a header that has none" do
      expect(described_class.from_header({ "arms" => { "confine" => "workspace" } }).boundary).to eq(:ladder)
      expect(described_class.from_header({}).boundary).to eq(:ladder)
    end

    it "reports a resumed old session's ladder as weaker than the default" do
      resumed = described_class.from({}, described_class.from_header({ "arms" => { "confine" => "workspace" } }))

      expect(resumed.boundary).to eq(:ladder)
      expect(resumed.differs_from_default).to eq([:boundary])
    end

    it "is unset, and so not the sandbox, when no arm was typed" do
      expect(described_class::UNSET).to have_attributes(boundary: nil, sandbox_boundary?: false)
    end
  end

  describe ".from_header" do
    it "reads the arms a session header recorded" do
      header = { "arms" => { "confine" => "off", "tripwire" => "observe" } }

      expect(described_class.from_header(header))
        .to eq(described_class.new(confine: :off, judge_facts: :off, tripwire: :observe, judge_denials: :off,
                                   boundary: :ladder,
                                   judge_history: :off))
    end

    it "reads an arm the header left out as off, and a header with no arms as OFF" do
      expect(described_class.from_header({ "arms" => { "confine" => "workspace" } }))
        .to eq(described_class.new(confine: :workspace, judge_facts: :off, tripwire: :observe, judge_denials: :off,
                                   boundary: :ladder,
                                   judge_history: :off))
      expect(described_class.from_header({ "model" => "qwen3:4b" })).to eq(described_class::OFF)
    end

    %w[classes reader].each do |retired|
      it "refuses a header recording confine #{retired}, naming the session header" do
        expect { described_class.from_header({ "arms" => { "confine" => retired } }) }
          .to raise_error(described_class::Unknown, /session header records confine "#{retired}".*off, workspace/)
      end
    end

    it "refuses a recorded value outside an arm's set, naming the session header" do
      expect { described_class.from_header({ "arms" => { "confine" => "sideways" } }) }
        .to raise_error(described_class::Unknown, /session header records confine "sideways"/)
    end
  end

  describe "predicates" do
    it "answer the questions callers ask of the launch defaults" do
      arms = described_class::DEFAULT

      expect(arms.sandboxed?).to be(true)
      expect([arms.tripwire_stops?, arms.judge_facts?, arms.judge_requests?])
        .to eq([false, false, false])
    end

    it "read an unset arm as off" do
      arms = described_class::UNSET

      expect([arms.sandboxed?, arms.tripwire_stops?, arms.judge_facts?, arms.judge_requests?]).to all(be(false))
    end

    it "tell the stronger values from the weaker ones" do
      strong = described_class::DEFAULT.with(tripwire: :stop, judge_facts: :request)

      expect([strong.sandboxed?, strong.tripwire_stops?, strong.judge_facts?, strong.judge_requests?])
        .to eq([true, true, true, true])
      expect(described_class::DEFAULT.with(confine: :off).sandboxed?).to be(false)
    end
  end

  describe "OFF and UNSET" do
    it "set every arm named in SETS to its weakest value and to nil" do
      expect(described_class::OFF.to_h).to eq(described_class::SETS.transform_values(&:first))
      expect(described_class::UNSET.to_h.values).to all(be_nil)
      expect(described_class::OFF.to_h.keys).to eq(described_class::SETS.keys)
    end
  end

  describe "#to_header" do
    it "writes only the tripwire and the boundary when the confine arm is off, and nothing when none was set" do
      expect(described_class::OFF.to_header).to eq("tripwire" => "observe", "boundary" => "ladder")
      expect(described_class::UNSET.to_header).to eq({})
    end

    it "records the default-on arms and the boundary a plain launch runs" do
      expect(described_class.from({}).to_header).to eq("confine" => "workspace", "tripwire" => "observe",
                                                       "boundary" => "sandbox")
    end

    it "names only the arms that are on, as strings" do
      expect(described_class.from({ tripwire: "stop" }).to_header)
        .to eq("confine" => "workspace", "tripwire" => "stop", "boundary" => "sandbox")
    end
  end
end
