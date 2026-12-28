# frozen_string_literal: true

RSpec.describe Lain::Frontend::InputCodec do
  it "dumps a frame as 1 line which loads back as the same frame" do
    frame = { "v" => "note", "text" => "two\nlines", "generation" => 7 }

    line = described_class.dump(frame)

    expect(line).to end_with("\n")
    expect(line.count("\n")).to eq(1)
    expect(described_class.load(line)).to eq(frame)
  end

  it "loads JSON that is not an object as nil" do
    expect(described_class.load("[1]\n")).to be_nil
  end

  it "loads a half-written line as nil" do
    expect(described_class.load('{"v":"li')).to be_nil
  end

  it "loads nil, a read from a closed peer, as nil" do
    expect(described_class.load(nil)).to be_nil
  end
end
