# frozen_string_literal: true

# The run's Asking, reduced to its one message: the work runs, or the run's stop answers in its place.
class CeilingParkSpecAsking
  def initialize(stopped: false) = @stopped = stopped

  def watching = @stopped ? Lain::CLI::EpicDriver::Run::Asking::STOPPED : yield
end

CeilingParkSpecIssue = Struct.new(:id)
CeilingParkSpecRow = Struct.new(:exceeded)

# Issues whose role child or actor ended at a ceiling, held for a human's word instead of reported.
RSpec.describe Lain::CLI::EpicDriver::CeilingPark do
  let(:asked) { [] }
  let(:answer) { true }
  let(:relaunch) { ->(issue_id, ceiling) { (asked << [issue_id, ceiling]) && answer } }
  let(:interrupted) { false }
  let(:asking) { CeilingParkSpecAsking.new }
  let(:park) { described_class.new(relaunch:, asking:, interrupted: -> { interrupted }) }
  let(:ceiling) { Lain::CLI::EpicDriver::IssueActor::Ceiling.new(role: :test_engineer, kind: :iterations, detail: "ceiling is 60") }

  def exceeded = Lain::Budget::Exceeded.new("loop ran 25 iterations, ceiling is 25", kind: :iterations)

  describe "#refused" do
    it "reports a refusal that is not a ceiling at once, and holds nothing" do
      reported = park.refused(CeilingParkSpecIssue.new("a"), Lain::Error.new("no plan"))

      expect(reported.map { [_1.issue_id, _1.reason] }).to eq([["a", "no plan"]])
      expect(park).not_to be_any
    end

    it "holds an issue refused at a ceiling, and reports nothing" do
      expect(park.refused(CeilingParkSpecIssue.new("a"), ceiling)).to eq([])
      expect(park.any? { _1.issue_id == "a" }).to be(true)
    end
  end

  describe "#park" do
    it "holds nothing for an actor that did not end at a ceiling" do
      expect(park.park("a", CeilingParkSpecRow.new(nil))).to be_nil
      expect(park).not_to be_any
    end

    it "holds an actor that ended at a ceiling, naming the orchestrator and the ceiling" do
      park.park("a", CeilingParkSpecRow.new(exceeded))
      reported = park.answer([], room: true) { nil }

      expect(reported).to eq(1)
      expect(asked.first.first).to eq("a")
      expect(asked.first.last).to have_attributes(role: "issue_orchestrator", kind: :iterations)
    end
  end

  describe "#answer" do
    before { park.refused(CeilingParkSpecIssue.new("a"), ceiling) }

    it "launches again an issue the human said to relaunch, and counts it" do
      launched = []
      reported = []

      count = park.answer(reported, room: true) { launched << _1.id }

      expect([count, launched, reported]).to eq([1, %w[a], []])
      expect(park).not_to be_any
    end

    context "when the human says stop" do
      let(:answer) { false }

      it "reports the issue with the ceiling's sentence and launches nothing" do
        reported = []

        park.answer(reported, room: true) { raise "relaunched" }

        expect(reported.map(&:reason)).to eq([ceiling.message])
      end
    end

    it "asks nothing while the run has no room" do
      expect(park.answer([], room: false) { raise "relaunched" }).to eq(0)
      expect(asked).to be_empty
      expect(park).to be_any
    end

    context "when the run is stopped before an answer" do
      let(:asking) { CeilingParkSpecAsking.new(stopped: true) }

      it "reports the issue as stopped before a human answered" do
        reported = []

        park.answer(reported, room: true) { raise "relaunched" }

        expect(reported.map(&:reason)).to match([a_string_including(ceiling.message, "before a human answered")])
      end
    end

    context "when the run is already interrupted" do
      let(:interrupted) { true }

      it "asks nothing and reports the issue as stopped" do
        reported = []

        park.answer(reported, room: true) { raise "relaunched" }

        expect([asked, reported.size]).to eq([[], 1])
      end
    end
  end

  describe "#release" do
    it "reports every held issue as stopped before a human answered" do
      park.refused(CeilingParkSpecIssue.new("a"), ceiling)

      expect(park.release.map(&:issue_id)).to eq(%w[a])
      expect(park).not_to be_any
    end
  end
end
