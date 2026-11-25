# frozen_string_literal: true

require "fileutils"
require "tmpdir"

# The chat's asker, as the earlier-branches question meets it: every question
# is kept, and each is answered at once with the words given -- or never, for
# a human who walked away. A named question is one the record lists, so the
# asker hands back a promise answering its digest.
class IssueActorSpecAsker
  # A question the record lists: what the chat's own asker hands back.
  class Named < Lain::Promise
    def digest = "blake3:earlier-branches-question"
  end

  attr_reader :asked, :withdrawn

  def initialize(words, answers: true, named: false)
    @words = words
    @answers = answers
    @promise = named ? Named : Lain::Promise
    @asked = []
    @withdrawn = []
  end

  def ask(question)
    @asked << question
    @promise.new.tap { |promise| promise.resolve(@words) if @answers }
  end

  def withdraw(promise) = @withdrawn << promise
end

# Every record a journal was handed, in order.
class IssueActorSpecJournal
  attr_reader :records

  def initialize = @records = []

  def record(event) = @records << event
end

# An issue launched as an actor running execute-plan: refused unless its plan is
# approved, then adopted into a checkout the epic's supervisor cut at
# epic/demo's tip, switched onto a branch of its own, given its failing tests,
# and only then handed its first turn. Real git end to end: one repository
# whose epic branch is ahead of main, an epic home with three issues, and a
# session journal approving the plans of two.
RSpec.describe Lain::CLI::EpicDriver::IssueActor, :seam do
  around do |example|
    Dir.mktmpdir("lain-issue-actor") do |dir|
      @root = File.realpath(dir)
      FileUtils.mkdir_p(repo)
      SeedRepo.with_layout(layout_mini, into: repo)
      @epic = Lain::Isolation::WorkingBranch.epic("demo", repo_root: repo)
      advance_epic
      FileUtils.mkdir_p(paths.filing_dir(root: repo))
      write_epic
      %w[a c].each { |id| approve_plan(id) }
      example.run
    end
  end

  let(:layout_mini) { File.expand_path("../../../fixtures/projects/layout_mini", __dir__) }
  let(:target) { "spec/unit/models/order_spec.rb" }
  let(:backend) { Lain::CLI::Backend.new({ provider: "ollama", model: nil, max_tokens: 64 }, root: Dir.pwd) }
  let(:config) { Lain::Config.new(epics: Lain::Config::Epics.new(home: :xdg, gates: {})) }
  let(:paths) { Lain::Paths.new(env: { "XDG_STATE_HOME" => File.join(@root, "state"), "HOME" => @root }) }
  let(:home) { Lain::Epic::Home.resolve(config:, paths:, root: repo, slug: "demo") }
  let(:plan) { ->(id) { Lain::CLI::EpicSubmit.new(root: repo, paths:, config:).ensure_plan_approved!(id, "demo") } }
  let(:standing) { [] }
  let(:switchboard) { SpecNulls::NoSwitchboard }
  let(:user_home) { File.join(@root, "home") }
  let(:criteria_a) do
    <<~MD
      ```gherkin
      Scenario: an order totals its lines
        Given an order with lines of 1 and 2
        When it is totalled
        Then the total is 3

      Scenario: an order can be refunded
        Given a totalled order
        When it is refunded
        Then its total is 0
      ```
    MD
  end
  let(:added_a) do
    <<~MD.chomp
      ```gherkin
      Scenario: an order records when it closed
        Given a totalled order
        When it is closed
        Then meta.json holds the end time
      ```
    MD
  end
  let(:authored_a) { "This issue writes meta.json with the end time.\n\n## Acceptance criteria\n\n#{added_a}\n" }
  let(:criteria_b) do
    <<~MD
      ```gherkin
      Scenario: an order can be cancelled
        Given an open order
        When it is cancelled
        Then it is closed
      ```
    MD
  end

  # The suite, as the red step reads it: the generated tests fail.
  let(:failing) do
    red = Lain::Grader::TestHarness::Run.new(passed: [], failed: ["Order totals its lines"], errors: [], stderr: "")
    suite = Object.new.tap do |runner|
      runner.define_singleton_method(:run) { |*, **| red }
      runner.define_singleton_method(:adapter) { Lain::Grader::TestHarness::Adapter::Rspec.new }
    end
    ->(_root) { suite }
  end

  # Before every round trip, the subject of the commit the leased checkout
  # stands on: which is how the red commit preceding the actor's first turn
  # becomes an assertion rather than an ordering the code happens to have.
  let(:provider) do
    probe = ->(_request) { standing << git(leased_checkout, "log", "-1", "--format=%s") }
    Class.new(Lain::Provider::Mock) do
      define_method(:complete) do |request, **options|
        probe.call(request)
        super(request, **options)
      end
    end.new(responses: script)
  end

  # The test_engineer's two round trips, then the orchestrator's one.
  let(:script) { [*test_engineer, text_response("plan done")] }

  let(:run_journal) { Lain::Channel::Null.instance }
  let(:build) do
    Lain::CLI::Wiring::ToolsetBuild.new(
      human: Lain::CLI::Human.new(kind: :terminal),
      backend:, provider:, chronicle: Lain::CLI::Chronicle::Null.new, options: {}, supervisor: Lain::Supervisor.new,
      parent: -> { CoreGraph.timeline }, journal: run_journal,
      library: backend.library, epic: SpecNulls.unmounted_epic, root: repo,
      switchboard: -> { switchboard }, askers: SpecNulls::UnwiredAskers.build,
      **SpecNulls.unloaded_project
    ).tap do |toolset|
      toolset.build(Lain::Memory::Recorder.new, ask_human: Lain::Tools::AskHuman.new(parent: -> { CoreGraph.timeline }))
    end
  end

  def repo = File.join(@root, "repo")
  def worktrees = File.join(@root, "worktrees")

  # The checkout the epic's supervisor cut: the one registered under its root.
  def leased_checkout = File.dirname(Dir.glob(File.join(worktrees, "*", ".git")).first)

  def epic_tip = git(repo, "rev-parse", "refs/heads/epic/demo")

  # This spec's own git runs only inside the fixture's temp tree; the scrub is
  # for the hook's GIT_INDEX_FILE reason.
  def shell(dir, *args)
    Lain::Shell::Out.new("git", "-C", inside_fixture(dir), *args,
                         environment: Lain::Isolation::Worktree::GIT_CONTEXT_SCRUB).run_command
  end

  def git(dir, *) = SeedRepo.git(inside_fixture(dir), *).stdout.strip

  def inside_fixture(dir)
    raise "refusing to run git outside the fixture: #{dir}" unless dir.start_with?("#{@root}/")

    dir
  end

  def ancestor?(dir, commit) = shell(dir, "merge-base", "--is-ancestor", commit, "HEAD").exitstatus.zero?

  def advance_epic
    git(repo, "switch", "-q", "epic/demo")
    File.write(File.join(repo, "epic.txt"), "landed on the epic\n")
    git(repo, "add", "epic.txt")
    git(repo, "commit", "-q", "-m", "epic work")
    git(repo, "switch", "-q", "main")
  end

  def issue(id, criteria = nil) = Lain::Epic::Issue.new(id:, title: "the #{id} issue", status: "in_flight", criteria:)

  def write_epic
    home.write_epic(Lain::Epic::Graph.new(issues: [issue("a", criteria_a), issue("b", criteria_b), issue("c")]))
    home.issue("a").write(authored_a)
    %w[b c].each { |id| home.issue(id).write("The prose for #{id}.\n") }
  end

  def approve_plan(id)
    plan = Lain::Epic::Submission.issue_plan(view: Lain::Epic::IssueView.read(home, id), slug: "demo", issue_id: id)
    decision = Lain::Epic::GateDecision.new(artifact_digest: plan.digest, epic_slug: "demo", stage: "issue_plan",
                                            verdict: Lain::Approval::Verdict::Approve.new,
                                            answered_by: "human", policy: "hands_off",
                                            latency: 0.0, issue_id: id)
    File.open(File.join(paths.filing_dir(root: repo), "fixture.ndjson"), "a") do |io|
      Lain::Journal.new(io:, clock: -> { "2026-01-01T00:00:00Z" }).record(decision)
    end
  end

  # The test_engineer child writes its tests through the real write_file tool.
  # write_file makes no directories and git carries none, so the child's own
  # first call makes them, through a shell that refuses outside the fixture.
  def test_engineer
    [tool_response(["m1", "bash", { "command" => guarded("mkdir -p spec/unit/models") }]),
     tool_response(["w1", "write_file", { "path" => target, "content" => "RSpec.describe Order do\nend\n" }]),
     text_response("wrote the spec")]
  end

  def guarded(command)
    "case \"$(pwd -P)\" in #{@root}/*) ;; *) echo \"refusing outside the fixture: $(pwd -P)\" >&2; exit 1;; esac; " \
      "#{command}"
  end

  def issue_actor(supervisor)
    renderer = backend.library.renderer
    described_class.new(slug: "demo", supervisor:, subagent: build.method(:epic_subagent), renderer:, home:, plan:,
                        repo_root: repo, tests: red_step(renderer), lanes: child_lanes, user_home:,
                        aside: @isolation)
  end

  def red_step(renderer)
    layout = Lain::Config.test_layout(root: repo, paths: Lain::Paths.new)
    Lain::CLI::EpicDriver::IssueTests.new(renderer:, role_spawn: build.role_spawn, layout:, harness: failing,
                                          test_layout: Lain::Middleware::GuardTestLayout::Run.new(layout:,
                                                                                                  root: repo))
  end

  def child_lanes
    described_class::Lanes.new(root: File.join(@root, "children"), role_spawn: build.role_spawn)
  end

  # The epic's supervisor, as the driver builds it: its checkouts are cut from
  # epic/demo, never from the chat's branch.
  def supervising
    Sync do |task|
      @isolation = Lain::Isolation::Worktree.new(root: worktrees, repo_root: repo, base: @epic)
      supervisor = Lain::Supervisor.new(isolation: @isolation).run(task)
      yield supervisor
    ensure
      supervisor&.stop
    end
  end

  def tested(level = nil) = Lain::CLI::EpicDriver::Acceptance::Tested.new(level:)

  def launch(supervisor, id, **)
    issue_actor(supervisor).call(id, subject: "app/models/order.rb", acceptance: tested, **)
  end

  def first_prompt(request) = request.messages.first["content"].first["text"]

  def criteria_digest_a = Lain::Epic::IssueView.read(home, "a").criteria.digest

  it "starts on epic/demo's tip, on a branch of its own, with its plan and criteria, after its tests are committed" do
    checkout = nil
    supervising do |supervisor|
      launched = launch(supervisor, "a").tap { |row| row.actor.settle }
      checkout = launched.actor.session.worker_env.cwd

      expect(supervisor.find { |row| row.actor.equal?(launched.actor) }.role).to eq("issue_orchestrator")
      expect([launched.worker_id, launched.branch]).to eq(["issue.demo.a.1", "lain/issue/demo/a"])
      expect(git(checkout, "symbolic-ref", "HEAD")).to eq("refs/heads/lain/issue/demo/a")
      expect(ancestor?(checkout, epic_tip)).to be(true)
      expect(git(repo, "rev-parse", "refs/lain/owned/heads/lain/issue/demo/a")).to eq(epic_tip)
      expect(launched.tests.record.target).to eq(target)
      expect(git(checkout, "rev-parse", "HEAD")).to eq(launched.tests.sha)
    end

    expect(standing.first).to eq("epic work")
    expect(standing.last).to start_with("test: failing tests at #{target}")
    orchestrator = provider.requests.last
    expect(first_prompt(orchestrator)).to include("an order totals its lines", "an order can be refunded",
                                                  target, "epic/demo")
    expect(orchestrator.system.last["text"]).to start_with(backend.library.slots.render_role(:issue_orchestrator))
      .and end_with("Working directory: #{Lain::Prompt::Environment.tilde(checkout, Dir.home)}")
  end

  context "with a red step that records what it was asked" do
    let(:script) { [text_response("plan done")] }
    let(:asked) { [] }
    let(:recording) do
      seen = asked
      red = Lain::CLI::EpicDriver::IssueTests::Red.new(
        record: Lain::CLI::EpicDriver::IssueTests::Carried.new(target:, criteria_digest: "blake3:recorded"),
        run: nil, sha: "0" * 40
      )
      Object.new.tap do |step|
        step.define_singleton_method(:call) do |_criteria, _worker_env, **options|
          seen << options
          red
        end
      end
    end

    def recorded_actor(supervisor)
      described_class.new(slug: "demo", supervisor:, subagent: build.method(:epic_subagent),
                          renderer: backend.library.renderer, home:, plan:, repo_root: repo, tests: recording,
                          lanes: child_lanes)
    end

    it "names the red step's tests for the issue, so a flat level's file is the issue's own" do
      supervising do |supervisor|
        recorded_actor(supervisor).call("a", subject: "app/models/order.rb", level: "integration",
                                             acceptance: tested("integration")).actor.settle
      end

      expect(asked.map { |options| options.slice(:subject, :level, :name) })
        .to eq([{ subject: "app/models/order.rb", level: "integration", name: "a" }])
    end

    context "when the issue's acceptance is manual" do
      let(:manual) { Lain::CLI::EpicDriver::Acceptance::Manual.new(commands: ["scripts/fetch-models.sh --check"]) }

      it "generates no tests, and tells the implementer the human checks the scenarios at the gate" do
        supervising do |supervisor|
          recorded_actor(supervisor).call("a", subject: "scripts/fetch-models.sh", acceptance: manual).actor.settle
        end

        prompt = first_prompt(provider.requests.last)
        expect(asked).to be_empty
        expect(prompt).to include("no failing tests were generated", "a human checks them at the implementation gate")
        expect(prompt).not_to include("## The failing tests")
      end

      it "judges no work against where the lease was cut, never against a red commit" do
        judged = []
        judge = Object.new.tap { |j| j.define_singleton_method(:untouched?) { |base, tip| judged << [base, tip] } }
        launched = supervising do |supervisor|
          recorded_actor(supervisor).call("a", subject: "Cargo.toml", acceptance: manual).tap { |row| row.actor.settle }
        end

        launched.tests.unworked?("tip-sha", judge:)

        expect(judged).to eq([[epic_tip, "tip-sha"]])
      end
    end
  end

  # Scenario: the implementer is handed the issue it was approved on
  it "hands the implementer the approved issue's prose and added scenarios, and names no plans/ path" do
    supervising { |supervisor| launch(supervisor, "a").actor.settle }

    prompt = first_prompt(provider.requests.last)
    expect(prompt).to include("## The issue\n", "This issue writes meta.json with the end time.",
                              "an order records when it closed")
    expect(prompt).not_to include("plans/")
  end

  it "fences the embedded issue, so its headings are not sections of the brief" do
    supervising { |supervisor| launch(supervisor, "a").actor.settle }

    prompt = first_prompt(provider.requests.last)
    expect(prompt).to include("````markdown\n# a -- the a issue\n")
    expect(prompt[/^````markdown\n.*?^````$/m]).to include("## Acceptance criteria", "an order records when it closed")
  end

  it "writes a failing test for each added scenario as well as the epic's" do
    supervising { |supervisor| launch(supervisor, "a").actor.settle }

    expect(first_prompt(provider.requests.first))
      .to include("an order totals its lines", "an order can be refunded", "an order records when it closed")
    expect(standing.last).to end_with(Lain::Epic::IssueView.read(home, "a").criteria.digest)
  end

  # Scenario: an edit after approval does not reach the implementer
  it "refuses an issue whose authored file was edited after approval, naming the issue_plan gate" do
    home.issue("a").write("#{authored_a}\nAnd one more sentence.\n")

    supervising do |supervisor|
      expect { launch(supervisor, "a") }
        .to raise_error(Lain::CLI::EpicSubmit::PlanNotApproved, /issue "a".*issue_plan/m)
      expect(supervisor.to_a).to be_empty
    end
  end

  context "when the authored file is edited once its approval is checked" do
    let(:plan) do
      lambda do |id|
        Lain::CLI::EpicSubmit.new(root: repo, paths:, config:).ensure_plan_approved!(id, "demo").tap do
          home.issue(id).write("#{authored_a}\nAn edit nobody approved.\n")
        end
      end
    end

    it "hands the implementer the view it checked, never the edit" do
      supervising { |supervisor| launch(supervisor, "a").actor.settle }

      prompt = first_prompt(provider.requests.last)
      expect(prompt).to include("This issue writes meta.json with the end time.")
      expect(prompt).not_to include("An edit nobody approved.")
    end
  end

  context "when the approved digest is not the digest of the view the actor rendered" do
    let(:plan) { ->(_id) { "blake3:#{"0" * 64}" } }

    it "refuses, naming the issue_plan gate, and leases nothing" do
      supervising do |supervisor|
        expect { launch(supervisor, "a") }.to raise_error(Lain::CLI::EpicSubmit::PlanNotApproved, /"a".*issue_plan/m)
        expect(supervisor.to_a).to be_empty
      end
    end
  end

  context "when the authored file is edited before its approval is checked" do
    let(:plan) do
      lambda do |id|
        home.issue(id).write("#{authored_a}\nAn edit nobody approved.\n")
        Lain::CLI::EpicSubmit.new(root: repo, paths:, config:).ensure_plan_approved!(id, "demo")
      end
    end

    it "refuses, naming the issue_plan gate" do
      supervising do |supervisor|
        expect { launch(supervisor, "a") }.to raise_error(Lain::CLI::EpicSubmit::PlanNotApproved, /issue_plan/)
      end
    end
  end

  it "opens its first prompt with the epic skill and none of execute-plan's orchestration" do
    supervising { |supervisor| launch(supervisor, "a").actor.settle }

    prompt = first_prompt(provider.requests.last)
    expect(prompt).to start_with(backend.library.renderer.render(:"implement-issue"))
    expect(prompt).not_to match(/commit-mode|panel roster|task card|lain land|handback file/i)
  end

  context "when the authored file holds a 4-backtick fence" do
    let(:authored_a) do
      "This issue writes meta.json with the end time.\n\n````text\nan example\n````\n\n" \
        "## Acceptance criteria\n\n#{added_a}\n"
    end

    it "fences the embedded issue in 1 more backtick, keeping the inner fence intact" do
      supervising { |supervisor| launch(supervisor, "a").actor.settle }

      fenced = first_prompt(provider.requests.last)[/^`````markdown\n.*?^`````$/m]
      expect(fenced).to include("\n````text\nan example\n````\n", "an order records when it closed")
    end
  end

  context "when the orchestrator reads its own issue file" do
    let(:script) do
      [*test_engineer, tool_response(["r1", "read_file", { "path" => home.issue("a").path }]), text_response("read it")]
    end

    it "returns the issue" do
      supervising { |supervisor| launch(supervisor, "a").actor.settle }

      sent = provider.requests.last.messages.flat_map { Array(_1["content"]) }.grep(Hash)
      result = sent.find { |block| block["type"] == "tool_result" && block["tool_use_id"] == "r1" }
      expect(Array(result["content"]).to_s).to include("writes meta.json with the end time")
    end
  end

  # The session's read roots lend the epic home to every agent, so an actor's
  # lease, guarded over the board a chat builds for this project, reads its
  # issue file unasked and still may not write beside it.
  context "when a lease is guarded over the board the session builds" do
    let(:toolset) { Lain::Toolset.new(ToolRegistry.names.map { |name| ToolRegistry.build(name) }) }
    let(:chronicle) do
      instance_double(Lain::CLI::Chronicle, record_journal: Lain::Channel::Null.instance,
                                            instrumentation: Lain::CLI::Chronicle::Null.new.instrumentation)
    end

    def leased_stack(checkout)
      project = Lain::Project.new(root: repo, cwd: repo, kind: :project, detected_by: :flag)
      trust_project(repo, paths:)
      board = Lain::CLI::Wiring::BoardBuild.for(human: Lain::CLI::Human.new(kind: :terminal),
                                                chronicle:, options: {}, judge: Lain::CLI::Switchboard::DEFERRING,
                                                model: "m", toolset:, project:, paths:)
      Lain::CLI::ToolGuard.leased(chronicle, board.guard_inputs, Lain::WorkerEnv.new(cwd: checkout, env: {}, checkout:),
                                  fresh: Lain::Shell::Executable::Resolver::NeverFresh,
                                  resolver: Lain::Shell::Executable::Resolver::NULL, requester: "issue_orchestrator")
    end

    def through(stack, checkout, name, input)
      session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: checkout, env: {}, checkout:))
      layers = stack.to_a
      Sync { |task| task.with_timeout(10) { dispatch_call(name, input, toolset:, layers:, context: session) } }
    end

    it "reads the issue file without asking, and refuses a write into the epic home" do
      checkout = File.join(@root, "lease").tap { FileUtils.mkdir_p(_1) }
      stack = leased_stack(checkout)

      read = through(stack, checkout, "read_file", { "path" => home.issue("a").path })
      write = through(stack, checkout, "write_file", { "path" => File.join(home.path, "x.md"), "content" => "x" })

      expect([read.error?, read.content.to_s]).to match([false, include("writes meta.json with the end time")])
      expect(write).to be_error
      expect(File).not_to exist(File.join(home.path, "x.md"))
    end
  end

  context "when the orchestrator hands the implementing to a dev child" do
    let(:script) do
      [*test_engineer,
       tool_response(["o1", "subagent", { "prompt" => "implement it", "role" => "dev" }]),
       tool_response(["d1", "bash", { "command" => guarded(dev_commit) }]),
       text_response("dev done"), text_response("plan done")]
    end

    def dev_commit
      "printf 'refund\\n' > refund.txt && " \
        "env -u GIT_INDEX_FILE -u GIT_DIR -u GIT_WORK_TREE sh -c 'git add refund.txt && git commit -q -m \"dev work\"'"
    end

    it "brings the child's work home onto the issue's branch, never onto epic/demo or the chat's checkout" do
      before = [epic_tip, git(repo, "rev-parse", "HEAD")]

      supervising do |supervisor|
        checkout = launch(supervisor, "a").actor.tap(&:settle).session.worker_env.cwd

        expect(git(checkout, "log", "-3", "--format=%s").split("\n").first(2))
          .to eq(["dev work", "test: failing tests at #{target}, from criteria " \
                              "#{criteria_digest_a}"])
        expect(git(checkout, "show", "lain/issue/demo/a:refund.txt")).to eq("refund")
        # The children's lane carries the attempt, as the actor's own id does,
        # so a later attempt's children cannot swap this one's anchors away.
        expect(git(repo, "for-each-ref", "--format=%(refname)", "refs/lain/worker/"))
          .to include("issue.demo.a.1.subagent-spawn")
      end

      expect([epic_tip, git(repo, "rev-parse", "HEAD")]).to eq(before)
      expect(git(repo, "status", "--porcelain")).to eq("")
    end
  end

  # Scenario: a reviewer's reads reach the gate
  context "when the orchestrator hands the reviewing to a reviewer_code child" do
    let(:run_journal) { RecordingChannel.new }
    let(:script) do
      [*test_engineer,
       tool_response(["o1", "subagent", { "prompt" => "review the tip", "role" => "reviewer_code" }]),
       tool_response(["v1", "read_file", { "path" => target }],
                     ["v2", "read_file", { "path" => "app/models/order.rb" }]),
       text_response("approve"), text_response("plan done")]
    end

    it "journals what the reviewer read under the issue and the commit its checkout was cut from" do
      tip = nil
      supervising do |supervisor|
        tip = launch(supervisor, "a").tap { _1.actor.settle }.tests.sha
      end

      expect(run_journal.events.grep(Lain::Telemetry::ReviewerReads))
        .to eq([Lain::Telemetry::ReviewerReads.new(epic_slug: "demo", issue_id: "a", sha: tip,
                                                   reads: [target, "app/models/order.rb"])])
    end
  end

  # Scenario: an approved issue's absolute reference files are readable, their secrets are not
  context "when the approved issue's References name a file and a directory outside the repository" do
    let(:sample) { File.join(user_home, "dev", "sample") }
    let(:solo) { File.join(user_home, "dev", "solo") }
    let(:authored_a) do
      "This issue writes meta.json with the end time.\n\n## Acceptance criteria\n\n#{added_a}\n\n" \
        "## References\n\n- `~/dev/solo/rustfmt.toml`, the formatting rules\n" \
        "- `~/dev/sample/`, the project it follows\n"
    end
    let(:gated) { [] }
    let(:switchboard) do
      gate = recording_gate
      policy = Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: user_home, cwd: repo, root: repo),
                                             home: user_home, root: repo)
      inputs = SpecNulls::NoSwitchboard.guard_inputs.with(sensitivity: policy, policy: gate, policy_for: ->(_) { gate })
      Struct.new(:guard_inputs) do
        def approvals = nil
        def policy_switch = guard_inputs.policy
        def sensitivity = guard_inputs.sensitivity
        def snapshots = Lain::Agent::SnapshotSlot::Null
      end.new(inputs)
    end
    let(:script) do
      [*test_engineer,
       tool_response(["o_lent", "read_file", { "path" => File.join(solo, "rustfmt.toml") }]),
       tool_response(["o_beside", "read_file", { "path" => File.join(solo, "notes.md") }]),
       tool_response(["o1", "subagent", { "prompt" => "implement it", "role" => "dev" }]),
       tool_response(["d_lent", "read_file", { "path" => File.join(solo, "rustfmt.toml") }]),
       tool_response(["d_grep", "grep", { "pattern" => "zq_", "path" => sample }]),
       text_response("dev done"), text_response("plan done")]
    end

    # Approves every gated call, keeping each, so a read that would have parked is seen without a human.
    def recording_gate
      seen = gated
      Object.new.tap do |gate|
        gate.define_singleton_method(:rule) do |effect, _context|
          seen << Lain::Sensitivity::Policy.unwrapped(effect).tool_use_id
          Lain::Approval::Escalation::Ruling.allow(rung: "spec", because: "recorded")
        end
      end
    end

    def result_of(id)
      provider.requests.flat_map(&:messages).flat_map { Array(_1["content"]) }.grep(Hash)
              .find { _1["type"] == "tool_result" && _1["tool_use_id"] == id }
    end

    before do
      FileUtils.mkdir_p([sample, solo])
      File.write(File.join(solo, "rustfmt.toml"), "zq_rustfmt_mark\n")
      File.write(File.join(solo, "notes.md"), "zq_beside_mark\n")
      File.write(File.join(sample, "README.md"), "zq_readme_mark\n")
      File.write(File.join(sample, ".env"), "zq_env_mark\n")
    end

    it "lets the orchestrator and its dev child read them without asking, and keeps the secret out of the grep" do
      supervising { |supervisor| launch(supervisor, "a").actor.settle }

      expect(%w[o_lent d_lent].map { result_of(_1)["content"].to_s }).to all(include("zq_rustfmt_mark"))
      expect(result_of("d_grep")["content"].to_s).to include("zq_readme_mark")
      expect(result_of("d_grep")["content"].to_s).not_to include("zq_env_mark")
      expect(gated & %w[o_lent d_lent d_grep]).to eq([])
      expect(gated).to include("o_beside")
    end
  end

  # Scenario: the next attempt is told where the earlier work is and can read it
  context "when an earlier attempt left spike/ and tools/ uncommitted" do
    let(:switchboard) do
      gate = containing_gate
      policy = Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: user_home, cwd: repo, root: repo),
                                             home: user_home, root: repo)
      inputs = SpecNulls::NoSwitchboard.guard_inputs.with(sensitivity: policy, policy: gate, policy_for: ->(_) { gate })
      Struct.new(:guard_inputs) do
        def approvals = nil
        def policy_switch = guard_inputs.policy
        def sensitivity = guard_inputs.sensitivity
        def secrets = Lain::Sensitivity::Secrets::Source::DEFAULT
        def snapshots = Lain::Agent::SnapshotSlot::Null
      end.new(inputs)
    end
    let(:build) do
      Lain::CLI::Wiring::ToolsetBuild.new(
        human: Lain::CLI::Human.new(kind: :terminal),
        backend:, provider:, chronicle: Lain::CLI::Chronicle::Null.new, options: {}, supervisor: Lain::Supervisor.new,
        parent: -> { CoreGraph.timeline }, journal: Lain::Channel::Null.instance,
        library: backend.library, epic: SpecNulls.unmounted_epic, root: repo,
        switchboard: -> { switchboard }, askers: SpecNulls::UnwiredAskers.build,
        **SpecNulls.unloaded_project, exec: Lain::Exec::Local.new,
        arms: Lain::CLI::Arms::OFF.with(confine: :workspace)
      ).tap do |toolset|
        ask_human = Lain::Tools::AskHuman.new(parent: -> { CoreGraph.timeline })
        toolset.build(Lain::Memory::Recorder.new, ask_human:)
      end
    end
    let(:script) do
      [*test_engineer,
       tool_response(["o_read", "read_file", { "path" => File.join(aside, "spike", "probe.rb") }]),
       tool_response(["o_ls", "bash", { "command" => "ls #{File.join(aside, "tools")}" }]),
       tool_response(["o_write", "bash", { "command" => "echo x >> #{File.join(aside, "spike", "probe.rb")}" }]),
       tool_response(["o_wf", "write_file", { "path" => File.join(aside, "spike", "new.rb"), "content" => "x\n" }]),
       tool_response(["o_ef", "edit_file", { "path" => File.join(aside, "spike", "probe.rb"),
                                             "old_string" => "zq_probe_mark", "new_string" => "edited" }]),
       text_response("plan done")]
    end

    # Approves every call, containing the orchestrator's own bash, so a read that would have parked is seen
    # without a human and the write meets the sandbox rather than a gate.
    def containing_gate
      Object.new.tap do |gate|
        gate.define_singleton_method(:rule) do |effect, _context|
          contained = Lain::Sensitivity::Policy.unwrapped(effect).tool_use_id.start_with?("o_")
          Lain::Approval::Escalation::Ruling.allow(rung: "spec", because: "recorded", authority: :human, contained:)
        end
      end
    end

    def result_of(id)
      provider.requests.flat_map(&:messages).flat_map { Array(_1["content"]) }.grep(Hash)
              .find { _1["type"] == "tool_result" && _1["tool_use_id"] == id }["content"].to_s
    end

    def dead_table
      Lain::Isolation::LeaseLock::ProcessTable.new(pid: Process.spawn("true").tap { |pid| Process.wait(pid) })
    end

    before do
      fence = Lain::Confine::Bwrap.fence_binary
      skip("bwrap or strace is not installed") unless %w[/usr/bin/bwrap /usr/bin/strace].all? { File.executable?(_1) }
      skip("lain-fence is not built at #{fence} -- run `bundle exec rake compile`") unless File.executable?(fence)
      allow(SecureRandom).to receive(:hex).and_call_original
      allow(SecureRandom).to receive(:hex).with(4).and_return("0a1b2c3d")
    end

    # Attempt 1's lease, holding the work it never committed.
    def attempt_one(table: Lain::Isolation::LeaseLock::ProcessTable.new)
      lease = Lain::Isolation::Worktree.new(root: worktrees, repo_root: repo, base: @epic, process_table: table)
                                       .acquire("issue.demo.a.1")
      cwd = lease.worker_env.cwd
      FileUtils.mkdir_p([File.join(cwd, "spike"), File.join(cwd, "tools")])
      File.write(File.join(cwd, "spike", "probe.rb"), "zq_probe_mark\n")
      File.write(File.join(cwd, "tools", "zq_run.sh"), "run\n")
      lease
    end

    def refused_by_lease = "refused: this session's writes and commands are confined to"

    def expect_read_listed_and_unwritten
      expect(first_prompt(provider.requests.last)).to include(aside, "read-only")
      expect(result_of("o_read")).to include("zq_probe_mark")
      expect(result_of("o_ls")).to start_with("exit status: 0").and include("zq_run.sh")
      expect_unwritten
    end

    def expect_unwritten
      expect(result_of("o_write")).not_to start_with("exit status: 0")
      expect([result_of("o_wf"), result_of("o_ef")]).to all(include(refused_by_lease))
      expect(File.read(File.join(aside, "spike", "probe.rb"))).to eq("zq_probe_mark\n")
      expect(File).not_to exist(File.join(aside, "spike", "new.rb"))
    end

    context "when it crashed, so this attempt's lane moved it aside" do
      let(:aside) do
        File.join(worktrees, Lain::Isolation::Worktree::RETAINED,
                  "#{Lain::Paths.new.project_hash("issue.demo.a.1")}-0a1b2c3d")
      end

      before { attempt_one(table: dead_table) }

      it "names the earlier work read-only in the brief, lets the orchestrator read and list it, and refuses writes" do
        supervising { |supervisor| launch(supervisor, "a").actor.settle }

        expect_read_listed_and_unwritten
      end
    end

    context "when it was retained in place on release, and this attempt takes a lane of its own" do
      let(:aside) { File.join(worktrees, Lain::Paths.new.project_hash("issue.demo.a.1")) }

      let(:locks_in_red) { [] }

      before { attempt_one.release }

      # The red step, reading the earlier tree's lock as it starts: the hold has to stand before its turns.
      def red_step(renderer)
        tests = super
        seen = locks_in_red
        read = -> { lock_of(aside) }
        Object.new.tap do |step|
          step.define_singleton_method(:call) do |*args, **options|
            seen << read.call
            tests.call(*args, **options)
          end
        end
      end

      def lock_of(dir)
        git(repo, "worktree", "list", "--porcelain").split("\n\n").find { _1.include?("worktree #{dir}\n") }
                                                    .to_s[/^locked.*$/].to_s
      end

      it "names attempt 1's retained tree read-only in the brief, lends it, refuses writes, then retains it again" do
        retained = lock_of(aside)
        held = nil

        supervising do |supervisor|
          launch(supervisor, "a", attempt: 2).actor.settle
          held = lock_of(aside)
        end

        expect_read_listed_and_unwritten
        expect(held.to_s).to start_with("locked lain-lease pid=#{Process.pid} ")
          .and end_with(retained.delete_prefix("locked lain-retained"))
        expect(locks_in_red).to eq([held])
        expect(lock_of(aside)).to eq(retained)
      end

      it "names attempt 1's tree to attempt 3 when attempt 2 left none" do
        supervising { |supervisor| launch(supervisor, "a", attempt: 3).actor.settle }

        expect_read_listed_and_unwritten
      end
    end
  end

  # Scenario: a reference added after approval is not lent
  it "refuses an issue whose References gained a path after approval, so nothing new is lent" do
    home.issue("a").write("#{authored_a}\n## References\n\n- `/srv/elsewhere/added.md`\n")

    supervising do |supervisor|
      expect { launch(supervisor, "a") }.to raise_error(Lain::CLI::EpicSubmit::PlanNotApproved, /issue_plan/)
      expect(supervisor.to_a).to be_empty
    end
  end

  it "refuses an issue whose plan is not approved, naming its issue_plan, and leases nothing" do
    supervising do |supervisor|
      expect { launch(supervisor, "b") }
        .to raise_error(Lain::CLI::EpicSubmit::PlanNotApproved, /issue "b".*issue_plan/m)
      expect(supervisor.to_a).to be_empty
    end

    expect(provider.call_count).to eq(0)
    expect(shell(repo, "rev-parse", "--verify", "--quiet", "refs/heads/lain/issue/demo/b").exitstatus).not_to eq(0)
  end

  it "refuses an issue with no acceptance criteria, before anything is leased" do
    supervising do |supervisor|
      expect { launch(supervisor, "c") }.to raise_error(Lain::Error, /issue c/)
      expect(supervisor.to_a).to be_empty
    end
  end

  it "refuses an attempt whose anchor still stands, naming the ref, and launches the next attempt" do
    anchor = Lain::Isolation::Worktree::Handback::Naming.new("issue.demo.a.1").ref
    git(repo, "update-ref", anchor, epic_tip)

    supervising do |supervisor|
      expect { launch(supervisor, "a") }.to raise_error(Lain::Error, /#{Regexp.escape(anchor)}/)
      expect(provider.call_count).to eq(0)

      expect(launch(supervisor, "a", attempt: 2).worker_id).to eq("issue.demo.a.2")
    end
  end

  # A launch that failed before anchoring leaves the next attempt number where
  # it was, so the retry is the same lane over the chat's one Store, and here
  # its branch is back at the epic's tip so the actor's first prompt repeats
  # too. Its address must still be its own, or the fleet never lists it.
  context "when an issue is launched again under the same attempt" do
    let(:script) { [*test_engineer, text_response("plan done"), *test_engineer, text_response("plan done")] }
    let(:observed) { [] }
    let(:fleet) { Lain::StatusFeed::Fleet.new }
    let(:chronicle) do
      sink = lambda do |event|
        observed << event
        event.kind == :spawn ? fleet.launched(event) : fleet.completed(event)
      end
      Lain::CLI::Chronicle::Null.new.tap { |null| null.define_singleton_method(:observer) { sink } }
    end
    let(:shared_parent) { Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store) }
    let(:build) do
      Lain::CLI::Wiring::ToolsetBuild.new(
        human: Lain::CLI::Human.new(kind: :terminal),
        backend:, provider:, chronicle:, options: {}, supervisor: Lain::Supervisor.new,
        parent: -> { shared_parent }, journal: Lain::Channel::Null.instance,
        library: backend.library, epic: SpecNulls.unmounted_epic, root: repo,
        switchboard: -> { SpecNulls::NoSwitchboard }, askers: SpecNulls::UnwiredAskers.build,
        **SpecNulls.unloaded_project
      ).tap do |toolset|
        toolset.build(Lain::Memory::Recorder.new,
                      ask_human: Lain::Tools::AskHuman.new(parent: -> { CoreGraph.timeline }))
      end
    end

    def actor_spawns = observed.select { |event| event.kind == :spawn && event.body["lifecycle"] == "launched" }

    it "gives the retry a spawn address of its own, listed as running once the first has ended" do
      first = supervising { |supervisor| launch(supervisor, "a").tap { |row| row.actor.settle } }
      git(repo, "branch", "-f", "lain/issue/demo/a", epic_tip)
      git(repo, "update-ref", "refs/lain/owned/heads/lain/issue/demo/a", epic_tip)

      supervising do |supervisor|
        retry_launch = launch(supervisor, "a").tap { |row| row.actor.settle }

        expect(retry_launch.worker_id).to eq(first.worker_id)
        expect(actor_spawns.map(&:digest).uniq.size).to eq(2)
        expect(fleet.digests).to eq([actor_spawns.last.digest])
      end
    end
  end

  # A branch lain did not create is somebody's, and the owned marker is the
  # only licence anything has to delete one later.
  it "refuses to claim an issue branch lain did not create, and leaves it unmarked where it was" do
    git(repo, "switch", "-q", "-c", "lain/issue/demo/a", "main")
    File.write(File.join(repo, "stray.txt"), "somebody's work\n")
    git(repo, "add", "stray.txt")
    git(repo, "commit", "-q", "-m", "somebody's work")
    git(repo, "switch", "-q", "main")
    held = git(repo, "rev-parse", "lain/issue/demo/a")

    supervising do |supervisor|
      expect { launch(supervisor, "a") }
        .to raise_error(Lain::Isolation::WorkingBranch::Refused, %r{lain/issue/demo/a})
      expect(supervisor.to_a).to be_empty
    end

    expect(git(repo, "rev-parse", "lain/issue/demo/a")).to eq(held)
    expect(shell(repo, "rev-parse", "--verify", "--quiet",
                 "refs/lain/owned/heads/lain/issue/demo/a").exitstatus).not_to eq(0)
    expect(provider.call_count).to eq(0)
  end

  # A retry finds the branch its first attempt made. One carrying work the
  # epic lacks is reused where it stands, never reset onto the epic's newer tip.
  it "reuses an issue branch lain owns that carries unlanded work where it stands, moving neither it nor its marker" do
    main = git(repo, "rev-parse", "main")
    work = git(repo, "commit-tree", git(repo, "rev-parse", "main^{tree}"), "-p", "main", "-m", "a's work")
    git(repo, "branch", "lain/issue/demo/a", work)
    git(repo, "update-ref", "refs/lain/owned/heads/lain/issue/demo/a", main)

    supervising do |supervisor|
      checkout = launch(supervisor, "a").actor.tap(&:settle).session.worker_env.cwd

      expect(git(checkout, "rev-parse", "HEAD^")).to eq(work)
      expect(git(repo, "rev-parse", "refs/lain/owned/heads/lain/issue/demo/a")).to eq(main)
    end
    expect(first_prompt(provider.requests.last)).to include("reused", work)
  end

  # One whose every commit has landed on the epic carries nothing to keep, so
  # a retry starts it from the epic's tip rather than from a stale base.
  it "moves a landed issue branch lain owns and its marker to epic/demo's tip, and says it was cut from there" do
    main = git(repo, "rev-parse", "main")
    git(repo, "branch", "lain/issue/demo/a", main)
    git(repo, "update-ref", "refs/lain/owned/heads/lain/issue/demo/a", main)

    supervising do |supervisor|
      checkout = launch(supervisor, "a").actor.tap(&:settle).session.worker_env.cwd

      expect(git(checkout, "rev-parse", "HEAD^")).to eq(epic_tip)
      expect(git(repo, "rev-parse", "refs/lain/owned/heads/lain/issue/demo/a")).to eq(epic_tip)
    end
    expect(first_prompt(provider.requests.last)).to include("cut from the tip of `epic/demo`")
  end

  # A delete running in a sibling reads checkouts once its marker is gone, so a
  # lease taken just after that read is one it cannot see. The launch that
  # took it is the side that must stop, before the red step or a first turn.
  it "refuses a launch whose branch lost lain's marker as it was checked out, spawning nothing" do
    git(repo, "branch", "lain/issue/demo/a", "main")
    git(repo, "update-ref", "refs/lain/owned/heads/lain/issue/demo/a", git(repo, "rev-parse", "main"))
    deleting = lambda do |*args, **options|
      git(repo, "update-ref", "-d", "refs/lain/owned/heads/lain/issue/demo/a") if args.include?("switch")
      Lain::Shell::Out.new(*args, **options)
    end
    renderer = backend.library.renderer

    supervising do |supervisor|
      actor = described_class.new(slug: "demo", supervisor:, subagent: build.method(:epic_subagent), renderer:, home:,
                                  plan:, repo_root: repo, tests: red_step(renderer), lanes: child_lanes,
                                  shell_out_factory: deleting)

      expect { actor.call("a", subject: "app/models/order.rb", acceptance: tested) }
        .to raise_error(Lain::Isolation::WorkingBranch::Refused, /another run is deleting it/)
    end
    expect(provider.call_count).to eq(0)
  end

  # A re-run of the epic finds what an earlier run left: issue a's lain-owned
  # branch, cut at main before the epic moved on, carrying its red step's commit.
  context "when an earlier run left issue a's branch carrying its red commit" do
    def earlier(asker, journal: Lain::CLI::Chronicle::Null.new.record_journal, **)
      described_class::Earlier.new(slug: "demo", repo_root: repo, asker:, journal:, **)
    end

    def owned_branch(id, landed: false)
      tip = landed ? git(repo, "rev-parse", "main") : unlanded_commit(id)
      git(repo, "branch", "lain/issue/demo/#{id}", tip)
      git(repo, "update-ref", "refs/lain/owned/heads/lain/issue/demo/#{id}", tip)
    end

    def unlanded_commit(id)
      git(repo, "commit-tree", git(repo, "rev-parse", "main^{tree}"), "-p", "main", "-m", "#{id}'s work")
    end

    def standing?(id)
      shell(repo, "rev-parse", "--verify", "--quiet", "refs/heads/lain/issue/demo/#{id}").exitstatus.zero?
    end

    def deletes?(words)
      owned_branch("a") unless standing?("a")
      Sync { earlier(IssueActorSpecAsker.new(words)).call(resumed: false) }
      !standing?("a")
    end

    def earlier_red
      git(repo, "branch", "lain/issue/demo/a", "main")
      git(repo, "update-ref", "refs/lain/owned/heads/lain/issue/demo/a", git(repo, "rev-parse", "main"))
      git(repo, "switch", "-q", "lain/issue/demo/a")
      red_committed
      git(repo, "switch", "-q", "main")
      git(repo, "rev-parse", "lain/issue/demo/a")
    end

    def red_committed
      FileUtils.mkdir_p(File.join(repo, File.dirname(target)))
      File.write(File.join(repo, target), "RSpec.describe Order do\nend\n")
      git(repo, "add", "--", target)
      git(repo, "commit", "--no-verify", "-q", "-m",
          "test: failing tests at #{target}, from criteria #{criteria_digest_a}")
    end

    def anchors_at(commit)
      git(repo, "for-each-ref", "--points-at", commit, "--format=%(refname)", "refs/lain/worker/")
    end

    it "deletes on the human's word: the branch is cut fresh at epic/demo's tip, the old tip kept on an anchor" do
      old = earlier_red
      asker = IssueActorSpecAsker.new("delete")

      discarded = nil
      supervising do |supervisor|
        discarded = earlier(asker).call(resumed: false)
        checkout = launch(supervisor, "a").actor.tap(&:settle).session.worker_env.cwd

        expect(git(checkout, "rev-parse", "HEAD^")).to eq(epic_tip)
        expect(git(repo, "rev-parse", "refs/lain/owned/heads/lain/issue/demo/a")).to eq(epic_tip)
      end

      expect(asker.asked.size).to eq(1)
      expect(asker.asked.first).to include("lain/issue/demo/a", "keep", "delete")
      expect(anchors_at(old)).to start_with("refs/lain/worker/")
      expect(discarded.map { |gone| [gone.branch, gone.anchor] }).to eq([["lain/issue/demo/a", anchors_at(old)]])
      expect(first_prompt(provider.requests.last)).to include("cut from the tip of `epic/demo`")
    end

    context "when the branch is kept" do
      # The orchestrator's one round trip, and no test_engineer: the red step
      # spawns nothing over a commit it carries forward.
      let(:script) { [text_response("plan done")] }

      it "keeps on the human's word: the red step passes on the existing red commit and the actor continues" do
        old = earlier_red
        asker = IssueActorSpecAsker.new("keep")

        supervising do |supervisor|
          earlier(asker).call(resumed: false)
          launched = launch(supervisor, "a").tap { |row| row.actor.settle }

          expect(launched.tests.sha).to eq(old)
          expect(git(launched.actor.session.worker_env.cwd, "rev-parse", "HEAD")).to eq(old)
        end

        expect(asker.asked.size).to eq(1)
        expect(provider.call_count).to eq(1)
        brief = first_prompt(provider.requests.last)
        expect(brief).to include("reused", old)
        expect(brief).not_to match(%r{stands on `lain/issue/demo/a`,\s+cut from the tip})
      end

      it "keeps without asking when the chat carrying the run was resumed" do
        old = earlier_red
        asker = IssueActorSpecAsker.new("delete")

        supervising do |supervisor|
          earlier(asker).call(resumed: true)

          expect(launch(supervisor, "a").tap { |row| row.actor.settle }.tests.sha).to eq(old)
        end

        expect(asker.asked).to be_empty
        expect(git(repo, "rev-parse", "lain/issue/demo/a")).to eq(old)
        expect(anchors_at(old)).to eq("")
      end
    end

    # Deleting is the one answer a second answer cannot take back, so only the
    # word itself deletes: spoken in any case, with a closing full stop or
    # exclamation mark, the way a gate reads a reply.
    it "deletes on delete in any case with trailing punctuation, and keeps on every other reply" do
      deleting = ["delete", "Delete", " DELETE!\n", "delete."].map { |words| deletes?(words) }
      replies = ["keep", "d", "del", "yes", "delete it", "delete?", "don't delete", "", nil]
      keeping = replies.map { |words| deletes?(words) }

      expect(deleting).to all(be(true))
      expect(keeping).to all(be(false))
    end

    it "keeps once the question goes unanswered past its timeout, withdrawing it" do
      owned_branch("a")
      asker = IssueActorSpecAsker.new(nil, answers: false)

      kept = Sync { earlier(asker, timeout: 0.2).call(resumed: false) }

      expect([kept, standing?("a")]).to eq([[], true])
      expect(asker.withdrawn.size).to eq(1)
    end

    # An asker admits one outstanding question, and an inbox lists a question
    # until the record retires it.
    it "withdraws the question it asked and retires it in the record once answered" do
      owned_branch("a")
      asker = IssueActorSpecAsker.new("keep", named: true)
      journal = IssueActorSpecJournal.new

      Sync { earlier(asker, journal:).call(resumed: false) }

      expect(asker.withdrawn.size).to eq(1)
      expect(journal.records.map(&:class)).to eq([Lain::Telemetry::QuestionsConsumed])
      expect(journal.records.first.digests).to eq([IssueActorSpecAsker::Named.new.digest])
    end

    context "when the chat's real asker puts the question" do
      def retired_by(store)
        journal = IssueActorSpecJournal.new
        asker = Lain::Tools::AskHuman.new(parent: Lain::Dag::Factory.timeline(store:))
        Sync { earlier(asker, journal:, timeout: 0.05).call(resumed: false) }
        journal.records.flat_map(&:digests)
      end

      it "journals the same question digest when the run is repeated over a fresh Store" do
        owned_branch("a")

        first, rerun = Array.new(2) { retired_by(Lain::Dag::Factory.store) }

        expect(rerun).to eq(first).and have_attributes(size: 1)
      end

      it "asks a question of its own when a relaunch asks again over the same Store" do
        owned_branch("a")
        store = Lain::Dag::Factory.store

        first, again = Array.new(2) { retired_by(store) }

        expect(again).not_to eq(first)
      end
    end

    it "says in its question that delete removes every earlier branch it lists" do
      %w[a b].each { |id| owned_branch(id) }
      asker = IssueActorSpecAsker.new("keep")

      Sync { earlier(asker).call(resumed: false) }

      expect(asker.asked.first).to include("lain/issue/demo/a", "lain/issue/demo/b")
      expect(asker.asked.first).to match(/delete removes all \d+ of these earlier branches/)
    end

    it "offers only the branches that have not landed on the epic" do
      owned_branch("a", landed: true)
      owned_branch("b")
      asker = IssueActorSpecAsker.new("keep")

      Sync { earlier(asker).call(resumed: false) }

      expect(asker.asked.first).to include("lain/issue/demo/b").and(satisfy { |text| !text.include?("demo/a") })
      expect(asker.asked.first).to include("delete removes all 1 of these")
    end

    it "asks nothing when every earlier branch has landed" do
      owned_branch("a", landed: true)
      asker = IssueActorSpecAsker.new("delete")

      Sync { earlier(asker).call(resumed: false) }

      expect([asker.asked, standing?("a")]).to eq([[], true])
    end

    it "deletes none of the branches when any one of them cannot be deleted" do
      %w[a b].each { |id| owned_branch(id) }
      held = File.join(@root, "held-b")
      git(repo, "worktree", "add", "-q", held, "lain/issue/demo/b")

      expect { Sync { earlier(IssueActorSpecAsker.new("delete")).call(resumed: false) } }
        .to raise_error(Lain::Isolation::WorkingBranch::Refused, %r{lain/issue/demo/b.*#{Regexp.escape(held)}}m)
      expect([standing?("a"), standing?("b")]).to eq([true, true])
      expect(git(repo, "for-each-ref", "refs/lain/worker/")).to eq("")
    end

    # Judged whole, a branch can still move before its own delete: a sibling
    # committing to it then. What was deleted already is gone, so the refusal
    # has to say where those tips went.
    it "names each branch already deleted and its anchor when a later delete loses its race" do
      %w[a b].each { |id| owned_branch(id) }
      moving = lambda do |*args, **options|
        if args.include?("-d") && args.include?("refs/lain/owned/heads/lain/issue/demo/b")
          git(repo, "update-ref", "refs/heads/lain/issue/demo/b",
              git(repo, "commit-tree", git(repo, "rev-parse", "main^{tree}"), "-p", "main", "-m", "a sibling's"))
        end
        Lain::Shell::Out.new(*args, **options)
      end
      a_tip = git(repo, "rev-parse", "lain/issue/demo/a")
      a_anchor = Lain::Isolation::Worktree::Handback::Naming.new("lain/issue/demo/a #{a_tip}").ref

      expect { Sync { earlier(IssueActorSpecAsker.new("delete"), shell_out_factory: moving).call(resumed: false) } }
        .to raise_error(Lain::Isolation::WorkingBranch::Refused) { |error|
          expect(error.message).to include("deleted lain/issue/demo/a, its old tip kept at #{a_anchor}")
          expect(error.message).to include("refs/heads/lain/issue/demo/b could not be deleted")
          expect(error.message).to include("still marked")
        }
      expect([standing?("a"), standing?("b")]).to eq([false, true])
    end

    it "names each branch already deleted when a later delete cannot read its marker at all" do
      %w[a b].each { |id| owned_branch(id) }
      unreadable = lambda do |*args, **options|
        marker = args.last == "refs/lain/owned/heads/lain/issue/demo/b" && args.include?("--verify")
        broken = marker && !standing?("a")
        Lain::Shell::Out.new(*(broken ? ["sh", "-c", "echo bad ref >&2; exit 128"] : args), **options)
      end

      expect { Sync { earlier(IssueActorSpecAsker.new("delete"), shell_out_factory: unreadable).call(resumed: false) } }
        .to raise_error(Lain::Isolation::WorkingBranch::Refused, %r{deleted lain/issue/demo/a.*bad ref}m)
      expect([standing?("a"), standing?("b")]).to eq([false, true])
    end

    it "lists a delete an earlier run left unfinished, and finishes it on delete" do
      owned_branch("a")
      tip = git(repo, "rev-parse", "lain/issue/demo/a")
      anchor = Lain::Isolation::Worktree::Handback::Naming.new("lain/issue/demo/a #{tip}").ref
      git(repo, "update-ref", anchor, tip)
      git(repo, "update-ref", "-d", "refs/lain/owned/heads/lain/issue/demo/a")
      asker = IssueActorSpecAsker.new("delete")

      gone = Sync { earlier(asker).call(resumed: false) }

      expect(asker.asked.first).to include("lain/issue/demo/a at #{tip} (a delete lain left unfinished)")
      expect([gone.map(&:anchor), standing?("a")]).to eq([[anchor], false])
    end

    it "asks nothing over an epic no earlier run left a branch in" do
      asker = IssueActorSpecAsker.new("delete")

      Sync { earlier(asker).call(resumed: false) }

      expect(asker.asked).to be_empty
    end

    it "never offers a branch lain did not create, and the launch still refuses naming it" do
      git(repo, "branch", "lain/issue/demo/a", "main")
      held = git(repo, "rev-parse", "lain/issue/demo/a")
      asker = IssueActorSpecAsker.new("delete")

      supervising do |supervisor|
        earlier(asker).call(resumed: false)

        expect { launch(supervisor, "a") }
          .to raise_error(Lain::Isolation::WorkingBranch::Refused, %r{lain/issue/demo/a})
      end

      expect(asker.asked).to be_empty
      expect(git(repo, "rev-parse", "lain/issue/demo/a")).to eq(held)
    end
  end

  # A relaunch after a human ruled on the gate from the CLI: the ruling sits in a session file of
  # its own, over the first attempt's anchored commit, and the second attempt is briefed with it.
  context "when a human ruled on the first attempt's implementation gate from the CLI" do
    let(:reason) { "keep spike/ on spike/m0; land only docs/m0-findings.md" }
    let(:verdicts) { Lain::Approval::Verdict }
    let(:first_sha) { "1" * 40 }
    let(:second_sha) { "2" * 40 }

    def journals
      -> { Lain::CLI::SessionJournals.of(paths, repo, types: [Lain::Epic::SignoffQueue::JOURNAL_TYPE]).to_a }
    end

    def last_ruling = described_class::LastRuling.new(slug: "demo", journals:)

    def ruled_actor(supervisor)
      renderer = backend.library.renderer
      described_class.new(slug: "demo", supervisor:, subagent: build.method(:epic_subagent), renderer:, home:, plan:,
                          repo_root: repo, tests: red_step(renderer), lanes: child_lanes, ruling: last_ruling)
    end

    def anchored_first_attempt
      ref = Lain::Isolation::Worktree::Handback::Naming.new("issue.demo.a.1").ref
      git(repo, "update-ref", ref, epic_tip)
      epic_tip
    end

    def address(sha) = Lain::Epic::Submission.implementation_address(slug: "demo", issue_id: "a", sha:)

    def ruled(verdict, sha, answered_by: "human", policy: "signoff")
      decision = Lain::Epic::GateDecision.new(artifact_digest: address(sha), epic_slug: "demo", stage: "implementation",
                                              verdict:, answered_by:, policy:, latency: 0.0, issue_id: "a")
      File.open(File.join(paths.filing_dir(root: repo), "cli-ruling.ndjson"), "a") do |io|
        Lain::Journal.new(io:, clock: -> { "2026-01-02T00:00:00Z" }).record(decision)
      end
    end

    def relaunched_brief
      supervising do |supervisor|
        ruled_actor(supervisor).call("a", subject: "app/models/order.rb", acceptance: tested, attempt: 2)
                               .actor.settle
      end
      first_prompt(provider.requests.last)
    end

    def ruling_section(brief) = brief[/^## The human's last gate ruling\n.*?(?=^## |\z)/m]

    def ruling_of(shas: [first_sha, second_sha]) = last_ruling.call("a", shas:)

    it "briefs the relaunch with the deny's reason whole, its stage and the sha it ruled on" do
      sha = anchored_first_attempt
      ruled(verdicts::Deny.new(note: reason), sha)

      expect(ruling_section(relaunched_brief)).to include(reason, "implementation", "`#{sha}`", "denied")
    end

    it "briefs the relaunch with a hold's reason" do
      sha = anchored_first_attempt
      ruled(verdicts::Hold.new(note: reason), sha)

      expect(ruling_section(relaunched_brief)).to include(reason, "implementation", sha, "held")
    end

    it "adds no ruling section once the gate is approved" do
      sha = anchored_first_attempt
      ruled(verdicts::Deny.new(note: reason), sha)
      ruled(verdicts::Approve.new, sha)

      expect(relaunched_brief).not_to include("## The human's last gate ruling", reason)
    end

    it "names the gate address when no earlier attempt's anchor is the commit it ruled on" do
      ruled(verdicts::Deny.new(note: reason), first_sha)

      expect(ruling_section(relaunched_brief)).to include("gate address `#{address(first_sha)}`")
    end

    # A blank reply at the gate's prompt denies, credited to the human, with no note.
    it "says the human gave no reason, rather than quoting nothing" do
      sha = anchored_first_attempt
      ruled(verdicts::Deny.new, sha)

      section = ruling_section(relaunched_brief)
      expect(section).to include("gave no reason")
      expect(section).not_to include("> ")
    end

    it "cuts an oversize reason to a bound, and says the quote was cut" do
      sha = anchored_first_attempt
      ruled(verdicts::Deny.new(note: "x" * 200_000), sha)

      section = ruling_section(relaunched_brief)
      expect(section.bytesize).to be < 5_000
      expect(section).to include("cut")
    end

    it "quotes a deny a human gave from the phone, which names the device" do
      ruled(verdicts::Deny.new(note: reason), first_sha, answered_by: "remote:pixel")

      expect(ruling_of.to_h).to include(word: "denied", ruled_on: first_sha, reason:)
    end

    describe "a decision no human made" do
      let(:gate) { Lain::Epic::Gate }

      it "quotes no deny the end of input stood for" do
        ruled(verdicts::Deny.new, first_sha, answered_by: Lain::Epic::GateReply::EOF, policy: gate::DEFAULT_POLICY)

        expect(ruling_of).to be_nil
      end

      it "quotes no machine's deny of attempt 2 after a human approved attempt 1" do
        ruled(verdicts::Approve.new, first_sha)
        ruled(Lain::Approval::Silence::DENY.verdict(30), second_sha, answered_by: gate::TIMEOUT_SURFACE,
                                                                     policy: gate::DEFAULT_POLICY)

        expect(ruling_of).to be_nil
      end

      it "quotes no human deny of attempt 1 once a machine approved attempt 2" do
        ruled(verdicts::Deny.new(note: reason), first_sha)
        ruled(verdicts::Approve.new, second_sha, answered_by: gate::Adjudicator::SURFACE, policy: "adjudicated")

        expect(ruling_of).to be_nil
      end

      it "quotes no Ctrl-C that ended the wait" do
        ruled(verdicts::Deny.new(note: gate::INTERRUPTED_SURFACE), first_sha, answered_by: gate::INTERRUPTED_SURFACE,
                                                                              policy: gate::DEFAULT_POLICY)

        expect(ruling_of).to be_nil
      end

      it "quotes no hold a silent window wrote" do
        ruled(Lain::Approval::Silence::HOLD.verdict(30), first_sha, answered_by: gate::TIMEOUT_SURFACE,
                                                                    policy: gate::DEFAULT_POLICY)

        expect(ruling_of).to be_nil
      end

      it "quotes no deny a silent window wrote" do
        ruled(Lain::Approval::Silence::DENY.verdict(30), first_sha, answered_by: gate::TIMEOUT_SURFACE,
                                                                    policy: gate::DEFAULT_POLICY)

        expect(ruling_of).to be_nil
      end

      it "quotes no refusal the unattended asker gave, remedy and all" do
        ruled(verdicts::Deny.new(note: "nobody is at the keyboard; add `gate :implementation, :hands_off`"), first_sha,
              answered_by: Lain::Tools::AskHuman::Unattended::SURFACE, policy: gate::DEFAULT_POLICY)

        expect(ruling_of).to be_nil
      end

      it "quotes no adjudicator's deny" do
        ruled(verdicts::Deny.new, first_sha, answered_by: gate::Adjudicator::SURFACE, policy: "adjudicated")

        expect(ruling_of).to be_nil
      end
    end

    describe "which ruling is the human's last" do
      it "answers a deny of attempt 2 made after a hold of attempt 1" do
        ruled(verdicts::Hold.new(note: "wait for the schema"), first_sha)
        ruled(verdicts::Deny.new(note: "attempt 2 is still too wide"), second_sha)

        expect(ruling_of.to_h).to include(word: "denied", ruled_on: second_sha, reason: "attempt 2 is still too wide")
      end

      it "answers the newest of 3 holds, a re-hold of the first commit" do
        ruled(verdicts::Hold.new(note: "first note on 1"), first_sha)
        ruled(verdicts::Hold.new(note: "note on 2"), second_sha)
        ruled(verdicts::Hold.new(note: "newest note, on 1"), first_sha)

        expect(ruling_of.to_h).to include(word: "held", ruled_on: first_sha, reason: "newest note, on 1")
      end

      it "answers nothing while a newer attempt is parked over an older deny" do
        ruled(verdicts::Deny.new(note: reason), first_sha)
        ruled(Lain::Epic::GateDecision::Deferred.new, second_sha, answered_by: "policy",
                                                                  policy: Lain::Epic::SignoffQueue::DEFERRED_POLICY)

        expect(ruling_of).to be_nil
      end
    end
  end
end
