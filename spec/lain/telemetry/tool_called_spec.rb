# frozen_string_literal: true

require "json"
require "stringio"

RSpec.describe Lain::Telemetry::ToolCalled do
  def record(**over)
    described_class.new(tool_use_id: "tu_1", tool: "edit_file", summary: "lib/a.rb", phase: "start",
                        outcome: nil, seconds: nil, **over)
  end

  it "carries the call, its summary and where in the call it was sent" do
    expect(record).to have_attributes(tool_use_id: "tu_1", tool: "edit_file", summary: "lib/a.rb", phase: "start",
                                      outcome: nil, seconds: nil)
  end

  it "journals under its own type with every field" do
    expect(record(phase: "end", outcome: "ok", seconds: 0.4).to_journal)
      .to eq("type" => "tool_called", "tool_use_id" => "tu_1", "tool" => "edit_file", "summary" => "lib/a.rb",
             "phase" => "end", "outcome" => "ok", "seconds" => 0.4)
  end

  it "names no agent unless told, and journals no who then" do
    expect(record).to have_attributes(who: "")
    expect(record.to_journal).not_to have_key("who")
  end

  it "journals the agent that ran the call" do
    expect(record(who: "m0-review").to_journal).to include("who" => "m0-review")
  end

  it "names no spawn unless told, and journals no spawn then" do
    expect(record).to have_attributes(spawn: "")
    expect(record.to_journal).not_to have_key("spawn")
  end

  it "writes the one spawn the journal stamps, and reads it back from a file" do
    io = StringIO.new
    origin = Lain::CallContext::Origin.child(requester: "r", spawn: "ab12")
    call = Lain::CallContext.mint(turn: "d", index: 0, tool_use_id: "tu_1", origin:)
    Lain::CallContext.within(call) { Lain::Journal.new(io:).record(record(spawn: "ab12")) }

    line = JSON.parse(io.string)
    expect(line).to include("spawn" => "ab12", "call_id" => call.call_id)
    expect(Lain::Telemetry.read(line)).to eq(record(spawn: "ab12"))
  end

  it "is shareable across Ractors even when built from mutable strings" do
    expect(record(summary: +"lib/a.rb", tool: +"edit_file", tool_use_id: +"tu_1", phase: "end", outcome: +"ok",
                  seconds: 0.4)).to be_deeply_frozen
  end

  it "refuses a phase outside start and end" do
    expect { record(phase: "middle") }.to raise_error(ArgumentError, /phase/)
  end

  it "does not hold the caller's strings" do
    phase = +"end"
    expect(record(phase:).phase).not_to be(phase)
  end
end
