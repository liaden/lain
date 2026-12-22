# frozen_string_literal: true

RSpec.describe Lain::Telemetry::Exec do
  describe "the record" do
    it "journals its plan and what was observed under one type" do
      record = described_class.new(tool_use_id: "tu_1", plan: { "boundary" => "sandbox", "profile" => "workspace" },
                                   observed: { "execs" => [{ "path" => "/bin/ls", "argv0" => "ls", "rc" => 0 }] })

      expect(JSON.generate(record.to_journal)).to eq(
        '{"type":"exec","tool_use_id":"tu_1","plan":{"boundary":"sandbox","profile":"workspace"},' \
        '"observed":{"execs":[{"path":"/bin/ls","argv0":"ls","rc":0}]}}'
      )
    end

    it "names a symbol it was given as the string a journal reader sees" do
      record = described_class.new(tool_use_id: "tu_1", plan: { profile: :workspace, trace: true },
                                   observed: { connects: [{ call: "connect", port: 443 }] })

      expect(record.to_journal.slice("plan", "observed")).to eq(
        "plan" => { "profile" => "workspace", "trace" => true },
        "observed" => { "connects" => [{ "call" => "connect", "port" => 443 }] }
      )
    end

    it "refuses a record that names no call" do
      expect { described_class.new(tool_use_id: nil, plan: {}, observed: {}) }
        .to raise_error(ArgumentError, /must name the call this record is about/)
    end

    it "journals a path that is not valid UTF-8 with its bad bytes escaped, rather than refusing the record" do
      odd = "/tmp/caf\xE9/run".b

      record = described_class.new(tool_use_id: "tu_1", plan: { stages: [{ "resolved" => odd }] }, observed: {})

      expect(record.plan["stages"].sole["resolved"]).to eq("/tmp/caf\\xE9/run")
    end

    it "refuses a plan whose verdict or arm is not one the shell tier names" do
      expect { described_class.new(tool_use_id: "tu_1", plan: { verdict: "maybe", arm: "term" }) }
        .to raise_error(ArgumentError, /verdict must be allow, deny or abstain, got maybe/)
      expect { described_class.new(tool_use_id: "tu_1", plan: { verdict: "allow", arm: "shell" }) }
        .to raise_error(ArgumentError, /arm must be term or string, got shell/)
    end

    it "is deeply frozen when built from mutable input" do
      plan = { "stages" => [{ "name" => +"ls" }] }

      expect(described_class.new(tool_use_id: +"tu_1", plan:, observed: { "refused" => [+"/x"] }))
        .to be_deeply_frozen
    end
  end

  describe Lain::Telemetry::Exec::Draft do
    let(:draft) { described_class.new(tool_use_id: "tu_1") }

    it "keeps what was planned apart from what was observed" do
      draft.plan(boundary: "ladder", profile: :workspace).observe(execs: [])

      expect(draft.record).to have_attributes(plan: { "boundary" => "ladder", "profile" => "workspace" },
                                              observed: { "execs" => [] })
    end

    it "replaces a scalar a later call sets and joins the lists it adds to" do
      draft.plan(network: false).plan(network: true)
      draft.observe(refused: ["/a"]).observe(refused: ["/b", "/a"])

      expect(draft.record).to have_attributes(plan: { "network" => true },
                                              observed: { "refused" => ["/a", "/b"] })
    end

    it "answers nothing when no draft is current, so an exec outside a bash call writes nowhere" do
      expect(described_class.current.plan(boundary: "ladder").observe(refused: ["/a"])).to be_null
    end

    it "is current inside the block that opens it and not after" do
      seen = described_class.within(draft) { described_class.current }

      expect([seen, described_class.current.null?]).to eq([draft, true])
    end

    describe ".joined" do
      let(:journal) { [] }

      it "writes the one record of a call that no draft was opened for, once the call ends" do
        described_class.joined("tu_1", journal) { |own| own.plan(boundary: "ladder") }

        expect(journal.map(&:to_journal)).to eq(
          [{ "type" => "exec", "tool_use_id" => "tu_1", "plan" => { "boundary" => "ladder" }, "observed" => {} }]
        )
      end

      it "adds to the draft a bash call opened and leaves its writing to that call" do
        described_class.within(draft) do
          described_class.joined("tu_1", journal) { |own| own.observe(truncated: false) }
        end

        expect([journal, draft.record.observed]).to eq([[], { "truncated" => false }])
      end

      it "writes the record of a call that raised, and lets the call's own error through" do
        expect { described_class.joined("tu_1", journal) { raise Lain::Exec::Timeout, "slow" } }
          .to raise_error(Lain::Exec::Timeout, "slow")
        expect(journal.size).to eq(1)
      end

      it "lets a journal that cannot take the record fail a call that ran, and not one that raised" do
        broken = Object.new.tap { |sink| sink.define_singleton_method(:<<) { |_| raise IOError, "gone" } }

        expect { described_class.joined("tu_1", broken) { :ran } }.to raise_error(IOError, "gone")
        expect { described_class.joined("tu_1", broken) { raise Lain::Exec::Timeout, "slow" } }
          .to raise_error(Lain::Exec::Timeout)
      end

      it "says in the journal that a record was lost when the call that raised could not have it written" do
        seen = []
        journal = Object.new
        journal.define_singleton_method(:<<) do |event|
          raise IOError, "gone" if event.is_a?(Lain::Telemetry::Exec)

          seen << event
        end

        expect { described_class.joined("tu_1", journal) { raise Lain::Exec::Timeout, "slow" } }
          .to raise_error(Lain::Exec::Timeout)
        expect(seen).to contain_exactly(have_attributes(hook: :exec_record, digest: "tu_1", message: "IOError: gone"))
      end

      it "answers what the block did" do
        expect(described_class.joined("tu_1", journal) { :ran }).to eq(:ran)
      end
    end
  end
end
