# frozen_string_literal: true

require "json"

RSpec.describe Lain::Telemetry::LeaveRequested do
  def record(**fields)
    described_class.new(tool_use_id: "tu_1", kind: :host_run_write, subject: ".git/hooks/pre-commit", refused: true,
                        **fields)
  end

  it "journals byte for byte" do
    expect(JSON.generate(record.to_journal)).to eq(
      '{"type":"leave_requested","tool_use_id":"tu_1","kind":"host_run_write",' \
      '"subject":".git/hooks/pre-commit","refused":true,"told":""}'
    )
  end

  it "carries what the chat was told, and reads it back" do
    said = record(told: ".git/hooks is a directory that runs later as the human")

    expect(Lain::Telemetry.read(JSON.parse(JSON.generate(said.to_journal)))).to eq(said)
  end

  it "reads back as the value it was written from" do
    line = JSON.parse(JSON.generate(record.to_journal))

    expect(Lain::Telemetry.read(line)).to eq(record)
  end

  it "journals a created name as not refused" do
    expect(record(refused: false).to_journal).to include("refused" => false)
  end

  it "is deeply frozen, whatever it was given" do
    expect(record(subject: +".envrc")).to be_deeply_frozen
  end

  it "refuses a record that names no subject, or whose refusal is neither true nor false" do
    expect { record(subject: nil) }.to raise_error(ArgumentError, /subject/)
    expect { record(refused: nil) }.to raise_error(ArgumentError, /refused/)
  end
end
