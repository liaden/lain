# frozen_string_literal: true

require "fileutils"
require "tmpdir"

# `exe/lain` is a script, not a lib file; it guards its own `LainCLI.start`, so
# loading it here defines the Thor commands without running one.
load File.expand_path("../../../exe/lain", __dir__) unless defined?(LainCLI::Epic)

# `lain epic land ISSUE_ID [SLUG]` is the command boundary over
# {Lain::Forge::LocalLanding}: it finds the worker's anchored commit the
# implementation gate approved, lands it onto `epic/<slug>` in this checkout,
# and moves the issue to done. It pushes nothing; the epic reaches the remote
# once, through `lain epic finish`.
#
# Drives real git in a throwaway project that is its own repository, with the
# epic home and the session journals under a throwaway XDG state home.
RSpec.describe Lain::CLI::EpicLand, :seam do
  around do |example|
    Dir.mktmpdir do |tmp|
      @tmp = tmp
      SeedRepo.into(root, {})
      FileUtils.mkdir_p(sessions_dir)
      seed_git(root, "branch", "-M", "main")
      commit("app/models/order.rb" => "class Order\nend\n")
      seed_git(root, "switch", "-q", "-c", "epic/demo")
      write_layout
      write_epic
      example.run
    end
  end

  def root = @root ||= File.join(File.realpath(@tmp), "project")
  def state_home = File.join(@tmp, "state")
  def paths = @paths ||= Lain::Paths.new(env: { "XDG_STATE_HOME" => state_home, "HOME" => state_home })
  def config = Lain::Config.new(epics: Lain::Config::Epics.new(home: :xdg, gates: {}), isolation: @isolation || {})

  def verifying(*argv) = @isolation = { "verify" => argv }
  def sessions_dir = paths.filing_dir(root:)

  def home(slug = "demo") = Lain::Epic::Home.resolve(config:, paths:, root:, slug:)

  def issue(id) = Lain::Epic::Issue.new(id:, title: "the #{id} issue", status: "in_flight")
  def graph = Lain::Epic::Graph.new(issues: %w[a b c].map { |id| issue(id) })

  def write_epic
    home.write_epic(graph)
    %w[a b c].each { |id| home.issue(id).write("the prose for #{id}\n") }
  end

  # Untracked, so the parent checkout stays clean for the merge.
  def write_layout
    write_config(root, "tests preset: :rspec, source_roots: %w[app]\n", paths:)
  end

  def shell(*args)
    Lain::Shell::Out.new("git", "-C", root, *args,
                         environment: Lain::GitEnv::SCRUB).run_command
  end

  def commit(files)
    files.each do |path, body|
      FileUtils.mkdir_p(File.dirname(File.join(root, path)))
      File.write(File.join(root, path), body)
    end
    seed_git(root, "add", *files.keys)
    seed_git(root, "commit", "-q", "-m", "work on #{files.keys.join(", ")}")
    seed_git(root, "rev-parse", "HEAD")
  end

  def tip = seed_git(root, "rev-parse", "refs/heads/epic/demo")

  def contains?(sha) = shell("merge-base", "--is-ancestor", sha, "refs/heads/epic/demo").exitstatus.zero?

  # A worker's commit, anchored where a handback anchors it.
  def worker(id, files)
    seed_git(root, "switch", "-q", "--detach", tip)
    sha = commit(files)
    seed_git(root, "update-ref", Lain::Isolation::Worktree::Handback::Naming.new("issue.demo.#{id}.1").ref, sha)
    seed_git(root, "switch", "-q", "epic/demo")
    sha
  end

  def red_worker(id, attempt: 1)
    repo = root
    seed_git(repo, "switch", "-q", "--detach", tip)
    path = "spec/unit/models/order_spec.rb"
    FileUtils.mkdir_p(File.join(repo, File.dirname(path)))
    File.write(File.join(repo, path), "RSpec.describe Order do\nend\n")
    seed_git(repo, "add", path)
    seed_git(repo, "commit", "-q", "-m", Lain::Epic::RedCommit.subject(path, "c0ffee"))
    sha = seed_git(repo, "rev-parse", "HEAD")
    seed_git(repo, "update-ref", Lain::Isolation::Worktree::Handback::Naming.new("issue.demo.#{id}.#{attempt}").ref,
             sha)
    seed_git(repo, "switch", "-q", "epic/demo")
    sha
  end

  # --- the gate's records ----------------------------------------------------

  def session(*records, name: "fixture.ndjson", at: "2026-01-01T00:00:00Z")
    File.open(File.join(sessions_dir, name), "a") do |io|
      journal = Lain::Journal.new(io:, clock: -> { at })
      records.each { |record| journal.record(record) }
    end
  end

  def decision(stage, issue_id, digest, approved: true)
    Lain::Epic::GateDecision.new(artifact_digest: digest, epic_slug: "demo", stage:,
                                 verdict: Lain::Approval::Verdict.const_get(approved ? :Approve : :Deny).new,
                                 answered_by: "human", policy: "hands_off", latency: 0.0, issue_id:)
  end

  def plan_approval(issue_id, authored: "the prose for #{issue_id}\n")
    view = Lain::Epic::IssueView.new(issue: graph.fetch(issue_id), graph:, authored:)
    plan = Lain::Epic::Submission.issue_plan(view:, slug: "demo", issue_id:)
    decision("issue_plan", issue_id, plan.digest)
  end

  # The handback record a landing of the issue journals as it merges.
  def landed_record(issue_id, sha)
    Lain::Telemetry::Handback.new(worker_key: "demo/#{issue_id}", outcome: :merged, sha:, fast_forward: true,
                                  ref: Lain::Isolation::Worktree::Handback::Naming.new(issue_id).ref)
  end

  def implementation_approval(issue_id, sha, note: nil)
    Lain::Epic::GateDecision.new(
      artifact_digest: Lain::Epic::Submission.implementation(slug: "demo", issue_id:, digest: sha).digest,
      epic_slug: "demo", stage: "implementation", verdict: Lain::Approval::Verdict::Approve.new(note:),
      answered_by: "human", policy: "hands_off", latency: 0.0, issue_id:
    )
  end

  let(:calls) { [] }
  let(:recording) do
    lambda do |*argv, **options|
      calls << argv
      Lain::Shell::Out.new(*argv, **options)
    end
  end

  def command = described_class.new(root:, paths:, config:, shell_out_factory: recording)

  def journal_records
    Dir.children(sessions_dir).sort
       .flat_map { |name| Lain::Journal.records(File.foreach(File.join(sessions_dir, name))).to_a }
  end

  def progress = Lain::Epic::Progress.fold(journal_records, graph: home.read_epic, epic_slug: "demo")

  describe "an approved issue lands locally and is done" do
    it "puts the approved commit on epic/demo, moves the issue to done, and pushes nothing" do
      sha = worker("a", "README" => "a's work\n")
      session(plan_approval("a"), implementation_approval("a", sha))

      output = command.land("a", "demo")

      expect(contains?(sha)).to be(true)
      expect(progress.status("a")).to eq(Lain::Epic::DONE)
      expect(output).to include("landed a at #{sha} onto epic/demo", "a moved in_flight -> done", "nothing was pushed")
      expect(calls.flatten).not_to include("push")
    end
  end

  # The batch is built as a candidate commit and verified in a scratch
  # checkout, so nothing merges in a checkout anybody works in: epic/demo
  # moves by fast-forward, and only once the verify command has passed.
  describe "landing through a verified candidate" do
    def merges = calls.select { |argv| argv.include?("merge") }

    # A sibling landed after a's worker was cut, so the candidate is a merge
    # commit rather than a's own commit.
    def diverged_worker
      sha = worker("a", "README" => "a's work\n")
      commit("app/models/line.rb" => "class Line\nend\n")
      session(plan_approval("a"), implementation_approval("a", sha))
      sha
    end

    it "lands an approved issue only after its verify command passes, and the parent never merges" do
      verifying("sh", "-c", "exit 0")
      sha = diverged_worker

      output = command.land("a", "demo")

      expect(contains?(sha)).to be(true)
      expect(progress.status("a")).to eq(Lain::Epic::DONE)
      expect(output).to include("landed a at #{sha} onto epic/demo", "verification passed")
      expect(merges).to all(include("--ff-only"))
      expect(seed_git(root, "status", "--porcelain", "--untracked-files=no")).to eq("")
    end

    it "keeps the issue in flight and epic/demo where it was when the verify command fails" do
      verifying("sh", "-c", "exit 1")
      sha = diverged_worker
      before = tip

      output = command.land("a", "demo")

      expect(tip).to eq(before)
      expect(contains?(sha)).to be(false)
      expect(progress.status("a")).to eq("in_flight")
      expect(output).to include("nothing landed on epic/demo", "verification failed", "exited 1")
    end

    it "resumes a candidate landing that moved epic/demo and stopped before the transition, merging nothing" do
      sha = diverged_worker
      crashing = instance_double(Lain::Epic::Scribe)
      allow(crashing).to receive(:issue_moved).and_raise(Interrupt)
      allow(Lain::Epic::Scribe).to receive(:new).and_return(crashing)
      expect { command.land("a", "demo") }.to raise_error(Interrupt)
      landed = tip
      allow(Lain::Epic::Scribe).to receive(:new).and_call_original
      calls.clear

      output = command.resume("a", "demo")

      expect(contains?(sha)).to be(true)
      expect(progress.status("a")).to eq(Lain::Epic::DONE)
      expect(tip).to eq(landed)
      expect(calls.flatten).not_to include("merge", "commit-tree")
      expect(output).to include("resumed a at #{sha}")
    end

    # A drainer for epic/demo holds the branch's drain lock for its whole
    # batch, and a landing from the command line is one more batch.
    it "waits while a drainer holds epic/demo, names it, and lands once it lets go" do
      allow(Lain::FileLock).to receive(:new).and_wrap_original do |original, path, **options|
        original.call(path, **options, patience: 0.1)
      end
      sha = worker("a", "README" => "a's work\n")
      session(plan_approval("a"), implementation_approval("a", sha))
      drain = Lain::Isolation::MergeCoordinator::Home.for(repo_root: root, branch: "epic/demo").drain_lock
      held, holding = IO.pipe
      release, released = IO.pipe
      drainer = fork do
        [held, released].each(&:close)
        drain.hold do
          holding.puts(Process.pid)
          release.wait_readable(10)
        end
        exit!(0)
      end
      [holding, release].each(&:close)
      held.gets
      notices = []
      notice = lambda do |text|
        notices << text
        released.close
      end

      begin
        described_class.new(root:, paths:, config:, shell_out_factory: recording, notice:).land("a", "demo")
      ensure
        released.close unless released.closed?
        Process.wait(drainer)
      end

      expect(notices.size).to eq(1)
      expect(notices.first).to include("landing drain", "pid=#{drainer}")
      expect(contains?(sha)).to be(true)
    end
  end

  describe "an unapproved issue, or a misplaced test in the diff, blocks the landing" do
    it "refuses b naming the gate, refuses c listing the file and its right path, and leaves epic/demo alone" do
      worker("b", "README" => "b's work\n")
      c_sha = worker("c", "spec/order_extra_spec.rb" => "RSpec.describe Order do\nend\n")
      session(plan_approval("b"), plan_approval("c"), implementation_approval("c", c_sha))
      before = tip

      expect { command.land("b", "demo") }.to raise_error(Lain::Epic::Gate::NotApproved, /implementation gate/)
      expect { command.land("c", "demo") }.to raise_error(Lain::Forge::LocalLanding::MisplacedTests) { |error|
        expect(error.message).to include("spec/order_extra_spec.rb", "spec/unit/models/order_spec.rb")
      }
      expect(tip).to eq(before)
      expect(%w[b c].map { |id| progress.status(id) }).to all(eq("in_flight"))
    end

    it "refuses a red-only anchor, approved or not, naming no sha and moving nothing to done" do
      sha = red_worker("a")
      session(plan_approval("a"))
      before = tip

      expect { command.land("a", "demo") }.to raise_error(Lain::Epic::Gate::NotApproved) { |error|
        expect(error.message).to include("only the failing-test commit is anchored for issue a; re-run the issue")
        expect(error.message).not_to include(sha)
      }
      session(implementation_approval("a", sha))
      expect { command.land("a", "demo") }.to raise_error(Lain::Epic::Gate::NotApproved, /failing-test commit/)
      expect(tip).to eq(before)
      expect(progress.status("a")).to eq("in_flight")
    end

    it "says a parked implementation gate waits for sign-off rather than denying" do
      sha = worker("a", "README" => "a's work\n")
      parked = Lain::Epic::GateDecision.new(
        artifact_digest: Lain::Epic::Submission.implementation(slug: "demo", issue_id: "a", digest: sha).digest,
        epic_slug: "demo", stage: "implementation",
        verdict: Lain::Epic::GateDecision::Deferred.new, answered_by: "none", policy: "deferred",
        latency: 0.0, issue_id: "a"
      )
      session(plan_approval("a"), parked)

      expect { command.land("a", "demo") }.to raise_error(Lain::Epic::Gate::NotApproved) { |error|
        expect(error.message).to include("waits for sign-off", "lain epic queue")
        expect(error.message).not_to include("no worker commit is anchored")
      }
    end

    it "offers no sha of a denied first attempt when the re-run anchored only its failing-test commit" do
      old = worker("a", "README" => "attempt 1\n")
      denial = decision("implementation", "a",
                        Lain::Epic::Submission.implementation(slug: "demo", issue_id: "a", digest: old).digest,
                        approved: false)
      session(plan_approval("a"), denial)
      red_worker("a", attempt: 2)

      expect { command.land("a", "demo") }.to raise_error(Lain::Epic::Gate::NotApproved) { |error|
        expect(error.message).to include("re-run the issue")
        expect(error.message).not_to include(old)
      }
    end

    it "refuses an issue whose plan is not approved as it stands now" do
      sha = worker("a", "README" => "a's work\n")
      session(implementation_approval("a", sha))

      expect { command.land("a", "demo") }.to raise_error(Lain::CLI::EpicSubmit::PlanNotApproved, /issue_plan/)
      expect(contains?(sha)).to be(false)
    end
  end

  # Scenario: landing and finishing refuse over a torn sign-off too. A skipped
  # line is a decision nobody made, and this fold was never named in the list
  # of sign-off readers -- it is safe because refusing is the default.
  describe "a torn implementation sign-off" do
    it "refuses, naming the file and the line, and leaves epic/demo alone" do
      sha = worker("a", "README" => "a's work\n")
      session(plan_approval("a"), implementation_approval("a", sha))
      path = File.join(sessions_dir, "fixture.ndjson")
      lines = File.readlines(path)
      File.write(path, lines[0] + lines[1][0, lines[1].size / 2])
      before = tip

      expect { command.land("a", "demo") }
        .to raise_error(Lain::Journal::SessionJournals::Unreadable, /fixture\.ndjson.*line 2/)
      expect(tip).to eq(before)
      expect(contains?(sha)).to be(false)
    end
  end

  describe "a crash mid-landing resumes" do
    it "moves the issue to done and does not merge again" do
      sha = worker("a", "README" => "a's work\n")
      seed_git(root, "merge", "-q", "--ff-only", sha)
      session(plan_approval("a"), implementation_approval("a", sha), landed_record("a", sha))
      calls.clear

      output = command.resume("a", "demo")

      expect(progress.status("a")).to eq(Lain::Epic::DONE)
      expect(tip).to eq(sha)
      expect(calls.flatten).not_to include("merge")
      expect(output).to include("resumed a at #{sha}", "a moved in_flight -> done")
    end

    it "finds the landing a chat filed under the project root when run from a subdirectory, and merges nothing" do
      sub = File.join(root, "sub").tap { |dir| FileUtils.mkdir_p(dir) }
      sha = worker("a", "README" => "a's work\n")
      seed_git(root, "merge", "-q", "--ff-only", sha)
      filed = paths.filing_dir(root:)
      File.open(File.join(filed, "chat.ndjson"), "a") do |io|
        journal = Lain::Journal.new(io:, clock: -> { "2026-01-01T00:00:00Z" })
        [plan_approval("a"), implementation_approval("a", sha), landed_record("a", sha)].each { |r| journal.record(r) }
      end
      calls.clear

      output = Dir.chdir(sub) { command.resume("a", "demo") }

      expect(tip).to eq(sha)
      expect(calls.flatten).not_to include("merge")
      expect(output).to include("resumed a at #{sha}", "a moved in_flight -> done")
    end

    it "refuses a resume when nothing was ever merged, naming the issue" do
      sha = worker("a", "README" => "a's work\n")
      session(plan_approval("a"), implementation_approval("a", sha))

      expect { command.resume("a", "demo") }.to raise_error(Lain::Error, /does not hold issue a's approved commit/)
    end
  end

  # The parent checkout stands on main, as a human's chat usually does, and
  # lain's own checkout of epic/demo is where the landing merges.
  describe "landing with the parent checkout on another branch" do
    def landings_path = File.join(Lain::CLI::IsolationBackend.worktree_root(root, paths:), "landings", "demo")

    def landing_branch = Lain::Isolation::WorkingBranch.epic("demo", repo_root: root)

    def held_by_landings(&)
      seed_git(root, "switch", "-q", "main")
      Lain::CLI::EpicDriver::Factory::LandingCheckout.new(repo_root: root, path: landings_path, branch: landing_branch)
                                                     .cut.tap(&)
    end

    def listed(path)
      seed_git(root, "worktree", "list", "--porcelain").split("\n\n").find do |entry|
        entry.start_with?("worktree #{path}\n")
      end.to_s
    end

    # Only the landings checkout: the verify checkout stays locked between batches, for reuse.
    def lock_listed? = listed(landings_path).include?("locked")

    def verify_path = Lain::Isolation::VerifyCheckout.for(repo_root: root, branch: "epic/demo", paths:, keep: []).path

    it "lands from landings/demo, leaves the parent on main, and releases the checkout" do
      sha = worker("a", "README" => "a's work\n")
      session(plan_approval("a"), implementation_approval("a", sha))
      held_by_landings { expect(lock_listed?).to be(true) }

      output = command.land("a", "demo")

      expect(contains?(sha)).to be(true)
      expect(seed_git(root, "symbolic-ref", "HEAD")).to eq("refs/heads/main")
      expect(output).to include("landed a at #{sha} onto epic/demo")
      expect(lock_listed?).to be(false)
      expect(listed(verify_path)).to include("detached")
      expect(listed(verify_path)).not_to include("branch ")
    end

    it "cuts the checkout itself when none stands yet" do
      sha = worker("a", "README" => "a's work\n")
      session(plan_approval("a"), implementation_approval("a", sha))
      seed_git(root, "switch", "-q", "main")

      command.land("a", "demo")

      expect(contains?(sha)).to be(true)
      expect(lock_listed?).to be(false)
    end

    it "refuses naming the holder when a live holder has landings/demo, and never advises a switch" do
      sha = worker("a", "README" => "a's work\n")
      session(plan_approval("a"), implementation_approval("a", sha))
      held_by_landings(&:release)
      fixture = File.join(sessions_dir, "fixture.ndjson")
      seed_git(root, "worktree", "lock", "--reason", "somebody else's run", landings_path)
      before = tip

      expect { command.land("a", "demo") }.to raise_error(Lain::Error) { |error|
        expect(error.message).to include("somebody else's run")
        expect(error.message).not_to include("git switch")
      }
      expect(tip).to eq(before)
      expect(Dir.glob(File.join(sessions_dir, "*.ndjson")) - [fixture]).to be_empty
    end

    it "releases the checkout when the merge stops on a conflict" do
      sha = worker("a", "README" => "a's work\n")
      session(plan_approval("a"), implementation_approval("a", sha))
      commit("README" => "a rival edit\n")
      seed_git(root, "switch", "-q", "main")

      command.land("a", "demo")

      expect(contains?(sha)).to be(false)
      expect(lock_listed?).to be(false)
    end
  end

  # Scenario: landing refuses a change outside scope unless the gate admitted it
  describe "an issue's allowed paths" do
    let(:scoped) { "the prose for a\n\n## Allowed paths\n\n- docs/m0-findings.md\n" }

    def scoped_worker
      home.issue("a").write(scoped)
      worker("a", "docs/m0-findings.md" => "findings\n", "spike/src/main.rs" => "fn main() {}\n")
    end

    it "refuses a change outside them that the approval did not admit, and leaves epic/demo alone" do
      sha = scoped_worker
      session(plan_approval("a", authored: scoped), implementation_approval("a", sha))
      before = tip

      expect { command.land("a", "demo") }
        .to raise_error(Lain::Forge::LocalLanding::OutsideScope,
                        %r{outside the issue's allowed paths.*spike/src/main\.rs}m)
      expect(tip).to eq(before)
      expect(progress.status("a")).to eq("in_flight")
    end

    it "lands it when the approval admitted the directory" do
      sha = scoped_worker
      session(plan_approval("a", authored: scoped), implementation_approval("a", sha, note: "admit spike/"))

      command.land("a", "demo")

      expect(contains?(sha)).to be(true)
    end
  end

  describe "a commit epic/demo already holds" do
    it "is refused when no landing of the issue put it there, and the issue stays in flight" do
      sha = worker("a", "README" => "a's work\n")
      seed_git(root, "merge", "-q", "--ff-only", sha)
      session(plan_approval("a"), implementation_approval("a", sha))

      expect { command.land("a", "demo") }.to raise_error(Lain::Forge::LocalLanding::AlreadyOnBranch, %r{epic/demo})
      expect(progress.status("a")).to eq("in_flight")
    end
  end

  describe "which epic, and what to type" do
    it "refuses a bare issue id, naming the command's arguments" do
      expect { command.land(" ", "demo") }
        .to raise_error(Lain::Error, /lain epic land ISSUE_ID \[SLUG\]/)
    end

    it "refuses an unnamed choice between epics, advising the land spelling" do
      home("other").write_epic(graph)

      expect { command.land("a") }.to raise_error(Lain::CLI::Epic::Ambiguous, /name one: lain epic land ISSUE_ID SLUG/)
    end

    it "advises the resume spelling when a resume is what refused" do
      home("other").write_epic(graph)

      expect { command.resume("a") }
        .to raise_error(Lain::CLI::Epic::Ambiguous, /name one: lain epic land ISSUE_ID SLUG --resume/)
    end

    # Through the Thor command object rather than `LainCLI::Epic.start`, which
    # calls `Kernel#exit` on a Thor::Error and would kill the rspec process.
    it "hands --resume the same slug positional as a landing" do
      allow(described_class).to receive(:new).and_return(instance_double(described_class, resume: "resumed"))

      LainCLI::Epic.new([], { resume: true }).land("a", "demo")

      expect(described_class.new).to have_received(:resume).with("a", "demo")
    end
  end
end
