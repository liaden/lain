# frozen_string_literal: true

require "json"

RSpec.describe Lain::Telemetry::Answer do
  def pending(**options)
    reads = [0.0]
    Lain::Approval::Parked::Queue::Pending.new(
      effect: Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => "make" }),
      identity: Lain::Requester.new(name: "the-agent"), clock: -> { reads.shift || 2.5 }, timeout: 300, **options
    ).bind(park: "park-1")
  end

  def answered(verdict = Lain::Approval::Verdict::Approve.new, surface: "line_editor", authority: :human, **options)
    pending(**options).tap { _1.decide(verdict, surface:, authority:) }
  end

  it "journals the park it answers, the verdict, the surface, who stood behind it and the latency" do
    record = described_class.of(answered)

    expect(record.to_journal).to include("type" => "answer", "park_id" => "park-1", "verdict" => "approve",
                                         "surface" => "line_editor", "answered_by" => "human", "latency" => 2.5)
  end

  it "names the scope once when a human answered y once" do
    record = described_class.of(answered(Lain::Approval::Verdict::Approve.new(scope: :once)))

    expect(record.to_journal).to include("scope" => "once")
  end

  it "names the project scope for a plain yes" do
    expect(described_class.of(answered).to_journal).to include("scope" => "project")
  end

  it "carries a denial's words as the reason, and an approval's as the note" do
    denied = described_class.of(answered(Lain::Approval::Verdict::Deny.new(note: "not that")))
    noted = described_class.of(answered(Lain::Approval::Verdict::Approve.new(note: "fine")))

    expect([denied.to_journal.slice("reason", "note"), noted.to_journal.slice("reason", "note")])
      .to eq([{ "reason" => "not that" }, { "note" => "fine" }])
  end

  it "names the grant a human's yes took, and none a refused row" do
    unable = Lain::Confine::Sandbox::Containment.unable("no bwrap")
    taken = described_class.of(answered(containment: unable))
    refused = described_class.of(answered(Lain::Approval::Verdict::Deny.new, containment: unable))

    expect([taken.to_journal["grant"], refused.to_journal.key?("grant")]).to eq([taken.grant, false])
    expect(taken.grant).to start_with("unconfined:")
  end

  it "signs a machine's answer automatic" do
    record = described_class.of(answered(authority: :automatic, surface: "judge"))

    expect(record.to_journal).to include("answered_by" => "automatic", "surface" => "judge")
  end

  it "refuses an answer to a park nobody named" do
    unnamed = pending.tap { _1.instance_variable_set(:@park, nil) }.tap { _1.decide(Lain::Approval::Verdict::Deny.new, surface: "s") }

    expect { described_class.of(unnamed) }.to raise_error(ArgumentError, /park_id/)
  end

  it "reads its own journal line back as the same record" do
    record = described_class.of(answered(Lain::Approval::Verdict::Approve.new(scope: :once, note: "ok")))

    expect(Lain::Telemetry.read(JSON.parse(JSON.generate(record.to_journal)))).to eq(record)
  end

  it "is deeply frozen" do
    expect(described_class.of(answered)).to be_deeply_frozen
  end
end
