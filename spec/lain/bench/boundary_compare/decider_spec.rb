# frozen_string_literal: true

require "tmpdir"

RSpec.describe Lain::Bench::BoundaryCompare::Decider do
  let(:replay) { Lain::Bench::ApprovalReplay }
  let(:place) { ApprovalReplayFixtures.place }

  def call(id, tool, input, **rest)
    Lain::Bench::TripwireReplay::Call.new(session: "/s/probe.ndjson", tool:, input:, tool_use_id: id, place:, **rest)
  end

  def bash(id, command) = call(id, "bash", { "command" => command })

  describe Lain::Bench::BoundaryCompare::Decider::Sandbox do
    def decide(call, **options) = described_class.new(**options).decide(call, place)

    it "leaves an in-checkout build inside: not prompted, and no rule to name" do
      row = decide(bash("tu_1", "cargo build"))

      expect([row.rung, row.verdict, row.prompted, row.rule]).to eq(["sandbox", "inside", false, nil])
    end

    it "is a row of the shape the ladder's rows have, on the sandbox arm" do
      row = decide(bash("tu_1", "ls"))

      expect([row.class, row.arm, row.session, row.tool_use_id, row.tool])
        .to eq([replay::Row, described_class::ARM, "/s/probe.ndjson", "tu_1", "bash"])
      expect(row.call_digest).to eq(bash("tu_1", "ls").digest)
    end

    it "parks a push once, naming the danger it leaves by" do
      row = decide(bash("tu_2", "git push origin main"))

      expect([row.verdict, row.prompted, row.rule]).to eq(["park", true, "danger:git push"])
    end

    it "parks a write outside the checkout until a grant holds that subject" do
      command = bash("tu_3", "cp out.bin /opt/tools/out.bin")

      expect(decide(command).rule).to eq("write:/opt/tools/out.bin")
      expect(decide(command, grants: ["write:/opt/tools/out.bin"]).prompted).to be(false)
    end

    it "keeps a call that is not bash inside" do
      expect(decide(call("tu_4", "read_file", { "path" => ".env" })).prompted).to be(false)
    end

    it "parks a push whatever grant is held, since a push is asked every time" do
      expect(decide(bash("tu_5", "git push"), grants: ["danger:git push"]).rule).to eq("danger:git push")
    end

    it "parks the first leave no held grant covers" do
      command = bash("tu_6", "touch /opt/a /opt/b")

      expect(decide(command, grants: ["write:/opt/a"]).rule).to eq("write:/opt/b")
    end

    it "parks a push whose words it cannot place" do
      expect(decide(bash("tu_7", 'git push origin "$BRANCH"')).rule).to eq("danger:git push")
    end

    describe "a command whose journal masked the account name" do
      def decide_masked(command) = decide(bash("tu_m", command))

      it "reads the placeholder back under the place's home, not the process's" do
        expect(Dir.home).not_to eq(place.home)
        expect(decide_masked("cp out.bin /home/<lain:home>/.x/out.bin").rule).to eq("write:/home/user/.x/out.bin")
      end

      it "reads the placeholder back to the replay's account, so a read is not a write" do
        row = decide_masked("ls /home/<lain:user>/.cargo/bin 2>&1")

        expect([row.verdict, row.rule]).to eq(["inside", nil])
      end

      it "names a write by the path the session wrote" do
        row = decide_masked("cp out.bin /home/<lain:user>/.local/bin/out.bin")

        expect(row.rule).to eq("write:/home/user/.local/bin/out.bin")
      end

      it "still reads a literal redirect as a redirect" do
        row = decide_masked("sort </dev/null >/opt/out.txt")

        expect([row.verdict, row.rule]).to eq(["park", "write:/opt/out.txt"])
      end
    end

    it "reads the decision with the command rooted at the place and its home" do
      allow(Lain::Sandbox::Decision).to receive(:leaves).and_call_original

      decide(bash("tu_8", "make"))

      expect(Lain::Sandbox::Decision).to have_received(:leaves)
        .with(an_instance_of(Lain::Shell::Parse::Result), root: place.root, home: place.home)
    end
  end

  describe Lain::Bench::BoundaryCompare::Decider::Stored do
    let(:stored) do
      { "arm" => described_class::ARM.name, "session" => "runs/trial/probe.ndjson", "tool_use_id" => "tu_1",
        "prompted" => true, "verdict" => "park", "rung" => "surfaces", "rule" => "danger:git push" }
    end
    let(:baseline) { Lain::Bench::BoundaryCompare::LadderBaseline.new(rows: [stored]) }

    def decide(call) = described_class.new(baseline:).decide(call, place)

    it "answers with the stored row, in the shape every arm's rows have, keyed by the call as journaled" do
      row = decide(bash("tu_1", "git push"))

      expect([row.class, row.arm, row.prompted, row.verdict, row.rung, row.rule])
        .to eq([replay::Row, described_class::ARM, true, "park", "surfaces", "danger:git push"])
      expect(row.call_digest).to eq(bash("tu_1", "git push").digest)
    end

    it "says a call with no stored row was not recorded, unanswered and unprompted" do
      row = decide(bash("tu_2", "ls"))

      expect([row.verdict, row.prompted, row.unanswered]).to eq([described_class::NOT_RECORDED, false, true])
    end
  end
end
