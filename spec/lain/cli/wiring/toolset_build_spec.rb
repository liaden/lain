# frozen_string_literal: true

# The role spawn a document critique asks for its children, recording the
# model and prompt each was asked for.
class ToolsetBuildSpecCritiqueSpawn
  Seam = Struct.new(:context_factory, :provider)

  attr_reader :calls

  def initialize = @calls = []

  def seam
    Seam.new(-> { Lain::Context.new(model: "author-model", max_tokens: 64) }, Lain::Provider::Mock.new)
  end

  def within(_worker_env) = self

  def never_parking = self

  def call(role, mode, prompt, model:)
    @calls << { role:, mode:, prompt:, model: model.model }
    Lain::Tool::Result.ok("VERDICT: approve")
  end
end

# {Lain::CLI::Chronicle::Null#observer} answers a FRESH Null chain writer on
# every call, which cannot tell a forwarded observer from a discarded one -- the
# assertion would pass against `observer: EventLog::ChainWriter::Null.new`. This one
# holds ONE, so the spawn seam's observer member is an identity claim.
class ToolsetBuildChronicle < Lain::CLI::Chronicle::Null
  def observer = @observer ||= ->(event) { event }
end

# The handoff duck, recording which workers' leases ended in a reclaim. It
# releases each, as every real handoff does on its way out.
class ToolsetBuildHandoff
  attr_reader :reclaimed

  def initialize
    @reclaimed = []
  end

  def reclaim(lease, worker_id:, **)
    @reclaimed << worker_id
    lease.release
    Lain::Isolation::WorkerHandoff::Report.nothing
  end

  def surrender(lease, **)
    lease.release
    Lain::Isolation::WorkerHandoff::Report.nothing
  end
end

# The self-sync duck, recording whether each child it was offered may be asked
# to rebase.
class ToolsetBuildSync
  attr_reader :askable

  def initialize
    @askable = []
  end

  def call(_lease, worker:, worker_id:)
    @askable << [worker_id, worker.askable?]
    Lain::Isolation::SelfSync::Result::NONE
  end

  def editorless(worker_env) = worker_env
end

# The capability half of the chat assembly, extracted from {Lain::CLI::Wiring}
# (a review fix) once that class hit its ClassLength budget with two more
# cards queued against it. Driven here as the standalone object the extraction
# claims it is: a real Backend, a real recorder, no Wiring anywhere.
RSpec.describe Lain::CLI::Wiring::ToolsetBuild do
  subject(:toolset_build) { build_with(options) }

  let(:backend) { Lain::CLI::Backend.new({ provider: "ollama", model: nil, max_tokens: 64 }, root: Dir.pwd) }
  let(:chronicle) { ToolsetBuildChronicle.new }
  let(:recorder) { Lain::Memory::Recorder.new }
  let(:journal) { RecordingChannel.new }
  let(:supervisor) { Lain::Supervisor.new(journal:) }
  let(:ask_human) { Lain::Tools::AskHuman.new(parent: -> { CoreGraph.timeline }) }
  let(:options) { {} }

  # A root the working directory could never be mistaken for. `root:` is
  # required now (see the constructor's note and
  # spec/lain/project/root_defaults_spec.rb), and stating an obviously-fake one
  # is what makes "the value flows" visible rather than coincidental.
  let(:root) { "/srv/toolset-build-project" }

  # The run's own spooled provider and live parent handle, held as lets so the
  # spawn seam's members can be asserted by identity rather than by type.
  let(:provider) { backend.provider(spool: chronicle.spool) }
  let(:parent) { -> { Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store) } }

  # The session's ONE library, injected -- what {Skill::Library} replaced the `catalog:`
  # keyword and the `backend.slots` reach-through with. The live path hands in
  # the Backend's, which is where the run's single load lives.
  let(:library) { backend.library }

  # A chat outside an epic, which is the overwhelmingly common one: its epic
  # tools are epic_write, epic_graph and epic_submit, so nothing below has to know a
  # mounted epic exists.
  # The example that DOES care wires a real {Lain::CLI::EpicMount}.
  let(:epic) { SpecNulls.unmounted_epic }

  # The run's real switches, not a double: `/mode` writes these, and
  # the whole claim is that a child reads them LIVE. A stub with a fixed
  # policy would pass whether or not the read is live, which is the one thing
  # worth asserting here.
  # Its own journal, not this file's `RecordingChannel`: a switch flip goes
  # through `#record`, which is the Journal duck rather than the Channel one.
  # `toolset:` is the whole shipped registry, the set `switchboard_spec.rb`
  # itself builds its board over.
  #
  # `sensitivity:` is a REAL policy gating a real path, for the same reason the
  # switches are real: the claim about that third axis is that whatever the
  # board holds is what a child consults, and the Null default would make every
  # identity assertion below pass against a build that forgot the axis entirely
  # -- both sides would be the one shared Null.
  let(:sensitivity) do
    Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: "/home/tester", cwd: "/home/tester/proj"))
  end
  let(:switchboard) do
    Lain::CLI::Switchboard.new(journal: Lain::Journal.new(io: StringIO.new), model: "test-model",
                               sensitivity:,
                               toolset: Lain::Toolset.new(ToolRegistry.names.map { |name| ToolRegistry.build(name) }))
  end

  # `switchboard:` and `askers:` are required of every caller, so the seams
  # these examples drive name what they are wired to -- the ungated board and
  # the queue nobody drains both live in spec/support for that reason.
  def build_with(options, **over)
    described_class.new(backend:, provider:, chronicle:, options:, supervisor:, parent:, journal:, library:, epic:,
                        root:, switchboard: -> { SpecNulls::NoSwitchboard },
                        askers: SpecNulls::UnwiredAskers.build, **SpecNulls.unloaded_project,
                        human: Lain::CLI::Human.new(kind: :terminal), **over)
  end

  describe "#build" do
    # `--exec` names WHERE a shell command becomes a process, and the bash
    # tool is the one place in the capability floor that becomes one. The
    # backend is INJECTED down to it rather than resolved here, for
    # {Lain::CLI::Wiring}'s reason: a container mounts the PROJECT's root, and
    # this object has no Project to read one from.
    #
    # `@exec` is read through the ivar because {Lain::Tools::Bash} exposes no
    # reader for it -- the transport is a run's choice, not a fact the tool
    # publishes. cli_spec.rb reads `@config` off a Provider the same way.
    describe "the exec backend the bash tool becomes a process through" do
      def bash_backend(toolset) = toolset.fetch("bash").instance_variable_get(:@exec)

      it "hands the bash tool the backend it was built with" do
        chosen = Lain::Exec::Docker.new(image: "img:1", project: "/srv/project")

        toolset = build_with(options, exec: chosen).build(recorder, ask_human:)

        expect(bash_backend(toolset)).to be_a(Lain::Exec::Priming)
        expect(bash_backend(toolset).__getobj__).to be(chosen)
      end

      # The default is the whole point: an unflagged chat runs commands through
      # the in-process backend exactly as it did before `--exec` existed.
      it "defaults to the in-process backend, so an unflagged chat is unchanged" do
        backend = bash_backend(toolset_build.build(recorder, ask_human:))

        expect([backend.class, backend.__getobj__.class]).to eq([Lain::Exec::Priming, Lain::Exec::Local])
      end

      # The floor is what a subagent role attenuates FROM, so a child's bash
      # runs through the same transport its parent's does -- one run, one
      # answer to "how does a command become a process".
      it "gives the capability floor the same backend, so an attenuated child cannot differ" do
        chosen = Lain::Exec::Docker.new(image: "img:1", project: "/srv/project")

        floor = Lain::CLI::Wiring::BaseTools.build(recorder, exec: chosen)

        expect(floor.find { |tool| tool.name == "bash" }.instance_variable_get(:@exec)).to be(chosen)
      end

      it "hands a bash child the variables the project's env pass names" do
        config = Lain::Config.new(epics: Lain::Config::Epics.new(home: :xdg), env_pass: %w[DATABASE_URL RAILS_ENV])
        exec = bash_backend(build_with(options, config:).build(recorder, ask_human:))

        stdout = with_env("DATABASE_URL" => "postgres://db", "RAILS_ENV" => "test") do
          exec.call(command: "printenv DATABASE_URL RAILS_ENV", cwd: Dir.pwd, env: ENV.to_h, timeout: 10).stdout
        end

        expect(stdout).to eq("postgres://db\ntest\n")
      end
    end

    # The OTHER thing that has to reach the bash tool, and the reason it is
    # threaded from {Lain::CLI::Wiring} rather than resolved here: the run's
    # {Lain::Shell::Verdict} is ALSO what the approval ladder's triage rung
    # consults, and the board is built from the finished toolset. One instance
    # at both seams is what makes "the journalled verdict is the verdict the
    # tool acted on" true by construction.
    #
    # `@verdict` is read through the ivar for `@exec`'s reason: the tool
    # publishes neither, and widening its surface to reach a spec would be the
    # spec shaping the subject.
    describe "the shell verdict the bash tool chooses its arm with" do
      def bash_verdict(toolset) = toolset.fetch("bash").instance_variable_get(:@verdict)

      let(:excluding_curl) do
        Lain::Shell::Verdict.new(capability_set: Lain::Shell::Exclusions.new(patterns: ["curl"]))
      end

      it "hands the bash tool the verdict it was built with, by identity" do
        toolset = build_with(options, verdict: excluding_curl).build(recorder, ask_human:)

        expect(bash_verdict(toolset)).to be(excluding_curl)
      end

      # The floor is what a child attenuates FROM, so the child's bash IS the
      # parent's bash and cannot hold a different table. Asserted through
      # {Lain::Tools::Subagent#attenuates_from} rather than by rebuilding the
      # floor, because the claim is about the object the spawn inherits.
      it "gives an attenuated child the same verdict instance, never a fresh one" do
        full = build_with(options, verdict: excluding_curl).build(recorder, ask_human:)

        expect(bash_verdict(full.fetch("subagent").attenuates_from)).to be(excluding_curl)
      end

      # The default is what an unwired build gets: a verdict restricting no
      # program, so a build with no session behaves as it did before the
      # keyword existed.
      it "defaults to a verdict that restricts no program" do
        toolset = toolset_build.build(recorder, ask_human:)

        expect(bash_verdict(toolset).call("curl http://example.com")).to be_allow
      end
    end

    describe "the resolver the bash tool names each stage with" do
      def bash_resolver(toolset) = toolset.fetch("bash").instance_variable_get(:@resolver)

      it "hands the bash tool the resolver it was built with, and its attenuated child the same one" do
        resolver = Lain::Shell::Executable::Resolver.new(root: Dir.pwd, fresh: Lain::Shell::Executable::Fresh.for_lineage([]))
        full = build_with(options, resolver:).build(recorder, ask_human:)

        expect(bash_resolver(full)).to be(resolver)
        expect(bash_resolver(full.fetch("subagent").attenuates_from)).to be(resolver)
      end

      it "defaults to a resolver that resolves nothing" do
        expect(bash_resolver(toolset_build.build(recorder, ask_human:))).to be(Lain::Shell::Executable::Resolver::NULL)
      end
    end

    it "builds a chat toolset whose grep answers a lookaround pattern" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "a.txt"), "foobar\nfoobaz\n")

        grep = toolset_build.build(recorder, ask_human:).fetch("grep")
        result = grep.call({ "pattern" => "foo(?=bar)", "path" => dir })

        expect(result.content).to eq("a.txt:1:foobar")
      end
    end

    it "reports, through session_usage, the chat's spend with its settled children's included" do
      spend = Lain::Budget::Shared.new
      spend.reserve { Lain::Budget::Ceilings::UNLIMITED }
           .settle(Lain::Budget::Spent.zero.with(usage: Lain::Usage.new(input_tokens: 700)))
      chat = Lain::Agent.new(provider: Lain::Provider::Mock.new, toolset: Lain::Toolset.new([]),
                             context: Lain::Context.new(model: "m", max_tokens: 64), spend:)

      reported = build_with({}, agent: -> { chat }).build(recorder, ask_human:).fetch("session_usage").call({}, nil)

      expect(reported.content).to include("  total: 700")
    end

    it "spawns the chat's children over a seam that reads the command the chat is running" do
      chat = Lain::Agent.new(provider: Lain::Provider::Mock.new, toolset: Lain::Toolset.new([]),
                             context: Lain::Context.new(model: "m", max_tokens: 64))
      built = build_with({}, agent: -> { chat })
      built.build(recorder, ask_human:)
      chat.command = "create-epic-issues"

      expect(Lain.live(built.role_spawn.seam.command)).to eq("create-epic-issues")
    end

    it "spawns the chat's children over a seam that shows the paths the chat's board shows" do
      chat = Lain::Agent.new(provider: Lain::Provider::Mock.new, toolset: Lain::Toolset.new([]),
                             context: Lain::Context.new(model: "m", max_tokens: 64))
      known = Lain::Sensitivity::KnownPaths.new([], root: "/p/proj")
      board = Struct.new(:known_paths).new(known)
      built = build_with({}, agent: -> { chat }, switchboard: -> { board })
      built.build(recorder, ask_human:)

      expect(Lain.live(built.role_spawn.seam.known_paths)).to be(known)
    end

    it "layers the capability floor, the child seam, and the three main-agent-only tools" do
      names = toolset_build.build(recorder, ask_human:).names

      expect(names).to include(*Lain::CLI::Wiring::BaseTools.build(recorder).map(&:name))
      expect(names).to include("subagent", "ask_human", "run_skill", "session_usage")
    end

    # The layering IS the policy: a child attenuates from the floor, so it must
    # not inherit the seam that asks the human a question, nor the one that
    # renders a skill back into a conversation that is not the child's.
    #
    # Read through {Lain::Tools::Subagent#attenuates_from}, not through the
    # two-deep `@builder` / `@toolset` reach-through this used to use: that pinned
    # the {ChildBuilder} extraction's private shape, so the extraction could not
    # be reshaped without touching a spec about capability layering.
    # `not_to include` ALONE is vacuous -- it passes for an empty Toolset, so it
    # cannot tell "attenuated from the floor" from "attenuated to nothing". The
    # exact match is what makes the negative mean something.
    it "attenuates the child from the floor, never from the main agent's own set" do
      full = toolset_build.build(recorder, ask_human:)
      floor = Lain::CLI::Wiring::BaseTools.build(recorder).map(&:name) + %w[git_show]

      inherited = full.fetch("subagent").attenuates_from.names

      expect(inherited).to match_array(floor)
      expect(inherited).not_to include("ask_human", "run_skill", "subagent", "session_usage")
    end

    # A chat outside an epic offers no review tool at all, and the way it
    # says so is a collection without one rather than a nil this build has to
    # test for. `include` on its own would be vacuous here, so the floor is
    # pinned too: the set must be the ordinary one, minus nothing.
    it "adds no review tool when the chat is in no epic" do
      names = toolset_build.build(recorder, ask_human:).names

      expect(names).not_to include("request_review")
      expect(names).to include("subagent", "ask_human", "run_skill", "session_usage")
    end

    # Built through EpicMount.for, as a real chat's is: it still carries
    # epic_write, so the chat can start its first epic.
    context "when a real chat resolved no epic" do
      let(:epic) do
        Lain::CLI::EpicMount.for(chronicle: Lain::CLI::Chronicle::Null.new, options: {}, root:,
                                 config: Lain::Config.new(epics: Lain::Config::Epics.new(home: :repo)),
                                 told: ->(_line) {})
      end

      it "offers epic_write, epic_graph and epic_submit, and no review tool" do
        names = toolset_build.build(recorder, ask_human:).names

        expect(names).to include("epic_write", "epic_graph", "epic_submit")
        expect(names).not_to include("request_review")
      end
    end

    context "when a chat resolved a mounted epic" do
      around do |example|
        Dir.mktmpdir do |dir|
          @project = dir
          example.run
        end
      end

      let(:root) { @project }
      let(:paths) { Lain::Paths.new(env: { "XDG_STATE_HOME" => File.join(@project, "state"), "HOME" => @project }) }
      let(:config) { Lain::Config.new(epics: Lain::Config::Epics.new(home: :repo), review:) }
      let(:epic) do
        home = Lain::Epic::Home.resolve(config:, paths:, root:, slug: "alpha")
        graph = Lain::Epic::Graph.new(issues: [Lain::Epic::Issue.new(id: "a1", title: "t")])
        home.epic.write(Lain::Epic::Document.to_markdown(graph))
        Lain::CLI::EpicMount.for(chronicle: Lain::CLI::Chronicle::Null.new, options: {}, root:, config:, paths:,
                                 told: ->(_line) {})
      end

      # A served window for any model, so the critique sizes its children without a live provider.
      let(:served_window) do
        Class.new do
          def resolve(model)
            Lain::CLI::Backend::WindowBook::Served.new(model:, window_tokens: 32_768,
                                                       provenance: Lain::ContextWindow::PROBED).resolve(model)
          end
        end.new
      end
      let(:reviewer) { nil }
      let(:review) { Lain::Config::Review.from({ "model" => reviewer }, path: nil) }
      # Records what the document critique spawns: the model each child is
      # asked to run on and the prompt it was shown.
      let(:spawn) { ToolsetBuildSpecCritiqueSpawn.new }

      let(:invocation) { Lain::Tool::Invocation.new(context: Lain::Session::Null.instance) }

      it "offers epic_review beside epic_graph" do
        names = build_with(options, paths:, config:).build(recorder, ask_human:).names

        expect(names).to include("epic_review")
        expect(names.index("epic_review")).to be > names.index("epic_graph")
      end

      def write_issue_file
        home = Lain::Epic::Home.resolve(config:, paths:, root:, slug: "alpha")
        FileUtils.mkdir_p(File.join(home.path, "issues"))
        File.write(File.join(home.path, "issues", "a1.md"), "ISSUE-A1\n")
      end

      def review_with_spawn
        write_issue_file
        allow(Lain::Skill::RoleSpawn).to receive(:new).and_return(spawn)
        allow(backend).to receive(:context_window).and_return(served_window)
        epic_review_tool.call({ "stage" => "issue_plan", "slug" => "alpha" }, invocation)
      end

      def epic_review_tool = build_with(options, paths:, config:).build(recorder, ask_human:).fetch("epic_review")

      it "runs the author's own model fresh when no review model is configured", :seam do
        result = review_with_spawn

        expect(result).not_to be_error
        expect(spawn.calls.map { _1[:model] }).to eq([""])
      end

      it "shows each child its issue file and epic.md as shared context", :seam do
        review_with_spawn

        expect(spawn.calls.first[:prompt]).to include("ISSUE-A1", "Shared context", "## epic.md")
        expect(spawn.calls.first.values_at(:role, :mode)).to eq(%i[reviewer_code fresh])
      end

      context "when the review model differs from the author's", :seam do
        let(:reviewer) { "reviewer-model" }

        it "runs the children on it" do
          review_with_spawn

          expect(spawn.calls.map { _1[:model] }).to eq(["reviewer-model"])
        end
      end

      context "when the review model is the author's", :seam do
        let(:reviewer) { backend.model }

        it "passes none, so the author's own runs fresh" do
          review_with_spawn

          expect(spawn.calls.map { _1[:model] }).to eq([""])
        end
      end
    end

    # The whole chain a chat runs: a real journaled chronicle, the real mount,
    # and the gate asking through the very ask_human the build was handed.
    context "when a chat with a session journal submits the research it wrote", :seam do
      around do |example|
        Dir.mktmpdir do |dir|
          @project = dir
          example.run
        ensure
          @chronicle&.close
        end
      end

      let(:root) { @project }
      let(:paths) { Lain::Paths.new(env: { "XDG_STATE_HOME" => File.join(@project, "state"), "HOME" => @project }) }
      let(:config) { Lain::Config.new(epics: Lain::Config::Epics.new(home: :repo)) }
      let(:chronicle) { @chronicle ||= Lain::CLI::Chronicle.for(enabled: true, paths:, root: Dir.pwd) }
      let(:epic) { Lain::CLI::EpicMount.for(chronicle:, options: {}, root:, config:, paths:, told: ->(_line) {}) }
      let(:ask_human) { Lain::Tools::AskHuman.new(parent: CoreGraph.timeline) }
      let(:invocation) { Lain::Tool::Invocation.new(context: Lain::Session::Null.instance) }

      def research = { "stage" => "research", "slug" => "frugirl-mvp" }

      it "asks the human through ask_human and journals their approval in the chat's session" do
        tools = build_with(options, paths:, config:).build(recorder, ask_human:)
        tools.fetch("epic_write").call({ "slug" => "frugirl-mvp", "artifact" => "research", "content" => "# r\n" },
                                       invocation)

        result = Sync do |task|
          call = task.async { tools.fetch("epic_submit").call(research, invocation) }
          task.yield until ask_human.pending?
          ask_human.reply("approve", ask_human.last_question.digest)
          call.wait
        end

        expect(result.content).to start_with("approved")
        decisions = Lain::Journal.records(File.foreach(chronicle.journal_path), type: "gate_decision").to_a
        expect(decisions.map { |record| record.values_at("stage", "verdict") }).to eq([%w[research approve]])
      end
    end

    context "when a chat with a session journal reshapes the epic it wrote", :seam do
      around do |example|
        Dir.mktmpdir do |dir|
          @project = dir
          example.run
        ensure
          @chronicle&.close
        end
      end

      let(:root) { @project }
      let(:paths) { Lain::Paths.new(env: { "XDG_STATE_HOME" => File.join(@project, "state"), "HOME" => @project }) }
      let(:config) { Lain::Config.new(epics: Lain::Config::Epics.new(home: :repo)) }
      let(:chronicle) { @chronicle ||= Lain::CLI::Chronicle.for(enabled: true, paths:, root: Dir.pwd) }
      let(:epic) { Lain::CLI::EpicMount.for(chronicle:, options: {}, root:, config:, paths:, told: ->(_line) {}) }
      let(:ask_human) { Lain::Tools::AskHuman.new(parent: CoreGraph.timeline) }
      let(:invocation) { Lain::Tool::Invocation.new(context: Lain::Session::Null.instance) }

      it "rewrites epic.md and journals the graph_revision in the chat's session" do
        tools = build_with(options, paths:, config:).build(recorder, ask_human:)
        tools.fetch("epic_write").call({ "slug" => "frugirl-mvp", "artifact" => "epic",
                                         "content" => "# F\n\n### [ ] `scaffold` scaffold it\n" }, invocation)

        tools.fetch("epic_graph").call({ "verb" => "split", "slug" => "frugirl-mvp", "id" => "scaffold",
                                         "into" => "cargo-init,ci" }, invocation)

        home = Lain::Epic::Home.resolve(config:, paths:, root:, slug: "frugirl-mvp")
        expect(home.read_epic.ids).to eq(%w[cargo-init ci])
        revisions = Lain::Journal.records(File.foreach(chronicle.journal_path), type: "graph_revision").to_a
        expect(revisions.map { |record| record["operation"] }).to eq(["split"])
      end
    end

    context "when the chat resolved an epic" do
      # A Toolset digests its members' schemas at construction, so a member
      # reaching Toolset.new from lib/ must answer #to_schema. Stubbing it on a
      # VERIFYING double is honest rather than conventional: Lain::Tool really
      # declares #to_schema (tool.rb:150), so rspec checks the stub against the
      # real method.
      let(:review_tool) do
        instance_double(Lain::Tool, name: "request_review",
                                    to_schema: { "name" => "request_review", "description" => "review",
                                                 "input_schema" => { "type" => "object" } })
      end
      let(:epic) { instance_double(Lain::CLI::EpicMount, tools: [review_tool]) }

      # Whatever the mount hands over is appended AFTER the floor, which is what
      # makes it main-agent-only: a child attenuates from the floor, so it can
      # never inherit a tool that parks holding an artifact's baton in a
      # conversation nobody is watching.
      it "appends the epic's tools where a child cannot inherit them" do
        full = toolset_build.build(recorder, ask_human:)
        floor = Lain::CLI::Wiring::BaseTools.build(recorder).map(&:name) + %w[git_show]

        expect(full.fetch("request_review")).to be(review_tool)
        expect(full.fetch("subagent").attenuates_from.names).to match_array(floor)
      end
    end

    # The six collaborators BOTH child seams attenuate over are one value, built once. The identity is
    # what makes "adding a seam member is a one-place change" checkable.
    it "hands the subagent tool and the role_spawn seam one spawn seam" do
      full = toolset_build.build(recorder, ask_human:)
      child = full.fetch("subagent").seam
      role = toolset_build.role_spawn.seam

      expect(Lain::Tools::Subagent::Seam.members.reject { |m| child.public_send(m).equal?(role.public_send(m)) })
        .to be_empty
      expect(child.tool_middleware.board).to be(role.tool_middleware.board)
      expect(child.tool_middleware.chronicle).to be(role.tool_middleware.chronicle)
    end

    # Where a child that did not answer names its parked question consumed: the
    # journal the chat's own gate retires a question on, so the live inbox
    # surfaces fold both, and never the session file alone.
    it "fills that seam's telemetry from the journal the live views fold" do
      tee = RecordingChannel.new
      allow(chronicle).to receive(:instrumentation).and_return(Lain::Agent::Instrumentation.new(journal: tee))
      toolset_build.build(recorder, ask_human:)

      expect(toolset_build.role_spawn.seam.telemetry).to be(tee)
    end

    # An actor child's write can land in a later parent round that would otherwise stage nothing.
    it "gives that seam a hook that primes the board's slot for a write_file and leaves bash to its exec" do
      primed = []
      slot = Struct.new(:trail) { def prime = trail << :prime }.new(primed)
      board = Struct.new(:snapshots).new(slot)
      build = build_with(options, switchboard: -> { board }).tap { _1.build(recorder, ask_human:) }
      hooks = build.role_spawn.seam.before_effect

      hooks.call(tool: Lain::Tools::Bash.new, context: nil)
      expect(primed).to eq([])
      hooks.call(tool: Lain::Tools::WriteFile.new, context: nil)
      expect(primed).to eq([:prime])
    end

    it "fills that seam from the run's provider, parent handle, journal, supervisor and chronicle observer" do
      toolset_build.build(recorder, ask_human:)
      seam = toolset_build.role_spawn.seam

      expect(seam.provider).to be(provider)
      expect(seam.parent).to be(parent)
      expect(seam.journal).to be(journal)
      expect(seam.supervisor).to be(supervisor)
      expect(seam.observer).to be(chronicle.observer)
      # Backend#context deliberately answers a FRESH value per call (its own
      # comment says so) and Context has no deep `==`, so the factory is checked
      # by what it renders. The system comes from the LIBRARY's slots, not from
      # `backend.context.system` -- reading the expected value off the subject
      # under test would pass however the factory renders.
      child_context = seam.context_factory.call
      expect([child_context.model, child_context.max_tokens, child_context.system])
        .to eq(["qwen3:4b", 64, library.slots.render])
    end

    # run_skill's renderer used to call ReplMiddleware.renderer with NO
    # arguments, which loaded a catalog AND a slots of its own off `Dir.pwd`.
    # The comment above it claimed "loaded once from the project root"; it was
    # the third Slots of the session. {Skill::Library} made the pair ONE injected library, so
    # this object no longer reaches through the Backend for the other half.
    it "renders run_skill through the injected library's catalog and slots" do
      toolset = toolset_build.build(recorder, ask_human:)
      renderer = toolset.fetch("run_skill").instance_variable_get(:@renderer)

      expect(renderer.instance_variable_get(:@catalog)).to be(library.catalog)
      expect(renderer.instance_variable_get(:@slots)).to be(library.slots)
    end

    it "runs a role child under the ceiling the configured budget names", :seam do
      table = Lain::Budget::Table.new(rows: { "test_engineer" => 80 })
      config = Lain::Config.new(epics: Lain::Config::Epics.new(home: :xdg), budget: table)
      reads = Array.new(70) { |i| tool_response(["r#{i}", "read_file", { "path" => "nowhere#{i}.txt" }]) }
      scripted = Lain::Provider::Mock.new(responses: reads + [text_response("finished")])
      configured = build_with(options, config:, provider: scripted)
      configured.build(recorder, ask_human:)

      result = Sync { configured.role_spawn.call(:test_engineer, :fresh, "go") }

      expect(result.content).to eq("finished")
    end

    it "frames the role_spawn seam against that same library's slots" do
      toolset_build.build(recorder, ask_human:)

      expect(toolset_build.role_spawn.instance_variable_get(:@slots)).to be(library.slots)
    end

    # The session's gate reaches a child through the ONE spawn seam, read LIVE
    # off the run's switches.
    describe "the session mode the children inherit" do
      # A THUNK, exactly as `wiring.rb` passes one: the board requires the
      # session's base `toolset:` and that toolset is what #build
      # RETURNS, so a board cannot exist when this seam is constructed. The
      # tool stack therefore reads through it later, as each child is built.
      subject(:toolset_build) { build_with(options, switchboard: -> { switchboard }) }

      # The stack a child is built behind, gate last, as the seam builds it.
      def child_layers
        toolset_build.build(recorder, ask_human:)
        toolset_build.role_spawn.seam.tool_middleware.call(Lain::WorkerEnv.default).to_a
      end

      def parent_layers = Lain::CLI::ToolGuard.stack(chronicle, switchboard).to_a

      # A gate's answer to `effect`, over the tool it names, read as whether it
      # refused -- nothing past the gate runs.
      def refuses?(gate, effect, tool)
        env = gate.call({ effect:, tool:, context: nil }) do |passed|
          passed.merge(result: Lain::Tool::Result.ok("passed on"))
        end
        env.fetch(:result).error?
      end

      def reads(path) = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "read_file", input: { "path" => path })

      # The third axis, and the privilege-inversion guard. Asserted by
      # IDENTITY rather than by agreement on a sample: two independently built
      # policies over the same rules answer the same way today and drift the
      # moment a project config differs, so "the child gates what the parent
      # gates" has to be "the child asks the parent's own object".
      # Read through the GATES each side really runs behind, not off the board
      # twice: the parent's comes out of {CLI::ToolGuard.stack}, the child's
      # out of the builder its seam carries. Two paths, one object.
      it "hands a child the very sensitivity policy the parent's gate consults" do
        parent_policy = parent_layers.last.instance_variable_get(:@sensitivity)

        expect(parent_policy).to be(sensitivity)
        expect(child_layers.last.instance_variable_get(:@sensitivity).policy).to be(parent_policy)
      end

      # The tool guard, the fourth thing a child inherits over the board: the
      # SAME stack the parent's tool phase runs, built over the SAME board, so
      # a child's read releases into the run's one ledger and parks on its one
      # queue. Asserted by identity for {Lain::CLI::ToolGuard}'s own reason.
      describe "the tool guard a child runs behind" do
        def child_guards = child_layers

        it "judges a child's writes by the board's one test layout run" do
          expect(child_guards.grep(Lain::Middleware::GuardTestLayout).first.run).to be(switchboard.test_layout)
        end

        it "is the parent's tool-phase stack, guard for guard" do
          expect(child_guards.map(&:class)).to eq(Lain::CLI::ToolGuard.stack(chronicle, switchboard).to_a.map(&:class))
        end

        it "releases into the board's own ledger and parks on the board's own queue" do
          read = child_guards.grep(Lain::Middleware::RedactSecretReads).first

          expect(read.ledger).to be(switchboard.ledger)
          expect(read.queue).to be(switchboard.approvals)
        end

        it "withholds a listing through the board's own filter" do
          expect(child_guards.grep(Lain::Middleware::WithholdSecretPaths).first.filter).to be(sensitivity.filter)
        end
      end

      # And that a child's gate really reaches that policy, not a Null it was
      # quietly built with. The parent's own gate is driven beside it, over the
      # same effect, so the claim is a comparison rather than two separate
      # readings. The GATING axis is read off the last layer: `.env` is gated
      # rather than denied. Under DenyAll a gated call is refused and an ungated
      # one passes on, which is the question asked.
      it "gates a child's read of .env exactly as the parent's own gate does" do
        switchboard.policy_switch.switch(Lain::Middleware::Gate::DenyAll.new, surface: "spec")
        child_gate = child_layers.last
        parent_gate = parent_layers.last
        read_file = Lain::Tools::ReadFile.new

        expect([refuses?(child_gate, reads(".env"), read_file), refuses?(parent_gate, reads(".env"), read_file)])
          .to eq([true, true])
        expect([refuses?(child_gate, reads("README.md"), read_file),
                refuses?(parent_gate, reads("README.md"), read_file)]).to eq([false, false])
      end

      # The sentence a refused call is REPORTED as travels the same thunk, for
      # the same privilege-inversion reason one axis over: a child gated by its
      # parent's policy but told its parent's OLD words is a child that reads
      # "approval denied" -- a human's no, which invites a retry -- in a session
      # started with --non-interactive, where nobody can ever answer. It would
      # retry for the life of the run.
      describe "what a child is told when its gate refuses" do
        # The sentence a child's OWN stack reports, through the real runner over
        # the board's own toolset -- the gate reads the tier off the tool that
        # resolves, and an empty set would resolve `bash` to nothing and never
        # gate it. DenyAll, and a recording interpreter, mean it never runs.
        def child_refusal(board)
          board.policy_switch.switch(Lain::Middleware::Gate::DenyAll.new, surface: "spec")
          never = Lain::Effect::Handler::Mock.new { |_effect, _context| raise "a refused call reached the interpreter" }
          dispatch_call("bash", { "command" => "ls" }, toolset: board.toolset, handler: never,
                                                       layers: child_seam(board).tool_middleware
                                                                                .call(Lain::WorkerEnv.default).to_a,
                                                       context: Lain::Session.new).content
        end

        def child_seam(board)
          build = build_with(options, switchboard: -> { board })
          build.build(recorder, ask_human:)
          build.role_spawn.seam
        end

        let(:headless) do
          Lain::CLI::Switchboard.new(journal: Lain::Journal.new(io: StringIO.new), model: "test-model",
                                     attended: false, sensitivity:,
                                     toolset: Lain::Toolset.new(ToolRegistry.names.map { |n| ToolRegistry.build(n) }))
        end

        it "reads its parent's unattended words, not a human's no" do
          told = child_refusal(headless)

          expect(told).to include("no approval is possible", "--non-interactive")
          expect(told).not_to include("approval denied")
        end

        it "is told, as its parent is, that retrying cannot help" do
          expect(child_refusal(headless)).to include("retrying will fail the same way")
        end

        # The byte-identity that must not move: an attended run's child keeps
        # the sentence this handler has produced since before the flag existed.
        it "keeps the generic sentence for an attended session" do
          expect(child_refusal(switchboard)).to eq(%(approval denied for tool "bash"))
        end
      end

      # Asserted through behaviour rather than by identity alone: what matters
      # is that the answer comes from the board's ONE policy switch -- so
      # flipping that switch must change the answer a child's gate gives.
      it "answers a child's gated call through the board's own policy switch" do
        gate = child_layers.last
        bash = Lain::Tools::Bash.new
        effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: {})

        switchboard.policy_switch.switch(Lain::Middleware::Gate::ApproveAll.new, surface: "spec")
        expect(refuses?(gate, effect, bash)).to be(false)

        switchboard.policy_switch.switch(Lain::Middleware::Gate::DenyAll.new, surface: "spec")
        expect(refuses?(gate, effect, bash)).to be(true)
      end

      # End to end, through the assembly the exe actually runs: a real
      # Switchboard, this build's real seam, the real role-spawn seam, a real
      # `:dev` Subagent, and the schema its child was really rendered. `:dev`
      # holds `bash` in the catalog (`role/catalog.rb:22`) and the capability
      # floor really ships one, so the tool is genuinely there to render.
      context "when a dev child is spawned over a scripted provider" do
        let(:provider) { Lain::Provider::Mock.new(responses: [text_response("done")]) }
        # A real handle, where the outer `let` only ever has its identity
        # asserted: this context is the one that actually CALLS the thunk.
        let(:parent) { -> { Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store) } }

        def spawn_dev
          toolset_build.build(recorder, ask_human:)
          toolset_build.role_spawn.call(:dev, :fresh, "go")
          provider.last_request.tools.map { |tool| tool["name"] }
        end

        it "renders bash to a dev child while the session is in ask" do
          expect(spawn_dev).to include("bash")
        end

        # A mode never changes what a child may hold: the gate a child is built
        # behind is what a flip moves.
        it "renders the same tools to a dev child spawned after /mode bypass" do
          before = spawn_dev
          switchboard.mode_switch.switch(Lain::Mode.new(approval: :bypass), surface: "spec")

          expect(spawn_dev).to eq(before)
        end

        # The capability this seam grants, end to end through the
        # assembly the exe runs. `:dev`'s `only`-set never names ask_human
        # (`role/catalog.rb:22`) and neither does the capability floor a child
        # attenuates from, so the tool can only be there because the SPAWN
        # granted it -- one asker per child, over the child's own handle.
        it "renders ask_human to a dev child, though neither the floor nor the role names it" do
          expect(Lain::CLI::Wiring::BaseTools.build(recorder).map(&:name)).not_to include("ask_human")
          expect(spawn_dev).to include("ask_human")
        end
      end

      # The chat's own research child through the assembly the exe runs: a real
      # board in ask, the real queue, the real kept lease, and the real tools.
      describe "the chat's research subagent working in its lease" do
        let(:store) { Lain::Dag::Factory.store }
        let(:parent) { -> { Lain::Dag::Factory.timeline(store:) } }
        let(:kept) { [] }
        let(:project_root) { File.realpath(Dir.mktmpdir("research-project")) }
        let(:project) { Lain::Project.new(root: project_root, cwd: project_root, kind: :project, detected_by: :flag) }
        let(:switchboard) do
          Lain::CLI::Wiring::BoardBuild.for(
            human: Lain::CLI::Human.new(kind: :terminal),
            chronicle:, options: {}, judge: Lain::CLI::Switchboard::DEFERRING, model: "test-model", project:,
            paths:, toolset: Lain::Toolset.new(ToolRegistry.names.map { |name| ToolRegistry.build(name) })
          ).bind_snapshots(Lain::Agent::SnapshotSlot.new(root: project_root))
        end
        let(:state) { File.realpath(Dir.mktmpdir("research-state")) }
        let(:paths) do
          Lain::Paths.new(env: { "HOME" => File.join(File.realpath(Dir.mktmpdir("research-home")), "h"),
                                 "XDG_STATE_HOME" => state })
        end
        let(:outside_dir) { Dir.mktmpdir("research-outside") }
        let(:outside) { File.join(outside_dir, "elsewhere.rs") }
        let(:calls) { [] }
        let(:provider) { Lain::Provider::Mock.new(responses: [tool_response(*calls), text_response("done")]) }

        after { FileUtils.rm_rf([state, project_root, outside_dir]) }

        def run_call(name, input)
          calls << ["c#{calls.size + 1}", name, input]
          build = build_with(options, switchboard: -> { switchboard }, root: project_root, paths:)
          before = leases
          result = yield(build.build(recorder, ask_human:).fetch("subagent"))
          kept.concat(leases - before)
          result
        end

        def leases = Dir.glob(File.join(Lain::Tools::Subagent::Kept.home(paths, project_root), "scratch", "*"))

        def dispatch(subagent)
          subagent.call({ "prompt" => "go", "role" => "researcher" }, Lain::Tool::Invocation.new(context: Lain::Session::Null.instance))
        end

        # Parks forever when no human answers, so the run is stopped once the
        # queue has been looked at.
        def parked_after(subagent)
          Sync do |task|
            run = task.async { dispatch(subagent) }
            begin
              settle_for(task, 0.5)
              switchboard.approvals.map { |pending| [pending.requester, pending.input] }
            ensure
              run.stop
            end
          end
        end

        it "runs a version probe in its lease with no pending parked", :seam do
          parked = run_call("bash", { "command" => "rustc --version" }) do |subagent|
            Sync { dispatch(subagent) }
            switchboard.approvals.map { |pending| [pending.requester, pending.input] }
          end

          expect(parked).to be_empty
          expect(Lain::Canonical.dump(provider.last_request.messages)).to match(/rustc \d/)
        end

        it "still asks for a read that leaves its lease" do
          parked = run_call("bash", { "command" => "cat ../outside" }) { |subagent| parked_after(subagent) }

          expect(parked.map(&:first)).to eq(["researcher"])
        end

        it "parks a curl for the human, with researcher as requester" do
          parked = run_call("bash", { "command" => "curl -s http://127.0.0.1:11434/api/tags" }) do |subagent|
            parked_after(subagent)
          end

          expect(parked.map(&:first)).to eq(["researcher"])
        end

        it "lands a file written relative to its cwd in the lease" do
          run_call("write_file", { "path" => "main.rs", "content" => "fn main() {}\n" }) { |s| Sync { dispatch(s) } }

          expect(kept.map { |dir| File.exist?(File.join(dir, "main.rs")) }).to eq([true])
        end

        it "refuses a write outside its lease" do
          run_call("write_file", { "path" => outside, "content" => "x" }) { |s| Sync { dispatch(s) } }
          result = Lain::Canonical.dump(provider.last_request.messages)

          expect(result).to match(/refused.*outside|outside.*refused/m)
          expect(File.exist?(outside)).to be(false)
        end

        def researcher_leg(provider, ceiling, stops: [])
          config = Lain::Config.new(epics: Lain::Config::Epics.new(home: :xdg),
                                    budget: Lain::Budget::Table.new(rows: { "researcher" => ceiling }))
          build_with(options, switchboard: -> { switchboard }, root: project_root, paths:, config:, provider:)
            .build(recorder, ask_human:, stops:).fetch("subagent")
        end

        def researcher_call(tool, input)
          Sync { tool.call(input, Lain::Tool::Invocation.new(context: Lain::Session::Null.instance)) }
        end

        def written(*names)
          names.map { |name| tool_response([name, "write_file", { "path" => name, "content" => "x\n" }]) }
        end

        it "resumes a restored spike researcher in the subdirectory it stopped in", :seam do
          sub = File.join(project_root, "sub").tap { FileUtils.mkdir_p(_1) }
          File.write(File.join(sub, "keep.txt"), "k\n")
          SeedRepo.git(project_root, "init", "-q", "-b", "main")
          SeedRepo.git(project_root, "add", "-A")
          SeedRepo.git(project_root, "-c", "user.name=p", "-c", "user.email=p@p", "commit", "-qm", "seed")
          responses = [*written("notes.md", "more.md", "third.md"), text_response("never")]
          stopping = researcher_leg(Lain::Provider::Mock.new(responses:), 2)
          expect { researcher_call(stopping, { "prompt" => "go", "role" => "researcher", "extends" => sub }) }
            .to raise_error(Lain::Budget::Exceeded)
          lines = journal.events.grep(Lain::Telemetry::ChildStopped).map { |stop| JSON.generate(stop.to_journal) }
          stops = Lain::Tools::Subagent::Stops.from_journal(lines)
          chat = Lain::EventLog::ChainWriter.correlation_of(parent.call)

          provider = Lain::Provider::Mock.new(responses: [*written("after.md"), text_response("done")])
          resumed = researcher_leg(provider, 5, stops: Lain::CLI::Resume::StoppedChildren.new(stops, chat:).resumable)
          result = researcher_call(resumed, { "resume" => "researcher", "role" => "researcher", "iterations" => 3 })

          worktree = stops.first.lease_path
          expect(Dir.glob("#{worktree}/**/after.md")).to eq([File.join(worktree, "sub", "after.md")])
          expect(File.exist?(File.join(worktree, "sub", "notes.md"))).to be(true)
          expect(Lain::Canonical.dump(provider.requests.first.then { [_1.system, _1.messages] }))
            .to include("Your working directory is #{File.join(worktree, "sub")}, where you worked")
          leases = journal.events.grep(Lain::Telemetry::IsolationLease).last(2)
          expect(leases.map { |lease| [lease.kind, lease.backend] })
            .to eq([[:acquired, "Lain::Isolation::Spike"], [:kept, "Lain::Isolation::Spike"]])
          expect(result.text).not_to include("files written:")
        end
      end

      # The chat offers a reviewer beside the researcher: read-only, no lease,
      # so it sees the working tree and the session's read roots.
      describe "the chat's reviewer child" do
        let(:store) { Lain::Dag::Factory.store }
        let(:parent) { -> { Lain::Dag::Factory.timeline(store:) } }
        let(:project_root) { File.realpath(Dir.mktmpdir("review-project")) }
        let(:project) { Lain::Project.new(root: project_root, cwd: project_root, kind: :project, detected_by: :flag) }
        let(:switchboard) do
          Lain::CLI::Wiring::BoardBuild.for(
            human: Lain::CLI::Human.new(kind: :terminal),
            chronicle:, options: {}, judge: Lain::CLI::Switchboard::DEFERRING, model: "test-model", project:,
            paths:, toolset: Lain::Toolset.new(ToolRegistry.names.map { |name| ToolRegistry.build(name) })
          ).bind_snapshots(Lain::Agent::SnapshotSlot.new(root: project_root))
        end
        let(:state) { File.realpath(Dir.mktmpdir("review-state")) }
        let(:paths) do
          Lain::Paths.new(env: { "HOME" => File.join(File.realpath(Dir.mktmpdir("review-home")), "h"),
                                 "XDG_STATE_HOME" => state })
        end
        let(:epic_home) do
          Lain::Epic::Home.container(config: Lain::Config.load(root: project_root, paths: Lain::Paths.new), paths:,
                                     root: project_root)
        end
        let(:issue_file) { File.join(epic_home, "demo", "issues", "a.md") }
        let(:provider) do
          Lain::Provider::Mock.new(responses: [tool_response(["c1", "read_file", { "path" => issue_file }]),
                                               text_response("reviewed")])
        end
        let(:chat_subagent) do
          build_with(options, switchboard: -> { switchboard }, root: project_root, paths:)
            .build(recorder, ask_human:).fetch("subagent")
        end

        before do
          FileUtils.mkdir_p(File.dirname(issue_file))
          File.write(issue_file, "REVIEW-ME-MARKER\n")
        end

        after { FileUtils.rm_rf([state, project_root]) }

        def spawn_reviewer
          Sync do
            chat_subagent.call({ "prompt" => "review it", "role" => "reviewer_code" },
                               Lain::Tool::Invocation.new(context: Lain::Session::Null.instance))
          end
        end

        it "offers the researcher and the reviewer under the one subagent name" do
          expect(chat_subagent.name).to eq("subagent")
          expect(chat_subagent.roles).to eq(%w[researcher reviewer_code])
        end

        it "gives the reviewer only the four read tools and git_show" do
          spawn_reviewer

          # ask_human is the question channel every attended child is given, not a capability of the role
          expect(provider.requests.first.tools.map { |tool| tool.fetch("name") } - %w[ask_human])
            .to match_array(%w[read_file list_files glob grep git_show])
        end

        it "reads a file in the epic home with no approval asked" do
          spawn_reviewer

          expect(switchboard.approvals.to_a).to be_empty
          expect(Lain::Canonical.dump(provider.last_request.messages)).to include("REVIEW-ME-MARKER")
        end

        it "runs the reviewer on the model the roles table names, and the researcher on its own", :seam do
          write_config(project_root, "roles reviewer_code: { model: \"qwen3:32b\" }, " \
                                     "researcher: { model: \"glm-5.3\" }\n", paths:)

          spawn_reviewer
          Sync do
            chat_subagent.call({ "prompt" => "look", "role" => "researcher" },
                               Lain::Tool::Invocation.new(context: Lain::Session::Null.instance))
          end

          expect(provider.requests.map(&:model)).to eq(%w[qwen3:32b qwen3:32b glm-5.3])
        end

        it "runs a role spawned by name on the model the roles table names for it", :seam do
          write_config(project_root, "roles reviewer_code: { model: \"qwen3:32b\" }\n", paths:)
          wired = build_with(options, switchboard: -> { switchboard }, root: project_root, paths:)
          wired.build(recorder, ask_human:)

          Sync { wired.role_spawn.call(:reviewer_code, :fresh, "look") }

          expect(provider.requests.map(&:model)).to include("qwen3:32b")
        end

        it "describes the reviewer in the chat's own words" do
          expect(chat_subagent.description).to include("research").and include("review")
        end
      end

      # The route `/meta` takes: a role spawned :inherit through the run's own
      # role-spawn seam, over the run's own Backend, from a chat whose session
      # holds a handoff cut on the parent's chain.
      context "when the chat session holds a cut and an :inherit child is spawned" do
        let(:provider) { Lain::Provider::Mock.new(responses: [text_response("done"), text_response("done")]) }
        let(:chain) do
          Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                            .commit(role: :user, content: [{ "type" => "text", "text" => "REPLACED-TURN" }])
                            .commit(role: :assistant, content: [{ "type" => "text", "text" => "ok" }])
        end
        let(:parent) { -> { chain } }
        let(:session) { Lain::Session.new }

        def held
          Lain::Telemetry::CompactionCut.new(
            digest: chain.head_digest, head: chain.head_digest, strategy: Lain::Telemetry::Compaction::EAGER_CONTROL_ARM,
            kind: "handoff", parent: nil, supersedes: [], plan_step_completions: 0,
            collapses: [{ "span" => [chain.to_a.first.digest, chain.head_digest],
                          "content" => [{ "type" => "text", "text" => "STATE-DOCUMENT" }] }]
          )
        end

        def spawned_text(build)
          build.build(recorder, ask_human:)
          build.role_spawn.call(:researcher, :inherit, "go")
          Lain::Canonical.dump(provider.last_request.messages)
        end

        it "renders the cut's document in place of the turns it replaced" do
          session.record_compaction_cut(held)

          text = spawned_text(build_with(options, session:))

          expect(text).to include("STATE-DOCUMENT", "go")
          expect(text).not_to include("REPLACED-TURN")
        end

        # Under --compact-strategy elide, the run's arm is "elide".
        def eliding(session)
          flags = { provider: "ollama", model: nil, max_tokens: 64, compact_strategy: "elide" }
          backend = Lain::CLI::Backend.new(flags, root: Dir.pwd)
          described_class.new(backend:, provider:, chronicle:, options:, supervisor:, parent:, journal:, library:,
                              epic:, root:, switchboard: -> { SpecNulls::NoSwitchboard },
                              askers: SpecNulls::UnwiredAskers.build, session:, **SpecNulls.unloaded_project,
                              human: Lain::CLI::Human.new(kind: :terminal))
        end

        it "holds a cut written under the run's named arm, and not one written under the control arm" do
          session.record_compaction_cut(held.with(strategy: "elide"))
          control = Lain::Session.new.record_compaction_cut(held)

          expect(spawned_text(eliding(session))).to include("STATE-DOCUMENT")
          expect(spawned_text(eliding(control))).to include("REPLACED-TURN")
        end

        it "renders the raw chain when the build is handed no session" do
          session.record_compaction_cut(held)

          expect(spawned_text(build_with(options))).to include("REPLACED-TURN")
        end
      end
    end

    # Who a child asks the human THROUGH. The run has ONE
    # {Wiring::Askers} -- one queue the human drains, one directory an answer
    # is routed back through -- and it reaches a child on the spawn seam, for
    # `provider:`'s exact reason: a second one built down there would be a
    # second answer to "who is holding this question".
    describe "the ask-the-human seam a child inherits" do
      let(:askers) do
        Lain::CLI::Wiring::Askers.new(human: Lain::CLI::Human.new(kind: :terminal),
                                      observer: Lain::EventLog::ChainWriter::Null.new)
      end

      it "hands the spawn seam the run's own askers, never a second one" do
        build = build_with(options, askers:)
        build.build(recorder, ask_human:)

        expect(build.role_spawn.seam.askers).to be(askers)
        expect(build.role_spawn.seam.askers).to be(build.build(recorder, ask_human:).fetch("subagent").seam.askers)
      end

      # A child built the way the exe builds one holds the RUN's askers, wired
      # to the queue a human really drains -- not a stand-in that answers the
      # duck. `enrol` is asserted rather than the class, because what a child
      # needs from this object is an asker it can actually be answered through.
      it "gives a child an asker over the run's own live queue" do
        build = build_with(options, askers:)
        build.build(recorder, ask_human:)

        seam_askers = build.role_spawn.seam.askers
        expect(seam_askers).to be(askers)
        Sync do
          asked = seam_askers.enrol(CoreGraph.timeline, agent: "researcher").asker.ask("which db?")
          expect(seam_askers.questions.dequeue(timeout: 0).digest).to eq(asked.digest)
        end
      end

      # The keyword is REQUIRED: there is no longer a stand-in behind it, so a
      # build assembled without one refuses at construction instead of handing
      # every child a queue nobody drains. Named for both halves, because
      # `switchboard:` went the same way for the same reason.
      it "refuses to build at all when it is handed no askers and no board" do
        shared = { backend:, provider:, chronicle:, options:, supervisor:, parent:, journal:, library:, epic:, root: }

        expect { described_class.new(**shared) }.to raise_error(ArgumentError, /askers/)
        expect { described_class.new(**shared, askers:) }.to raise_error(ArgumentError, /switchboard/)
      end

      # The one child path that ships today, driven end to end: the chat's own
      # `subagent` really asking a question, over the run's real Askers. Its
      # TOOL is named "subagent" because that is what the model calls; what it
      # IS is a researcher, and that is what the arrival must say. Naming the
      # tool would have changed the rendered schema bytes,
      # so the two names are separate keywords -- and this is what says they
      # are wired to the right ends.
      context "when the chat's own subagent asks the human" do
        let(:arrivals) { [] }
        let(:store) { Lain::Dag::Factory.store }
        let(:parent) { -> { Lain::Dag::Factory.timeline(store:) } }
        let(:provider) do
          Lain::Provider::Mock.new(responses: [tool_response(["c1", "ask_human", { "question" => "which db?" }]),
                                               text_response("done")])
        end

        def dispatch(subagent)
          subagent.call({ "prompt" => "go", "role" => "researcher" }, Lain::Tool::Invocation.new(context: Lain::Session::Null.instance))
        end

        def arrival(task, timeout: 3)
          pumped_until(task, timeout:, reason: "a question reaching the human's queue") do
            !askers.questions.empty?
          end
          askers.questions.dequeue.tap { |item| arrivals << item }
        end

        # The `ensure` is what lets this example FAIL rather than wedge: an
        # unannounced child never returns from its dispatch, and a raise out
        # of a Sync with a task parked on `Promise#await` never comes back --
        # a hang the runner reports as a pass.
        def spawned_asking(subagent)
          Sync do |task|
            run = task.async { dispatch(subagent) }
            begin
              askers.directory.reply("postgres", arrival(task).digest)
              run.wait
            ensure
              run.stop
            end
          end
        end

        it "tells the human the ROLE is asking, not the model-facing tool name" do
          build = build_with(options, askers:)

          spawned_asking(build.build(recorder, ask_human:).fetch("subagent"))

          expect(arrivals.map { |item| [item.from, item.question.to_s] }).to eq([["researcher", "which db?"]])
        end
      end

      describe "the chat's research subagent" do
        let(:store) { Lain::Dag::Factory.store }
        let(:parent) { -> { Lain::Dag::Factory.timeline(store:) } }
        let(:provider) { Lain::Provider::Mock.new(responses: [text_response("found it")]) }
        let(:subagent) { toolset_build.build(recorder, ask_human:).fetch("subagent") }

        it "lists every tool its role may use in its description" do
          tools = Lain::Role::Catalog.fetch(:researcher).spawn_policy.only

          expect(tools.reject { |name| subagent.description.include?(name) }).to be_empty
        end

        it "renders the same description twice" do
          expect(subagent.description).to eq(subagent.description)
        end

        it "tells its child the toolchain the project's files declare" do
          Dir.mktmpdir do |dir|
            File.write(File.join(dir, ".ruby-version"), "4.0.10\n")
            kept = File.join(Lain::Paths.new.state_home, "research", "*", "scratch", "research-*")
            before = Dir.glob(kept)
            tool = build_with(options, root: dir).build(recorder, ask_human:).fetch("subagent")
            tool.call({ "prompt" => "go", "role" => "researcher" }, Lain::Tool::Invocation.new(context: Lain::Session::Null.instance))
            FileUtils.rm_rf(Dir.glob(kept) - before)

            expect(provider.requests.first.system.last["text"]).to include("ruby 4.0.10")
            expect(provider.requests.first.system.first["text"]).not_to include("4.0.10")
          end
        end

        it "frames its child with the researcher persona, working in its own kept scratch directory" do
          kept = File.join(Lain::Paths.new.state_home, "research", "*", "scratch", "research-*")
          before = Dir.glob(kept)
          subagent.call({ "prompt" => "go", "role" => "researcher" }, Lain::Tool::Invocation.new(context: Lain::Session::Null.instance))
          made = Dir.glob(kept) - before
          FileUtils.rm_rf(made)

          tail = provider.requests.first.system.last["text"]
          expect(tail).to start_with(library.slots.render_role(:researcher).chomp)
          expect(tail).to end_with("Working directory: #{Lain::Prompt::Environment.tilde(made.first, Dir.home)}")
        end
      end
    end

    # A build handed no board at all -- the direct-construction seam the rest
    # of this file drives. It must behave exactly as every spawn did before
    # children were gated, or this card's default would be a live behaviour
    # change nobody asked for.
    it "leaves a boardless build's children ungated" do
      toolset_build.build(recorder, ask_human:)
      seam = toolset_build.role_spawn.seam
      layers = seam.tool_middleware.call(Lain::WorkerEnv.default).to_a
      bash = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: {})

      passed = layers.last.call({ effect: bash, tool: Lain::Tools::Bash.new, context: nil }) do |env|
        env.merge(result: Lain::Tool::Result.ok("passed on"))
      end
      expect(passed.fetch(:result)).to eq(Lain::Tool::Result.ok("passed on"))
      expect(layers.last.instance_variable_get(:@sensitivity).policy).to be(Lain::Sensitivity::Policy::Null.instance)
      expect(layers.grep(Lain::Middleware::RedactSecretReads).first.queue)
        .to be(Lain::Middleware::RedactSecretReads::Unqueued.instance)
    end

    # The live thunk reads nil until {Wiring#build_agent} has run. That must
    # raise rather than fall back to an ungated board: a fallback would
    # silently ungate a real session if the assembly order ever changed.
    #
    # A `|| SpecNulls::NoSwitchboard` fallback in the tool stack would build the
    # child's gate over that board's approve-all policy and Null path policy --
    # silently ungating every child in the run.
    it "refuses loudly, rather than ungating, if a spawn beats the board into existence" do
      build = build_with(options, switchboard: -> {})
      build.build(recorder, ask_human:)
      seam = build.role_spawn.seam

      expect { seam.tool_middleware.call(Lain::WorkerEnv.default) }.to raise_error(NoMethodError, /guard_inputs/)
    end

    # The pair arrives as one keyword and it is required: a forgotten library
    # must be a loud ArgumentError, not a quiet second read of the tree.
    it "refuses to construct without the library" do
      expect do
        described_class.new(backend:, provider: backend.provider(spool: chronicle.spool), chronicle:, options:,
                            supervisor:, parent: -> { CoreGraph.timeline }, journal:, epic:,
                            **SpecNulls.unloaded_project)
      end.to raise_error(ArgumentError, /library/)
    end
  end

  describe "the sandbox the bash tool's exec is built into" do
    let(:fence) { "/srv/lain-fence" }
    let(:bare_box) { ->(_argv) { ["", false] } }
    let(:full_box) { ->(argv) { [argv.include?("--status") ? '{"abi":3,"reap":true}' : "", true] } }
    let(:runner) { full_box }
    let(:probe) do
      Lain::Confine::Probe.new(fence:, journal:, runner:, ptrace_scope: -> { "0" })
    end
    let(:reader) { Lain::CLI::Arms::OFF.with(confine: :reader) }

    def bash_exec(toolset) = toolset.fetch("bash").instance_variable_get(:@exec)

    # The profiles the sandbox chose from, under the wrapper that primes the round's snapshot.
    def wrapped_profiles(exec) = exec.instance_variable_get(:@profiles).__getobj__

    def degraded = journal.events.grep(Lain::Telemetry::CapabilityDegraded)

    def built(arms, **over)
      build_with(options, arms:, probe:, fence:, **over).build(recorder, ask_human:)
    end

    def opened(arms, **over)
      build = build_with(options, arms:, probe:, fence:, **over)
      build.build(recorder, ask_human:).tap { build.record_opened }
    end

    it "gives web_fetch no admission on the ladder arm" do
      allow(Lain::Tools::WebFetch).to receive(:new).and_call_original
      built(reader)

      expect(Lain::Tools::WebFetch).to have_received(:new).with(hash_including(admission: nil))
    end

    it "wraps Exec::Local in the sandbox when the probe offers every layer" do
      exec = bash_exec(built(reader))

      expect(exec).to be_a(Lain::Exec::Sandboxed)
      expect(exec.instance_variable_get(:@inner)).to be_a(Lain::Exec::Local)
      expect(exec.instance_variable_get(:@launcher)).to be_a(Lain::Confine::Bwrap)
      expect(degraded).to be_empty
    end

    it "tells the board's approval queue when a contained call a human approved fails, so its retry parks a grant" do
      queue = Lain::Approval::Parked::Queue.new(journal:, containment: Lain::Confine::Sandbox::Containment::ABLE)
      board = Struct.new(:approvals).new(queue)
      exec = bash_exec(built(reader, switchboard: -> { board }))
      input = { "command" => "git push" }
      queue.ran_contained("tu_9", requester: Lain::Approval::Parked::Queue.identity_for.name, tool: "bash", input:,
                                  cwd: Dir.pwd)
      ruling = Lain::Approval::Escalation::Ruling.allow(rung: "surfaces", because: "x", authority: :human,
                                                        contained: true)
      request = Lain::Confine::Request.new(ruling:, executables: [], cwd: Dir.pwd, root: Dir.pwd, tool_use_id: "tu_9")

      exec.instance_variable_get(:@ran).call(request, Lain::Exec::Capture.new(exit_status: 1, stdout: "", stderr: ""))

      expect(queue.contained_failed?(requester: Lain::Approval::Parked::Queue.identity_for.name, tool: "bash", input:,
                                     cwd: Dir.pwd)).to be(true)
    end

    # Defaulted, a caller that forgot it would read the flags a second time and
    # could hand a phone's run a sandbox that runs unconfined calls.
    it "refuses to build without the Human the launch read" do
      expect do
        described_class.new(backend:, provider:, chronicle:, options:, supervisor:, parent:, journal:, library:,
                            epic:, root:, switchboard: -> { SpecNulls::NoSwitchboard },
                            askers: SpecNulls::UnwiredAskers.build, **SpecNulls.unloaded_project)
      end.to raise_error(ArgumentError, /human/)
    end

    describe "a call a human approved, which runs traced" do
      def profile_for(human)
        ruling = Lain::Approval::Escalation::Ruling.allow(rung: "ask", because: "approved", authority: :human)
        request = Lain::Confine::Request.new(ruling:, executables: [], cwd: nil, root: nil, tool_use_id: "tu_1")
        bash_exec(built(reader, human:)).instance_variable_get(:@profiles).for(request)
      end

      # User ruling 2026-11-17: a phone approval runs traced, as a terminal approval does.
      it "runs traced when the phone approved it, as at the terminal" do
        expect(profile_for(Lain::CLI::Human.new(kind: :remote))).to eq(Lain::Confine::Profile::TRACED)
      end

      it "is refused when the phone answers and no human approved it" do
        ruling = Lain::Approval::Escalation::Ruling.allow(rung: "rules", because: "remembered")
        request = Lain::Confine::Request.new(ruling:, executables: [], cwd: nil, root: nil, tool_use_id: "tu_1")
        remote = Lain::CLI::Human.new(kind: :remote)
        profiles = bash_exec(built(reader, human: remote)).instance_variable_get(:@profiles)

        expect { profiles.for(request) }.to raise_error(Lain::Confine::Sandbox::Unconfined)
      end

      it "runs traced when the human answers at the terminal" do
        expect(profile_for(Lain::CLI::Human.new(kind: :terminal))).to eq(Lain::Confine::Profile::TRACED)
      end
    end

    it "hands the launcher the fence the probe tried, and the programs the probe found on PATH" do
      launcher = bash_exec(built(reader)).instance_variable_get(:@launcher)
      on_path = ->(name) { ENV.fetch("PATH").split(":").map { File.join(_1, name) }.find { File.executable?(_1) } }

      expect(launcher.instance_variable_get(:@fence)).to eq(fence)
      expect(launcher.instance_variable_get(:@bwrap)).to eq(on_path.call("bwrap"))
      expect(launcher.instance_variable_get(:@strace)).to eq(on_path.call("strace"))
    end

    it "reads the mask list through the board's sensitivity, and the profiles from the state's home" do
      board = switchboard
      profiles = wrapped_profiles(bash_exec(built(reader, switchboard: -> { board })))
      masks = profiles.instance_variable_get(:@masks)

      expect(masks.instance_variable_get(:@policy).call).to be(board.sensitivity)
      expect(masks.instance_variable_get(:@project).root).to eq(root)
      expect(profiles.instance_variable_get(:@home)).to eq(Lain::Paths.new.home)
    end

    it "hands the mask list the seam's journal, so a related directory it refuses is journaled" do
      masks = wrapped_profiles(bash_exec(built(reader))).instance_variable_get(:@masks)

      expect(masks.instance_variable_get(:@journal)).to be(journal)
    end

    it "hands the sandbox and its mask list the board's taint and known values, read through the board" do
      board = switchboard
      exec = bash_exec(built(reader, switchboard: -> { board }))
      masks = wrapped_profiles(exec).instance_variable_get(:@masks)
      scanning = exec.instance_variable_get(:@scanning)
      read = ->(holder, name) { holder.instance_variable_get(name).call }

      expect([read.call(scanning, :@taint), read.call(masks, :@taint)]).to all(be(board.sensitivity.taint))
      expect(read.call(scanning, :@secrets)).to be(board.secrets)
      expect(scanning.instance_variable_get(:@classifier)).to be(masks)
    end

    describe "the build tool grant its profiles were built with" do
      let(:git) do
        Lain::Shell::Executable.new(name: "git", resolved: "/usr/bin/git", realpath: "/usr/bin/git", chain: [],
                                    shadowed: [], anomalies: [], klass: :system, fresh: false, run_files: [],
                                    wrappers: [])
      end

      around do |example|
        Dir.mktmpdir("toolset-grant") do |dir|
          @checkout = File.realpath(dir)
          example.run
        end
      end

      def program_for(**over)
        ruling = Lain::Approval::Escalation::Ruling.allow(rung: "auto", because: "judged")
        request = Lain::Confine::Request.new(ruling:, executables: [git], argv: [%w[git fetch]], cwd: @checkout,
                                             root: @checkout, tool_use_id: "toolu_1")
        profiles = wrapped_profiles(bash_exec(built(reader, **over)))
        profiles.instance_variable_get(:@granting).build_grant_for(request)
      end

      it "grants a quiet lineage's fetch, reading the freshness it was given" do
        quiet = Lain::Shell::Executable::Fresh.new(start: Time.now + 3600, written: [],
                                                   stat: Lain::Shell::Executable::Stat.new)

        expect(program_for(fresh: quiet)).to eq("git")
      end

      it "grants nothing when it was given no freshness" do
        expect(program_for).to be_nil
      end
    end

    # The board does not exist while the toolset is built, and a classification started before it does
    # would hand the session's first bash call the NoMethodError. The Wiring primes once it does.
    it "starts no classification and asks nothing of the board while the toolset is built" do
      asked = Queue.new
      profiles = wrapped_profiles(bash_exec(built(reader, switchboard: -> { asked << :asked and nil })))
      sleep 0.3

      expect(asked).to be_empty
      expect(profiles.instance_variable_get(:@masks).instance_variable_get(:@priming)).to be_nil
    end

    it "primes the mask list it built when told to", :primes do
      build = build_with(options, arms: reader, probe:, fence:)
      masks = wrapped_profiles(bash_exec(build.build(recorder, ask_human:))).instance_variable_get(:@masks)

      build.record_opened

      expect(masks.instance_variable_get(:@priming)).to be_a(Thread)
    end

    it "runs Exec::Docker unwrapped and journals that bash runs in the container" do
      chosen = Lain::Exec::Docker.new(image: "img:1", project: "/srv/project")

      exec = bash_exec(opened(reader, exec: chosen))

      expect([exec.class, exec.__getobj__]).to eq([Lain::Exec::Priming, chosen])
      expect(degraded.map(&:to_h)).to contain_exactly(
        a_hash_including(capability: :container, provider: "docker")
      )
    end

    # A session file's first record is its header, which pins the toolset this builds.
    it "journals what the box lacks only once the record opens" do
      build = build_with(options, arms: reader, probe:, fence:,
                                  exec: Lain::Exec::Docker.new(image: "img:1", project: "/srv/project"))
      build.build(recorder, ask_human:)

      expect { build.record_opened }.to change { degraded.map(&:capability) }.from([]).to([:container])
    end

    context "when the box offers neither bwrap nor Landlock" do
      let(:runner) { bare_box }

      it "falls back to Exec::Local and journals both layers and the sandbox as degraded" do
        exec = bash_exec(opened(reader))

        expect([exec.class, exec.__getobj__.class]).to eq([Lain::Exec::Priming, Lain::Exec::Local])
        expect(degraded.map(&:capability)).to include(:bwrap, :landlock, :sandbox)
      end

      it "names the fence path it looked for" do
        built(reader)

        expect(degraded.find { _1.capability == :landlock }.provider).to include(fence)
      end
    end

    context "when bwrap works and Landlock does not" do
      let(:runner) { ->(argv) { argv.include?("--status") ? ["", false] : ["", true] } }

      it "falls back to Exec::Local and says the sandbox is unavailable" do
        exec = bash_exec(opened(reader))
        expect([exec.class, exec.__getobj__.class]).to eq([Lain::Exec::Priming, Lain::Exec::Local])
        expect(degraded.map(&:capability)).to contain_exactly(:landlock, :sandbox)
      end
    end

    context "when Landlock works and bwrap does not" do
      let(:runner) { ->(argv) { File.basename(argv.first) == "bwrap" ? ["", false] : full_box.call(argv) } }

      it "falls back to Exec::Local and says the sandbox is unavailable" do
        exec = bash_exec(opened(reader))
        expect([exec.class, exec.__getobj__.class]).to eq([Lain::Exec::Priming, Lain::Exec::Local])
        expect(degraded.map(&:capability)).to contain_exactly(:bwrap, :sandbox)
      end
    end

    # The profile the sandbox journals for one judge-approved call, read off its own record.
    def judged_profile(exec, journal)
      Dir.mktmpdir("judged-profile") do |dir|
        root = File.realpath(dir)
        ruling = Lain::Approval::Escalation::Ruling.allow(rung: Lain::Approval::Judged::NAME, because: "spec")
        request = Lain::Confine::Request.new(ruling:, executables: [], cwd: root, root:, tool_use_id: "tu_judged")
        exec.call(command: Lain::Shell::Term.of(%w[true]), cwd: root, env: {}, timeout: 10, confinement: request)
      end
      journal.events.grep(Lain::Telemetry::Exec).select { _1.tool_use_id == "tu_judged" }.last.plan["profile"].to_sym
    end

    it "runs a judge-approved call in the workspace profile under --confine workspace, and traced under reader",
       :seam do
      expect(judged_profile(bash_exec(built(Lain::CLI::Arms::OFF.with(confine: :workspace))),
                            journal)).to eq(:workspace)
      expect(judged_profile(bash_exec(built(reader)), journal)).to eq(:traced)
    end

    describe "whether the workspace profile's masks guard a judge-approved call" do
      let(:workspace) { Lain::CLI::Arms::OFF.with(confine: :workspace) }

      def masks_workspace?(arms, **over)
        build_with(options, arms:, probe:, fence:, **over).tap { _1.build(recorder, ask_human:) }
                                                          .board_inputs.fetch(:masks).on?
      end

      it "says they do when the sandbox wraps the local exec under --confine workspace" do
        expect(masks_workspace?(workspace)).to be(true)
      end

      it "says they do not when bash runs in a container, which the sandbox never wraps" do
        expect(masks_workspace?(workspace, exec: Lain::Exec::Docker.new(image: "img:1", project: "/srv/project")))
          .to be(false)
      end

      context "when the box cannot build the sandbox" do
        let(:runner) { bare_box }

        it "says they do not, since bash runs unconfined" do
          expect(masks_workspace?(workspace)).to be(false)
        end
      end

      it "says they do not under --confine reader, whose judge-approved calls run traced" do
        expect(masks_workspace?(reader)).to be(false)
      end
    end

    describe "whether a human's plain approval of a secret-bearing call can run contained" do
      let(:workspace) { Lain::CLI::Arms::OFF.with(confine: :workspace) }
      let(:netted) { ->(argv) { [argv.include?("--status") ? '{"abi":3,"reap":true,"private_net":false}' : "", true] } }

      def containment(arms, **over)
        build_with(options, arms:, probe:, fence:, **over).tap { _1.build(recorder, ask_human:) }
                                                          .board_inputs.fetch(:containment)
      end

      context "when the box offers every layer and a private network" do
        let(:runner) { netted }

        it "says it can, under --confine workspace and under --confine reader" do
          expect([containment(workspace), containment(reader)].map(&:able?)).to eq([true, true])
        end

        it "says it cannot when bash runs in a container, which the sandbox never wraps" do
          expect(containment(workspace, exec: Lain::Exec::Docker.new(image: "img:1", project: "/srv/project")))
            .to have_attributes(confines?: true, able?: false)
        end
      end

      it "says it cannot, and why, when the box gives no private network" do
        expect(containment(workspace)).to have_attributes(confines?: true, able?: false)
      end

      context "when the box cannot build the sandbox" do
        let(:runner) { bare_box }

        it "says it cannot" do
          expect(containment(workspace)).to have_attributes(confines?: true, able?: false)
        end
      end

      it "says confinement is off under --confine off" do
        expect(containment(Lain::CLI::Arms::OFF).note).to end_with("because confinement is off")
      end

      it "says bash is not sandboxed under --confine classes" do
        expect(containment(Lain::CLI::Arms::OFF.with(confine: :classes)))
          .to have_attributes(confines?: false, note: end_with("because bash is not sandboxed"))
      end
    end

    describe "under --boundary sandbox" do
      let(:boundary) { Lain::CLI::Arms::DEFAULT.with(boundary: :sandbox) }
      let(:base) { File.realpath(Dir.mktmpdir("boundary", "/tmp")) }
      let(:home) { File.join(base, "home") }
      let(:root) { File.join(home, "dev", "app") }
      let(:paths) do
        Lain::Paths.new(env: { "HOME" => home, "XDG_STATE_HOME" => File.join(base, "s"),
                               "XDG_RUNTIME_DIR" => File.join(base, "run") })
      end
      let(:docker) { Lain::Exec::Docker.new(image: "img:1", project: "/srv/project") }
      let(:runner) do
        ->(argv) { [argv.include?("--status") ? '{"abi":3,"reap":true,"private_net":true}' : "", true] }
      end

      before do
        FileUtils.mkdir_p([root, File.join(home, ".ssh"), File.join(base, "s"), File.join(base, "run")])
        File.write(File.join(root, ".env"), "TOKEN=ghp_#{"a1" * 18}\n")
        File.write(File.join(home, ".ssh", "id_ed25519"), "key\n")
      end

      after { FileUtils.rm_rf(base) }

      def bwrapped
        SandboxGate.require!(:userns)
      end

      def unit_dirs = Dir.glob(File.join(base, "run", "lain", "sandbox", "*"))

      def opened_boundary(arms = boundary, **)
        build = build_with(options, arms:, probe:, fence:, root:, paths:, **)
        [build, bash_exec(build.build(recorder, ask_human:))].tap { build.record_opened }
      end

      it "asks the chat unit's own first contact of a host web_fetch reaches" do
        build = build_with(options, arms: boundary, probe:, fence:, root:, paths:)
        toolset = build.build(recorder, ask_human:)
        build.record_opened
        contact = build.instance_variable_get(:@unit).first_contact
        allow(contact).to receive(:call).and_call_original
        call = Lain::CallContext.new(call_id: "c", tool_use_id: "t", root:)

        result = Lain::CallContext.within(call) { toolset.fetch("web_fetch").call({ url: "https://unlisted.example/" }, nil) }

        expect(result).to be_error
        expect(contact).to have_received(:call).with("unlisted.example", call:)
        build.stop_boundary
      end

      it "gives web_fetch the chat unit's admission" do
        allow(Lain::Tools::WebFetch).to receive(:new).and_call_original
        build, = opened_boundary

        expect(Lain::Tools::WebFetch).to have_received(:new)
          .with(hash_including(admission: an_instance_of(Lain::Tools::WebFetch::Admission)))
        build.stop_boundary
      end

      it "answers the chat unit's grants alone, without building what the rest of the board's inputs hold" do
        build, = opened_boundary
        allow(Lain::Sandbox::Hidden).to receive(:new).and_call_original

        grants = build.sandbox_grants

        expect(Lain::Sandbox::Hidden).not_to have_received(:new)
        expect(grants).to be(build.board_inputs.fetch(:sandbox_grants))
        build.stop_boundary
      end

      it "runs a leased child's bash in the lease's own unit, with the chat's checkout absent" do
        bwrapped
        FileUtils.cp_r("#{SeedRepo.at("README" => "seed\n")}/.", root)
        worktrees = Lain::Isolation::Worktree.new(
          repo_root: root, root: File.join(paths.state_home, "worktrees"), paths:,
          base: Lain::Isolation::WorkingBranch.checked_out(repo_root: root)
        )
        build, exec = opened_boundary(isolation: worktrees)
        bash = Lain::Tools::Bash.new(exec:, spill: Lain::Tool::Spill.new(dir: File.join(base, "spill")))
        leases = build.instance_variable_get(:@spawn_leases)

        held = leases.hold("dev", journal:) do |worker_env, *|
          run = lambda { |command|
            dispatch_call("bash", { "command" => command }, toolset: Lain::Toolset.new([bash]),
                                                            context: Lain::Session.new(worker_env:)).content.to_s
          }
          [run.call("pwd"), run.call("ls #{root}/README"), worker_env.checkout, unit_dirs.size]
        end.value

        expect(held[0]).to include("--- stdout ---\n#{held[2]}\n")
        expect(held[1]).to include("No such file or directory")
        expect([held[3], unit_dirs.size]).to eq([2, 1])
        build.stop_boundary
      end

      it "runs a researcher's kept scratch directory in a unit of its own, with the chat's checkout absent" do
        bwrapped
        build, exec = opened_boundary
        bash = Lain::Tools::Bash.new(exec:, spill: Lain::Tool::Spill.new(dir: File.join(base, "spill")))
        scope = build.send(:research_leases).lease_for(nil).call

        held = scope.lend(Lain::Isolation::Leases.new).hold("researcher", journal:) do |worker_env, *|
          session = Lain::Session.new(worker_env:, scope:)
          shown = dispatch_call("bash", { "command" => "pwd; ls #{root}" }, toolset: Lain::Toolset.new([bash]),
                                                                            context: session)
          [shown.content.to_s, worker_env.checkout, unit_dirs.size]
        end.value

        expect(held[0]).to include("--- stdout ---\n#{held[1]}\n").and include("No such file or directory")
        expect([held[2], unit_dirs.size]).to eq([2, 1])
        build.stop_boundary
      end

      context "with a gh runner wired, as the chat's forge sites have one" do
        let(:ran) { [] }
        let(:shell) { instance_double(Lain::Shell::Out, stdout: "#12 fix the thing\n", stderr: "", exitstatus: 0) }
        let(:gh) do
          instance_double(Lain::Forge::Gh::Runner, secrets: [], search_path: "/usr/bin:/bin").tap do |double|
            allow(double).to receive(:run) { |argv, **options| shell.tap { ran << [argv, options] } }
          end
        end
        let(:call) { Lain::CallContext.new(call_id: "call-gh", tool_use_id: "tu_gh", root:) }

        def gh_in_the_chat_unit(command)
          bwrapped
          system(SeedRepo::SCRUB, "git", "init", "-q", root, exception: true)
          system(SeedRepo::SCRUB, "git", "-C", root, "remote", "add", "origin", "https://github.com/octo/app.git",
                 exception: true)
          build, exec = opened_boundary(sandbox_gh: { gh_runner: gh, gh_account: "octo" })
          unit = build.instance_variable_get(:@unit)
          capture = Lain::CallContext.within(call) { exec.call(command:, cwd: root, env: {}, timeout: 20) }
          [capture, unit.parts.map(&:class)]
        ensure
          build&.stop_boundary
        end

        it "holds the shim in the chat's parts, after the toolchains and before the proxy" do
          _capture, classes = gh_in_the_chat_unit("true")

          expect(classes.index(Lain::Sandbox::GhShim)).to eq(classes.index(Lain::Sandbox::Toolchains) + 1)
          expect(classes).to include(Lain::Sandbox::ProxyPart)
        end

        it "reaches the runner from a sandboxed gh pr list, once the project granted the read" do
          Lain::Sandbox::Grants.for(root:, paths:).grant(kind: :gh, subject: "read as octo",
                                                         requester: Lain::Requester.main, by: "human")

          capture, = gh_in_the_chat_unit("gh pr list")

          expect(capture.stdout).to eq("#12 fix the thing\n")
          expect(ran.sole).to match([%w[pr list -R octo/app], a_hash_including(role: :model)])
        end

        it "refuses a gh read no one granted, with the runner never reached" do
          capture, = gh_in_the_chat_unit("gh pr list")

          expect(capture.stderr).to include("REFUSED").and include("gh read as octo")
          expect(ran).to be_empty
        end
      end

      def seeded_worktrees
        FileUtils.cp_r("#{SeedRepo.at("README" => "seed\n")}/.", root)
        Lain::Isolation::Worktree.new(repo_root: root, root: File.join(paths.state_home, "worktrees"), paths:,
                                      base: Lain::Isolation::WorkingBranch.checked_out(repo_root: root))
      end

      def bash_in(scope, exec, command)
        bash = Lain::Tools::Bash.new(exec:, spill: Lain::Tool::Spill.new(dir: File.join(base, "spill")))
        scope.lend(Lain::Isolation::Leases.new).hold("dev", journal:) do |worker_env, *|
          session = Lain::Session.new(worker_env:, scope:)
          shown = dispatch_call("bash", { "command" => command }, toolset: Lain::Toolset.new([bash]), context: session)
          [shown.content.to_s, unit_dirs.size]
        end.value
      end

      # The spike a stopped child worked in, reopened through the kept a wiring hands its spawner.
      def resumed_in_unit
        spike = File.realpath(FileUtils.mkdir_p(File.join(base, "spike")).first)
        build, exec = opened_boundary
        issue = build.epic_subagent(isolation: seeded_worktrees, handoff: ToolsetBuildHandoff.new,
                                    lane: "issue.demo.a", issue_id: "a", epic_slug: "demo")
        scope = yield(build, issue).reopened(spike).relet.call
        [spike, bash_in(scope, exec, "pwd; ls #{root}"), unit_dirs.size].tap { build.stop_boundary }
      end

      def expect_resumed_in_unit(&)
        spike, (shown, during), after = resumed_in_unit(&)

        expect(shown).to include("--- stdout ---\n#{spike}\n").and include("No such file or directory")
        expect([during, after]).to eq([2, 1])
      end

      it "runs a resumed epic orchestrator's spike bash in a unit of its own, not refused in its directory" do
        bwrapped
        expect_resumed_in_unit { |_build, issue| issue.instance_variable_get(:@kept) }
      end

      it "runs a resumed epic role child's spike bash in a unit of its own" do
        bwrapped
        expect_resumed_in_unit do |build, issue|
          build.send(:spawner, Lain::CLI::Wiring::ToolsetBuild::IMPLEMENTER, issue.seam).instance_variable_get(:@kept)
        end
      end

      it "runs a resumed skill role child's spike bash in a unit of its own" do
        bwrapped
        expect_resumed_in_unit do |build, _issue|
          build.send(:role_spawn_seam, Lain::Toolset.new([])).send(:placed, Lain::Role::Catalog.fetch(:dev)).kept
        end
      end

      it "runs an epic issue child's bash in its lease's own unit" do
        bwrapped
        FileUtils.cp_r("#{SeedRepo.at("README" => "seed\n")}/.", root)
        worktrees = Lain::Isolation::Worktree.new(
          repo_root: root, root: File.join(paths.state_home, "worktrees"), paths:,
          base: Lain::Isolation::WorkingBranch.checked_out(repo_root: root)
        )
        build, exec = opened_boundary
        issue = build.epic_subagent(isolation: worktrees, handoff: ToolsetBuildHandoff.new, lane: "issue.demo.a",
                                    issue_id: "a", epic_slug: "demo")
        bash = Lain::Tools::Bash.new(exec:, spill: Lain::Tool::Spill.new(dir: File.join(base, "spill")))

        held = issue.seam.isolation.hold("dev", journal:) do |worker_env, *|
          shown = dispatch_call("bash", { "command" => "pwd; ls #{root}/README" }, toolset: Lain::Toolset.new([bash]),
                                                                                   context: Lain::Session.new(worker_env:))
          [shown.content.to_s, worker_env.checkout, unit_dirs.size]
        end.value

        expect(held[0]).to include("--- stdout ---\n#{held[1]}\n").and include("No such file or directory")
        expect([held[2], unit_dirs.size]).to eq([2, 1])
        build.stop_boundary
      end

      it "hands a bash call the names `env pass:` declares and none the host merely exports" do
        bwrapped
        config = Lain::Config.new(epics: Lain::Config::Epics.new(home: :repo), env_pass: %w[SKIP])
        shown = with_env("SKIP" => "ruby-checks", "ANTHROPIC_API_KEY" => "sk-live") do
          build, exec = opened_boundary(config:)
          bash = Lain::Tools::Bash.new(exec:, spill: Lain::Tool::Spill.new(dir: File.join(base, "spill")))
          command = %(echo "skip=$SKIP"; tr '\\0' '\\n' </proc/self/environ | grep -c ANTHROPIC)
          context = Lain::Session.new(worker_env: Lain::WorkerEnv.default.with(cwd: root))
          dispatch_call("bash", { "command" => command }, toolset: Lain::Toolset.new([bash]), context:)
            .content.to_s.tap { build.stop_boundary }
        end

        expect(shown).to include("skip=ruby-checks").and match(/^0$/)
      end

      it "runs bash in a sandbox whose unit starts when the record opens and stops when told" do
        build, exec = opened_boundary

        expect(exec.__getobj__).to be_a(Lain::Sandbox::Exec)
        expect(unit_dirs.size).to eq(1)
        build.stop_boundary
        expect(unit_dirs).to be_empty
      end

      describe "on a box without user namespaces" do
        let(:runner) { bare_box }
        let(:asked) { [] }
        let(:approvals) do
          instance_double(Lain::Approval::Parked::Queue).tap do |queue|
            allow(queue).to receive(:ask_decision) do |decision|
              asked << decision
              true
            end
          end
        end
        let(:known) { "plainvalue-7731" }
        let(:source) do
          Lain::Sensitivity::Secrets::Source.new(child_env: Lain::Exec::ChildEnv::DEFAULT,
                                                 history: Lain::Sensitivity::HistoryLiterals::Null)
        end
        let(:inputs) { instance_double(Lain::CLI::ToolGuard::Inputs, secrets: source) }
        let(:board) { instance_double(Lain::CLI::Switchboard, approvals:, guard_inputs: inputs) }

        def gapped(human: Lain::CLI::Human.new(kind: :terminal), host_ask: false)
          allow(Lain::Config).to receive(:host_ask?).with(paths:).and_return(host_ask)
          build = build_with(options, arms: boundary, probe:, fence:, root:, paths:, human:, switchboard: -> { board })
          bash = bash_exec(build.build(recorder, ask_human:)).__getobj__
          [build, bash]
        end

        def call(bash) = bash.call(command: "echo hi", cwd: root, env: {}, timeout: 5)

        it "refuses bash naming lain doctor" do
          _, bash = gapped

          expect { call(bash) }.to raise_error(Lain::Error, /run lain doctor.*sysctl/m)
        end

        it "hands the board the unsandboxed path: no boundary, no hidden home, no sandbox claim" do
          build, = gapped
          inputs = build.board_inputs

          expect([inputs.fetch(:sandbox_boundary), inputs.fetch(:masks), inputs.fetch(:containment).sandboxed?])
            .to eq([false, Lain::Approval::Judgement::Unmasked, false])
          expect(inputs.fetch(:sandbox_grants)).to eq(Lain::Sandbox::Unit::NONE.grants)
        end

        it "makes no unit, so no runtime directory, when the record opens" do
          build, = gapped
          build.record_opened

          expect(unit_dirs).to be_empty
          build.stop_boundary
        end

        it "parks one sentence naming the command to the human and runs bare when host_ask is on at a terminal" do
          _, bash = gapped(host_ask: true)

          expect(call(bash).stdout).to eq("hi\n")
          expect(asked.map(&:summary)).to match([/echo hi.*unsandboxed.*no user namespaces/])
        end

        it "gives 2 commands 2 faces and 2 digests, masking a secret in the command" do
          _, bash = gapped(host_ask: true)
          token = "ghp_#{"a1" * 18}"
          [["echo one"], ["echo two"], ["echo #{token}"]].each do |(command)|
            bash.call(command:, cwd: root, env: {}, timeout: 5)
          end

          expect([asked.map(&:summary).uniq.size, asked.map(&:digest).uniq.size]).to eq([3, 3])
          expect(asked.map(&:summary).join).not_to include(token)
        end

        it "gives 2 long commands with the same prefix and length 2 digests, so a yes for one is not the other's" do
          _, bash = gapped(host_ask: true)
          prefix = "echo #{"x" * 200} "
          %w[one two].each do |tail|
            bash.call(command: "#{prefix}#{tail}", cwd: root, env: {}, timeout: 5)
          end

          expect(asked.map(&:digest).uniq.size).to eq(2)
        end

        it "masks a secret only the call's worker env holds out of the row and the digest" do
          _, bash = gapped(host_ask: true)
          bash.call(command: "echo #{known}", cwd: root, env: { "API_TOKEN" => known }, timeout: 5)

          expect(asked.first.summary).not_to include(known)
          expect(asked.first.digest).to eq(Lain::Sandbox::Gap.of(probe).digest("echo #{known}", secrets: [known]))
        end

        it "says nobody could be asked when there is no approval queue" do
          allow(board).to receive(:approvals).and_return(nil)
          _, bash = gapped(host_ask: true)

          expect { call(bash) }.to raise_error(Lain::Error, /nobody could be asked/)
        end

        it "refuses with host_ask on when a phone answers, asking nobody" do
          _, bash = gapped(human: Lain::CLI::Human.new(kind: :remote), host_ask: true)

          expect { call(bash) }.to raise_error(Lain::Error, /run lain doctor/)
          expect(asked).to be_empty
        end
      end

      it "claims the sandboxed containment on a box that has the namespaces" do
        build, = opened_boundary

        expect(build.board_inputs.fetch(:containment).sandboxed?).to be(true)
        build.stop_boundary
      end

      it "refuses to build over a home or what holds it, before any record opens, and the ladder does not" do
        [home, base].each do |shown|
          build = build_with(options, arms: boundary, probe:, fence:, root: shown, paths:)

          expect { build.build(recorder, ask_human:) }.to raise_error(Lain::Error, /--boundary ladder/)
          laddered = build_with(options, arms: Lain::CLI::Arms::DEFAULT.with(boundary: :ladder), probe:, fence:,
                                         root: shown, paths:)

          expect { laddered.build(recorder, ask_human:) }.not_to raise_error
        end
        expect(unit_dirs).to be_empty
      end

      it "hands the unit's stop the crash it runs beside" do
        build, = opened_boundary
        unit = build.instance_variable_get(:@unit)
        allow(unit).to receive(:stop)
        crash = IOError.new("gone")
        build.stop_boundary(crash)

        expect(unit).to have_received(:stop).with(crash)
      end

      it "starts no unit before the record opens" do
        build_with(options, arms: boundary, probe:, fence:, root:, paths:).build(recorder, ask_human:)

        expect(unit_dirs).to be_empty
      end

      it "runs a reviewer's call read-only", :seam do
        bwrapped
        _, exec = opened_boundary
        call = a_child_call(requester: "reviewer_code").with(checkout: Lain::Role::Catalog.fetch(:reviewer_code).checkout)

        capture = Lain::CallContext.within(call) do
          exec.__getobj__.call(command: "touch new_file", cwd: root, env: {}, timeout: 10)
        end

        expect(capture.stderr).to include("Read-only file system")
        expect(File).not_to exist(File.join(root, "new_file"))
      end

      it "leaves Exec::Docker as it was, and journals that bash runs in the container" do
        build, exec = opened_boundary(exec: docker)

        expect([exec.class, exec.__getobj__]).to eq([Lain::Exec::Priming, docker])
        expect(degraded.map(&:to_h)).to contain_exactly(a_hash_including(capability: :container, provider: "docker"))
        expect(build.board_inputs.fetch(:containment)).to have_attributes(state: :unable)
        expect(unit_dirs).to be_empty
      end

      # /tmp is refused whatever the rules say, so a base there would pass without the project's rule.
      context "with a base outside /tmp" do
        let(:base) { File.realpath(Dir.mktmpdir("boundary")) }

        it "refuses a grant the project's own denied rule names, through the chat's board" do
          other = File.join(home, "dev", "other").tap { FileUtils.mkdir_p(_1) }
          rules = Lain::Sensitivity::Rules.from({ "denied" => ["~/dev/other"] })
          classifier = Lain::Sensitivity.new(home:, cwd: root, rules:, records: Lain::Sensitivity::Records.of(paths))
          policy = Lain::Sensitivity::Policy.new(sensitivity: classifier, home:, root:)
          board = Data.define(:guard_inputs).new(guard_inputs: Data.define(:sensitivity).new(sensitivity: policy))
          held = Lain::CallContext::Sources.new(grants: ->(_origin) { ["read:#{other}"] }, marks: ->(_origin) { Set[] })
          _, exec = opened_boundary(switchboard: -> { board }, call_sources: held)
          call = Lain::CallContext::NONE.with(checkout: :rw)

          bound = exec.__getobj__.instance_variable_get(:@units).for({}).parts.flat_map { _1.binds(call) }

          expect([bound.include?(other),
                  degraded.map(&:capability).grep(:sandbox_grant)]).to eq([false, [:sandbox_grant]])
        end
      end

      it "starts no unit, and wraps bash as before, under the ladder arm" do
        build, exec = opened_boundary(Lain::CLI::Arms::DEFAULT.with(boundary: :ladder))

        expect(exec).to be_a(Lain::Exec::Sandboxed)
        expect(unit_dirs).to be_empty
        expect { build.stop_boundary }.not_to raise_error
      end

      it "names the checkout's masked files on a park row, under the call's own root" do
        board = switchboard
        build, = opened_boundary(switchboard: -> { board })
        containment = build.board_inputs.fetch(:containment)

        expect(containment.over([], root:).unmasks).to eq([".env"])
        expect(containment.over([]).unmasks).to eq([".env"])
      end

      it "tells the judge the home is hidden and the checkout is not" do
        build, = opened_boundary
        masks = build.board_inputs.fetch(:masks)
        covers = ->(path) { masks.hidden.any? { path == _1 || path.start_with?("#{_1}/") } }

        expect([masks.on?, covers.call(File.join(home, ".ssh", "id_ed25519")), covers.call(File.join(root, ".env"))])
          .to eq([false, true, false])
      end

      it "hands the board the sandbox units, whose packages a lease's commit and landing are asked of" do
        build, = opened_boundary

        expect(build.board_inputs.fetch(:blocking)).to be_a(Lain::Sandbox::Units)
        build.stop_boundary
      end

      describe "a call that reads a masked file, at approval ask", :seam do
        let(:project) { Lain::Project.new(root:, cwd: root, kind: :project, detected_by: :flag) }
        let(:tools) { Lain::Toolset.new([Lain::Tools::Bash.new(exec: Lain::Exec::Local.new)]) }
        let(:seen) { [] }

        def board(build)
          recorder = instance_double(Lain::CLI::Chronicle, record_journal: Lain::Journal.new(io: StringIO.new))
          Lain::CLI::Wiring::BoardBuild.for(
            chronicle: recorder, options: { approval: "ask" }, human: Lain::CLI::Human.new(kind: :terminal),
            judge: Lain::CLI::Switchboard::DEFERRING, model: "m", project:, paths:, toolset: tools, arms: boundary,
            **build.board_inputs
          )
        end

        def layers(board)
          scan = Lain::Approval::Disclosure::Scanner.over(board.sensitivity)
          [Lain::Middleware::ParsedCommand.new(home:, scan:), Lain::Middleware::Gate.new(policy: board.policy_switch)]
        end

        def human
          Lain::Frontend::ApprovalPolicy.new(output: StringIO.new, reader: ->(asked) { (seen << asked) && "y\n" })
        end

        def answered(exec, board)
          Sync do |task|
            watching = task.async { human.watch(board.approvals) }
            dispatch_call("bash", { "command" => "cat .env > copied; echo ran; touch /opt/lain-elsewhere" },
                          toolset: Lain::Toolset.new([Lain::Tools::Bash.new(exec:)]), layers: layers(board),
                          context: Lain::Session.new(worker_env: Lain::WorkerEnv.default.with(cwd: root)))
          ensure
            watching&.stop
          end
        end

        it "says it runs in the workspace sandbox, and a plain y runs it there" do
          bwrapped
          slot = nil
          build, exec = opened_boundary(switchboard: -> { slot })
          slot = board(build).bind_snapshots(Lain::Agent::SnapshotSlot.new(root:))

          result = answered(exec, slot)

          expect(seen.join).to include("it runs in the workspace sandbox")
          expect(seen.join).not_to match(/cannot contain it here|unconfined, with network|will not run it/)
          expect(result.content).to include("ran")
          expect(File.read(File.join(root, "copied"))).to include("TOKEN=")
        end
      end
    end

    %i[off classes].each do |arm|
      it "builds no sandbox under --confine #{arm}" do
        exec = bash_exec(built(Lain::CLI::Arms::OFF.with(confine: arm)))

        expect([exec.class, exec.__getobj__.class]).to eq([Lain::Exec::Priming, Lain::Exec::Local])
        expect(journal.events).to be_empty
      end
    end
  end

  describe "a plain run built by the real Wiring, on this box's real probe", :seam do
    let(:base) { File.realpath(Dir.mktmpdir("sandbox-seam", "/tmp")) }
    let(:project_root) { File.join(base, "repo") }
    let(:io) { StringIO.new }
    let(:recording) { Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io:), journal_path: "seam.ndjson") }
    let(:wiring) do
      project = Lain::Project.new(root: project_root, cwd: project_root, kind: :project, detected_by: :flag)
      Lain::CLI::Wiring.new(human: Lain::CLI::Human.new(kind: :terminal),
                            options: { grace: 5, approval: "auto", boundary: "ladder" }, chronicle: recording,
                            status_feed: instance_double(Lain::StatusFeed, bind_store: nil),
                            paths: Lain::Paths.new(env: { "XDG_STATE_HOME" => File.join(base, "s"),
                                                          "HOME" => File.join(base, "h") }),
                            project:)
    end

    before do
      FileUtils.mkdir_p([project_root, File.join(base, "s"), File.join(base, "h")])
      File.write(File.join(project_root, "README.md"), "one\ntwo\n")
    end

    after { FileUtils.rm_rf(base) }

    it "runs an approved bash call under the reader profile and journals it" do
      recorder, session = wiring.run_state(nil)
      wiring.wire_agent(channel: Lain::Channel.new, recorder:, session:, backend:)
      board = wiring.instance_variable_get(:@switchboard)
      layers = Lain::CLI::ToolGuard.stack(recording, board).to_a

      result = Sync do |task|
        task.with_timeout(20) do
          dispatch_call("bash", { "command" => "cat README.md | wc -l" }, id: "tu_seam", toolset: board.toolset,
                                                                          layers:, context: session)
        end
      end

      sandbox = io.string.lines.map { JSON.parse(_1) }.find { _1["type"] == "exec" }
      expect(result.content).to include("2")
      expect(sandbox).to include("tool_use_id" => "tu_seam", "plan" => a_hash_including("profile" => "reader"))
    end
  end

  # Only the provider is canned: the judge's APPROVE is a child's reply, and the call runs on this box's sandbox.
  describe "a judge-approved write in a chat built by the real Wiring", :seam do
    let(:base) { File.realpath(Dir.mktmpdir("workspace-seam", "/tmp")) }
    let(:project_root) { File.join(base, "repo") }
    let(:io) { StringIO.new }
    let(:recording) { Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io:), journal_path: "seam.ndjson") }
    let(:provider) do
      Lain::Provider::Mock.new(responses: [tool_response(["tu_touch", "bash", { "command" => "touch x" }]),
                                           text_response("APPROVE"), text_response("settled")])
    end
    let(:judged_backend) do
      Class.new(Lain::CLI::Backend) do
        def initialize(options, mock:, **)
          super(options, **)
          @mock = mock
        end

        def provider(**) = @mock
      end.new({ provider: "ollama", model: nil, max_tokens: 64 }, mock: provider, root: project_root)
    end

    before do
      FileUtils.mkdir_p([project_root, File.join(base, "s"), File.join(base, "h"), File.join(base, "t")])
    end

    after { FileUtils.rm_rf(base) }

    # The workspace profile refuses a TMPDIR that holds home, and the spec's TMPDIR holds this chat's.
    def chat(**flags)
      with_env("TMPDIR" => File.join(base, "t")) do
        recorder, session = wiring(flags).run_state(nil)
        agent = wiring(flags).wire_agent(channel: Lain::Channel.new, recorder:, session:, backend: judged_backend)
        Sync { |task| task.with_timeout(20) { agent.ask("make x") } }
      end
    end

    def wiring(flags)
      @wiring ||= Lain::CLI::Wiring.new(
        human: Lain::CLI::Human.new(kind: :terminal),
        options: { grace: 5, approval: "auto", boundary: "ladder", **flags }, chronicle: recording,
        status_feed: instance_double(Lain::StatusFeed, bind_store: nil),
        paths: Lain::Paths.new(env: { "XDG_STATE_HOME" => File.join(base, "s"), "HOME" => File.join(base, "h") }),
        project: Lain::Project.new(root: project_root, cwd: project_root, kind: :project, detected_by: :flag)
      )
    end

    def ran
      [journal_records(io, "session").first.fetch("arms").fetch("confine"),
       journal_records(io, "exec").map do |record|
         { "tool_use_id" => record["tool_use_id"], "profile" => record.dig("plan", "profile") }
       end,
       File.exist?(File.join(project_root, "x"))]
    end

    it "runs it in the workspace profile when no --confine was typed, and records the arm" do
      chat

      expect(ran).to eq(["workspace", [{ "tool_use_id" => "tu_touch", "profile" => "workspace" }], true])
    end

    it "runs it traced and unconfined under --confine reader" do
      chat(confine: "reader")

      expect(ran).to eq(["reader", [{ "tool_use_id" => "tu_touch", "profile" => "traced" }], true])
    end

    context "when --boundary sandbox was typed" do
      # Outside the real home, whose entries the judge's masks would otherwise list.
      let(:base) { File.realpath(Dir.mktmpdir("workspace-seam", "/tmp")) }
      # Written to the checkout rather than read from the tool result: a tmpdir's random name reads as a
      # credential, so the result holding it is withheld.
      let(:provider) do
        Lain::Provider::Mock.new(responses: [tool_response(["tu_pwd", "bash", { "command" => "pwd > where" }]),
                                             text_response("APPROVE"), text_response("settled")])
      end

      it "runs the model's pwd under bwrap with the checkout at its real path, and records the arm" do
        argv = []
        allow(Lain::Sandbox::Argv).to receive(:for).and_wrap_original do |original, *args, **given|
          original.call(*args, **given).tap { argv << _1 }
        end

        chat(boundary: "sandbox")

        expect(argv.sole).to include("/usr/bin/bwrap")
        expect(File.read(File.join(project_root, "where"))).to eq("#{project_root}\n")
        expect(journal_records(io, "session").first.fetch("arms")).to include("boundary" => "sandbox")
      ensure
        @wiring&.stop_boundary
      end
    end

    context "when the project's .envrc is a link" do
      let(:envrc) { File.join(project_root, ".envrc") }

      before do
        File.write(File.join(project_root, "shared-envrc"), "export X=1\n")
        File.symlink("shared-envrc", envrc)
      end

      def told = journal_records(io, "turn").map(&:to_s).grep(/tool_result/).join

      it "refuses the call in words that send the model to the human, and records the refusal" do
        chat

        expect(told).to include("REFUSED", ".envrc is a link", "Stop and tell the human", "--confine reader")
        expect(ran).to eq(["workspace", [{ "tool_use_id" => "tu_touch", "profile" => "workspace" }], false])
        expect(journal_records(io, "exec").sole["observed"]).to include("unrunnable" => [envrc])
      end

      it "tells the human once at start which link it is and that --confine reader runs" do
        chat

        expect(@wiring.instance_variable_get(:@observers).notices)
          .to contain_exactly(include(envrc, "--confine reader"))
      end
    end
  end

  describe "the confinement the bash tool's exec is handed through the production guard stack", :seam do
    let(:project_root) { File.realpath(Dir.mktmpdir("confinement-project")) }
    let(:project) { Lain::Project.new(root: project_root, cwd: project_root, kind: :project, detected_by: :flag) }
    let(:paths) do
      Lain::Paths.new(env: { "HOME" => File.join(outside, "h"), "XDG_STATE_HOME" => File.join(outside, "s") })
    end
    let(:outside) { File.realpath(Dir.mktmpdir("confinement-home")) }
    let(:session) { Lain::Session.new(worker_env: Lain::WorkerEnv.default.with(cwd: project_root)) }
    let(:resolver) { Lain::Shell::Executable::Resolver.new(root: project_root, fresh: Lain::Shell::Executable::Resolver::NeverFresh) }
    let(:switchboard) do
      Lain::CLI::Wiring::BoardBuild.for(
        human: Lain::CLI::Human.new(kind: :terminal),
        chronicle:, options: { approval: :auto }, judge: Lain::CLI::Switchboard::DEFERRING, model: "test-model",
        project:, paths:, toolset: Lain::Toolset.new([Lain::Tools::Bash.new]),
        arms: Lain::CLI::Arms::OFF.with(confine: :classes),
        verdict: Lain::CLI::Wiring::BoardBuild.shell_verdict(project:, paths: Lain::Paths.new), resolver:,
        worker_env: session.worker_env
      ).bind_session(session).bind_snapshots(Lain::Agent::SnapshotSlot.new(root: project_root))
    end
    let(:requests) { [] }
    let(:exec) do
      seen = requests
      Class.new do
        define_method(:takes_term?) { |_term| true }
        define_method(:child_env) { Lain::Exec::ChildEnv::DEFAULT }
        define_method(:call) do |confinement:, **|
          seen << confinement
          Lain::Exec::Capture.new(exit_status: 0, stdout: "", stderr: "")
        end
      end.new
    end

    after { FileUtils.rm_rf([project_root, outside]) }

    # ComposedTerm only approves under auto with class confinement, and not when HOME holds the root.
    it "hands the exec the composed_term ruling, the stages the journal resolved and the call's id" do
      File.write(File.join(project_root, "README.md"), "hi\n")
      bash = build_with(options, switchboard: -> { switchboard }, root: project_root, paths:, exec:, resolver:)
             .build(recorder, ask_human:).fetch("bash")

      layers = Lain::CLI::ToolGuard.stack(chronicle, switchboard).to_a
      result = Sync do |task|
        task.with_timeout(10) do
          dispatch_call("bash", { "command" => "cat README.md" }, id: "tu_prod", toolset: Lain::Toolset.new([bash]),
                                                                  layers:, context: session)
        end
      end

      resolved = journal.events.grep(Lain::Telemetry::Exec)
      expect(result).to be_ok
      expect(requests).to contain_exactly(have_attributes(ruling: have_attributes(allow?: true, rule: "composed_term"),
                                                          tool_use_id: "tu_prod"))
      expect(requests.first.executables.map(&:to_journal)).to eq(resolved.fetch(0).plan["stages"])
    end
  end

  describe "what the build discovers" do
    it "has no role_spawn seam until the toolset has been built" do
      expect(toolset_build.role_spawn).to be_nil

      toolset_build.build(recorder, ask_human:)

      expect(toolset_build.role_spawn).to be_a(Lain::Skill::RoleSpawn)
    end

    # The epic driver declares its test targets to the one layout run every
    # child's guard reads, so it has to be the board's own.
    it "hands out the board's test layout run" do
      expect(build_with({}, switchboard: -> { switchboard }).test_layout).to be(switchboard.test_layout)
    end

    # The docent's ANSWERER and not a Docent: a docent is keyed to a changeset
    # and a thread pane, neither of which exists at toolset-build time, so what
    # a run holds is the capability to spawn the role. Its two neighbours here
    # both had wiring examples and this line had none -- deleting it cost zero
    # examples, which is how a later card removes it by accident.
    it "has no docent answerer until the toolset has been built" do
      expect(toolset_build.docent).to be_nil

      toolset_build.build(recorder, ask_human:)

      expect(toolset_build.docent).to be_a(Lain::Review::Docent::Answerer)
    end

    # The same invariant its neighbour above has: ONE seam, shared, so a docent
    # spawns its role through the object a `@role/skill` line folds through.
    it "wires the docent answerer over its own role_spawn seam, naming the shipped role" do
      toolset_build.build(recorder, ask_human:)

      expect(toolset_build.docent.role).to eq(Lain::Review::Docent::ROLE)
      expect(toolset_build.docent.instance_variable_get(:@spawn)).to be(toolset_build.role_spawn)
    end
  end

  # The one construction that grants a role holding the spawner. An issue
  # orchestrator runs a whole plan: it fans the work out one level, and its
  # children run behind the chat's own guard because they spawn over the
  # run's one seam.
  describe "the epic Subagent" do
    let(:provider) do
      Lain::Provider::Mock.new(responses: [tool_response(["o1", "subagent", { "prompt" => "implement it",
                                                                              "role" => "dev" }]),
                                           text_response("dev done"), text_response("plan done")])
    end
    let(:parent) { -> { Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store) } }
    let(:orchestrator) { Lain::Role::Catalog.fetch(:issue_orchestrator) }
    let(:dev) { Lain::Role::Catalog.fetch(:dev) }
    # The issue's own lane: where the orchestrator's children lease, and the
    # handoff their work comes back through. Never the chat's.
    let(:issue_isolation) { Lain::Isolation::Null.new }
    let(:issue_handoff) { ToolsetBuildHandoff.new }

    def shown(request) = request.tools.map { |tool| tool["name"] }

    def granted(role) = (role.only.map(&:to_s) + %w[ask_human]).sort

    def issued(build)
      build.epic_subagent(isolation: issue_isolation, handoff: issue_handoff, lane: "issue.demo.a", issue_id: "a",
                          epic_slug: "demo")
    end

    def issue_epic = issued(toolset_build)

    def commit_all(dir) = SeedRepo.git(dir, "commit", "-qam", "seed")

    def committed_repo(dir) = FileUtils.cp_r("#{SeedRepo.at("seed.rb" => "1\n")}/.", dir)

    def spawned(ordinal) = Lain::Isolation::WorkerId.spawned(role: "subagent", ordinal:).to_s

    # The epic's own workers carry its lane, so their anchors cannot meet
    # another lane's worker of the same number.
    def laned(ordinal) = "issue.demo.a.#{spawned(ordinal)}"

    it "refuses before the toolset has been built, since its union is the floor the build makes" do
      expect { issue_epic }.to raise_error(Lain::Error, /build/)
    end

    it "requires the issue's own isolation, handoff, lane and id, with no fallback to the chat's" do
      toolset_build.build(recorder, ask_human:)

      expect { toolset_build.epic_subagent(handoff: issue_handoff) }.to raise_error(ArgumentError, /isolation/)
      expect { toolset_build.epic_subagent(isolation: issue_isolation) }.to raise_error(ArgumentError, /handoff/)
      expect { toolset_build.epic_subagent(isolation: issue_isolation, handoff: issue_handoff) }
        .to raise_error(ArgumentError, /lane/)
      expect { toolset_build.epic_subagent(isolation: issue_isolation, handoff: issue_handoff, lane: "issue.demo.a") }
        .to raise_error(ArgumentError, /issue_id/)
      expect do
        toolset_build.epic_subagent(isolation: issue_isolation, handoff: issue_handoff, lane: "issue.demo.a",
                                    issue_id: "a")
      end.to raise_error(ArgumentError, /epic_slug/)
    end

    it "refuses a lane that cannot name a ref, rather than escaping it", :seam do
      toolset_build.build(recorder, ask_human:)

      ["bad lane", "a..b", "issue.lock", ""].each do |lane|
        expect do
          toolset_build.epic_subagent(isolation: issue_isolation, handoff: issue_handoff, lane:, issue_id: "a",
                                      epic_slug: "demo")
        end
          .to raise_error(Lain::Isolation::Leases::Lane::Refused, /cannot name a ref/)
      end
    end

    it "hands every child of the plan back through the issue's handoff, never the chat's", :seam do
      chat = ToolsetBuildHandoff.new
      build = build_with(options, handback: Lain::CLI::Wiring::Handback.new(handoff: chat))
      build.build(recorder, ask_human:)

      issued(build).run("run the plan")

      # Workers are named for the tool's model-facing name, one sequence per
      # epic Subagent and prefixed with its lane: the orchestrator is 1, its
      # dev child 2.
      expect(issue_handoff.reclaimed).to contain_exactly(laned(1), laned(2))
      expect(chat.reclaimed).to be_empty
    end

    # The researcher works in a kept directory of its own, so neither lane
    # leases it a checkout or hands anything back.
    it "leaves the chat's own research Subagent leasing its own scratch directory, through neither lane", :seam do
      chat = ToolsetBuildHandoff.new
      build = build_with(options, handback: Lain::CLI::Wiring::Handback.new(handoff: chat))
      full = build.build(recorder, ask_human:)
      issued(build)
      kept = File.join(Lain::Paths.new.state_home, "research", "*", "scratch", "research-*")
      before = Dir.glob(kept)

      full.fetch("subagent").call({ "prompt" => "look", "role" => "researcher" }, Lain::Tool::Invocation.new(context: Lain::Session::Null.instance))
      made = Dir.glob(kept) - before
      FileUtils.rm_rf(made)

      expect(made.size).to eq(1)
      expect([chat.reclaimed, issue_handoff.reclaimed]).to eq([[], []])
    end

    it "grants issue_orchestrator at depth 2, over the floor plus a spawner, the skill renderer and the mailbox",
       :seam do
      toolset_build.build(recorder, ask_human:)
      epic = issue_epic
      floor = Lain::CLI::Wiring::BaseTools.build(recorder).map(&:name) + %w[git_show]

      expect(epic.policy.only).to eq(orchestrator.spawn_policy.only)
      expect(Lain.live(epic.seam.holder).depth).to eq(2)
      expect(epic.attenuates_from.names).to match_array(floor + %w[subagent run_skill send_message])
    end

    it "leaves send_message off the chat floor" do
      expect(toolset_build.build(recorder, ask_human:).names).not_to include("send_message")
    end

    describe "the orchestrator's send_message over a real supervisor", :seam do
      let(:session_io) { StringIO.new }
      let(:session_file) { Lain::Journal.new(io: session_io) }
      let(:store) { CoreGraph.store }
      let(:actor_parent) do
        CoreGraph.timeline(store:).commit(role: :user, content: [{ "type" => "text", "text" => "hi" }])
                 .commit(role: :assistant, content: [{ "type" => "text", "text" => "yo" }])
      end
      let(:actor_tool) do
        CoreGraph.subagent(provider: CoreGraph.provider(text_response("actor ready")), parent: actor_parent,
                           journal: session_file, observer: CoreGraph.scribe(journal: session_file), mode: :actor)
      end

      def mailbox = issue_epic.attenuates_from.fetch("send_message")

      def send_to(address, text = "also update the docs")
        mailbox.call({ "address" => address, "text" => text }, Lain::Tool::Invocation.new(context: Lain::Session::Null.instance))
      end

      def running
        Sync do |task|
          supervisor.run(task)
          toolset_build.build(recorder, ask_human:)
          actor = supervisor.adopt(role: "dev") { |worker_env| actor_tool.launch_actor("go", worker_env:) }
          actor.settle
          yield actor
        ensure
          supervisor.stop
        end
      end

      it "delivers the note to a launched actor and journals the message" do
        running do |actor|
          result = send_to(actor.address)

          expect(result).not_to be_error
          expect(result.content).to include("delivered")
          sent = journal_records(session_io, "message").map { |record| record.dig("payload", "text") }
          expect(sent).to include("also update the docs")
        end
      end

      it "answers a stopped actor as an error result, not a raise" do
        running do |actor|
          actor.stop

          expect(send_to(actor.address)).to be_error
        end
      end

      it "skips a tracked one-shot row, which has no address" do
        running do |actor|
          supervisor.track(Async::Task.current.async { sleep }, role: "docent")

          expect(send_to("nobody").content).to include("live addresses: #{actor.address}")
        end
      end
    end

    # The spawner in the orchestrator's union grants dev from the floor; its
    # depth is whatever the orchestrator has left when it is descended.
    it "hands the orchestrator a dev spawner, attenuating from the floor", :seam do
      toolset_build.build(recorder, ask_human:)
      spawner = issue_epic.attenuates_from.fetch("subagent")["dev"]

      expect(spawner.policy.only).to eq(dev.spawn_policy.only)
      expect(spawner.attenuates_from.names)
        .to match_array(Lain::CLI::Wiring::BaseTools.build(recorder).map(&:name) + %w[git_show])
    end

    # The orchestrator names each child's role: dev implements, reviewer_code
    # reviews. The reviewer reads and searches the code it judges and holds
    # nothing that writes or reaches the network, so a review never edits the
    # tree under it.
    it "offers dev to implement and reviewer_code to review, each attenuating from the floor", :seam do
      toolset_build.build(recorder, ask_human:)
      offer = issue_epic.attenuates_from.fetch("subagent")

      expect(offer.roles).to eq(%w[dev reviewer_code])
      expect(offer["reviewer_code"].policy.only).to eq(Lain::Role::Catalog.fetch(:reviewer_code).spawn_policy.only)
      expect(offer.input_schema["properties"]["role"]["enum"]).to eq(%w[dev reviewer_code])
    end

    it "frames the orchestrator and the child it spawns with that role's own persona", :seam do
      toolset_build.build(recorder, ask_human:)

      issue_epic.run("run the plan")

      expect(provider.requests[0].system.last["text"]).to start_with(library.slots.render_role(:issue_orchestrator))
        .and end_with("Working directory: #{Lain::Prompt::Environment.tilde(Dir.pwd, Dir.home)}")
      expect(provider.requests[1].system.last["text"]).to start_with(library.slots.render_role(:dev))
        .and end_with("Working directory: #{Lain::Prompt::Environment.tilde(Dir.pwd, Dir.home)}")
    end

    context "with a roles table naming a model per role", :seam do
      let(:project) { File.realpath(Dir.mktmpdir("lain-roles-project")) }
      let(:state) { File.realpath(Dir.mktmpdir("lain-roles-state")) }
      let(:paths) { Lain::Paths.new(env: { "HOME" => File.join(project, "h"), "XDG_STATE_HOME" => state }) }
      let(:toolset_build) { build_with(options, root: project, paths:) }

      before do
        write_config(project, "roles issue_orchestrator: { model: \"orch-model\" }, dev: { model: \"dev-model\" }, " \
                              "reviewer_code: { model: \"review-model\" }\n", paths:)
        toolset_build.build(recorder, ask_human:)
      end

      after { FileUtils.rm_rf([project, state]) }

      it "runs the orchestrator and its dev child each on the model its role names" do
        expect(issue_epic.run("run the plan")).to be_ok
        expect(provider.requests.map(&:model)).to eq(%w[orch-model dev-model orch-model])
      end

      context "when the orchestrator hands a review to a child" do
        let(:issue_isolation) { Lain::Isolation::Null.new(root: repo) }
        let(:repo) { Dir.mktmpdir("lain-reviewed").tap { |dir| committed_repo(dir) } }
        let(:provider) do
          Lain::Provider::Mock.new(responses: [tool_response(["o1", "subagent", { "prompt" => "review it",
                                                                                  "role" => "reviewer_code" }]),
                                               text_response("looks right"), text_response("plan done")])
        end

        after { FileUtils.rm_rf(repo) }

        it "runs the reviewer on its own role's model" do
          expect(issue_epic.run("run the plan")).to be_ok
          expect(provider.requests.map(&:model)).to eq(%w[orch-model review-model orch-model])
        end
      end
    end

    context "when the orchestrator hands a review to a child", :seam do
      let(:issue_isolation) { Lain::Isolation::Null.new(root: repo) }
      let(:repo) { Dir.mktmpdir("lain-reviewed").tap { |dir| committed_repo(dir) } }
      let(:provider) do
        Lain::Provider::Mock.new(responses: [tool_response(["o1", "subagent", { "prompt" => "review it",
                                                                                "role" => "reviewer_code" }]),
                                             text_response("looks right"), text_response("plan done")])
      end

      after { FileUtils.rm_rf(repo) }

      # It reads the code it judges and changes none of it, and it cannot
      # reach the network while doing so.
      it "shows a reviewing child the readers and searchers, and nothing that writes or fetches" do
        toolset_build.build(recorder, ask_human:)

        expect(issue_epic.run("run the plan")).to be_ok
        expect(shown(provider.requests[1])).to eq(granted(Lain::Role::Catalog.fetch(:reviewer_code)))
        expect(shown(provider.requests[1])).to include("read_file", "list_files", "glob", "grep")
        expect(shown(provider.requests[1]))
          .not_to include("edit_file", "write_file", "bash", "web_fetch", "web_search", "subagent")
      end
    end

    context "when the orchestrator's checkout holds work it has not committed", :seam do
      let(:checkout) { Dir.mktmpdir("lain-reviewer-gate") }
      let(:isolation_over_checkout) { Lain::Isolation::Null.new(root: checkout) }
      let(:invocation) { Lain::Tool::Invocation.new(context: Lain::Session::Null.instance) }

      before do
        committed_repo(checkout)
        File.write(File.join(checkout, "greeting.rb"), "puts 1\n")
        toolset_build.build(recorder, ask_human:)
      end

      after { FileUtils.rm_rf(checkout) }

      def offer
        toolset_build.epic_subagent(isolation: isolation_over_checkout, handoff: issue_handoff, lane: "issue.demo.a",
                                    issue_id: "a", epic_slug: "demo")
                     .attenuates_from.fetch("subagent")
      end

      it "refuses a reviewer spawn and says to commit first" do
        result = offer["reviewer_code"].call({ "prompt" => "review it" }, invocation)

        expect(result.content).to include("commit your work first; the reviewer reads the committed tip")
        expect(result).to be_error
        expect(provider.requests).to be_empty
      end

      it "spawns a reviewer once the work is committed" do
        SeedRepo.git(checkout, "add", ".")
        commit_all(checkout)

        expect(offer["reviewer_code"].call({ "prompt" => "review it" }, invocation)).to be_ok
      end

      it "refuses through a descended copy of the reviewer spawner too" do
        copy = offer["reviewer_code"].descend(parent:, escalation: [], holder: Lain::Tools::Subagent::Holder.at(1))

        expect(copy.call({ "prompt" => "review it" }, invocation).content).to include("commit your work first")
      end

      it "refuses when git cannot say whether the tree is clean" do
        FileUtils.rm_rf(File.join(checkout, ".git"))

        expect(offer["reviewer_code"].call({ "prompt" => "review it" }, invocation)).to be_error
      end

      it "still spawns a dev child over the same dirty tree" do
        expect(offer["dev"].call({ "prompt" => "implement it" }, invocation)).to be_ok
      end
    end

    it "gives the orchestrator 200 iterations for its one ask, and a chat's researcher child 60", :seam do
      full = toolset_build.build(recorder, ask_human:)

      expect(issue_epic.budget.iterations).to eq(200)
      expect(full.fetch("subagent")[:researcher].budget.iterations).to eq(60)
    end

    it "reads the researcher and orchestrator ceilings from the configured budget table", :seam do
      table = Lain::Budget::Table.new(rows: { "researcher" => 80, "issue_orchestrator" => 150 })
      config = Lain::Config.new(epics: Lain::Config::Epics.new(home: :xdg), budget: table)
      configured = build_with(options, config:)

      full = configured.build(recorder, ask_human:)

      expect([issued(configured).budget.iterations, full.fetch("subagent")[:researcher].budget.iterations])
        .to eq([150, 80])
    end

    it "holds each orchestrator child to its role's own ceiling", :seam do
      toolset_build.build(recorder, ask_human:)
      allow(Lain::Role::Catalog).to receive(:fetch).and_wrap_original do |original, name|
        role = original.call(name)
        role.name == :dev ? role.with(max_iterations: 7) : role
      end

      expect(issue_epic.attenuates_from.fetch("subagent")["dev"].budget.iterations).to eq(7)
    end

    it "fans out exactly one level: the orchestrator spawns a dev child, which holds no spawner", :seam do
      toolset_build.build(recorder, ask_human:)

      result = issue_epic.run("run the plan")

      expect(result).to be_ok
      expect(result.content).to eq("plan done")
      expect(shown(provider.requests[0])).to eq(granted(orchestrator))
      expect(shown(provider.requests[1])).to eq(granted(dev))
    end

    # Every member but two is the run's own: the issue's lane in place of the chat's, and the epic's own room.
    it "spawns over the run's one seam, so its children run behind the chat's own guard", :seam do
      toolset_build.build(recorder, ask_human:)
      epic = issue_epic
      run = toolset_build.role_spawn.seam
      shared = Lain::Tools::Subagent::Seam.members - %i[isolation holder]

      expect(epic.seam.holder).to be(Lain::CLI::Wiring::ToolsetBuild::EPIC_ROOM)

      expect(epic.seam.isolation).not_to be(run.isolation)
      expect(epic.attenuates_from.fetch("subagent")["dev"].seam.isolation).to be(epic.seam.isolation)

      [epic.seam, epic.attenuates_from.fetch("subagent")["dev"].seam].each do |seam|
        expect(shared.reject { |member| seam.public_send(member).equal?(run.public_send(member)) }).to be_empty
      end
      expect(epic.seam.tool_middleware.board).to be(run.tool_middleware.board)
    end

    context "when the chat is built by CLI::Wiring", :seam do
      around { |example| with_short_runtime_dir { example.run } }

      let(:offline_backend_class) do
        Class.new(Lain::CLI::Backend) do
          def initialize(options, mock:, root: Dir.pwd)
            super(options, root:)
            @mock = mock
          end

          def provider(**) = @mock
        end
      end
      let(:wired_provider) do
        Lain::Provider::Mock.new(responses: [tool_response(["r1", "subagent", { "prompt" => "go deeper" }]),
                                             text_response("looked")])
      end

      # The chat's own Agent, and the build its toolset came from.
      def wired
        wiring = Lain::CLI::Wiring.new(human: Lain::CLI::Human.new(kind: :terminal), options: { grace: 5 }, chronicle: Lain::CLI::Chronicle::Null.new,
                                       status_feed: instance_double(Lain::StatusFeed, bind_store: nil))
        recorder, session = wiring.run_state(nil)
        backend = offline_backend_class.new({ provider: "ollama", model: nil, max_tokens: 64 }, mock: wired_provider)
        [wiring.wire_agent(channel: Lain::Channel.new, recorder:, session:, backend:), wiring.send(:toolset_build)]
      end

      it "constructs the epic Subagent, and the chat's own research Subagent still grants only researcher" do
        agent, build = wired
        research = agent.toolset.fetch("subagent")[:researcher]

        expect(issued(build).policy.only).to eq(orchestrator.spawn_policy.only)
        expect(Lain.live(issued(build).seam.holder).depth).to eq(2)
        expect(research.policy.only).to eq(Lain::Role::Catalog.fetch(:researcher).spawn_policy.only)
        expect(Lain.live(research.seam.holder).depth).to eq(1)
        expect(research.attenuates_from.names).not_to include("subagent", "run_skill")
        expect(research.seam.isolation).to be(build.role_spawn.seam.isolation)
        expect(issued(build).seam.isolation).not_to be(build.role_spawn.seam.isolation)
      end

      it "refuses the research child's spawn, while the orchestrator has room for a whole plan" do
        agent, build = wired
        invocation = Lain::Tool::Invocation.new(context: Lain::Session::Null.instance)

        result = agent.toolset.fetch("subagent").call({ "prompt" => "look", "role" => "researcher" }, invocation)

        blocks = wired_provider.requests[1].messages.flat_map { |message| message["content"] }
        refusal = blocks.find { |block| block.is_a?(Hash) && block["type"] == "tool_result" }
        expect(result).to be_ok
        expect(refusal["is_error"]).to be(true)
        expect(issued(build).budget.iterations).to eq(200)
      end
    end
  end

  # Where the run's handoff reaches the spawn lane: the ONE Leases this build
  # wraps the run's isolation in, so an unplaced role's child ends its lease
  # there. A researcher keeps a lease of its own, on either route.
  describe "the handback a child's lease ends in" do
    let(:provider) { Lain::Provider::Mock.new(responses: [text_response("done")]) }
    let(:parent) { -> { Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store) } }
    let(:handoff) { ToolsetBuildHandoff.new }

    it "ends a role-spawned child's lease in the run's handoff" do
      build = build_with(options, handback: Lain::CLI::Wiring::Handback.new(handoff:))
      build.build(recorder, ask_human:)

      build.role_spawn.call(:test_engineer, :fresh, "look")

      expect(handoff.reclaimed).to eq([Lain::Isolation::WorkerId.spawned(role: "test_engineer", ordinal: 1).to_s])
    end

    # Both children hold `bash`, and only a child that can run git is asked to
    # rebase its own work.
    it "syncs every child through the run's self-sync, which may ask only a child holding a shell" do
      sync = ToolsetBuildSync.new
      build = build_with(options, handback: Lain::CLI::Wiring::Handback.new(handoff:, sync:))
      build.build(recorder, ask_human:)

      build.role_spawn.call(:test_engineer, :fresh, "look")
      build.role_spawn.call(:dev, :fresh, "work")

      expect(sync.askable).to eq([[Lain::Isolation::WorkerId.spawned(role: "test_engineer", ordinal: 1).to_s, true],
                                  [Lain::Isolation::WorkerId.spawned(role: "dev", ordinal: 2).to_s, true]])
    end
  end

  # Every production spawner keeps an answer that stays over the ceiling in the
  # project's answers dir; a site that forgot the Answer would floor instead.
  describe "an answer whose summary stays over the ceiling" do
    let(:provider) do
      Lain::Provider::Mock.new(responses: [text_response("a" * 30_000), text_response("s" * 20_000)])
    end
    let(:answers) { Lain::Tool::Spill.home(Lain::Paths.new, root) }
    let(:invocation) { Lain::Tool::Invocation.new(context: Lain::Session::Null.instance) }

    def expect_spilled_into_answers(result)
      kept = result.content[%r{is in (/\S+?\.md)}, 1]
      expect(result.content).not_to include("answer, which could not be summarized")
      expect(kept).to start_with("#{answers}/")
      expect(File.size(kept)).to eq(30_000)
    end

    def orchestrator_over(build)
      build.epic_subagent(isolation: Lain::Isolation::Null.new, handoff: ToolsetBuildHandoff.new,
                          lane: "issue.demo.spill", issue_id: "spill", epic_slug: "demo")
    end

    after { FileUtils.rm_rf(Dir.glob(File.join(Lain::Paths.new.state_home, "research", "*"))) }

    it "spills through the chat's subagent tool" do
      full = toolset_build.build(recorder, ask_human:)

      expect_spilled_into_answers(full.fetch("subagent").call({ "prompt" => "look", "role" => "researcher" },
                                                              invocation))
    end

    it "spills through the role_spawn seam a @researcher fan-out reaches" do
      toolset_build.build(recorder, ask_human:)

      expect_spilled_into_answers(toolset_build.role_spawn.call(:researcher, :fresh, "look"))
    end

    it "spills through the issue orchestrator", :seam do
      toolset_build.build(recorder, ask_human:)

      expect_spilled_into_answers(orchestrator_over(toolset_build).run("plan it"))
    end

    it "spills through the spawner the orchestrator hands its dev children", :seam do
      toolset_build.build(recorder, ask_human:)

      dev = orchestrator_over(toolset_build).attenuates_from.fetch("subagent")["dev"]

      expect_spilled_into_answers(dev.run("implement it"))
    end
  end

  # Scenario: old spills are swept, and a command's output past the ceiling is kept
  describe "the spill a session's content tools keep an oversized result in" do
    let(:answers) { Lain::Tool::Spill.home(Lain::Paths.new, root) }

    it "keeps an oversized bash output in the project's answers dir" do
      full = toolset_build.build(recorder, ask_human:)
      result = full.fetch("bash").call({ "command" => "head -c 20000 /dev/zero | tr '\\0' x" },
                                       Lain::Tool::Invocation.new(tool_use_id: "tu_1"))
      kept = result.content[/the full output is at (\S+); read it/, 1]

      expect(kept).to start_with("#{answers}/")
      expect(File.size(kept)).to eq(20_000)
    ensure
      FileUtils.rm_f(kept) if kept
    end

    describe "the toolchain card a role child is told" do
      def project_with_toolchain
        Dir.mktmpdir do |home|
          paths = Lain::Paths.new(env: { "HOME" => home, "XDG_STATE_HOME" => File.join(home, "state"),
                                         "XDG_CONFIG_HOME" => File.join(home, "config") })
          root = File.join(home, "project")
          FileUtils.mkdir_p(File.join(root, ".lain"))
          File.write(File.join(root, ".lain", "config.rb"), "tests preset: :rspec\n")
          File.write(File.join(root, ".ruby-version"), "4.0.10\n")
          File.write(File.join(root, "Cargo.toml"), "[package]\nname = \"x\"\n")
          Lain::Project::Trust.for(project_dir: Lain::ProjectDir.new(root:, paths:), paths:).grant!
          yield root, paths
        end
      end

      # The board's own resolved layout, as the production board holds it, rather than a second read.
      def board_over(root, paths, sensitivity: SpecNulls::NoSwitchboard.sensitivity)
        layout = Lain::Config.test_layout(root:, paths:)
        run = Lain::Middleware::GuardTestLayout::Run.new(layout:, root:, file_facts: Lain::FileFacts::LIVE)
        inputs = SpecNulls::NoSwitchboard.guard_inputs.with(test_layout: run, sensitivity:)
        Class.new(SimpleDelegator) do
          define_method(:guard_inputs) { inputs }
          define_method(:sensitivity) { sensitivity }
        end.new(SpecNulls::NoSwitchboard)
      end

      def engineer_tails(root, paths, board)
        mock = Lain::Provider::Mock.new(responses: [text_response("one"), text_response("two")])
        build = build_with(options, root:, paths:, provider: mock, switchboard: -> { board },
                                    config: Lain::Config.load(paths:, root:))
        build.build(recorder, ask_human:)
        2.times { build.role_spawn.call(:test_engineer, :fresh, "go") }
        mock.requests.map { |request| request.system.last["text"] }
      end

      it "gives every spawn of a test_engineer the same card, naming ruby, cargo and the preset" do
        project_with_toolchain do |root, paths|
          first, second = engineer_tails(root, paths, board_over(root, paths))

          expect(first).to include("ruby 4.0.10", "cargo", "preset rspec")
          expect(first[/Toolchain.*?\n\n(?=Working)/m]).to eq(second[/Toolchain.*?\n\n(?=Working)/m])
        end
      end

      it "leaves a file the sensitivity policy withholds out of the card" do
        project_with_toolchain do |root, paths|
          rules = Lain::Sensitivity::Rules.new(gated: [".ruby-version"])
          sensitivity = Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: root, cwd: root, root:,
                                                                                         rules:))
          tail = engineer_tails(root, paths, board_over(root, paths, sensitivity:)).first

          expect(tail).to include("cargo")
          expect(tail).not_to include("4.0.10")
        end
      end
    end

    it "keeps an oversized web_fetch body in the project's answers dir" do
      allow(Addrinfo).to receive(:getaddrinfo).with("example.com", nil, nil, :STREAM)
                                              .and_return([Addrinfo.ip("93.184.216.34")])
      stub_request(:get, "https://example.com/big")
        .to_return(status: 200, headers: { "content-type" => "text/plain" }, body: "y" * 20_000)
      full = toolset_build.build(recorder, ask_human:)
      result = full.fetch("web_fetch").call({ "url" => "https://example.com/big" }, Lain::Tool::Invocation.new)
      kept = result.content[/the full output is at (\S+); read it/, 1]

      expect(kept).to start_with("#{answers}/")
      expect(File.size(kept)).to eq(20_000)
    ensure
      FileUtils.rm_f(kept) if kept
    end

    it "sweeps a spill 8 days old when the session's toolset is built" do
      FileUtils.mkdir_p(answers)
      old = File.join(answers, "toolset-build-spec-old.txt").tap { File.write(_1, "old") }
      File.utime(Time.now - (8 * 24 * 60 * 60), Time.now - (8 * 24 * 60 * 60), old)

      toolset_build.build(recorder, ask_human:)

      expect(File.exist?(old)).to be(false)
    ensure
      FileUtils.rm_f(old) if old
    end
  end
end
