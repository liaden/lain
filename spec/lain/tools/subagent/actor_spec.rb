# frozen_string_literal: true

require "async"
require "json"
require "stringio"

# An actor's lifecycle is a chain of :message events, and the session record gets
# each one through the seam's observer, which is the scribe. The seam's journal is
# that same session file, so a second write of the event onto the journal would
# put every transition in the record twice.
RSpec.describe Lain::Tools::Subagent::Actor do
  let(:session_io) { StringIO.new }
  let(:session_file) { Lain::Journal.new(io: session_io) }
  let(:scribe) { CoreGraph.scribe(journal: session_file) }
  let(:store) { CoreGraph.store }
  let(:parent) do
    CoreGraph.timeline(store:)
             .commit(role: :user, content: [{ "type" => "text", "text" => "hi" }])
             .commit(role: :assistant, content: [{ "type" => "text", "text" => "yo" }])
  end
  let(:tool) do
    CoreGraph.subagent(provider: CoreGraph.provider(text_response("actor ready")), parent:,
                       journal: session_file, observer: scribe, mode: :actor)
  end

  let(:failed_by_every_reader) { { fleet: "failed", agent_states: :done, view: "failed", windows: "failed" } }

  # A clock the actor waits on: each wait moves time to the moment asked for, at once.
  let(:clock) do
    Class.new do
      attr_reader :now, :waits

      def initialize(now)
        @now = now
        @waits = []
      end

      def until(time)
        @waits << time
        @now = [time, @now].max
      end
    end.new(Time.utc(2026, 11, 21, 12))
  end

  def stops
    journal_records(session_io).select do |record|
      record["type"] == "message" && record.dig("payload", "lifecycle") == "stopped"
    end
  end

  # What each spawn reader makes of the session file: the fleet tree, the agent
  # states, lain watch's last lifecycle line, and the fleet window's title.
  def reader_states
    records = Lain::Journal.records(session_io.string.lines, typed: true).to_a
    messages = records.grep(Lain::Telemetry::Message)
    { fleet: fleet_state(messages), agent_states: agent_state(records, messages),
      view: watch_state(messages), windows: window_title(records)&.slice(/\[(\w+)\]\z/, 1) }
  end

  def fleet_state(messages)
    fleet = Lain::StatusFeed::Fleet.new
    messages.each { |message| message.kind == :spawn ? fleet.launched(message) : fleet.completed(message) }
    fleet.tree.fetch(0).fetch("state")
  end

  def agent_state(records, messages)
    spawn = messages.find { |message| message.kind == :spawn }.digest
    Lain::Journal::Projection::AgentStates.over(records).agents.find { _1.id == spawn }&.state
  end

  def watch_state(messages)
    view = Lain::CLI::Watch::View.new
    messages.flat_map { view.lines(_1) }.grep(/\] \(/).last&.slice(/\((\w+)/, 1)
  end

  def window_title(records)
    titles = []
    surface = Struct.new(:titles) do
      def window(**) = nil
      def window_state(**) = Struct.new(:status).new(0)
      def rename_window(name:, **) = titles << name
    end.new(titles)
    windows = Lain::CLI::FleetWindows.new(child_argv: Lain::CLI::ChildArgv.bare, surface:, notice: [],
                                          spawner: ->(&_pump) {})
    records.each { windows << _1 }
    windows.drain_pending
    titles.last
  end

  def lifecycles
    journal_records(session_io).filter_map do |record|
      record.dig("payload", "lifecycle") if record["type"] == "message"
    end
  end

  describe "#stop" do
    it "leaves exactly one message record carrying the stop in the session file" do
      Sync do |task|
        supervisor = Lain::Supervisor.new(journal: session_file).run(task)
        actor = supervisor.adopt(role: "researcher") { |worker_env| tool.launch_actor("go", worker_env:) }
        actor.settle
        supervisor.stop
      ensure
        supervisor&.stop
      end

      expect(stops.size).to eq(1)
    end
  end

  describe "an orchestrator's record" do
    let(:usage) { Lain::Usage.new(input_tokens: 10) }
    let(:tool) do
      rounds = Array.new(2) { |index| tool_response(["e#{index}", "echo", { "text" => "pass #{index}" }], usage:) }
      CoreGraph.subagent(provider: CoreGraph.provider(*rounds, text_response("landed", usage:)), parent:,
                         journal: session_file, telemetry: session_file, observer: scribe, mode: :actor,
                         toolset: Lain::Toolset.new([EchoTool.new]), policy: CoreGraph.spawn_policy(only: %i[echo]),
                         announces_as: "issue_orchestrator")
    end

    def orchestrated
      Sync do |task|
        supervisor = Lain::Supervisor.new(journal: session_file).run(task)
        supervisor.adopt(role: "issue_orchestrator") { |worker_env| tool.launch_actor("land it", worker_env:) }.settle
      ensure
        supervisor&.stop
      end
      journal_records(session_io).find { |record| record["kind"] == "spawn" }.fetch("digest")
    end

    it "journals a turn_usage per request, each naming its spawn" do
      spawn = orchestrated

      expect(journal_records(session_io).count { |record| record["kind"] == "spawn" }).to eq(1)
      expect(journal_records(session_io, "turn_usage").map { |record| record["spawn"] }).to eq([spawn] * 3)
    end

    it "journals its progress under its role, a row per turn the session record holds" do
      spawn = orchestrated
      progress = journal_records(session_io, "child_progress")
      turns = journal_records(session_io, "child_turn")

      expect(progress.map { |record| record["spawn"] }.uniq).to eq([spawn])
      expect(progress.first).to include("role" => "issue_orchestrator", "turns" => 0)
      expect(progress.select { |record| record["head"] }.map { |record| record["turns"] }).to eq((1..turns.size).to_a)
      expect(turns.size).to be >= 3
    end
  end

  describe "the spend an actor's child reports" do
    let(:spend) { Lain::Budget::Shared.new }
    let(:tool) do
      CoreGraph.subagent(provider: CoreGraph.provider(text_response("ready", usage: Lain::Usage.new(input_tokens: 40))),
                         parent:, journal: session_file, observer: scribe, mode: :actor, spend:,
                         holder: Lain::Budget.ceilings(tokens: 1000).with(depth: 1))
    end

    it "rolls into its spawner once, at its reply, however often it is stopped" do
      Sync do |task|
        supervisor = Lain::Supervisor.new(journal: session_file).run(task)
        actor = supervisor.adopt(role: "researcher") { |worker_env| tool.launch_actor("go", worker_env:) }
        actor.settle
        actor.stop
        actor.stop
      ensure
        supervisor&.stop
      end

      expect([spend.spent.usage.total_tokens, spend.reserved]).to eq([40, 0])
    end
  end

  describe "the spend of a live actor's child" do
    let(:spend) { Lain::Budget::Shared.new }
    let(:tool) do
      CoreGraph.subagent(provider: CoreGraph.provider(text_response("ready", usage: Lain::Usage.new(input_tokens: 40))),
                         parent:, journal: session_file, observer: scribe, mode: :actor, spend:,
                         holder: Lain::Budget.ceilings(tokens: 1000).with(depth: 1))
    end

    it "settles into its spawner at its first answer, while the actor still lives" do
      Sync do |task|
        supervisor = Lain::Supervisor.new(journal: session_file).run(task)
        actor = supervisor.adopt(role: "researcher") { |worker_env| tool.launch_actor("go", worker_env:) }
        actor.settle

        expect([spend.spent.usage.total_tokens, spend.reserved, actor.dead?]).to eq([40, 0, false])
      ensure
        supervisor&.stop
      end
    end
  end

  describe "the spend of an actor's child its ceiling stopped" do
    let(:spend) { Lain::Budget::Shared.new }
    let(:tool) do
      looping = tool_response(["e1", "echo", { "text" => "again" }], usage: Lain::Usage.new(input_tokens: 30))
      CoreGraph.subagent(provider: CoreGraph.provider(looping), parent:, journal: session_file, observer: scribe,
                         mode: :actor, spend:, toolset: Lain::Toolset.new([EchoTool.new]),
                         policy: CoreGraph.spawn_policy(only: %i[echo]), budget: Lain::Budget.ceilings(iterations: 2),
                         holder: Lain::Budget.ceilings(tokens: 1000).with(depth: 1))
    end

    it "settles into its spawner, and frees its reservation, before anyone stops it" do
      Sync do |task|
        supervisor = Lain::Supervisor.new(journal: session_file).run(task)
        actor = supervisor.adopt(role: "researcher") { |worker_env| tool.launch_actor("go", worker_env:) }
        expect { actor.settle }.to raise_error(Lain::Budget::Exceeded)

        expect([spend.spent.usage.total_tokens, spend.reserved]).to eq([90, 0])
      ensure
        supervisor&.stop
      end
    end
  end

  describe "the messages ceiling" do
    let(:tool) do
      CoreGraph.subagent(provider: CoreGraph.provider(text_response("first"), text_response("second")), parent:,
                         journal: session_file, observer: scribe, mode: :actor,
                         budget: Lain::Budget.ceilings(messages:),
                         holder: Lain::Budget::Ceilings::UNLIMITED.with(depth: 1))
    end

    def lifecycles = journal_records(session_io).filter_map { |record| record.dig("payload", "lifecycle") }

    def with_actor
      Sync do |task|
        supervisor = Lain::Supervisor.new(journal: session_file).run(task)
        actor = supervisor.adopt(role: "researcher") { |worker_env| tool.launch_actor("go", worker_env:) }
        yield actor
      ensure
        supervisor&.stop
      end
    end

    def exceeded_messages = raise_error(Lain::Budget::Exceeded) { |error| expect(error.kind).to eq(:messages) }

    context "when the parent tells an actor launched under 2, before its first reply" do
      let(:messages) { 2 }
      let(:gate) { Lain::Promise.new }
      let(:tool) do
        gate = self.gate
        parked = Class.new(Lain::Provider::Mock) do
          define_method(:complete) do |request, **opts|
            gate.await
            super(request, **opts)
          end
        end.new(responses: [text_response("first")])
        CoreGraph.subagent(provider: parked, parent:, journal: session_file, observer: scribe, mode: :actor,
                           budget: Lain::Budget.ceilings(messages:),
                           holder: Lain::Budget::Ceilings::UNLIMITED.with(depth: 1))
      end

      it "refuses the third tell as messages and notes nothing for it" do
        with_actor do |actor|
          2.times { |n| actor.tell("note #{n}") }
          before = journal_records(session_io).size

          expect { actor.tell("one too many") }.to exceeded_messages
          expect(journal_records(session_io).size).to eq(before)
          gate.resolve(true)
        end
      end
    end

    context "when a tell and the first reply have used up 2" do
      let(:messages) { 2 }
      let(:tool) do
        CoreGraph.subagent(provider: CoreGraph.provider(text_response("first")), parent:, journal: session_file,
                           observer: scribe, mode: :actor, budget: Lain::Budget.ceilings(messages:),
                           holder: Lain::Budget::Ceilings::UNLIMITED.with(depth: 1))
      end

      it "refuses the next tell, since tells and replies share one count" do
        with_actor do |actor|
          actor.tell("one")
          actor.settle

          expect { actor.tell("two") }.to exceeded_messages
        end
      end
    end

    context "when an actor under 0 is asked for its first reply" do
      let(:messages) { 0 }

      it "fails as messages, tells the parent so, and is never read as stopped" do
        with_actor do |actor|
          expect { actor.settle }.to exceeded_messages
          expect(actor).to be_dead
          expect { actor.stop }.not_to raise_error
        end

        expect(lifecycles).to eq(%w[launched failed])
      end
    end

    context "when an actor under 1 is stopped after its reply" do
      let(:messages) { 1 }

      it "still lands the farewell, outside the count" do
        with_actor do |actor|
          actor.settle
          actor.stop
        end

        expect(lifecycles).to eq(%w[launched settled stopped])
      end
    end

    context "when an actor under 0 fails its turn" do
      let(:messages) { 0 }
      let(:tool) do
        prose = Lain::Response.new(content: [{ "type" => "text", "text" => "<tool_call>\n<function=bash>" }],
                                   stop_reason: :malformed)
        CoreGraph.subagent(provider: CoreGraph.provider(prose), parent:, journal: session_file, observer: scribe,
                           mode: :actor, budget: Lain::Budget.ceilings(messages:),
                           holder: Lain::Budget::Ceilings::UNLIMITED.with(depth: 1))
      end

      it "still tells the parent why, since a failure is a lifecycle note outside the count" do
        with_actor { |actor| expect { actor.settle }.to raise_error(Lain::Response::Failed) }

        expect(lifecycles).to eq(%w[launched failed])
      end
    end
  end

  describe "#settle" do
    let(:gate) { Lain::Promise.new }
    let(:blocked_provider) do
      gate = self.gate
      Class.new(Lain::Provider::Mock) do
        define_method(:complete) do |request, **opts|
          gate.await
          super(request, **opts)
        end
      end.new(responses: [text_response("actor ready")])
    end
    let(:tool) do
      CoreGraph.subagent(provider: blocked_provider, parent:, journal: session_file, observer: scribe, mode: :actor)
    end

    it "parks each waiting fiber until the child signals ready, then resumes it exactly once" do
      Sync do |task|
        supervisor = Lain::Supervisor.new(journal: session_file).run(task)
        actor = supervisor.adopt(role: "researcher") { |worker_env| tool.launch_actor("go", worker_env:) }
        resumed = []
        waiters = Array.new(2) { |i| task.async { resumed << [i, actor.settle] } }
        task.yield

        expect(resumed).to be_empty
        gate.resolve(:go)
        waiters.each(&:wait)

        expect(resumed.map(&:first).sort).to eq([0, 1])
        expect(resumed.map(&:last)).to all(be(actor))
      ensure
        supervisor&.stop
      end
    end
  end

  # The actor keeps its adoption ordinal for twins on the same work, and names
  # the work beside it, so its address is derived from what it was given as a
  # one-shot's is.
  describe "#launch" do
    it "records the digest of the prompt it was launched with in its :spawn" do
      Sync do |task|
        supervisor = Lain::Supervisor.new(journal: session_file).run(task)
        supervisor.adopt(role: "researcher") { |worker_env| tool.launch_actor("watch the build", worker_env:) }
        supervisor.stop
      ensure
        supervisor&.stop
      end

      spawn = journal_records(session_io).find { |record| record["type"] == "message" && record["kind"] == "spawn" }
      expect(spawn.fetch("payload")).to include("task" => Lain::Canonical.digest("watch the build"), "adoption" => 1)
    end
  end

  # A tool call written as prose is the provider's envelope, not the child's
  # findings, so it must never reach the parent as a settled answer.
  describe "a child whose answer is a prose tool call" do
    let(:envelope) { "<tool_call>\n<function=bash>\n<parameter=command>ls" }
    let(:tool) do
      prose = Lain::Response.new(content: [{ "type" => "text", "text" => envelope }], stop_reason: :malformed)
      CoreGraph.subagent(provider: CoreGraph.provider(prose), parent:,
                         journal: session_file, observer: scribe, mode: :actor)
    end

    def lifecycles
      journal_records(session_io).filter_map do |record|
        record.dig("payload", "lifecycle") if record["type"] == "message"
      end
    end

    def failed_note = journal_records(session_io).find { |record| record.dig("payload", "lifecycle") == "failed" }

    def run_to_failure
      Sync do |task|
        supervisor = Lain::Supervisor.new(journal: session_file).run(task)
        actor = supervisor.adopt(role: "researcher") { |worker_env| tool.launch_actor("go", worker_env:) }
        expect { actor.settle }.to raise_error(Lain::Response::Failed, /malformed/)
        expect(actor).to be_dead
      ensure
        supervisor&.stop
      end
    end

    it "tells the parent a failure naming malformed, and the child's completion reads failed" do
      run_to_failure

      expect(failed_note.dig("payload", "text")).to include("malformed")
      expect(lifecycles).not_to include("settled")
    end

    it "tells the parent the failure's words alone, never the envelope or the child's chain" do
      run_to_failure

      expect(failed_note.dig("payload", "text")).to eq(Lain::Response::Failure::PROSE_CALL)
    end

    # A farewell after the failure would mark the spawn stopped, and the fleet
    # row would read stopped for a child that failed.
    it "ends its trail at failed, through the supervisor's teardown" do
      run_to_failure

      expect(lifecycles).to eq(%w[launched failed])
    end
  end

  def quota(headers = {}, **options)
    reset = options.delete(:reset)
    headers = headers.merge(options.transform_keys(&:to_s))
    Lain::Provider::HTTP::QuotaError.new(Struct.new(:status, :body, :headers).new(429, "", headers), "limit reached",
                                         reset:)
  end

  describe "a child that meets a usage limit" do
    let(:sent) { [] }

    around { |example| with_env("TZ" => "America/New_York") { example.run } }

    # Raises the scripted errors in order, then answers; every request is kept, raised or not.
    def provider(*errors, answer: text_response("ready"))
      sent = self.sent
      Class.new(Lain::Provider::Mock) do
        define_method(:complete) do |request, **opts|
          sent << request
          raise errors.shift unless errors.empty?

          super(request, **opts)
        end
      end.new(responses: [answer])
    end

    # Answers each request from `script` in order: an Exception is raised, anything else is the reply.
    def scripted(*script)
      sent = self.sent
      Class.new(Lain::Provider::Mock) do
        define_method(:complete) do |request, **|
          sent << request
          reply = script.shift
          raise reply if reply.is_a?(Exception)

          reply
        end
      end.new(responses: [])
    end

    def launched(provider, sleeper: clock, **wiring)
      tool = CoreGraph.subagent(provider:, parent:, journal: session_file, observer: scribe, mode: :actor, **wiring)
      Sync do |task|
        supervisor = Lain::Supervisor.new(journal: session_file).run(task)
        actor = supervisor.adopt(role: "researcher") do |worker_env|
          tool.launch_actor("go", worker_env:, sleeper:)
        end
        yield actor, supervisor
      ensure
        supervisor&.stop
      end
    end

    def lifecycle_text(lifecycle)
      journal_records(session_io).find { |record| record.dig("payload", "lifecycle") == lifecycle }
                                 &.dig("payload", "text")
    end

    context "with a reset 10 minutes ahead" do
      it "waits until the reset, then asks again on the same agent and settles" do
        timeline = nil
        launched(provider(quota("retry-after" => "600"))) { |actor| timeline = actor.settle.timeline }

        expect(clock.waits).to eq([Time.utc(2026, 11, 21, 12, 10)])
        expect(lifecycle_text("settled")).to eq("ready")
        expect(sent.map(&:messages).uniq.size).to eq(1)
        expect(timeline.rewind(1).head_digest.to_s)
          .to eq(journal_records(session_io, "run_interrupted").first.fetch("head"))
      end

      it "journals 1 run_interrupted with reason quota and the reset time" do
        launched(provider(quota("retry-after" => "600"), quota("retry-after" => "600"))) { |actor, _| actor.settle }

        interrupted = journal_records(session_io, "run_interrupted")
        expect(interrupted.map { |record| record.values_at("reason", "reset_at") })
          .to eq([["quota", "2026-11-21T12:10:00Z"]])
      end
    end

    context "when the session file is folded for a watcher" do
      it "shows the paused child working and main unchanged, at the pause and after it" do
        launched(provider(quota("retry-after" => "600"))) { |actor, _| actor.settle }

        unit = Lain::Journal::Projection::AgentStates.unit
        folds = journal_records(session_io).each_with_object([unit]) do |raw, all|
          all << all.last.step(Lain::Telemetry.read(raw, strict: false))
        end
        at_pause = folds.drop(1).zip(journal_records(session_io)).find { |_, raw| raw["type"] == "run_interrupted" }
        spawn = journal_records(session_io).find { |raw| raw["kind"] == "spawn" }.fetch("digest")

        expect(at_pause.first.agents.to_h { [_1.id, _1.state] }).to eq("main" => :idle, spawn => :working)
        expect(at_pause.last["spawn"]).to eq(spawn)
      end

      it "tells the parent it paused, and when it resumes" do
        launched(provider(quota("retry-after" => "600"))) { |actor, _| actor.settle }

        expect(lifecycle_text("paused")).to eq("paused: usage quota, resumes at 07:10 EST")
      end

      it "tells the parent again when a later limit moves the resume" do
        launched(provider(quota("retry-after" => "600"), quota("retry-after" => "1200"))) { |actor, _| actor.settle }

        paused = journal_records(session_io).select { |record| record.dig("payload", "lifecycle") == "paused" }
        expect(paused.map { |record| record.dig("payload", "text")[/resumes at (.*)/, 1] })
          .to eq(["07:10 EST", "07:30 EST"])
        expect(journal_records(session_io, "run_interrupted").size).to eq(1)
      end
    end

    context "with a reset exactly 6 hours ahead" do
      it "waits for it" do
        launched(provider(quota("retry-after" => "21600"))) { |actor, _| actor.settle }

        expect(clock.waits).to eq([Time.utc(2026, 11, 21, 18)])
        expect(lifecycle_text("settled")).to eq("ready")
      end
    end

    context "with a reset further off than 6 hours" do
      it "stops for good at once, naming the reset, and holds nothing for it" do
        launched(provider(quota("retry-after" => "21601"))) do |actor|
          expect { actor.settle }.to raise_error(Lain::Provider::HTTP::QuotaError)
        end

        expect([clock.waits, sent.size]).to eq([[], 1])
        expect(journal_records(session_io, "run_interrupted").map { _1.values_at("reason", "paused") })
          .to eq([["quota", nil]])
        expect(lifecycle_text("failed")).to eq("stopped by the provider's usage limit; resets at 2026-11-21T18:00:01Z")
      end
    end

    context "with a limit it gives up on, seen by the person" do
      def told_after_giving_up(**wiring)
        launched(provider(quota("retry-after" => "21601")), **wiring) do |actor|
          expect { actor.settle }.to raise_error(Lain::Provider::HTTP::QuotaError)
        end
        notes = Class.new(Array) { def notify(note) = push(note) }.new
        notices_into(notes).tick
        notes.to_a
      end

      def notices_into(notes)
        window = Struct.new(:focused?).new(false)
        tracker = Lain::AgentStates::Tracker.new(clock: instance_double(Lain::RunClock, elapsed: 0.0))
        layers = -> { Lain::Mode::LayerSet.new }
        clock = Struct.new(:now).new(Time.utc(2026, 11, 21, 12))
        Lain::AgentStates::Notices.new(tracker:, notifier: notes, focus: window, delay: 0, layers:, clock:).tap do
          journal_records(session_io).each { tracker << Lain::Telemetry.read(_1, strict: false) }
        end
      end

      it "is told the child is stopped, not done, with when the limit resets", :seam do
        expect(told_after_giving_up).to eq(["stopped: subagent (quota, resumes 13:00)"])
      end

      it "names the child by its role", :seam do
        expect(told_after_giving_up(announces_as: Lain::Requester.new(name: "test_engineer", role: "test_engineer")))
          .to eq(["stopped: test_engineer (quota, resumes 13:00)"])
      end
    end

    # A role the actor spawned hits the limit inside the tool call, the way a
    # one-shot child's provider does: the error must reach the actor's own pause.
    context "when a tool the turn called meets the limit" do
      let(:effects) { [] }
      let(:events) { [] }
      let(:limits) { [quota("retry-after" => "600")] }

      def spawn_role
        limits = self.limits
        Class.new(Lain::Tool) do
          define_method(:name) { "spawn_role" }
          define_method(:description) { "Spawns a child that hits the limit once." }
          define_method(:parallel_safe?) { true }
          define_method(:input_schema) { { type: :object, properties: {} } }
          define_method(:perform) do |_input, _context|
            raise limits.shift unless limits.empty?

            Lain::Tool::Result.ok("child ok")
          end
        end.new
      end

      def side(delay: 0)
        events = self.events
        Class.new(Lain::Tool) do
          define_method(:name) { "side" }
          define_method(:description) { "A sibling with an effect." }
          define_method(:parallel_safe?) { true }
          define_method(:input_schema) { { type: :object, properties: {} } }
          define_method(:perform) do |_input, _context|
            sleep delay
            events << :side_done
            Lain::Tool::Result.ok("side done")
          end
        end.new
      end

      def results_of(request)
        message = request.messages.last
        (message[:content] || message["content"]).to_a.select { |block| block["type"] == "tool_result" }
      end

      def run_with(provider, tools, sleeper: clock)
        only = tools.map { |tool| tool.name.to_sym }
        launched(provider, sleeper:, toolset: Lain::Toolset.new(tools),
                           policy: CoreGraph.spawn_policy(only:)) { |actor, _| actor.settle }
      end

      it "pauses the actor to the reset instead of handing the model the error text" do
        run_with(scripted(tool_response(["c1", "spawn_role", {}]), text_response("landed")), [spawn_role])

        expect(journal_records(session_io, "run_interrupted").map { |record| record.values_at("reason", "reset_at") })
          .to eq([["quota", "2026-11-21T12:10:00Z"]])
        expect(clock.waits).to eq([Time.utc(2026, 11, 21, 12, 10)])
      end

      it "resumes onto a request that answers every call: the earned result kept, the stopped call said so" do
        provider = scripted(tool_response(["c1", "side", {}], ["c2", "spawn_role", {}]), text_response("landed"))
        run_with(provider, [side, spawn_role])

        results = results_of(sent.last)
        expect(results.map { |block| block["tool_use_id"] }).to eq(%w[c1 c2])
        expect(results.first.fetch("content")).to include("side done")
        expect(results.last.fetch("content")).to include("usage limit")
        expect(events).to eq([:side_done])
      end

      it "lets parallel siblings finish before the pause starts" do
        waiting = Class.new do
          def initialize(events) = @events = events
          def now = Time.utc(2026, 11, 21, 12)
          def until(_time) = @events << :pause_started
        end.new(events)
        provider = scripted(tool_response(["c2", "spawn_role", {}], ["c1", "side", {}]), text_response("landed"))
        run_with(provider, [side(delay: 0.1), spawn_role], sleeper: waiting)

        expect(events).to eq(%i[side_done pause_started])
      end
    end

    context "when the provider dated the limit from its own accounting" do
      def dated(window)
        quota(reset: Lain::Provider::HTTP::QuotaReset.new(window:, at: Time.utc(2026, 11, 21, 15)))
      end

      it "names the spent window in the pause note and waits for that reset" do
        launched(provider(dated("session"))) { |actor, _| actor.settle }

        expect(lifecycle_text("paused")).to eq("paused: session quota, resumes at 10:00 EST")
        expect(clock.waits).to eq([Time.utc(2026, 11, 21, 15)])
        expect(journal_records(session_io, "run_interrupted").map { |record| record["reset_at"] })
          .to eq(["2026-11-21T15:00:00Z"])
      end

      it "stops for good when the weekly reset is days away, naming it" do
        error = quota(reset: Lain::Provider::HTTP::QuotaReset.new(window: "weekly", at: Time.utc(2026, 11, 27)))
        launched(provider(error)) { |actor| expect { actor.settle }.to raise_error(Lain::Provider::HTTP::QuotaError) }

        expect(clock.waits).to eq([])
        expect(lifecycle_text("failed")).to eq("stopped by the provider's usage limit; resets at 2026-11-27T00:00:00Z")
      end
    end

    context "with an iteration ceiling of 3" do
      it "counts the iterations used before the pause, so the run sends 4 requests in all, the last the grace turn" do
        echo = ->(id) { tool_response([id, "echo", { "text" => id }]) }
        provider = scripted(echo.call("c1"), echo.call("c2"), quota("retry-after" => "60"), echo.call("c3"),
                            echo.call("c4"), text_response("done"))
        launched(provider, toolset: Lain::Toolset.new([EchoTool.new]), policy: CoreGraph.spawn_policy(only: %i[echo]),
                           budget: Lain::Budget.ceilings(iterations: 3)) do |actor|
          expect { actor.settle }.to raise_error(Lain::Budget::Exceeded)
        end

        expect(sent.size).to eq(4)
      end
    end

    context "when stopped during the wait, on the real clock" do
      it "ends the wait at once, with no cause, and the row reads stopped" do
        launched(provider(quota("retry-after" => "3600")),
                 sleeper: Lain::Agent::QuotaWait::Sleeper.new) do |actor, supervisor|
          row = supervisor.find { |registration| registration.actor.equal?(actor) }
          actor.stop

          expect([actor.cause, row.state, lifecycle_text("stopped")]).to eq([nil, :stopped, "actor stopped"])
        end
      end
    end

    context "when drained during the wait, on the real clock" do
      it "times the drain out on its own bound, and a stop then ends the wait at once" do
        launched(provider(quota("retry-after" => "3600")),
                 sleeper: Lain::Agent::QuotaWait::Sleeper.new) do |actor, supervisor|
          row = supervisor.find { |registration| registration.actor.equal?(actor) }
          pumped_until(Async::Task.current, reason: "the pause note") { lifecycle_text("paused") }
          supervisor.drain(within: 0.05).each(&:settle)
          actor.stop

          expect([journal_records(session_io, "drain_timed_out").size, actor.cause, row.state])
            .to eq([1, nil, :stopped])
          expect(lifecycle_text("stopped")).to eq("actor stopped")
        end
      end
    end

    context "with no reset time" do
      it "tells the parent once that it checks every 15 minutes, not once per probe" do
        launched(provider(quota, quota, quota)) { |actor, _| actor.settle }

        paused = journal_records(session_io).select { |record| record.dig("payload", "lifecycle") == "paused" }
        expect(clock.waits.size).to eq(3)
        expect(paused.map { |record| record.dig("payload", "text") })
          .to eq(["paused: usage quota, checking again every 15 minutes"])
      end

      it "probes every 15 minutes, 16 times, then fails with the quota cause" do
        launched(provider(*Array.new(17) { quota })) do |actor|
          expect { actor.settle }.to raise_error(Lain::Provider::HTTP::QuotaError)
        end

        start = Time.utc(2026, 11, 21, 12)
        expect(clock.waits).to eq((1..16).map { |probe| start + (probe * 900) })
        expect(sent.size).to eq(17)
        expect(lifecycle_text("failed")).to eq("stopped by the provider's usage limit")
      end
    end
  end

  describe "a child whose provider fails" do
    let(:failure) { RuntimeError.new("socket closed") }
    let(:tool) do
      error = failure
      provider = Class.new(Lain::Provider::Mock) { define_method(:complete) { |*, **| raise error } }.new(responses: [])
      CoreGraph.subagent(provider:, parent:, journal: session_file, observer: scribe, mode: :actor)
    end

    def failed_text
      Sync do |task|
        supervisor = Lain::Supervisor.new(journal: session_file).run(task)
        actor = supervisor.adopt(role: "researcher") do |worker_env|
          tool.launch_actor("go", worker_env:, sleeper: clock)
        end
        expect { actor.settle }.to raise_error(failure.class)
      ensure
        supervisor&.stop
      end
      journal_records(session_io).find { |record| record.dig("payload", "lifecycle") == "failed" }
                                 &.dig("payload", "text")
    end

    it "tells the parent a failed note naming the error class and message" do
      expect(failed_text).to eq("RuntimeError: socket closed")
    end

    context "with a usage limit" do
      let(:failure) do
        response = Struct.new(:status, :body, :headers).new(429, "", { "retry-after" => "3600" })
        Lain::Provider::HTTP::QuotaError.new(response, "limit reached")
      end

      it "tells the parent it was stopped by the limit, and when it resets, once every wait met it again" do
        expect(failed_text).to eq("stopped by the provider's usage limit; resets at 2026-11-22T05:00:00Z")
      end
    end

    context "when telling the parent fails too" do
      let(:tool) do
        error = failure
        armed = false
        provider = Class.new(Lain::Provider::Mock) do
          define_method(:complete) do |*, **|
            armed = true
            raise error
          end
        end.new(responses: [])
        once = [IOError.new("journal closed")]
        observer = lambda do |event|
          raise once.pop if armed && !once.empty?

          scribe.call(event)
        end
        CoreGraph.subagent(provider:, parent:, journal: session_file, observer:, mode: :actor)
      end

      def run_to_failure
        Sync do |task|
          supervisor = Lain::Supervisor.new(journal: session_file).run(task)
          actor = supervisor.adopt(role: "researcher") { |worker_env| tool.launch_actor("go", worker_env:) }
          expect { actor.settle }.to raise_error(RuntimeError, "socket closed")
        ensure
          supervisor&.stop
        end
      end

      it "surfaces the turn's own error from settle and records that the parent was not told" do
        run_to_failure

        failed = journal_records(session_io).select { |record| record["type"] == "observer_failed" }
        expect(failed.map { |record| record["message"] }).to eq(["journal closed"])
      end

      it "never sends a stopped note for a child that failed" do
        run_to_failure

        stopped = journal_records(session_io).select { |record| record.dig("payload", "lifecycle") == "stopped" }
        expect(stopped).to be_empty
      end

      it "reads failed in the supervisor until stopped, and the stop writes the failed mark that was lost" do
        Sync do |task|
          supervisor = Lain::Supervisor.new(journal: session_file).run(task)
          actor = supervisor.adopt(role: "researcher") { |worker_env| tool.launch_actor("go", worker_env:) }
          expect { actor.settle }.to raise_error(RuntimeError, "socket closed")
          row = supervisor.find { |registration| registration.actor.equal?(actor) }

          expect(row.state).to eq(:failed)
          actor.stop
        ensure
          supervisor&.stop
        end

        expect(lifecycles).to eq(%w[launched failed])
        expect(reader_states).to eq(failed_by_every_reader)
      end
    end
  end

  describe "the lifecycle marks an actor writes" do
    def raising_once_on(mark)
      failing = [IOError.new("journal closed")]
      lambda do |event|
        raise failing.pop if event.body["lifecycle"] == mark && !failing.empty?

        scribe.call(event)
      end
    end

    def supervised(tool, sleeper: clock)
      Sync do |task|
        supervisor = Lain::Supervisor.new(journal: session_file).run(task)
        actor = supervisor.adopt(role: "researcher") { |worker_env| tool.launch_actor("go", worker_env:, sleeper:) }
        yield actor, task
      ensure
        supervisor&.stop
      end
    end

    context "when the turn hits its ceiling and the failed note's write raises" do
      let(:tool) do
        looping = tool_response(["e1", "echo", { "text" => "again" }])
        CoreGraph.subagent(provider: CoreGraph.provider(looping), parent:, journal: session_file,
                           observer: raising_once_on("failed"), mode: :actor, toolset: Lain::Toolset.new([EchoTool.new]),
                           policy: CoreGraph.spawn_policy(only: %i[echo]), budget: Lain::Budget.ceilings(iterations: 2))
      end

      it "writes the lost failed mark when it is stopped, and no stopped mark" do
        supervised(tool) do |actor|
          expect { actor.settle }.to raise_error(IOError)
          actor.stop
        end

        expect(lifecycles).to eq(%w[launched failed])
        expect(reader_states).to eq(failed_by_every_reader)
      end
    end

    context "when the settled note's write raises" do
      let(:tool) do
        CoreGraph.subagent(provider: CoreGraph.provider(text_response("ready")), parent:, journal: session_file,
                           observer: raising_once_on("settled"), mode: :actor)
      end

      it "tells the parent of the failure, and a later stop journals nothing" do
        supervised(tool) do |actor|
          expect { actor.settle }.to raise_error(IOError)
          actor.stop
        end

        expect(lifecycles).to eq(%w[launched failed])
      end
    end

    context "when a settled actor is stopped twice, then told something" do
      it "journals 1 stopped mark, and the tell raises Stopped" do
        supervised(tool) do |actor|
          actor.settle
          2.times { actor.stop }

          expect { actor.tell("too late") }.to raise_error(described_class::Stopped)
        end

        expect(stops.size).to eq(1)
      end
    end

    context "when the turn answers while the stopped farewell's write is suspended" do
      let(:tool) do
        provider = Class.new(Lain::Provider::Mock) do
          define_method(:complete) do |request, **opts|
            3.times { Async::Task.current.yield }
            super(request, **opts)
          end
        end.new(responses: [text_response("ready")])
        observer = lambda do |event|
          scribe.call(event)
          5.times { Async::Task.current.yield } if event.body["lifecycle"] == "stopped"
        end
        CoreGraph.subagent(provider:, parent:, journal: session_file, observer:, mode: :actor)
      end

      it "journals no settled mark behind the stopped one" do
        supervised(tool) { |actor, _task| actor.stop }

        expect(lifecycles).to eq(%w[launched stopped])
      end
    end

    context "when a stop arrives while the failed note's write is suspended" do
      def suspending_failed(where)
        lambda do |event|
          failing = event.body["lifecycle"] == "failed"
          5.times { Async::Task.current.yield } if failing && where == :before_landing
          scribe.call(event)
          5.times { Async::Task.current.yield } if failing && where == :after_landing
        end
      end

      def ceiling_tool(observer)
        looping = tool_response(["e1", "echo", { "text" => "again" }])
        CoreGraph.subagent(provider: CoreGraph.provider(looping), parent:, journal: session_file, observer:,
                           mode: :actor, toolset: Lain::Toolset.new([EchoTool.new]),
                           policy: CoreGraph.spawn_policy(only: %i[echo]), budget: Lain::Budget.ceilings(iterations: 2))
      end

      def raising_tool(observer)
        provider = Class.new(Lain::Provider::Mock) { define_method(:complete) { |*, **| raise "socket closed" } }
        CoreGraph.subagent(provider: provider.new(responses: []), parent:, journal: session_file, observer:,
                           mode: :actor)
      end

      def failed_twice_and_rebuilt
        messages = Lain::Journal.records(session_io.string.lines, typed: true).to_a.grep(Lain::Telemetry::Message)
        failed = messages.select { Lain::StatusFeed::SpawnLifecycle.new(_1).mark == :failed }
        spawn = messages.find { |message| message.kind == :spawn }.digest
        { records: failed.size, digests: failed.map(&:digest).uniq.size,
          rebuilt: Lain::Journal::Projection::Lineage.over(messages, strict: true)[spawn].state }
      end

      def stopped_mid_write(builder, where)
        supervised(send(builder, suspending_failed(where))) do |actor, task|
          2.times { task.yield }
          actor.stop
        end
      end

      %i[ceiling_tool raising_tool].each do |builder|
        it "journals 1 failed mark through #{builder}, the write suspended before it lands" do
          stopped_mid_write(builder, :before_landing)

          expect(lifecycles).to eq(%w[launched failed])
        end

        # The actor cannot tell a write that landed and was then cancelled from
        # one that never landed, so it writes again and the rebuild dedupes.
        it "journals the failed record twice through #{builder}, and the rebuild reads it failed once" do
          stopped_mid_write(builder, :after_landing)

          expect(failed_twice_and_rebuilt).to eq(records: 2, digests: 1, rebuilt: :failed)
        end
      end

      it "journals the failed record twice when its write lands and then raises, and the rebuild reads failed" do
        once = [IOError.new("tee closed")]
        observer = lambda do |event|
          scribe.call(event)
          raise once.pop if event.body["lifecycle"] == "failed" && !once.empty?
        end
        supervised(raising_tool(observer)) do |actor|
          expect { actor.settle }.to raise_error(RuntimeError, "socket closed")
          actor.stop
        end

        expect(failed_twice_and_rebuilt).to eq(records: 2, digests: 1, rebuilt: :failed)
      end
    end

    # The farewell's write path may yield after the record lands, and a quota
    # wait parked behind it then resumes into a pause note.
    context "when a quota wait resumes after the stopped farewell landed" do
      let(:yielding_clock) do
        Class.new do
          attr_reader :now

          def initialize(now) = @now = now

          def until(time)
            @now = [time, @now].max
            Async::Task.current.yield
          end
        end.new(Time.utc(2026, 11, 21, 12))
      end

      let(:tool) do
        errors = Array.new(40) { |n| quota("retry-after" => (600 + (n * 60)).to_s) }
        provider = Class.new(Lain::Provider::Mock) do
          define_method(:complete) do |request, **opts|
            raise errors.shift unless errors.empty?

            super(request, **opts)
          end
        end.new(responses: [text_response("ready")])
        observer = lambda do |event|
          scribe.call(event)
          Async::Task.current.yield if event.body["lifecycle"] == "stopped"
        end
        CoreGraph.subagent(provider:, parent:, journal: session_file, observer:, mode: :actor)
      end

      it "journals nothing after the stopped mark" do
        supervised(tool, sleeper: yielding_clock) do |actor, task|
          3.times { task.yield }
          actor.stop
        end

        expect(lifecycles.drop_while { |mark| mark != "stopped" }).to eq(%w[stopped])
      end
    end
  end
end
