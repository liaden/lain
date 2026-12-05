# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Gap do
  def probe_answering(**layers)
    instance_double(Lain::Confine::Probe).tap do |probe|
      allow(probe).to receive(:supports?) { |layer| layers.fetch(layer, true) }
    end
  end

  describe ".of" do
    it "is nil when bwrap and a private network both work" do
      expect(described_class.of(probe_answering)).to be_nil
    end

    it "names the missing user namespaces and both fixes when bwrap is unsupported" do
      gap = described_class.of(probe_answering(bwrap: false))

      expect(gap.reason).to eq("no user namespaces")
      expect(gap.refusal).to start_with("needs bwrap with user namespaces: run lain doctor")
      expect(gap.fixes.join("\n")).to match(/sysctl.*kernel\.apparmor_restrict_unprivileged_userns=0/)
      expect(gap.fixes.join("\n")).to match(/AppArmor profile.*userns/)
      expect(gap.fixes.size).to eq(2)
    end

    it "names the private network when only that is missing" do
      gap = described_class.of(probe_answering(private_net: false))

      expect(gap.reason).to eq("no private network")
      expect(gap.refusal).to include("needs bwrap with a private network: run lain doctor")
      expect(gap.refusal).not_to match(/user namespaces|sysctl|apparmor/i)
      expect(gap.fixes.size).to eq(2)
    end

    it "is nil without Landlock, an optional layer, and the probe's own journal names it" do
      journal = []
      fence = { "abi" => 0, "reap" => true, "rights" => {}, "skipped" => [], "private_net" => false }.to_json
      answers = { "bwrap" => ["", true], "lain-fence" => [fence, true], "strace" => ["strace 6.1", true] }
      probe = Lain::Confine::Probe.new(fence: "/x/lain-fence", journal:,
                                       bwrap: Lain::Confine::Bwrap.new(fence: "/x/lain-fence", bwrap: "/x/bwrap"),
                                       runner: ->(argv) { answers.fetch(File.basename(argv.first)) },
                                       ptrace_scope: -> { "1\n" })

      expect([described_class.of(probe), journal.map(&:capability)]).to eq([nil, [:landlock]])
    end
  end

  describe Lain::Sandbox::Gap::Missing do
    let(:gap) { described_class.new(reason: "no user namespaces", lead: "needs thing", fixes: %w[one two]) }

    it "refuses with its lead, the reason and each fix" do
      text = gap.refusal

      expect(text).to start_with("needs thing")
      expect(text).to include("no user namespaces", "one", "two")
    end

    it "asks the human with one sentence naming the command, and saying it runs unsandboxed and why" do
      sentence = gap.unsandboxed("rm -rf build")

      expect(sentence.lines.size).to eq(1)
      expect(sentence).to match(/rm -rf build.*unsandboxed.*no user namespaces/)
    end

    it "gives 2 commands 2 sentences" do
      expect(gap.unsandboxed("echo a")).not_to eq(gap.unsandboxed("echo b"))
    end

    it "digests the whole command and the reason, not what the sentence shows of it" do
      long = "echo #{"x" * 200} "

      expect(gap.digest("#{long}one")).not_to eq(gap.digest("#{long}two"))
      expect(gap.digest("echo a")).not_to eq(described_class.new(reason: "other", lead: "l",
                                                                 fixes: []).digest("echo a"))
    end

    it "shows the whole command, so 2 commands of one length sharing a long prefix give 2 rows" do
      prefix = "echo #{"x" * 150} "

      expect(gap.unsandboxed("#{prefix}one")).to include("#{prefix}one")
      expect(gap.unsandboxed("#{prefix}one")).not_to eq(gap.unsandboxed("#{prefix}two"))
    end

    it "tells one argv word from the same words split, in the digest and in the row" do
      whole = Lain::Shell::Term.of(["sh", "-c", "rm -rf ~"])
      split = Lain::Shell::Term.of(%w[sh -c rm -rf ~])

      expect(gap.digest(whole)).not_to eq(gap.digest(split))
      expect(gap.unsandboxed(whole)).not_to eq(gap.unsandboxed(split))
    end

    it "tells a pipe from 2 words, in the digest and in the row" do
      piped = Lain::Shell::Term.of(["a"], ["b"])
      plain = Lain::Shell::Term.of(%w[a b])

      expect(gap.digest(piped)).not_to eq(gap.digest(plain))
      expect(gap.unsandboxed(piped)).to include("a | b")
      expect(gap.unsandboxed(plain)).not_to include("a | b")
    end

    it "masks a secret the session knows but no detector recognises, in the row and in the digest's input" do
      known = "plainvalue-7731"

      expect(gap.unsandboxed("echo #{known}", secrets: [known])).not_to include(known)
      expect(gap.digest("echo #{known}", secrets: [known])).not_to eq(gap.digest("echo #{known}"))
    end

    it "tells a sequence from a pipe, in the digest and in the row" do
      stage = ->(*argv) { Lain::Shell::Term::Stage.new(argv:, discards: []) }
      line = ->(*stages) { Lain::Shell::Term::Pipeline.new(stages:) }
      sequence = Lain::Shell::Term.new(pipelines: [line.call(stage.call("a")), line.call(stage.call("b"))])
      piped = Lain::Shell::Term.of(["a"], ["b"])

      expect(gap.digest(sequence)).not_to eq(gap.digest(piped))
      expect(gap.unsandboxed(sequence)).to include("a && b")
      expect(gap.unsandboxed(piped)).not_to include("a && b")
    end

    it "tells a discarded stream from a shown one, in the digest and in the row" do
      quiet = Lain::Shell::Term.new(pipelines: [Lain::Shell::Term::Pipeline.new(
        stages: [Lain::Shell::Term::Stage.new(argv: ["ls"], discards: %i[stderr])]
      )])
      plain = Lain::Shell::Term.of(["ls"])

      expect(gap.digest(quiet)).not_to eq(gap.digest(plain))
      expect(gap.unsandboxed(quiet)).to include("ls 2>/dev/null")
      expect(gap.unsandboxed(plain)).not_to include(File::NULL)
    end

    it "quotes an embedded quote and an empty word so each stays one word" do
      expect(gap.unsandboxed(Lain::Shell::Term.of(["echo", "it's", ""]))).to include("echo 'it'\\''s' ''")
    end

    it "reads as one sentence with no question of its own, since the prompt adds one" do
      expect(gap.unsandboxed("echo a")).not_to end_with("?")
    end

    it "is quoted once on the real approval prompt, and the command stays readable" do
      journal = Lain::Journal.new(io: StringIO.new)
      queue = Lain::Approval::Parked::Queue.new(journal:)
      command = Lain::Shell::Term.of(["printf", "a b"], %w[grep a])
      decision = Lain::Approval::Parked::Queue::Decision.new(
        requester: Lain::Approval::Parked::Queue.identity_for, kind: "unsandboxed",
        summary: gap.unsandboxed(command), digest: gap.digest(command)
      )
      pending = Sync do |task|
        task.async { queue.ask_decision(decision, timeout: 0.05) }
        task.with_timeout(1) { queue.dequeue }
      end

      prompt = Lain::Frontend::ApprovalPolicy.prompt(pending)

      expect(prompt).to include(%(This bash call, printf 'a b' | grep a, runs unsandboxed))
      expect(prompt).not_to include("\\", '\"')
    end

    it "masks a secret in the command" do
      token = "ghp_#{"a1" * 18}"

      expect(gap.unsandboxed("curl -H 'Authorization: #{token}' x")).not_to include(token)
    end

    it "shows a term's words" do
      expect(gap.unsandboxed(Lain::Shell::Term.of(%w[ls -l]))).to include("ls -l")
    end
  end
end
