# frozen_string_literal: true

RSpec.describe Lain::Friction::Signal do
  it "keys a subject-bearing signal as kind:subject" do
    signal = described_class.new(kind: :rephrase_loop, subject: "bash", evidence: %w[d-t8 d-t4])

    expect(signal.key).to eq("rephrase_loop:bash")
  end

  it "keys a subjectless signal as its kind alone" do
    expect(described_class.new(kind: :cache_rewrites, subject: nil, evidence: []).key).to eq("cache_rewrites")
  end

  it "keys a rephrase_loop whose tool could not be recovered as unknown" do
    signal = described_class.new(kind: :rephrase_loop, subject: "unknown", evidence: ["d-t8"])

    expect(signal.key).to eq("rephrase_loop:unknown")
  end

  it "names the five kinds the report folds" do
    expect(described_class::KINDS).to eq(%i[rephrase_loop tool_steering cache_rewrites cache_waste unbacked_claim])
  end

  it "refuses a kind outside KINDS" do
    expect { described_class.new(kind: :vibes, subject: nil, evidence: []) }.to raise_error(ArgumentError, /vibes/)
  end

  it "freezes its evidence so the value stays Ractor-shareable" do
    signal = described_class.new(kind: :cache_waste, subject: nil, evidence: ["d-a"])

    expect(Ractor.shareable?(signal)).to be(true)
  end
end
