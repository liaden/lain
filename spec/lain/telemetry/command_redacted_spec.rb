# frozen_string_literal: true

require "json"

# What a masked bash result leaves in the Journal.
RSpec.describe Lain::Telemetry::CommandRedacted do
  subject(:event) { described_class.new(tool_use_id: "tu_9", regions: 2) }

  it "carries the tool_use_id and the count of masked spans" do
    expect(event).to have_attributes(tool_use_id: "tu_9", regions: 2, prior: 0)
  end

  it "carries the count of placeholders already present" do
    expect(described_class.new(tool_use_id: "tu_9", regions: 2, prior: 3)).to have_attributes(regions: 2, prior: 3)
  end

  it "is a frozen value object, shareable even from mutable Strings" do
    expect(described_class.new(tool_use_id: +"tu_9", regions: 2)).to be_deeply_frozen
  end

  it "journals as a command_redacted record holding counts only" do
    expect(event.to_journal).to eq("type" => "command_redacted", "tool_use_id" => "tu_9", "regions" => 2,
                                   "prior" => 0, "arms" => [])
    expect(JSON.parse(JSON.generate(event.to_journal))).to eq(event.to_journal)
  end

  it "rejects a count that is not a non-negative Integer" do
    [nil, -1, 1.5, { "leaked" => "bytes" }].each do |bad|
      expect { described_class.new(tool_use_id: "tu_9", regions: bad) }.to raise_error(ArgumentError, /regions/)
      expect { described_class.new(tool_use_id: "tu_9", regions: 1, prior: bad) }.to raise_error(ArgumentError, /prior/)
    end
  end

  it "prints its journal line, with prior defaulting to 0" do
    expect(JSON.generate(described_class.new(tool_use_id: "tu1", regions: 2, prior: 1).to_journal))
      .to eq('{"type":"command_redacted","tool_use_id":"tu1","regions":2,"prior":1,"arms":[]}')
    expect(JSON.generate(event.to_journal))
      .to eq('{"type":"command_redacted","tool_use_id":"tu_9","regions":2,"prior":0,"arms":[]}')
  end

  it "carries the detector arms that made its regions, deeply frozen" do
    arms = described_class.new(tool_use_id: +"tu_9", regions: 2, arms: [+"prefix", +"entropy"])

    expect(arms.arms).to eq(%w[prefix entropy])
    expect(arms).to be_deeply_frozen
    expect(arms.to_journal).to include("arms" => %w[prefix entropy])
  end

  it "interns the tool_use_id" do
    expect(described_class.new(tool_use_id: +"tu_9", regions: 1).tool_use_id)
      .to equal(described_class.new(tool_use_id: +"tu_9", regions: 1).tool_use_id)
  end
end
