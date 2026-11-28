# frozen_string_literal: true

RSpec.describe Lain::Telemetry::Escalation do
  let(:effect) { Lain::Effect::ToolCall.new(name: "bash", input: {}, tool_use_id: "tu_1") }
  let(:ruling) { Lain::Approval::Escalation::Ruling }
  let(:journal) { [] }

  def written = journal.sole

  it "journals under the escalation type" do
    expect(described_class.new(tool: "bash", tool_use_id: "tu_1", requester: "chat", rule: nil,
                               ruling: ruling.deny(rung: "gate", because: "no")).to_journal)
      .to include("type" => "escalation", "tool" => "bash", "tool_use_id" => "tu_1", "requester" => "chat")
  end

  [
    ["the gate", -> { _1.deny(rung: "config", because: "refused", final: true) }],
    ["a remembered denial", -> { _1.deny(rung: "remembered", because: "asked", authority: :human, said: "no") }],
    ["the judge", -> { _1.deny(rung: "judge", because: "unsure") }],
    ["the ladder", -> { _1.deny(rung: "ladder", because: "nothing answered", fault: true) }]
  ].each do |source, build|
    it "gives the ruling from #{source} one shape" do
      given = build.call(ruling)

      described_class.write(journal, given, effect)

      expect(written).to include("type" => "escalation", "tool" => "bash", "tool_use_id" => "tu_1",
                                 "requester" => Lain::Approval::Parked::Queue::REQUESTER.name, "rung" => given.rung,
                                 "verdict" => "deny", "authority" => given.authority.to_s)
    end
  end

  it "keeps the authority a remembered denial was given" do
    described_class.write(journal, ruling.deny(rung: "remembered", because: "b", authority: :human), effect)

    expect(written).to include("authority" => "human")
  end

  it "names the requester the call being made names" do
    Lain::CallContext.within(a_child_call(requester: "researcher")) do
      described_class.write(journal, ruling.deny(rung: "gate", because: "b"), effect)
    end

    expect(written).to include("requester" => "researcher")
  end

  it "prefers a requester it was given over the call's" do
    Lain::CallContext.within(a_child_call(requester: "researcher")) do
      described_class.write(journal, ruling.deny(rung: "gate", because: "b"), effect, requester: "fixed")
    end

    expect(written).to include("requester" => "fixed")
  end

  it "carries the rule the ruling names and leaves the key off when none" do
    described_class.write(journal, ruling.deny(rung: "gate", because: "b"), effect)

    expect(written).not_to have_key("rule")
  end

  it "carries extra fields, dropping the nil ones" do
    described_class.write(journal, ruling.deny(rung: "judge", because: "b"), effect, error: "boom", bar: nil)

    expect(written).to include("error" => "boom").and(satisfy { !_1.key?("bar") })
  end

  it "names the digest of the call's input, and never the input" do
    asked = Lain::Effect::ToolCall.new(name: "bash", input: { "command" => "rm -rf build" }, tool_use_id: "tu_1")

    described_class.write(journal, ruling.deny(rung: "gate", because: "b"), asked)

    expect(written).to include("input_digest" => Lain::Canonical.digest(asked.input))
    expect(written.to_json).not_to include("rm -rf build")
  end

  it "names the digest it computed, whatever input_digest a caller passes" do
    described_class.write(journal, ruling.deny(rung: "gate", because: "b"), effect, input_digest: "blake3:forged")

    expect(written).to include("input_digest" => Lain::Canonical.digest(effect.input))
  end

  it "writes to a Journal as one parseable record" do
    io = StringIO.new

    described_class.write(Lain::Journal.new(io:), ruling.deny(rung: "gate", because: "b"), effect)

    expect(Lain::Journal.records(io.string.lines, type: "escalation").sole).to include("tool" => "bash")
  end

  it "never raises when the journal does" do
    dead = Class.new { def <<(_entry) = raise(IOError, "the journal is gone") }.new

    expect { described_class.write(dead, ruling.deny(rung: "gate", because: "b"), effect) }.not_to raise_error
  end

  describe ".requester_of" do
    it "answers the name of the call's origin, else the main agent's" do
      child = a_child_call(requester: "researcher")

      expect([described_class.requester_of(child), described_class.requester_of,
              Lain::CallContext.within(child) { described_class.requester_of }])
        .to eq(["researcher", Lain::Approval::Parked::Queue::REQUESTER.name, "researcher"])
    end

    it "journals the name of a Requester value, never the value" do
      given = Lain::Requester.new(name: "dev", role: "dev", skill: "gherkin-tests")

      expect(described_class.requester_of(a_child_call(requester: given))).to eq("dev")
    end
  end
end
