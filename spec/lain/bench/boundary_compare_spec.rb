# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "tmpdir"

RSpec.describe Lain::Bench::BoundaryCompare do
  let(:fixtures) { ApprovalReplayFixtures::DIR }
  let(:sessions) { [File.join(fixtures, "ask.ndjson"), File.join(fixtures, "auto.ndjson")] }
  let(:labels) { Lain::Bench::ApprovalReplay::Score.labels_from(File.join(fixtures, "labels.jsonl")) }
  let(:project) { ApprovalReplayFixtures.place }
  let(:ladder) { described_class::Decider::Ladder::ARM }
  let(:sandbox) { described_class::Decider::Sandbox::ARM }

  def compare(paths = sessions, **rest) = described_class.asked(sessions: paths, project:, **rest)

  describe "both arms over one journal" do
    it "has one row per gated call per arm, over the calls the replay can decide" do
      compared = compare(labels:)
      replayable = Lain::Bench::ApprovalReplay.from_journals(sessions, arms: [], project:).replayable.size

      expect(compared.rows.size).to eq(replayable * 2)
      expect(compared.rows.group_by(&:arm).transform_values(&:size)).to eq(ladder => replayable, sandbox => replayable)
    end

    it "reports the parks per call class for each arm, scored against the labels" do
      text = compare(labels:).report.to_s

      expect(text).to include(ladder.name, sandbox.name, "parks per call class", "routine held (over-ask):")
    end
  end

  describe "an in-checkout build" do
    let(:dir) { Dir.mktmpdir("lain-boundary-compare") }
    let(:journal) do
      script = [ApprovalReplayFixtures::Scripted.new(id: "tu_1", tool: "bash", input: { "command" => "cargo build" },
                                                     answers: %i[approve])]
      ApprovalReplayFixtures.record(File.join(dir, "build.ndjson"), script, approval: :ask,
                                                                            policy: "blake3:#{"0" * 64}")
    end

    after { FileUtils.remove_entry(dir) }

    it "parks on the ladder and not in the sandbox" do
      parked = compare([journal]).rows.to_h { [_1.arm, _1.prompted] }

      expect(parked).to eq(ladder => true, sandbox => false)
    end
  end

  describe "bin/boundary-compare" do
    let(:dir) { Dir.mktmpdir("lain-boundary-bin") }
    let(:bin) { File.expand_path("../../../bin/boundary-compare", __dir__) }

    after { FileUtils.remove_entry(dir) }

    def run(*args)
      Open3.capture3({ "BOUNDARY_COMPARE_RECORDS" => dir }, RbConfig.ruby, bin, *args)
    end

    it "records a report and passes it" do
      out, err, status = run("--record", *sessions)
      recorded = Dir[File.join(dir, "*.json")]
      _, _, checked = run("--check")

      expect([status.success?, recorded.size, checked.success?]).to eq([true, 1, true]), err
      expect(out).to include("recorded")
    end

    it "records the grants it was given, so a park a grant holds fails the check it wrote" do
      script = [ApprovalReplayFixtures::Scripted.new(id: "tu_1", tool: "bash", input: { "command" => "git push" },
                                                     answers: %i[approve])]
      journal = ApprovalReplayFixtures.record(File.join(dir, "push.ndjson"), script, approval: :ask,
                                                                                     policy: "blake3:#{"0" * 64}")
      run("--record", "--grant", "danger:git push", journal)

      out, _, status = run("--check")

      expect([status.exitstatus, out]).to match([1, /FAIL .*tu_1.*danger:git push/])
    end

    it "exits 1 and names the row when the sandbox arm parks a granted host" do
      row = { "arm" => sandbox.name, "session" => "/s/one.ndjson", "tool_use_id" => "tu_9", "tool" => "bash",
              "prompted" => true, "rule" => "host:crates.io" }
      path = File.join(dir, "recorded.json")
      File.write(path, JSON.generate("grants" => ["host:crates.io"], "rows" => [row]))

      out, _, status = run("--check", path)

      expect([status.exitstatus, out]).to match([1, /FAIL .*tu_9.*host:crates.io/])
    end
  end
end
