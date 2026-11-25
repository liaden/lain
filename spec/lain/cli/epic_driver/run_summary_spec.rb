# frozen_string_literal: true

RSpec.describe Lain::CLI::EpicDriver::RunSummary do
  def view(verdict, issue_id: "a", sha: "sha-a")
    address = Lain::Epic::Submission.implementation(slug: "demo", issue_id:, digest: sha).digest
    decision = Lain::Epic::GateDecision.new(artifact_digest: address, epic_slug: "demo", stage: "implementation",
                                            verdict:, answered_by: "human", policy: "hands_off", latency: 0.0,
                                            issue_id:)
    partition = Lain::Epic::SignoffQueue::Partition.new(epic_slug: "demo", stage: "implementation", issue_id:)
    Lain::Epic::Signoff.unit.step(decision).view(partition, current: address)
  end

  def denied(note) = view(Lain::Approval::Verdict::Deny.new(note:))

  let(:held) { view(Lain::Approval::Verdict::Hold.new) }
  let(:unopened) { described_class::Unopened }

  describe "#reason" do
    it "says denied with the first line of the human's note" do
      summary = described_class.new(slug: "demo", reread: ->(*) {})

      reason = summary.reason("a", "sha-a", denied("wrong table\nsecond line"))

      expect(reason).to eq("#{format(unopened::GATE_DENIED, sha: "sha-a")}: wrong table")
    end

    it "says denied alone when the denial carries no note" do
      summary = described_class.new(slug: "demo", reread: ->(*) {})

      expect(summary.reason("a", "sha-a", denied(nil))).to eq(format(unopened::GATE_DENIED, sha: "sha-a"))
    end
  end

  describe "#refreshed" do
    let(:reread) { ->(shas) { shas.transform_values { denied("wrong table") } } }

    it "reads a gate held when the run saw it, and denied since, as denied" do
      summary = described_class.new(slug: "demo", reread:)
      summary.reason("a", "sha-a", held)
      entry = Lain::CLI::EpicDriver::Run::Reported.new(issue_id: "a", reason: "held")

      reasons = summary.refreshed([entry], {}).map(&:reason)

      expect(reasons).to eq(["#{format(unopened::GATE_DENIED, sha: "sha-a")}: wrong table"])
    end

    it "keeps the actor's failure beside the fresh reason" do
      summary = described_class.new(slug: "demo", reread:)
      summary.reason("a", "sha-a", held)
      entry = Lain::CLI::EpicDriver::Run::Reported.new(issue_id: "a", reason: "held")

      expect(summary.refreshed([entry], { "a" => "boom" }).first.reason).to end_with("(its actor failed: boom)")
    end

    it "says a gate approved after the run saw it held was approved, and did not land in this run" do
      approved = ->(shas) { shas.transform_values { view(Lain::Approval::Verdict::Approve.new) } }
      summary = described_class.new(slug: "demo", reread: approved)
      summary.reason("a", "sha-a", held)
      entry = Lain::CLI::EpicDriver::Run::Reported.new(issue_id: "a", reason: "held")

      reason = summary.refreshed([entry], {}).first.reason

      remedy = Lain::Epic::Remedy.land("a", "demo")
      expect(reason).to eq(format(unopened::GATE_APPROVED_LATE, sha: "sha-a", remedy:))
      expect(reason).to include("approved")
      expect(reason).not_to include("held")
    end

    it "keeps the remembered sentence when the reread raises" do
      summary = described_class.new(slug: "demo", reread: ->(_shas) { raise Lain::Error, "boom" })
      remembered = summary.reason("a", "sha-a", held)
      entry = Lain::CLI::EpicDriver::Run::Reported.new(issue_id: "a", reason: remembered)

      expect(summary.refreshed([entry], {})).to eq([entry])
    end

    it "asks once for every remembered gate" do
      asked = []
      summary = described_class.new(slug: "demo", reread: ->(shas) { (asked << shas.keys) && {} })
      %w[a b].each { |id| summary.reason(id, "sha-#{id}", held) }
      entries = %w[a b].map { |id| Lain::CLI::EpicDriver::Run::Reported.new(issue_id: id, reason: "held") }

      summary.refreshed(entries, {})

      expect(asked).to eq([%w[a b]])
    end

    it "leaves an entry whose gate never opened as it was reported" do
      summary = described_class.new(slug: "demo", reread:)
      entry = Lain::CLI::EpicDriver::Run::Reported.new(issue_id: "b", reason: "no plan")

      expect(summary.refreshed([entry], {})).to eq([entry])
    end
  end
end
