# frozen_string_literal: true

require "fileutils"
require "socket"
require "tmpdir"

# An actor, as the Supervisor and the anchor-only retirement see one.
class FactorySpecActor
  Session = Data.define(:worker_env)

  def initialize(worker_env) = @worker_env = worker_env
  def session = Session.new(worker_env: @worker_env)
  def settle = nil
  def stopped? = false
  def dead? = false
  def cause = nil
  def exceeded = nil
  def stop = self
  def worker = self
  def address = "factory-spec"
end

# An actor whose turn ended at its iteration ceiling, as the issue orchestrator's does.
class FactorySpecCeilingActor < FactorySpecActor
  def cause = "Lain::Budget::Exceeded: loop ran 25 iterations, ceiling is 25"
  def exceeded = Lain::Budget::Exceeded.new("loop ran 25 iterations, ceiling is 25", kind: :iterations)
end

# An actor still mid-turn: its turn settles only once something stops it.
class FactorySpecWorkingActor < FactorySpecActor
  def initialize(worker_env)
    super
    @stopped = false
  end

  def settle
    1000.times do
      return self if @stopped

      sleep 0.01
    end
    raise "the actor was never stopped"
  end

  def stopped? = @stopped

  def stop
    @stopped = true
    self
  end
end

# The chat's asker, answering every question at once with the words given and
# keeping each question it was asked.
class FactorySpecAsker
  attr_reader :asked

  def initialize(words)
    @words = words
    @asked = []
  end

  def ask(question)
    @asked << question
    Lain::Promise.new.tap { |promise| promise.resolve(@words) }
  end

  def withdraw(_promise) = nil
end

# An asker that takes the question and never answers it.
class FactorySpecSilentAsker
  attr_reader :asked

  def initialize = @asked = []

  def ask(question)
    @asked << question
    Lain::Promise.new
  end

  def withdraw(_promise) = nil
end

# Scripted actors: each leases a real checkout from the epic's own supervisor,
# makes a red commit there the way the red step does, and commits its work on
# top -- which is what gives the loop something real to anchor, gate and land.
# An issue named in `idle` commits nothing past its red commit; one named in
# `manual` makes no red commit at all, as the red step skips a manual issue.
class FactorySpecActors
  Launch = Data.define(:actor, :worker_id, :branch, :tests)

  def initialize(fleet, log, repo, files: {}, idle: [], manual: [], slug: "demo", actor: FactorySpecActor)
    @actor = actor
    @manual = manual
    @slug = slug
    @fleet = fleet
    @log = log
    @repo = repo
    @files = files
    @idle = idle
  end

  def call(issue_id, subject:, acceptance:, level: nil, attempt: 1)
    @log << [:launched, issue_id, attempt, git(@repo, "rev-parse", "refs/heads/epic/#{@slug}")]
    @log << [:subject, issue_id, subject, level] unless subject.empty?
    @log << [:acceptance, issue_id, acceptance]
    red = nil
    actor = @fleet.adopt(role: "factory-spec", worker_id: "issue.#{@slug}.#{issue_id}.#{attempt}") do |worker_env|
      @log << [:leased, issue_id, git(worker_env.cwd, "rev-parse", "HEAD")]
      red = acceptance(worker_env.cwd, issue_id)
      commit(worker_env.cwd, "work for #{issue_id}", "#{issue_id}.txt" => "work for #{issue_id}\n", **@files) unless
        @idle.include?(issue_id)
      @log << [:worked, issue_id]
      @actor.new(worker_env)
    end
    Launch.new(actor:, worker_id: "issue.#{@slug}.#{issue_id}.#{attempt}", branch: "lain/issue/#{@slug}/#{issue_id}",
               tests: red)
  end

  private

  def acceptance(dir, issue_id)
    return manual(dir, issue_id) if @manual.include?(issue_id)

    sha = commit(dir, "red for #{issue_id}", "red_#{issue_id}.txt" => "red for #{issue_id}\n")
    Lain::CLI::EpicDriver::IssueTests::Red.new(record: nil, run: nil, sha:)
  end

  # An idle manual actor still commits, then takes it back, so its tip is a
  # commit whose net change is nothing.
  def manual(dir, issue_id)
    base = git(dir, "rev-parse", "HEAD")
    if @idle.include?(issue_id)
      commit(dir, "scratch for #{issue_id}", "scratch_#{issue_id}.txt" => "scratch\n")
      git(dir, "rm", "-q", "scratch_#{issue_id}.txt")
      git(dir, "commit", "-q", "-m", "drop the scratch for #{issue_id}")
    end
    Lain::CLI::EpicDriver::IssueTests::Manual.new(base:)
  end

  def commit(dir, message, files)
    files.each do |path, body|
      FileUtils.mkdir_p(File.dirname(File.join(dir, path)))
      File.write(File.join(dir, path), body)
    end
    git(dir, "add", "-A")
    git(dir, "commit", "-q", "-m", message)
    git(dir, "rev-parse", "HEAD")
  end

  def git(dir, *) = SeedRepo.git(dir, *).stdout.strip
end

# Scripted actors whose first launch of each issue named ends at a role child's ceiling, as the red step's
# test_engineer does; every later launch is the scripted actor's own.
class FactorySpecCeilingActors
  def initialize(inner, ceilinged:)
    @inner = inner
    @ceilinged = ceilinged
  end

  def call(issue_id, **)
    return @inner.call(issue_id, **) unless @ceilinged.delete(issue_id)

    raise Lain::CLI::EpicDriver::IssueActor::Ceiling.new(role: :test_engineer, kind: :iterations,
                                                         detail: "loop ran 61 iterations, ceiling is 60")
  end
end

# Scripted actors: the first launch of each issue named is the ceilinged `first`, every later one the `later`.
class FactorySpecCeilingOrchestrators
  def initialize(first:, later:, ceilinged:)
    @first = first
    @later = later
    @ceilinged = ceilinged
  end

  def call(issue_id, **) = (@ceilinged.delete(issue_id) ? @first : @later).call(issue_id, **)
end

# What a chat seated in an epic can drive, built from the ONE mount the seat
# resolved. The factory owns the collaborators an epic run may not share with
# the chat: its own Supervisor, leasing worktrees cut from `epic/<slug>`
# whatever `--isolation` says, the anchor-only retirement that keeps a settled
# actor's work off the working branch until its gate has stood in front of it,
# and the checkout the landing queue merges in -- which is lain's own, never
# the human's.
RSpec.describe Lain::CLI::EpicDriver::Factory, :seam do
  # A shortened grace: a gate wait looks every 10ms, not 100ms.
  before { stub_const("Lain::CLI::EpicDriver::Run::POLL", 0.01) }

  around do |example|
    Dir.mktmpdir("lain-epic-factory") do |dir|
      @root = File.realpath(dir)
      FileUtils.mkdir_p(repo)
      SeedRepo.with_layout(layout_mini, into: repo)
      trust_project(repo, paths:)
      FileUtils.mkdir_p(paths.filing_dir(root: repo))
      example.run
    end
  end

  let(:layout_mini) { File.expand_path("../../../fixtures/projects/layout_mini", __dir__) }
  let(:backend) { Lain::CLI::Backend.new({ provider: "ollama", model: nil, max_tokens: 64 }, root: @root) }
  let(:hands_off) { Lain::Epic::STAGES.to_h { |stage| [stage, "hands_off"] } }
  let(:config) { Lain::Config.new(epics: Lain::Config::Epics.new(home: :xdg, gates: hands_off)) }
  let(:paths) { Lain::Paths.new(env: { "XDG_STATE_HOME" => File.join(@root, "state"), "HOME" => @root }) }
  let(:log) { [] }
  let(:scrub) { Lain::GitEnv::SCRUB }
  let(:provider) { Lain::Provider::Mock.new(responses: []) }

  def repo = File.join(@root, "repo")

  def home(slug = "demo") = Lain::Epic::Home.resolve(config:, paths:, root: repo, slug:)

  def shell(dir, *args)
    Lain::Shell::Out.new("git", "-C", inside_fixture(dir), *args, environment: scrub).run_command
  end

  def git(dir, *) = SeedRepo.git(inside_fixture(dir), *).stdout.strip

  def inside_fixture(dir)
    raise "refusing to run git outside the fixture: #{dir}" unless dir.start_with?("#{@root}/")

    dir
  end

  def epic_branch = Lain::Isolation::WorkingBranch.epic("demo", repo_root: repo)

  def epic_tip = git(repo, "rev-parse", "refs/heads/epic/demo")

  def contains?(sha, slug: "demo")
    shell(repo, "merge-base", "--is-ancestor", sha, "refs/heads/epic/#{slug}").exitstatus.zero?
  end

  def issue(id, blocks: [], status: "in_flight", subject: "app/models/order.rb", **carried)
    Lain::Epic::Issue.new(id:, title: "the #{id} issue", blocks:, status:, subject:, **carried,
                          criteria: "```gherkin\nScenario: s\n  Given g\n  When w\n  Then t\n```\n")
  end

  def write_epic(issues, slug: "demo")
    home(slug).write_epic(Lain::Epic::Graph.new(issues:))
    approve_epic(slug)
    issues.each { |each| home(slug).issue(each.id).write("the prose for #{each.id}\n") }
  end

  # The stage boundary opens only over earlier stages approved at the bytes
  # their artifacts hold now. A file of its own, because the torn-sign-off
  # example halves `fixture.ndjson`.
  def approve_epic(slug = "demo")
    home(slug).research.write("the research for #{slug}\n")
    digests = Lain::CLI::EpicSubmit::Digests.new(config:, paths:, root: repo)
    File.open(File.join(paths.filing_dir(root: repo), "epic-approved.ndjson"), "a") do |io|
      journal = Lain::Journal.new(io:, clock: -> { "2026-01-01T00:00:00Z" })
      %w[research epic_plan].each do |stage|
        journal.record(Lain::Epic::GateDecision.new(artifact_digest: digests.digest(slug, stage, nil), epic_slug: slug,
                                                    stage:,
                                                    verdict: Lain::Approval::Verdict::Approve.new, answered_by: "human",
                                                    policy: "hands_off", latency: 0.0))
      end
    end
  end

  def approve_plan(id, slug: "demo")
    journaled(Lain::Epic::GateDecision.new(artifact_digest: approved_plan(id, slug).digest, epic_slug: slug,
                                           stage: "issue_plan",
                                           verdict: Lain::Approval::Verdict::Approve.new, answered_by: "human",
                                           policy: "hands_off", latency: 0.0, issue_id: id))
  end

  def approved_plan(id, slug = "demo")
    Lain::Epic::Submission.issue_plan(view: Lain::Epic::IssueView.read(home(slug), id), slug:, issue_id: id)
  end

  def journaled(decision)
    File.open(File.join(paths.filing_dir(root: repo), "fixture.ndjson"), "a") do |io|
      Lain::Journal.new(io:, clock: -> { "2026-01-01T00:00:00Z" }).record(decision)
    end
  end

  def chronicle
    @chronicle ||= Lain::CLI::Chronicle.new(
      journal: Lain::Journal.new(io: File.open(File.join(paths.filing_dir(root: repo), "chat.ndjson"), "ab"))
    )
  end

  def toolset_build = built(unbuilt)

  def unbuilt
    Lain::CLI::Wiring::ToolsetBuild.new(
      human: Lain::CLI::Human.new(kind: :terminal),
      backend:, provider:, chronicle: Lain::CLI::Chronicle::Null.new,
      options: {}, supervisor: Lain::Supervisor.new, parent: -> { CoreGraph.timeline },
      journal: Lain::Channel::Null.instance, library: backend.library, epic: SpecNulls.unmounted_epic,
      root: repo, switchboard: -> { SpecNulls::NoSwitchboard }, askers: SpecNulls::UnwiredAskers.build,
      **SpecNulls.unloaded_project
    )
  end

  def built(build)
    build.tap do |unbuilt|
      unbuilt.build(Lain::Memory::Recorder.new,
                    ask_human: Lain::Tools::AskHuman.new(parent: -> { CoreGraph.timeline }))
    end
  end

  def mount(slug = "demo")
    Lain::CLI::EpicMount.for(chronicle: Lain::CLI::Chronicle::Null.new, options: { epic: slug },
                             told: ->(_text) {}, root: repo, paths:, config:)
  end

  def factory_over(mounted, actors: nil, record: Lain::CLI::Chronicle::Null.new, grading: nil, asker: nil,
                   endpoint: nil, ladder: nil, interrupt: -> { false }, journal: Lain::Channel::Null.instance)
    described_class.for(mount: mounted, chronicle: record, paths:, root: repo, library: backend.library,
                        journal:, toolset_build:, asker:, config:, actors:, endpoint:,
                        ladder:, interrupt:, **(grading ? { grading: } : {}))
  end

  # Where a local model is served, taken from the deployment rather than spelt
  # again here: what the derivation reads is the endpoint a real ollama run
  # resolves, so a spec naming its own string would stop testing that.
  def local_endpoint = Lain::Provider::Ollama::Transport::DEFAULT_API_BASE

  # Actors that lease a real checkout each and commit in it -- the loop's own
  # collaborator, so a run driven over these is driven over real git.
  def scripted(files: {}, idle: [], manual: [], slug: "demo")
    ->(fleet) { FactorySpecActors.new(fleet, log, repo, files:, idle:, manual:, slug:) }
  end

  # The loop, over real git, with scripted actors in real leased checkouts.
  def driven(width: 2, grading: nil, files: {}, idle: [], manual: [], slug: "demo", interrupt: -> { false },
             journal: Lain::Channel::Null.instance)
    factory_over(mount(slug), actors: scripted(files:, idle:, manual:, slug:), record: chronicle, grading:,
                              interrupt:, journal:).run(width:)
  end

  def worktree_root = Lain::CLI::IsolationBackend.worktree_root(repo, paths:)

  def landing_checkout(slug = "demo") = File.join(worktree_root, "landings", slug)

  # The lock line git reports for a registered checkout, "" when it holds none.
  def lock_of(dir)
    git(repo, "worktree", "list", "--porcelain").split("\n\n")
                                                .find { |entry| entry.start_with?("worktree #{dir}\n") }
                                                .to_s[/^locked.*$/].to_s
  end

  # The project's config, untracked and ignored the way a project keeping its
  # lain settings out of history would: no checkout git cuts carries it.
  def ignore_config
    File.write(File.join(repo, ".gitignore"), ".lain/config.rb\n")
    git(repo, "rm", "-q", "--cached", ".lain/config.rb")
    git(repo, "add", ".gitignore")
    git(repo, "commit", "-q", "-m", "keep the lain config out of history")
  end

  def journaled_decisions
    Lain::Journal.records(File.readlines(File.join(paths.filing_dir(root: repo), "chat.ndjson")),
                          type: Lain::Epic::SignoffQueue::JOURNAL_TYPE).to_a
  end

  # What a chat lends the epic it is seated in. The grading hook has to ride
  # these seams, or the hook the driver now owns is unreachable from the one
  # object a caller outside the chat actually holds.
  describe "the implementation gate" do
    let(:submit) { instance_double(Lain::CLI::EpicSubmit, submit: "approved") }
    let(:gate) { described_class::Gate.new(submit:, slug: "demo", journals: -> { [] }) }
    let(:tests) { Lain::Telemetry::TestsRan.new(issue_id: "a", sha: "abc", ran: true, passed: 4) }

    it "submits the sha with the tests that ran on it" do
      gate.call("a", sha: "abc", tests:)

      expect(submit).to have_received(:submit).with("implementation", "demo", issue: "a", digest: "abc", tests:)
    end
  end

  describe "Seams#driver" do
    let(:conductor) { Class.new { def closed? = false }.new }

    # The epic has to exist before the seams resolve one: an unmounted seat
    # answers Factory::Unmounted, which carries no seams to inspect.
    before { write_epic([issue("a")]) }

    def seams_with(**over)
      Lain::CLI::EpicDriver::Seams.new(mount:, paths:, journal: Lain::Channel::Null.instance,
                                       toolset_build:, asker: nil, conductor:, **over)
    end

    def driver_from(seams)
      seams.driver(root: repo, library: backend.library, chronicle: Lain::CLI::Chronicle::Null.new)
    end

    it "carries a grading seam through to the factory it builds" do
      seam = ->(_issue_id, _row) { :graded }

      factory = driver_from(seams_with(grading: seam))

      expect(factory.instance_variable_get(:@optional).fetch(:grading)).to be(seam)
    end

    # An ordinary chat lends no grader, and must stay byte-identical: the
    # driver's own Null is what grades nothing.
    it "lends no grading seam by default" do
      factory = driver_from(seams_with)

      expect(factory.instance_variable_get(:@optional).fetch(:grading)).to be_nil
    end

    # "Bind a rung" has to be true of something. There is no `[qa]` config table,
    # so the ladder a checkpoint climbs is either the session default or one a
    # caller lends here -- and a bench comparing tier bindings is the caller that
    # needs it.
    it "carries a ladder seam through to the factory it builds" do
      seam = -> { :a_ladder }

      factory = driver_from(seams_with(ladder: seam))

      expect(factory.instance_variable_get(:@optional).fetch(:ladder)).to be(seam)
    end

    it "lends no ladder by default, so a chat climbs the session rungs" do
      factory = driver_from(seams_with)

      expect(factory.instance_variable_get(:@optional).fetch(:ladder)).to be_nil
    end

    it "carries the endpoint its seams name through to the factory it builds" do
      factory = driver_from(seams_with(endpoint: local_endpoint))

      expect(factory.instance_variable_get(:@optional).fetch(:endpoint)).to eq(local_endpoint)
    end

    # Nobody said, which {Run.derived_width} reads as hosted: a caller holding
    # these seams and lending no endpoint carries what it carried before.
    it "names no endpoint by default" do
      factory = driver_from(seams_with)

      expect(factory.instance_variable_get(:@optional).fetch(:endpoint)).to be_nil
    end
  end

  describe "with no epic mounted" do
    # A refusing Null, never nil: no command ever writes `if env.epic_driver`.
    it "answers a Null that refuses by name, telling the human to mount one" do
      driver = factory_over(SpecNulls.unmounted_epic)

      expect(driver).not_to be_mounted
      expect { driver.run }.to raise_error(Lain::Error, /this chat is in no epic/)
    end

    # The Null answers the WHOLE published surface. A caller reaching for the
    # isolation or the supervisor must hear the same named refusal as one
    # reaching for #run, never a NoMethodError.
    it "refuses every published reader by name, rather than answering none of them" do
      driver = factory_over(SpecNulls.unmounted_epic)

      %i[isolation retirement supervisor attempts].each do |reader|
        expect { driver.public_send(reader) }.to raise_error(Lain::Error, /this chat is in no epic/)
      end
      expect(driver.slug).to be_nil
    end

    # Built through EpicMount.for, as a real chat's is, rather than through the
    # spec helper the examples above use.
    it "answers the same Null for the unmounted mount a chat is really handed" do
      unmounted = Lain::CLI::EpicMount.for(chronicle: Lain::CLI::Chronicle::Null.new, options: {}, root: repo,
                                           paths:, config:, told: ->(_line) {})

      expect(factory_over(unmounted)).not_to be_mounted
    end
  end

  describe "with an epic mounted" do
    before { write_epic([issue("a")]) }

    it "names the epic the seat resolved" do
      expect(factory_over(mount)).to be_mounted.and(have_attributes(slug: "demo"))
    end

    it "leases from a worktree backend cut from the epic's working branch" do
      isolation = factory_over(mount).isolation

      expect(isolation).to be_a(Lain::Isolation::Worktree)
      expect(isolation.base.name).to eq("epic/demo")
      expect(isolation.repo_root).to eq(repo)
      expect(git(repo, "rev-parse", "refs/lain/owned/heads/epic/demo")).to eq(git(repo, "rev-parse", "main"))
    end

    it "cuts no working branch until it is asked for one" do
      factory_over(mount)

      expect(shell(repo, "rev-parse", "--verify", "--quiet", "refs/heads/epic/demo").exitstatus).not_to eq(0)
    end

    it "retires actors through an anchor-only retirement over that same backend" do
      factory = factory_over(mount)

      expect(factory.retirement).to be_a(Lain::Isolation::Worktree::Handback::Retirement)
      expect(factory.supervisor).to be_a(Lain::Supervisor)
      expect(factory.supervisor).not_to be_running
    end

    it "hands the children's lanes the toolset build's units to ask whether a landing is blocked" do
      units = Object.new
      build = toolset_build
      allow(build).to receive(:blocking).and_return(units)
      allow(self).to receive(:toolset_build).and_return(build)

      lanes = factory_over(mount).send(:child_lanes)

      expect(lanes.instance_variable_get(:@blocking).call).to be(units)
    end

    it "hands the epic's supervisor the toolset build's units, so an adopted actor's bash has a unit" do
      units = Object.new
      build = toolset_build
      allow(build).to receive(:blocking).and_return(units)
      allow(self).to receive(:toolset_build).and_return(build)

      expect(factory_over(mount).supervisor.instance_variable_get(:@units)).to be(units)
    end

    it "builds a fresh supervisor per run" do
      expect(factory_over(mount).supervisor).not_to equal(factory_over(mount).supervisor)
    end
  end

  # THE ATTEMPT IS DERIVED FROM THE REPOSITORY, not carried between runs: the
  # next attempt is one past the highest anchor an earlier attempt left
  # standing, so a retry after a failed run launches instead of being refused.
  describe "the attempt an issue's next launch takes" do
    before { write_epic([issue("a")]) }

    it "is the first with no anchor standing" do
      expect(factory_over(mount).attempts.call("a")).to eq(1)
    end

    it "steps past every attempt whose anchor still stands" do
      %w[1 2].each do |n|
        ref = Lain::Isolation::Worktree::Handback::Naming.new("issue.demo.a.#{n}").ref
        git(repo, "update-ref", ref, git(repo, "rev-parse", "main"))
      end

      expect(factory_over(mount).attempts.call("a")).to eq(3)
    end
  end

  # THE DRIVER LANDS IN ITS OWN CHECKOUT. The landing queue refuses unless the
  # checkout it merges in stands on the epic's branch, and a human's chat
  # stands wherever they left it -- so lain cuts a worktree of its own rather
  # than switching the branch under somebody's feet.
  describe "the whole loop over real git" do
    # The three answers joined on the real path: nothing typed at #run, a
    # project declaring no `[epics] width`, and a seam naming a local server.
    # What is pinned is the number the LOOP was built with, because a
    # derivation asserted on its own passes just as well while nothing carries
    # its answer this far.
    it "builds the loop at the width its endpoint derives, with no width given" do
      write_epic([issue("a")])
      approve_plan("a")
      allow(Lain::CLI::EpicDriver::Run).to receive(:new).and_call_original

      factory_over(mount, actors: scripted, record: chronicle, endpoint: local_endpoint).run

      expect(config.epics.width).to be_nil
      expect(Lain::CLI::EpicDriver::Run).to have_received(:new).with(hash_including(width: 1))
    end

    # The backend that moved an earlier attempt's work aside is the one that names it, so the issue actors
    # are built over the run's own.
    it "builds its issue actors over the run's own worktree backend, which names their earlier work" do
      write_epic([issue("a")])
      approve_plan("a")
      factory = factory_over(mount, record: chronicle)
      asides = []
      allow(Lain::CLI::EpicDriver::IssueActor).to receive(:new) do |supervisor:, aside:, **|
        asides << aside
        FactorySpecActors.new(supervisor, log, repo)
      end

      factory.run(width: 1)

      expect(asides).to contain_exactly(equal(factory.isolation))
    end

    # Where an issue actor says it could not look for an earlier draft is the run's own journal.
    it "hands its issue actors the run's record journal" do
      write_epic([issue("a")])
      approve_plan("a")
      journals = []
      allow(Lain::CLI::EpicDriver::IssueActor).to receive(:new) do |supervisor:, journal:, **|
        journals << journal
        FactorySpecActors.new(supervisor, log, repo)
      end

      factory_over(mount, record: chronicle).run(width: 1)

      expect(journals).to contain_exactly(equal(chronicle.record_journal))
    end

    # A ruling made from the CLI sits in its own session file, and each brief folds the record afresh, so a
    # deny made while the run goes on reaches an issue launched after it. It is on an issue the run does not
    # launch, because the run's own hands-off gate would approve over it.
    it "hands its issue actors the human's last gate ruling, folded afresh for each brief" do
      write_epic([issue("a")])
      approve_plan("a")
      sha = git(repo, "rev-parse", "HEAD")
      denied = lambda do |note|
        File.open(File.join(paths.filing_dir(root: repo), "cli-deny.ndjson"), "a") do |io|
          Lain::Journal.new(io:, clock: -> { "2026-01-02T00:00:00Z" })
                       .record(Lain::Epic::GateDecision.new(
                                 artifact_digest: Lain::Epic::Submission.implementation_address(slug: "demo",
                                                                                                issue_id: "b", sha:),
                                 epic_slug: "demo", stage: "implementation",
                                 verdict: Lain::Approval::Verdict::Deny.new(note:), answered_by: "human",
                                 policy: "signoff", latency: 0.0, issue_id: "b"
                               ))
        end
      end
      denied.call("too wide")
      rulings = []
      allow(Lain::CLI::EpicDriver::IssueActor).to receive(:new) do |supervisor:, ruling:, **|
        rulings << ruling
        FactorySpecActors.new(supervisor, log, repo)
      end

      factory_over(mount, record: chronicle).run(width: 1)
      folds = 0
      allow(Lain::Epic::Signoff).to receive(:from_journal).and_wrap_original do |original, *args|
        folds += 1
        original.call(*args)
      end
      first = rulings.first.call("b", shas: [sha])
      denied.call("narrower now")
      second = rulings.first.call("b", shas: [sha])

      expect(rulings.size).to eq(1)
      expect([first, second].map { [_1.word, _1.ruled_on, _1.reason] })
        .to eq([["denied", sha, "too wide"], ["denied", sha, "narrower now"]])
      expect(folds).to eq(2)
    end

    # A stopped attempt's records sit in the chat's session files, which the run's own reader folds, so an
    # attempt journaled while the run goes on reaches an issue launched after it.
    it "hands its issue actors the earlier attempts read from the project's session files, past a torn tail" do
      write_epic([issue("a")])
      approve_plan("a")
      readers = []
      allow(Lain::CLI::EpicDriver::IssueActor).to receive(:new) do |supervisor:, attempts:, **|
        readers << attempts
        FactorySpecActors.new(supervisor, log, repo)
      end
      factory_over(mount, record: chronicle).run(width: 1)
      spawn = Lain::Telemetry::Message.new(digest: "blake3:#{"e" * 64}", kind: :spawn, from: nil, to: nil,
                                           payload: { "lane" => "issue.demo.b.1", "role" => "issue_orchestrator" },
                                           causal_parents: [], correlation: nil)
      File.open(File.join(paths.filing_dir(root: repo), "attempt.ndjson"), "a") do |io|
        journal = Lain::Journal.new(io:, clock: -> { "2026-01-02T00:00:00Z" })
        journal.record(spawn)
        journal.record(Lain::Telemetry::RunInterrupted.new(head: nil, reason: :quota, spawn: spawn.digest))
      end
      File.write(File.join(paths.filing_dir(root: repo), "torn.ndjson"), "{\"ts\":\"2026-01-02T00:00:01Z\",\"ty")

      expect(readers.size).to eq(1)
      expect(readers.first.call(["issue.demo.b.1"]).of("issue_orchestrator").stop).to include("quota")
    end

    # The lent ladder reaches the object that climbs it. Asserted over a real run
    # because the gate is wired per run: a derivation checked on its own passes
    # while nothing carries the answer this far.
    it "hands the QA gate the ladder its caller lent, in place of the session rungs" do
      write_epic([issue("a")])
      approve_plan("a")
      lent = -> { :a_ladder }
      allow(Lain::CLI::EpicDriver::QaGate::ClusterQa).to receive(:new).and_call_original

      factory_over(mount, actors: scripted, record: chronicle, ladder: lent).run(width: 1)

      expect(Lain::CLI::EpicDriver::QaGate::ClusterQa).to have_received(:new).with(ladder: lent)
    end

    it "lands a two-issue chain in order, from a chat standing on main" do
      write_epic([issue("a", blocks: ["b"]), issue("b")])
      %w[a b].each { |id| approve_plan(id) }
      git(repo, "switch", "-q", "main")
      head = git(repo, "rev-parse", "HEAD")

      result = driven

      expect(result.reported).to be_empty
      expect(result.landed.map(&:issue_id)).to eq(%w[a b])
      result.landed.each { |landed| expect(contains?(landed.sha)).to be(true) }
      expect(log.select { |row| row.first == :launched }.map { |row| row[1] }).to eq(%w[a b])
      # The human's checkout is untouched: same branch, same commit, clean.
      expect(git(repo, "symbolic-ref", "HEAD")).to eq("refs/heads/main")
      expect(git(repo, "rev-parse", "HEAD")).to eq(head)
      expect(git(repo, "status", "--porcelain")).to eq("")
    end

    # b is cut from the epic's tip AFTER a landed, so the second issue's worker
    # actually builds on the first's work rather than beside it.
    it "cuts the second issue's checkout from the tip the first one landed on" do
      write_epic([issue("a", blocks: ["b"]), issue("b")])
      %w[a b].each { |id| approve_plan(id) }
      git(repo, "switch", "-q", "main")

      result = driven

      leased = log.select { |row| row.first == :leased }.find { |row| row[1] == "b" }
      expect(leased[2]).to eq(result.landed.first.sha).or eq(epic_tip)
    end

    it "still lands when the chat's checkout already stands on the epic branch" do
      write_epic([issue("a")])
      approve_plan("a")
      epic_branch
      git(repo, "switch", "-q", "epic/demo")

      result = driven(width: 1)

      expect(result.landed.map(&:issue_id)).to eq(["a"])
      expect(contains?(result.landed.first.sha)).to be(true)
    end

    # The hook a bench binds its grader to, over real leases. Retirement
    # anchors, stops the actor and releases its lease -- which REMOVES the
    # checkout -- so a grader that runs the subject's own suite has exactly one
    # moment: after the actor settled, before it is retired. Asserting the
    # actor's own committed file is readable at that moment proves both halves,
    # the work being visible and the checkout still being there.
    it "grades each issue in its own leased checkout, before retirement releases it" do
      write_epic([issue("a", blocks: ["b"]), issue("b")])
      %w[a b].each { |id| approve_plan(id) }
      git(repo, "switch", "-q", "main")
      graded = []
      seam = lambda do |issue_id, row|
        checkout = row.lease.worker_env.cwd
        graded << { issue: issue_id, standing: Dir.exist?(checkout),
                    work: File.exist?(File.join(checkout, "#{issue_id}.txt")) }
      end

      result = driven(grading: seam)

      expect(result.landed.map(&:issue_id)).to eq(%w[a b])
      expect(graded.map { |row| row[:issue] }).to eq(%w[a b])
      expect(graded.map { |row| row[:standing] }).to all(be(true))
      expect(graded.map { |row| row[:work] }).to all(be(true))
    end

    # THE LAYOUT IS THE PROJECT'S. Lain's landing checkout is cut by git, so a
    # gitignored .lain/config.rb never reaches it -- and read there, the
    # layout guard checked nothing and a misplaced test landed.
    it "refuses at landing a misplaced test, under a layout only the gitignored project config declares" do
      ignore_config
      write_epic([issue("a")])
      approve_plan("a")

      result = driven(width: 1, files: { "spec/order_extra_spec.rb" => "RSpec.describe Order do\nend\n" })

      expect(result.landed).to be_empty
      expect(result.reported.map(&:issue_id)).to eq(["a"])
      expect(result.reported.first.reason).to include("spec/order_extra_spec.rb", "spec/unit/models/order_spec.rb")
      expect(git(repo, "ls-tree", "-r", "--name-only", "refs/heads/epic/demo")).not_to include("order_extra_spec")
    end

    # Scenario: landing refuses a change outside scope unless the gate admitted it
    it "refuses at landing a change outside the issue's allowed paths" do
      write_epic([issue("a")])
      home.issue("a").write("the prose for a\n\n## Allowed paths\n\n- a.txt\n- red_a.txt\n")
      approve_plan("a")

      result = driven(width: 1, files: { "spike/main.rs" => "fn main() {}\n" })

      expect(result.landed).to be_empty
      expect(result.reported.first.reason).to include("outside the issue's allowed paths", "spike/main.rs")
      expect(git(repo, "ls-tree", "-r", "--name-only", "refs/heads/epic/demo")).not_to include("spike/main.rs")
    end

    # Scenario: A spike is gated and lands with only its deliverable
    it "keeps a spike's whole tip on spike/<slug>/<issue-id>, and gates and lands only its allowed paths" do
      write_epic([issue("a")])
      home.issue("a").write("the prose for a\n\n## Kind\n\nspike\n\n## Allowed paths\n\n- a.txt\n- red_a.txt\n")
      approve_plan("a")
      epic_branch
      before = epic_tip

      result = driven(width: 1, files: { "spike/main.rs" => "fn main() {}\n", ".spike-logs/run.log" => "ran\n" })

      anchored = git(repo, "rev-parse", Lain::Isolation::Worktree::Handback::Naming.new("issue.demo.a.1").ref)
      landed = result.landed.map(&:sha)
      expect(result.reported).to be_empty
      expect(git(repo, "rev-parse", "refs/heads/spike/demo/a")).to eq(anchored)
      expect(landed).not_to include(anchored)
      expect(git(repo, "diff", "--name-only", "#{before}..#{epic_tip}").lines(chomp: true))
        .to contain_exactly("a.txt", "red_a.txt")
      expect(git(repo, "rev-parse", "#{epic_tip}:a.txt")).to eq(git(repo, "rev-parse", "#{anchored}:a.txt"))
    end

    # Scenario: An issue without a Kind section is submitted as today
    it "gates and lands the anchored commit itself for an issue without a Kind section" do
      write_epic([issue("a")])
      approve_plan("a")

      result = driven(width: 1)

      anchored = git(repo, "rev-parse", Lain::Isolation::Worktree::Handback::Naming.new("issue.demo.a.1").ref)
      expect(result.landed.map(&:sha)).to eq([anchored])
      expect(git(repo, "for-each-ref", "refs/heads/spike/")).to eq("")
    end

    # A live landing checkout is lain's to merge in, and the lock is how gc
    # outside this process knows it: judged unlocked, a checkout whose HEAD the
    # queue moved reads as work folded into the epic, and is reaped mid-run.
    it "holds its landing checkout locked while it runs, so gc keeps it, and releases it when the run ends" do
      write_epic([issue("a")])
      approve_plan("a")
      judged = []
      seam = lambda do |_issue_id, _row|
        judged.concat(Lain::Isolation::Gc.new(repo_root: repo, root: worktree_root, retain_days: 7).call.to_a)
      end

      result = driven(width: 1, grading: seam)

      expect(result.landed.map(&:issue_id)).to eq(["a"])
      landing = judged.find { |record| record.name == landing_checkout }
      expect(landing).to have_attributes(action: :kept,
                                         reason: "leased by live process #{Process.pid} on #{Socket.gethostname}")
      expect(lock_of(landing_checkout)).to eq("")
    end

    # Ctrl-C arrives as an Interrupt wherever the run happens to be, which no
    # issue's rescue catches: the lock is dropped on the way out all the same.
    it "releases its landing checkout's lock when the run is interrupted" do
      write_epic([issue("a")])
      approve_plan("a")

      expect { driven(width: 1, grading: ->(*) { raise Interrupt }) }.to raise_error(Interrupt)
      expect(Dir.exist?(landing_checkout)).to be(true)
      expect(lock_of(landing_checkout)).to eq("")
    end

    it "reuses an earlier run's landing checkout, locking it again for the run that takes it" do
      write_epic([issue("a"), issue("b")])
      approve_plan("a")
      locks = []
      seam = ->(*) { locks << lock_of(landing_checkout) }

      driven(width: 1, grading: seam)
      approve_plan("b")
      driven(width: 1, grading: seam)

      expect(locks.size).to eq(2)
      expect(locks).to all(include("lain-lease pid=#{Process.pid}"))
      expect(lock_of(landing_checkout)).to eq("")
    end

    # Retirement rebases an actor's branch onto the epic's tip, and at width 2
    # a sibling can land first: the red commit comes back under a new SHA, so
    # only its content can say the actor added nothing to it.
    it "reports an issue that committed nothing past its red commit, even rebased past a sibling's landing" do
      write_epic([issue("a"), issue("b")])
      %w[a b].each { |id| approve_plan(id) }

      result = driven(width: 2, idle: ["b"])

      expect(result.landed.map(&:issue_id)).to eq(["a"])
      expect(result.reported.map(&:issue_id)).to eq(["b"])
      expect(result.reported.first.reason).to include("committed no work")
      expect(journaled_decisions.select { |decision| decision["stage"] == "implementation" }
                                .map { |decision| decision["issue_id"] }).to eq(["a"])
      expect(git(repo, "ls-tree", "-r", "--name-only", "refs/heads/epic/demo").split("\n")).not_to include("red_b.txt")
    end

    it "hands each actor the acceptance its issue was parsed to" do
      write_epic([issue("a", level: "manual"), issue("c")])
      %w[a c].each { |id| approve_plan(id) }

      driven(width: 2, manual: %w[a], idle: %w[a])

      expect(log.select { |row| row.first == :acceptance }.map { |row| row.last.class })
        .to contain_exactly(Lain::CLI::EpicDriver::Acceptance::Manual, Lain::CLI::EpicDriver::Acceptance::Tested)
    end

    # A manual issue has no red commit, so no work is a tip that changes
    # nothing past where its lease was cut.
    it "reports a manual issue that did nothing, parks one that edited a file, and lands a tested one" do
      write_epic([issue("a", level: "manual"), issue("b", level: "manual"), issue("c")])
      %w[a b c].each { |id| approve_plan(id) }

      result = driven(width: 2, idle: ["b"], manual: %w[a b], files: { "app/models/order.rb" => "edited\n" })

      expect(result.landed.map(&:issue_id)).to eq(["c"])
      expect(result.reported.map(&:issue_id)).to eq(%w[a b])
      expect(result.reported.last.reason).to include("committed no work")
      expect(result.reported.first.reason).to include("parked", "lain epic queue")
      parked = journaled_decisions.select { |entry| entry.values_at("issue_id", "stage") == %w[a implementation] }
      expect(parked).to contain_exactly(include("verdict" => "deferred", "policy" => "deferred"))
    end

    # The same rebase, over an issue that did commit work: its rebased red
    # commit matches, its work does not, and the work is what lands.
    it "still gates and lands a rebased issue whose work goes past its red commit" do
      write_epic([issue("a"), issue("b")])
      %w[a b].each { |id| approve_plan(id) }

      result = driven(width: 2)

      expect(result.reported).to be_empty
      expect(result.landed.map(&:issue_id)).to eq(%w[a b])
      expect(git(repo, "ls-tree", "-r", "--name-only", "refs/heads/epic/demo").split("\n"))
        .to include("a.txt", "b.txt", "red_b.txt")
    end

    # A config edited between two issues must not judge the second issue's plan
    # under a layout its red step never wrote under.
    it "resolves the project's layout once per run, however many issues it carries" do
      write_epic([issue("a"), issue("b")])
      %w[a b].each { |id| approve_plan(id) }
      allow(Lain::Config).to receive(:test_layout).and_call_original

      result = driven(width: 1)

      expect(result.landed.map(&:issue_id)).to eq(%w[a b])
      expect(Lain::Config).to have_received(:test_layout).once
    end

    # The project's lint runs in each actor's own checkout before retirement
    # anchors it, and what it found rides the retirement's handback record.
    describe "with an isolation lint" do
      let(:lint) do
        "case \"$(git log -1 --format=%s)|$(pwd -P)\" in \"work for \"*\"|#{worktree_root}/\"*) ;; *) exit 1;; esac"
      end
      let(:config) do
        Lain::Config.new(epics: Lain::Config::Epics.new(home: :xdg, gates: hands_off),
                         isolation: { "lint" => ["sh", "-c", lint] })
      end

      it "lints each actor's leased checkout and journals the checks on its retirement" do
        write_epic([issue("a"), issue("b")])
        %w[a b].each { |id| approve_plan(id) }
        journal = RecordingChannel.new

        result = driven(width: 1, journal:)

        expect(result.landed.map(&:issue_id)).to eq(%w[a b])
        expect(journal.events.grep(Lain::Telemetry::Handback).map { |record| record.checks["outcome"] })
          .to eq(%w[passed passed])
      end
    end

    # Each epic lands in a checkout of its own, so an earlier epic's checkout
    # standing in the project neither blocks a second epic nor is re-pointed
    # under it -- which is also what lets two epics run at once.
    it "cuts a separate landing checkout for a second epic, leaving the first epic's standing" do
      write_epic([issue("p", status: "pending")], slug: "plans")
      factory_over(mount("plans"), record: chronicle).run(width: 1)
      write_epic([issue("a")], slug: "tiny")
      approve_plan("a", slug: "tiny")
      git(repo, "switch", "-q", "main")

      result = driven(width: 1, slug: "tiny")

      expect(result.reported).to be_empty
      expect(result.landed.map(&:issue_id)).to eq(["a"])
      expect(contains?(result.landed.first.sha, slug: "tiny")).to be(true)
      expect(git(landing_checkout("tiny"), "symbolic-ref", "HEAD")).to eq("refs/heads/epic/tiny")
      expect(git(landing_checkout("plans"), "symbolic-ref", "HEAD")).to eq("refs/heads/epic/plans")
    end

    # The per-project checkout an older layout cut stood at `landing`. The
    # per-epic ones sit under a different name, so none can be a directory
    # inside it, and reaping the old checkout -- `worktree remove --force`
    # deletes its whole tree -- cannot take a live landing checkout with it.
    it "keeps its landing checkout disjoint from a legacy one, so removing the legacy one leaves it intact" do
      legacy = File.join(worktree_root, "landing")
      git(repo, "worktree", "add", "-q", "--detach", legacy, "main")
      write_epic([issue("a")])
      approve_plan("a")
      git(repo, "switch", "-q", "main")

      result = driven(width: 1)
      git(repo, "worktree", "remove", "--force", legacy)

      expect(result.landed.map(&:issue_id)).to eq(["a"])
      expect(landing_checkout).not_to start_with("#{legacy}/")
      expect(git(landing_checkout, "symbolic-ref", "HEAD")).to eq("refs/heads/epic/demo")
      expect(git(repo, "worktree", "list", "--porcelain")).to include("worktree #{landing_checkout}\n")
    end

    # The driver lands through a candidate commit verified in a scratch
    # checkout, so a red verify leaves the epic's branch where it stood.
    describe "with a verify command" do
      let(:config) do
        Lain::Config.new(epics: Lain::Config::Epics.new(home: :xdg, gates: hands_off),
                         isolation: { "verify" => ["sh", "-c", verify] })
      end

      context "when it passes" do
        let(:verify) { "exit 0" }

        # From main, so the landing runs in lain's own checkout, and the
        # scratch checkout is still the project's, where a drainer finds it.
        it "lands the issue onto the epic's branch, verified in the project's scratch checkout" do
          write_epic([issue("a")])
          approve_plan("a")
          git(repo, "switch", "-q", "main")
          verify_tree = Lain::Isolation::VerifyCheckout.for(repo_root: repo, branch: "epic/demo", paths:, keep: []).path

          result = driven(width: 1)

          expect(result.landed.map(&:issue_id)).to eq(["a"])
          expect(contains?(result.landed.first.sha)).to be(true)
          expect(git(repo, "worktree", "list", "--porcelain")).to include("worktree #{verify_tree}\n")
        end
      end

      context "when it fails" do
        let(:verify) { "exit 1" }

        it "reports the issue as declined and leaves the epic's branch where it was" do
          write_epic([issue("a")])
          approve_plan("a")
          epic_branch
          before = epic_tip

          result = driven(width: 1)

          expect(result.landed).to be_empty
          expect(result.reported.map(&:issue_id)).to eq(["a"])
          expect(result.reported.first.reason).to include("declined")
          expect(epic_tip).to eq(before)
        end
      end
    end

    # A lock that still holds is somebody else's run, or a human's: breaking
    # it would put two landings in one checkout.
    it "refuses to merge in a landing checkout something else still holds, and leaves that lock alone" do
      write_epic([issue("a")])
      approve_plan("a")
      driven(width: 1)
      git(repo, "worktree", "lock", "--reason", "a human's", landing_checkout)

      expect { driven(width: 1) }.to raise_error(Lain::Error, /landing checkout .*a human's/)
      expect(lock_of(landing_checkout)).to eq("locked a human's")
    end

    # NOTHING IS LEASED FOR AN ISSUE THAT CANNOT HAVE FAILING TESTS. The red
    # step writes tests for the ONE source file the plan names, so a plan that
    # names none is refused where the plan is read -- before an actor, a
    # checkout or a branch exists. The refusal is the issue's, and the run goes
    # on carrying whatever else it can.
    it "refuses an issue whose plan declares no subject, and spawns no actor for it" do
      write_epic([issue("a", subject: nil)])
      home.issue("a").write("the prose for a, with no subject line\n")
      approve_plan("a")
      git(repo, "switch", "-q", "main")

      result = driven(width: 1)

      expect(result.landed).to be_empty
      expect(result.reported.map(&:issue_id)).to eq(["a"])
      expect(result.reported.first.reason).to include("declares no test subject")
      expect(log).to be_empty
    end

    # Scenario: the epic driver reads the subject from the issue
    it "writes the tests against the subject the issue carries, with the plan declaring none" do
      write_epic([issue("a", level: "seam")])
      home.issue("a").write("the prose for a, with no subject line\n")
      approve_plan("a")
      git(repo, "switch", "-q", "main")

      result = driven(width: 1)

      expect(result.reported).to be_empty
      expect(log).to include([:subject, "a", "app/models/order.rb", "seam"])
    end

    # A refused launch holds no room at width 1, so the issue behind it is
    # launched in its place rather than the run ending with nothing live.
    it "launches the next issue when the first one's plan declares no subject" do
      write_epic([issue("a", subject: nil), issue("b")])
      home.issue("a").write("the prose for a, with no subject line\n")
      %w[a b].each { |id| approve_plan(id) }
      git(repo, "switch", "-q", "main")

      result = driven(width: 1)

      expect(result.reported.map(&:issue_id)).to eq(["a"])
      expect(result.reported.first.reason).to include("declares no test subject")
      expect(result.landed.map(&:issue_id)).to eq(["b"])
      expect(log.select { |row| row.first == :launched }.map { |row| row[1] }).to eq(["b"])
    end

    # Scenario: the driver will not start issues over an unreadable sign-off.
    # Torn after the chat mounted: a mount over the torn line already costs
    # the chat its epic, and says which line, at startup.
    it "refuses to start over a torn issue_plan sign-off, naming the file, and launches nothing" do
      write_epic([issue("a")])
      approve_plan("a")
      git(repo, "switch", "-q", "main")
      factory = factory_over(mount, actors: ->(fleet) { FactorySpecActors.new(fleet, log, repo) },
                                    record: chronicle)
      path = File.join(paths.filing_dir(root: repo), "fixture.ndjson")
      File.write(path, File.read(path).then { |line| line[0, line.size / 2] })

      expect { factory.run(width: 1) }
        .to raise_error(Lain::Journal::SessionJournals::Unreadable, /fixture\.ndjson.*line 1/)
      expect(log).to be_empty
    end

    # One writer for pending -> in_flight, and it is the plan approval. An
    # issue the fold still calls pending is reported, never launched -- the
    # landing would refuse it anyway.
    # The driver's plan check and the stage boundary read one verdict, the
    # partition's newest: a plan approved, revised, denied and reverted is not
    # approved until it is decided again -- and then the run carries it.
    it "refuses a reverted plan whose revision was denied until it is submitted again, then lands it" do
      write_epic([issue("a")])
      approve_plan("a")
      original = home.issue("a").read
      home.issue("a").write("#{original}revised\n")
      journaled(Lain::Epic::GateDecision.new(artifact_digest: approved_plan("a").digest, epic_slug: "demo",
                                             stage: "issue_plan",
                                             verdict: Lain::Approval::Verdict::Deny.new, answered_by: "human",
                                             policy: "signoff", latency: 0.0, issue_id: "a"))
      home.issue("a").write(original)
      git(repo, "switch", "-q", "main")

      refused = driven(width: 1)

      expect(refused.reported.map { |report| [report.issue_id, report.reason] })
        .to contain_exactly(["a", a_string_including("issue_plan", "not approved")])
      expect(log).to be_empty

      Lain::CLI::EpicSubmit.new(root: repo, paths:, config:).submit("issue_plan", "demo", issue: "a")

      expect(driven(width: 1).landed.map(&:issue_id)).to eq(["a"])
    end

    it "reports a pending issue and launches nothing for it" do
      write_epic([issue("a", status: "pending")])
      approve_plan("a")
      git(repo, "switch", "-q", "main")

      result = driven(width: 1)

      expect(result.landed).to be_empty
      expect(result.reported.map(&:issue_id)).to eq(["a"])
      expect(log).to be_empty
    end
  end

  # The production launch: the real IssueActor, whose red step's test_engineer
  # and whose actor share one scripted provider. The actor answers once and
  # commits nothing, so the red step's commit is all its retirement anchors.
  # A role child that ends at its ceiling leaves its issue parked on a question rather than reported, while the
  # run goes on with the issues that are ready.
  describe "a role child that ends at its ceiling" do
    def ceilinged(*ids) = ->(fleet) { FactorySpecCeilingActors.new(scripted.call(fleet), ceilinged: ids) }

    def two_ready_issues
      write_epic([issue("a"), issue("b")])
      %w[a b].each { |id| approve_plan(id) }
      git(repo, "switch", "-q", "main")
    end

    def ceilinged_run(asker)
      two_ready_issues
      factory_over(mount, actors: ceilinged("a"), record: chronicle, asker:).run(width: 2)
    end

    def launched = log.select { |row| row.first == :launched }.map { |row| row[1] }

    it "launches the other ready issue, asks relaunch or stop naming the role and the ceiling, then relaunches" do
      asker = FactorySpecAsker.new("relaunch")

      result = ceilinged_run(asker)

      expect(asker.asked.size).to eq(1)
      expect(asker.asked.first).to include("a", "test_engineer", "iterations", "relaunch", "stop")
      expect(launched).to eq(%w[b a])
      expect(result.landed.map(&:issue_id)).to contain_exactly("a", "b")
      expect(result.reported).to be_empty
      expect(result.to_s).to end_with("2 landed, 0 left for you")
    end

    it "leaves the issue reported as stopped on stop, and lands the other" do
      asker = FactorySpecAsker.new("stop")

      result = ceilinged_run(asker)

      expect(asker.asked.size).to eq(1)
      expect(launched).to eq(%w[b])
      expect(result.landed.map(&:issue_id)).to eq(%w[b])
      expect(result.reported.map(&:issue_id)).to eq(%w[a])
      expect(result.reported.first.reason).to include("test_engineer", "iterations")
    end

    it "keeps today's end when nobody can be asked: the issue is reported at once, never relaunched" do
      asker = FactorySpecAsker.new(Lain::Tools::AskHuman::Unattended::REFUSAL)

      result = ceilinged_run(asker)

      expect(launched).to eq(%w[b])
      expect(result.landed.map(&:issue_id)).to eq(%w[b])
      expect(result.reported.map(&:issue_id)).to eq(%w[a])
      expect(result.reported.first.reason).to include("test_engineer", "iterations")
    end

    # The orchestrator's own ceiling reaches the driver on its row as data, not in the words of its cause.
    describe "when the issue orchestrator itself ends at its ceiling" do
      def orchestrators(idle:)
        lambda do |fleet|
          FactorySpecCeilingOrchestrators.new(
            first: FactorySpecActors.new(fleet, log, repo, idle:, actor: FactorySpecCeilingActor),
            later: FactorySpecActors.new(fleet, log, repo), ceilinged: %w[a]
          )
        end
      end

      def orchestrated(asker, idle:)
        two_ready_issues
        factory_over(mount, actors: orchestrators(idle:), record: chronicle, asker:).run(width: 2)
      end

      it "parks an issue that committed nothing past its red step, and relaunches it on relaunch" do
        asker = FactorySpecAsker.new("relaunch")

        result = orchestrated(asker, idle: %w[a])

        expect(asker.asked.size).to eq(1)
        expect(asker.asked.first).to include("a", "issue_orchestrator", "iterations", "relaunch", "stop")
        expect(result.landed.map(&:issue_id)).to contain_exactly("a", "b")
        expect(result.reported).to be_empty
      end

      it "reports it with the ceiling sentence on stop, and lands the other" do
        result = orchestrated(FactorySpecAsker.new("stop"), idle: %w[a])

        expect(result.landed.map(&:issue_id)).to eq(%w[b])
        expect(result.reported.map(&:issue_id)).to eq(%w[a])
        expect(result.reported.first.reason).to include("issue_orchestrator", "iterations")
      end

      it "keeps today's end when nobody can be asked" do
        result = orchestrated(FactorySpecAsker.new(Lain::Tools::AskHuman::Unattended::REFUSAL), idle: %w[a])

        expect(result.landed.map(&:issue_id)).to eq(%w[b])
        expect(result.reported.map(&:issue_id)).to eq(%w[a])
      end

      it "parks nothing and gates the commits of one that got work in before its ceiling" do
        asker = FactorySpecAsker.new("relaunch")

        result = orchestrated(asker, idle: [])

        expect(asker.asked).to be_empty
        expect(result.landed.map(&:issue_id)).to contain_exactly("a", "b")
        expect(result.landed.find { |entry| entry.issue_id == "a" }.note).to include("ceiling is 25")
        expect(launched).to eq(%w[a b])
      end
    end
  end

  describe "the red step, over a gitignored project config" do
    let(:target) { "spec/unit/models/order_spec.rb" }
    let(:red) do
      "# frozen_string_literal: true\n\nrequire_relative \"../../../app/models/order\"\n\n" \
        "RSpec.describe Order do\n  it(\"totals its lines\") { expect(Order.new.total).to eq(3) }\nend\n"
    end
    let(:provider) do
      Lain::Provider::Mock.new(responses: [
                                 tool_response(["m1", "bash", { "command" => guarded("mkdir -p spec/unit/models") }]),
                                 tool_response(["w1", "write_file", { "path" => target, "content" => red }]),
                                 text_response("wrote the spec"), text_response("plan done")
                               ])
    end

    def guarded(command)
      "case \"$(pwd -P)\" in #{@root}/*) ;; *) echo \"refusing outside the fixture: $(pwd -P)\" >&2; exit 1;; " \
        "esac; #{command}"
    end

    # A Gemfile, so the suite runner the red step detects is rspec's.
    it "writes the generated tests, and reports an actor that committed nothing past them without a gate" do
      File.write(File.join(repo, "Gemfile"), "source \"https://rubygems.org\"\n")
      git(repo, "add", "Gemfile")
      ignore_config
      write_epic([issue("a")])
      approve_plan("a")
      git(repo, "switch", "-q", "main")

      result = factory_over(mount, record: chronicle).run(width: 1)

      anchor = Lain::Isolation::Worktree::Handback::Naming.new("issue.demo.a.1").ref
      expect(git(repo, "show", "--name-only", "--format=", anchor).split("\n")).to eq([target])
      expect(result.landed).to be_empty
      expect(result.reported.map(&:issue_id)).to eq(["a"])
      expect(result.reported.first.reason).to include("committed no work")
      expect(journaled_decisions.map { |decision| decision["stage"] }).not_to include("implementation")
    end

    def with_author_env(name, email)
      prior = ENV.values_at("GIT_AUTHOR_NAME", "GIT_AUTHOR_EMAIL")
      ENV["GIT_AUTHOR_NAME"] = name
      ENV["GIT_AUTHOR_EMAIL"] = email
      yield
    ensure
      ENV["GIT_AUTHOR_NAME"], ENV["GIT_AUTHOR_EMAIL"] = prior
    end

    # The fixture pins signing off locally; `signing_left_to_global` takes that pin away so a global
    # `commit.gpgsign` would reach the commit. The author env stands for a caller's own identity.
    def red_step_under_hostile_config(signing_left_to_global: false)
      seed_red_fixture(signing_left_to_global:)
      write_epic([issue("a")])
      approve_plan("a")
      git(repo, "switch", "-q", "main")

      with_author_env("Env Author", "env@example.test") do
        IsolatedGitConfig.hostile(path_for_marker: global_marker) do
          factory_over(mount, record: chronicle).run(width: 1)
        end
      end
    end

    def seed_red_fixture(signing_left_to_global:)
      File.write(File.join(repo, "Gemfile"), "source \"https://rubygems.org\"\n")
      git(repo, "add", "Gemfile")
      ignore_config
      git(repo, "config", "--unset", "core.hooksPath")
      git(repo, "config", "--unset", "commit.gpgsign") if signing_left_to_global
      git(repo, "config", "user.name", "Pinned Local")
      git(repo, "config", "user.email", "pinned@example.test")
      hook = File.join(repo, ".git", "hooks", "post-commit")
      File.write(hook, "#!/bin/sh\ntouch #{project_marker}\n")
      FileUtils.chmod(0o755, hook)
    end

    def global_marker = File.join(@root, "global-hook-ran")
    def project_marker = File.join(@root, "project-hook-ran")

    def red_commit(format)
      anchor = Lain::Isolation::Worktree::Handback::Naming.new("issue.demo.a.1").ref
      git(repo, "show", "-s", "--format=#{format}", anchor)
    end

    it "commits the red step under the pinned identity, with no global hook and only the project's post-commit" do
      red_step_under_hostile_config

      expect([red_commit("%an|%ae|%cn|%ce"), File.exist?(global_marker), File.exist?(project_marker)])
        .to eq(["Pinned Local|pinned@example.test|Pinned Local|pinned@example.test", false, true])
    end

    it "commits the red step unsigned although the global config signs every commit" do
      red_step_under_hostile_config(signing_left_to_global: true)

      expect(red_commit("%G?")).to eq("N")
    end

    it "runs the red step with the declared preset when the checkout has no Gemfile" do
      ignore_config
      write_epic([issue("a")])
      approve_plan("a")
      git(repo, "switch", "-q", "main")

      result = factory_over(mount, record: chronicle, asker: FactorySpecAsker.new("delete")).run(width: 1)

      expect(git(repo, "show", "--name-only", "--format=", Lain::Isolation::Worktree::Handback::Naming.new("issue.demo.a.1").ref).split("\n"))
        .to eq([target])
      expect(result.to_s).not_to include("no test framework detected")
    end

    # What an earlier run of issue a left: its lain-owned branch, cut at main
    # and carrying a commit of its own.
    def earlier_branch
      git(repo, "branch", "lain/issue/demo/a", "main")
      git(repo, "update-ref", "refs/lain/owned/heads/lain/issue/demo/a", git(repo, "rev-parse", "main"))
      git(repo, "switch", "-q", "lain/issue/demo/a")
      File.write(File.join(repo, "earlier.txt"), "an earlier run's work\n")
      git(repo, "add", "earlier.txt")
      git(repo, "commit", "-q", "-m", "earlier run")
      git(repo, "switch", "-q", "main")
      git(repo, "rev-parse", "lain/issue/demo/a")
    end

    it "asks once over an earlier run's issue branches, and on delete cuts fresh and names where each old tip went" do
      File.write(File.join(repo, "Gemfile"), "source \"https://rubygems.org\"\n")
      git(repo, "add", "Gemfile")
      ignore_config
      write_epic([issue("a")])
      approve_plan("a")
      git(repo, "switch", "-q", "main")
      old = earlier_branch
      asker = FactorySpecAsker.new("delete")

      result = factory_over(mount, record: chronicle, asker:).run(width: 1)

      kept = git(repo, "for-each-ref", "--points-at", old, "--format=%(refname)", "refs/lain/worker/")
      expect(asker.asked.size).to eq(1)
      expect(asker.asked.first).to include("lain/issue/demo/a")
      expect(kept).to start_with("refs/lain/worker/")
      expect(git(repo, "rev-parse", "lain/issue/demo/a^")).to eq(epic_tip)
      expect(git(repo, "rev-parse", "refs/lain/owned/heads/lain/issue/demo/a")).to eq(epic_tip)
      expect(result.to_s).to include("deleted lain/issue/demo/a, its old tip kept at #{kept}")
    end

    context "when the config sets a short approval timeout" do
      let(:config) do
        Lain::Config.new(epics: Lain::Config::Epics.new(home: :xdg, gates: hands_off), approval_timeout: 0.2)
      end

      it "keeps the earlier branches once the question outlasts it" do
        File.write(File.join(repo, "Gemfile"), "source \"https://rubygems.org\"\n")
        git(repo, "add", "Gemfile")
        ignore_config
        write_epic([issue("a")])
        approve_plan("a")
        git(repo, "switch", "-q", "main")
        old = earlier_branch

        asker = FactorySpecSilentAsker.new

        result = factory_over(mount, record: chronicle, asker:).run(width: 1)

        expect(asker.asked.size).to eq(1)
        expect(result.to_s).not_to include("deleted")
        expect { git(repo, "merge-base", "--is-ancestor", old, "lain/issue/demo/a") }.not_to raise_error
        expect(git(repo, "for-each-ref", "--points-at", old, "--format=%(refname)", "refs/lain/worker/")).to be_empty
      end
    end
  end

  # WHETHER AN ACTOR COMMITTED WORK IS A QUESTION ABOUT THE NET DIFF. b makes
  # its red commit at launch and then, while graded after a has landed, does
  # one thing to its branch; the answer has to follow what the branch would
  # change on the epic, not how its history happens to be shaped.
  describe "judging whether an actor committed work past its red commit" do
    def sh(dir, *) = git(dir, *)

    def red_b = "red for b\n"

    def retired_b(width: 2, files_a: {}, &behaviour)
      write_epic([issue("a"), issue("b")])
      %w[a b].each { |id| approve_plan(id) }
      seam = ->(issue_id, row) { yield(row.lease.worker_env.cwd) if issue_id == "b" }
      result = driven(width:, grading: seam, idle: ["b"], files: files_a)
      [result, journaled_decisions.select { |decision| decision["stage"] == "implementation" }
                                  .map { |decision| decision["issue_id"] }]
    end

    def epic_files = git(repo, "ls-tree", "-r", "--name-only", "refs/heads/epic/demo").split("\n")

    def expect_no_work(result, gated)
      expect(result.reported.map(&:issue_id)).to eq(["b"])
      expect(result.reported.first.reason).to include("committed no work")
      expect(gated).to eq(["a"])
      expect(epic_files).not_to include("red_b.txt")
    end

    def expect_gated(gated) = expect(gated).to eq(%w[a b])

    it "calls a revert of the red commit followed by the same patch again no work" do
      result, gated = retired_b do |dir|
        sh(dir, "revert", "--no-edit", "HEAD")
        File.write(File.join(dir, "red_b.txt"), red_b)
        sh(dir, "add", "-A")
        sh(dir, "commit", "-q", "-m", "re-add red")
      end

      expect_no_work(result, gated)
    end

    it "calls an empty commit on top of the red commit no work" do
      result, gated = retired_b { |dir| sh(dir, "commit", "-q", "--allow-empty", "-m", "nothing") }

      expect_no_work(result, gated)
    end

    it "calls a red commit amended in its message alone no work" do
      result, gated = retired_b { |dir| sh(dir, "commit", "-q", "--amend", "-m", "renamed red") }

      expect_no_work(result, gated)
    end

    # a's landing writes red_b.txt differently, so b's rebase conflicts and its
    # unrebased red commit is what retirement anchors.
    it "calls an idle actor whose rebase conflicted on its red file no work" do
      result, gated = retired_b(files_a: { "red_b.txt" => "a's conflicting content\n" }) { |_dir| nil }

      expect(result.reported.map(&:issue_id)).to eq(["b"])
      expect(result.reported.first.reason).to include("committed no work")
      expect(gated).to eq(["a"])
    end

    it "gates and lands real work committed inside a merge of the epic's tip" do
      result, gated = retired_b do |dir|
        sh(dir, "merge", "-q", "--no-ff", "--no-commit", "refs/heads/epic/demo")
        File.write(File.join(dir, "merged.txt"), "work done in the merge\n")
        sh(dir, "add", "-A")
        sh(dir, "commit", "-q", "-m", "merge with work")
      end

      expect_gated(gated)
      expect(result.landed.map(&:issue_id)).to eq(%w[a b])
      expect(epic_files).to include("merged.txt")
    end

    it "gates work squashed into the red commit" do
      result, gated = retired_b do |dir|
        File.write(File.join(dir, "b.txt"), "b's work\n")
        sh(dir, "add", "-A")
        sh(dir, "commit", "-q", "--amend", "-m", "red for b")
      end

      expect_gated(gated)
      expect(result.landed.map(&:issue_id)).to eq(%w[a b])
    end

    # Rewriting the failing tests is not an implementation, but it is a change
    # a human has to see: the gate is where they see it.
    it "gates a red commit amended to rewrite its tests" do
      _result, gated = retired_b do |dir|
        File.write(File.join(dir, "red_b.txt"), "weakened\n")
        sh(dir, "commit", "-q", "-a", "--amend", "-m", "red for b")
      end

      expect_gated(gated)
    end

    it "gates work committed past a red file whose rebase conflicted" do
      _result, gated = retired_b(files_a: { "red_b.txt" => "a's conflicting content\n" }) do |dir|
        File.write(File.join(dir, "b.txt"), "b's work\n")
        sh(dir, "add", "-A")
        sh(dir, "commit", "-q", "-m", "b work")
      end

      expect_gated(gated)
    end
  end

  # Retirement rebases the actor's branch, so the tree the gate names is the
  # anchored sha, not the checkout the actor held: that sha is what is tested.
  describe "testing the anchored tip before the implementation gate" do
    def chat_records
      File.readlines(File.join(paths.filing_dir(root: repo), "chat.ndjson")).map { |line| JSON.parse(line) }
    end

    def anchored_sha(issue_id) = git(repo, "rev-parse", anchor_ref(issue_id))

    def anchor_ref(issue_id) = Lain::Isolation::Worktree::Handback::Naming.new("issue.demo.#{issue_id}.1").ref

    def broken_spec = "# frozen_string_literal: true\n\nUndefinedOrderHelper.install\n"

    def detached_worktrees = git(repo, "worktree", "list", "--porcelain").split("\n\n").grep(/^detached$/)

    # The suite runs in its own pid namespace, so its own pid names nothing here; its argv does.
    def slow_suite_sleep = "61.0731"

    def sleeping_suites
      Dir.glob("/proc/[0-9]*/cmdline").select do |path|
        File.binread(path).split("\0") == ["sleep", slow_suite_sleep]
      rescue SystemCallError
        false
      end
    end

    it "journals a red tip's run against the anchored sha, before the gate's question, and leaves no worktree" do
      write_epic([issue("a")])
      approve_plan("a")

      driven(width: 1, files: { "spec/unit/models/order_spec.rb" => broken_spec })

      records = chat_records
      ran = records.index { |row| row["type"] == "tests_ran" }
      gated = records.index { |row| row["type"] == "gate_decision" && row["stage"] == "implementation" }
      expect(records.fetch(ran)).to include("issue_id" => "a", "sha" => anchored_sha("a"), "ran" => true,
                                            "errors" => 1)
      expect(ran).to be < gated
      expect(detached_worktrees).to be_empty
    end

    it "journals that nothing ran, and why, when the project declares no tests preset" do
      git(repo, "rm", "-q", ".lain/config.rb")
      git(repo, "commit", "-q", "-m", "declare no tests preset")
      write_epic([issue("a")])
      approve_plan("a")

      driven(width: 1)

      ran = chat_records.select { |row| row["type"] == "tests_ran" }
      expect(ran.map { |row| row.slice("issue_id", "ran") }).to eq([{ "issue_id" => "a", "ran" => false }])
      expect(ran.first["why"]).to include("no tests preset")
    end

    it "answers a manual red step's tip test without yielding, and a red one by yielding" do
      manual = Lain::CLI::EpicDriver::IssueTests::Manual.new(base: "abc")
      red = Lain::CLI::EpicDriver::IssueTests::Red.new(record: nil, run: nil, sha: "abc")

      expect(manual.tip_tested("a", "def") { raise "ran" }).to have_attributes(ran: false, why: "judged by a human")
      expect(red.tip_tested("a", "def") { :ran }).to eq(:ran)
    end

    it "runs no tests for a manual issue and tells the gate a human judges it" do
      write_epic([issue("a", level: "manual")])
      approve_plan("a")

      driven(width: 1, manual: %w[a])

      expect(chat_records.map { |row| row["type"] }).not_to include("tests_ran")
      expect(File.read(File.join(paths.filing_dir(root: repo), "chat.ndjson"))).to include("judged by a human")
    end

    it "journals that no test command applies when a cargo project has no Cargo.toml" do
      File.write(File.join(repo, ".lain/config.rb"), "tests preset: :cargo, source_roots: %w[app]\n")
      git(repo, "commit", "-q", "-am", "declare the cargo preset")
      trust_project(repo, paths:)
      trust_project(repo)
      write_epic([issue("a")])
      approve_plan("a")

      driven(width: 1)

      ran = chat_records.select { |row| row["type"] == "tests_ran" }
      expect(ran.map { |row| row.values_at("ran", "why") })
        .to eq([[false, "no Cargo.toml, so no test command applies"]])
    end

    # A preset with no adapter yet is a suite lain cannot run, which the gate
    # reports; it is no reason to refuse the whole run.
    it "journals that nothing ran, naming the preset, when the declared preset has no adapter" do
      File.write(File.join(repo, ".lain/config.rb"), "tests preset: :minitest, source_roots: %w[app]\n")
      git(repo, "commit", "-q", "-am", "declare the minitest preset")
      trust_project(repo, paths:)
      trust_project(repo)
      write_epic([issue("a")])
      approve_plan("a")

      driven(width: 1)

      ran = chat_records.select { |row| row["type"] == "tests_ran" }
      expect(ran.map { |row| row.slice("issue_id", "ran") }).to eq([{ "issue_id" => "a", "ran" => false }])
      expect(ran.first["why"]).to include("minitest")
    end

    # A human who closes the session mid-suite is not kept waiting out the
    # harness's bound: the suite's child is killed and its checkout removed.
    it "stops a slow suite when the run is interrupted, leaving no child and no worktree" do
      marker = File.join(worktree_root, "tips", "*", "suite-started")
      slow = "File.write(\"suite-started\", \"\")\nexec(\"sleep\", #{slow_suite_sleep.inspect})\n"
      write_epic([issue("a")])
      approve_plan("a")
      began = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      result = driven(width: 1, files: { "spec/unit/models/order_spec.rb" => slow },
                      interrupt: -> { Dir.glob(marker).any? })

      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - began).to be < 30
      expect(result.reported.map(&:issue_id)).to eq(["a"])
      expect(result.reported.first.reason).to eq(Lain::CLI::EpicDriver::Run::TESTS_STOPPED)
      expect(sleeping_suites).to be_empty
      expect(detached_worktrees).to be_empty
      expect(Dir.children(File.join(worktree_root, "tips"))).to be_empty
    end
  end

  describe "DeclaredHarness" do
    let(:layout_for) { ->(timeout) { Lain::TestLayout.preset("cargo").with(timeout:) } }

    it "hands the layout's timeout to the harness it builds" do
      allow(Lain::Grader::TestHarness).to receive(:new).and_call_original

      Lain::CLI::EpicDriver::DeclaredHarness.for(layout_for.call(1800)).call(repo)

      expect(Lain::Grader::TestHarness).to have_received(:new).with(repo, adapter: anything, timeout: 1800,
                                                                          box: anything)
    end

    it "builds the harness over the box HostBox.detect found, not the env scrub by default" do
      box = Object.new
      allow(Lain::Isolation::HostBox).to receive(:detect).and_return(box)
      allow(Lain::Grader::TestHarness).to receive(:new).and_call_original

      Lain::CLI::EpicDriver::DeclaredHarness.for(layout_for.call(1800)).call(repo)

      expect(Lain::Grader::TestHarness).to have_received(:new).with(repo, adapter: anything, timeout: 1800, box:)
    end

    it "builds an adapter that names a missing package's manifest by the layout's source roots" do
      layout = Lain::TestLayout.from({ "preset" => "cargo", "source_roots" => ["crates/a/src"] }, path: nil)
      harness = Lain::CLI::EpicDriver::DeclaredHarness.for(layout).call(repo)
      allow(harness.adapter).to receive(:packages).and_return({})

      expect { harness.adapter.command(paths: ["crates/a/src/foo/tests/x.rs"]) }
        .to raise_error(Lain::Error, %r{no crates/a/Cargo\.toml})
    end

    it "keeps the harness's 300 when the layout names none" do
      allow(Lain::Grader::TestHarness).to receive(:new).and_call_original

      Lain::CLI::EpicDriver::DeclaredHarness.for(Lain::TestLayout.preset("cargo")).call(repo)

      expect(Lain::Grader::TestHarness).to have_received(:new).with(repo, adapter: anything, timeout: 300,
                                                                          box: anything)
    end
  end

  # Two runs starting together after a crash both find the dead run's lock.
  # Taking it over has to be a compare-and-swap, or the one that judged it
  # second unlocks the first one's live lock and both merge in one checkout.
  describe "LandingCheckout taking over a dead lock" do
    let(:branch) { Lain::Isolation::WorkingBranch.epic("demo", repo_root: repo) }
    let(:sleepers) { Array.new(2) { Process.spawn("sleep", "60") } }

    after { sleepers.each { |pid| Process.kill("KILL", pid).then { Process.wait(pid) } } }

    def held_by(pid, shell_out_factory: Lain::Shell::Out.public_method(:new))
      described_class::LandingCheckout.new(repo_root: repo, path: landing_checkout, branch:, shell_out_factory:,
                                           process_table: Lain::Isolation::LeaseLock::ProcessTable.new(pid:))
    end

    # Runs `act` once, just after the first `git worktree list` the subject
    # reads, so the other run acts between this one's look and its take-over.
    def after_first_listing(&act)
      pending = [act]
      lambda do |*argv, **options|
        shell = Lain::Shell::Out.new(*argv, **options)
        interleaved = argv.include?("list") && pending.shift
        interleaved ? then_acting(shell, interleaved) : shell
      end
    end

    def then_acting(shell, act)
      shell.tap { |out| out.define_singleton_method(:run_command) { super().tap { act.call } } }
    end

    it "lets exactly one of two runs take it, and leaves the winner's lock standing" do
      described_class::LandingCheckout.new(repo_root: repo, path: landing_checkout, branch:).cut.release
      dead = Process.spawn("true").tap { |pid| Process.wait(pid) }
      git(repo, "worktree", "lock", "--reason", "lain-lease pid=#{dead} start=1 host=#{Socket.gethostname}",
          landing_checkout)
      second = held_by(sleepers.last)
      first = held_by(sleepers.first, shell_out_factory: after_first_listing { second.cut })

      expect { first.cut }.to raise_error(Lain::Error, /landing checkout/)
      expect(lock_of(landing_checkout)).to include("lain-lease pid=#{sleepers.last} ")
    end
  end

  # lain's git refuses the lazy fetch, so a partial clone's epic branch cannot be checked out to land on.
  describe "LandingCheckout in a partial clone that never fetched the branch's files" do
    it "refuses naming the partial clone and how to make it whole" do
      clone = File.join(@root, "clone")
      git(repo, "config", "uploadpack.allowFilter", "true")
      SeedRepo.git(@root, "clone", "-q", "--no-checkout", "--filter=blob:none", "file://#{repo}", clone)
      branch = Lain::Isolation::WorkingBranch.epic("demo", repo_root: clone)
      landing = described_class::LandingCheckout.new(repo_root: clone, path: File.join(@root, "landing"), branch:)

      expect { landing.cut }.to raise_error(Lain::Error, /partial clone.*git fetch --refetch.*full clone/m)
    end
  end

  # A human's /stop reaches the run in flight on the epic's own supervisor,
  # which the chat's fleet never names.
  describe "a stop by the human mid-issue" do
    def anchor_of(issue_id) = Lain::Isolation::Worktree::Handback::Naming.new("issue.demo.#{issue_id}.1").ref

    it "stops the actor mid-turn, anchors its work, opens no gate, and releases its lease" do
      write_epic([issue("a")])
      approve_plan("a")
      git(repo, "switch", "-q", "main")
      actors = ->(fleet) { FactorySpecActors.new(fleet, log, repo, actor: FactorySpecWorkingActor) }
      factory = factory_over(mount, actors:, record: chronicle)
      named = nil

      result = Sync do |task|
        task.async do
          1000.times { sleep 0.01 unless log.any? { |row| row.first == :worked } }
          sleep 0.2
          named = factory.stop
        end
        factory.run(width: 1)
      end

      anchored = git(repo, "rev-parse", anchor_of("a"))
      expect(named).to eq(Lain::CLI::EpicDriver::Run::Halt.new(halted: true, issues: ["a"]))
      expect(git(repo, "ls-tree", "--name-only", anchored).split("\n")).to include("a.txt")
      expect(result.reported.map(&:reason).join).to include("stopped by the human").and include(anchored)
      expect(result.landed).to be_empty
      expect(git(repo, "worktree", "list")).not_to include("issue.demo.a")
      expect(factory.stop).to eq(Lain::CLI::EpicDriver::Run::Halt.none)
    end

    # A run that raised leaves issues in its loop; a /stop after it must not
    # name them as though they were still running.
    it "names nothing once a run has raised out of the driver" do
      write_epic([issue("a"), issue("b")])
      %w[a b].each { |id| approve_plan(id) }
      git(repo, "switch", "-q", "main")
      torn = Lain::Epic::SignoffQueue::UnreadableRecord.new("the gate_decision record cannot be read")
      actors = lambda do |fleet|
        scripted_actors = FactorySpecActors.new(fleet, log, repo)
        ->(issue_id, **options) { issue_id == "b" ? raise(torn) : scripted_actors.call(issue_id, **options) }
      end
      factory = factory_over(mount, actors:, record: chronicle)

      expect { factory.run(width: 2) }.to raise_error(Lain::JournalUnreadable)
      expect(factory.stop).to eq(Lain::CLI::EpicDriver::Run::Halt.none)
    end
  end
end
