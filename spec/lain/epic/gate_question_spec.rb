# frozen_string_literal: true

RSpec.describe Lain::Epic::GateQuestion do
  let(:reply) { "Reply approve or deny." }
  let(:gate) { described_class.new("Approve it? (a)\nchanges:\n- x\n#{reply}", kind: :gate, reply:) }

  it "is the question's own bytes, so every string consumer reads it as before" do
    expect(gate).to eq("Approve it? (a)\nchanges:\n- x\nReply approve or deny.")
  end

  it "names its kind and the reply it ends with" do
    expect([gate.gate_kind, gate.reply]).to eq([:gate, reply])
  end

  it "summarizes as its first line" do
    expect(gate.summary).to eq("Approve it? (a)")
  end

  it "keeps the reply out of the lines above it" do
    expect(gate.preface_lines).to eq(["Approve it? (a)", "changes:", "- x"])
  end

  it "has no preface lines when the reply shares the one line" do
    one = described_class.new("Approve it? #{reply}", kind: :gate, reply:)

    expect([one.summary, one.preface_lines]).to eq(["Approve it?", ["Approve it?"]])
  end

  it "is its whole text as the document /inbox shows" do
    expect(gate.document).to eq(gate)
  end

  it "refuses a kind other than gate or wave" do
    expect { described_class.new("q #{reply}", kind: :other, reply:) }.to raise_error(ArgumentError, /kind/)
  end

  it "refuses a reply the text does not end with" do
    expect { described_class.new("q", kind: :gate, reply:) }.to raise_error(ArgumentError, /reply/)
  end

  it "leads a longer question with a prefix and stays a gate" do
    again = gate.led("Nope, so nothing was decided.")

    expect(again).to start_with("Nope, so nothing was decided. Approve it?")
    expect([again.gate_kind, again.reply]).to eq([:gate, reply])
  end

  it "is frozen" do
    expect(gate).to be_frozen
  end
end
