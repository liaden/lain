# frozen_string_literal: true

RSpec.describe Lain::Tripwire::Response do
  def of(*names) = described_class.of(Set.new(names))

  def subsets = Lain::Tripwire::Marks::NAMES.then { |names| (0..names.size).flat_map { names.combination(_1).to_a } }

  it "orders free below human_only below paused below stopped" do
    expect(described_class::ORDER).to eq(%i[free human_only paused stopped])
  end

  it "is free for a lineage holding nothing" do
    expect(of).to eq(:free)
  end

  it "sends a first-contact leave to the human once a secret was touched" do
    expect(of(:touched_secret)).to eq(:human_only)
  end

  it "pauses for a secret and a refused leave" do
    expect(of(:touched_secret, :leave_refused)).to eq(:paused)
  end

  it "pauses for a secret and a foreign target" do
    expect(of(:touched_secret, :foreign_target)).to eq(:paused)
  end

  it "pauses for a write to a run-later file and a foreign target" do
    expect(of(:host_run_write, :foreign_target)).to eq(:paused)
  end

  Lain::Tripwire::Marks::NAMES.each do |name|
    it "never pauses for #{name} alone" do
      expect(described_class::ORDER.index(of(name))).to be < described_class::ORDER.index(:paused)
    end
  end

  it "reads the marks of a lineage held as a Hash by its names" do
    expect(described_class.of({ touched_secret: :record })).to eq(:human_only)
  end

  it "is never lowered by more records, over every pair of mark sets where one extends the other" do
    pairs = subsets.product(subsets).select { |shorter, longer| (shorter - longer).empty? }

    expect(pairs.reject { |a, b| described_class::ORDER.index(of(*a)) <= described_class::ORDER.index(of(*b)) })
      .to be_empty
  end

  it "says whether the response is at or above a level" do
    held = Set[:touched_secret]

    expect(%i[free human_only paused].map { described_class.at_least?(held, _1) }).to eq([true, true, false])
  end

  it "rejects a level that is none of the 4" do
    expect { described_class.at_least?(Set[], :loud) }.to raise_error(ArgumentError, /loud/)
  end

  describe ".named" do
    let(:held) { Lain::Tripwire::Marks::Held.new(kind: "source_masked", subject: "/p/.env", at: "2026-12-06T10:00:00Z") }

    it "names each mark with its record's kind, its subject quoted and its time" do
      expect(described_class.named(Set[:touched_secret, :leave_refused], { touched_secret: held }))
        .to eq('touched_secret (source_masked "/p/.env" at 2026-12-06T10:00:00Z), leave_refused')
    end

    it "quotes a subject a terminal would act on" do
      raw = Lain::Tripwire::Marks::Held.new(kind: "read_refused", subject: "/p/\e[2Jx", at: nil)

      expect(described_class.named(Set[:touched_secret], { touched_secret: raw })).not_to include("\e")
    end
  end

  it "rejects a mark it has no rule for" do
    expect { of(:unheard_of) }.to raise_error(ArgumentError, /unheard_of/)
  end
end
