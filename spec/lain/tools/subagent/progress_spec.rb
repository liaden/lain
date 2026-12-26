# frozen_string_literal: true

RSpec.describe Lain::Tools::Subagent::Progress do
  let(:tee) { [] }
  let(:journal) { [] }
  let(:payment) do
    Lain::Telemetry::TurnUsage.new(digest: "blake3:t", model: "m", stop_reason: :end_turn,
                                   usage: { "input_tokens" => 5 })
  end

  def child(occupancy:, iterations: 1) = instance_double(Lain::Agent, occupancy:, iterations:)

  describe "#accounted_by" do
    it "passes every record to the journal, and tells the live views only of a payment" do
      progress = described_class.new(spawn: "blake3:spawn", tee:, ceiling: 9).measuring { child(occupancy: 0.25) }
      other = Lain::Telemetry::RunAllowance.new(iterations: 9)

      wrapped = progress.accounted_by(journal)
      wrapped << other
      wrapped << payment

      expect(journal).to eq([other, payment])
      expect(tee.map { [_1.iterations, _1.occupancy, _1.ceiling] }).to eq([[1, 0.25, 9]])
    end

    it "carries the child's own count, so a 2nd ask of the same child starts over" do
      agent = child(occupancy: 0.1)
      progress = described_class.new(spawn: "blake3:spawn", tee:, ceiling: 9).measuring { agent }

      [4, 2].each do |count|
        allow(agent).to receive(:iterations).and_return(count)
        progress.accounted_by(journal) << payment
      end

      expect(tee.map(&:iterations)).to eq([4, 2])
    end

    it "publishes a record with no occupancy where the window book cannot size the model" do
      agent = instance_double(Lain::Agent, iterations: 1)
      allow(agent).to receive(:occupancy).and_raise(Lain::ContextWindow::UnknownModel, "no such model")
      progress = described_class.new(spawn: "blake3:spawn", tee:, ceiling: 9).measuring { agent }

      progress.accounted_by(journal) << payment

      expect(tee.map { [_1.iterations, _1.occupancy, _1.ceiling] }).to eq([[1, nil, 9]])
    end

    it "publishes a record with no occupancy where the book answers a non-positive window" do
      agent = instance_double(Lain::Agent, iterations: 1)
      allow(agent).to receive(:occupancy).and_raise(ArgumentError, "window must be positive")
      progress = described_class.new(spawn: "blake3:spawn", tee:, ceiling: 9).measuring { agent }

      progress.accounted_by(journal) << payment

      expect(tee.map(&:occupancy)).to eq([nil])
    end
  end

  describe "the rows a child's life writes" do
    let(:who) { Lain::Requester.new(name: "dev", role: "dev", label: "dev-1") }
    let(:turn) { instance_double(Lain::Ext::Event, digest: "blake3:turn") }

    def progress = described_class.new(spawn: "blake3:spawn", tee:, ceiling: 25)

    it "carries the ceiling and no iterations taken yet on the dispatch row, before any child is measured" do
      progress.dispatched(who:, task: "port it", worker: nil)

      expect(tee.map { [_1.role, _1.iterations, _1.ceiling] }).to eq([["dev", 0, 25]])
    end

    it "carries what it knows of the iterations and the ceiling on every turn row" do
      watched = progress.measuring { child(occupancy: 0.1) }
      observer = watched.watching(->(_) {})

      watched.accounted_by(journal) << payment
      observer.call(turn)

      expect(tee.last.then { [_1.head, _1.iterations, _1.ceiling] }).to eq(["blake3:turn", 1, 25])
    end

    it "leaves no row with both the iterations and the ceiling null" do
      watched = progress.measuring { child(occupancy: 0.1) }
      watched.dispatched(who:, task: "port it", worker: nil)
      watched.watching(->(_) {}).call(turn)
      7.times { watched.accounted_by(journal) << payment }

      expect(tee.reject { _1.iterations && _1.ceiling }).to be_empty
    end
  end

  describe Lain::Tools::Subagent::Progress::Null do
    it "answers itself to measuring, so a build with no spawn asks nothing" do
      expect(described_class.measuring { raise "never read" }).to equal(described_class)
    end

    it "hands the journal back untouched" do
      expect(described_class.accounted_by(journal)).to equal(journal)
    end
  end
end
