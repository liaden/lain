# frozen_string_literal: true

require "fileutils"
require "tmpdir"

# Drives real git in a throwaway repository: the parent checkout stands on
# main, and workers' commits are anchored where a handback anchors them.
RSpec.describe Lain::Isolation::CandidateDesk, :seam do
  include HeldParentLock

  around do |example|
    Dir.mktmpdir("lain-candidate-desk") do |repo|
      Dir.mktmpdir("lain-candidate-state") do |state|
        @repo = File.realpath(repo)
        @state = File.realpath(state)
        SeedRepo.into(@repo, { "f" => "a\nb\nc\n", "h" => "x\n" })
        example.run
      end
    end
  end

  let(:queue_class) { Lain::Isolation::LandingQueue }
  let(:branch) { "main" }
  let(:journal) { [] }
  let(:verified) { [] }
  let(:verify) { passing }
  let(:paths) { Lain::Paths.new(env: SpecHome.env({ "XDG_RUNTIME_DIR" => @state, "XDG_STATE_HOME" => @state })) }
  let(:base) { Lain::Isolation::WorkingBranch.new(branch, repo_root: @repo, git: Lain::Isolation::Checkout.new(@repo)) }
  let(:desk) do
    described_class.new(
      repo_root: @repo, base:, journal:, strategy: Lain::Isolation::MergeStrategy::DEFAULT,
      home: Lain::Isolation::MergeCoordinator::Home.for(repo_root: @repo, branch:),
      checkout: Lain::Isolation::VerifyCheckout.for(repo_root: @repo, branch:, paths:, keep: []),
      shell_out_factory: Lain::Shell::Out.public_method(:new)
    )
  end
  let(:queue) { queue_class.new(repo_root: @repo, base:, desk:, verify:) }

  def passing = verdict(:passed)

  def verdict(outcome, detail: "", &before)
    lambda do |candidate|
      verified << { candidate:, merging: merging? }
      before&.call(candidate)
      queue_class::Verification.new(outcome:, tip: candidate.sha, detail:)
    end
  end

  def git_in(dir, *) = SeedRepo.git(dir, *).stdout.strip

  def tip(name = branch) = seed_git(@repo, "rev-parse", "refs/heads/#{name}")

  # Scrubbed as the subject scrubs, and answering a nonzero exit rather than raising.
  def asked?(*args)
    Lain::Shell::Out.new("git", "-C", @repo, *args, environment: Lain::GitEnv::SCRUB)
                    .run_command.exitstatus.zero?
  end

  def contains?(sha, name = branch) = asked?("merge-base", "--is-ancestor", sha, "refs/heads/#{name}")

  def merging? = asked?("rev-parse", "--verify", "--quiet", "MERGE_HEAD")

  def candidate_refs = seed_git(@repo, "for-each-ref", "--format=%(refname)", "refs/lain/candidate/")

  def handbacks = journal.grep(Lain::Telemetry::Handback)

  def commit_in(dir, name, body)
    File.write(File.join(dir, name), body)
    git_in(dir, "add", name)
    git_in(dir, "commit", "-q", "-m", "#{name} in #{File.basename(dir)}")
    git_in(dir, "rev-parse", "HEAD")
  end

  # A worker's committed work, cut from `from` and anchored under the ref a
  # handback would write, with the parent put back where it stood.
  def worker(id, from: tip, **files)
    standing = seed_git(@repo, "branch", "--show-current")
    seed_git(@repo, "switch", "-q", "--detach", from)
    files.each { |path, body| File.write(File.join(@repo, path.to_s), body) }
    seed_git(@repo, "add", *files.keys.map(&:to_s))
    seed_git(@repo, "commit", "-q", "-m", "#{id} work")
    sha = seed_git(@repo, "rev-parse", "HEAD")
    ref = Lain::Isolation::Worktree::Handback::Naming.new(id).ref
    seed_git(@repo, "update-ref", ref, sha)
    seed_git(@repo, "switch", "-q", standing)
    queue_class::Worker.new(id:, ref:, sha:)
  end

  describe "a green batch" do
    it "fast-forwards main once to a commit holding both workers, never merging in the parent" do
      older = tip
      at_t = commit_in(@repo, "h", "moved on\n")
      w1 = worker("w1", from: older, f: "a\nB1\nc\n")
      w2 = worker("w2", from: older, g: "new\n")

      result = queue.call([w1, w2])

      expect([contains?(w1.sha), contains?(w2.sha), contains?(at_t)]).to eq([true, true, true])
      expect(verified.map { |each| [each[:candidate].sha, each[:merging]] }).to eq([[tip, false]])
      expect(verified.first[:candidate].path).not_to eq(@repo)
      expect([merging?, seed_git(@repo, "status", "--porcelain"),
              seed_git(@repo, "rev-parse", "HEAD")]).to eq([false, "", tip])
      expect(handbacks.map { |record| [record.worker_key, record.outcome, record.ref] })
        .to eq([[Lain::Isolation::Worktree::Handback::Naming.new("w1").key, :merged, w1.ref],
                [Lain::Isolation::Worktree::Handback::Naming.new("w2").key, :merged, w2.ref]])
      expect([result.report("w1").kind, result.report("w2").kind, result.stale_tip]).to eq([:merged, :merged, false])
      expect(candidate_refs).to eq("")
    end

    it "fast-forwards whatever the repository's merge config says" do
      seed_git(@repo, "config", "branch.main.mergeOptions", "--squash")
      seed_git(@repo, "config", "merge.verifySignatures", "true")
      w1 = worker("w1", f: "a\nB1\nc\n")

      result = queue.call([w1])

      expect([tip, result.report("w1").kind, handbacks.size]).to eq([verified.first[:candidate].sha, :merged, 1])
    end

    it "waits on the parent checkout's lock to move the branch, telling the notice who holds it" do
      stub_const("Lain::Isolation::ParentLock::PATIENCE", 0.1)
      w1 = worker("w1", f: "a\nB1\nc\n")
      told = []
      waiting = queue_class.new(repo_root: @repo, base:, desk:, verify:, notice: ->(text) { told << text })
      landing = nil

      while_held_elsewhere(@repo) do |pid|
        landing = Thread.new { waiting.call([w1]) }
        expect(landing.join(0.5)).to be_nil
        expect([verified.size, contains?(w1.sha), told.join]).to match([1, false, a_string_including(pid.to_s)])
      end

      expect([landing.value.report("w1").kind, contains?(w1.sha)]).to eq([:merged, true])
    end

    it "lands under the default skipped verification, since nothing configured is not a failure" do
      w1 = worker("w1", f: "a\nB1\nc\n")

      result = queue_class.new(repo_root: @repo, base:, desk:).call([w1])

      expect([contains?(w1.sha), result.verification.outcome, handbacks.map(&:fast_forward)])
        .to eq([true, :skipped, [true]])
    end
  end

  describe "a red batch" do
    let(:verify) { verdict(:failed, detail: "3 examples failed") }

    it "leaves the branch and the journal untouched, and both reports say verification failed" do
      at_t = tip
      w1 = worker("w1", f: "a\nB1\nc\n")
      w2 = worker("w2", g: "new\n")

      result = queue.call([w1, w2])

      expect([tip, handbacks, candidate_refs]).to eq([at_t, [], ""])
      expect([result.report("w1"), result.report("w2")])
        .to all(have_attributes(kind: :declined, detail: a_string_including("3 examples failed")))
      expect(seed_git(@repo, "rev-parse", w1.ref)).to eq(w1.sha)
    end
  end

  describe "a commit landing on the branch during verification" do
    let(:verify) { verdict(:passed) { commit_in(@repo, "k", "racing\n") } }

    it "is caught, not overwritten, and the result says stale_tip" do
      w1 = worker("w1", f: "a\nB1\nc\n")

      result = queue.call([w1])

      expect(seed_git(@repo, "log", "-1", "--format=%s", branch)).to eq("k in #{File.basename(@repo)}")
      expect([contains?(w1.sha), result.stale_tip, handbacks, candidate_refs]).to eq([false, true, [], ""])
    end
  end

  describe "a branch moved backward during verification" do
    let(:verify) { verdict(:passed) { seed_git(@repo, "reset", "-q", "--hard", "HEAD~1") } }

    it "is stale, and the candidate is not landed over the rewind" do
      commit_in(@repo, "h", "moved on\n")
      w1 = worker("w1", f: "a\nB1\nc\n")

      result = queue.call([w1])

      expect([contains?(w1.sha), result.stale_tip, handbacks, candidate_refs]).to eq([false, true, [], ""])
    end
  end

  describe "a dirty parent file the candidate writes" do
    it "declines the batch naming only that file, and raises nothing" do
      at_t = tip
      w1 = worker("w1", f: "a\nB1\nc\n", g: "new\n")
      File.write(File.join(@repo, "f"), "edited by hand\n")
      File.write(File.join(@repo, "h"), "also edited\n")

      result = queue.call([w1])

      expect(result.report("w1"))
        .to have_attributes(kind: :declined, detail: a_string_ending_with("where the batch writes: f"))
      expect([tip, File.read(File.join(@repo, "f")), handbacks, result.stale_tip, candidate_refs])
        .to eq([at_t, "edited by hand\n", [], false, ""])
    end
  end

  describe "a staged rename of a file the candidate writes" do
    it "names the renamed-away path, not only its new name" do
      w1 = worker("w1", h: "y\n")
      seed_git(@repo, "mv", "h", "h2")

      result = queue.call([w1])

      expect(result.report("w1").detail).to end_with("where the batch writes: h")
    end
  end

  describe "a branch checked out in another worktree" do
    let(:branch) { "epic/demo" }

    it "fast-forwards that worktree and leaves the parent's HEAD and index alone" do
      seed_git(@repo, "branch", branch)
      landings = File.join(@state, "landings-demo")
      seed_git(@repo, "worktree", "add", "-q", landings, branch)
      w1 = worker("w1", from: tip, f: "a\nB1\nc\n")
      w2 = worker("w2", from: tip, g: "new\n")
      before = [seed_git(@repo, "symbolic-ref", "HEAD"), seed_git(@repo, "rev-parse", "HEAD"),
                seed_git(@repo, "ls-files", "-s")]

      queue.call([w1, w2])

      expect([git_in(landings, "rev-parse", "HEAD"), git_in(landings, "status", "--porcelain")]).to eq([tip, ""])
      expect([contains?(w1.sha), contains?(w2.sha)]).to eq([true, true])
      expect([seed_git(@repo, "symbolic-ref", "HEAD"), seed_git(@repo, "rev-parse", "HEAD"),
              seed_git(@repo, "ls-files", "-s")]).to eq(before)
      expect(candidate_refs).to eq("")
    end
  end

  describe "a lock given to the desk" do
    let(:given) do
      Class.new do
        attr_reader :held

        def initialize = @held = 0

        def hold(**)
          @held += 1
          yield
        end
      end.new
    end
    let(:desk) do
      described_class.new(
        repo_root: @repo, base:, journal:, strategy: Lain::Isolation::MergeStrategy::DEFAULT, lock: given,
        home: Lain::Isolation::MergeCoordinator::Home.for(repo_root: @repo, branch:),
        checkout: Lain::Isolation::VerifyCheckout.for(repo_root: @repo, branch:, paths:, keep: []),
        shell_out_factory: Lain::Shell::Out.public_method(:new)
      )
    end

    it "is the one the queue holds, and the drain lock stays free" do
      w1 = worker("w1", g: "new\n")
      drain_free = []
      verify = verdict(:passed) do
        drain_free << Lain::Isolation::MergeCoordinator::Home.for(repo_root: @repo, branch:).drain_lock.try { nil }
      end

      queue_class.new(repo_root: @repo, base:, desk:, verify:).call([w1])

      expect([given.held, drain_free, contains?(w1.sha)]).to eq([1, [true], true])
    end
  end

  describe "a branch checked out nowhere" do
    let(:branch) { "side" }

    it "moves by compare-and-swap" do
      seed_git(@repo, "branch", branch)
      w1 = worker("w1", from: tip, f: "a\nB1\nc\n")
      w2 = worker("w2", from: tip, g: "new\n")

      queue.call([w1, w2])

      expect([tip, candidate_refs]).to eq([verified.first[:candidate].sha, ""])
      expect([contains?(w1.sha), contains?(w2.sha)]).to eq([true, true])
    end

    context "when another writer moves it during verification" do
      let(:verify) do
        verdict(:passed) do
          racing = seed_git(@repo, "commit-tree", "#{branch}^{tree}", "-p", branch, "-m", "racing")
          seed_git(@repo, "update-ref", "refs/heads/#{branch}", racing)
        end
      end

      it "loses the compare-and-swap and says stale_tip" do
        seed_git(@repo, "branch", branch)
        w1 = worker("w1", from: tip, f: "a\nB1\nc\n")

        result = queue.call([w1])

        expect(seed_git(@repo, "log", "-1", "--format=%s", branch)).to eq("racing")
        expect([contains?(w1.sha), result.stale_tip, handbacks, candidate_refs]).to eq([false, true, [], ""])
      end
    end

    context "when a deleted worktree is still listed as holding it" do
      let(:gone) { File.join(@state, "gone") }
      let(:listed) { [] }
      let(:verify) do
        verdict(:passed) do
          FileUtils.rm_rf(gone)
          listed << seed_git(@repo, "worktree", "list", "--porcelain")
        end
      end

      it "counts the prunable entry as holding nothing, and moves by compare-and-swap" do
        seed_git(@repo, "branch", branch)
        seed_git(@repo, "worktree", "add", "-q", gone, branch)
        w1 = worker("w1", from: tip, f: "a\nB1\nc\n")

        result = queue.call([w1])

        expect(listed.first).to include("branch refs/heads/#{branch}\nprunable")
        expect([tip, result.report("w1").kind, candidate_refs]).to eq([verified.first[:candidate].sha, :merged, ""])
      end
    end
  end

  describe "the tip a merged report was landed onto" do
    it "names the branch tip for a fast-forward, and the candidate's head for a clean merge after it" do
      started = tip
      w1 = worker("w1", f: "a\nB1\nc\n")
      w2 = worker("w2", from: started, g: "new\n")

      result = queue.call([w1, w2])

      expect([result.report("w1").fast_forward, result.report("w1").base]).to eq([true, started])
      expect([result.report("w2").fast_forward, result.report("w2").base]).to eq([false, w1.sha])
    end

    it "names no base on a report that did not land" do
      w1 = worker("w1", f: "a\nB1\nc\n")
      queue.call([w1])

      expect(queue.call([w1]).report("w1").base).to be_nil
    end
  end

  describe "a join under a hostile global config" do
    it "commits the joined tree as the repository's identity, unsigned" do
      w1 = worker("w1", f: "a\nB1\nc\n")
      w2 = worker("w2", g: "new\n")
      probe = queue_class::Probe.new(parent: Lain::Isolation::Checkout.new(@repo),
                                     strategy: Lain::Isolation::MergeStrategy::DEFAULT)
      marker = File.join(@state, "global-hook-ran")

      joined = IsolatedGitConfig.hostile(path_for_marker: marker) do
        desk.ready!
        desk.merge(w1, probe.call(desk.tip, w1.sha))
        desk.merge(w2, probe.call(desk.tip, w2.sha))
      end

      expect([joined.kind, joined.fast_forward]).to eq([:merged, false])
      line = seed_git(@repo, "log", "-1", "--format=%an|%ae|%cn|%ce|%G?", joined.sha)
      expect(line).to eq("Test|test@example.com|Test|test@example.com|N")
    end
  end

  describe "every git call that writes history" do
    let(:spawned) { [] }
    let(:desk) do
      recording = lambda do |*argv, **options|
        spawned << argv
        Lain::Shell::Out.new(*argv, **options)
      end
      described_class.new(
        repo_root: @repo, base:, journal:, strategy: Lain::Isolation::MergeStrategy::DEFAULT,
        home: Lain::Isolation::MergeCoordinator::Home.for(repo_root: @repo, branch:),
        checkout: Lain::Isolation::VerifyCheckout.for(repo_root: @repo, branch:, paths:, keep: []),
        shell_out_factory: recording
      )
    end

    writing = %w[commit-tree merge update-ref].freeze

    define_method(:writes) do
      spawned.filter_map do |argv|
        pins = argv.each_cons(2).filter_map { |flag, pin| pin if flag == "-c" }
        verb = argv.find { |word| writing.include?(word) }
        [verb, pins] if verb
      end
    end

    def land_two
      queue.call([worker("w1", f: "a\nB1\nc\n"), worker("w2", g: "new\n")])
      writes.group_by(&:first).transform_values { |calls| calls.map(&:last) }
    end

    def pinned?(by_verb, verb)
      wanted = %w[user.name=Test user.email=test@example.com]
      by_verb.fetch(verb).all? { |pins| (wanted - pins).empty? }
    end

    it "pins the identity on the join and the fast-forward in the checkout holding the branch" do
      by_verb = land_two

      expect(by_verb.keys).to include("commit-tree", "merge", "update-ref")
      expect(by_verb.keys.map { pinned?(by_verb, _1) }).to all(be(true))
    end

    it "pins the identity on the compare-and-swap of a branch checked out nowhere" do
      seed_git(@repo, "branch", "side")
      swapped = Lain::Isolation::WorkingBranch.new("side", repo_root: @repo, git: Lain::Isolation::Checkout.new(@repo))
      swapping = described_class.new(
        repo_root: @repo, base: swapped, journal:, strategy: Lain::Isolation::MergeStrategy::DEFAULT,
        home: Lain::Isolation::MergeCoordinator::Home.for(repo_root: @repo, branch: "side"),
        checkout: Lain::Isolation::VerifyCheckout.for(repo_root: @repo, branch: "side", paths:, keep: []),
        shell_out_factory: ->(*argv, **options) { spawned << argv and Lain::Shell::Out.new(*argv, **options) }
      )

      queue_class.new(repo_root: @repo, base: swapped, desk: swapping, verify:).call([worker("w1", g: "new\n")])

      swap = spawned.find { |argv| argv.include?("update-ref") && argv.include?("refs/heads/side") }
      pins = swap.each_cons(2).filter_map { |flag, pin| pin if flag == "-c" }
      expect(pins).to include("user.name=Test", "user.email=test@example.com")
    end
  end

  describe "a verdict taken against another tip" do
    it "is refused rather than landing a wrong tree" do
      w1 = worker("w1", f: "a\nB1\nc\n")
      w2 = worker("w2", g: "new\n")
      probe = queue_class::Probe.new(parent: Lain::Isolation::Checkout.new(@repo),
                                     strategy: Lain::Isolation::MergeStrategy::DEFAULT)
      stale = probe.call(tip, w1.sha)
      desk.ready!
      desk.merge(w2, probe.call(desk.tip, w2.sha))

      expect { desk.merge(w1, stale) }.to raise_error(ArgumentError, /taken against/)
    end

    it "is refused when it says neither fast_forward nor clean" do
      desk.ready!
      landed = queue_class::Probe::Probed.new(verdict: :landed, paths: [], detail: "", tree: "", tip: desk.tip)

      expect { desk.merge(worker("w1", f: "x\n"), landed) }.to raise_error(ArgumentError, /fast_forward or clean/)
    end
  end

  describe "a clean merge git cannot write" do
    let(:desk) do
      refusing = lambda do |*argv, **options|
        Lain::Shell::Out.new(*(argv.include?("commit-tree") ? ["sh", "-c", "exit 1"] : argv), **options)
      end
      described_class.new(
        repo_root: @repo, base:, journal:, strategy: Lain::Isolation::MergeStrategy::DEFAULT,
        home: Lain::Isolation::MergeCoordinator::Home.for(repo_root: @repo, branch:),
        checkout: Lain::Isolation::VerifyCheckout.for(repo_root: @repo, branch:, paths:, keep: []),
        shell_out_factory: refusing
      )
    end

    it "reports the worker failed, landing the rest" do
      w1 = worker("w1", f: "a\nB1\nc\n")
      w2 = worker("w2", g: "new\n")

      result = queue.call([w1, w2])

      expect([result.report("w1").kind, result.report("w2").kind, contains?(w1.sha), contains?(w2.sha)])
        .to eq([:merged, :failed, true, false])
    end
  end

  describe "a worktree listing git cannot produce" do
    let(:desk) do
      blind = lambda do |*argv, **options|
        listing = argv.each_cons(2).include?(%w[worktree list])
        Lain::Shell::Out.new(*(listing ? ["sh", "-c", "echo no admin dir >&2; exit 128"] : argv), **options)
      end
      described_class.new(
        repo_root: @repo, base:, journal:, strategy: Lain::Isolation::MergeStrategy::DEFAULT,
        home: Lain::Isolation::MergeCoordinator::Home.for(repo_root: @repo, branch:),
        checkout: Lain::Isolation::VerifyCheckout.for(repo_root: @repo, branch:, paths:, keep: []),
        shell_out_factory: blind
      )
    end

    it "declines the batch rather than moving a branch it cannot place, and the branch stays" do
      before = tip
      w1 = worker("w1", f: "a\nB1\nc\n")

      result = queue.call([w1])

      expect([result.report("w1").kind, tip]).to eq([:declined, before])
      expect(result.report("w1").detail).to match(/not moved.*no admin dir/m)
    end
  end

  describe "a conflicting worker" do
    it "is skipped and the rest still land, its work on its ref" do
      commit_in(@repo, "f", "a\nTIP\nc\n")
      w1 = worker("w1", from: "HEAD~1", f: "a\nB1\nc\n")
      w2 = worker("w2", g: "new\n")

      result = queue.call([w1, w2])

      expect([contains?(w2.sha), contains?(w1.sha)]).to eq([true, false])
      expect(result.report("w1")).to have_attributes(kind: :conflicted, paths: ["f"], ref: w1.ref)
      expect(seed_git(@repo, "rev-parse", w1.ref)).to eq(w1.sha)
      expect([handbacks.map(&:worker_key), candidate_refs]).to eq([["w2"], ""])
    end
  end

  describe "a desk over a clone lain cut that a call then tampered with" do
    around do |example|
      @root = File.join(Lain::Paths.new.state_home, "worktrees", Lain::Paths.new.project_hash(@repo))
      FileUtils.mkdir_p(@root)
      example.run
    ensure
      FileUtils.rm_rf(@root) if @root
    end

    let(:clone) { File.join(@root, "a") }
    # Runs no git, so the refusal can only come from the desk's own checkout.
    let(:verify_tree) { instance_double(Lain::Isolation::VerifyCheckout, at: nil) }
    let(:cloned_desk) do
      described_class.new(
        repo_root: clone, journal:, strategy: Lain::Isolation::MergeStrategy::DEFAULT,
        base: Lain::Isolation::WorkingBranch.new(branch, repo_root: clone, git: Lain::Isolation::Checkout.of(clone)),
        home: Lain::Isolation::MergeCoordinator::Home.for(repo_root: clone, branch:),
        checkout: verify_tree, shell_out_factory: Lain::Shell::Out.public_method(:new)
      )
    end

    it "writes no candidate ref there, and says why by name" do
      Lain::Isolation::Clone::Registry.new(repo_root: @repo, root: @root,
                                           shell_out_factory: Lain::Shell::Out.public_method(:new))
                                      .add(clone, tip, reason: "held")
      SeedRepo.git(clone, "switch", "-q", "-c", branch)
      cloned_desk.ready!
      FileUtils.mkdir_p(File.join(clone, ".git", "modules"))

      expect { cloned_desk.candidate }.to raise_error(Lain::Error, /holds modules/)
    end
  end
end
