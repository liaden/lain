# frozen_string_literal: true

require "json"

RSpec.describe Lain::Telemetry::Park do
  def pending(command: "rm -rf build", **options)
    Lain::Approval::Parked::Queue::Pending.new(
      effect: Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => command }),
      identity: Lain::Requester.new(name: "the-agent"), clock: -> { 0.0 },
      wall: -> { Time.utc(2026, 11, 2, 9, 0, 0) }, timeout: 300, **options
    ).bind(park: "park-1")
  end

  def gate(**fields)
    described_class.gate(ref: "blake3:plan", summary: "Approve the plan?", epic_slug: "alpha", stage: "epic_plan",
                         **fields)
  end

  describe "a record written before the subject, spawn and foreign fields" do
    it "reads, with none of them" do
      old = { "type" => "park", "park_id" => "park-1", "kind" => "approval", "summary" => "grant",
              "subject" => { "type" => "decision", "decision" => "grant", "ref" => "d", "requester" => "agent" } }

      expect(Lain::Telemetry.read(old)).to have_attributes(grant_subject: nil, foreign: false, spawn: nil)
    end
  end

  describe ".approval" do
    subject(:record) { described_class.approval(pending, prompt: "the-agent asks: approve bash? [y/N] ") }

    it "journals one park naming its id, its kind and a call subject" do
      expect(record.to_journal).to include(
        "type" => "park", "park_id" => "park-1", "kind" => "approval",
        "subject" => include("type" => "call", "tool_use_id" => "tu_1", "tool" => "bash", "requester" => "the-agent"),
        "prompt" => "the-agent asks: approve bash? [y/N] "
      )
    end

    it "names the digest of the input and never the input" do
      subject_fields = record.to_journal.fetch("subject")

      expect(subject_fields).to include("input_digest" => Lain::Effect.input_digest("command" => "rm -rf build"))
      expect(subject_fields.values).not_to include("rm -rf build")
    end

    it "carries the deadline of its window and the notes of its reasons" do
      parked = described_class.approval(pending(notes: ["writes outside the checkout"]))

      expect([parked.deadline, parked.notes]).to eq(["2026-11-02T09:05:00Z", ["writes outside the checkout"]])
    end

    it "makes a park that names a grant a grant subject, carrying the grant's id" do
      parked = described_class.approval(pending(containment: Lain::Confine::Sandbox::Containment.unable("no bwrap")))

      expect(parked.to_journal.fetch("subject")).to include("type" => "grant", "grant" => parked.grant,
                                                            "tool_use_id" => "tu_1")
      expect(parked.grant).to start_with("unconfined:")
    end

    it "names the spawn a child's park belongs to, and leaves it out for the main chat" do
      child = described_class.approval(pending(spawn: "blake3:child"))

      expect([child.spawn, child.to_journal["spawn"]]).to eq(%w[blake3:child blake3:child])
      expect(record.to_journal).not_to have_key("spawn")
    end

    it "reads the call and spawn the queue captured at park time into the subject" do
      call = Lain::CallContext.new(call_id: "blake3:call", tool_use_id: "tu_1",
                                   origin: Lain::CallContext::Origin.child(requester: "kid", spawn: "blake3:s"))
      parked = Lain::CallContext.within(call) { described_class.approval(pending) }

      expect(parked.to_journal.fetch("subject")).to include("call_id" => "blake3:call")
    end

    it "refuses a pending the queue never named a park for" do
      bare = pending.dup.tap { _1.instance_variable_set(:@park, nil) }

      expect { described_class.approval(bare) }.to raise_error(ArgumentError, /park_id/)
    end
  end

  describe ".gate" do
    it "journals a gate subject holding the artifact, epic, stage and issue" do
      record = gate(issue_id: "i1", sha: "abc")

      expect(record.to_journal.fetch("subject"))
        .to eq("type" => "gate", "ref" => "blake3:plan", "epic_slug" => "alpha", "stage" => "epic_plan",
               "issue_id" => "i1", "sha" => "abc")
    end

    it "gives a live park and a deferred park of one artifact different ids" do
      expect(gate.park_id).not_to eq(gate(deferred: true).park_id)
    end

    it "journals a deferred gate and a wave's question key only when set" do
      expect(gate.to_journal).not_to include("deferred", "question_key")
      expect(gate(deferred: true, question_key: "blake3:wave").to_journal)
        .to include("deferred" => true, "question_key" => "blake3:wave")
    end
  end

  describe ".question" do
    it "journals a question subject and a null deadline, since no clock ends the wait" do
      record = described_class.question(ref: "blake3:q", summary: "Which branch?", requester: "reviewer")

      expect(record.to_journal).to include("kind" => "question", "deadline" => nil,
                                           "subject" => { "type" => "question", "ref" => "blake3:q",
                                                          "requester" => "reviewer" })
    end
  end

  describe "validation" do
    it "refuses a kind outside approval, gate and question" do
      expect { described_class.new(park_id: "p", kind: "tool", subject: { "type" => "call" }, summary: "s") }
        .to raise_error(ArgumentError, /kind/)
    end

    it "refuses a subject of another kind's shape" do
      expect do
        described_class.new(park_id: "p", kind: "gate", summary: "s", subject: { "type" => "question", "ref" => "r" })
      end.to raise_error(ArgumentError, /subject/)
    end

    it "refuses a gate that names nothing to wait on, or nothing to show" do
      expect { gate(ref: nil) }.to raise_error(ArgumentError, /ref/)
      expect { gate(summary: nil) }.to raise_error(ArgumentError, /summary/)
    end

    it "refuses a park with no id" do
      expect do
        described_class.new(park_id: nil, kind: "question", summary: "s",
                            subject: { "type" => "question", "ref" => "r" })
      end.to raise_error(ArgumentError, /park_id/)
    end
  end

  it "reads its own journal line back as the same record" do
    record = described_class.approval(pending, prompt: "ok? ")
    read = Lain::Telemetry.read(JSON.parse(JSON.generate(record.to_journal)))

    expect(read).to eq(record)
  end

  it "is deeply frozen and Ractor-shareable even when built from mutable strings" do
    record = described_class.gate(ref: +"blake3:plan", summary: +"Approve?", epic_slug: +"alpha", stage: +"epic_plan")

    expect(record).to be_deeply_frozen
  end

  describe ".deadline" do
    it "rounds a part second of the window up, so a deadline never reads earlier than the clock that enforces it" do
      expect(described_class.deadline(299.4, from: Time.utc(2026, 11, 2, 9))).to eq("2026-11-02T09:05:00Z")
    end
  end

  describe ".lead" do
    it "bounds a lead sentence to 120 characters" do
      lead = described_class.lead("#{"A" * 200}?")

      expect([lead.length, lead]).to match([120, end_with("...")])
    end
  end
end
