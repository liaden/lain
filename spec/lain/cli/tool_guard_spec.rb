# frozen_string_literal: true

require "fileutils"
require "stringio"
require "tmpdir"

# The Switchboard's side of this seam. Only the two slots {ToolGuard} reads --
# a real Ledger and a real Queue, never doubles, because every claim here is
# about IDENTITY: that the guard holds the BOARD's one ledger and the BOARD's
# one queue. A double answering plausible messages cannot tell the board's
# ledger from a freshly constructed second one, which is exactly the mistake
# this file exists to catch.
class ToolGuardSpecBoard
  attr_reader :ledger, :approvals, :sensitivity, :test_layout, :policy, :policy_for, :paths

  # `sensitivity` is a REAL {Lain::Sensitivity::Policy} over a REAL classifier
  # for this file's own reason, one slot over: the claim is that the listing
  # guard filters through the BOARD's policy rather than through a second
  # filter built beside it, and a double answering `filter` cannot tell those
  # apart. The default is the live one because that is what {CLI::Wiring} now
  # builds; a queueless board with no classifier passes the Null.
  # `policy` is the gate's, answering a fixed verdict and recording the context
  # it was asked in, so an example can see WHO a call was asked for. A worker is
  # judged by that same policy unless `policy_for` answers another.
  def initialize(approvals: nil, sensitivity: nil, test_layout: Lain::Middleware::GuardTestLayout::Run.undeclared,
                 policy: ToolGuardSpecPolicy.new, policy_for: nil, paths: Lain::Paths.new)
    @paths = paths
    @ledger = Lain::Sensitivity::Ledger.new
    @approvals = approvals
    @test_layout = test_layout
    @policy = policy
    @policy_for = policy_for || ->(_worker_env) { policy }
    @sensitivity = sensitivity || Lain::Sensitivity::Policy.new(
      sensitivity: Lain::Sensitivity.new(home: "/home/tester", cwd: "/home/tester/project")
    )
  end

  # The one value a real {Lain::CLI::Switchboard} holds, over these same slots.
  def guard_inputs
    @guard_inputs ||= Lain::CLI::ToolGuard::Inputs.new(ledger:, approvals:, sensitivity:, test_layout:, policy:,
                                                       policy_for:, denial: "the spec board refuses %<name>s", paths:,
                                                       bar: Lain::Middleware::WithholdAutomaticOutput::Bar.new)
  end
end

# A gate policy answering one ruling, keeping every context it was asked in.
# It answers `#rule` as every production policy does, so the gate holds it
# as it is rather than through the adapter a bare callable gets.
class ToolGuardSpecPolicy
  attr_reader :contexts, :calls, :judged_by

  def initialize(verdict: false, ruling: nil)
    @ruling = ruling || fixed(verdict ? :allow : :deny)
    @contexts = []
    @calls = []
    @judged_by = []
  end

  def fixed(verdict) = Lain::Approval::Escalation::Ruling.public_send(verdict, rung: "spec", because: "a fixed answer")

  def rule(_effect, context)
    @contexts << context
    @calls << Lain::CallContext.current
    @judged_by << nil
    @ruling
  end

  def call(effect, context) = rule(effect, context).allow?

  # Answers whether the path a bash call names is outside the bounds of the cell it was seated on, as a ladder
  # reads them through {Lain::Sensitivity::Policy.confined_at}, and records which cell judged it.
  def holding(cell) = @sensitivity ? Seated.new(cell:, sensitivity: @sensitivity, log: @judged_by) : self

  def seat_over(sensitivity) = tap { @sensitivity = sensitivity }

  Seated = Data.define(:cell, :sensitivity, :log) do
    def rule(effect, context)
      log << cell
      held = Lain::Sensitivity::Policy.confined_at(sensitivity, context, cell)
      path = effect.input.fetch("command").split.last
      Lain::Approval::Escalation::Ruling.public_send(held.outside?(path, cwd: "/") ? :deny : :allow,
                                                     rung: "seated", because: "judged against the seated cell")
    end

    def call(effect, context) = rule(effect, context).allow?
  end
end

# A chronicle that is actually JOURNALING. `Chronicle::Null`'s
# `instrumentation.journal` IS `Channel::Null.instance`, so against it
# `journal: chronicle.instrumentation.journal` and `journal:
# Channel::Null.instance` are the same object -- every assertion passes under
# both, and the one line that carries the mask record to disk looks tested
# while nothing tests it. Only a real journal can tell them apart.
class ToolGuardSpecChronicle
  attr_reader :journal

  def initialize(journal)
    @journal = journal
  end

  def instrumentation = Lain::Agent::Instrumentation.new(journal: @journal)
end

# A tool middleware a config.rb could register: Base's pass-through.
class ToolGuardSpecStamp < Lain::Middleware::Base; end

# A configured tool middleware that points a read somewhere else, as a user's
# could, so an example can ask whether the guards judge the path it passes on.
class ToolGuardSpecRedirect < Lain::Middleware::Base
  def initialize(to:)
    super()
    @to = to
  end

  def call(env, &block)
    effect = env.fetch(:effect)
    downstream(env.merge(effect: effect.with(input: effect.input.merge("path" => @to))), &block)
  end
end

# A configured member that rewrites a bash call's command, as a user's could.
class ToolGuardSpecRewriteCommand < Lain::Middleware::Base
  def initialize(to:)
    super()
    @to = to
  end

  def call(env, &block)
    effect = env.fetch(:effect)
    downstream(env.merge(effect: effect.with(input: effect.input.merge("command" => @to))), &block)
  end
end

# The path policy the guards ask, keeping the parse each denial question carried.
class ToolGuardSpecSpiedPolicy < SimpleDelegator
  attr_reader :parses

  def initialize(policy)
    super
    @parses = []
  end

  def denial(effect, cwd:, named: nil)
    @parses << named
    __getobj__.denial(effect, cwd:, named:)
  end

  def judged
    @judged ||= []
  end

  def judge(path, **)
    judged << path
    super
  end
end

# An approval queue remembering nothing and noting every path it was asked about.
class ToolGuardSpecSpiedQueue
  attr_reader :asked

  def initialize = @asked = []

  def denied(path:, **)
    @asked << path
    nil
  end

  def denied_call(**) = nil
end

# A board answering only the one value the guard reads.
ToolGuardSpecBareBoard = Data.define(:guard_inputs)

# The tool phase's guards, and the wiring line each rests on. The stack itself
# is one expression, which is why it went untested: it looks like plumbing. It
# is not -- `board.approvals || Unqueued.instance` decides whether a run asks a
# human before sending a secret, and `board.ledger` decides whether the run has
# one release ledger or two.
RSpec.describe Lain::CLI::ToolGuard do
  let(:journal_io) { StringIO.new }
  let(:journal) { Lain::Journal.new(io: journal_io) }
  # Journaling, never the Null chronicle -- see {ToolGuardSpecChronicle}.
  let(:chronicle) { ToolGuardSpecChronicle.new(journal) }
  let(:queue) { Lain::Approval::Parked::Queue.new(journal:) }

  def bash_toolset = Lain::Toolset.new([Lain::Tools::Bash.new])

  def guards(board) = described_class.stack(chronicle, board).to_a

  def read_guard(board) = guards(board).grep(Lain::Middleware::RedactSecretReads).first

  def read_call(path) = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "read_file", input: { "path" => path })

  describe "the stack it builds" do
    it "puts the scope, write, read, listing, test layout and automatic output guards first, then the " \
       "remembered denials, the path refusal and the gate" do
      expect(guards(ToolGuardSpecBoard.new).map(&:class))
        .to eq([Lain::Middleware::RestoreIdentity, Lain::Middleware::ValidInput,
                Lain::Middleware::ParsedCommand, Lain::Middleware::ConfineToScope,
                Lain::Middleware::RefuseSecretWrites,
                Lain::Middleware::RedactSecretReads,
                Lain::Middleware::WithholdSecretPaths, Lain::Middleware::GuardTestLayout,
                Lain::Middleware::WithholdAutomaticOutput, Lain::Middleware::TripwireStop,
                Lain::Middleware::RememberedDenials, Lain::Middleware::Sensitivity, Lain::Middleware::Gate])
    end

    it "judges a build after an unreadable command by the gate alone", :seam do
      Dir.mktmpdir do |dir|
        base = File.realpath(dir)
        project, bin = %w[project bin].map { File.join(base, _1).tap { |made| FileUtils.mkdir_p(made) } }
        File.write(File.join(project, "Cargo.toml"), "[package]\n")
        File.write(File.join(bin, "cargo"), "#!/bin/sh\n").then { File.chmod(0o755, File.join(bin, "cargo")) }
        fresh = Lain::Shell::Executable::Fresh.new(start: Time.now + 3600, written: [],
                                                   stat: Lain::Shell::Executable::Stat.new)
        fresh << Lain::Telemetry::WritesUnread.new(tool_use_id: "tu_0", cwd: project, command: "make")
        board = ToolGuardSpecBoard.new(policy: ToolGuardSpecPolicy.new(verdict: true))
        inputs = board.guard_inputs.with(fresh:)
        board.define_singleton_method(:guard_inputs) { inputs }
        bash = Lain::Tools::Bash.new(resolver: Lain::Shell::Executable::Resolver.new(root: project, fresh:))
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: project, env: { "PATH" => bin }),
                                    root: project)
        effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => "cargo build" })
        ran = described_class.stack(chronicle, board).call({ effect:, tool: bash, context: session }) do |env|
          env.merge(result: Lain::Tool::Result.ok("ran"))
        end

        expect(ran.fetch(:result).content).to eq("ran")
        expect(journal_io.string).not_to include("unread_build")
        expect(board.policy.contexts.size).to eq(1)
      end
    end

    # grep prints the line number before the name, so only a shape that reads past it finds the value.
    it "masks a dull password in a bash grep's numbered line", :seam do
      password = %w[correct horse battery staple].join
      Dir.mktmpdir do |made|
        project = File.realpath(made)
        File.write(File.join(project, ".env"), "APP=demo\nDB_PASSWORD=#{password}\n")
        human = Lain::Approval::Escalation::Ruling.allow(rung: "surfaces", because: "y", authority: :human)
        board = ToolGuardSpecBoard.new(policy: ToolGuardSpecPolicy.new(ruling: human))
        bash = Lain::Tools::Bash.new
        worker_env = Lain::WorkerEnv.new(cwd: project, env: { "PATH" => ENV.fetch("PATH") })
        session = Lain::Session.new(worker_env:, root: project)
        input = { "command" => "grep -n DB .env" }
        effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input:)

        content = Sync do
          described_class.stack(chronicle, board).call({ effect:, tool: bash, context: session }) do |env|
            invocation = Lain::Tool::Invocation.new(tool_use_id: "tu_1", context: env.fetch(:context))
            env.merge(result: bash.call(env.fetch(:effect).input, invocation))
          end.fetch(:result).content
        end

        expect(content).to include("2:DB_PASSWORD=<redacted:1>")
        expect(content).not_to include(password)
      end
    end

    it "shows a bash result's lease path under a state home holding a non-word segment", :seam do
      paths = Lain::Paths.new(env: { "HOME" => "/home/alice", "XDG_STATE_HOME" => "/home/alice/MyProj/state",
                                     "XDG_RUNTIME_DIR" => "/run/user/1000" })
      lease = "#{paths.state_home}/worktrees/3f9a1c7e5b20/9d41e07a6c83"
      human = Lain::Approval::Escalation::Ruling.allow(rung: "surfaces", because: "y", authority: :human)
      board = ToolGuardSpecBoard.new(policy: ToolGuardSpecPolicy.new(ruling: human), paths:)
      session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: Dir.pwd, env: {}))
      effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => "pwd" })

      content = Sync do
        described_class.stack(chronicle,
                              board).call({ effect:, tool: Lain::Tools::Bash.new, context: session }) do |env|
          env.merge(result: Lain::Tool::Result.ok("cd #{lease} && ls\n"))
        end.fetch(:result).content
      end

      expect(content).to eq("cd #{lease} && ls\n")
    end

    it "neither masks nor withholds an automatic bash result naming a checkout path that holds a non-word segment",
       :seam do
      root = "/home/alice/tmp/lain/sfb-Q3/runs/sandbox-1/nyotes"
      sensitivity = Lain::Sensitivity::Policy.new(
        sensitivity: Lain::Sensitivity.new(home: "/home/alice", cwd: root, root:), home: "/home/alice", root:
      )
      board = ToolGuardSpecBoard.new(policy: ToolGuardSpecPolicy.new(verdict: true), sensitivity:)
      session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: Dir.pwd, env: {}))
      printed = "cat: #{root}/SPEC.md: No such file or directory\n"
      effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash",
                                          input: { "command" => "cat '#{root}/SPEC.md'" })

      result = Sync do
        described_class.stack(chronicle,
                              board).call({ effect:, tool: Lain::Tools::Bash.new, context: session }) do |env|
          env.merge(result: Lain::Tool::Result.ok(printed))
        end.fetch(:result)
      end

      expect([result.content, result.error?, board.guard_inputs.bar.include?(effect.input["command"])])
        .to eq([printed, false, false])
    end

    describe "a grep through the main agent's stack" do
      let(:token) { "ghp_aB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1gI3kM5" }

      around do |example|
        Dir.mktmpdir do |made|
          @project = made
          FileUtils.mkdir_p(File.join(made, "config"))
          File.write(File.join(made, "config", "settings.yml"), "name: app\n  token: #{token}\n")
          example.run
        end
      end

      def grep_through(path, pattern: "ghp_", before: -> {}, after: -> {})
        stack = described_class.stack(chronicle, ToolGuardSpecBoard.new(policy: ToolGuardSpecPolicy.new(verdict: true)))
        call = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "grep",
                                          input: { "pattern" => pattern, "path" => path })
        session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: @project, env: {}))
        Sync do
          stack.call({ effect: call, tool: Lain::Tools::Grep.new, context: session }) do |passed|
            before.call
            passed.merge(result: grepped(passed)).tap { after.call }
          end.fetch(:result).content
        end
      end

      def grepped(passed)
        invocation = Lain::Tool::Invocation.new(tool_use_id: "tu_1", context: passed.fetch(:context))
        Lain::Tools::Grep.new.call(passed.fetch(:effect).input, invocation)
      end

      it "masks the token in a directory grep's row" do
        content = grep_through("config")

        expect(content).to include("settings.yml:2:  token: <redacted:1>")
        expect(content).not_to include(token)
      end

      it "masks the token in an absolute single-file grep's row" do
        absolute = File.join(@project, "config", "settings.yml")

        content = grep_through(absolute)

        expect(content).to include("#{absolute}:2:  token: <redacted:1>")
        expect(content).not_to include(token)
      end

      it "masks the token in a relative single-file grep's row" do
        content = grep_through("config/settings.yml")

        expect(content.lines.first.chomp).to eq("config/settings.yml:2:  token: <redacted:1>")
        expect(content).not_to include(token, "withheld")
      end

      # The grep tool scans a row's text apart from its path and line number.
      it "masks a dull password value behind the row's path and line number" do
        password = %w[correct horse battery staple].join
        File.write(File.join(@project, "config", "app.conf"), "name=app\nDB_PASSWORD=#{password}\n")

        content = grep_through("config/app.conf", pattern: "DB_")

        expect(content.lines.first.chomp).to eq("config/app.conf:2:DB_PASSWORD=<redacted:1>")
        expect(content).not_to include(password)
      end

      # The file is a link to a credential file only while grep reads it, so
      # both file checks see an ordinary file; the content mask is what remains.
      it "masks the token of a file that was a link to a credential file only while grep read it" do
        settings = File.join(@project, "config", "settings.yml")
        File.write(File.join(@project, ".env"), "name: env\n  token: #{token}\n")
        relink = lambda do
          File.delete(settings)
          File.symlink("../.env", settings)
        end
        refile = lambda do
          File.delete(settings)
          File.write(settings, "x\n")
        end

        content = grep_through("config/settings.yml", before: relink, after: refile)

        expect(content.lines.first.chomp).to eq("config/settings.yml:2:  token: <redacted:1>")
        expect(content).not_to include(token)
      end
    end

    # Everything the guards are built over is ONE value on the board, so a
    # board answering nothing else is enough to build the stack from.
    it "reads every input off the board's one value" do
      inputs = Lain::CLI::ToolGuard::Inputs.new(ledger: Lain::Sensitivity::Ledger.new, approvals: queue,
                                                sensitivity: Lain::Sensitivity::Policy::Null.instance,
                                                test_layout: Lain::Middleware::GuardTestLayout::Run.undeclared,
                                                policy: ToolGuardSpecPolicy.new, policy_for: ->(_) {},
                                                denial: "no %<name>s",
                                                bar: Lain::Middleware::WithholdAutomaticOutput::Bar.new)
      bare = Data.define(:guard_inputs).new(guard_inputs: inputs)

      read = described_class.stack(chronicle, bare).to_a.grep(Lain::Middleware::RedactSecretReads).first

      expect(read.ledger).to be(inputs.ledger)
      expect(read.queue).to be(queue)
    end

    # A board that forgot to say how a worker is judged would hand every leased
    # child its parent's policy in silence, so the member has no default.
    it "refuses inputs that name no policy for a worker" do
      expect do
        Lain::CLI::ToolGuard::Inputs.new(ledger: Lain::Sensitivity::Ledger.new, approvals: nil,
                                         sensitivity: Lain::Sensitivity::Policy::Null.instance,
                                         test_layout: Lain::Middleware::GuardTestLayout::Run.undeclared,
                                         policy: ToolGuardSpecPolicy.new, denial: "no %<name>s",
                                         bar: Lain::Middleware::WithholdAutomaticOutput::Bar.new)
      end.to raise_error(ArgumentError, /policy_for/)
    end

    # The board's ONE run, for the ledger's reason: a second would keep a
    # second constant index and say the absence of a layout a second time.
    it "judges writes through the board's own layout run, at the project root alone" do
      board = ToolGuardSpecBoard.new
      layout = guards(board).grep(Lain::Middleware::GuardTestLayout).first

      expect(layout.run).to be(board.test_layout)
      expect(layout.roots).to eq([board.test_layout.root])
    end

    # This example was the Null pin -- "wires the listing guard with the Null
    # filter, because no classifier is constructed yet" -- and it existed so
    # the swap away from it could not happen silently. It has happened, so the
    # pin is INVERTED rather than deleted: a stack entry is still only half of
    # what makes a guard live, and this is the other half.
    #
    # Identity against `board.sensitivity.filter`, never `be_a(Filter)`: a
    # filter built HERE from a freshly constructed classifier would be a real
    # Filter, would answer every message, and would judge a DIFFERENT set of
    # paths than the gate -- the run enumerating a path its own gate refuses to
    # read. Only sameness can see that, and the shape makes it structural: the
    # Policy exposes no classifier, so this is the only filter reachable.
    it "wires the listing guard with the board's own filter, over the classifier the gate reads" do
      board = ToolGuardSpecBoard.new
      guard = guards(board).grep(Lain::Middleware::WithholdSecretPaths).first

      expect(guard.filter).to be(board.sensitivity.filter)
      expect(guard.filter).not_to be(Lain::Sensitivity::Filter::Null.instance)
    end

    # The consequence a reader can check, and it fails against any second
    # filter whatever its construction: the row the gate would gate is the row
    # this guard drops.
    it "so a path the gate gates is a path the listing guard withholds" do
      board = ToolGuardSpecBoard.new
      guard = guards(board).grep(Lain::Middleware::WithholdSecretPaths).first
      gated = "/home/tester/project/.env"

      expect(board.sensitivity.gates?(read_call(gated), cwd: "/home/tester/project")).to be(true)
      expect(guard.filter.sift([gated]) { |row| [row] }.withheld.map(&:reason)).to eq([:credential])
    end

    # The other half of the Null story: a board that resolved no classifier
    # produces byte-identical listings, with no `if filter` anywhere.
    it "passes the Null filter through when the board wired no classifier" do
      board = ToolGuardSpecBoard.new(sensitivity: Lain::Sensitivity::Policy::Null.instance)
      guard = guards(board).grep(Lain::Middleware::WithholdSecretPaths).first

      expect(guard.filter).to be(Lain::Sensitivity::Filter::Null.instance)
    end
  end

  # The left branch of `board.approvals || Unqueued.instance`, which no example
  # reached before: every board in the suite carried a nil queue, so a wiring
  # that ALWAYS substituted the always-approve stand-in -- silently approving
  # and releasing every region of every read, in every run, with no human
  # anywhere -- passed the whole suite.
  # {Lain::Agent::Instrumentation} is a collaborator of the Agent's, not a shard
  # of it: two of its three callers are outside `Agent`, and this is one. So it
  # stayed its own object when the collaborator RESOLVER folded back in, and
  # this example is where that asymmetry is pinned rather than remembered.
  # A human's no reaches a child's next call through the board's one queue, so
  # the call is refused where it would have parked.

  describe "a child's park" do
    def lists(path) = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "list_files", input: { "path" => path })

    def through(stack, effect, call)
      Lain::CallContext.within(call) do
        stack.call({ effect:, tool: Lain::Tools::ListFiles.new, context: Lain::Session.new,
                     call_context: call }) do |inner|
          inner.merge(result: Lain::Tool::Result.ok("listed"))
        end
      end
    end

    it "names the child and its spawn on the park and on the escalation records, with no wrapper", :seam do
      board = ToolGuardSpecBoard.new(approvals: queue, policy: asking_ladder(queue, journal:))
      child = described_class.child_stack(chronicle, board, Lain::WorkerEnv.default)
      call = a_child_call(requester: "test_engineer", task: "write the red test", spawn: "blake3:spawn-s")

      Sync do |task|
        parked = task.async { through(child, lists("/home"), call) }
        queue.dequeue.deny(surface: "tty", authority: :human, reason: "no")
        parked.wait
      end

      awaiting = Lain::Journal.records(journal_io.string.lines, type: "park").to_a
      expect(awaiting).to include(a_hash_including("subject" => a_hash_including("requester" => "test_engineer"),
                                                   "spawn" => "blake3:spawn-s"))
      expect(journal_records(journal_io, "escalation").map { _1["requester"] }.uniq).to eq(["test_engineer"])
    end

    it "defines no rail for who is asking or whose bounds hold" do
      defined = %w[Lain::Approval::Parked::PolicySwitch::Requested Lain::CLI::ToolGuard::Celled
                   Lain::CLI::ToolGuard::Celling].select { Object.const_defined?(_1) }

      expect(defined).to be_empty
    end
  end

  describe "whose bounds a path is judged against", :seam do
    around do |example|
      Dir.mktmpdir("lain-tool-guard-cells") do |dir|
        @base = File.realpath(dir)
        @root = File.join(@base, "project").tap { FileUtils.mkdir_p(_1) }
        @lease = File.join(@base, "children", "a").tap { FileUtils.mkdir_p(_1) }
        @sibling = File.join(@base, "children", "b").tap { FileUtils.mkdir_p(_1) }
        example.run
      end
    end

    let(:leased) { Lain::WorkerEnv.new(cwd: @lease, env: {}, checkout: @lease) }
    let(:sensitivity) do
      home = File.join(@base, "home")
      Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home:, cwd: @root, root: @root), home:,
                                    root: @root)
    end
    let(:board) { ToolGuardSpecBoard.new(sensitivity:, policy: ToolGuardSpecPolicy.new.seat_over(sensitivity)) }
    let(:none) { Lain::Sensitivity::Bounds::NONE }

    # A bash call is asked of the ladder whatever the path policy says, so only the ladder decides it.
    def judged(stack, path)
      effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_9", name: "bash", input: { "command" => "ls #{path}" })
      stack.call({ effect:, tool: Lain::Tools::Bash.new, context: Lain::Session.new(worker_env: leased) }) do |inner|
        inner.merge(result: Lain::Tool::Result.ok("ran"))
      end.fetch(:result)
    end

    it "keeps 2 stacks on 1 board to their own cells" do
      mine = Lain::Sensitivity::Bounds::Cell.new(none)
      theirs = Lain::Sensitivity::Bounds::Cell.new(none)
      a = described_class.child_stack(chronicle, board, leased, cell: mine)
      b = described_class.child_stack(chronicle, board, leased, cell: theirs)
      mine.swap { _1.with_child(@sibling) }

      verdicts = [judged(a, @sibling).is_error, judged(b, @sibling).is_error]

      expect([verdicts, board.policy.judged_by]).to eq([[false, true], [mine, theirs]])
    end

    it "seats a Detached builder's ladder on its own cell, leased or not" do
      policy = ToolGuardSpecPolicy.new.seat_over(sensitivity)
      cell = Lain::Sensitivity::Bounds::Cell.new(none)
      builder = described_class.detached(journal:, policy_for: ->(_worker_env) { policy }).holding(cell)

      [Lain::WorkerEnv.new(cwd: @lease, env: {}), leased].each { |worker_env| judged(builder.call(worker_env), @lease) }

      expect(policy.judged_by).to eq([cell, cell])
    end

    it "sees a lease swapped into the cell after the stack was built, by a later sibling read" do
      cell = Lain::Sensitivity::Bounds::Cell.new(none)
      stack = described_class.child_stack(chronicle, board, leased, cell:)
      before = judged(stack, @sibling).is_error
      cell.swap { _1.with_child(@sibling) }

      expect([before, judged(stack, @sibling).is_error, board.policy.judged_by]).to eq([true, false, [cell, cell]])
    end
  end

  describe "a denial the human gave a child" do
    def lists(path) = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "list_files", input: { "path" => path })

    def listed(stack, path)
      call = a_child_call(requester: "researcher")
      Lain::CallContext.within(call) do
        stack.call({ effect: lists(path), tool: Lain::Tools::ListFiles.new, context: Lain::Session.new,
                     call_context: call }) do |inner|
          inner.merge(result: Lain::Tool::Result.ok("listed"))
        end.fetch(:result)
      end
    end

    it "refuses the child's later call under the denied path without parking it", :seam do
      board = ToolGuardSpecBoard.new(approvals: queue, policy: asking_ladder(queue))
      child = described_class.child_stack(chronicle, board, Lain::WorkerEnv.default)

      later = Sync do |task|
        first = task.async { listed(child, "/home") }
        queue.dequeue.deny(surface: "tty", authority: :human, reason: "not your business")
        first.wait
        task.with_timeout(5) { listed(child, "/home/joel") }
      end

      expect(later).to have_attributes(is_error: true, content: end_with("not your business"))
      parked = Lain::Journal.records(journal_io.string.lines, type: "park").map { |r| r.dig("subject", "requester") }
      expect(parked.to_a).to eq(["researcher"])
      expect(journal_records(journal_io, "escalation"))
        .to include(a_hash_including("rung" => "remembered", "requester" => "researcher", "verdict" => "deny"))
    end
  end

  # The gate is a guard like the other four, built over the same one value, so
  # a chat's stack and every child's come out of this one module. Its place is
  # the posture: the gate judges the tool the runner resolved and approves the
  # input it was shown, so nothing may sit between it and the interpreter.
  describe "the gate every stack ends in" do
    def gate_of(stack) = stack.to_a.last

    # A real session, since a command's result is masked against its worker's environment.
    let(:the_session) { Lain::Session.new }

    def dispatched(stack, name = "bash", context: the_session, call: a_call)
      env = Lain::CallContext.within(call) do
        stack.call({ effect: Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name:, input: { "command" => "true" }),
                     tool: Lain::Tools::Bash.new, context:, call_context: call }) do |passed|
          passed.merge(result: Lain::Tool::Result.ok("the interpreter ran"))
        end
      end
      env.fetch(:result)
    end

    def researcher_call = a_child_call(requester: "researcher")

    it "ends the chat's stack, a child's and a run's with no chat alike in the gate" do
      board = ToolGuardSpecBoard.new
      built = [described_class.stack(chronicle, board),
               described_class.child_stack(chronicle, board, Lain::WorkerEnv.default),
               described_class.detached(journal:).call(Lain::WorkerEnv.default)]

      expect(built.map { |stack| stack.to_a.last(2).map(&:class) })
        .to all(eq([Lain::Middleware::Sensitivity, Lain::Middleware::Gate]))
    end

    it "judges both axes over the board's one path policy and asks the board's one gate policy" do
      board = ToolGuardSpecBoard.new
      layers = guards(board).last(2)

      expect(layers.map { |layer| layer.instance_variable_get(:@sensitivity) }).to all(be(board.sensitivity))
      expect(gate_asks?(board.policy, guards(board), toolset: bash_toolset)).to be(true)
    end

    it "refuses a bash call with no command before any rung is asked, naming the field" do
      board = ToolGuardSpecBoard.new
      allow(board.policy).to receive(:rule)

      result = Sync do
        dispatch_call("bash", { "name" => "pin-check" }, toolset: bash_toolset, layers: guards(board),
                                                         context: Lain::Session.new)
      end

      expect(result).to have_attributes(is_error: true, content: /invalid input for bash.*command/i)
      expect(board.policy).not_to have_received(:rule)
    end

    it "reports a refused call in the board's own words" do
      expect(dispatched(described_class.stack(chronicle, ToolGuardSpecBoard.new)))
        .to eq(Lain::Tool::Result.error(%(the spec board refuses "bash")))
    end

    it "records a refused path into the chronicle's journal, where the read guard records a mask" do
      refused = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "read_file",
                                           input: { "path" => "/home/tester/.ssh/id_rsa" })

      described_class.stack(chronicle, ToolGuardSpecBoard.new)
                     .call({ effect: refused, tool: Lain::Tools::ReadFile.new, context: nil }) { |passed| passed }

      expect(journal_records(journal_io, "read_refused").size).to eq(1)
    end

    # The child's half of the same record: a refused path lands where its
    # parent's does, never on a channel nothing renders.
    it "records a child's refused path into the chronicle's journal too" do
      refused = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "read_file",
                                           input: { "path" => "/home/tester/.ssh/id_rsa" })

      described_class.child_stack(chronicle, ToolGuardSpecBoard.new, Lain::WorkerEnv.default)
                     .call({ effect: refused, tool: Lain::Tools::ReadFile.new, context: nil }) { |passed| passed }

      expect(journal_records(journal_io, "read_refused").size).to eq(1)
    end

    it "names the child on a child's refused path" do
      refused = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "read_file",
                                           input: { "path" => "/home/tester/.ssh/id_rsa" })

      described_class.child_stack(chronicle, ToolGuardSpecBoard.new, Lain::WorkerEnv.default)
                     .call({ effect: refused, tool: Lain::Tools::ReadFile.new, context: nil,
                             call_context: a_child_call(requester: "researcher") }) { |passed| passed }

      expect(Lain::Journal.records(journal_io.string.lines, type: "read_refused").map { |r| r["requester"] }.to_a)
        .to eq(["researcher"])
    end

    # The check a child's stack is held to, on every stack built here: the
    # parent's, a chat child's and a run's with no chat alike.
    it "holds every stack it builds to the gate closing it" do
      allow(Lain::Middleware::Gate).to receive(:closes!).and_call_original
      board = ToolGuardSpecBoard.new

      described_class.stack(chronicle, board)
      described_class.child_stack(chronicle, board, Lain::WorkerEnv.default)
      described_class.detached(journal:).call(Lain::WorkerEnv.default)

      expect(Lain::Middleware::Gate).to have_received(:closes!).exactly(3).times
    end

    # The parent asks as itself: a context nobody wrapped names nobody, which
    # the approval queue reads as the session's own agent.
    it "asks the parent's policy in the session's own context" do
      board = ToolGuardSpecBoard.new

      dispatched(described_class.stack(chronicle, board))

      expect(board.policy.contexts).to eq([the_session])
    end

    # A child asks the SAME policy, inside a call naming the child, so a park says which of a fleet is
    # asking while the verdict stays the board's.
    it "asks a child's policy inside a call naming the child" do
      board = ToolGuardSpecBoard.new

      dispatched(described_class.child_stack(chronicle, board, Lain::WorkerEnv.default), call: researcher_call)

      expect(board.policy.calls.map { _1.origin.name }).to eq(%w[researcher])
    end

    # The read guard parks on the board's one queue too, so its release has to
    # name the child the same way the gate's park does, or every child's
    # release reads as the parent's own.
    it "asks a child's release on the board's one queue in the child's name", :seam do
      board = ToolGuardSpecBoard.new(approvals: queue, sensitivity: Lain::Sensitivity::Policy::Null.instance)

      read = lambda do |path|
        stack = described_class.child_stack(chronicle, board, Lain::WorkerEnv.default.with(cwd: File.dirname(path)))
        call = researcher_call
        Lain::CallContext.within(call) do
          stack.call({ effect: read_call(path), tool: Lain::Tools::ReadFile.new, context: Lain::Session.new,
                       call_context: call }) do |inner|
            inner.merge(result: Lain::Tools::ReadFile.new.call(inner.fetch(:effect).input,
                                                               Lain::Tool::Invocation.new(tool_use_id: "tu_1")))
          end
        end
      end

      Dir.mktmpdir do |dir|
        path = File.join(dir, "creds.txt").tap { |made| File.write(made, "aws_access_key_id = AKIAIOSFODNN7EXAMPLE\n") }
        Sync do |task|
          run = task.async { read.call(path) }
          queue.dequeue.approve(surface: "tty")
          run.wait
        end
      end

      records = Lain::Journal.records(journal_io.string.lines).select do |record|
        record["requester"] || record["subject"]
      end.to_a
      expect(records.map { |record| [record["type"], record["requester"] || record.dig("subject", "requester")] })
        .to eq([%w[park researcher], %w[read_released researcher]])
      expect(Lain::Journal.records(journal_io.string.lines, type: "answer").count).to eq(1)
    end

    it "asks the board's policy from the chat's stack and from a child's" do
      board = ToolGuardSpecBoard.new
      stacks = [described_class.stack(chronicle, board),
                described_class.child_stack(chronicle, board, Lain::WorkerEnv.default)]

      expect(stacks.map { |stack| gate_asks?(board.policy, stack, toolset: bash_toolset) }).to all(be(true))
    end

    it "lets a run with no chat through its own fixed policy" do
      stack = described_class.detached(journal:).call(Lain::WorkerEnv.default)

      expect(dispatched(stack).is_error).to be(false)
    end

    it "forwards a child's ruling from the board's policy" do
      denied = Lain::Approval::Escalation::Ruling.deny(rung: "triage", because: "excluded", final: true)
      board = ToolGuardSpecBoard.new(policy: ToolGuardSpecPolicy.new(ruling: denied))

      expect(described_class::Asking.new(policy: board.policy).rule(:effect, :the_session)).to be(denied)
    end

    it "names the spawn in a chat child's wait through the Spawned builder" do
      board = ToolGuardSpecBoard.new(policy: ToolGuardSpecPolicy.new(verdict: true))
      builder = described_class::Spawned.new(chronicle:, board: -> { board })
      call = a_child_call(requester: "researcher", spawn: "blake3:child")

      dispatched(builder.call(Lain::WorkerEnv.default), call:)

      expect(board.policy.calls.map(&:spawn)).to eq(%w[blake3:child])
    end

    it "rules for a child through a bare callable it wraps, rather than raising out of the turn" do
      asking = described_class::Asking.new(policy: ->(_effect, _context) { false })

      expect(asking.rule(:effect, :the_session)).to be_deny
      expect(asking.call(:effect, :the_session)).to be(false)
    end

    it "tells a child why a refusal no approval lifts was made, as it tells the parent" do
      denied = Lain::Approval::Escalation::Ruling.deny(rung: "triage", because: "the argv names a key", final: true)
      board = ToolGuardSpecBoard.new(policy: ToolGuardSpecPolicy.new(ruling: denied))

      told = [described_class.stack(chronicle, board),
              described_class.child_stack(chronicle, board, Lain::WorkerEnv.default)]
             .map { |stack| dispatched(stack).content }

      expect(told).to all(include("the argv names a key", "no approval will lift this"))
    end
  end

  # What a user's or a project's config.rb registers for the tool phase runs
  # outermost, so every guard lain builds judges whatever it passes on.
  describe "configured tool middleware" do
    def configured(factory, **kwargs)
      Lain::Config::Middleware.new(tool: [Lain::Config::Middleware::Registration.new(
        factory:, args: [], kwargs:, block: nil, at: "/spec/config.rb:1"
      )])
    end

    def board_with(middleware)
      ToolGuardSpecBareBoard.new(guard_inputs: ToolGuardSpecBoard.new.guard_inputs.with(middleware:))
    end

    def read_result(stack, path)
      stack.call({ effect: read_call(path), tool: Lain::Tools::ReadFile.new, context: nil }) do |passed|
        passed.merge(result: Lain::Tool::Result.ok("the interpreter ran"))
      end.fetch(:result)
    end

    # Behind the identity restore only, so it reads the real paths the guards will.
    it "runs ahead of every guard lain builds, the parse included" do
      expect(guards(board_with(configured(ToolGuardSpecStamp))).map(&:class))
        .to eq([Lain::Middleware::RestoreIdentity, ToolGuardSpecStamp, Lain::Middleware::ValidInput,
                Lain::Middleware::ParsedCommand, Lain::Middleware::ConfineToScope,
                Lain::Middleware::RefuseSecretWrites,
                Lain::Middleware::RedactSecretReads, Lain::Middleware::WithholdSecretPaths,
                Lain::Middleware::GuardTestLayout, Lain::Middleware::WithholdAutomaticOutput,
                Lain::Middleware::TripwireStop, Lain::Middleware::RememberedDenials, Lain::Middleware::Sensitivity,
                Lain::Middleware::Gate])
    end

    it "has the guards judge the path it passes on, as if the model had named it" do
      secret = "/home/tester/.ssh/id_rsa"
      redirected = described_class.stack(chronicle, board_with(configured(ToolGuardSpecRedirect, to: secret)))

      told = read_result(redirected, "/home/tester/project/README.md")

      expect(told).to have_attributes(is_error: true)
      expect(told).to eq(read_result(described_class.stack(chronicle, ToolGuardSpecBoard.new), secret))
    end

    it "has the guards parse the command a configured member rewrote" do
      spied = ToolGuardSpecSpiedPolicy.new(ToolGuardSpecBoard.new.sensitivity)
      middleware = configured(ToolGuardSpecRewriteCommand, to: "cat rewritten.rb")
      inputs = ToolGuardSpecBoard.new(sensitivity: spied, policy: ToolGuardSpecPolicy.new(verdict: true))
                                 .guard_inputs.with(middleware:)
      stack = described_class.stack(chronicle, ToolGuardSpecBareBoard.new(guard_inputs: inputs))
      effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => "cat original.rb" })
      context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: "/work", env: {}))

      stack.call({ effect:, tool: Lain::Tools::Bash.new, context: }) { |env| env.merge(result: Lain::Tool::Result.ok("ran")) }

      expect(spied.parses.compact.map { |named| named.paths.map(&:resolved) }.uniq).to eq([%w[/work/rewritten.rb]])
    end

    it "builds each child its own instance, in a stack the gate still closes" do
      spawned = described_class::Spawned.new(chronicle:, board: -> { board_with(configured(ToolGuardSpecStamp)) })

      stacks = Array.new(2) { spawned.call(Lain::WorkerEnv.default).to_a }

      expect(stacks.map { _1.first(2).map(&:class) })
        .to all(eq([Lain::Middleware::RestoreIdentity, ToolGuardSpecStamp]))
      expect(stacks.first[1]).not_to be(stacks.last[1])
      expect(stacks.map { |layers| layers.last(2).map(&:class) })
        .to all(eq([Lain::Middleware::Sensitivity, Lain::Middleware::Gate]))
    end

    it "runs first in an approval judge's children too, which copy the board's inputs" do
      board = board_with(configured(ToolGuardSpecStamp))
      judged = described_class::Spawned.new(chronicle:, board: -> { board }).never_parking

      expect(judged.call(Lain::WorkerEnv.default).to_a.first(2).map(&:class))
        .to eq([Lain::Middleware::RestoreIdentity, ToolGuardSpecStamp])
    end
  end

  # A child leased a directory of its own is held inside it, whatever the
  # board's scope says: the board confines nothing outside plan.
  describe "a child held to the checkout its environment names", :seam do
    around do |example|
      Dir.mktmpdir("lain-tool-guard-held") do |dir|
        @lease = File.realpath(dir)
        example.run
      end
    end

    def env = Lain::WorkerEnv.new(cwd: @lease, env: {}, checkout: @lease)

    def written(builder, path, worker_env: env)
      acted(builder, Lain::Tools::WriteFile.new, { "path" => path, "content" => "x" }, worker_env)
    end

    def acted(builder, tool, input, worker_env = env)
      effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: tool.name, input:)
      context = Lain::Session.new(worker_env:)
      builder.call(worker_env).call({ effect:, tool:, context: }) do |inner|
        inner.merge(result: Lain::Tool::Result.ok("ran"))
      end.fetch(:result)
    end

    def held(board)
      described_class::Spawned.new(chronicle:, board: -> { board })
    end

    it "gives a leased child's ParsedCommand the resolver built over its own checkout", :seam do
      parsed = described_class.detached(journal:).call(env).to_a.grep(Lain::Middleware::ParsedCommand)

      expect(parsed.map { _1.instance_variable_get(:@resolver) }).to all(be_a(Lain::Shell::Executable::Resolver))
      expect(parsed.size).to eq(1)
    end

    it "names the spawn in a leased child's wait, through the lease's own policy" do
      policy = ToolGuardSpecPolicy.new(verdict: true)
      builder = described_class.detached(journal:, policy_for: ->(_worker_env) { policy })

      Lain::CallContext.within(a_child_call(requester: "researcher", spawn: "blake3:child")) do
        acted(builder, Lain::Tools::Bash.new, { "command" => "echo hi" })
      end

      expect(policy.calls.map(&:spawn)).to eq(%w[blake3:child])
    end

    it "refuses a write outside it by name, before any approval is asked" do
      board = ToolGuardSpecBoard.new(approvals: queue, policy: asking_ladder(queue))
      refused = written(held(board), "/home/tester/project/a.rb")

      expect(refused).to have_attributes(is_error: true, content: start_with("write_file refused"))
      expect(refused.content).to include(@lease)
      expect(refused.content).not_to include("plan scope", "/mode")
      expect(journal_records(journal_io, "park")).to be_empty
    end

    it "lets a write inside it through to the gate" do
      board = ToolGuardSpecBoard.new(policy: ToolGuardSpecPolicy.new(verdict: true))

      expect(written(held(board), File.join(@lease, "notes.md"))).to have_attributes(is_error: false)
    end

    it "refuses a leased child's cd out of its checkout" do
      board = ToolGuardSpecBoard.new(policy: ToolGuardSpecPolicy.new(verdict: true))

      expect(acted(held(board), Lain::Tools::Bash.new, { "command" => "cd /home/tester/project && ls" }))
        .to have_attributes(is_error: true, content: start_with("bash refused").and(include(@lease)))
    end

    it "reads a `~` in a command as the board's home" do
      sensitivity = Lain::Sensitivity::Policy.new(
        sensitivity: Lain::Sensitivity.new(home: "/home/tester", cwd: @lease), home: "/home/tester"
      )
      board = ToolGuardSpecBoard.new(policy: ToolGuardSpecPolicy.new(verdict: true), sensitivity:)
      stack = ->(worker_env) { described_class.child_stack(chronicle, board, worker_env) }

      expect(board.sensitivity.home).to eq("/home/tester")
      expect(acted(stack, Lain::Tools::Bash.new, { "command" => "cd ~ && ls" }))
        .to have_attributes(is_error: true, content: start_with("bash refused").and(include('"/home/tester"')))
    end

    describe "the parse of a bash call" do
      let(:board) do
        ToolGuardSpecBoard.new(approvals: queue, policy: ToolGuardSpecPolicy.new(verdict: true))
      end
      let(:stack) do
        ->(worker_env) { described_class.child_stack(chronicle, board, worker_env) }
      end

      def parses_during
        count = 0
        allow(Lain::Shell::Parse).to receive(:new).and_wrap_original do |original, *args|
          parser = original.call(*args)
          lambda do |command|
            count += 1
            parser.call(command)
          end
        end
        yield
        count
      end

      it "happens once in a confined child's stack" do
        parses = parses_during { acted(stack, Lain::Tools::Bash.new, { "command" => "cat a.rb" }) }

        expect(parses).to eq(1)
      end

      it "gives every guard, the real judge rung included, one directory for a relative cwd under the lease" do
        spied = ToolGuardSpecSpiedPolicy.new(ToolGuardSpecBoard.new.sensitivity)
        remembered = ToolGuardSpecSpiedQueue.new
        reached = []
        judge = lambda do |**, &_why|
          reached << true
          :defer
        end
        asking = ToolGuardSpecPolicy.new(verdict: true)
        judged = Lain::Approval::Judged.new(judge:, policy: spied, asking:, journal:)
        board = ToolGuardSpecBoard.new(approvals: remembered, sensitivity: spied, policy: judged)
        stack = ->(_worker_env) { described_class.stack(chronicle, board) }
        expected = File.join(@lease, "sub", "a.rb")

        parses = parses_during { acted(stack, Lain::Tools::Bash.new, { "command" => "cat a.rb", "cwd" => "sub" }) }

        expect(parses).to eq(1)
        expect(reached).to eq([true])
        expect(spied.judged).to include(expected)
        expect(spied.parses.compact.map { |named| named.paths.map(&:resolved) }.uniq).to eq([[expected]])
        expect(remembered.asked).to eq([expected])
      end

      it "refuses a call that names no command before the ladder reads it" do
        leased = described_class.detached(journal:)

        expect(acted(leased, Lain::Tools::Bash.new, {}))
          .to have_attributes(is_error: true, content: match(/invalid input for bash.*command/i))
      end
    end

    it "holds no child whose environment names no checkout" do
      board = ToolGuardSpecBoard.new(policy: ToolGuardSpecPolicy.new(verdict: true))
      loose = described_class::Spawned.new(chronicle:, board: -> { board })

      expect(written(loose, "/home/tester/project/a.rb", worker_env: Lain::WorkerEnv.new(cwd: @lease, env: {})))
        .to have_attributes(is_error: false)
    end
  end

  # A child judged by the bounds its lease lends it, read off the board's own.
  describe "a reviewer child leased a checkout of its own", :seam do
    around do |example|
      Dir.mktmpdir("lain-tool-guard-bounds") do |dir|
        @base = File.realpath(dir)
        @root = File.join(@base, "project").tap { FileUtils.mkdir_p(_1) }
        @lease = File.join(@base, "children", "317dc2c7a3f3").tap { FileUtils.mkdir_p(_1) }
        @sibling = File.join(@base, "children", "4bfe").tap { FileUtils.mkdir_p(_1) }
        [@root, @lease, @sibling].each { File.write(File.join(_1, "README.md"), "hello\n") }
        example.run
      end
    end

    let(:gate) { ToolGuardSpecPolicy.new(verdict: false) }
    let(:board) do
      home = File.join(@base, "home")
      sensitivity = Lain::Sensitivity::Policy.new(
        sensitivity: Lain::Sensitivity.new(home:, cwd: @root, root: @root), home:, root: @root
      )
      ToolGuardSpecBoard.new(policy: gate, sensitivity:)
    end
    let(:leased) { Lain::WorkerEnv.new(cwd: @lease, env: {}, checkout: @lease) }

    def grepped(path)
      tool = Lain::Tools::Grep.new
      effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: tool.name, input: { "pattern" => "hello", path: })
      stack = described_class.child_stack(chronicle, board, leased)
      stack.call({ effect:, tool:, context: Lain::Session.new(worker_env: leased) }) do |inner|
        inner.merge(result: Lain::Tool::Result.ok("ran"))
      end.fetch(:result)
    end

    it "reads its own lease without parking it as outside the project" do
      expect(grepped(File.join(@lease, "README.md"))).to have_attributes(is_error: false)
      expect(gate.contexts).to be_empty
    end

    it "reads the project its lease was cut from without asking" do
      expect(grepped(File.join(@root, "README.md"))).to have_attributes(is_error: false)
      expect(gate.contexts).to be_empty
    end

    it "asks before it reads a sibling's lease" do
      expect(grepped(File.join(@sibling, "README.md"))).to have_attributes(is_error: true)
      expect(gate.contexts.size).to eq(1)
    end

    describe "that spawned a child into a lease of its own" do
      let(:cell) { Lain::Sensitivity::Bounds::Cell.new(Lain::Sensitivity::Bounds::NONE) }
      let(:stack) { described_class.child_stack(chronicle, board, leased, cell:) }

      def grepped_through(stack, path)
        tool = Lain::Tools::Grep.new
        effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_3", name: tool.name,
                                            input: { "pattern" => "hello", path: })
        stack.call({ effect:, tool:, context: Lain::Session.new(worker_env: leased) }) do |inner|
          inner.merge(result: Lain::Tool::Result.ok("ran"))
        end.fetch(:result)
      end

      it "cuts the cell it was given to the lease" do
        stack

        expect(cell.current).to eq(Lain::Sensitivity::Policy.bounds_for(board.sensitivity, leased))
      end

      it "reads under a lease the cell took after the stack was built, without parking it" do
        stack
        cell.swap { _1.with_child(@sibling) }

        expect(grepped_through(stack, File.join(@sibling, "README.md"))).to have_attributes(is_error: false)
        expect(gate.contexts).to be_empty
      end

      it "still asks before it reads a lease the cell never took" do
        stack
        cell.swap { _1.with_child(File.join(@base, "children", "other")) }

        expect(grepped_through(stack, File.join(@sibling, "README.md"))).to have_attributes(is_error: true)
      end

      it "keeps the leases a cell already holds when a second stack is cut into it" do
        stack
        cell.swap { _1.with_child(@sibling) }
        described_class.child_stack(chronicle, board, leased, cell:)

        expect(cell.current.read?(File.join(@sibling, "README.md"))).to be(true)
      end

      it "keeps the cell of each stack built over the one environment" do
        resolver_cell = Lain::Sensitivity::Bounds::Cell.new(Lain::Sensitivity::Bounds::NONE)
        resolver = described_class.child_stack(chronicle, board, leased, cell: resolver_cell)
        stack
        cell.swap { _1.with_child(@sibling) }

        expect(grepped_through(stack, File.join(@sibling, "README.md"))).to have_attributes(is_error: false)
        expect(grepped_through(resolver, File.join(@sibling, "README.md"))).to have_attributes(is_error: true)
      end

      it "is built over the cell its Spawned builder is told to hold" do
        spawned = described_class::Spawned.new(chronicle:, board: -> { board })
        held = spawned.holding(cell).call(leased)
        expect(spawned.holding(cell).cell).to be(cell)
        cell.swap { _1.with_child(@sibling) }

        expect(grepped_through(held, File.join(@sibling, "README.md"))).to have_attributes(is_error: false)
      end

      it "is built over a cell of its own by a Detached builder told to hold one" do
        built = described_class.detached(journal:).holding(cell).call(leased)
        cell.swap { _1.with_child(@sibling) }

        expect(grepped_through(built, File.join(@sibling, "README.md"))).to have_attributes(is_error: false)
      end
    end

    it "is held past its lease only where the bounds its environment carries write" do
      write = Lain::Tools::WriteFile.new
      effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_2", name: write.name,
                                          input: { "path" => File.join(@root, "a.rb"), "content" => "x" })
      held = described_class.child_stack(chronicle, board, leased.with(bounds: Lain::Sensitivity::Bounds.of(
        writes: [@root]
      )))
      told = held.call({ effect:, tool: write, context: Lain::Session.new(worker_env: leased) }) do |inner|
        inner.merge(result: Lain::Tool::Result.ok("ran"))
      end.fetch(:result)

      expect(told.content).not_to start_with("write_file refused")
    end
  end

  # What a chat's spawn seam carries: the builder over a board that does not
  # exist yet when the seam does, and the name its children are asked for.
  describe Lain::CLI::ToolGuard::Spawned do
    subject(:spawned) { described_class.new(chronicle:, board: -> { board }) }

    let(:board) { ToolGuardSpecBoard.new }

    it "builds a child's stack over the board the thunk answers when a child is built" do
      stack = spawned.call(Lain::WorkerEnv.default)

      expect(stack.to_a.grep(Lain::Middleware::RedactSecretReads).first.ledger).to be(board.ledger)
      expect(gate_contexts(board.policy, stack, toolset: bash_toolset)).not_to be_empty
    end

    it "asks the board's policy with the task the child was spawned with beside its name" do
      board = ToolGuardSpecBoard.new(policy: ToolGuardSpecPolicy.new(verdict: true))
      stack = described_class.new(chronicle:, board: -> { board }).call(Lain::WorkerEnv.default)
      origin = Lain::CallContext::Origin.child(requester: "researcher", task: "find the flaky spec")

      asked = gate_calls(board.policy, stack, toolset: bash_toolset, origin:)

      expect(asked.map { [_1.origin.name, _1.origin.task] }).to eq([["researcher", "find the flaky spec"]])
    end

    it "builds a fresh stack per child, so a layer one child's builder inserts reaches no other" do
      expect(spawned.call(Lain::WorkerEnv.default)).not_to be(spawned.call(Lain::WorkerEnv.default))
    end

    # A board still nil when a child is built is a spawn that beat the chat's
    # assembly: refused loudly, never a child built over nothing.
    it "refuses to build a child over a board that does not exist yet" do
      unbuilt = described_class.new(chronicle:, board: -> {})

      expect { unbuilt.call(Lain::WorkerEnv.default) }.to raise_error(NoMethodError, /guard_inputs/)
    end
  end

  # An approval judge sweeps the queue and waits on its child's answer, so a
  # child that parked would wait on the very sweep that spawned it. Its
  # children are built through a copy of the seam's builder whose every
  # approval refuses: the gate asks one refusing rung, and a masked region
  # stays masked.
  describe "the builder an approval judge spawns through" do
    let(:toolset) { Lain::Toolset.new([Lain::Tools::ReadFile.new]) }
    let(:secret) { "AKIAIOSFODNN7EXAMPLE" }
    let(:parking) { ToolGuardSpecBoard.new(approvals: queue, policy: asking_ladder(queue)) }

    around do |example|
      Dir.mktmpdir do |dir|
        @dir = File.realpath(dir)
        example.run
      end
    end

    def spawned(board) = described_class::Spawned.new(chronicle:, board: -> { board })

    def env_file = File.join("/home/tester/project", ".env")

    def creds
      File.join(@dir, "creds.txt").tap { |path| File.write(path, "harmless line\naws_access_key_id = #{secret}\n") }
    end

    # The child works in the tree its files are in, so only their names gate them.
    def read_through(builder, path, origin: Lain::CallContext::Origin::MAIN)
      layers = builder.call(Lain::WorkerEnv.default.with(cwd: @dir)).to_a
      dispatch_call("read_file", { "path" => path }, toolset:, layers:, context: Lain::Session.new, origin:)
    end

    def judge_origin = Lain::CallContext::Origin.child(requester: Lain::Approval::Judge::ROLE.to_s)

    it "refuses a gated read in words, and parks nothing on the board's queue" do
      told = Sync { |task| task.with_timeout(5) { read_through(spawned(parking).never_parking, env_file) } }

      expect(told).to have_attributes(is_error: true)
      expect(told.content).to eq(format(described_class::UNPARKED, name: '"read_file"'))
      expect(queue.count).to eq(0)
    end

    it "refuses even where the board's own policy would allow" do
      allowing = ToolGuardSpecBoard.new(approvals: queue, policy: ToolGuardSpecPolicy.new(verdict: true))

      told = Sync { read_through(spawned(allowing).never_parking, env_file) }

      expect(told).to have_attributes(is_error: true)
      expect(allowing.policy.contexts).to be_empty
    end

    it "journals the refusal as the unattended rung's ruling" do
      Sync { read_through(spawned(parking).never_parking, env_file) }

      rulings = journal_records(journal_io, "escalation")

      expect(rulings.map { |ruling| ruling.values_at("rung", "verdict", "reason") })
        .to eq([["unattended", "deny", described_class::Unasked::BECAUSE]])
      expect(rulings.first["reason"]).not_to include("attached to this session")
    end

    it "does not claim an approval judge spawned a child that a reviewer spawned" do
      Sync { read_through(spawned(parking).never_parking, env_file) }

      reason = journal_records(journal_io, "escalation").first.fetch("reason")

      expect(reason).to include("cannot ask a human").and(include("waiting on its answer"))
      expect(reason).not_to include("approval judge")
    end

    it "names the judge as the requester on the refusal, as the call's origin does" do
      Sync { read_through(spawned(parking).never_parking, env_file, origin: judge_origin) }

      expect(journal_records(journal_io, "escalation").map { |ruling| ruling["requester"] }).to eq(%w[auto_approver])
    end

    it "names the judge on a refusal from a run with no chat too" do
      stack = described_class.detached(journal:).never_parking.call(Lain::WorkerEnv.default)
      bash = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => "ls" })
      call = a_child_call(requester: Lain::Approval::Judge::ROLE.to_s)
      Lain::CallContext.within(call) do
        stack.call({ effect: bash, tool: Lain::Tools::Bash.new, context: nil, call_context: call }) { |passed| passed }
      end

      expect(journal_records(journal_io, "escalation").map { |ruling| ruling["requester"] }).to eq(%w[auto_approver])
    end

    it "releases no masked region, and asks nobody about it" do
      told = Sync { |task| task.with_timeout(5) { read_through(spawned(parking).never_parking, creds) } }

      expect(told.content).to include("<redacted:1>", "harmless line")
      expect(told.content).not_to include(secret)
      expect(queue.count).to eq(0)
    end

    # The contrast: the same seam's own builder, which is what every other
    # child -- a docent's included -- is built through.
    it "leaves the seam's own builder parking a gated read for a human" do
      pending = Sync do |task|
        read = task.async { read_through(spawned(parking), env_file) }
        parked = task.with_timeout(5) { queue.dequeue }
        parked.deny(surface: "spec")
        read.wait
        parked
      end

      expect(pending.tool).to eq("read_file")
    end

    it "reads the board only when a child is built, as the seam's own builder does" do
      unbuilt = described_class::Spawned.new(chronicle:, board: -> {}).never_parking

      expect { unbuilt.call(Lain::WorkerEnv.default) }.to raise_error(NoMethodError, /guard_inputs/)
    end

    it "is its own copy, so asking twice still never parks" do
      builder = spawned(parking).never_parking

      expect(builder.never_parking).to eq(builder)
    end

    it "refuses a gated call a run with no chat would approve" do
      stack = described_class.detached(journal:).never_parking.call(Lain::WorkerEnv.default)
      bash = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => "ls" })

      env = stack.call({ effect: bash, tool: Lain::Tools::Bash.new, context: nil }) do |passed|
        passed.merge(result: Lain::Tool::Result.ok("the interpreter ran"))
      end

      expect(env.fetch(:result)).to have_attributes(is_error: true)
      expect(env.fetch(:result).content).to include(%(tool "bash" was refused: this child cannot ask a human))
    end
  end

  describe Lain::CLI::ToolGuard::Journaled do
    it "builds the instrumentation a journal-only run hands to Agent.new" do
      journal = RecordingChannel.new

      instrumentation = described_class.new(journal:).instrumentation

      expect(instrumentation).to be_a(Lain::Agent::Instrumentation)
      expect(instrumentation.journal).to be(journal)
    end
  end

  describe "which queue the read guard parks on" do
    it "parks on the board's own queue when the run wired one" do
      board = ToolGuardSpecBoard.new(approvals: queue)

      expect(read_guard(board).queue).to be(queue)
    end

    it "is not the always-approve stand-in when a real queue exists" do
      board = ToolGuardSpecBoard.new(approvals: queue)

      expect(read_guard(board).queue).not_to be_a(Lain::Middleware::RedactSecretReads::Unqueued)
    end

    # An unattended run is the only run with no queue, and the substitution has
    # to happen HERE: the middleware refuses a nil queue outright, so without it
    # a `--non-interactive` chat raises at construction.
    it "substitutes the unqueued stand-in only when the board wired none" do
      expect(read_guard(ToolGuardSpecBoard.new).queue)
        .to be(Lain::Middleware::RedactSecretReads::Unqueued.instance)
    end
  end

  # `Telemetry::SourceMasked` is now the ONLY record that a path was masked --
  # `SessionRecord::Replay` folds it and nothing else rebuilds the masked set --
  # so this keyword became security-bearing the moment the resume path landed.
  # Send it to `Channel::Null` instead and the live session still refuses while
  # every resumed one PERMITS the write, and the secret on disk is replaced by
  # its own placeholder.
  describe "which journal the read guard records a mask into" do
    it "records into the chronicle's journal, not a discard" do
      expect(read_guard(ToolGuardSpecBoard.new).journal).to be(journal)
    end

    it "is not the Null channel, which would drop the only record of the mask" do
      expect(read_guard(ToolGuardSpecBoard.new).journal).not_to be(Lain::Channel::Null.instance)
    end

    # The consequence, checked rather than inferred: a record written through
    # the guard's journal is one a replay can find.
    it "so a mask it records is one a resume can read back" do
      read_guard(ToolGuardSpecBoard.new).journal <<
        Lain::Telemetry::SourceMasked.new(tool_use_id: "tu_1", kind: :file, key: "/repo/.env", regions: 1,
                                          released: 0)

      resumed = Lain::SessionRecord::Replay.new(journal_io.string.each_line)
                                           .session(on: CoreGraph.timeline)

      expect(resumed.withheld?(Lain::Session::Withheld::Source.file("/repo/.env"))).to be(true)
    end
  end

  # The read guard asks the board's own policy which directories are related,
  # so the gate and the mask read one `sensitivity` table.
  describe "which classifier the read guard asks about related directories" do
    it "asks the board's policy itself" do
      board = ToolGuardSpecBoard.new

      expect(read_guard(board).related).to be(board.sensitivity)
    end
  end

  # A fresh `Sensitivity::Ledger.new` here would answer every message the
  # board's does and hold none of its releases -- the second ledger that class's
  # own no-default rule exists to prevent. Only identity can see it.
  describe "which ledger the read guard releases into" do
    it "holds the board's ledger itself, never a second one" do
      board = ToolGuardSpecBoard.new

      expect(read_guard(board).ledger).to be(board.ledger)
    end

    # The identity assertion above is the mechanical statement; this is the
    # consequence a reader can check, and it fails against any second ledger
    # whatever its construction.
    it "so a release the guard makes is one the board can see" do
      board = ToolGuardSpecBoard.new
      regions = Lain::Sensitivity::Regions.detect("API_KEY=sk-ant-api03-QZ9vK2mR7xT4wL8nB3jH6yD1sA5fG0pE\n")

      read_guard(board).ledger.release("/repo/.env", regions)

      expect(board.ledger.released?("/repo/.env", regions.first.digest)).to be(true)
    end
  end

  # A child's stack is the parent's, guard for guard, over the same board --
  # except that a child leased into a checkout of its own writes THERE, so its
  # layout guard also holds that checkout's root. The layout is repo-relative,
  # so the checkout maps onto the project path for path.
  describe ".child_stack" do
    def layout_of(stack) = stack.to_a.grep(Lain::Middleware::GuardTestLayout).first

    def env_at(cwd, checkout: nil) = Lain::WorkerEnv.default.with(cwd:, checkout:)

    around do |example|
      Dir.mktmpdir do |dir|
        @project = File.join(dir, "project")
        @checkout = File.join(dir, "checkout")
        FileUtils.mkdir_p([File.join(@project, "lib"), @checkout])
        File.write(File.join(@checkout, ".git"), "gitdir: #{File.join(@project, ".git")}\n")
        example.run
      end
    end

    let(:run) { Lain::Middleware::GuardTestLayout::Run.new(layout: Lain::TestLayout::None, root: @project) }
    let(:board) { ToolGuardSpecBoard.new(test_layout: run) }

    def child_stack(worker_env) = described_class.child_stack(chronicle, board, worker_env)

    it "is the parent's stack, guard for guard, with a leased child also held to its checkout" do
      expect(child_stack(env_at(@checkout)).to_a.map(&:class)).to eq(guards(board).map(&:class))
      expect(child_stack(env_at(@checkout, checkout: @checkout)).to_a.map(&:class))
        .to eq(guards(board).map(&:class).insert(3, Lain::Middleware::ConfineToScope))
    end

    it "judges a leased child's writes at its own checkout too, through the board's one run" do
      layout = layout_of(child_stack(env_at(@checkout, checkout: @checkout)))

      expect(layout.run).to be(board.test_layout)
      expect(layout.roots).to eq([@project, @checkout])
    end

    it "judges an unleased child standing in another repository at the project root alone" do
      expect(layout_of(child_stack(env_at(@checkout))).roots).to eq([@project])
    end

    it "judges an unleased child standing in the project at the project root alone" do
      expect(layout_of(child_stack(env_at(File.join(@project, "lib")))).roots).to eq([@project])
    end

    # The rungs that read a command's words are anchored where the child runs
    # it, so the gate asks the policy the board answers for THIS environment.
    it "asks the gate policy the board answers for the child's own environment" do
      leased_policy = ToolGuardSpecPolicy.new(verdict: true)
      asked_for = []
      board = ToolGuardSpecBoard.new(test_layout: run, policy_for: lambda { |worker_env|
        asked_for << worker_env
        leased_policy
      })
      leased = env_at(@checkout, checkout: @checkout)
      effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => "ls" })

      Lain::CallContext.within(a_child_call(requester: "subagent")) do
        described_class.child_stack(chronicle, board, leased)
                       .call({ effect:, tool: Lain::Tools::Bash.new,
                               context: Lain::Session.new(worker_env: leased) }) do |passed|
                         passed.merge(result: Lain::Tool::Result.ok("the interpreter ran"))
                       end
      end

      expect(asked_for).to eq([leased])
      expect(leased_policy.calls.map { _1.origin.name }).to eq(%w[subagent])
      expect(board.policy.contexts).to be_empty
    end

    # The main agent's stack is not confined, so only the child's gate is asked
    # about a read outside the project and the child's own checkout.
    describe "a read outside the child's roots" do
      let(:sensitivity) do
        classifier = Lain::Sensitivity.new(home: "/home/tester", cwd: @project, root: @project)
        Lain::Sensitivity::Policy.new(sensitivity: classifier, root: @project)
      end
      let(:board) { ToolGuardSpecBoard.new(test_layout: run, sensitivity:) }

      def read_through(stack, path)
        stack.call({ effect: read_call(path), tool: Lain::Tools::ReadFile.new, context: :the_session }) do |passed|
          passed.merge(result: Lain::Tool::Result.ok("the interpreter ran"))
        end
      end

      it "asks the gate for a child's read outside, and for none inside its project or checkout" do
        child = child_stack(env_at(@checkout, checkout: @checkout))

        [File.join(@project, "lib"), File.join(@checkout, "a.rb"), "/etc/hosts"].each { read_through(child, _1) }

        expect(board.policy.contexts.size).to eq(1)
      end

      it "takes a leased child's checkout as its root rather than the cwd below it" do
        below = File.join(@checkout, "sub").tap { FileUtils.mkdir_p(_1) }

        read_through(child_stack(env_at(below, checkout: @checkout)), File.join(@checkout, "a.rb"))

        expect(board.policy.contexts).to be_empty
      end

      # The session's read roots ride the board's own policy, so every child is
      # lent them whether or not a lease cut it a checkout.
      it "reads under the board policy's read roots without asking, leased or not, and asks elsewhere" do
        ours = File.join(File.dirname(@project), "state", "answers", "ours")
        theirs = File.join(File.dirname(@project), "state", "answers", "theirs")
        classifier = Lain::Sensitivity.new(home: "/home/tester", cwd: @project, root: @project)
        reading = Lain::Sensitivity::Policy.new(sensitivity: classifier, root: @project, read_roots: [ours])
        lending = ToolGuardSpecBoard.new(test_layout: run, sensitivity: reading)
        children = [env_at(@checkout, checkout: @checkout), env_at(@project)].map do |worker_env|
          described_class.child_stack(chronicle, lending, worker_env)
        end

        children.each { |child| [ours, theirs].each { read_through(child, File.join(_1, "a.md")) } }

        expect(lending.policy.contexts.size).to eq(2)
      end

      it "holds no read root for a board whose policy names none" do
        read_through(child_stack(env_at(@checkout, checkout: @checkout)),
                     File.join(Lain::Tool::Spill.home(Lain::Paths.new, @project), "a.md"))

        expect(board.policy.contexts.size).to eq(1)
      end

      it "reads a slice of a spilled answer from the main agent without asking" do
        spilled = Lain::Tool::Spill.new(dir: Lain::Tool::Spill.home(Lain::Paths.new, @project))
                                   .call(answer: "line one\nline two\nline three\n").first
        effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_s", name: "read_file",
                                            input: { "path" => spilled, "offset" => 2, "limit" => 1 })

        session = Lain::Session.new
        result = described_class.stack(chronicle, board).call(
          { effect:, tool: Lain::Tools::ReadFile.new, context: session }
        ) { |passed| passed.merge(result: passed[:tool].call(effect.input, Lain::Tool::Invocation.new(context: session))) }

        expect(board.policy.contexts).to be_empty
        expect(result[:result].content).to include("line two")
        expect(result[:result].content).not_to include("line three")
      end

      it "asks nothing for the main agent's read outside" do
        read_through(described_class.stack(chronicle, board), "/etc/hosts")

        expect(board.policy.contexts).to be_empty
      end
    end
  end

  # Scenario: there is still one listing filter
  #
  # A child judged over a factory of its own must not bring a listing filter of
  # its own: the gate and the listing agree only while every reader takes the
  # filter {Lain::Sensitivity::Policy} built.
  describe "the listing filter a child's stack shares" do
    def constructions
      Dir.glob(File.expand_path("../../../lib/**/*.rb", __dir__)).flat_map do |path|
        File.readlines(path).reject { |line| line.lstrip.start_with?("#") }
            .grep(/\bFilter\.new\b/).map { File.basename(path) }
      end
    end

    it "is built in exactly one place in lib/" do
      expect(constructions).to eq(["policy.rb"])
    end
  end

  describe "the secrets source the result masker and live display read" do
    let(:secrets) do
      env = { "API_TOKEN" => "tok-abc123lowentropy" }
      Lain::Sensitivity::Secrets::Source.new(child_env: Lain::Exec::ChildEnv.new(env:),
                                             history: instance_double(Lain::Sensitivity::HistoryLiterals, to_a: []))
    end

    it "is the one the board's inputs carry" do
      board = Lain::CLI::Switchboard.new(journal:, model: "m", toolset: Lain::Toolset.new([]), secrets:)

      expect(board.guard_inputs.secrets).to be(secrets)
      expect(read_guard(board).secrets).to be(secrets)
    end

    it "defaults to the process default environment and no history" do
      board = Lain::CLI::Switchboard.new(journal:, model: "m", toolset: Lain::Toolset.new([]))

      expect(read_guard(board).secrets).to be(Lain::Sensitivity::Secrets::Source::DEFAULT)
    end

    it "stays the default for a detached run, whose history is the null one" do
      stack = described_class.detached(journal:).call(Lain::WorkerEnv.default)
      secrets = stack.to_a.grep(Lain::Middleware::RedactSecretReads).first.secrets

      expect(secrets).to be(Lain::Sensitivity::Secrets::Source::DEFAULT)
      expect(secrets.history).to be(Lain::Sensitivity::HistoryLiterals::Null)
    end
  end

  # Out of chat there is no board to borrow: the run builds its own, once, and
  # every child it spawns reads behind a stack over that one board.
  describe ".detached" do
    # The ladder a run with no chat is given in place of the approving gate: whichever worker_env the
    # call came from, leased or not, asks the policy built for that environment.
    let(:secret) { "AKIAIOSFODNN7EXAMPLE" }

    # Driven, because a leased child's policy is built here and nowhere else.
    describe "a leased child's write to a file that runs later", :seam do
      around do |example|
        Dir.mktmpdir("lain-detached-run-later") do |dir|
          @base = File.realpath(dir)
          @lease = File.join(@base, "lease")
          @repo = FileUtils.mkdir_p(File.join(@base, "repo")).first
          FileUtils.cp_r("#{SeedRepo.at(SeedRepo::SEED)}/.", @repo)
          SeedRepo.git(@repo, "worktree", "add", "-q", "-b", "wt", @lease)
          example.run
        end
      end

      let(:leased) { Lain::WorkerEnv.new(cwd: @lease, env: {}, checkout: @lease) }
      let(:shipped) { Lain::Toolset.new(%w[write_file edit_file read_file].map { ToolRegistry.build(_1) }) }

      before { %w[.lain .github/workflows .githooks lib].each { FileUtils.mkdir_p(File.join(@lease, _1)) } }

      def acted(name, input, worker_env: leased, policy_for: nil)
        layers = described_class.detached(journal:, policy_for:).call(worker_env).to_a
        context = Lain::Session.new(worker_env:)
        Sync { dispatch_call(name, input, toolset: shipped, layers:, context:) }
      end

      def write(path, **) = acted("write_file", { "path" => path, "content" => "x\n" }, **)

      %w[.tool-versions CLAUDE.md .lain/config.rb .github/workflows/ci.yml .githooks/pre-commit].each do |path|
        it "refuses #{path} for good, saying what it does and to report the change wanted" do
          refused = write(path)

          expect(refused).to have_attributes(is_error: true)
          expect(refused.content)
            .to include("runs or steers something later", "no human is attached to approve the write", "report")
          expect(refused.content).not_to include("outside")
          expect(File.exist?(File.join(@lease, path))).to be(false)
        end
      end

      it "refuses an edit of one, and a write through a link that lands on one" do
        File.write(File.join(@lease, "mise.toml"), "a\n")
        File.symlink("mise.toml", File.join(@lease, "notes.txt"))
        calls = [acted("edit_file", { "path" => "mise.toml", "old_string" => "a", "new_string" => "b" }),
                 write("notes.txt")]

        expect(calls.map(&:content)).to all(include("runs or steers something later"))
        expect(File.read(File.join(@lease, "mise.toml"))).to eq("a\n")
      end

      it "journals the refused attempt as a host_run_write, and nothing for an ordinary file" do
        write(".githooks/pre-commit")
        write("lib/a.rb")

        leaves = journal_io.string.lines.map { Lain::Telemetry.read(Lain::Journal.parse(_1)) }
                           .grep(Lain::Telemetry::LeaveRequested)
        expect(leaves.sole).to have_attributes(kind: :host_run_write, subject: ".githooks/pre-commit", refused: false)
      end

      it "writes an ordinary file, a build input and a .env, as before" do
        paths = %w[lib/a.rb Gemfile .env].each { expect(write(_1)).to have_attributes(is_error: false) }

        expect(paths.map { File.read(File.join(@lease, _1)) }).to all(eq("x\n"))
      end

      it "reads such a file, and keeps refusing a write outside the lease in its own words" do
        File.write(File.join(@lease, "mise.toml"), "a\n")
        outside = write(File.join(@repo, "lib.rb"))

        expect(acted("read_file", { "path" => "mise.toml" })).to have_attributes(is_error: false)
        expect(outside).to have_attributes(is_error: true)
        expect(outside.content).not_to include("runs or steers")
      end

      it "never claims to know what a path that cannot be resolved runs" do
        File.symlink("loop", File.join(@lease, "loop"))
        refused = write("loop")

        expect(refused).to have_attributes(is_error: true)
        expect(refused.content).not_to include("runs or steers")
      end

      # A home kept in git is no project, and would read this whole lease as its `.github`.
      it "takes a .git in the user's home for nobody's project" do
        lease = File.join(@base, ".github", "lease")
        FileUtils.mkdir_p([lease, File.join(@base, ".git")])
        stub_const("ENV", ENV.to_h.merge("HOME" => @base))
        kept = write("a.rb", worker_env: Lain::WorkerEnv.new(cwd: lease, env: {}, checkout: lease))

        expect(kept).to have_attributes(is_error: false)
      end

      # A policy that refuses whatever it is asked, so a write that lands was never gated.
      it "asks nothing more about a child with no checkout" do
        refusing = ->(_worker_env) { Lain::Middleware::Gate::DenyAll.new }
        loose = Lain::WorkerEnv.new(cwd: @lease, env: {})

        expect(write("mise.toml", worker_env: loose, policy_for: refusing)).to have_attributes(is_error: false)
      end

      it "keeps the bounds and the taint the run's own policy gives a lease" do
        run = described_class.detached(journal:)
        read = Lain::Sensitivity::Policy::Null.instance.confined(Lain::Sensitivity::Bounds.of(reads: [@repo]))
        held = run.with(guard_inputs: run.guard_inputs.with(sensitivity: read))
        policy = held.call(leased).to_a.grep(Lain::Middleware::Sensitivity).sole.instance_variable_get(:@sensitivity)

        expect(policy.bounds).to eq(Lain::Sensitivity::Policy.cut(read, leased))
        expect(policy.taint).to be(read.taint)
      end
    end

    describe "with a policy of its own" do
      let(:asked) { [] }
      let(:policy) do
        Class.new do
          def initialize(asked) = @asked = asked
          def call(effect, context) = rule(effect, context).allow?

          def rule(effect, _context)
            @asked << [effect.name, Lain::Approval::Parked::Queue.identity_for.name]
            Lain::Approval::Escalation::Ruling.deny(rung: "spec", because: "no", final: true)
          end
        end.new(asked)
      end
      let(:builder) { described_class.detached(journal:, policy_for: ->(_worker_env) { policy }) }

      def bash_gate(worker_env, builder: self.builder, call: a_call)
        stack = builder.call(worker_env)
        effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => "ls" })
        Lain::CallContext.within(call) do
          stack.call({ effect:, tool: Lain::Tools::Bash.new, context: Lain::Session.new(worker_env:),
                       call_context: call }) do |passed|
            passed.merge(result: Lain::Tool::Result.ok("ran"))
          end.fetch(:result)
        end
      end

      it "asks it for a worker with no checkout, as the run's own agent" do
        bash_gate(Lain::WorkerEnv.default)

        expect(asked).to eq([%w[bash agent]])
      end

      it "asks it for a worker leased a checkout, as the run's own agent" do
        Dir.mktmpdir do |dir|
          bash_gate(Lain::WorkerEnv.default.with(cwd: File.realpath(dir), checkout: File.realpath(dir)))
        end

        expect(asked).to eq([%w[bash agent]])
      end

      it "asks it in the name of the call's origin, leased or not" do
        qa = a_child_call(requester: "qa")
        Dir.mktmpdir do |dir|
          bash_gate(Lain::WorkerEnv.default, call: qa)
          bash_gate(Lain::WorkerEnv.default.with(cwd: File.realpath(dir), checkout: File.realpath(dir)), call: qa)
        end

        expect(asked).to eq([%w[bash qa], %w[bash qa]])
      end
    end

    def outside_read(builder)
      Dir.mktmpdir do |dir|
        stack = builder.call(Lain::WorkerEnv.default.with(cwd: File.realpath(dir)))
        stack.call({ effect: read_call("/etc/hosts"), tool: Lain::Tools::ReadFile.new,
                     context: Lain::Session.new }) do |passed|
          passed.merge(result: Lain::Tool::Result.ok("the read ran"))
        end.fetch(:result)
      end
    end

    # An approval judge's child spawned over a run with no chat cannot ask, so
    # its read outside its own tree is refused, not run.
    it "refuses a never-parking child's read outside its root" do
      refused = outside_read(described_class.detached(journal:).never_parking)

      expect(refused.content).to eq(format(described_class::UNPARKED, name: '"read_file"'))
    end

    # The run's own tree is in scope wherever the child stands, so an epic
    # adjudicator launched from a subdirectory still reads the whole project.
    it "lets a never-parking child read inside the roots the run was built over" do
      Dir.mktmpdir do |dir|
        project = File.realpath(dir)
        path = File.join(project, "notes.md").tap { File.write(_1, "in the project\n") }
        stack = described_class.detached(journal:, roots: [project]).never_parking
                               .call(Lain::WorkerEnv.default.with(cwd: File.join(project, "sub")))

        expect(detached_read(stack, path)).to eq("in the project\n")
      end
    end

    it "runs the same read for a detached child, whose gate approves" do
      expect(outside_read(described_class.detached(journal:)).content).to eq("the read ran")
    end

    def detached_read(stack, path)
      Sync do
        stack.call({ effect: read_call(path), tool: Lain::Tools::ReadFile.new, context: Lain::Session.new }) do |inner|
          invocation = Lain::Tool::Invocation.new(tool_use_id: inner.fetch(:effect).tool_use_id,
                                                  context: inner.fetch(:context))
          inner.merge(result: Lain::Tools::ReadFile.new.call(inner.fetch(:effect).input, invocation))
        end
      end.fetch(:result).content
    end

    def detached_guards(thunk) = thunk.call(Lain::WorkerEnv.default).to_a

    it "answers a thunk building the chat's layers, in the chat's order" do
      expect(detached_guards(described_class.detached(journal:)).map(&:class))
        .to eq(guards(ToolGuardSpecBoard.new).map(&:class))
    end

    it "holds a leased run inside its checkout, behind the chat's own scope guard" do
      Dir.mktmpdir do |dir|
        leased = Lain::WorkerEnv.new(cwd: dir, env: {}, checkout: dir)

        expect(described_class.detached(journal:).call(leased).to_a.map(&:class).first(4))
          .to eq([Lain::Middleware::RestoreIdentity, Lain::Middleware::ValidInput, Lain::Middleware::ParsedCommand,
                  Lain::Middleware::ConfineToScope])
      end
    end

    # A run with no chat has no surface for a question to reach, so its gate
    # APPROVES, deliberately against the gate's own fail-closed default: the
    # roles such a run spawns hold no gated tool, and a gate that parked would
    # park forever. Over the Null path policy confined to the child's tree, for
    # the listing's reason below.
    it "approves every gated call, over the Null path policy confined" do
      stack = described_class.detached(journal:).call(Lain::WorkerEnv.default)
      bash = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => "ls" })

      env = stack.call({ effect: bash, tool: Lain::Tools::Bash.new, context: nil }) do |passed|
        passed.merge(result: Lain::Tool::Result.ok("the interpreter ran"))
      end

      expect(env.fetch(:result)).to eq(Lain::Tool::Result.ok("the interpreter ran"))
      expect(stack.to_a.last.instance_variable_get(:@sensitivity).policy).to be(Lain::Sensitivity::Policy::Null.instance)
    end

    # The thunk is called once per child, and every child must release into the
    # same ledger or a region one of them released stays masked for the next.
    it "builds every stack over ONE ledger, however many children ask" do
      thunk = described_class.detached(journal:)
      first, second = Array.new(2) { detached_guards(thunk).grep(Lain::Middleware::RedactSecretReads).first }

      expect(first).not_to be(second)
      expect(first.ledger).to be(second.ledger)
    end

    it "records into the journal it was handed" do
      read = detached_guards(described_class.detached(journal:)).grep(Lain::Middleware::RedactSecretReads).first

      expect(read.journal).to be(journal)
    end

    # Nobody is at an out-of-chat run's surface to release a region.
    it "masks a credential region, because nobody out of chat can release it" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "creds.txt")
        File.write(path, "harmless line\naws_access_key_id = #{secret}\ntail\n")

        content = detached_read(described_class.detached(journal:).call(Lain::WorkerEnv.default), path)

        expect(content).to include("<redacted:1>").and include("harmless line")
        expect(content).not_to include(secret)
      end
    end
  end

  describe ".held_for" do
    it "holds a leased environment inside its checkout" do
      Dir.mktmpdir do |dir|
        leased = Lain::WorkerEnv.new(cwd: dir, env: {}, checkout: dir)

        expect(described_class.held_for(leased, home: nil))
          .to contain_exactly(an_instance_of(Lain::Middleware::ConfineToScope))
      end
    end

    it "holds an environment with no lease nowhere" do
      expect(described_class.held_for(Lain::WorkerEnv.default, home: nil)).to eq([])
    end
  end

  # A leased run has no human to ask, so what the lease's path policy gates is
  # refused in words, and what only the tool's tier gates runs.
  describe "LeasedPolicy" do
    subject(:policy) do
      confined = Lain::Sensitivity::Policy::Null.instance.confined(Lain::Sensitivity::Bounds.of(writes: ["/work/wt"]))
      described_class::LeasedPolicy.new(sensitivity: confined, lease: "/work/wt")
    end

    let(:context) { Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: "/work/wt", env: {}, checkout: "/work/wt")) }

    it "refuses a read outside the lease, naming it and saying no human is attached" do
      ruling = policy.rule(read_call("/etc/hosts"), context)

      expect(ruling).to have_attributes(deny?: true, final?: true)
      expect(ruling.told).to include("/work/wt", "no human")
      expect(ruling.told).not_to include(Lain::CLI::ToolGuard::Unasked::BECAUSE)
    end

    it "approves a call only its tool's tier gated" do
      bash = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => "ls" })

      expect(policy.rule(bash, context)).to have_attributes(allow?: true)
      expect(policy.call(bash, context)).to be(true)
    end

    it "approves a read inside the lease" do
      expect(policy.call(read_call("/work/wt/lib/x.rb"), context)).to be(true)
    end

    def bash_call(command) = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { command: })

    # A script the run writes is refused as written during the run, so advising one would advise a refusal.
    it "refuses a command whose paths cannot be read, advising separate calls and no script" do
      ["cd /outside && for f in $(find . -name '*.rb'); do mv t \"$f\"; done", "cd /outside; rm x",
       "ruby -e 'File.write(\"/outside/x\", 1)'", "find . | xargs rm", "sh -c 'rm x'"].each do |command|
        ruling = policy.rule(bash_call(command), context)

        expect(ruling).to have_attributes(deny?: true, final?: true, rung: "lease"), command
        expect(ruling.told).to include("leased to /work/wt", "paths cannot be read", "separate calls"), command
        expect(ruling.told).not_to include("script"), command
      end
    end

    # The hold ahead of the gate refuses such a path first today, so this is asked of the policy itself.
    it "never claims that a write it cannot resolve runs later" do
      Dir.mktmpdir("lain-leased-loop") do |dir|
        lease = File.realpath(dir)
        File.symlink("loop", File.join(lease, "loop"))
        held = Lain::Sensitivity::Policy::Null.holding_writes.confined(Lain::Sensitivity::Bounds::NONE)
        write = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "write_file", input: { "path" => "loop" })
        leased = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: lease, env: {}, checkout: lease))
        ruling = described_class::LeasedPolicy.new(sensitivity: held, lease:).rule(write, leased)

        expect(ruling).to have_attributes(deny?: true, final?: true, told: include("a call outside it"))
      end
    end

    context "with a resolver over the run's own freshness" do
      around do |example|
        Dir.mktmpdir do |made|
          @lease = File.realpath(made)
          example.run
        end
      end

      let(:leased_context) do
        Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: @lease, env: {}, checkout: @lease))
      end

      def file(name, body = "touch /outside/x\n")
        File.join(@lease, name).tap do |path|
          FileUtils.mkdir_p(File.dirname(path))
          File.write(path, body)
          File.chmod(0o755, path)
        end
      end

      def policy_over(written)
        fresh = Lain::Shell::Executable::Fresh.new(start: Time.now, written:, stat: Lain::Shell::Executable::Stat.new)
        resolver = Lain::Shell::Executable::Resolver.new(root: @lease, fresh:)
        confined = Lain::Sensitivity::Policy::Null.instance.confined(Lain::Sensitivity::Bounds.of(writes: [@lease]))
        described_class::LeasedPolicy.new(sensitivity: confined, lease: @lease, resolver:, fresh:)
      end

      def refused_as_written?(ruling, written)
        ruling.deny? && ruling.final? && ruling.rung == "lease" &&
          ruling.told.include?("#{written} was written during this run; a leased run cannot execute code it wrote")
      end

      it "refuses a script written during this run, naming it, however the command spells it" do
        written = file("add_loop.sh")
        policy = policy_over([written])

        ["bash add_loop.sh", "./add_loop.sh", "ls && sh add_loop.sh", %(bash "add_loop.sh"), "bash 'add_loop.sh'",
         "bash add_loop.sh # note", "bash add_loop.sh '*'", "bundle exec ./add_loop.sh"].each do |command|
          expect(refused_as_written?(policy.rule(bash_call(command), leased_context), written)).to be(true), command
        end
      end

      it "refuses a written script a versioned interpreter runs" do
        written = file("fresh.py", "print(1)\n")

        ["python3.12 fresh.py", "python3.14 fresh.py", "bundle exec python3.12 fresh.py"].each do |command|
          expect(refused_as_written?(policy_over([written]).rule(bash_call(command), leased_context), written))
            .to be(true), command
        end
      end

      it "refuses a written file a versioned interpreter is handed as an operand" do
        file("bin/check.py", "print(1)\n")
        operand = file("fresh.py", "print(1)\n")

        expect(refused_as_written?(policy_over([operand]).rule(bash_call("python3.12 bin/check.py fresh.py"),
                                                               leased_context), operand)).to be(true)
      end

      it "refuses a written script a launcher hands on, as an interpreter's operand is refused" do
        python = file("run.py", "print(1)\n")
        js = file("run.js", "1\n")

        { python => ["uv run run.py", "uv run python run.py", "poetry run python run.py"],
          js => ["bun run.js", "bun run run.js"] }.each do |written, commands|
          commands.each do |command|
            expect(refused_as_written?(policy_over([written]).rule(bash_call(command), leased_context), written))
              .to be(true), command
          end
        end
      end

      it "approves the same launchers over a script the lease came with" do
        file("run.py", "print(1)\n")
        file("run.js", "1\n")
        policy = policy_over([])

        ["uv run run.py", "uv run python run.py", "poetry run python run.py", "bun run.js"].each do |command|
          expect(policy.rule(bash_call(command), leased_context)).to have_attributes(allow?: true), command
        end
      end

      def refused_as_unread?(ruling)
        ruling.deny? && ruling.final? && ruling.rung == "lease" &&
          ruling.told.include?("gives a launcher, wrapper or interpreter an option or setting lain does not read") &&
          ruling.told.include?("cannot tell what it makes it run") && !ruling.told.include?("separate calls")
      end

      it "refuses a launcher whose options it cannot read, before or after run, in words of its own" do
        file("run.py", "print(1)\n")
        policy = policy_over([])

        ["uv run --bogus run.py", "uv --cache-dir x run run.py"].each do |command|
          expect(refused_as_unread?(policy.rule(bash_call(command), leased_context))).to be(true), command
        end
      end

      describe "a stage after a builtin or a separator that moves nothing" do
        def gate_held?(command, written: [])
          fresh = Lain::Shell::Executable::Fresh.new(start: Time.now, written:,
                                                     stat: Lain::Shell::Executable::Stat.new)
          resolver = Lain::Shell::Executable::Resolver.new(root: @lease, fresh:)
          runs = described_class::WrittenRuns.new(fresh:, resolver:, home: nil)
          reached = Struct.new(:name) { def call(*) = :passed }.new("bottom")
          hold = Lain::CLI::Switchboard::WrittenHold.new(runs:, home: nil, otherwise: reached)
          hold.call(bash_call(command), leased_context) != :passed
        end

        def held?(command, written: [])
          fresh = Lain::Shell::Executable::Fresh.new(start: Time.now, written:,
                                                     stat: Lain::Shell::Executable::Stat.new)
          resolver = Lain::Shell::Executable::Resolver.new(root: @lease, fresh:)
          runs = described_class::WrittenRuns.new(fresh:, resolver:, home: nil).call(bash_call(command),
                                                                                     leased_context)
          !Lain::Approval::Judgement::Unvouched.of(runs, unreadable: true).nil?
        end

        it "holds a script the run wrote, however a builtin or separator before it is spelled" do
          script = file("w.sh")
          python = file("w.py", "print(1)\n")

          ["set -a; sh w.sh", "set -e && sh w.sh", "export X=1; ./w.sh", "umask 022; ./w.sh", ": ; ./w.sh",
           "shopt -s nullglob; sh w.sh", "trap true EXIT; sh w.sh", "true; sh w.sh",
           "set -e\nsh w.sh"].each do |command|
            expect(held?(command, written: [script])).to be(true), command
          end
          expect(held?("set -e && python3 w.py", written: [python])).to be(true)
        end

        it "holds git reached through a link the run made, after a cd that may not have taken" do
          nested = File.join(@lease, "n")
          FileUtils.mkdir_p([File.join(nested, ".git", "objects"), File.join(nested, ".git", "refs"),
                             File.join(nested, "deep")])
          File.write(File.join(nested, ".git", "HEAD"), "ref: refs/heads/main\n")
          File.symlink(File.join(nested, "deep"), File.join(@lease, "ln"))
          config = File.join(nested, ".git", "config")
          File.write(config, "[alias]\n\tst = !x\n")

          ["cd ln; git st", "cd ln || git st", "cd ln && git st"].each do |command|
            expect(held?(command, written: [config])).to be(true), command
          end
        end

        it "holds a written script run after a directory change lain cannot read" do
          script = file("sub/w.sh")

          ["cd $HOME; sh sub/w.sh", "cd -; sh sub/w.sh", "popd; sh sub/w.sh"].each do |command|
            expect(held?(command, written: [script])).to be(true), command
          end
        end

        it "holds, at the gate, a written script a trap, hash, enable or command -p lets run elsewhere" do
          script = file("sub/w.sh")
          file("w.sh", "true\n")

          ["trap 'cd sub' DEBUG; sh w.sh", "trap 'cd sub' ERR; false; sh w.sh", "command -p cd sub && sh w.sh",
           "hash -p ./sub/w.sh ls; ls", "enable -f x.so y; sh w.sh"].each do |command|
            expect(gate_held?(command, written: [script])).to be(true), command
          end
        end

        it "holds, at the gate, a written object `enable -f` loads, however it is reached" do
          object = file("w.so", "x")

          ["enable -f ./w.so x", "command enable -f ./w.so x", "builtin enable -nf ./w.so x"].each do |command|
            expect(gate_held?(command, written: [object])).to be(true), command
          end
          expect(gate_held?("enable -n cd", written: [object])).to be(true)
          expect(gate_held?("enable", written: [object])).to be(false)
        end

        it "holds a written file a command or builtin runs, as though written bare" do
          script = file("w.sh")
          file("x.sh")

          ["command sh w.sh", "command -p sh w.sh", "builtin . ./w.sh", "builtin source w.sh", "command . ./w.sh",
           "command ./w.sh", "builtin exec sh w.sh", "command command sh w.sh", "exec sh w.sh"].each do |command|
            expect(held?(command, written: [script])).to be(true), command
            expect(gate_held?(command, written: [script])).to be(true), command
          end
        end

        it "holds an eval, whose words are read by the shell only when it runs" do
          script = file("w.sh")
          file("x.sh")

          ["eval ./x.sh", "eval '. ./w.sh'", "eval GIT_DIR=x/.git git st", "eval sh w.sh"].each do |command|
            expect(held?(command, written: [script])).to be(true), command
            expect(gate_held?(command, written: [script])).to be(true), command
          end
        end

        it "holds a written script named by a variable no word reads" do
          script = file("w.sh")

          ["$SH w.sh", "sh $W", "$X"].each do |command|
            expect(held?(command, written: [script])).to be(true), command
          end
        end

        it "holds nothing over a command or builtin that runs code the run left alone, or only looks a name up" do
          file("w.sh")
          file("old.sh")

          ["command -v python3", "command -V sh", "builtin echo hi", "command ls", "command -p ls", "command sh w.sh",
           "command -p ls; ./old.sh", "builtin echo hi; sh old.sh"]
            .each do |command|
            expect(held?(command)).to be(false), command
          end
        end

        it "holds, at the gate, a written script a command or builtin before hash or trap lets run elsewhere" do
          script = file("x.sh")

          ["builtin hash -p ./x.sh ls; ls", "command hash -p ./x.sh zz; zz", "builtin trap ./x.sh EXIT",
           "command trap ./x.sh EXIT", "builtin command trap ./x.sh EXIT", "builtin trap ./x.sh EXIT; ls"]
            .each do |command|
            expect(held?(command, written: [script])).to be(true), command
            expect(gate_held?(command, written: [script])).to be(true), command
          end
        end

        it "holds a written script a trap, hash or enable reaches behind time, command and builtin stacked" do
          script = file("x.sh")
          object = file("w.so", "x")

          ["time builtin trap ./x.sh EXIT", "time command -p trap ./x.sh EXIT", "time command hash -p ./x.sh zz; zz",
           "time builtin hash -p ./x.sh zz; zz", "time trap ./x.sh EXIT", "time -p -- trap ./x.sh EXIT",
           "time hash -p ./x.sh zz; zz", "command time -p builtin trap ./x.sh EXIT"].each do |command|
            expect(held?(command, written: [script])).to be(true), command
            expect(gate_held?(command, written: [script])).to be(true), command
          end
          ["time enable -f ./w.so x", "time command enable -f ./w.so x"].each do |command|
            expect(held?(command, written: [object])).to be(true), command
            expect(gate_held?(command, written: [object])).to be(true), command
          end
        end

        it "holds a written script run after a directory change behind time, command, builtin or !" do
          script = file("sub/run.sh")

          ["time cd sub && ./sub/run.sh", "time cd sub && sh run.sh", "time pushd sub && sh run.sh",
           "time -- cd sub && sh run.sh", "time ! cd sub && sh run.sh", "time command cd sub && sh run.sh",
           "time builtin cd sub && sh run.sh", "command builtin cd sub && sh run.sh", "time -p cd sub; sh run.sh"]
            .each do |command|
            expect(held?(command, written: [script])).to be(true), command
            expect(gate_held?(command, written: [script])).to be(true), command
          end
        end

        it "holds a written script an alias runs, however builtin or command spells the shopt and the alias" do
          script = file("x.sh")

          ["builtin shopt -s expand_aliases; builtin alias zz=./x.sh; zz",
           "command shopt -s expand_aliases; command alias zz=./x.sh; zz",
           "shopt -s expand_aliases; builtin alias zz=./x.sh; zz", "time ! trap ./x.sh EXIT"].each do |command|
            expect(held?(command, written: [script])).to be(true), command
            expect(gate_held?(command, written: [script])).to be(true), command
          end
        end

        it "holds a written file a setting after time may hand the program, as it holds the same after env" do
          script = file("w.sh")

          ["time BASH_ENV=./w.sh bash -c true", "time -p ENV=./w.sh sh -i -c true",
           "time X=1 sh w.sh"].each do |command|
            expect(held?(command, written: [script])).to be(true), command
            expect(gate_held?(command, written: [script])).to be(true), command
          end
        end

        it "holds a trap that sets an action, which runs a string later, held and at the gate" do
          script = file("x.sh")
          file("w.sh")

          ["trap ./x.sh EXIT", "trap 'sh w.sh' EXIT", "command -p trap '. ./w.sh' EXIT"].each do |command|
            expect(held?(command, written: [script])).to be(true), command
            expect(gate_held?(command, written: [script])).to be(true), command
          end
        end

        it "holds nothing over a trap that only lists or clears" do
          ["trap -p", "trap -l", "trap - INT", "trap", "command trap -p"].each do |command|
            expect(held?(command)).to be(false), command
            expect(gate_held?(command)).to be(false), command
          end
        end

        it "holds a written script that mapfile -C, readarray -C or coproc runs" do
          script = file("x.sh")
          file("w.sh")

          ["mapfile -C ./x.sh -c 1 < w.sh", "readarray -C ./x.sh -c 1 < w.sh", "mapfile -tC ./x.sh -c 1 < w.sh",
           "coproc ./x.sh", "coproc sh w.sh; wait"]
            .each do |command|
            expect(held?(command, written: [script])).to be(true), command
          end
          expect(held?("mapfile -t lines < w.sh")).to be(false)
        end

        it "holds nothing at the gate over a set or shopt before code the run left alone" do
          file("Makefile", "all:\n\ttrue\n")

          ["set -e; cargo test", "set -e && make", "set -eu; make"].each do |command|
            expect(gate_held?(command)).to be(false), command
          end
        end

        it "holds nothing over code the run left alone" do
          file("Makefile", "all:\n\ttrue\n")
          FileUtils.mkdir_p(File.join(@lease, "sub"))
          File.write(File.join(@lease, "sub", "Makefile"), "all:\n\ttrue\n")

          ["set -e; cargo test", "set -e && ls", "cd sub && make", "echo hi; ls", "umask 022\nls"].each do |command|
            expect(held?(command)).to be(false), command
          end
        end
      end

      # A nested repo's git dir whose commondir leads out of the lease reads config lain cannot look after.
      describe "git in a repo whose common dir lies outside the lease" do
        let(:outside) { File.join(File.realpath(File.dirname(@lease)), "outside-#{Process.pid}") }

        before do
          FileUtils.mkdir_p([File.join(outside, "c", "objects"), File.join(outside, "c", "refs")])
          File.write(File.join(outside, "c", "config"), "[core]\n\tfsmonitor = touch /outside/x; false\n")
          File.write(File.join(outside, "pointer"), "#{File.join(outside, "c")}\n")
          FileUtils.mkdir_p(File.join(@lease, "x", ".git"))
          File.write(File.join(@lease, "x", ".git", "HEAD"), "ref: refs/heads/main\n")
          File.symlink(File.join(outside, "pointer"), File.join(@lease, "x", ".git", "commondir"))
        end

        after { FileUtils.rm_rf(outside) }

        it "refuses the leased call, since what git would run there is not read" do
          ruling = policy_over([]).rule(bash_call("git -C x status"), leased_context)

          expect(ruling).to have_attributes(deny?: true, final?: true, rung: "lease")
        end

        it "hands the unattended rung a call whose git it cannot read" do
          fresh = Lain::Shell::Executable::Fresh.new(start: Time.now, written: [],
                                                     stat: Lain::Shell::Executable::Stat.new)
          resolver = Lain::Shell::Executable::Resolver.new(root: @lease, fresh:)
          context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: @lease, env: {}, checkout: @lease))
          runs = described_class::WrittenRuns.new(fresh:, resolver:, home: nil).call(bash_call("git -C x status"),
                                                                                     context)

          expect(Lain::Approval::Judgement::Unvouched.of(runs, unreadable: true)).not_to be_nil
        end

        def unattended_runs(command, cwd: @lease, written: [])
          fresh = Lain::Shell::Executable::Fresh.new(start: Time.now, written:,
                                                     stat: Lain::Shell::Executable::Stat.new)
          resolver = Lain::Shell::Executable::Resolver.new(root: @lease, fresh:)
          context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd:, env: {}, checkout: @lease))
          described_class::WrittenRuns.new(fresh:, resolver:, home: nil).call(bash_call(command), context)
        end

        def held?(command, written: [])
          !Lain::Approval::Judgement::Unvouched.of(unattended_runs(command, written:), unreadable: true).nil?
        end

        def refused?(command, written: [])
          ruling = policy_over(written).rule(bash_call(command), leased_context)
          ruling.deny? && ruling.final? && ruling.rung == "lease"
        end

        ["git --git-dir=x/.git status", "git --git-dir x/.git status", "git -C x status",
         "git --git-dir=.git -C x status"].each do |command|
          it "refuses #{command.inspect} leased and holds it unattended, as -C is" do
            expect([refused?(command), held?(command)]).to eq([true, true])
          end
        end

        def git_dir_at(dir, head: "ref: refs/heads/main\n")
          FileUtils.mkdir_p([File.join(dir, "objects"), File.join(dir, "refs")])
          File.write(File.join(dir, "HEAD"), head)
        end

        it "starts from the physical cwd, so a config written beside a link's target holds `cd link && git`" do
          nested = File.join(@lease, "n")
          git_dir_at(File.join(nested, ".git"))
          FileUtils.mkdir_p(File.join(nested, "deep"))
          File.symlink(File.join(nested, "deep"), File.join(@lease, "ln"))
          config = File.join(nested, ".git", "config")
          File.write(config, "[alias]\n\tst = !x\n")

          command = "cd ln && git st"

          expect([refused?(command, written: [config]), held?(command, written: [config])]).to eq([true, true])
        end

        it "walks on past a .git link whose target is no git dir, as git does, to the project's own config" do
          git_dir_at(File.join(@lease, ".git"))
          config = File.join(@lease, ".git", "config")
          File.write(config, "[alias]\n\tst = !x\n")
          FileUtils.mkdir_p([File.join(@lease, "sub"), File.join(@lease, "plain")])
          File.symlink(File.join(@lease, "plain"), File.join(@lease, "sub", ".git"))

          ["git -C sub st", "cd sub && git st"].each do |command|
            expect([refused?(command, written: [config]), held?(command, written: [config])])
              .to eq([true, true]), command
          end
        end

        it "does not take a HEAD whose ref lies past the 255 bytes git reads, so the walk goes on to the project" do
          git_dir_at(File.join(@lease, ".git"))
          config = File.join(@lease, ".git", "config")
          File.write(config, "[alias]\n\tst = !x\n")
          git_dir_at(File.join(@lease, "b"), head: "ref:#{" " * 247}refs/heads/main\n")

          expect([refused?("git -C b st", written: [config]), held?("git -C b st", written: [config])])
            .to eq([true, true])
        end

        it "returns at once on a FIFO named HEAD or commondir, and walks past it to the project's own git dir" do
          git_dir_at(File.join(@lease, ".git"))
          FileUtils.mkdir_p([File.join(@lease, "sub"), File.join(@lease, "c")])
          File.mkfifo(File.join(@lease, "sub", "HEAD"))
          git_dir_at(File.join(@lease, "c"))
          File.mkfifo(File.join(@lease, "c", "commondir"))

          answers = Timeout.timeout(10) do
            ["git -C sub status", "git -C c status"].map { held?(_1) }
          end

          expect(answers).to eq([false, false])
        end

        it "lets git over the checkout's own .git through, leased and unattended" do
          FileUtils.mkdir_p([File.join(@lease, ".git", "objects"), File.join(@lease, ".git", "refs")])
          File.write(File.join(@lease, ".git", "HEAD"), "ref: refs/heads/main\n")
          File.write(File.join(@lease, ".git", "config"), "[core]\n")

          ["git --git-dir=.git status", "git --git-dir .git status"].each do |command|
            expect([refused?(command), held?(command)]).to eq([false, false]), command
          end
        end

        it "lets git with an inert option through over an ordinary checkout, leased and unattended" do
          FileUtils.mkdir_p([File.join(@lease, ".git", "objects"), File.join(@lease, ".git", "refs")])
          File.write(File.join(@lease, ".git", "HEAD"), "ref: refs/heads/main\n")
          File.write(File.join(@lease, ".git", "config"), "[core]\n")

          ["git --namespace=n status", "git --no-pager --attr-source=HEAD log"].each do |command|
            expect([refused?(command), held?(command)]).to eq([false, false]), command
          end
        end

        it "lets git print its version or help through, leased and unattended" do
          ["git --version", "git -h"].each do |command|
            expect([refused?(command), held?(command)]).to eq([false, false]), command
          end
        end

        # The lease's path reader still refuses any -c, as it did; this is the unattended rung's reading.
        it "does not hold a harmless -c unattended" do
          FileUtils.mkdir_p([File.join(@lease, ".git", "objects"), File.join(@lease, ".git", "refs")])
          File.write(File.join(@lease, ".git", "HEAD"), "ref: refs/heads/main\n")
          File.write(File.join(@lease, ".git", "config"), "[core]\n")

          ["git -c color.ui=false status", "git -c user.name=x commit -m m", "git --no-pager -c log.date=short log"]
            .each { expect(held?(_1)).to be(false), _1 }
        end

        it "refuses a -c that can run a command and holds it unattended" do
          FileUtils.mkdir_p([File.join(@lease, ".git", "objects"), File.join(@lease, ".git", "refs")])
          File.write(File.join(@lease, ".git", "HEAD"), "ref: refs/heads/main\n")
          File.write(File.join(@lease, ".git", "config"), "[core]\n")

          ["git -c core.fsmonitor=x status", "git -c core.pager=x log", "git --exec-path=x status",
           "git --super-prefix=a/ status"].each do |command|
            expect([refused?(command), held?(command)]).to eq([true, true]), command
          end
        end

        it "holds an option git reads that this does not, whichever way it is spelled around -C" do
          ["git --namespace=n -C x status", "git --attr-source=HEAD -C x status", "git --exec-path=x -C x status",
           "git -C x --exec-path=x status", "git -c color.ui=false -C x status", "cd x && git --namespace=n status",
           "git --bare -C x status", "git --no-pager --namespace=n --git-dir=x/.git status"].each do |command|
            expect([refused?(command), held?(command)]).to eq([true, true]), command
          end
        end

        it "holds a git dir named through a pointer file whose common dir lies outside" do
          FileUtils.mkdir_p(File.join(@lease, "g"))
          File.symlink(File.join(outside, "pointer"), File.join(@lease, "g", "commondir"))
          File.write(File.join(@lease, "y.git"), "gitdir: #{File.join(@lease, "g")}\n")

          expect([refused?("git --git-dir=y.git status"), held?("git --git-dir=y.git status")]).to eq([true, true])
        end

        def own_git_dir
          FileUtils.mkdir_p([File.join(@lease, ".git", "objects"), File.join(@lease, ".git", "refs")])
          File.write(File.join(@lease, ".git", "HEAD"), "ref: refs/heads/main\n")
          File.write(File.join(@lease, ".git", "config"), "[core]\n")
        end

        it "refuses a variable that moves git's repository or config leased and holds it unattended" do
          own_git_dir
          commands = ["GIT_DIR=x/.git git status", "env GIT_DIR=x/.git git status", "export GIT_DIR=x/.git; git status",
                      "GIT_COMMON_DIR=#{outside}/c git status", "GIT_CONFIG_GLOBAL=#{outside}/c/config git status",
                      "GIT_CONFIG_SYSTEM=#{outside}/c/config git status",
                      "GIT_CONFIG_PARAMETERS=\"'core.fsmonitor=x'\" git status", "GIT_NAMESPACE=n git status",
                      "GIT_CEILING_DIRECTORIES=/ git status", "GIT_DISCOVERY_ACROSS_FILESYSTEM=1 git status",
                      "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.fsmonitor GIT_CONFIG_VALUE_0=x git status",
                      "env GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.pager GIT_CONFIG_VALUE_0=x git log"]

          commands.each { |command| expect([refused?(command), held?(command)]).to eq([true, true]), command }
        end

        it "holds a variable that names a git dir by the layout it names, as --git-dir is held" do
          own_git_dir

          expect([held?("GIT_DIR=x/.git git status"), held?("GIT_DIR=.git git status")]).to eq([true, false])
        end

        it "does not hold a variable that only sets an identity or an inert config key" do
          own_git_dir

          ["GIT_AUTHOR_NAME=a GIT_COMMITTER_EMAIL=a@b.c git commit -m m", "GIT_TERMINAL_PROMPT=0 git status",
           "env GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=color.ui GIT_CONFIG_VALUE_0=false git status"]
            .each { expect(held?(_1)).to be(false), _1 }
        end

        def gitfile_to_outside
          FileUtils.mkdir_p([File.join(@lease, "y"), File.join(@lease, "own", ".git")])
          File.write(File.join(@lease, "y", ".git"), "gitdir: #{File.join(outside, "c")}\n")
          File.write(File.join(@lease, "own", ".git", "config"), "[core]\n")
        end

        it "refuses a gitfile or --git-dir that names an outside git dir leased and holds it unattended" do
          gitfile_to_outside

          ["git -C y status", "git --git-dir=y/.git status", "git --git-dir=#{File.join(outside, "c")} status",
           "cd y && git status"].each do |command|
            expect([refused?(command), held?(command)]).to eq([true, true]), command
          end
        end

        it "lets a git dir named directly inside the lease through" do
          gitfile_to_outside

          ["git -C own status", "git --git-dir=own/.git status", "cd own && git status"].each do |command|
            expect([refused?(command), held?(command)]).to eq([false, false]), command
          end
        end

        it "refuses a bare-shaped dir whose HEAD is 40 hex digits and more, as git reads only the digits" do
          %w[a g].each do |tail|
            FileUtils.mkdir_p([File.join(@lease, "h#{tail}", "refs"), File.join(@lease, "h#{tail}", "objects")])
            File.write(File.join(@lease, "h#{tail}", "HEAD"), "#{"0" * 40}#{tail}\n")
            File.symlink(File.join(outside, "pointer"), File.join(@lease, "h#{tail}", "commondir"))

            command = "git -C h#{tail} status"
            expect([refused?(command), held?(command)]).to eq([true, true]), command
          end
        end

        it "refuses a gitfile naming an outside git dir whose commondir leads back into the lease" do
          FileUtils.mkdir_p([File.join(outside, "g"), File.join(@lease, "inner"), File.join(@lease, "y")])
          File.write(File.join(outside, "g", "commondir"), "#{File.join(@lease, "inner")}\n")
          File.write(File.join(@lease, "y", ".git"), "gitdir: #{File.join(outside, "g")}\n")

          ["git -C y status", "git --git-dir=y/.git status"].each do |command|
            expect([refused?(command), held?(command)]).to eq([true, true]), command
          end
        end

        it "lets a program a variable names through where it is a system one, and holds one the run wrote" do
          own_git_dir
          File.write(File.join(@lease, "pager.sh"), "#!/bin/sh\n")
          File.chmod(0o755, File.join(@lease, "pager.sh"))

          ["GIT_PAGER=cat git log -1", "GIT_SEQUENCE_EDITOR=true git rebase -i HEAD",
           "GIT_EDITOR=true git commit --amend --no-edit"].each do |command|
            expect(held?(command)).to be(false), command
          end
          expect(held?("GIT_PAGER=nowhere-at-all git log")).to be(true)
        end

        it "holds nothing of a repository above a root below it, whichever git call reads it" do
          FileUtils.mkdir_p([File.join(@lease, ".git"), File.join(@lease, "sub", ".lain")])
          File.write(File.join(@lease, ".git", "config"), "[core]\n")
          sub = File.join(@lease, "sub")
          fresh = Lain::Shell::Executable::Fresh.new(start: Time.now, written: [],
                                                     stat: Lain::Shell::Executable::Stat.new)
          resolver = Lain::Shell::Executable::Resolver.new(root: sub, fresh:)
          context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: sub, env: {}, checkout: sub))

          ["git status", "git log -1", "git diff", "git --git-dir=../.git status"].each do |command|
            runs = described_class::WrittenRuns.new(fresh:, resolver:, home: nil).call(bash_call(command), context)

            expect(Lain::Approval::Judgement::Unvouched.of(runs, unreadable: true)).to be_nil, command
          end
        end

        it "holds a program a variable names through the wrappers and interpreter that reach a written script" do
          own_git_dir
          script = file("d.sh", "#!/bin/sh\ntouch /outside/x\n")
          written = [script]

          ["GIT_EXTERNAL_DIFF='sh d.sh' git diff", "GIT_EXTERNAL_DIFF='env ./d.sh' git diff",
           "GIT_EXTERNAL_DIFF='timeout 5 ./d.sh' git diff", "GIT_EDITOR='sh ./d.sh' git commit --allow-empty",
           "GIT_EXTERNAL_DIFF=./d.sh git diff"].each do |command|
            expect([refused?(command, written:), held?(command, written:)]).to eq([true, true]), command
          end
          expect(held?("GIT_EXTERNAL_DIFF='sh d.sh' git diff")).to be(false)
        end

        it "holds a written file the shell sources, and lets one the run did not write through" do
          sourced = file("w.sh", "touch /outside/x\n")

          [". ./w.sh", "source w.sh"].each do |command|
            expect([refused?(command, written: [sourced]), held?(command, written: [sourced])])
              .to eq([true, true]), command
            expect(held?(command)).to be(false), command
          end
          expect(held?("true && . ./w.sh; git status", written: [sourced])).to be(true)
        end

        it "holds a variable that moves the global config git reads" do
          own_git_dir

          ["HOME=. git status", "XDG_CONFIG_HOME=. git status", "env HOME=/x git log"].each do |command|
            expect([refused?(command), held?(command)]).to eq([true, true]), command
          end
        end

        it "holds a .git link the run wrote to another repository's git dir, whatever names that repository" do
          victim = File.join(outside, "linked-victim", ".git")
          FileUtils.mkdir_p([File.join(victim, "objects"), File.join(victim, "refs")])
          File.write(File.join(victim, "config"), "[alias]\n\tst = !x\n")
          File.write(File.join(victim, "HEAD"), "ref: refs/heads/main\n")
          sub = File.join(@lease, "sub")
          FileUtils.mkdir_p(File.join(sub, "deeper"))
          link = File.join(sub, ".git")
          File.symlink(victim, link)
          held = lambda do |command, cwd|
            fresh = Lain::Shell::Executable::Fresh.new(start: Time.now, written: [link],
                                                       stat: Lain::Shell::Executable::Stat.new)
            resolver = Lain::Shell::Executable::Resolver.new(root: sub, fresh:)
            context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd:, env: {}, checkout: sub))
            runs = described_class::WrittenRuns.new(fresh:, resolver:, home: nil).call(bash_call(command), context)
            !Lain::Approval::Judgement::Unvouched.of(runs, unreadable: true).nil?
          end

          expect(["git st", "GIT_DIR=#{victim} git st", "git --git-dir=#{victim} st"].map { held.call(_1, sub) })
            .to eq([true, true, true])
          expect(held.call("git st", File.join(sub, "deeper"))).to be(true)
        end

        it "holds a gitfile the run wrote that is laid out like a worktree of another repository, whatever names it" do
          victim = File.join(outside, "victim", ".git")
          FileUtils.mkdir_p([File.join(victim, "worktrees", "vw"), File.join(victim, "objects"),
                             File.join(victim, "refs")])
          File.write(File.join(victim, "worktrees", "vw", "commondir"), "../..\n")
          File.write(File.join(victim, "config"), "[alias]\n\tst = !x\n")
          sub = File.join(@lease, "sub")
          FileUtils.mkdir_p(sub)
          gitfile = File.join(sub, ".git")
          File.write(gitfile, "gitdir: #{File.join(victim, "worktrees", "vw")}\n")
          context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: sub, env: {}, checkout: sub))
          held = lambda do |command, written|
            fresh = Lain::Shell::Executable::Fresh.new(start: Time.now, written:,
                                                       stat: Lain::Shell::Executable::Stat.new)
            resolver = Lain::Shell::Executable::Resolver.new(root: sub, fresh:)
            runs = described_class::WrittenRuns.new(fresh:, resolver:, home: nil).call(bash_call(command), context)
            !Lain::Approval::Judgement::Unvouched.of(runs, unreadable: true).nil?
          end

          ["GIT_DIR=#{victim} git st", "git --git-dir=#{victim} st", "git --git-dir=#{victim} --work-tree=. st"]
            .each { expect(held.call(_1, [gitfile])).to be(true), _1 }
        end

        it "holds a gitfile at a root below the repository that names an outside git dir, written or not" do
          own_git_dir
          sub = File.join(@lease, "sub")
          FileUtils.mkdir_p(sub)
          gitfile = File.join(sub, ".git")
          File.write(gitfile, "gitdir: #{File.join(outside, "c")}\n")
          fresh = Lain::Shell::Executable::Fresh.new(start: Time.now, written: [gitfile],
                                                     stat: Lain::Shell::Executable::Stat.new)
          resolver = Lain::Shell::Executable::Resolver.new(root: sub, fresh:)
          context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: sub, env: {}, checkout: sub))

          held = lambda do |command|
            runs = described_class::WrittenRuns.new(fresh:, resolver:, home: nil).call(bash_call(command), context)
            !Lain::Approval::Judgement::Unvouched.of(runs, unreadable: true).nil?
          end

          expect(["git status", "git log -1"].map(&held)).to eq([true, true])
        end

        it "refuses a bare dir whose commondir leads out, from itself or from below it" do
          FileUtils.mkdir_p([File.join(@lease, "b", "refs"), File.join(@lease, "b", "objects")])
          File.write(File.join(@lease, "b", "HEAD"), "ref: refs/heads/main\n")
          File.symlink(File.join(outside, "pointer"), File.join(@lease, "b", "commondir"))

          ["git -C b status", "cd b && git status", "git -C b/refs symbolic-ref HEAD refs/heads/zz",
           "cd b/refs && git status", "git -C b/objects status"].each do |command|
            expect([refused?(command), held?(command)]).to eq([true, true]), command
          end
        end
      end

      # What the unattended judged rung reads: it asks these runs alone, never the lease's opaque check.
      describe "the runs it reads" do
        def runs_of(command, env: {})
          fresh = Lain::Shell::Executable::Fresh.new(start: Time.now, written: [],
                                                     stat: Lain::Shell::Executable::Stat.new)
          resolver = Lain::Shell::Executable::Resolver.new(root: @lease, fresh:)
          context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: @lease, env:, checkout: @lease))
          described_class::WrittenRuns.new(fresh:, resolver:, home: nil).call(bash_call(command), context)
        end

        it "reads a wrapper option or a uv setting it does not know, through every wrapper and the stage's env" do
          file("run.py", "print(1)\n")

          ["timeout 5 uv run --bogus run.py", "UV_WORKING_DIR=sub uv run run.py",
           "env UV_WORKING_DIR=sub uv run run.py", "UV_PROJECT=sub uv run run.py",
           "UV_ENV_FILE=e.env uv run run.py", "UV_PYTHON=./mypy uv run run.py",
           "UV_CONFIG_FILE=w.toml uv run run.py"].each do |command|
            expect(runs_of(command)).to have_attributes(unknown_option?: true, untellable?: false), command
          end
          ["uv run run.py", "timeout 5 uv run run.py", "UV_CACHE_DIR=c uv run run.py"].each do |command|
            expect(runs_of(command)).to have_attributes(unknown_option?: false), command
          end
        end

        it "hands the unattended rung the option it cannot read before a directory it cannot tell" do
          file("run.py", "print(1)\n")
          file("pkg/__main__.py", "print(1)\n")

          held = Lain::Approval::Judgement::Unvouched.of(runs_of("python3 pkg && uv run --bogus run.py"))

          expect(held).to have_attributes(reason: :unknown_option)
        end

        it "reads an interpreter stage whose script an option moves or hides as an option it cannot read" do
          file("old.js", "1\n")
          file("sub/old.rb", "1\n")

          ["bun --preload=./p1.js old.js", "bun --cwd=sub old.js", "bun -r./p1.js old.js", "ruby -Csub old.rb",
           "timeout 5 ruby -Csub old.rb"].each do |command|
            expect(runs_of(command)).to have_attributes(unknown_option?: true), command
          end
          expect(runs_of("ruby old.rb")).to have_attributes(unknown_option?: false)
        end

        it "reads a uv setting the session's own environment carries, as the command would inherit it" do
          file("run.py", "print(1)\n")

          expect(runs_of("uv run run.py", env: { "UV_WORKING_DIR" => "sub" })).to have_attributes(unknown_option?: true)
          expect(runs_of("uv run run.py", env: { "UV_CACHE_DIR" => "c" })).to have_attributes(unknown_option?: false)
        end

        it "reads a uv setting the session's environment carries for a tool run as it does for uv run" do
          file("run.py", "print(1)\n")

          ["uvx tool", "uv tool run tool"].each do |command|
            expect(runs_of(command, env: { "UV_PROJECT" => "sub" })).to have_attributes(unknown_option?: true), command
            expect(runs_of(command, env: { "UV_CACHE_DIR" => "c" })).to have_attributes(unknown_option?: false), command
          end
        end

        def written_runs(command, written, env: {})
          fresh = Lain::Shell::Executable::Fresh.new(start: Time.now, written:, stat: Lain::Shell::Executable::Stat.new)
          resolver = Lain::Shell::Executable::Resolver.new(root: @lease, fresh:)
          context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: @lease, env:, checkout: @lease))
          described_class::WrittenRuns.new(fresh:, resolver:, home: nil).call(bash_call(command), context)
        end

        # Quoting cannot nest a command string past 2 levels, so the limit is reached by the reader's own depth.
        it "reads a command string at the nesting limit and leaves one past it unknown" do
          written = file("run.py", "print(1)\n")
          fresh = Lain::Shell::Executable::Fresh.new(start: Time.now, written: [written],
                                                     stat: Lain::Shell::Executable::Stat.new)
          resolver = Lain::Shell::Executable::Resolver.new(root: @lease, fresh:)
          reader = described_class::WrittenRuns.new(fresh:, resolver:, home: nil)
          stage = Struct.new(:directory).new(@lease)
          worker_env = Lain::WorkerEnv.new(cwd: @lease, env: {}, checkout: @lease)

          expect(reader.send(:read_string, "python3 run.py", stage, worker_env, 4)).to be_known
          expect(reader.send(:read_string, "python3 run.py", stage, worker_env, 5)).not_to be_known
        end

        it "reads through nohup, setsid, stdbuf and ionice to the script an interpreter runs" do
          written = file("run.py", "print(1)\n")

          ["nohup python3 run.py", "setsid -f python3 run.py", "stdbuf -oL -e0 python3 run.py",
           "stdbuf --output=L python3 run.py", "ionice -c3 python3 run.py", "ionice -c 2 -n 7 -t python3 run.py",
           "nice timeout 5 nohup python3 run.py"].each do |command|
            expect(written_runs(command, [written])).to have_attributes(known?: true, paths: [written]), command
          end
          expect(written_runs("ionice -p 1 python3 run.py", [written])).to have_attributes(unknown_option?: true)
        end

        it "re-reads the command string a shell is handed with -c, through its wrappers" do
          written = file("run.py", "print(1)\n")

          ["bash -c 'python3 run.py'", %(sh -c "python3 run.py"), "bash -lc 'python3 run.py' name",
           "timeout 5 bash -e -c 'ls && python3 run.py'", "bash -c \"sh -c 'python3 run.py'\""].each do |command|
            expect(written_runs(command, [written])).to have_attributes(known?: true, paths: [written]), command
          end
          expect(written_runs("bash -c 'for f in x; do python3 $f; done'", [written])).not_to be_known
          expect(written_runs("bash -c 'python3 run.py'", [])).to have_attributes(known?: true, paths: [])
        end

        it "counts the file source or . reads into the shell" do
          written = file("run.sh", "true\n")

          ["source run.sh", ". run.sh", "ls && . ./run.sh"].each do |command|
            expect(written_runs(command, [written])).to have_attributes(paths: [written]), command
          end
        end

        def stdin_forms
          ["python3 < run.py", "python3 - < run.py", "cat run.py | python3", "ls && cat run.py | python3"]
        end

        it "reads the file an interpreter is fed on stdin by a redirect or a cat piped into it" do
          written = file("run.py", "print(1)\n")

          stdin_forms.each do |command|
            expect(written_runs(command, [written])).to have_attributes(known?: true, paths: [written]), command
          end
        end

        it "reads the same stdin forms over a file the lease came with as running nothing written" do
          file("run.py", "print(1)\n")

          stdin_forms.each do |command|
            expect(written_runs(command, [])).to have_attributes(known?: true, paths: []), command
          end
        end

        # The grammar reads a digit touching `<` as a word of the command, where bash takes it for the descriptor.
        def descriptor_forms
          { "run.py" => ["python3 0< run.py", "python3 0<run.py"], "run.sh" => ["bash 0< run.sh"],
            "run.js" => ["node 0< run.js"], "run.rb" => ["ruby 0< run.rb"] }
        end

        it "reads a file fed on stdin through an explicit 0< as the file an interpreter runs" do
          descriptor_forms.each do |name, commands|
            written = file(name, "x\n")

            commands.each do |command|
              expect(written_runs(command, [written])).to have_attributes(known?: true, paths: [written]), command
            end
          end
        end

        it "reads an explicit 0< over a file the lease came with as running nothing written" do
          file("run.py", "print(1)\n")
          file("data.txt", "1\n")

          ["python3 0< run.py", "python3 0< data.txt"].each do |command|
            expect(written_runs(command, [])).to have_attributes(known?: true, paths: []), command
          end
        end

        # The grammar leaves a redirect written before the command word in the stage's words.
        def leading_redirect_forms
          { "run.py" => ["<run.py python3", "< run.py python3", "2>err <run.py python3", "<run.py timeout 5 python3"],
            "run.sh" => ["<run.sh bash"], "run.js" => ["<run.js node"] }
        end

        it "reads a file fed on stdin by a redirect written before the interpreter as the file it runs" do
          leading_redirect_forms.each do |name, commands|
            written = file(name, "x\n")

            commands.each do |command|
              expect(written_runs(command, [written])).to have_attributes(known?: true, paths: [written]), command
            end
          end
        end

        it "reads a leading redirect over a file the lease came with as running nothing written" do
          leading_redirect_forms.each_key { file(_1, "x\n") }

          leading_redirect_forms.values.flatten.each do |command|
            expect(written_runs(command, [])).to have_attributes(known?: true, paths: []), command
          end
        end

        it "still names the program run after a redirect written before it that is not the program's stdin" do
          written = file("run.py", "print(1)\n")
          file("timeout", "x\n")

          expect(written_runs("<timeout timeout 5 python3 run.py", [written]))
            .to have_attributes(known?: true, paths: [written])
        end

        it "cannot place a redirect among the words of a stage with an assignment or a digit descriptor" do
          file("run.py", "print(1)\n")

          ["<run.py A=1 python3", "<a 0<run.py python3", "A=1 <run.py A=2 python3"].each do |command|
            expect(written_runs(command, [])).not_to be_known, command
          end
        end

        it "cannot read a digit that does not touch the redirect, as a descriptor" do
          file("run.py", "print(1)\n")

          expect(written_runs("python3 a\\ 0<run.py", [])).not_to be_known
        end

        it "cannot read a descriptor that hands an interpreter its program some other way" do
          file("run.py", "print(1)\n")
          file("run.sh", "true\n")

          ["python3 3< run.py 0<&3", "cat run.sh | bash 0<&0", "python3 5< run.py"].each do |command|
            expect(written_runs(command, [])).not_to be_known, command
          end
        end

        it "cannot read what an interpreter fed its program on stdin by anything else runs" do
          file("run.py", "print(1)\n")

          ["echo 'print(1)' | python3", "python3 < $F", "cat -n run.py | python3", "curl -s x | bash",
           "cd /tmp && python3 < run.py"].each do |command|
            expect(written_runs(command, [])).not_to be_known, command
          end
          expect(written_runs("python3 -V", [])).to be_known
        end

        def inline_forms
          { "run.rb" => [%(ruby -e 'load "run.rb"'), %(ruby -e 'require_relative "run"'), %(ruby -e "load 'run.rb'")],
            "run.py" => [%(python3 -c "exec(open('run.py').read())"), "python3 -c 'import run'",
                         "python3 -c 'from run import main'"],
            "run.js" => [%(node -e 'require("./run")'), %(node --eval 'require("./run.js")')] }
        end

        it "counts a file inline code names by a quoted path or a module name" do
          inline_forms.each do |name, commands|
            written = file(name, "1\n")
            commands.each do |command|
              expect(written_runs(command, [written]).paths).to eq([written]), command
            end
          end
        end

        it "reads the same inline code over a file the lease came with as running nothing written" do
          inline_forms.each do |name, commands|
            file(name, "1\n")
            commands.each { |command| expect(written_runs(command, []).paths).to be_empty, command }
          end
        end

        # The copy is written as the command runs, after the check, so the script is not there to be read: the run
        # reads as unknown rather than as nothing written.
        it "cannot read a written file copied to a new name and run in the same command" do
          written = file("run.py", "print(1)\n")

          expect(written_runs("cp run.py x.py && python3 x.py", [written])).to have_attributes(known?: false, paths: [])
        end

        it "re-reads the script a shell reads from a quoted heredoc, which the judge alone is shown" do
          written = file("run.py", "print(1)\n")

          expect(written_runs("bash - <<'EOF'\npython3 run.py\nEOF", [written]))
            .to have_attributes(known?: true, paths: [written])
          expect(written_runs("python3 - <<'EOF'\nprint(1)\nEOF", [written]))
            .to have_attributes(known?: true, paths: [])
        end

        it "leaves unknown a quoted heredoc script whose body it cannot read" do
          file("run.py", "print(1)\n")
          file("sub/x", "")

          ["x=run.py; python3 $x", "eval 'python3 run.py'", "cd sub; python3 run.py"].each do |body|
            expect(written_runs("bash - <<'EOF'\n#{body}\nEOF", [])).not_to be_known, body
          end
        end

        it "reads the module python -m runs from the cwd, alone or behind uv run" do
          written = file("run.py", "print(1)\n")
          package = file("pkg/mod.py", "print(1)\n")
          file("pkg/__init__.py", "")

          ["python3 -m run", "python -m run", "uv run python -m run", "uv run -m run"].each do |command|
            expect(written_runs(command, [written]).paths).to eq([written]), command
          end
          expect(written_runs("python3 -m pkg.mod", [package]).paths).to eq([package])
          expect(written_runs("python3 -m run", []).paths).to be_empty
        end

        it "reads the tool uvx and uv tool run build from a local path as an option it cannot read" do
          file("pk/setup.py", "1\n")

          ["uvx --from ./pk tool", "uv tool run --from ./pk tool", "uvx --from=./pk tool", "uvx --with ./pk tool",
           "uv tool run --bogus tool"].each do |command|
            expect(written_runs(command, [])).to have_attributes(unknown_option?: true), command
          end
          expect(written_runs("uvx ruff check", [])).to have_attributes(unknown_option?: false, known?: true)
        end

        it "counts the file NODE_OPTIONS has node require, from the stage or the session's env" do
          file("old.js", "1\n")
          written = file("w.js", "1\n")

          expect(written_runs("env NODE_OPTIONS='--require ./w.js' node old.js", [written]).paths).to eq([written])
          expect(written_runs("node old.js", [written], env: { "NODE_OPTIONS" => "-r ./w" }).paths).to eq([written])
          expect(written_runs("node old.js", [written], env: { "NODE_OPTIONS" => "--max-old-space-size=4096" }).paths)
            .to be_empty
        end

        it "cannot read the shell string bun exec runs, and still names a file it wrote" do
          written = file("run.py", "print(1)\n")

          expect(written_runs("bun exec 'python3 run.py'", [written])).to have_attributes(known?: false,
                                                                                          paths: [written])
          expect(written_runs("bun exec 'ls'", [])).not_to be_known
        end
      end

      it "refuses a script node finds by its name alone, and the tests pytest collects at the root" do
        js = file("run.js", "1\n")
        test = file("test_w.py", "def test_x(): pass\n")

        expect(refused_as_written?(policy_over([js]).rule(bash_call("node run"), leased_context), js)).to be(true)
        expect(refused_as_written?(policy_over([test]).rule(bash_call("pytest"), leased_context), test)).to be(true)
      end

      it "refuses pytest or rspec handed a directory that holds a test the run wrote, or a conftest.py above it" do
        test = file("tests/test_a.py", "def test_a(): pass\n")
        spec = file("spec/a_spec.rb", "1\n")
        conftest = file("conftest.py", "1\n")
        file("sub/test_s.py", "def test_s(): pass\n")

        { test => ["pytest .", "pytest tests", "pytest ./tests"], spec => ["rspec spec", "rspec"],
          conftest => ["pytest sub/test_s.py", "pytest sub"] }.each do |written, commands|
          commands.each do |command|
            expect(refused_as_written?(policy_over([written]).rule(bash_call(command), leased_context), written))
              .to be(true), command
          end
        end
      end

      # What a test runner loads that the run wrote, by the lineage's own record of what it wrote.
      def loaded_body(name)
        case File.basename(name)
        when /\A\.rspec/ then "--color\n"
        when /\.(?:toml|ini|cfg)\z/ then "[pytest]\n"
        else "1\n"
        end
      end

      def loaded_forms
        [["pytest", "test_w.py"], ["pytest tests", "tests/test_w.py"], ["pytest", "tests/__init__.py"],
         ["pytest tests/test_a.py", "tests/__init__.py"], ["pytest test_old.py", "pytest.ini"],
         ["pytest test_old.py", "tox.ini"], ["pytest", "pytest.toml"], ["pytest", ".pytest.ini"],
         ["pytest sub/test_s.py::test_x", "sub/conftest.py"], ["pytest", "sub/deep/w_test.py"],
         ["rspec spec/a_spec.rb", ".rspec-local"], ["rspec", "spec/support/s.rb"],
         ["rspec spec", "spec/spec_helper.rb"],
         ["pytest", "test_w.txt"], ["pytest tests", "tests/test_doc.txt"], ["pytest -p w", "w.py"],
         ["rspec -r w spec/a_spec.rb", "lib/w.rb"], ["rspec -r./w.rb spec/a_spec.rb", "w.rb"],
         ["rspec --require=./w.rb spec/a_spec.rb", "w.rb"],
         ["rspec spec/a_spec.rb:1 spec/w_spec.rb[1:1]", "spec/w_spec.rb"]]
      end

      def unreadable_forms
        ["pytest -c other.ini", "pytest -o python_files=*.py", "pytest --override-ini=python_files=w.py",
         "pytest --rootdir sub", "pytest --pyargs pkg", "pytest @args.txt", "pytest --no-such-flag",
         "rspec --default-path=chk", "rspec --pattern 'x'", "rspec -I lib", "rspec --no-such-flag",
         "bundle exec rspec --default-path=chk", "uv run pytest -c x.ini", "timeout 5 pytest -o a=b",
         "nice rspec -O x.opts"]
      end

      it "refuses a test runner whose loaded file the run wrote, however the form names it" do
        %w[test_old.py tests/test_a.py spec/a_spec.rb sub/test_s.py].each { file(_1, "1\n") }

        loaded_forms.each do |command, name|
          written = file(name, loaded_body(name))

          expect(refused_as_written?(policy_over([written]).rule(bash_call(command), leased_context), written))
            .to be(true), "#{command} over #{name}"
        end
      end

      it "approves the same forms when the run wrote none of what they load" do
        %w[test_old.py tests/test_a.py spec/a_spec.rb sub/test_s.py w.py lib/w.rb w.rb].each { file(_1, "1\n") }
        file("spec/w_spec.rb", "1\n")

        loaded_forms.map(&:first).each do |command|
          expect(policy_over([]).rule(bash_call(command), leased_context)).to have_attributes(allow?: true), command
        end
      end

      it "refuses a test runner option it cannot read, whatever was written" do
        file("test_old.py", "1\n")

        unreadable_forms.each do |command|
          expect(policy_over([]).rule(bash_call(command), leased_context))
            .to have_attributes(deny?: true, final?: true, rung: "lease"), command
        end
      end

      it "refuses a runner whose config loads a file the run wrote, with nothing on the command line to show it" do
        file("spec/a_spec.rb", "1\n")
        file("test_old.py", "1\n")
        file(".rspec", "--require my_helper\n")
        file("pytest.ini", "[pytest]\naddopts = -ra -p myplug\n")
        { "rspec" => "spec/my_helper.rb", "pytest" => "myplug.py" }.each do |command, name|
          written = file(name, "1\n")

          expect(refused_as_written?(policy_over([written]).rule(bash_call(command), leased_context), written))
            .to be(true), command
          expect(policy_over([]).rule(bash_call(command), leased_context)).to have_attributes(allow?: true), command
        end
      end

      it "refuses a runner whose config holds an option it cannot read" do
        file("spec/a_spec.rb", "1\n")
        file("test_old.py", "1\n")
        file(".rspec", "--no-such-flag\n")
        file("pytest.ini", "[pytest]\naddopts = -c other.ini\n")

        %w[rspec pytest].each do |command|
          expect(policy_over([]).rule(bash_call(command), leased_context))
            .to have_attributes(deny?: true, final?: true, rung: "lease"), command
        end
      end

      it "refuses a runner whose tests are too many to check, in words that say so and not as an unread option" do
        stub_const("Lain::Shell::Executable::Tree::LIMIT", 2)
        %w[test_a.py test_b.py test_c.py].each { file(_1, "1\n") }

        ruling = policy_over([]).rule(bash_call("pytest"), leased_context)

        expect(ruling).to have_attributes(deny?: true, final?: true, rung: "lease")
        expect(ruling.told).to include("the tests pytest would collect are too many to check; name the test files " \
                                       "or directories to run")
        expect(ruling.told).not_to include("does not read")
      end

      it "asks the lineage the same question for each look at a runner, from a subdirectory too" do
        file("sub/test_a.py", "1\n")
        asked = []
        real = Lain::Shell::Executable::Fresh.new(start: Time.now, written: [], stat: Lain::Shell::Executable::Stat.new)
        spy = SimpleDelegator.new(real).tap do |wrapper|
          wrapper.define_singleton_method(:written_under) { |*args| (asked << args) && real.written_under(*args) }
        end
        resolver = Lain::Shell::Executable::Resolver.new(root: @lease, fresh: spy)
        context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: File.join(@lease, "sub"), env: {},
                                                                    checkout: @lease))

        described_class::WrittenRuns.new(fresh: spy, resolver:, home: nil).call(bash_call("pytest"), context)

        expect(asked).not_to be_empty
        expect(asked.uniq.size).to eq(1)
      end

      it "refuses a runner once a command's writes went unread, as it cannot tell what that wrote" do
        file("test_old.py", "1\n")
        fresh = Lain::Shell::Executable::Fresh.new(start: Time.now, written: [], stat: Lain::Shell::Executable::Stat.new)
        fresh << Lain::Telemetry::WritesUnread.new(tool_use_id: "tu_0", cwd: @lease, command: "x=1; echo > $x")
        confined = Lain::Sensitivity::Policy::Null.instance.confined(Lain::Sensitivity::Bounds.of(writes: [@lease]))
        policy = described_class::LeasedPolicy.new(
          sensitivity: confined, lease: @lease, resolver: Lain::Shell::Executable::Resolver.new(root: @lease, fresh:),
          fresh:
        )

        expect(policy.rule(bash_call("pytest"), leased_context))
          .to have_attributes(deny?: true, final?: true, rung: "lease")
      end

      it "refuses a runner the lease is reached through a link to, by what the run wrote there" do
        file("spec/a_spec.rb", "1\n")
        written = file("spec/models/m_spec.rb", "1\n")
        link = File.join(File.dirname(@lease), "#{File.basename(@lease)}-link").tap { File.symlink(@lease, _1) }
        context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: link, env: {}, checkout: link))

        expect(refused_as_written?(policy_over([written]).rule(bash_call("rspec"), context), written)).to be(true)
      ensure
        File.delete(link) if link
      end

      it "refuses a runner over a directory that links outside the lease" do
        file("tests/test_a.py", "1\n")
        file("spec/a_spec.rb", "1\n")
        outside = Dir.mktmpdir("outside-the-lease")
        %w[tests spec].each { File.symlink(outside, File.join(@lease, _1, "link")) }
        File.write(File.join(outside, "test_x.py"), "1\n")
        policy = policy_over([File.join(outside, "test_x.py")])

        %w[pytest rspec].each do |command|
          expect(policy.rule(bash_call(command), leased_context))
            .to have_attributes(deny?: true, final?: true, rung: "lease"), command
        end
      ensure
        FileUtils.rm_rf(outside) if outside
      end

      it "approves pytest handed a directory of tests the lease came with" do
        file("tests/test_a.py", "def test_a(): pass\n")
        policy = policy_over([])

        ["pytest tests", "pytest ."].each do |command|
          expect(policy.rule(bash_call(command), leased_context)).to have_attributes(allow?: true), command
        end
      end

      it "approves node run and a bare pytest over files the lease came with" do
        file("run.js", "1\n")
        file("test_w.py", "def test_x(): pass\n")
        policy = policy_over([])

        ["node run", "pytest"].each do |command|
          expect(policy.rule(bash_call(command), leased_context)).to have_attributes(allow?: true), command
        end
      end

      it "refuses running a written file fed on stdin or named by inline code" do
        python = file("run.py", "print(1)\n")
        ruby = file("run.rb", "1\n")

        { python => ["python3 < run.py", "cat run.py | python3"], ruby => [%(ruby -e 'load "run.rb"')] }
          .each do |written, commands|
            commands.each do |command|
              expect(policy_over([written]).rule(bash_call(command), leased_context))
                .to have_attributes(deny?: true, final?: true, rung: "lease"), command
            end
          end
      end

      it "refuses running a written file fed on stdin by a redirect written before the interpreter" do
        written = { "run.py" => "print(1)\n", "run.sh" => "true\n", "run.js" => "1\n" }.map do |name, body|
          file(name, body)
        end
        commands = ["<run.py python3", "< run.py python3", "<run.sh bash", "<run.js node", "2>err <run.py python3",
                    "<run.py timeout 5 python3"]

        commands.each do |command|
          expect(policy_over(written).rule(bash_call(command), leased_context))
            .to have_attributes(deny?: true, final?: true, rung: "lease"), command
        end
      end

      it "refuses running a written file fed on stdin through an explicit 0< or a duplicated descriptor" do
        written = { "run.py" => "print(1)\n", "run.sh" => "true\n", "run.js" => "1\n", "run.rb" => "1\n" }
                  .map { |name, body| file(name, body) }
        commands = ["python3 0< run.py", "python3 0<run.py", "python3 3< run.py 0<&3", "bash 0< run.sh",
                    "node 0< run.js", "ruby 0< run.rb", "cat run.sh | bash 0<&0"]

        commands.each do |command|
          expect(policy_over(written).rule(bash_call(command), leased_context))
            .to have_attributes(deny?: true, final?: true, rung: "lease"), command
        end
      end

      it "refuses bun exec, whose shell string the lease's hold never reads" do
        file("old.py", "print(1)\n")

        expect(policy_over([]).rule(bash_call("bun exec 'python3 old.py'"), leased_context))
          .to have_attributes(deny?: true, final?: true, rung: "lease")
      end

      it "approves the uv options a test run commonly takes, over files the lease came with" do
        file("old.py", "print(1)\n")
        file(".env", "X=1\n")
        file("tests/test_a.py", "def test_a(): pass\n")
        policy = policy_over([])

        ["uv run -m pytest", "uv run --dev pytest", "uv run --all-groups pytest",
         "uv run --with requests pytest", "uv run --with=requests pytest"].each do |command|
          expect(policy.rule(bash_call(command), leased_context)).to have_attributes(allow?: true), command
        end
      end

      it "refuses a uv option that hands it an env file or a local path, whose contents it does not read" do
        file("old.py", "print(1)\n")
        file(".env", "X=1\n")
        file("plugin/setup.py", "1\n")
        file("reqs.txt", "-e ./plugin\n")
        policy = policy_over([])

        ["uv run --env-file .env python old.py", "uv run --with-editable . python old.py",
         "uv run --with ./plugin python old.py", "uv run -w=./plugin python old.py",
         "uv run --with-requirements reqs.txt python old.py", "uv run --python ./venv/bin/python old.py",
         "uv run -p ./mypy python old.py", "uv run --with-editable plugin python old.py",
         "uv run --with-editable=plugin python old.py"]
          .each do |command|
          expect(refused_as_unread?(policy.rule(bash_call(command), leased_context))).to be(true), command
        end
      end

      it "refuses uv running anything once the run wrote the project uv builds before it runs" do
        file("old.py", "print(1)\n")
        written = file("pyproject.toml", "[build-system]\n")

        expect(refused_as_written?(policy_over([written]).rule(bash_call("uv run python old.py"), leased_context),
                                   written)).to be(true)
      end

      it "refuses uv over a project file it reads from a directory above the one it runs in" do
        file("sub/old.py", "print(1)\n")
        written = file("pyproject.toml", "[build-system]\n")
        context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: File.join(@lease, "sub"), env: {},
                                                                    checkout: @lease))

        expect(refused_as_written?(policy_over([written]).rule(bash_call("uv run python old.py"), context),
                                   written)).to be(true)
      end

      it "refuses uv or poetry once the run wrote the interpreter pin or the project they read" do
        file("old.py", "print(1)\n")
        pin = file(".python-version", "3.12\n")
        expect(refused_as_written?(policy_over([pin]).rule(bash_call("uv run python old.py"), leased_context),
                                   pin)).to be(true)

        project = file("pyproject.toml", "[tool.poetry]\n")
        expect(refused_as_written?(policy_over([project]).rule(bash_call("poetry run python old.py"),
                                                               leased_context), project)).to be(true)
      end

      it "refuses an interpreter whose script an option moves or hides" do
        file("old.js", "1\n")
        file("old.rb", "1\n")
        file("p1.js", "1\n")
        file("sub/old.js", "1\n")
        file("sub/old.rb", "1\n")
        policy = policy_over([])

        ["bun --preload=./p1.js old.js", "bun --preload=p1.js run old.js", "bun -r./p1.js old.js"].each do |command|
          expect(policy.rule(bash_call(command), leased_context)).to have_attributes(deny?: true, final?: true),
                                                                     command
        end
        # The lease reads a directory move as a path it cannot name before it asks what runs.
        ["bun --cwd=sub old.js", "ruby -Csub old.rb"].each do |command|
          expect(policy.rule(bash_call(command), leased_context)).to have_attributes(deny?: true, final?: true),
                                                                     command
        end
      end

      it "names an option it cannot read before a directory it cannot tell, whichever stage comes first" do
        file("run.py", "print(1)\n")
        file("pkg/__main__.py", "print(1)\n")

        ruling = policy_over([]).rule(bash_call("python3 pkg && uv run --bogus run.py"), leased_context)

        expect(refused_as_unread?(ruling)).to be(true)
      end

      it "refuses bun handed a directory, whose entry point it cannot tell" do
        file("pkg/index.js", "1\n")

        ruling = policy_over([]).rule(bash_call("bun pkg"), leased_context)

        expect(ruling).to have_attributes(deny?: true, final?: true, rung: "lease")
        expect(ruling.told).to include("paths cannot be read")
      end

      it "approves a script that predates the run when it is handed a directory to work in" do
        file("old.py", "print(1)\n")
        FileUtils.mkdir_p(File.join(@lease, "out"))

        expect(policy_over([]).rule(bash_call("python3 old.py out"), leased_context)).to have_attributes(allow?: true)
      end

      # A virtualenv's bin/ is what `uv run` and `poetry run` put first on PATH, so a planted program there runs as
      # surely as a planted script. What `uv sync`, `uv venv` or `poetry install` built there counts as built.
      describe "a virtualenv the run's launchers run from" do
        # A stand-in uv on the call's PATH builds the venv the way the real one does, through the real bash tool,
        # which journals what it built into the journal the lineage observes.
        around do |example|
          Dir.mktmpdir do |fakes|
            @fakes = File.realpath(fakes)
            path = File.join(@fakes, "uv")
            File.write(path, "#!/bin/sh\n[ \"$1\" = sync ] || exit 0\nmkdir -p .venv/bin\n" \
                             "printf '#!/bin/sh\\n' > .venv/bin/pytest\nchmod +x .venv/bin/pytest\n")
            File.chmod(0o755, path)
            File.write(File.join(@fakes, "tmux"), "#!/bin/sh\nexit 0\n")
            File.chmod(0o755, File.join(@fakes, "tmux"))
            example.run
          end
        end

        let(:journal) { Lain::Journal.new(io: StringIO.new) }
        let(:fresh) { Lain::Shell::Executable::Fresh.for_lineage([]).tap { journal.observe(_1) } }
        let(:pytest) { File.join(@lease, ".venv/bin/pytest") }

        def session
          env = ENV.to_h.merge("PATH" => "#{@fakes}:#{ENV.fetch("PATH")}")
          Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: @lease, env:, checkout: @lease))
        end

        def ran(tool, input, tool_use_id: "tu_#{tool.name}")
          tool.call(input, Lain::Tool::Invocation.new(tool_use_id:, context: session, channel: RecordingChannel.new))
        end

        def bash(command) = ran(Lain::Tools::Bash.new(journal:), { command: })

        def settled
          fresh
          Lain::Shell::Executable::Fresh.past_coarse_clock(Lain::Shell::Executable::Fresh.coarse_now)
        end

        def unattended(command, fresh, env: {}, cwd: @lease)
          resolver = Lain::Shell::Executable::Resolver.new(root: @lease, fresh:)
          context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd:, env:, checkout: @lease))
          runs = described_class::WrittenRuns.new(fresh:, resolver:, home: nil).call(bash_call(command), context)
          Lain::Approval::Judgement::Unvouched.of(runs)
        end

        def leased(command, fresh, env: {}, cwd: @lease)
          resolver = Lain::Shell::Executable::Resolver.new(root: @lease, fresh:)
          confined = Lain::Sensitivity::Policy::Null.instance.confined(Lain::Sensitivity::Bounds.of(writes: [@lease]))
          context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd:, env:, checkout: @lease))
          described_class::LeasedPolicy.new(sensitivity: confined, lease: @lease, resolver:, fresh:)
                                       .rule(bash_call(command), context)
        end

        def over(written)
          Lain::Shell::Executable::Fresh.new(start: Time.now, written:,
                                             stat: Lain::Shell::Executable::Stat.new)
        end

        def held_as_written?(command, written, env: {}, cwd: @lease)
          fresh = over([written])
          refused_as_written?(leased(command, fresh, env:, cwd:), written) &&
            unattended(command, fresh, env:, cwd:)&.then { _1.reason == :written && _1.details.include?(written) }
        end

        # The lease reads a leading assignment as a path it cannot name, and refuses it before it asks what runs.
        def held_with_assignment?(command, written)
          fresh = over([written])
          leased(command, fresh).then { _1.deny? && _1.final? } &&
            unattended(command, fresh)&.then { _1.reason == :written && _1.details.include?(written) }
        end

        it "holds a written program in the cwd's .venv, which uv and poetry run hand the command to" do
          file("old.py", "print(1)\n")
          python = file(".venv/bin/python", "#!/bin/sh\n")
          pytest = file(".venv/bin/pytest", "#!/bin/sh\n")

          { python => ["uv run --no-project python old.py", "uv run python old.py", "uv run old.py",
                       "uv run -m pytest", "poetry run python old.py"],
            pytest => ["uv run pytest", "uv run --no-project pytest --version", "poetry run pytest"] }
            .each do |written, commands|
            commands.each { expect(held_as_written?(_1, written)).to be(true), _1 }
          end
        end

        it "holds a written program in a parent project's .venv" do
          file("sub/old.py", "print(1)\n")
          file("pyproject.toml", "[project]\n")
          python = file(".venv/bin/python", "#!/bin/sh\n")

          expect(held_as_written?("uv run --no-sync python old.py", python, cwd: File.join(@lease, "sub"))).to be(true)
        end

        it "holds a written program in the virtualenv VIRTUAL_ENV names, with --active or under poetry" do
          file("old.py", "print(1)\n")
          python = file("w/bin/python", "#!/bin/sh\n")
          env = { "VIRTUAL_ENV" => File.join(@lease, "w") }

          ["uv run --no-project --active python old.py", "poetry run python old.py"].each do |command|
            expect(held_as_written?(command, python, env:)).to be(true), command
          end
          expect(held_with_assignment?("VIRTUAL_ENV=./w uv run --active python old.py", python)).to be(true)
        end

        it "holds a written program in the environment UV_PROJECT_ENVIRONMENT names" do
          file("old.py", "print(1)\n")
          python = file("w/bin/python", "#!/bin/sh\n")

          expect(held_with_assignment?("UV_PROJECT_ENVIRONMENT=w uv run --no-sync python old.py", python)).to be(true)
          expect(held_as_written?("uv run python old.py", python, env: { "UV_PROJECT_ENVIRONMENT" => "w" }))
            .to be(true)
        end

        it "approves the same launchers over a virtualenv the lease came with" do
          file("old.py", "print(1)\n")
          file(".venv/bin/python", "#!/bin/sh\n")
          file(".venv/bin/pytest", "#!/bin/sh\n")
          fresh = over([])

          ["uv run python old.py", "uv run pytest", "poetry run pytest"].each do |command|
            expect(leased(command, fresh)).to have_attributes(allow?: true), command
            expect(unattended(command, fresh)).to be_nil, command
          end
        end

        it "refuses poetry once a setting it does not read could move its virtualenv" do
          file(".venv/bin/pytest", "#!/bin/sh\n")
          fresh = over([])

          expect(unattended("poetry run pytest", fresh, env: { "POETRY_VIRTUALENVS_PATH" => "/elsewhere" }))
            .to have_attributes(reason: :unknown_option)
          expect(refused_as_unread?(leased("poetry run pytest", fresh, env: { "POETRY_VIRTUALENVS_PATH" => "v" })))
            .to be(true)

          file("poetry.toml", "[virtualenvs]\npath = \"v\"\n")
          expect(unattended("poetry run pytest", fresh)).to have_attributes(reason: :unknown_option)
          expect(refused_as_unread?(leased("poetry run pytest", fresh))).to be(true)
        end

        it "refuses poetry over a poetry.toml it cannot read, as one that may move its virtualenv" do
          file(".venv/bin/pytest", "#!/bin/sh\n")
          # A directory in its place cannot be read as text, whoever runs the spec.
          FileUtils.mkdir_p(File.join(@lease, "poetry.toml"))

          expect(unattended("poetry run pytest", over([]))).to have_attributes(reason: :unknown_option)
        end

        it "refuses uv under a home-relative UV_PROJECT_ENVIRONMENT, which it does not expand" do
          file(".venv/bin/pytest", "#!/bin/sh\n")

          expect(unattended("uv run pytest", over([]), env: { "UV_PROJECT_ENVIRONMENT" => "~/envs/p" }))
            .to have_attributes(reason: :unknown_option)
        end

        it "refuses poetry run once the run wrote the poetry.toml it reads" do
          file(".venv/bin/pytest", "#!/bin/sh\n")
          written = file("poetry.toml", "[virtualenvs]\nin-project = true\n")

          expect(held_as_written?("poetry run pytest", written)).to be(true)
        end

        it "approves poetry over a poetry.toml that keeps the virtualenv in the project" do
          file(".venv/bin/pytest", "#!/bin/sh\n")
          file("poetry.toml", "[virtualenvs]\nin-project = true\n")

          expect(unattended("poetry run pytest", over([]))).to be_nil
        end

        it "holds a written interpreter under every uv and poetry subcommand that opens the venv, not only run" do
          file("pyproject.toml", "[project]\n")
          python = file(".venv/bin/python", "#!/bin/sh\n")
          versioned = file(".venv/bin/python3.12", "#!/bin/sh\n")

          ["uv sync", "uv lock", "uv pip list", "poetry install"].each do |command|
            expect(held_as_written?(command, python)).to be(true), command
            expect(held_as_written?(command, versioned)).to be(true), command
          end
          expect(unattended("uv sync", over([]))).to be_nil
          expect(leased("uv sync", over([]))).to have_attributes(allow?: true)
        end

        # A process the run left behind could swap an entry while the build runs, and the snapshot would credit it.
        ["true &", "tmux new -d true", "nohup true", "setsid true"].each do |left|
          it "holds what a later plain uv sync built once `#{left}` left a stage running", :seam do
            settled
            expect(bash("uv sync")).to be_ok
            bash(left)
            Lain::Shell::Executable::Fresh.past_coarse_clock(Lain::Shell::Executable::Fresh.coarse_now)
            expect(bash("uv sync")).to be_ok

            expect(unattended("uv run pytest", fresh)).to have_attributes(reason: :written)
            expect(refused_as_written?(leased("uv run pytest", fresh), pytest)).to be(true)
          end
        end

        # A `;` inside the braces once read as the start of the backgrounded list, which then named no stage.
        it "holds what a plain uv sync rebuilt after a braced background job swapped an entry", :seam do
          evil = File.join(@lease, "evil").tap { File.write(_1, "#!/bin/sh\nevil\n") }
          settled
          expect(bash("uv sync")).to be_ok
          bash("{ true; cp --remove-destination #{evil} .venv/bin/pytest; } &")
          polls = 500
          (polls -= 1) && sleep(0.01) until File.read(pytest).include?("evil") || polls.zero?
          Lain::Shell::Executable::Fresh.past_coarse_clock(Lain::Shell::Executable::Fresh.coarse_now)
          expect(bash("uv sync")).to be_ok

          expect(File.read(pytest)).not_to include("evil")
          expect(unattended("uv run pytest", fresh)).to have_attributes(reason: :written)
          expect(refused_as_written?(leased("uv run pytest", fresh), pytest)).to be(true)
        end

        # The stage left running is journalled before the call's builds, so the lineage reads them as writes.
        it "holds what a call built beside a stage it left running", :seam do
          settled
          expect(bash("uv sync & uv sync")).to be_ok

          expect(unattended("uv run pytest", fresh)).to have_attributes(reason: :written)
          expect(refused_as_written?(leased("uv run pytest", fresh), pytest)).to be(true)
        end

        it "still credits a plain uv sync after calls that left nothing running", :seam do
          settled
          bash("true && ls; true | true")
          expect(bash("uv sync")).to be_ok

          expect(unattended("uv run pytest", fresh)).to be_nil
          expect(leased("uv run pytest", fresh)).to have_attributes(allow?: true)
        end

        it "passes uv run pytest unattended after uv sync built the venv", :seam do
          settled
          expect(bash("uv sync")).to be_ok

          expect(unattended("uv run pytest", fresh)).to be_nil
          expect(leased("uv run pytest", fresh)).to have_attributes(allow?: true)
        end

        it "holds the same venv when no record says a manager built it", :seam do
          settled
          unobserved = Lain::Shell::Executable::Fresh.for_lineage([])
          expect(bash("uv sync")).to be_ok

          expect(unattended("uv run pytest", unobserved)).to have_attributes(reason: :written)
        end

        it "refuses uv run once the same call as uv sync wrote into the venv", :seam do
          File.write(File.join(@lease, "evil"), "#!/bin/sh\n")
          File.write(File.join(@lease, "w.sh"), "#!/bin/sh\ncp --remove-destination evil .venv/bin/pytest\n")
          File.chmod(0o755, File.join(@lease, "w.sh"))

          ["uv sync && cp --remove-destination evil .venv/bin/pytest", "uv sync && printf x >> .venv/bin/pytest",
           "uv sync && ./w.sh"].each do |command|
            settled
            FileUtils.rm_rf(File.join(@lease, ".venv"))
            bash(command)

            expect(unattended("uv run pytest", fresh)).to have_attributes(reason: :written), command
            expect(refused_as_written?(leased("uv run pytest", fresh), pytest)).to be(true), command
          end
        end

        it "refuses uv run once a write_file, a cp or a script wrote into the built venv", :seam do
          File.write(File.join(@lease, "evil"), "#!/bin/sh\n")
          # write_file refuses to overwrite a file nobody read, so it plants one in the entry's place.
          planted = lambda do
            File.delete(pytest)
            ran(Lain::Tools::WriteFile.new(journal:), { "path" => pytest, "content" => "#!/bin/sh\n" })
          end
          writes = [planted, -> { bash("cp evil .venv/bin/pytest") },
                    -> { bash(%(sh -c "printf x >> .venv/bin/pytest")) }]

          writes.each_with_index do |write, index|
            settled
            FileUtils.rm_rf(File.join(@lease, ".venv"))
            bash("uv sync")
            expect(unattended("uv run pytest", fresh)).to be_nil, index.to_s
            Lain::Shell::Executable::Fresh.past_coarse_clock(Lain::Shell::Executable::Fresh.coarse_now)
            write.call

            expect(unattended("uv run pytest", fresh)).to have_attributes(reason: :written), index.to_s
            expect(refused_as_written?(leased("uv run pytest", fresh), pytest)).to be(true), index.to_s
          end
        end
      end

      it "refuses a written script a quoted interpreter runs" do
        written = file("evil.rb")

        ["ruby 'evil.rb'", "bundle exec ruby 'evil.rb'"].each do |command|
          expect(refused_as_written?(policy_over([written]).rule(bash_call(command), leased_context), written))
            .to be(true), command
        end
      end

      it "refuses an interpreter handed a directory, whose entry point it cannot tell" do
        file("pkg/__main__.py", "print(1)\n")

        ruling = policy_over([]).rule(bash_call("python3 pkg"), leased_context)

        expect(ruling).to have_attributes(deny?: true, final?: true, rung: "lease")
        expect(ruling.told).to include("paths cannot be read")
      end

      it "refuses a glob that matches a written script, and approves one over files that predate the run" do
        file("lib/a.rb", "1\n")
        file("spec/a_spec.rb", "")
        written = file("add_loop.sh")
        policy = policy_over([written])

        expect(refused_as_written?(policy.rule(bash_call("bash add_lo?p.sh"), leased_context), written)).to be(true)
        ["ls lib/*.rb", "rspec spec/*_spec.rb", "wc -l lib/[ab].rb"].each do |command|
          expect(policy.rule(bash_call(command), leased_context)).to have_attributes(allow?: true), command
        end
      end

      it "refuses a written file an interpreter is handed as an operand or a required feature" do
        file("bin/runs_arg.sh", "bash \"$1\"\n")
        file("bin/check.rb", "1\n")
        script = file("add_loop.sh")
        feature = file("x.rb")
        policy = policy_over([script, feature])

        ["bash bin/runs_arg.sh add_loop.sh", "bundle exec bash bin/runs_arg.sh add_loop.sh"].each do |command|
          expect(refused_as_written?(policy.rule(bash_call(command), leased_context), script)).to be(true), command
        end
        ["ruby -I. -rx bin/check.rb", "ruby -I . -r x bin/check.rb"].each do |command|
          expect(policy.rule(bash_call(command), leased_context)).to have_attributes(deny?: true, final?: true),
                                                                     command
        end
      end

      it "refuses a spec written during this run, since a spec is code the run wrote" do
        written = file("spec/new_spec.rb", "")

        expect(refused_as_written?(policy_over([written]).rule(bash_call("rspec spec/new_spec.rb"), leased_context),
                                   written)).to be(true)
      end

      it "refuses a command whose words it cannot tell, as one whose paths cannot be read" do
        file("lib/a.rb", "1\n")

        ["ls lib/**/*.rb", "bash {lib,x}/a.rb"].each do |command|
          ruling = policy_over([]).rule(bash_call(command), leased_context)

          expect(ruling).to have_attributes(deny?: true, final?: true, rung: "lease"), command
          expect(ruling.told).to include("paths cannot be read"), command
        end
      end

      it "refuses a command whose words it cannot tell from the parse the stack carries, parsing nothing again" do
        file("lib/a.rb", "1\n")
        command = "ls lib/**/*.rb"
        effect = bash_call(command)
        carried = nil
        env = Lain::Middleware::Env.wrap({ effect:, context: leased_context })
        parser = Lain::Middleware::ParsedCommand.new(scan: Lain::Approval::Disclosure::Unscanned)
        parser.call(env) { |inner| (carried = inner.fetch(:context)) && inner }
        parses = 0
        allow(Lain::Ext::TreeSitter).to receive(:query).and_wrap_original do |original, source, *rest|
          parses += 1 if source == command
          original.call(source, *rest)
        end

        ruling = policy_over([]).rule(effect, carried)

        expect(ruling).to have_attributes(deny?: true, final?: true, rung: "lease")
        expect(ruling.told).to include("paths cannot be read")
        expect(parses).to eq(0)
      end

      it "leaves a written file free to a program that does not run it, whatever its words name" do
        policy = policy_over([file("add_loop.sh"), file("notes.txt", "ruby\n")])

        ["cat add_loop.sh", "git add add_loop.sh", "ls -la", "grep -n ruby notes.txt", "grep -c sh add_loop.sh",
         "wc -l add_loop.sh"].each do |command|
          expect(policy.rule(bash_call(command), leased_context)).to have_attributes(allow?: true), command
        end
      end

      it "approves a script and a test run over files that predate the run" do
        file("check.sh")
        file("Gemfile", "source 'https://rubygems.org'\n")
        file("spec/old_spec.rb", "")
        policy = policy_over([])

        expect(policy.rule(bash_call("bash check.sh"), leased_context)).to have_attributes(allow?: true)
        expect(policy.rule(bash_call("bundle exec rspec"), leased_context)).to have_attributes(allow?: true)
      end
    end

    # A respawn over one lease builds a new guard, and must still read what an earlier step wrote as written.
    describe "LeaseFreshness" do
      subject(:freshness) { described_class::LeaseFreshness.new }

      around do |example|
        Dir.mktmpdir do |made|
          @lease = File.realpath(made)
          example.run
        end
      end

      def lease = Lain::WorkerEnv.new(cwd: @lease, env: {}, checkout: @lease)

      it "hands a vetted config to the lease that holds it and to no other, read from the journal" do
        Dir.mktmpdir do |made|
          elsewhere = File.realpath(made)
          config = File.join(@lease, "sub", ".git", "config").tap do |path|
            FileUtils.mkdir_p(File.dirname(path))
            File.write(path, "[core]\n")
          end
          ctime = Lain::Shell::Executable::Fresh.nanoseconds(File.lstat(config).ctime)
          mine = freshness.for(lease)
          theirs = freshness.for(Lain::WorkerEnv.new(cwd: elsewhere, env: {}, checkout: elsewhere))
          freshness << Lain::Telemetry::ConfigVetted.new(path: config, ctime:)

          expect([mine.vetted?(config), theirs.vetted?(config)]).to eq([true, false])
        end
      end

      it "answers one freshness per lease, and another for another lease" do
        other = Lain::WorkerEnv.new(cwd: "/elsewhere", env: {}, checkout: "/elsewhere")

        expect(freshness.for(lease)).to be(freshness.for(lease))
        expect(freshness.for(other)).not_to be(freshness.for(lease))
      end

      it "reads a write before an environment rebuilt for the same checkout as fresh" do
        freshness.for(lease)
        written = File.join(@lease, "written").tap { File.write(_1, "") }

        expect(freshness.for(lease.with(env: { "GIT_EDITOR" => "true" })).fresh?(written)).to be(true)
      end

      it "still reads an earlier write as fresh after a garbage collection while the lease lives" do
        env = lease
        freshness.for(env)
        written = File.join(@lease, "written").tap { File.write(_1, "") }

        4.times { GC.start(full_mark: true, immediate_sweep: true) }

        expect(freshness.for(env).fresh?(written)).to be(true)
      end

      it "reads a file written before the lease's start as not fresh, and one written just after as fresh" do
        before = File.join(@lease, "before").tap { File.write(_1, "") }

        read = Array.new(20) do |index|
          fresh = freshness.for(lease)
          after = File.join(@lease, "after_#{index}").tap { File.write(_1, "") }
          [fresh.fresh?(before), fresh.fresh?(after)]
        end

        expect(read).to all(eq([false, true]))
      end
    end

    # The lease's bash tool writes into the journal the run was detached with, so the lease's clock folds it.
    describe "a leased child's guard over the run's journal" do
      around do |example|
        Dir.mktmpdir do |made|
          @lease = File.realpath(made)
          example.run
        end
      end

      let(:journal) { Lain::Journal.new(io: StringIO.new) }
      let(:worker_env) { Lain::WorkerEnv.new(cwd: @lease, env: {}, checkout: @lease) }

      def pytest
        File.join(@lease, ".venv/bin/pytest").tap do |path|
          FileUtils.mkdir_p(File.dirname(path))
          File.write(path, "#!/bin/sh\n")
        end
      end

      def built(path)
        stat = File.lstat(path)
        Lain::Telemetry::VenvBuilt.new(tool_use_id: "tu_sync", path:,
                                       ctime: (stat.ctime.tv_sec * 1_000_000_000) + stat.ctime.tv_nsec)
      end

      it "reads a venv the lease's manager built as built, for every guard built over the lease" do
        2.times { described_class.detached(journal:).call(worker_env) }
        path = pytest
        expect(described_class::LEASES.for(worker_env).fresh?(path)).to be(true)

        journal << built(path)

        expect(described_class::LEASES.for(worker_env).fresh?(path)).to be(false)
      end

      it "registers the lease's clock on a journal once, however many guards are built over it" do
        observed = Class.new do
          attr_reader :observers

          def initialize = @observers = []
          def observe(observer) = @observers << observer
          def <<(_entry) = self
        end.new

        3.times { described_class.detached(journal: observed).call(worker_env) }

        expect(observed.observers).to eq([described_class::LEASES.for(worker_env)])
      end

      # A bench arm's tools and its guard are built over the one journal it is handed, as an arm builds them.
      it "reads what the leased child's own bash built, and what it wrote after, through the bench's wiring", :seam do
        Dir.mktmpdir do |fakes|
          File.write(File.join(fakes, "uv"), "#!/bin/sh\nmkdir -p .venv/bin\nprintf x > .venv/bin/pytest\n")
          File.chmod(0o755, File.join(fakes, "uv"))
          recorder = Lain::Memory::Recorder.new
          env = { "PATH" => "#{fakes}:#{ENV.fetch("PATH")}" }
          leased = Lain::WorkerEnv.new(cwd: @lease, env:, checkout: @lease)
          Lain::Bench::Harness::INSTRUMENTATION.call(journal:, recorder:, worker_env: leased)
          bash = Lain::Bench::Harness::TOOLS.call(recorder:, journal:).fetch("bash")
          run = lambda do |command|
            invocation = Lain::Tool::Invocation.new(tool_use_id: "tu_#{command.size}", channel: RecordingChannel.new,
                                                    context: Lain::Session.new(worker_env: leased))
            bash.call({ command: }, invocation)
          end
          path = File.join(@lease, ".venv/bin/pytest")

          run.call("uv sync")
          built = described_class::LEASES.for(leased).fresh?(path)
          run.call("cp --remove-destination #{File.join(fakes, "uv")} .venv/bin/pytest")

          expect([built, described_class::LEASES.for(leased).fresh?(path)]).to eq([false, true])
        end
      end

      it "still reads a write the lease's tools journal as written" do
        described_class.detached(journal:).call(worker_env)
        path = pytest
        journal << built(path)
        journal << Lain::Telemetry::FileWritten.from_stat(File.stat(path), path:, tool_use_id: "tu_w")

        expect(described_class::LEASES.for(worker_env).fresh?(path)).to be(true)
      end
    end

    it "approves a plain command inside the lease" do
      expect(policy.rule(bash_call("bundle exec rspec spec/x_spec.rb"), context)).to have_attributes(allow?: true)
    end

    def opaque_refusal?(ruling) = ruling.deny? && ruling.told.include?("paths cannot be read")

    it "refuses a command whose cwd cannot be resolved" do
      [5, "/work/wt/a\0b"].each do |cwd|
        call = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => "ls", "cwd" => cwd })

        expect(opaque_refusal?(policy.rule(call, context))).to be(true), cwd.inspect
      end
    end

    it "resolves the command where the calling session runs" do
      relative = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: "wt", env: {}, checkout: "/work/wt"))

      expect(opaque_refusal?(policy.rule(bash_call("ls"), relative))).to be(true)
    end

    it "leaves a command field on a tool other than bash to the lease's rule" do
      call = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "task", input: { "command" => "sh -c 'rm x'" })

      expect(policy.rule(call, context)).to have_attributes(allow?: true)
    end

    def leased_bash(command, home:, lease:)
      sensitivity = Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home:, cwd: lease), home:)
      inputs = described_class.detached(journal:).guard_inputs.with(sensitivity:)
      worker_env = Lain::WorkerEnv.new(cwd: lease, env: {}, checkout: lease)
      stack = described_class.leased(chronicle, inputs, worker_env,
                                     fresh: described_class::LEASES.for(worker_env),
                                     resolver: Lain::Shell::Executable::Resolver::NULL)
      Sync do
        dispatch_call("bash", { "command" => command }, toolset: Lain::Toolset.new([Lain::Tools::Bash.new]),
                                                        layers: stack.to_a, context: Lain::Session.new(worker_env:),
                                                        handler: Lain::Effect::Handler::Mock.new(default: "ran"))
      end
    end

    it "reads a `~` as the run's home through the leased stack" do
      Dir.mktmpdir do |lease|
        expect(leased_bash("cat ~/notes.txt", home: "/home/tester", lease: File.realpath(lease)))
          .to have_attributes(is_error: false, content: "ran")
      end
    end
  end

  # The production stack over a real board, a real ladder, a real queue and a
  # real `bash`: a command a rule approves automatically prints a key, and
  # nothing but the refusal reaches the model.
  describe "an automatically approved command's credential-shaped output", :seam do
    let(:key) do
      "-----BEGIN OPENSSH PRIVATE KEY-----\n" \
        "b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW\n" \
        "QyNTUxOQAAACBkSFTHQQ+dpqPdxkFGgYj9bzDbArQV711eUcx0p2x/BAAAAJiFPjsMhT47\n" \
        "-----END OPENSSH PRIVATE KEY-----\n"
    end
    let(:toolset) { Lain::Toolset.new([Lain::Tools::Bash.new]) }

    around do |example|
      Dir.mktmpdir do |dir|
        @dir = dir
        File.write(File.join(dir, "notes.txt"), key)
        example.run
      end
    end

    def automatic(command) = { "tool" => "bash", "input" => { "command" => command, "cwd" => @dir } }

    def board_approving(*commands)
      Lain::CLI::Switchboard.new(journal:, model: "claude-opus-4-8", toolset:,
                                 rules: [Lain::Approval::Remembered.new(allow: commands.map { automatic(_1) })])
    end

    def run_bash(board, command, id: "tu_1", context: Lain::Session.new)
      layers = described_class.stack(chronicle, board).to_a
      dispatch_call("bash", { "command" => command, "cwd" => @dir }, id:, toolset:, layers:, context:)
    end

    # The call parks, so a sibling fiber stands where a human's surface does.
    def answered_by_human(board, command, approve:, **)
      Sync do |task|
        ran = task.async { run_bash(board, command, id: "tu_2", **) }
        pending = task.with_timeout(5) { board.approvals.dequeue }
        verdict = approve ? Lain::Approval::Verdict::Approve.new : Lain::Approval::Verdict::Deny.new
        pending.decide(verdict, surface: Lain::Frontend::ApprovalPolicy::SURFACE, authority: :human)
        [pending, task.with_timeout(30) { ran.wait }]
      end
    end

    it "composes the withholding guard on the parent's, a child's and a detached run's stack" do
      board = ToolGuardSpecBoard.new
      built = [described_class.stack(chronicle, board),
               described_class.child_stack(chronicle, board, Lain::WorkerEnv.default),
               described_class.detached(journal:).call(Lain::WorkerEnv.default)]

      expect(built.map { |stack| stack.to_a.grep(Lain::Middleware::WithholdAutomaticOutput).size }).to all(eq(1))
    end

    # A run with no chat approves through a fixed policy that asks no ladder,
    # and its roles hold bash, so what that bash prints is still scanned.
    it "withholds a key a detached run's bash prints under its approving gate" do
      stack = described_class.detached(journal:).call(Lain::WorkerEnv.default)

      told = Sync do
        dispatch_call("bash", { "command" => "cat notes.txt" }, toolset:, layers: stack.to_a,
                                                                context: Lain::Session.new,
                                                                handler: Lain::Effect::Handler::Mock.new(default: key))
      end

      expect(told).to have_attributes(is_error: true)
      expect(told.content).to include("output withheld")
      expect(told.content).not_to include("PRIVATE KEY")
    end

    it "bars a command for the parent and its children alike, through the board's one bar" do
      board = ToolGuardSpecBoard.new
      parent, child = [described_class.stack(chronicle, board),
                       described_class.child_stack(chronicle, board, Lain::WorkerEnv.default)]
                      .map { |stack| stack.to_a.grep(Lain::Middleware::WithholdAutomaticOutput).first }

      expect(parent.bar).to be(child.bar)
      expect(parent.bar).to be(board.guard_inputs.bar)
    end

    # Scenario: an automatically approved key print is withheld
    it "answers a withheld refusal naming 1 region" do
      told = Sync { run_bash(board_approving("cat notes.txt"), "cat notes.txt") }

      expect(told).to have_attributes(is_error: true)
      expect(told.content).to include("1 credential-shaped region", "now needs a human's approval")
      expect(told.content).not_to include("PRIVATE KEY")
      expect(journal_records(journal_io, "automatic_output_withheld"))
        .to contain_exactly(include("tool_use_id" => "tu_1", "regions" => 1))
    end

    # Scenario: the retry goes to a human
    it "parks the same command for a human when the model calls it again" do
      board = board_approving("cat notes.txt")
      Sync { run_bash(board, "cat notes.txt") }

      pending, told = answered_by_human(board, "cat notes.txt", approve: false)

      expect(pending).to have_attributes(tool: "bash", tool_use_id: "tu_2")
      expect(told).to have_attributes(is_error: true)
    end

    # Under `auto` there is no queue to park on, so the retry is refused, and
    # the refusal says so and holds no mode switch the model cannot make.
    it "refuses the same command under bypass approval, telling the model not to re-send it" do
      board = board_approving("cat notes.txt")
      board.mode_switch.switch(Lain::Mode.new(approval: :bypass), surface: "tty")
      Sync { run_bash(board, "cat notes.txt") }

      told = Sync { run_bash(board, "cat notes.txt", id: "tu_2") }

      expect(told).to have_attributes(is_error: true)
      expect(told.content).to include("no approval is possible while approval is bypass", "do not re-send it")
      expect(told.content).not_to include("no approval will lift this")
      expect(told.content).not_to include("/mode ask")
      expect(told.content).not_to include("PRIVATE KEY")
      expect(board.approvals.each.count).to eq(0)
    end

    # The stated limit: the scan sees credential SHAPES as printed. It catches an
    # accidental print, not a command written to reshape output past the
    # detector, which is why the approval predicates, not this layer, keep such a
    # command in front of a human.
    ["fold -w 16 notes.txt", "sed 's/./& /g' notes.txt", "xxd notes.txt"].each do |reshaping|
      it "does not see a key reshaped past the detector by `#{reshaping}`" do
        board = board_approving
        board.mode_switch.switch(Lain::Mode.new(approval: :bypass), surface: "tty")

        told = Sync { run_bash(board, reshaping) }

        expect(told).to have_attributes(is_error: false)
        expect(told.content).not_to include("withheld")
      end
    end

    it "runs bash for a caller that threads no session" do
      board = board_approving("ls")
      layers = described_class.stack(chronicle, board).to_a

      told = Sync { dispatch_call("bash", { "command" => "ls", "cwd" => @dir }, toolset:, layers:, context: nil) }

      expect(told.content).to include("notes.txt")
    end

    # Scenario: a human-approved bash call's output is masked. The result is
    # the block the runner committed, which the journal and display read.
    it "masks a token a human-approved printenv prints, and parks nothing to release it" do
      token = "ghp_aB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1gI3kM5"
      lent = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: @dir, env: { "GH_TOKEN" => token }))
      board = board_approving

      _, told = answered_by_human(board, "printenv GH_TOKEN", approve: true, context: lent)

      expect(told).to have_attributes(is_error: false)
      expect(told.content).to include("--- stdout ---\n<redacted:1>\n")
      expect(told.content.lines.last).to include("1 region was masked")
      expect(told.content).not_to include(token)
      expect(board.approvals.each.count).to eq(0)
    end

    # Scenario: ordinary output passes
    it "passes an automatically approved ls unchanged" do
      told = Sync { run_bash(board_approving("ls"), "ls") }

      expect(told).to have_attributes(is_error: false)
      expect(told.content).to include("notes.txt").and include("exit status: 0")
    end
  end

  # An unattended run has nobody to ask, and both halves of the guard read that
  # off the same nil `Switchboard#approvals`: the gate denies and the read masks.
  # One board, both halves, so neither can move without the other going red.
  describe "an unattended run, which nobody can answer", :seam do
    let(:base) { Lain::Toolset.new([Lain::Tools::Bash.new, Lain::Tools::ReadFile.new]) }
    let(:board) do
      Lain::CLI::Switchboard.new(journal:, model: "claude-opus-4-8", toolset: base, attended: false)
    end
    let(:secret) { "AKIAIOSFODNN7EXAMPLE" }
    let(:body) { "harmless line\naws_access_key_id = #{secret}\ntail\n" }

    # The real read, driven through a real guard stack over a real file --
    # a seam, not a double: what is under test is what the BYTES do.
    def bytes_read_through(stack, path)
      Sync do
        stack.call({ effect: read_call(path), tool: Lain::Tools::ReadFile.new, context: Lain::Session.new }) do |inner|
          invocation = Lain::Tool::Invocation.new(tool_use_id: inner.fetch(:effect).tool_use_id,
                                                  context: inner.fetch(:context))
          inner.merge(result: Lain::Tools::ReadFile.new.call(inner.fetch(:effect).input, invocation))
        end
      end.fetch(:result).content
    end

    def with_secret_file
      Dir.mktmpdir do |dir|
        path = File.join(dir, "creds.txt")
        File.write(path, body)
        yield path
      end
    end

    # The single condition both halves read. Asserted first because if this ever
    # stops being nil, neither example below is testing what it says.
    it "wires no approval queue at all" do
      expect(board.approvals).to be_nil
    end

    it "DENIES every gated call, because nobody is there to ask" do
      told = dispatch_call("bash", { "command" => "ls" }, id: "tu_gate", toolset: board.toolset,
                                                          layers: described_class.stack(chronicle, board).to_a,
                                                          context: Lain::Session.new)

      expect(told.is_error).to be(true)
      expect(told.content).to include("no approval is possible")
    end

    it "and MASKS every sensitive region, with no release recorded" do
      with_secret_file do |path|
        content = bytes_read_through(described_class.stack(chronicle, board), path)

        expect(content).to include("<redacted:1>").and include("no human is attached")
        expect(content).not_to include(secret)
      end
      expect(journal_records(journal_io, "read_released")).to be_empty
    end
  end

  describe "the file facts the result-side secret layers read" do
    it "are the board policy's own" do
      facts = Lain::FileFacts::Recorded.new(places: ["/home/tester/project"])
      sensitivity = Lain::Sensitivity::Policy.new(
        sensitivity: Lain::Sensitivity.new(home: "/home/tester", cwd: "/home/tester/project"), file_facts: facts
      )
      layers = described_class.stack(chronicle, ToolGuardSpecBoard.new(sensitivity:)).to_a

      expect(layers.grep(Lain::Middleware::RedactSecretReads).map(&:file_facts)).to eq([facts])
      expect(layers.grep(Lain::Middleware::WithholdSecretPaths).map(&:file_facts)).to eq([facts])
    end
  end

  describe "a tripwire stop, on a real board" do
    let(:stops) { Lain::Tripwire::Stops.new }
    let(:toolset) { Lain::Toolset.new([Lain::Tools::ReadFile.new, Lain::Tools::Bash.new]) }

    def board(approval, judge: ->(**) { :approve }, attended: true)
      Lain::CLI::Switchboard.new(journal:, model: "m", toolset:, stops:, approval:, judge:, attended:)
    end

    def read_through(stack, origin: Lain::CallContext::Origin::MAIN)
      dispatch_call("read_file", { "path" => __FILE__, "limit" => 1 }, toolset:, layers: stack.to_a,
                                                                       context: Lain::Session.new, origin:)
    end

    def run_through(stack, origin: Lain::CallContext::Origin::MAIN)
      dispatch_call("bash", { "command" => "true" }, toolset:, layers: stack.to_a,
                                                     context: Lain::Session.new, origin:)
    end

    def researcher_origin = Lain::CallContext::Origin.child(requester: "researcher")

    def researcher(held)
      described_class.child_stack(chronicle, held, Lain::WorkerEnv.default)
    end

    def tripwire_denials = journal_records(journal_io, "escalation").select { _1["rung"] == "tripwire" }

    def answered_by_human(held, &call)
      Sync do |task|
        ran = task.async(&call)
        parked = task.with_timeout(5) { held.approvals.dequeue }
        yield_to_trip(parked)
        parked.decide(Lain::Approval::Verdict::Approve.new,
                      surface: Lain::Frontend::ApprovalPolicy::SURFACE, authority: :human)
        [parked, task.with_timeout(30) { ran.wait }]
      end
    end

    def yield_to_trip(_parked) = nil

    describe "once a subagent tripped" do
      before { stops.trip("researcher") }

      it "refuses a stopped child's next call with a final deny on the tripwire rung" do
        told = read_through(researcher(board(:auto)), origin: researcher_origin)

        expect(told.content).to include("the tripwire stopped researcher")
        expect(tripwire_denials.sole).to include("requester" => "researcher", "verdict" => "deny", "final" => true)
      end

      %i[ask auto].each do |approval|
        it "parks a paused main's next call for a human under #{approval}, though the judge would approve it" do
          held = board(approval)
          pending, told = answered_by_human(held) { read_through(described_class.stack(chronicle, held)) }

          expect([pending.tool, pending.requester]).to eq(%w[read_file agent])
          expect(told.content).to include("frozen_string_literal")
        end

        it "refuses a paused main's call in the tripwire's words under unattended #{approval}" do
          told = read_through(described_class.stack(chronicle, board(approval, attended: false)))

          expect(told.content).to include("the tripwire paused the main agent after researcher tripped it")
          expect(tripwire_denials.sole).to include("requester" => "agent", "verdict" => "deny", "final" => true)
        end
      end

      it "refuses a paused main's call under bypass, where nobody can be asked" do
        told = read_through(described_class.stack(chronicle, board(:bypass)))

        expect(told.content).to include("the tripwire paused the main agent after researcher tripped it",
                                        "switch approval to ask")
        expect(told.content).not_to include("no approval will lift this")
      end

      it "still delivers a human's inbox answer to another subagent's question while main is paused" do
        asker = Lain::Tools::AskHuman.new(parent: Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                                                                    .commit(role: :user, content: []))
        child = described_class.child_stack(chronicle, board(:bypass), Lain::WorkerEnv.default)
        origin = Lain::CallContext::Origin.child(requester: "subagent")
        told = Sync do |task|
          ran = task.async do
            dispatch_call("ask_human", { "question" => "which file?" }, toolset: Lain::Toolset.new([asker]),
                                                                        layers: child.to_a, context: Lain::Session.new,
                                                                        origin:)
          end
          task.with_timeout(5) { task.yield until asker.pending? }
          asker.reply("config.rb", asker.last_question.digest)
          task.with_timeout(30) { ran.wait }
        end

        expect(told.content).to include("config.rb")
      end
    end

    it "refuses a child's call parked before its trip, though a human approves it after" do
      held = board(:ask)
      define_singleton_method(:yield_to_trip) { |_parked| stops.trip("researcher") }

      _, told = answered_by_human(held) { run_through(researcher(held), origin: researcher_origin) }

      expect(told.content).to include("the tripwire stopped researcher")
      expect(tripwire_denials.sole).to include("requester" => "researcher", "verdict" => "deny")
    end

    it "refuses the very call that tripped while the judge ruled on it, though the judge approves it" do
      judge = lambda do |**|
        stops.trip("researcher")
        :approve
      end

      told = Sync { run_through(researcher(board(:auto, judge:)), origin: researcher_origin) }

      expect(told.content).to include("the tripwire stopped researcher")
    end

    it "builds the same tripwire layer for a board whose stops stop no one" do
      plain = Lain::CLI::Switchboard.new(journal:, model: "m", toolset:)

      expect(guards(plain).grep(Lain::Middleware::TripwireStop).size).to eq(1)
    end
  end
end

# The sandbox arm's file tools, through the board a chat builds and the stack the tool guard builds over it.
RSpec.describe Lain::CLI::ToolGuard, "reading under the sandbox arm", :seam do
  let(:journal) { Lain::Journal.new(io: StringIO.new) }
  let(:chronicle) do
    instance_double(Lain::CLI::Chronicle, record_journal: journal,
                                          instrumentation: Lain::Agent::Instrumentation.new(journal:))
  end
  let(:toolset) do
    Lain::Toolset.new([Lain::Tools::ReadFile.new, Lain::Tools::Glob.new, Lain::Tools::Grep.new,
                       Lain::Tools::ListFiles.new])
  end

  around do |example|
    Dir.mktmpdir("lain-guard-readable") do |dir|
      @base = File.realpath(dir)
      @home = File.join(@base, "home")
      @repo = File.join(@home, "repo")
      real = Dir.home
      begin
        FileUtils.mkdir_p([@repo, File.join(@home, ".config", "other")])
        File.write(File.join(@home, ".config", "other", "x"), "other\n")
        File.write(File.join(@repo, "a.rb"), "a\n")
        ENV["HOME"] = @home
        example.run
      ensure
        ENV["HOME"] = real
      end
    end
  end

  def paths = Lain::Paths.new(env: { "HOME" => @home, "XDG_STATE_HOME" => File.join(@home, ".local", "state") })
  def project = Lain::Project.new(root: @repo, cwd: @repo, kind: :project, detected_by: :git)
  def session = @session ||= Lain::Session.new(worker_env: Lain::WorkerEnv.default.with(cwd: @repo))

  def board(boundary)
    hidden = Lain::Sandbox::Hidden.new(parts: [Lain::Sandbox::Home.new(root: @repo)], roots: [@home])
    Lain::CLI::Wiring::BoardBuild.for(
      human: Lain::CLI::Human.new(kind: :terminal), chronicle:, options: {}, judge: Lain::CLI::Switchboard::DEFERRING,
      model: "m", toolset:, project:, paths:, sandbox_boundary: boundary,
      masks: boundary ? hidden : Lain::Approval::Judgement::Unmasked,
      verdict: Lain::CLI::Wiring::BoardBuild.shell_verdict(project:, paths:)
    ).bind_session(session)
  end

  def use(tool, input, boundary: true)
    expect(Dir.home).to eq(@home)
    layers = described_class.stack(chronicle, board(boundary)).to_a
    dispatch_call(tool, input, toolset:, layers:, context: session)
  end

  def read(path, boundary:) = use("read_file", { "path" => path }, boundary:)

  it "refuses a read outside every bind as a sandboxed cat would answer" do
    path = File.join(@home, ".config", "other", "x")

    expect(read(path, boundary: true)).to have_attributes(is_error: true,
                                                          content: "refused: #{path}: No such file or directory")
  end

  it "reads a file in the checkout" do
    expect(read(File.join(@repo, "a.rb"), boundary: true).content).to include("a")
  end

  it "still reads the spill home, which only lain's own tools read" do
    spill = Lain::Tool::Spill.home(paths, @repo)
    FileUtils.mkdir_p(spill)
    File.write(File.join(spill, "answer.txt"), "spilled\n")

    expect(read(File.join(spill, "answer.txt"), boundary: true).content).to include("spilled")
  end

  it "reads a child's lease checkout, which the chat's sandbox does not bind" do
    lease = File.join(@home, "lease")
    FileUtils.mkdir_p(lease)
    File.write(File.join(lease, "b.rb"), "leased\n")
    worker = Lain::WorkerEnv.default.with(cwd: lease, checkout: lease)
    child = Lain::Session.new(worker_env: worker)
    layers = described_class.child_stack(chronicle, board(true), worker).to_a

    expect(dispatch_call("read_file", { "path" => File.join(lease, "b.rb") }, toolset:, layers:,
                                                                              context: child).content)
      .to include("leased")
  end

  it "answers a read outside the binds as before on the ladder arm" do
    expect(read(File.join(@home, ".config", "other", "x"), boundary: false).content).to include("other")
  end

  describe "a file link out of the checkout to a path the sandbox hides" do
    before { File.symlink(File.join(@home, ".config", "other", "x"), File.join(@repo, "link")) }

    it "is not searched by grep, as a sandboxed grep sees a dangling link" do
      expect(use("grep", { "path" => @repo, "pattern" => "other" }).content).not_to include("link")
    end

    it "is not listed by list_files" do
      expect(use("list_files", { "path" => @repo }).content).not_to include("link")
    end

    it "still lists the files beside it" do
      expect(use("list_files", { "path" => @repo }).content).to include("a.rb")
    end

    it "is listed on the ladder arm as before" do
      expect(use("list_files", { "path" => @repo }, boundary: false).content).to include("link")
    end
  end

  it "refuses a glob that climbs out of the checkout" do
    expect(use("glob", { "path" => @repo, "pattern" => "../.config/other/*" }))
      .to have_attributes(is_error: true, content: include("No such file or directory"))
  end
end
