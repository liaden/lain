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

  describe Lain::Bench::BoundaryCompare::Decider::Ladder do
    let(:dir) { Dir.mktmpdir("lain-boundary-decider") }
    let(:rules_path) { File.join(ApprovalReplayFixtures::DIR, "rules_a.rb") }
    let(:script) do
      [ApprovalReplayFixtures::Scripted.new(id: "tu_1", tool: "bash", input: { "command" => "pwd" }),
       ApprovalReplayFixtures::Scripted.new(id: "tu_2", tool: "bash", input: { "command" => "cargo build" },
                                            answers: %i[approve])]
    end
    let(:calls) do
      path = ApprovalReplayFixtures.record(File.join(dir, "ask.ndjson"), script, approval: :ask,
                                                                                 policy: "blake3:#{"0" * 64}",
                                                                                 rules: rules_path)
      Lain::Bench::TripwireReplay::Call.joined(Lain::Journal.records(File.foreach(path)).to_a, session: path)
    end
    let(:ladder) do
      judge = replay::RecordedJudge.new
      rules, denied_tools = replay::Arm.new(approval: :ask, rules_path:, approver: :recorded).rules
      stack = replay::Stack.new(place:, arm: described_class::ARM, judge:, rules:, denied_tools:)
      described_class.new(stack:, judge:)
    end

    after { FileUtils.remove_entry(dir) }

    it "parks a build the recorded ladder parked, through the production stack" do
      row = ladder.decide(calls.fetch(1), place)

      expect([row.tool_use_id, row.prompted, row.arm]).to eq(["tu_2", true, described_class::ARM])
    end

    it "does not park a call the ladder settles without a person" do
      row = ladder.decide(calls.first, place)

      expect([row.tool_use_id, row.prompted, row.unanswered]).to eq(["tu_1", false, false])
    end

    describe "a command whose journal masked the account name" do
      let(:sent) { [] }
      let(:stack) do
        sent = self.sent
        dispatched = Struct.new(:records, :guessed).new([], false)
        session = ->(call) { (sent << call.input["command"]) && dispatched }
        Object.new.tap { |fake| fake.define_singleton_method(:session) { |**, &block| block.call(session) } }
      end
      let(:masked) { call("tu_m", "bash", { "command" => "ls /home/<lain:user>/.cargo/bin" }) }

      it "dispatches the command with the account read back, and keys its row by the call as journaled" do
        row = described_class.new(stack:, judge: replay::RecordedJudge.new).decide(masked, place)

        expect([sent, row.call_digest]).to eq([["ls /home/user/.cargo/bin"], masked.digest])
      end

      it "dispatches a home placeholder under the place's home, not the process's" do
        homed = call("tu_h", "bash", { "command" => "ls /home/<lain:home>/.cargo" })

        described_class.new(stack:, judge: replay::RecordedJudge.new).decide(homed, place)

        expect(sent).to eq(["ls /home/user/.cargo"])
      end

      it "dispatches a literal redirect as written" do
        redirect = call("tu_r", "bash", { "command" => "sort </dev/null >/opt/out.txt" })

        described_class.new(stack:, judge: replay::RecordedJudge.new).decide(redirect, place)

        expect(sent).to eq(["sort </dev/null >/opt/out.txt"])
      end
    end

    it "decides each call from its own recorded answers, one call after another" do
      rows = calls.map { ladder.decide(_1, place) }

      expect(rows.map(&:prompted)).to eq([false, true])
    end
  end
end
