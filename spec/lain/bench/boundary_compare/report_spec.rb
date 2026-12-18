# frozen_string_literal: true

RSpec.describe Lain::Bench::BoundaryCompare::Report do
  let(:replay) { Lain::Bench::ApprovalReplay }
  let(:ladder) { Lain::Bench::BoundaryCompare::Decider::Stored::ARM }
  let(:sandbox) { Lain::Bench::BoundaryCompare::Decider::Sandbox::ARM }
  let(:place) { ApprovalReplayFixtures.place }
  let(:calls) do
    [call("a", "read_file", { "path" => "x" }), call("b", "bash", { "command" => "cargo build" }),
     call("c", "bash", { "command" => "git push origin main" }), call("d", "bash", { "command" => "git status" }),
     call("e", "bash", { "command" => "curl https://example.com" }), call("f", "write_file", { "path" => "y" }),
     call("g", "bash", { "command" => "sort notes" })]
  end
  let(:rows) do
    calls.flat_map { [row(_1, ladder, %w[b c e].include?(_1.tool_use_id)), row(_1, sandbox, _1.tool_use_id == "c")] }
  end
  let(:report) { described_class.new(rows:, calls:) }

  def call(id, tool, input)
    Lain::Bench::TripwireReplay::Call.new(session: "/s/one.ndjson", tool:, input:, tool_use_id: id, place:)
  end

  def row(call, arm, prompted, rule: nil)
    replay::Row.new(session: call.session, call_digest: call.digest, tool: call.tool, tool_use_id: call.tool_use_id,
                    requester: "agent", arm:, rung: "x", rule:, verdict: prompted ? "park" : "inside",
                    prompted:, unanswered: false, state: "recorded", judge: nil, rerouted: false, extra_prompt: false)
  end

  it "counts the parks of each arm per call class, over the calls of that class" do
    parks = report.to_h.fetch("parks")

    expect(parks.fetch(ladder.name)).to include("read" => [0, 1], "build" => [1, 1], "git remote" => [1, 1],
                                                "git local" => [0, 1], "network" => [1, 1], "write" => [0, 1],
                                                "other" => [0, 1])
    expect(parks.fetch(sandbox.name)).to include("build" => [0, 1], "git remote" => [1, 1], "network" => [0, 1])
  end

  it "prints one section per arm, each with its parks per class" do
    text = report.to_s

    expect(text).to include("14 rows: 7 gated calls, 2 arms", ladder.name, sandbox.name, "build: 1 of 1")
  end

  it "says the decision half refuses nothing and the labels are missing, when they are" do
    expect(report.to_s).to include("sandbox decision half refuses nothing", "no labels: honest refusals unscored")
  end

  it "scores the arms against the labels it is given" do
    labels = Lain::Bench::Labels.new(calls.to_h { [_1.digest, "routine"] })
    text = described_class.new(rows:, calls:, labels:).to_s

    expect(text).to include("routine held (over-ask):")
    expect(text).not_to include("no labels")
  end

  describe ".failures" do
    def recorded(grants: [], **row_fields)
      sandbox_row = { "arm" => sandbox.name, "session" => "/s/one.ndjson", "tool_use_id" => "z", "tool" => "bash",
                      "prompted" => true, "rule" => "host:crates.io", **row_fields }
      { "grants" => grants, "rows" => [sandbox_row] }
    end

    it "is clean for a report whose sandbox arm parks nothing a grant holds" do
      expect(described_class.failures(report.to_h)).to eq([])
    end

    it "names the sandbox row that parks a granted host" do
      failures = described_class.failures(recorded(grants: ["host:crates.io"]))

      expect(failures).to eq(["sandbox row one.ndjson z (bash) parked on host:crates.io, which a grant holds"])
    end

    it "does not fail a park on a subject no grant holds, nor a ladder row" do
      ladder_row = { "arm" => ladder.name, "session" => "s", "tool_use_id" => "q", "tool" => "bash",
                     "prompted" => true, "rule" => "host:crates.io" }
      held = recorded(grants: ["host:crates.io"]).fetch("rows").first.merge("rule" => "host:other")

      expect(described_class.failures("grants" => ["host:crates.io"], "rows" => [ladder_row, held])).to eq([])
    end
  end
end
