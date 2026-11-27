# frozen_string_literal: true

RSpec.describe Lain::Epic::HeldGates do
  verdicts = Lain::Approval::Verdict
  deferred = Lain::Epic::SignoffQueue::DEFERRED_POLICY
  parked = Lain::Epic::GateDecision::Deferred.new

  decision = lambda do |verdict, digest: "blake3:d1", stage: "research", policy: "signoff",
                        at: "2026-11-04T08:00:00.000000Z"|
    Lain::Epic::GateDecision.new(artifact_digest: digest, epic_slug: "alpha", stage:, verdict:, answered_by: policy,
                                 policy:, latency: 0.1).to_journal.merge("ts" => at)
  end
  wait = lambda do |digest, summary, at: "2026-11-04T08:00:05.000000Z"|
    Lain::Telemetry::AwaitingHuman.new(kind: "gate", ref: digest, summary:, deferred: true, epic_slug: "alpha",
                                       stage: "research").to_journal.merge("ts" => at)
  end

  describe "the laws" do
    population = lambda do
      records = [decision.call(parked, policy: deferred),
                 decision.call(verdicts::Hold.new(note: "later"), digest: "blake3:h"),
                 decision.call(verdicts::Approve.new, digest: "blake3:s", stage: "epic_plan"),
                 decision.call(parked, digest: "blake3:s", stage: "epic_plan", policy: deferred),
                 wait.call("blake3:d1", "Approve the research?")]
      [records, records.reverse]
    end

    include_examples "an incremental fold", projection: described_class, population:
  end

  describe "#value" do
    let(:records) do
      [decision.call(parked, policy: deferred, at: "2026-11-04T08:00:03.000000Z"),
       decision.call(verdicts::Hold.new(note: "later"), digest: "blake3:h", at: "2026-11-04T08:00:04.000000Z"),
       decision.call(parked, digest: "blake3:s", stage: "epic_plan", policy: deferred),
       decision.call(verdicts::Approve.new, digest: "blake3:s", stage: "epic_plan"),
       wait.call("blake3:d1", "Approve the research?")]
    end

    it "lists the parked gate then the held one, and not the settled one" do
      expect(described_class.over(records).value.map(&:artifact_digest)).to eq(%w[blake3:d1 blake3:h])
    end

    it "asks a parked gate by the question its own wait journaled, dated by that wait" do
      gate = described_class.over(records).parked.first

      expect([gate.question, gate.asked_at]).to eq(["Approve the research?", Time.utc(2026, 11, 4, 8, 0, 5)])
    end

    it "dates a gate with no wait by its earliest decision" do
      gate = described_class.over(records).held.first

      expect([gate.question, gate.asked_at]).to eq([nil, Time.utc(2026, 11, 4, 8, 0, 4)])
    end

    it "takes the last wait journaled for an address" do
      later = wait.call("blake3:d1", "Asked again?", at: "2026-11-04T09:00:00.000000Z")

      expect(described_class.over([*records, later]).parked.first.question).to eq("Asked again?")
    end

    it "is deeply frozen, whatever the records carried" do
      expect(Ractor.shareable?(described_class.over(records))).to be(true)
    end

    it "keeps no gate once a later decision answers it" do
      answered = decision.call(verdicts::Deny.new, at: "2026-11-04T10:00:00.000000Z")

      expect(described_class.over([*records, answered]).value.map(&:artifact_digest)).to eq(%w[blake3:h])
    end

    it "refuses a gate_decision it cannot read, naming it" do
      damaged = decision.call(parked, policy: "nonsense")

      expect { described_class.over([damaged]) }.to raise_error(Lain::Epic::SignoffQueue::UnreadableRecord)
    end

    it "folds a typed record as it folds its journal line" do
      typed = [Lain::Epic::GateDecision.new(artifact_digest: "blake3:t", epic_slug: "alpha", stage: "research",
                                            verdict: parked, answered_by: "deferred", policy: deferred, latency: 0.0),
               Lain::Telemetry::AwaitingHuman.new(kind: "gate", ref: "blake3:t", summary: "Typed?", deferred: true,
                                                  epic_slug: "alpha", stage: "research")]

      expect(described_class.over(typed).parked.map { [_1.artifact_digest, _1.question] })
        .to eq([["blake3:t", "Typed?"]])
    end

    it "ignores a record that is not a gate's" do
      turn = { "type" => "turn", "ts" => "2026-11-04T08:00:00.000000Z" }

      expect(described_class.over([turn]).value).to be_empty
    end
  end
end
