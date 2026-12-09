# frozen_string_literal: true

# The record that a bash call left a stage running past its end.
RSpec.describe Lain::Telemetry::LeftRunning do
  subject(:record) { described_class.new(tool_use_id: "tu_bg", stage: "rails s") }

  it "journals byte for byte with every field set" do
    expect(JSON.generate(record.to_journal)).to eq('{"type":"left_running","tool_use_id":"tu_bg","stage":"rails s"}')
  end

  it "reads back as the record it was written from" do
    expect(Lain::Telemetry.read(JSON.parse(JSON.generate(record.to_journal)))).to eq(record)
  end

  it "is deeply frozen when built from mutable input" do
    expect(described_class.new(tool_use_id: +"tu_bg", stage: +"rails s")).to be_deeply_frozen
  end

  it "refuses a missing stage, naming it" do
    expect { described_class.new(tool_use_id: "tu_bg") }.to raise_error(ArgumentError, /stage/)
  end
end
