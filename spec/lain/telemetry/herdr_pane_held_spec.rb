# frozen_string_literal: true

require "json"

RSpec.describe Lain::Telemetry::HerdrPaneHeld do
  subject(:record) { described_class.new(pane: "w1:p7", holder: "claude") }

  it "carries the pane and the holder" do
    expect([record.pane, record.holder]).to eq(%w[w1:p7 claude])
  end

  it "journals byte for byte" do
    expect(JSON.generate(record.to_journal)).to eq('{"type":"herdr_pane_held","pane":"w1:p7","holder":"claude"}')
  end

  it "is deeply frozen when built from mutable input" do
    expect(described_class.new(pane: +"w1:p7", holder: +"claude")).to be_deeply_frozen
  end

  it "refuses a missing holder, naming it" do
    expect { described_class.new(pane: "w1:p7") }.to raise_error(ArgumentError, /holder/)
  end
end
