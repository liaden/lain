# frozen_string_literal: true

require "fileutils"

require "async"
require "async/queue"
require "json"
require "stringio"
require "timeout"
require "tmpdir"

# The orchestration reactor ABOVE the Agent. Actor#launch spawns its
# fiber on Async::Task.current, and Agent#ask's per-call Sync owns any fiber a
# tool dispatch spawns -- so until now actors were programmatic-only, launched
# by a caller holding its own reactor. The Supervisor IS that caller as an
# object: it owns a long-lived reactor task actors launch under, keeps the
# registry a HUD or a graceful drain enumerates, and is the presence that
# unrefuses the model-dispatched :actor (see subagent_spec).
RSpec.describe Lain::Supervisor do
  let(:store) { CoreGraph.store }
  let(:log) { Lain::Tools::Subagent::Log.new }
  # A sandbox units over a recording unit and a lease with a checkout, for the adoptions below.
  let(:unit_log) { [] }
  let(:key) { Lain::Sandbox::Units::KEY }
  let(:chat) do
    log = unit_log
    unit = Struct.new(:id, :root) do
      define_method(:parts) { [] }
      define_method(:start) { log << [:start, id] }
      define_method(:stop) { |_crash = nil| log << [:stop, id] }
    end
    sequence = 0
    Class.new { define_method(:for_lease) { |lease| unit.new("unit-#{sequence += 1}", lease.origin.path) } }.new
  end
  let(:units) { Lain::Sandbox::Units.new(chat: -> { chat }) }
  let(:checkout) do
    Class.new do
      def acquire(_worker_id)
        Lain::Isolation::Lease.new(worker_env: Lain::WorkerEnv.new(cwd: "/leased", env: {}),
                                   origin: Lain::Isolation::Lease::Origin.new(path: "/leased"))
      end
    end.new
  end

  let(:parent_timeline) do
    CoreGraph.timeline(store:)
             .commit(role: :user, content: [{ "type" => "text", "text" => "hi" }])
             .commit(role: :assistant, content: [{ "type" => "text", "text" => "yo" }])
  end

  # The one road an actor's lifecycle takes to the record: the seam's observer,
  # which in a chat is the scribe turning each :spawn and :message into a
  # Telemetry::Message. Its turn records are left out, as the fold reads none.
  def lifecycle_into(journal)
    ->(event) { journal << Lain::Telemetry::Message.from_event(event) unless event.kind == :turn }
  end

  def actor_tool(*responses, journal: CoreGraph.journal)
    CoreGraph.subagent(provider: CoreGraph.provider(*responses),
                       parent: parent_timeline, journal:, observer: lifecycle_into(journal), mode: :actor, log:)
  end

  # A child provider that announces entry and parks; a :raise release fails
  # the in-flight call instead of answering it -- deterministic sequencing for
  # every "mid-turn" window below (the review probes' idiom).
  before do
    stub_const("SupervisorParkProvider", Class.new(Lain::Provider::Mock) do
      def initialize(entered:, release:, **rest)
        super(**rest)
        @entered = entered
        @release = release
      end

      def complete(request)
        @entered.enqueue(true)
        raise Lain::Error, "provider failure injected mid-turn" if @release.dequeue == :raise

        super
      end
    end)
  end

  def parking_tool(entered:, release:, journal: CoreGraph.journal)
    CoreGraph.subagent(
      provider: SupervisorParkProvider.new(entered:, release:, responses: [text_response("late")]),
      parent: parent_timeline, journal:, observer: lifecycle_into(journal), mode: :actor, log:
    )
  end

  # ---- Scenario: the reactor task outlives the launching scope ---------------

  describe "owning the reactor" do
    # A body that raises before #stop leaves the supervisor's park waiting on a
    # notification nothing will signal, so a raw Sync never ends and the run
    # hangs with the raise unreported. The helper stops in an ensure.
    it "fails a supervised body that raises before #stop, rather than hanging the reactor" do
      supervisor = described_class.new
      outcome = Timeout.timeout(10) do
        supervised(supervisor) { raise Lain::Error, "the body failed before #stop" }
      rescue Lain::Error => e
        e.message
      end

      expect([outcome, supervisor.running?]).to eq(["the body failed before #stop", false])
    end

    it "keeps an adopted actor alive past the launching task, and ends it under #stop" do
      supervised do |supervisor, task|
        tool = actor_tool(text_response("actor ready"))

        actor = nil
        task.async do
          actor = supervisor.adopt(role: "researcher") do
            tool.launch_actor("go", worker_env: Lain::WorkerEnv.default)
          end
        end.wait

        # The launching task has finished, but the actor's fiber persists under
        # the supervisor's own task: still settleable, still tellable.
        expect(actor.settle).to eq(actor)
        expect(actor).not_to be_dead
        actor.tell("still with me?")

        supervisor.stop
        expect(actor).to be_stopped
      end
    end

    it "refuses to adopt before #run -- there is no reactor task to own the fiber" do
      supervisor = described_class.new

      expect { supervisor.adopt(role: "researcher") { raise "never launched" } }
        .to raise_error(described_class::NotRunning, /run/)
    end

    # One reactor per Supervisor's LIFE, enforced (review NIT g2): re-arming a
    # stopped supervisor would carry the first life's dead registry rows into
    # the second -- build another Supervisor instead.
    it "answers running? across its lifecycle, and refuses a second #run -- even after #stop" do
      supervisor = described_class.new
      expect(supervisor.running?).to be(false)

      # The trailing `ensure supervisor.stop` (here and below): a failed
      # expectation must FAIL the example, not hang the reactor on the parked
      # supervisor task -- #stop is idempotent, so the happy path pays nothing.
      Sync do |task|
        supervisor.run(task)
        expect(supervisor.running?).to be(true)
        expect { supervisor.run(task) }.to raise_error(described_class::AlreadyRunning)
        supervisor.stop
        expect { supervisor.run(task) }.to raise_error(described_class::AlreadyRunning)
      ensure
        supervisor.stop
      end

      expect(supervisor.running?).to be(false)
    end

    # Registration must happen INSIDE the adopted task. The
    # append used to run on the CALLER's fiber after `.wait` -- a launch block
    # that awaits plus an adopter cancelled in that window left a live actor
    # the registry never heard of: invisible to the HUD, skipped by the drain,
    # torn down by #stop without a farewell.
    it "registers inside the adopted task: a cancelled adopter cannot orphan a live actor" do
      journal = Lain::Channel.new
      launched = nil
      supervised do |supervisor, task|
        gate = Async::Queue.new
        adopter = task.async do
          supervisor.adopt(role: "ghost-no-more") do
            launched = actor_tool(text_response("ready"), journal:).launch_actor("go", worker_env: Lain::WorkerEnv.default)
            gate.dequeue # any real await in a launch opens this window
            launched
          end
        end
        adopter.stop        # the adopting caller dies mid-spawn
        gate.enqueue(:go)   # the launch completes under the supervisor's task
        task.yield          # enqueue only SCHEDULES the adopted fiber; let it run
        launched.settle

        expect(supervisor.map(&:role)).to eq(["ghost-no-more"])
        supervisor.stop
        expect(launched).to be_stopped
      end

      farewell = journal.drain.grep(Lain::Telemetry::Message).find { |m| m.payload["lifecycle"] == "stopped" }
      expect(farewell).not_to be_nil
    end
  end

  # ---- Scenario: actor registry is queryable ---------------------------------

  describe "the registry" do
    it "enumerates adoptions with role, state, address, and head digest" do
      supervised do |supervisor|
        tool = actor_tool(text_response("one"), text_response("two"))
        researcher = supervisor.adopt(role: "researcher") { tool.launch_actor("first", worker_env: Lain::WorkerEnv.default) }
        scout = supervisor.adopt(role: "scout") { tool.launch_actor("second", worker_env: Lain::WorkerEnv.default) }
        [researcher, scout].each(&:settle)

        expect(supervisor.map(&:role)).to eq(%w[researcher scout])
        expect(supervisor.map(&:state)).to eq(%i[running running])
        expect(supervisor.map(&:address)).to eq([researcher.address, scout.address])
        expect(supervisor.map(&:head_digest))
          .to eq([researcher.timeline.head_digest, scout.timeline.head_digest])
        expect(supervisor.map(&:head_digest)).to all(be_a(String))
      end
    end

    it "derives state from the actor's own predicates: stopped and failed read as such" do
      supervised do |supervisor|
        healthy = supervisor.adopt(role: "healthy") { actor_tool(text_response("ok")).launch_actor("go", worker_env: Lain::WorkerEnv.default) }
        # Zero scripted responses: the Mock provider raises on the child's first call.
        doomed = supervisor.adopt(role: "doomed") { actor_tool.launch_actor("go", worker_env: Lain::WorkerEnv.default) }
        healthy.settle
        expect { doomed.settle }.to raise_error(Lain::Error)
        healthy.stop

        expect(supervisor.map(&:state)).to eq(%i[stopped failed])
      end
    end

    # The Shutdown drain duck: draining awaits QUIESCENCE. A dead actor
    # (stopped, or failed its turn) is already quiescent -- re-raising its
    # captured failure would tear down the very drain closing the session.
    it "settles live registrations and skips dead ones without re-raising" do
      supervised do |supervisor|
        live = supervisor.adopt(role: "live") { actor_tool(text_response("ok")).launch_actor("go", worker_env: Lain::WorkerEnv.default) }
        dead = supervisor.adopt(role: "dead") { actor_tool.launch_actor("go", worker_env: Lain::WorkerEnv.default) }
        expect { dead.settle }.to raise_error(Lain::Error)

        expect { supervisor.each(&:settle) }.not_to raise_error
        expect(live).not_to be_dead
      end
    end

    it "#live answers only the rows currently running -- the predicate /stop and /undo both read" do
      supervised do |supervisor|
        supervisor.adopt(role: "researcher") { actor_tool(text_response("ok")).launch_actor("go", worker_env: Lain::WorkerEnv.default) }
        doomed = supervisor.adopt(role: "doomed") { actor_tool.launch_actor("go", worker_env: Lain::WorkerEnv.default) }
        expect { doomed.settle }.to raise_error(Lain::Error)

        expect(supervisor.live.map(&:role)).to eq(["researcher"])
      end
    end

    # The review BLOCKER: the dead-skip alone was check-then-wait -- an
    # actor LIVE at the check that fails DURING the await re-raised out of
    # Shutdown#drain's each(&:settle), killed the coordinator fiber, and
    # close(:exit) was never journaled. Registration#settle must absorb the
    # mid-drain failure; it stays loud for direct callers, because
    # Actor#settle re-raises the captured failure on every call.
    it "absorbs a failure landing DURING a settle: the drain survives, direct settle stays loud" do
      supervised do |supervisor, task|
        entered = Async::Queue.new
        release = Async::Queue.new
        actor = supervisor.adopt(role: "flaky") { parking_tool(entered:, release:).launch_actor("go", worker_env: Lain::WorkerEnv.default) }
        entered.dequeue # the actor is provably mid-turn: live at the dead? check

        drain = task.async { supervisor.each(&:settle) }
        release.enqueue(:raise) # the in-flight turn now fails, under the parked settle

        expect { drain.wait }.not_to raise_error
        expect(supervisor.map(&:state)).to eq([:failed])
        expect { actor.settle }.to raise_error(Lain::Error, /injected/)
      end
    end
  end

  # ---- The drain is bounded by the grace window ------------------------------
  #
  # Grace used to bound only the countdown: once draining, a hung actor wedged
  # wait_responses forever and a queued sigquit sat unread behind the blocked
  # coordinator fiber. {Supervisor#drain} is the bounded view Conductor hands
  # Shutdown's `actors:` -- one settle for the whole fleet, capped by the
  # window, journaling a timeout instead of silently dropping it.
  describe "the bounded drain" do
    it "caps a hung fleet at the window and journals drain_timed_out with the fleet's roles" do
      journal = Lain::Channel.new
      supervised(described_class.new(journal:)) do |supervisor, _task|
        entered = Async::Queue.new
        release = Async::Queue.new
        supervisor.adopt(role: "hung") { parking_tool(entered:, release:).launch_actor("go", worker_env: Lain::WorkerEnv.default) }
        entered.dequeue # provably mid-turn; nothing will ever release it

        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        supervisor.drain(within: 0.05).each(&:settle)

        expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1
        timeout = journal.drain.find { |r| r.to_journal["type"] == "drain_timed_out" }
        expect(timeout).not_to be_nil
        expect(timeout.to_journal["roles"]).to eq(["hung"])
        expect(timeout.to_journal["within"]).to eq(0.05)
      ensure
        supervisor&.stop
      end
    end

    it "settles a healthy fleet without journaling a timeout" do
      journal = Lain::Channel.new
      supervised(described_class.new(journal:)) do |supervisor, _task|
        actor = supervisor.adopt(role: "prompt") { actor_tool(text_response("ok")).launch_actor("go", worker_env: Lain::WorkerEnv.default) }

        supervisor.drain(within: 5).each(&:settle)

        expect(actor).not_to be_dead
        expect(journal.drain.select { |r| r.to_journal["type"] == "drain_timed_out" }).to be_empty
      ensure
        supervisor&.stop
      end
    end
  end

  # ---- Scenario: actor lifecycle is journaled in the state-feed shape --------

  describe "actor lifecycle journaling" do
    def journaled_lifecycle(journal)
      tool = actor_tool(text_response("ready"), journal:)
      supervised do |supervisor|
        actor = supervisor.adopt(role: "researcher") { |worker_env| tool.launch_actor("go", worker_env:) }
        actor.settle
        actor.tell("nudge")
        actor.stop
        supervisor.stop
        actor
      end
    end

    # Lifecycle transitions carry a machine-readable
    # body-level "lifecycle" discriminator (launched/settled/stopped) --
    # events are content-addressed, so the marker lands NOW, not after
    # recorded journals exist. A tell is conversation, not a transition, and
    # its absence of the key is what distinguishes it.
    it "journals launch, settle, tell, and stop -- transitions carry the lifecycle discriminator, tells do not" do
      journal = Lain::Channel.new
      actor = journaled_lifecycle(journal)

      events = journal.drain.grep(Lain::Telemetry::Message)
      expect(events.map(&:kind)).to eq(%i[spawn message message message])

      spawn, reply, tell, farewell = events
      expect(spawn.digest).to eq(actor.address)
      expect(spawn.payload["lifecycle"]).to eq("launched")
      expect(reply.from).to eq(actor.address)
      expect(reply.to).to eq(Lain::EventLog::ChainWriter.correlation_of(parent_timeline))
      expect(reply.payload["lifecycle"]).to eq("settled")
      expect(tell.payload).to eq({ "text" => "nudge" })
      expect(farewell.from).to eq(actor.address)
      expect(farewell.payload).to eq({ "text" => "actor stopped", "lifecycle" => "stopped" })
    end

    # The published roster stepped record by record, not just at the end: this
    # example asserted `[actor.address]` for as long as the feed had an arrival
    # side and no retirement side. Reading it after EVERY record is what keeps
    # the empty tail a retirement rather than an absence -- a feed that observed
    # nothing publishes an empty fleet too.
    #
    # Narrowed to the Telemetry::Message records, as the sibling example above
    # does, so the four readings are the four lifecycle records and not the
    # fifth thing the raw drain also carries.
    it "feeds the fleet field: the :spawn lands, a settle and a tell pass through inertly, the farewell retires it" do
      journal = Lain::Channel.new
      actor = journaled_lifecycle(journal)

      Dir.mktmpdir("supervisor-spec") do |dir|
        path = File.join(dir, "state.json")
        feed = Lain::StatusFeed.new(path:)
        fleet_after_each = journal.drain.grep(Lain::Telemetry::Message).map do |event|
          feed << event
          JSON.parse(File.read(path))["fleet"]
        end

        expect(fleet_after_each).to eq(([[actor.address]] * 3) + [[]])
        expect(JSON.parse(File.read(path))["inbox_count"]).to eq(0)
      end
    end
  end

  # ---- The Conductor hands the registry to Shutdown's drain ------------------

  describe "Conductor wiring" do
    around do |example|
      saved = Lain::CLI::Signals::MAP.keys.to_h { |name| [name, Signal.trap(name, "DEFAULT")] }
      example.run
    ensure
      saved.each { |name, handler| Signal.trap(name, handler) }
    end

    let(:chronicle) do
      Class.new do
        def initialize = @reasons = []
        attr_reader :reasons

        def catch_up(_timeline) = self
        def interrupted(**) = self
        def close(reason:) = tap { @reasons << reason }
      end.new
    end

    # render_countdown hands the coordinator out through a queue, so the driver
    # can send :wait_responses the moment the grace window provably renders.
    let(:tty) do
      Class.new do
        def initialize = @coordinators = Async::Queue.new
        attr_reader :coordinators

        def render_countdown(options:, **) = tap { @coordinators.enqueue(options[:coordinator]) }
        def stop_countdown = self
        def prompt_drawn? = false
      end.new
    end

    before do
      stub_const("ParkProvider", Class.new(Lain::Provider::Mock) do
        def initialize(entered:, release:, **rest)
          super(**rest)
          @entered = entered
          @release = release
        end

        def complete(request)
          @entered.enqueue(true)
          @release.dequeue
          super
        end
      end)
    end

    def drain_driver(task, entered:, release:)
      task.async do
        entered.dequeue
        Process.kill("INT", Process.pid)
        tty.coordinators.dequeue.signal(:wait_responses)
        release.enqueue(true)
      end
    end

    # Conductor asks the supervisor for its BOUNDED drain view, with
    # the ask's own grace as the window -- the fake records the handoff.
    it "wait_responses settles the supervisor's bounded drain view, capped by grace" do
      settled = []
      windows = []
      registration = Object.new
      registration.define_singleton_method(:settle) { settled << :actor }
      supervisor = Object.new
      supervisor.define_singleton_method(:drain) do |within:|
        windows << within
        [registration]
      end
      # The close stops the fleet before the record shuts, so the duck owes that too.
      supervisor.define_singleton_method(:stop) { self }
      conductor = Lain::CLI::Conductor.new(
        tty:, chronicle:, signals: Lain::CLI::Signals.new.install,
        grace: 60, clock: -> { 1000.0 }, tick: 0.005, supervisor:
      )
      entered = Async::Queue.new
      release = Async::Queue.new
      agent = CoreGraph.agent(provider: ParkProvider.new(entered:, release:, responses: [text_response]),
                              toolset: CoreGraph.toolset([]),
                              context: CoreGraph.context(model: "m", max_tokens: 64))

      outcome = nil
      Sync do |task|
        driver = drain_driver(task, entered:, release:)
        outcome = conductor.supervise(task, -> { agent.timeline }) { agent.ask("hi") }
        driver.wait
      end

      expect(settled).to eq([:actor])
      expect(windows).to eq([60])
      expect(outcome.closed?).to be(true)
      expect(chronicle.reasons).to eq([:exit])
    end
  end

  # ---- Scenario: isolation lease lifecycle -----------------------------------
  #
  # A worker leases an isolated WorkerEnv on adopt, its tools run under that
  # leased cwd/env, and the lease is released on #stop. The default backend is
  # the shared-process Null, so a supervisor with no isolation wired is
  # unchanged; a recording backend here proves the acquire/release flow and the
  # WorkerEnv reaching the child's tools.

  describe "isolation lease lifecycle" do
    # RecordingIsolation is the Isolation duck: it hands out real
    # {Isolation::Lease}s over a fixed WorkerEnv and records every acquire and
    # release by worker key, so a spec asserts the lifecycle without a git
    # checkout (the real Worktree backend is tested in its own spec). EnvProbe's
    # child tool records the WorkerEnv its Session lends it -- the honest "the
    # worker's tools ran under its leased WorkerEnv" assertion.
    before do
      stub_const("RecordingIsolation", Class.new do
        attr_reader :acquired, :released

        def initialize(env)
          @env = env
          @acquired = []
          @released = []
        end

        def acquire(worker_id)
          @acquired << worker_id
          recorder = self
          Lain::Isolation::Lease.new(worker_env: @env, on_release: -> { recorder.released << worker_id })
        end
      end)

      stub_const("EnvProbe", Class.new(Lain::Tool) do
        define_method(:initialize) do |sink|
          super()
          @sink = sink
        end
        def name = "env_probe"
        def description = "records the worker env its session lends it"
        def input_schema = { type: :object, properties: {}, required: [] }

        def perform(_input, invocation)
          @sink << session_of(invocation).worker_env
          Lain::Tool::Result.ok("probed")
        end
      end)
    end

    # The child's first turn calls the probe, then settles.
    def probing_actor_tool(collector)
      CoreGraph.subagent(
        provider: CoreGraph.provider(tool_response(%w[p env_probe] << {}), text_response("done")),
        toolset: CoreGraph.toolset([EnvProbe.new(collector)]),
        parent: parent_timeline, mode: :actor, log:
      )
    end

    let(:leased_env) { Lain::WorkerEnv.new(cwd: "/leased/checkout", env: { "DATABASE_URL" => "postgres://worker" }) }

    it "acquires a lease on adopt, runs the worker's tools under its WorkerEnv, and releases on stop" do
      backend = RecordingIsolation.new(leased_env)
      seen = []
      supervised(described_class.new(isolation: backend)) do |supervisor, _task|
        tool = probing_actor_tool(seen)

        actor = supervisor.adopt(role: "worker") { |worker_env| tool.launch_actor("go", worker_env:) }
        actor.settle

        expect(backend.acquired.size).to eq(1)      # a lease was acquired on adopt
        expect(seen).to eq([leased_env])            # the child's tool ran under it
        expect(backend.released).to be_empty        # not released while alive
        supervisor.stop
      end
      expect(backend.released.size).to eq(1)        # released on teardown
    end

    it "releases a distinct lease per adopted worker on stop" do
      backend = RecordingIsolation.new(leased_env)
      supervised(described_class.new(isolation: backend)) do |supervisor, _task|
        supervisor.adopt(role: "a") do
          actor_tool(text_response("ok")).launch_actor("go", worker_env: Lain::WorkerEnv.default)
        end.settle
        supervisor.adopt(role: "b") do
          actor_tool(text_response("ok")).launch_actor("go", worker_env: Lain::WorkerEnv.default)
        end.settle

        expect(backend.acquired.size).to eq(2)
        expect(backend.acquired.uniq.size).to eq(2) # distinct worker keys, so worktree paths never collide
        supervisor.stop
      end
      expect(backend.released.size).to eq(2)
    end

    # The escalation trigger's other half: a launch that raises AFTER the lease
    # was acquired must not leak the provisioned resource.
    it "releases the lease when the launch fails, leaking nothing" do
      backend = RecordingIsolation.new(leased_env)
      supervised(described_class.new(isolation: backend)) do |supervisor, _task|
        expect { supervisor.adopt(role: "doomed") { raise Lain::Error, "launch blew up" } }
          .to raise_error(Lain::Error, /blew up/)

        expect(backend.acquired.size).to eq(1)
        expect(backend.released.size).to eq(1)      # reclaimed on the failed adoption
        expect(supervisor.to_a).to be_empty         # nothing registered
        supervisor.stop
      end
    end

    # The cancellation window (panel fix): a lease acquired, then the adopted
    # task CANCELLED mid-launch. Async::Stop is an Exception, not a
    # StandardError, so a `rescue StandardError` would miss it and strand an
    # orphan worktree invisible to #stop -- the reclaim must ride `ensure`.
    it "releases the lease when the adopted task is cancelled after acquire, registering nothing" do
      backend = RecordingIsolation.new(leased_env)
      supervised(described_class.new(isolation: backend)) do |supervisor, task|
        acquired = Async::Queue.new
        adopter = task.async do
          supervisor.adopt(role: "cancelled") do |_worker_env|
            acquired.enqueue(:go)    # the lease is provably acquired; we are now IN launch
            Async::Queue.new.dequeue # park forever -- only cancellation ends this
          end
        rescue described_class::LaunchStopped
          # the adopted task was cancelled mid-launch, so adopt has no actor to
          # answer and says why; this task exits cleanly so adopter.wait does not re-raise.
        end
        acquired.dequeue             # provably past the acquire, inside the launch
        supervisor.stop              # cancels the in-flight adopted task mid-launch
        adopter.wait

        expect(backend.acquired.size).to eq(1)
        expect(backend.released.size).to eq(1) # reclaimed on cancellation, not stranded
        expect(supervisor.to_a).to be_empty # nothing registered
      end
    end

    describe "the sandbox unit of an adopted lease" do
      def adopt_into(supervisor, seen)
        supervisor.adopt(role: "issue_orchestrator") do |worker_env|
          seen << worker_env
          actor_tool(text_response("ok")).launch_actor("go", worker_env:)
        end
      end

      it "names a started unit in the env the adopted actor is handed, and keeps it past the adoption" do
        seen = []
        supervised(described_class.new(isolation: checkout, units:)) do |supervisor, _task|
          adopt_into(supervisor, seen).settle

          expect(unit_log).to eq([[:start, "unit-1"]])
          expect(seen.first.env.fetch(key)).to eq("unit-1")
          expect(units.for(seen.first.env).id).to eq("unit-1")
          supervisor.stop
        end
      end

      it "stops the unit when the row's lease is released, and the unit is then gone" do
        seen = []
        supervised(described_class.new(isolation: checkout, units:)) do |supervisor, _task|
          adopt_into(supervisor, seen).settle
          supervisor.first.release

          expect(unit_log).to eq([[:start, "unit-1"], [:stop, "unit-1"]])
          expect { units.for(seen.first.env) }.to raise_error(Lain::Error, /unit-1 of this call has stopped/)
          supervisor.stop
        end
      end

      it "stops the unit when the supervisor stops" do
        supervised(described_class.new(isolation: checkout, units:)) do |supervisor, _task|
          adopt_into(supervisor, []).settle
          supervisor.stop
        end

        expect(unit_log).to eq([[:start, "unit-1"], [:stop, "unit-1"]])
      end

      it "stops the unit once, however many times its lease is released" do
        supervised(described_class.new(isolation: checkout, units:)) do |supervisor, _task|
          adopt_into(supervisor, []).settle
          supervisor.first.release
          supervisor.stop
        end

        expect(unit_log.count { _1.first == :stop }).to eq(1)
      end

      it "stops the unit when the launch fails, leaving nothing running" do
        supervised(described_class.new(isolation: checkout, units:)) do |supervisor, _task|
          expect { supervisor.adopt(role: "doomed") { raise Lain::Error, "launch blew up" } }
            .to raise_error(Lain::Error, /blew up/)

          expect(unit_log).to eq([[:start, "unit-1"], [:stop, "unit-1"]])
          supervisor.stop
        end
      end

      it "stops the unit when the actor is refused for standing outside its lease" do
        supervised(described_class.new(isolation: checkout, units:)) do |supervisor, _task|
          expect do
            supervisor.adopt(role: "astray") do
              actor_tool(text_response("ok")).launch_actor("go", worker_env: Lain::WorkerEnv.default)
            end
          end.to raise_error(Lain::Error, /stands in/)

          expect(unit_log).to eq([[:start, "unit-1"], [:stop, "unit-1"]])
          expect(supervisor.to_a).to be_empty
          supervisor.stop
        end
      end

      it "stops the unit when the adopted task is cancelled mid-launch" do
        supervised(described_class.new(isolation: checkout, units:)) do |supervisor, task|
          entered = Async::Queue.new
          adopter = task.async do
            supervisor.adopt(role: "cancelled") do |_worker_env|
              entered.enqueue(:go)
              Async::Queue.new.dequeue
            end
          rescue described_class::LaunchStopped
            nil
          end
          entered.dequeue
          supervisor.stop
          adopter.wait

          expect(unit_log).to eq([[:start, "unit-1"], [:stop, "unit-1"]])
        end
      end

      it "leaves nothing running when the unit itself fails to start" do
        supervised(described_class.new(isolation: checkout, units:)) do |supervisor, _task|
          allow(chat).to receive(:for_lease).and_wrap_original do |original, lease|
            original.call(lease).tap { |unit| allow(unit).to receive(:start).and_raise(Lain::Error, "no bwrap") }
          end

          expect { adopt_into(supervisor, []) }.to raise_error(Lain::Error, /no bwrap/)
          expect(unit_log).to eq([[:stop, "unit-1"]])
          expect(supervisor.to_a).to be_empty
          supervisor.stop
        end
      end

      it "adds no name and starts no unit with the default units" do
        seen = []
        supervised(described_class.new(isolation: checkout)) do |supervisor, _task|
          adopt_into(supervisor, seen).settle
          supervisor.stop
        end

        expect([seen.first.env.key?(key), unit_log]).to eq([false, []])
      end
    end

    describe "a launch still in flight" do
      # Parks inside the launch until cancelled, the shape of a red step's
      # test engineer still taking turns.
      def launching(supervisor, task, entered, turns = [])
        task.async do
          supervisor.adopt(role: "issue_orchestrator", worker_id: "issue.demo.a.1") do |_worker_env|
            entered.enqueue(:go)
            loop do
              turns << :child_turn
              sleep 0.01
            end
          end
        rescue described_class::LaunchStopped => e
          e
        end
      end

      it "is listed as running under its role and worker id, where /stop, /undo and /keep look" do
        supervised(described_class.new(isolation: RecordingIsolation.new(leased_env))) do |supervisor, task|
          entered = Async::Queue.new
          adopter = launching(supervisor, task, entered)
          entered.dequeue

          expect(supervisor.live.map { |row| [row.role, row.worker_id] })
            .to eq([%w[issue_orchestrator issue.demo.a.1]])
          expect(supervisor.select { |row| row.state == :running }.map(&:role)).to eq(["issue_orchestrator"])
          supervisor.live.each { |row| row.actor.stop }
          adopter.wait
        end
      end

      it "is ended by a stop through its row: no further turn, its lease released, its row gone" do
        backend = RecordingIsolation.new(leased_env)
        turns = []
        refused = nil
        supervised(described_class.new(isolation: backend)) do |supervisor, task|
          entered = Async::Queue.new
          adopter = launching(supervisor, task, entered, turns)
          entered.dequeue

          supervisor.live.each { |row| row.actor.stop }
          taken = turns.size
          sleep 0.05
          refused = adopter.wait

          expect(turns.size).to eq(taken)
          expect(backend.released).to eq(["issue.demo.a.1"])
          expect(supervisor.to_a).to be_empty
        end
        expect(refused).to be_a(described_class::LaunchStopped)
        expect(refused.message).to include("issue_orchestrator")
      end

      it "is replaced by the actor its launch returns" do
        supervised do |supervisor|
          actor = supervisor.adopt(role: "worker") do
            actor_tool(text_response("ok")).launch_actor("go", worker_env: Lain::WorkerEnv.default)
          end
          actor.settle

          expect(supervisor.map(&:actor)).to eq([actor])
        end
      end

      # A worktree acquire runs git for a while; a stop that lands in it must
      # still keep the launch from ever running.
      it "is listed while its lease is acquired, and a stop then runs no launch and releases the lease" do
        backend = Class.new(RecordingIsolation) do
          attr_reader :acquiring

          def acquire(worker_id)
            @acquiring = true
            sleep 0.1
            super
          end
        end.new(leased_env)
        turns = []
        refused = nil
        supervised(described_class.new(isolation: backend)) do |supervisor, task|
          adopter = launching(supervisor, task, Async::Queue.new, turns)
          sleep 0.005 until backend.acquiring

          expect(supervisor.live.map(&:worker_id)).to eq(["issue.demo.a.1"])
          supervisor.live.each { |row| row.actor.stop }
          refused = adopter.wait

          expect(supervisor.to_a).to be_empty
        end
        expect(turns).to be_empty
        expect(backend.released).to eq(["issue.demo.a.1"])
        expect(refused).to be_a(described_class::LaunchStopped)
      end
    end

    # The default backend is the shared-process Null: release is a no-op, so one
    # worker's exit never tears down state a still-running sibling shares.
    it "defaults to the Null backend -- the child runs under the process WorkerEnv, release is a no-op" do
      seen = []
      supervised do |supervisor| # no isolation wired
        tool = probing_actor_tool(seen)

        supervisor.adopt(role: "worker") { |worker_env| tool.launch_actor("go", worker_env:) }.settle

        expect(seen.first.cwd).to eq(Dir.pwd) # WorkerEnv.default, exactly as before the seam
        expect { supervisor.stop }.not_to raise_error
      end
    end
  end

  # ---- Scenario: a crashed worker's checkout is reaped, its commits are not --
  #
  # {Supervisor::Restart} replays a dead worker under a NEW worker_id, so nothing
  # ever reclaims the dead one's lease and a multi-day epic run accumulates one
  # orphan worktree per crash. Reclaiming it with a bare `lease.release` would be
  # worse: {Isolation::Worktree} reclaims a --detach'ed checkout with --force, so
  # the instant it is released an unanchored commit is unreachable -- and a
  # crashed worker is exactly the one holding commits nothing else has. The reap
  # therefore runs through {Isolation::WorkerHandoff#surrender}: anchor under
  # refs/lain/worker/, then release, spawning no resolver.

  describe "tracking a one-shot task" do
    def parked(task, journal = [])
      task.async(transient: true) do
        Async::Notification.new.wait
      ensure
        journal << :completed
      end
    end

    it "lists the task as live under its role, and stops it through the row" do
      supervised do |supervisor, task|
        journal = []

        supervisor.track(parked(task, journal), role: "diff_docent")

        expect(supervisor.live.map(&:role)).to eq(["diff_docent"])
        supervisor.live.each { |row| row.actor.stop }
        expect(journal).to eq([:completed])
        expect(supervisor.live).to be_empty
      end
    end

    # The row leaves from a task of its own, so how many reactor turns that takes is not the test's to count.
    def rows_gone(task, supervisor)
      task.with_timeout(5) { task.yield until supervisor.to_a.empty? }
    end

    it "drops the row from live once the task ends by itself" do
      supervised do |supervisor, task|
        finished = task.async(transient: true) { :done }

        supervisor.track(finished, role: "diff_docent")
        finished.wait
        rows_gone(task, supervisor)

        expect(supervisor.to_a).to be_empty
      end
    end

    it "drops the row when the task is stopped, and when it fails" do
      supervised do |supervisor, task|
        stopped = parked(task)
        failed = task.async(transient: true) { raise Lain::Error, "boom" }
        supervisor.track(stopped, role: "diff_docent")
        supervisor.track(failed, role: "diff_docent")

        stopped.stop
        rows_gone(task, supervisor)

        expect(supervisor.to_a).to be_empty
      end
    end

    it "drops the row of a failing task that yields before it raises" do
      supervised do |supervisor, task|
        failed = task.async(transient: true) do |child|
          2.times { child.yield }
          raise Lain::Error, "boom"
        end
        supervisor.track(failed, role: "diff_docent")

        rows_gone(task, supervisor)

        expect(supervisor.to_a).to be_empty
      end
    end

    it "refuses to track before #run, as adoption does" do
      Sync do |task|
        expect { described_class.new.track(parked(task), role: "diff_docent") }
          .to raise_error(described_class::NotRunning)
      end
    end

    it "stops a running one-shot at #stop, so its ensure runs before stop returns" do
      supervised do |supervisor, task|
        journal = []
        supervisor.track(parked(task, journal), role: "diff_docent")

        supervisor.stop

        expect(journal).to eq([:completed])
      end
    end

    it "does not wait on a one-shot when draining" do
      supervised do |supervisor, task|
        supervisor.track(parked(task), role: "diff_docent")

        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        drains = supervisor.drain(within: 20).each(&:settle)
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

        expect(elapsed).to be < 5
        expect(drains.map(&:class)).to eq([Lain::Supervisor::Drain])
      end
    end

    it "answers the task, so a caller may chain" do
      supervised do |supervisor, task|
        one_shot = parked(task)

        expect(supervisor.track(one_shot, role: "diff_docent")).to be(one_shot)
      end
    end

    it "is answered by the Null supervisor without tracking anything" do
      Sync do |task|
        one_shot = parked(task)

        expect(described_class::Null.track(one_shot, role: "diff_docent")).to be(one_shot)
        expect(described_class::Null.live).to be_empty
      ensure
        one_shot.stop
      end
    end
  end

  describe "reaping a crashed worker" do
    # ONE log for both collaborators, because what this scenario is about is
    # ORDER: the surrender lands before the release under it, and both land
    # before the replacement's acquire.
    before do
      stub_const("LoggingIsolation", Class.new do
        def initialize(env, log)
          @env = env
          @log = log
        end

        def acquire(worker_id)
          @log << [:acquire, worker_id]
          log = @log
          Lain::Isolation::Lease.new(worker_env: @env, on_release: -> { log << [:release, worker_id] })
        end
      end)

      # The WorkerHandoff duck, recording. It keeps the real object's own
      # exactly-once guard -- Report.nothing over an already-released lease --
      # so a spec sees exactly the surrenders the real collaborator would
      # perform, and never a phantom repeat of one already given up.
      stub_const("RecordingHandoff", Class.new do
        def initialize(log)
          @log = log
        end

        def surrender(lease, worker_id:)
          return Lain::Isolation::WorkerHandoff::Report.nothing if lease.nil? || lease.released?

          @log << [:surrender, worker_id]
          lease.release
          Lain::Isolation::WorkerHandoff::Report.nothing
        end
      end)

      # An actor duck that answers ONLY #stop -- all {Supervisor#stop} ever owed
      # of a registration's actor before the reap started asking #failed? about
      # every row on the way out. {CLI::Wiring}'s own spec stand-in is exactly
      # this shape, which is how the widened duck stayed invisible.
      stub_const("StopOnlyWorker", Class.new do
        def initialize(log)
          @log = log
        end

        def stop
          @log << %i[farewell minimal]
          self
        end
      end)

      # A handoff outside its own documented contract: {Isolation::WorkerHandoff}
      # answers a Report on every StandardError path, and this one raises
      # instead. It is the injected-collaborator case the totality note names.
      stub_const("ExplodingHandoff", Class.new do
        def surrender(_lease, worker_id:)
          raise Lain::Error, "handoff exploded for #{worker_id}"
        end
      end)

      # A handoff that SUSPENDS before it does anything, as the real one does at
      # its first git call (a sibling fiber ticks during a shell-out, measured),
      # so the concurrent-reap race is closed by the Supervisor's claim and by
      # nothing in the handoff. The sleep is NOT zero and that is
      # measured: a zero-duration timer is already due when the adopting task
      # parks on its `.wait`, so the reactor resumes this reap to completion
      # before the second adoption ever starts -- and the overlap under test
      # never happens.
      stub_const("SuspendingHandoff", Class.new do
        def initialize(log)
          @log = log
        end

        def surrender(lease, worker_id:)
          return Lain::Isolation::WorkerHandoff::Report.nothing if lease.nil? || lease.released?

          Async::Task.current.sleep(0.02)
          @log << worker_id
          lease.release
          Lain::Isolation::WorkerHandoff::Report.nothing
        end
      end)
    end

    # A handback that CONFLICTS and then refuses to unwind, so the parent stays
    # mid-merge. Driven through the REAL {Isolation::WorkerHandoff} -- whose
    # initializer stays open for a substituted handback -- so the STRANDED
    # Report under test is one the collaborator actually produces, not one the
    # spec invented.
    let(:stranding_handoff) do
      handback = Class.new do
        def call(_lease, worker_id:, **) = mid_merge(:conflicted, worker_id)

        def abandon(ref, worker_id: ref) = mid_merge(:failed, worker_id)

        private

        def mid_merge(kind, worker_id)
          Lain::Isolation::Worktree::Handback::Outcome.new(
            kind:, worker_key: worker_id, ref: "refs/lain/worker/#{worker_id}",
            paths: ["notes.md"], parent_state: :merging
          )
        end
      end.new
      Lain::Isolation::WorkerHandoff.new(handback:, repo_root: Dir.pwd)
    end

    let(:shared_env) { Lain::WorkerEnv.new(cwd: "/leased/checkout", env: {}) }

    # An adopted worker whose actor dies AFTER the adoption returned: it parks
    # mid-turn and the :raise release fails the in-flight call, leaving it
    # dead-but-not-stopped -- the registry's :failed.
    #
    # A born-dead actor (a Mock with zero responses) will NOT do here, and that
    # is measured: its fiber starts eagerly and fails before the registration
    # lands, so it is already :failed inside its own adoption -- and a reap that
    # ran one line too LATE, after the acquire it is supposed to precede, still
    # produced the right log. This fixture is what tells the two apart.
    #
    # @return [WorkerEnv] the leased environment the crashed worker held
    def crash(supervisor, role: "worker")
      entered = Async::Queue.new
      release = Async::Queue.new
      env, doomed = parked(supervisor, role, entered:, release:)
      entered.dequeue         # provably mid-turn: the adoption is long over
      release.enqueue(:raise) # ... and NOW it dies
      expect { doomed.settle }.to raise_error(Lain::Error, /injected/)
      env
    end

    # @return [Array(WorkerEnv, Tools::Subagent::Actor)] the leased environment
    #   and the actor parked in its first turn
    def parked(supervisor, role, entered:, release:)
      env = nil
      actor = supervisor.adopt(role:) do |worker_env|
        env = worker_env
        parking_tool(entered:, release:).launch_actor("go", worker_env:)
      end
      [env, actor]
    end

    # @return [WorkerEnv] the leased environment the settled worker runs under
    def healthy(supervisor, role: "worker")
      env = nil
      supervisor.adopt(role:) do |worker_env|
        env = worker_env
        actor_tool(text_response("ok")).launch_actor("go", worker_env:)
      end.settle
      env
    end

    it "stops a crashed adopted worker's unit when it is reaped, and gives its replacement a fresh unit" do
      supervised(described_class.new(isolation: checkout, handoff: RecordingHandoff.new([]),
                                     units:)) do |supervisor, _task|
        dead = crash(supervisor).env.fetch(key)
        fresh = healthy(supervisor).env.fetch(key)

        expect([dead, fresh]).to eq(%w[unit-1 unit-2])
        expect(unit_log).to eq([[:start, "unit-1"], [:stop, "unit-1"], [:start, "unit-2"]])
        supervisor.stop
      end
      expect(unit_log.last).to eq([:stop, "unit-2"])
    end

    it "surrenders the dead worker's lease before the replacement acquires -- ref first, then release" do
      log = []
      supervised(described_class.new(isolation: LoggingIsolation.new(shared_env, log),
                                     handoff: RecordingHandoff.new(log))) do |supervisor, _task|
        crash(supervisor)
        healthy(supervisor)

        expect(log).to eq([[:acquire, "worker-1"], [:surrender, "worker-1"],
                           [:release, "worker-1"], [:acquire, "worker-2"]])
        # The dead row stays in the registry: it is the honest history of the
        # first life (Restart's own "Identity" note), reaped but not erased.
        expect(supervisor.map(&:state)).to eq(%i[failed running])
        supervisor.stop
      end
    end

    # The panel's first probe: the reap is not a first-crash special case.
    it "surrenders a SECOND crash too, and re-surrenders no lease it already gave up" do
      log = []
      supervised(described_class.new(isolation: LoggingIsolation.new(shared_env, log),
                                     handoff: RecordingHandoff.new(log))) do |supervisor, _task|
        crash(supervisor)
        crash(supervisor)
        healthy(supervisor)

        expect(log).to eq([[:acquire, "worker-1"], [:surrender, "worker-1"], [:release, "worker-1"],
                           [:acquire, "worker-2"], [:surrender, "worker-2"], [:release, "worker-2"],
                           [:acquire, "worker-3"]])
        supervisor.stop
      end
    end

    it "leaves a LIVE worker's lease alone -- only the crashed row is reaped" do
      log = []
      supervised(described_class.new(isolation: LoggingIsolation.new(shared_env, log),
                                     handoff: RecordingHandoff.new(log))) do |supervisor, _task|
        healthy(supervisor, role: "alive")
        crash(supervisor, role: "doomed")
        healthy(supervisor, role: "replacement")

        expect(log.select { |entry| entry.first == :surrender }).to eq([[:surrender, "doomed-2"]])
        supervisor.stop
      end
      expect(log.last(2)).to eq([[:release, "alive-1"], [:release, "replacement-3"]])
    end

    # The default is RETAINING, not the release-only WorkerHandoff::Null: with
    # no handoff wired there is nothing that can anchor, and a bare release of a
    # crashed worker's checkout is the one thing this card exists to prevent. An
    # idle worktree until #stop is the cost; the worker's commits are not.
    it "retains a crashed worker's lease when no handoff is wired -- #stop is what reclaims it" do
      log = []
      supervised(described_class.new(isolation: LoggingIsolation.new(shared_env, log))) do |supervisor, _task|
        crash(supervisor)
        healthy(supervisor)

        expect(log).to eq([[:acquire, "worker-1"], [:acquire, "worker-2"]])
        supervisor.stop
      end
      expect(log.last(2)).to eq([[:release, "worker-1"], [:release, "worker-2"]])
    end

    # ---- #stop is the OTHER place that holds the handoff --------------------
    #
    # The reap on the adoption path only fires when a LATER adoption happens. A
    # supervised fleet shutting down is the likeliest path a crashed worker's
    # lease is ever given up on, and there #stop held @handoff and bare-released
    # anyway -- destroying the force-removed checkout that was the only copy of
    # the worker's commits. The card's headline guarantee, on the likelier path.

    it "surrenders a crashed row at #stop, and bare-releases only the live ones" do
      log = []
      supervised(described_class.new(isolation: LoggingIsolation.new(shared_env, log),
                                     handoff: RecordingHandoff.new(log))) do |supervisor, _task|
        healthy(supervisor, role: "alive")
        crash(supervisor, role: "doomed")

        supervisor.stop
      end
      expect(log).to eq([[:acquire, "alive-1"], [:acquire, "doomed-2"],
                         [:release, "alive-1"], [:surrender, "doomed-2"], [:release, "doomed-2"]])
    end

    # #stop is what makes an actor `stopped?`, and a stopped row no longer reads
    # :failed -- so the crashed/live question must be asked BEFORE the farewell.
    # Asking after it makes every reap at teardown silently vanish, which is the
    # bug above wearing a different hat.
    it "reads the crashed row's state BEFORE the farewell that would hide it" do
      log = []
      supervised(described_class.new(isolation: LoggingIsolation.new(shared_env, log),
                                     handoff: RecordingHandoff.new(log))) do |supervisor, _task|
        crashed = crash(supervisor)
        expect(crashed).to eq(shared_env)

        supervisor.stop

        expect(supervisor.map(&:state)).to eq([:stopped]) # the farewell landed too
      end
      expect(log).to eq([[:acquire, "worker-1"], [:surrender, "worker-1"], [:release, "worker-1"]])
    end

    # A lease the handoff DECLINED to take (the Retain default) is still given
    # up at teardown: retaining it is a running-fleet posture, and #stop's job is
    # that nothing lain provisioned is left standing.
    it "still releases a retained crashed lease at #stop when no handoff is wired" do
      log = []
      supervised(described_class.new(isolation: LoggingIsolation.new(shared_env, log))) do |supervisor, _task|
        crash(supervisor)

        supervisor.stop
      end
      expect(log).to eq([[:acquire, "worker-1"], [:release, "worker-1"]])
    end

    # The reap's DECISION widens the duck #stop demands of an actor: `failed?`
    # asks `stopped?` and `dead?`, which a stand-in owing only `#stop` cannot
    # answer. That raise climbs out of #stop's `each` -- and #stop is what every
    # reactor-owning caller runs from its own `ensure`, where a raise during
    # teardown leaves the root task never completing and the process HANGS in
    # epoll instead of failing. So the decision belongs inside the same
    # tolerance the surrender has.
    #
    # BOUNDED deliberately: a regression here must report, not stall, and an
    # unbounded example would reproduce the hang in the suite rather than name
    # it. The window is the assertion.
    it "tears down a row whose actor cannot answer the reap predicates, without wedging #stop" do
      journal = []
      log = []
      supervised(described_class.new(journal:, isolation: LoggingIsolation.new(shared_env, log),
                                     handoff: RecordingHandoff.new(log))) do |supervisor, task|
        supervisor.adopt(role: "minimal") { StopOnlyWorker.new(log) }

        bounded(task) { supervisor.stop }
      end
      expect(log).to eq([[:acquire, "minimal-1"], %i[farewell minimal], [:release, "minimal-1"]])
      # "I cannot tell whether this row crashed" is not "it crashed": a healthy
      # worker must not be surrendered, and must not be recorded as a failed reap.
      expect(journal.grep(described_class::WorkerReaped)).to be_empty
    end

    # Anything that escapes a `Sync` block -- a raise, or a failed expectation --
    # leaves the supervisor's parked reactor task parked, because a #stop that
    # raised never reached its own `@task.stop`. Sync's teardown then waits on
    # that child forever, in epoll, with nothing runnable, and the example HANGS
    # instead of failing. That shape is what let this class of bug through twice:
    # a truncated run reports the examples that SURVIVED as a pass. Both halves
    # are the bound -- the window catches a stall inside the block, and
    # cancelling the leftover children catches the one after it.
    def bounded(task, &block)
      task.with_timeout(2, &block)
    ensure
      task.children&.each(&:stop)
    end

    # ---- the Report the reap gets back --------------------------------------

    # WorkerHandoff::STRANDED is the one state whose remedy is a person running
    # `git merge --abort`: a parent left mid-merge DECLINES every later handback,
    # forever, with `<<<<<<<` markers standing in a real working tree. The Report
    # is the only place it is ever named, so discarding the Report makes it
    # discoverable only when the next handback mysteriously declines.
    it "journals the reap's Report, carrying a STRANDED parent onto the record", :seam do
      journal = []
      supervised(described_class.new(journal:, isolation: LoggingIsolation.new(shared_env, []),
                                     handoff: stranding_handoff)) do |supervisor, _task|
        crash(supervisor)
        healthy(supervisor)
        supervisor.stop
      end
      reaped = journal.grep(described_class::WorkerReaped)
      expect(reaped.map(&:worker_key)).to eq(["worker-1"])
      expect(reaped.first).to have_attributes(role: "worker", kind: :failed, stranded: true,
                                              ref: "refs/lain/worker/worker-1")
      expect(reaped.first.summary).to include("git merge --abort")
      expect(reaped.first.to_journal["type"]).to eq("worker_reaped")
    end

    # The reap runs over every failed row at every adoption, and an
    # already-surrendered lease answers :nothing_to_do -- journaling that would
    # put one noise line per adoption into the experiment record.
    it "journals nothing for a reap with nothing to report" do
      journal = []
      supervised(described_class.new(journal:, isolation: LoggingIsolation.new(shared_env, []),
                                     handoff: RecordingHandoff.new([]))) do |supervisor, _task|
        crash(supervisor)
        healthy(supervisor)
        healthy(supervisor)
        supervisor.stop
      end
      expect(journal.grep(described_class::WorkerReaped)).to be_empty
    end

    # ---- a handoff outside its own contract ---------------------------------
    #
    # {Isolation::WorkerHandoff#surrender} promises a Report on every
    # StandardError path, but `handoff` is INJECTED and the doc never demanded
    # totality. A reap's failure belongs to the reap: it must not refuse an
    # unrelated adoption, and it must not wedge the fleet's teardown.

    it "survives a handoff that RAISES: the replacement is adopted and the raise is journalled" do
      journal = []
      log = []
      supervised(described_class.new(journal:, isolation: LoggingIsolation.new(shared_env, log),
                                     handoff: ExplodingHandoff.new)) do |supervisor, task|
        crash(supervisor)

        # Bounded: an intolerant reap does not fail this example, it HANGS it --
        # the raise escapes the Sync and strands the parked reactor task.
        bounded(task) do
          expect { healthy(supervisor) }.not_to raise_error
          expect { supervisor.stop }.not_to raise_error
        end
      end
      expect(journal.grep(described_class::WorkerReaped).map(&:summary))
        .to eq(["Lain::Error: handoff exploded for worker-1"])
      # The surrender failed, so the lease was never given up -- #stop's own
      # release is what keeps a broken handoff from leaking the checkout too.
      expect(log).to include([:release, "worker-1"])
    end

    # ONE journalled failure, not one per adoption: the reap is claimed, and a
    # claim is not handed back on failure. One attempt then say it is
    # {Isolation::WorkerHandoff}'s own posture on a refusal it cannot retry.
    it "attempts a raising handoff exactly once, however many adoptions follow" do
      journal = []
      supervised(described_class.new(journal:, isolation: LoggingIsolation.new(shared_env, []),
                                     handoff: ExplodingHandoff.new)) do |supervisor, task|
        crash(supervisor)
        bounded(task) do
          healthy(supervisor)
          healthy(supervisor)
          supervisor.stop
        end
      end
      expect(journal.grep(described_class::WorkerReaped).size).to eq(1)
    end

    # ---- the concurrent-reap race -------------------------------------------

    # Two adoptions in flight over one crashed row. The real WorkerHandoff's own
    # exactly-once guard (Report.nothing over an already-released lease) is
    # check-then-act and does not hold alone: a shell-out suspends its fiber, so a
    # sibling adoption can run between the check and the release. The Supervisor
    # takes its claim synchronously, which is what makes the reap happen once.
    it "reaps a crashed row exactly once across two concurrent adoptions" do
      surrenders = []
      supervised(described_class.new(isolation: LoggingIsolation.new(shared_env, []),
                                     handoff: SuspendingHandoff.new(surrenders))) do |supervisor, task|
        crash(supervisor)

        [task.async { healthy(supervisor, role: "a") },
         task.async { healthy(supervisor, role: "b") }].each(&:wait)
        supervisor.stop
      end
      expect(surrenders).to eq(["worker-1"])
    end

    # The card's own scenario, driven through the object it names: a Restart
    # replays the dead worker under a new worker_id, and reaches the reap
    # because it adopts through {Supervisor#adopt} like every other adoption.
    it "reaps the worker a Restart replaces, and the replacement holds the fresh lease" do
      log = []
      record = killed_session_record
      supervised(described_class.new(isolation: LoggingIsolation.new(shared_env, log),
                                     handoff: RecordingHandoff.new(log))) do |supervisor, _task|
        crash(supervisor, role: "researcher")
        restart(record, supervisor:)

        expect(log).to eq([[:acquire, "researcher-1"], [:surrender, "researcher-1"],
                           [:release, "researcher-1"], [:acquire, "researcher-2"]])
        expect(supervisor.map(&:role)).to eq(%w[researcher researcher])
        supervisor.stop
      end
    end

    # A minimal open session record: a Scribe writes its header at construction
    # and catch_up appends the committed turn, which is everything the Loader's
    # verified re-commit needs. No tools and no snapshot, so the restart
    # restores no workspace -- what is under test here is the ADOPTION.
    def killed_session_record
      io = StringIO.new
      scribe = CoreGraph.scribe(journal: Lain::Journal.new(io:), context: restart_context,
                                toolset: CoreGraph.toolset([]))
      agent = restart_agent([text_response("worked")], CoreGraph.timeline(store:))
      agent.ask("do the thing")
      scribe.catch_up(agent.timeline)
      io.string.each_line
    end

    def restart_context = CoreGraph.context(model: "actor", max_tokens: 128)

    def restart_agent(responses, timeline)
      CoreGraph.agent(provider: CoreGraph.provider(*responses), toolset: CoreGraph.toolset([]),
                      context: restart_context, timeline:)
    end

    def restart(record, supervisor:)
      Lain::Supervisor::Restart.new(entries: record, supervisor:, journal: CoreGraph.journal)
                               .call(role: "researcher") { |recording| restart_agent([], recording.timeline) }
    end

    # The AC's observable claims, against the real backend and the real
    # handback. Operates on a THROWAWAY repo it creates itself (git init in a
    # mktmpdir), never the lain repo it runs in -- worktree_spec.rb's posture,
    # and the reason this stays in the default suite: git is always present.
    describe "against a real worktree backend", :seam do
      around do |example|
        Dir.mktmpdir("lain-repo") do |repo|
          Dir.mktmpdir("lain-worktrees") do |worktrees|
            @repo_root = File.realpath(repo)
            @worktrees = File.realpath(worktrees)
            init_repo(@repo_root)
            example.run
          end
        end
      end

      let(:handback_journal) { [] }
      let(:backend) do
        Lain::Isolation::Worktree.new(repo_root: @repo_root, root: @worktrees,
                                      base: Lain::Isolation::WorkingBranch.checked_out(repo_root: @repo_root))
      end
      let(:handoff) do
        Lain::Isolation::WorkerHandoff.over(repo_root: @repo_root, base: Lain::Isolation::WorkingBranch::NONE,
                                            journal: handback_journal)
      end

      def run_git(dir, *args) = SeedRepo.git(dir, *args).stdout

      # Copied, not rebuilt: five git subprocesses per example for a directory that
      # is identical every time (see {SeedRepo}). A method, not a constant --
      # a constant inside a top-level `RSpec.describe do ... end` lands on Object,
      # where a second spec file spelling the same name silently clobbers it.
      def init_repo(dir) = FileUtils.cp_r("#{SeedRepo.at(seed_files)}/.", dir)

      def seed_files = { "seed.txt" => "seed\n" }

      def commit_work(dir)
        File.write(File.join(dir, "worker.txt"), "the crashed worker's only copy\n")
        run_git(dir, "add", "-A")
        run_git(dir, "commit", "-q", "-m", "worker work")
        run_git(dir, "rev-parse", "HEAD").strip
      end

      def anchored_commits = run_git(@repo_root, "for-each-ref", "--format=%(objectname)", "refs/lain/worker/").split

      def worktree_paths = run_git(@repo_root, "worktree", "list").lines

      it "reaps the dead worker's checkout, keeps its commit on refs/lain/worker/, " \
         "and gives the replacement a fresh lease" do
        supervised(described_class.new(isolation: backend, handoff:)) do |supervisor, _task|
          crashed = crash(supervisor)
          commit = commit_work(crashed.cwd)

          replacement = healthy(supervisor)

          expect(Dir.exist?(crashed.cwd)).to be(false)   # the orphan worktree is gone
          expect(anchored_commits).to include(commit)    # and the work it held is not
          expect(replacement.cwd).not_to eq(crashed.cwd)
          expect(Dir.exist?(replacement.cwd)).to be(true)
          supervisor.stop
        end
      end

      # THE blocker probe, against real git: a crash, a commit, and a shutdown
      # with no later adoption to reap it. #stop force-removes a --detach'ed
      # checkout, so a bare release here is the worker's commits gone -- and a
      # supervised fleet shutting down is the most likely path there is.
      it "surrenders a crashed worker at #stop, keeping its commits when no adoption follows" do
        commit = nil
        supervised(described_class.new(isolation: backend, handoff:)) do |supervisor, _task|
          crashed = crash(supervisor)
          commit = commit_work(crashed.cwd)

          supervisor.stop

          expect(Dir.exist?(crashed.cwd)).to be(false)  # the checkout is reclaimed
        end
        expect(anchored_commits).to include(commit)     # and the work it held is not lost
        # Anchored FIRST, then offered: the ref is what survives the release, and
        # a clean parent takes the merge on top of it.
        expect(handback_journal.map(&:outcome)).to eq([:merged])
      end

      it "leaves no lain-owned worktree standing after #stop" do
        supervised(described_class.new(isolation: backend, handoff:)) do |supervisor, _task|
          commit_work(crash(supervisor).cwd)
          healthy(supervisor)

          supervisor.stop
        end

        expect(worktree_paths.size).to eq(1) # the parent checkout, and nothing else
        expect(Dir.children(@worktrees)).to be_empty
      end

      # The panel's second probe: a crash with nothing to hand back must still
      # give the lease up cleanly. The parent already contains the worktree's
      # HEAD, so the handback is :nothing_to_do -- never a :failed outcome left
      # behind in the record for someone to chase.
      it "releases a crashed worker that committed NOTHING cleanly, anchoring no ref" do
        supervised(described_class.new(isolation: backend, handoff:)) do |supervisor, _task|
          crashed = crash(supervisor)

          healthy(supervisor)

          expect(Dir.exist?(crashed.cwd)).to be(false)
          expect(handback_journal.map(&:outcome)).to eq([:nothing_to_do])
          expect(anchored_commits).to be_empty
          supervisor.stop
        end
      end
    end
  end

  # ---- Retiring an actor whose work is done --------------------------------

  describe "retiring an actor" do
    # One log across the lease, the self-sync and the anchor, because what
    # retirement promises is an ORDER: the sync while the lease is live, the
    # anchor after it, the release last.
    before do
      stub_const("RetireIsolation", Class.new do
        def initialize(env, log)
          @env = env
          @log = log
        end

        def acquire(worker_id)
          @log << [:acquire, worker_id]
          log = @log
          Lain::Isolation::Lease.new(worker_env: @env, on_release: -> { log << [:release, worker_id] })
        end
      end)

      stub_const("RetireSync", Class.new do
        def initialize(log)
          @log = log
        end

        def call(lease, worker:, worker_id:)
          @log << [:sync, worker_id, worker.askable?, lease.released?]
          Lain::Isolation::SelfSync::Result.new(outcome: :current)
        end

        def editorless(worker_env) = worker_env.with(env: worker_env.env.merge(Lain::Isolation::SelfSync::EDITORLESS))
      end)

      # The anchor duck: what the worker's ref holds before any sync, and the
      # anchoring after it. `taken` stands in for a ref already holding work
      # this checkout does not contain.
      stub_const("RetireAnchor", Class.new do
        def initialize(log, taken: false)
          @log = log
          @taken = taken
        end

        def standing(_lease, worker_id:)
          refusal = Lain::Isolation::Worktree::Handback::Outcome.new(kind: :failed, worker_key: worker_id,
                                                                     detail: "the ref is taken")
          Lain::Isolation::Worktree::Handback::Retirement::Standing.new(head: "b" * 40, refusal: (refusal if @taken))
        end

        def anchor(lease, worker_id:, from:, **)
          @log << [:anchor, worker_id, lease.released?]
          Lain::Isolation::Worktree::Handback::Outcome.new(
            kind: :declined, worker_key: worker_id, ref: "refs/lain/worker/#{worker_id}", sha: "a" * 40,
            detail: "#{Lain::Isolation::Worktree::Handback::ANCHOR_ONLY} from #{from}"
          )
        end
      end)

      # Named for the one tool that lets a child run git, and doing nothing:
      # whether a worker may be asked to rebase turns on the name it holds.
      stub_const("RetireShell", Class.new(Lain::Tool) do
        def name = "bash"
        def description = "Stands in for a shell."
        def input_schema = { type: :object, properties: {} }
        def perform(_input, _invocation) = Lain::Tool::Result.ok("")
      end)
    end

    let(:shared_env) { Lain::WorkerEnv.new(cwd: "/leased/checkout", env: {}) }

    # A clock an actor waits on at a usage limit: each wait moves time to the moment asked for, at once.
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

    def quota
      response = Struct.new(:status, :body, :headers).new(429, "", { "retry-after" => "3600" })
      Lain::Provider::HTTP::QuotaError.new(response, "limit reached")
    end

    def worker(ordinal = 1) = Lain::Isolation::WorkerId.adopted(role: "issue", ordinal:).to_s

    def row_of(supervisor, actor) = supervisor.find { |row| row.actor.equal?(actor) }

    def retirement(log, journal: CoreGraph.journal, taken: false)
      Lain::Isolation::Worktree::Handback::Retirement.new(sync: RetireSync.new(log), journal:,
                                                          anchor: RetireAnchor.new(log, taken:))
    end

    def retiring_tool(*responses, tools: [EchoTool.new], journal: CoreGraph.journal)
      CoreGraph.subagent(provider: CoreGraph.provider(*responses), toolset: CoreGraph.toolset(tools),
                         parent: parent_timeline, journal:, mode: :actor, log:)
    end

    def adopted(supervisor, tool)
      supervisor.adopt(role: "issue") { |worker_env| tool.launch_actor("go", worker_env:) }
    end

    it "self-syncs a settled actor while its lease is live, anchors, releases, and returns the ref and SHA" do
      log = []
      supervised(described_class.new(isolation: RetireIsolation.new(shared_env, log),
                                     retirement: retirement(log))) do |supervisor, _task|
        actor = adopted(supervisor, retiring_tool(text_response("done"), tools: [RetireShell.new]))

        supervisor.retire(row_of(supervisor, actor))

        expect(log).to eq([[:acquire, worker], [:sync, worker, true, false], [:anchor, worker, false],
                           [:release, worker]])
        expect(actor).to be_stopped
        supervisor.stop
      end
    end

    it "offers the self-sync nobody to ask when the actor holds no shell" do
      log = []
      supervised(described_class.new(isolation: RetireIsolation.new(shared_env, log),
                                     retirement: retirement(log))) do |supervisor, _task|
        supervisor.retire(row_of(supervisor, adopted(supervisor, retiring_tool(text_response("done")))))
        supervisor.stop
      end

      expect(log).to include([:sync, worker, false, false])
    end

    # A failed actor cannot be asked anything, and its checkout is as its
    # last turn left it: anchored as it stands, with nothing spawned.
    it "surrenders an actor whose first turn raised: anchored with no self-sync, then released" do
      log = []
      supervised(described_class.new(isolation: RetireIsolation.new(shared_env, log),
                                     retirement: retirement(log))) do |supervisor, _task|
        actor = adopted(supervisor, retiring_tool)
        expect(actor).to be_dead

        supervisor.retire(row_of(supervisor, actor))

        expect(log).to eq([[:acquire, worker], [:anchor, worker, false], [:release, worker]])
        supervisor.stop
      end
    end

    it "retires an actor that waited out a usage limit as settled, with no cause" do
      limit = quota
      stub_const("RetireOnceLimitedProvider", Class.new(Lain::Provider::Mock) do
        define_method(:complete) do |request, **opts|
          limited = @limited
          @limited = true
          raise limit unless limited

          super(request, **opts)
        end
      end)
      tool = CoreGraph.subagent(provider: RetireOnceLimitedProvider.new(responses: [text_response("done")]),
                                toolset: CoreGraph.toolset([EchoTool.new]), parent: parent_timeline,
                                journal: CoreGraph.journal, mode: :actor, log:)
      steps = []
      row = nil
      supervised(described_class.new(isolation: RetireIsolation.new(shared_env, steps),
                                     retirement: retirement(steps))) do |supervisor, _task|
        actor = supervisor.adopt(role: "issue") { |worker_env| tool.launch_actor("go", worker_env:, sleeper: clock) }
        row = row_of(supervisor, actor.settle)
        supervisor.retire(row)
        supervisor.stop
      end

      expect(clock.waits).to eq([Time.utc(2026, 11, 21, 13)])
      expect(row.cause).to be_nil
      expect(steps.map(&:first)).to eq(%i[acquire sync anchor release])
    end

    it "words the retirement of an actor the limit outlasted as its row's cause" do
      limit = quota
      provider = Class.new(Lain::Provider::Mock) { define_method(:complete) { |*, **| raise limit } }.new(responses: [])
      tool = CoreGraph.subagent(provider:, toolset: CoreGraph.toolset([EchoTool.new]), parent: parent_timeline,
                                journal: CoreGraph.journal, mode: :actor, log:)
      row = report = nil
      supervised(described_class.new(isolation: RetireIsolation.new(shared_env, []),
                                     retirement: retirement([]))) do |supervisor, _task|
        actor = supervisor.adopt(role: "issue") { |worker_env| tool.launch_actor("go", worker_env:, sleeper: clock) }
        row = row_of(supervisor, actor)
        report = supervisor.retire(row)
        supervisor.stop
      end

      expect(row.cause).to eq("stopped by the provider's usage limit; resets at 2026-11-22T05:00:00Z")
      expect(report.detail).to include(row.cause)
    end

    # A user tool could raise Async::TimeoutError; it is the actor's failure,
    # and only a drain's own expiry may climb out of the retirement.
    it "words an actor's own Async::TimeoutError as its turn raising" do
      provider = Class.new(Lain::Provider::Mock) do
        define_method(:complete) { |*, **| raise Async::TimeoutError, "the actor's own" }
      end.new(responses: [])
      tool = CoreGraph.subagent(provider:, toolset: CoreGraph.toolset([EchoTool.new]), parent: parent_timeline,
                                journal: CoreGraph.journal, mode: :actor, log:)
      report = nil
      supervised(described_class.new(isolation: RetireIsolation.new(shared_env, []),
                                     retirement: retirement([]))) do |supervisor, _task|
        report = supervisor.retire(row_of(supervisor, adopted(supervisor, tool)))
        supervisor.stop
      end

      expect(report.detail).to include("the actor's turn raised Async::TimeoutError: the actor's own")
    end

    it "lets a drain's expiry climb out of a retirement still awaiting the turn, stopping the actor" do
      row = nil
      supervised(described_class.new(isolation: RetireIsolation.new(shared_env, []),
                                     retirement: retirement([]))) do |supervisor, task|
        entered = Async::Queue.new
        row = row_of(supervisor, adopted(supervisor, parking_tool(entered:, release: Async::Queue.new)))
        entered.dequeue

        expect { task.with_timeout(0.05, Lain::Supervisor::Drain::Expired) { supervisor.retire(row) } }
          .to raise_error(Lain::Supervisor::Drain::Expired)
        supervisor.stop
      end

      expect(row.state).to eq(:stopped)
    end

    it "has no cause for an actor that settled" do
      row = nil
      supervised(described_class.new(isolation: RetireIsolation.new(shared_env, []),
                                     retirement: retirement([]))) do |supervisor, _task|
        row = row_of(supervisor, adopted(supervisor, retiring_tool(text_response("done"))))
        supervisor.retire(row)
        supervisor.stop
      end

      expect(row.cause).to be_nil
    end

    it "records the anchor on one handback record, carrying what the self-sync did" do
      journal = Lain::Channel.new
      supervised(described_class.new(isolation: RetireIsolation.new(shared_env, []),
                                     retirement: retirement([], journal:))) do |supervisor, _task|
        supervisor.retire(row_of(supervisor, adopted(supervisor, retiring_tool(text_response("done")))))
        supervisor.stop
      end

      handbacks = journal.drain.grep(Lain::Telemetry::Handback)
      expect(handbacks.map { |record| [record.worker_key, record.outcome, record.ref, record.sync, record.sha] })
        .to eq([[worker, :declined, "refs/lain/worker/#{worker}", :current, nil]])
    end

    it "retires a row once: a second retire is refused by name, and #stop skips the row" do
      log = []
      supervised(described_class.new(isolation: RetireIsolation.new(shared_env, log),
                                     retirement: retirement(log))) do |supervisor, _task|
        row = row_of(supervisor, adopted(supervisor, retiring_tool(text_response("done"))))
        supervisor.retire(row)
        retired = log.dup

        expect { supervisor.retire(row) }.to raise_error(Lain::Error, /already retired/)
        supervisor.stop

        expect(log).to eq(retired)
        expect(supervisor.retired?(row)).to be(true)
        expect(row.state).to eq(:stopped)
        expect(supervisor.to_a).to eq([row])
      end
    end

    it "refuses a registration it never adopted" do
      supervised(described_class.new(retirement: retirement([]))) do |supervisor, task|
        stranger = described_class.new.run(task)
        row = row_of(stranger, adopted(stranger, retiring_tool(text_response("done"))))

        expect { supervisor.retire(row) }.to raise_error(ArgumentError, /never adopted/)
      ensure
        stranger&.stop
        supervisor&.stop
      end
    end

    it "retires a revived actor as one nobody may ask" do
      log = []
      supervised(described_class.new(isolation: RetireIsolation.new(shared_env, log),
                                     retirement: retirement(log))) do |supervisor, _task|
        revived = supervisor.adopt(role: "issue") do
          Lain::Supervisor::Restart::Revived.new(agent: nil, address: "blake3:revived")
        end

        supervisor.retire(row_of(supervisor, revived))

        expect(log).to include([:sync, worker, false, false])
        expect(revived).to be_stopped
        supervisor.stop
      end
    end

    # Every run's supervisor mints its first actor the same default id, so the
    # epic caller names the worker itself, and a name git could not put in a
    # ref is refused before anything is leased.
    it "keys an adopted actor on the worker id its caller names, and refuses one git could not put in a ref", :seam do
      log = []
      supervised(described_class.new(isolation: RetireIsolation.new(shared_env, log))) do |supervisor, _task|
        supervisor.adopt(role: "issue_orchestrator", worker_id: "issue.demo.a") do |worker_env|
          retiring_tool(text_response("done")).launch_actor("go", worker_env:)
        end

        expect { supervisor.adopt(role: "issue_orchestrator", worker_id: "issue demo..a") { raise "never launched" } }
          .to raise_error(Lain::Isolation::WorkerId::Refused, /cannot name a ref/)
        expect(log).to eq([[:acquire, "issue.demo.a"]])
        supervisor.stop
      end
    end

    # A ref holding work this checkout does not contain is some other run's
    # only anchor, so nothing -- not even the self-sync's own anchor-first
    # write -- may move it.
    it "refuses before any self-sync when the worker's ref already anchors work this checkout does not hold" do
      log = []
      supervised(described_class.new(isolation: RetireIsolation.new(shared_env, log),
                                     retirement: retirement(log,
                                                            taken: true))) do |supervisor, _task|
        actor = adopted(supervisor, retiring_tool(text_response("done"), tools: [RetireShell.new]))

        report = supervisor.retire(row_of(supervisor, actor))

        expect(log).to eq([[:acquire, worker], [:release, worker]])
        expect([report.kind, report.ref, report.sha]).to eq([:failed, nil, nil])
        supervisor.stop
      end
    end

    # A cancelled turn resolves the actor's settle without a failure, so a
    # stop read after it is what says the turn never finished.
    it "surrenders an actor stopped before its turn settled, and its report says so" do
      log = []
      entered = Async::Queue.new
      release = Async::Queue.new
      supervised(described_class.new(isolation: RetireIsolation.new(shared_env, log),
                                     retirement: retirement(log))) do |supervisor, task|
        actor = supervisor.adopt(role: "issue") do |worker_env|
          parking_tool(entered:, release:).launch_actor("go", worker_env:)
        end
        entered.dequeue
        retiring = task.async { supervisor.retire(row_of(supervisor, actor)) }
        actor.stop
        report = retiring.wait

        expect(log).to eq([[:acquire, worker], [:anchor, worker, false], [:release, worker]])
        expect(report.detail).to include("stopped before its turn settled")
        supervisor.stop
      end
    end

    it "refuses by name a row whose lease was already given up" do
      supervised(described_class.new(isolation: RetireIsolation.new(shared_env, []),
                                     retirement: retirement([]))) do |supervisor, _task|
        row = row_of(supervisor, adopted(supervisor, retiring_tool(text_response("done"))))
        row.release

        expect { supervisor.retire(row) }.to raise_error(Lain::Error, /released/)
        expect(supervisor.retired?(row)).to be(false)
        supervisor.stop
      end
    end

    # Landing reads the handback record, so a retirement whose record never
    # reached the journal says so on the report it hands back.
    it "says on its report when its handback record could not be journaled" do
      closed = Class.new { def <<(_record) = raise(IOError, "journal closed") }.new
      supervised(described_class.new(isolation: RetireIsolation.new(shared_env, []),
                                     retirement: retirement([],
                                                            journal: closed))) do |supervisor, _task|
        report = supervisor.retire(row_of(supervisor, adopted(supervisor, retiring_tool(text_response("done")))))

        expect(report.detail).to include("the handback record was not journaled: IOError: journal closed")
        supervisor.stop
      end
    end

    # The self-sync asks the actor to rebase through its own shell, so the
    # environment that shell runs in is the one retirement makes editorless:
    # a model has no terminal to show `git rebase --continue`'s editor in.
    it "hands an adopted actor the editorless environment its retirement will ask it in" do
      seen = []
      Sync do |task|
        wired = described_class.new(isolation: RetireIsolation.new(shared_env, []),
                                    retirement: retirement([])).run(task)
        bare = described_class.new(isolation: RetireIsolation.new(shared_env, [])).run(task)
        [wired, bare].each do |supervisor|
          supervisor.adopt(role: "issue") do |worker_env|
            seen << worker_env.env
            retiring_tool(text_response("done")).launch_actor("go", worker_env:)
          end
        end
        [wired, bare].each(&:stop)
      ensure
        [wired, bare].compact.each(&:stop)
      end

      expect(seen).to eq([Lain::Isolation::SelfSync::EDITORLESS, {}])
    end

    describe "against a real worktree backend", :seam do
      before do
        stub_const("RetireCommitTool", Class.new(Lain::Tool) do
          def name = "commit"
          def description = "Commits one file in the session's checkout."
          def input_schema = { type: :object, properties: {} }

          # Refuses anywhere but the fixture's own temp tree: an actor launched
          # without its lease's environment stands in the process's cwd, which
          # is the repository running this suite.
          def perform(_input, invocation)
            dir = session_of(invocation).worker_env.cwd
            raise Lain::Error, "refusing to commit in #{dir}" unless dir.start_with?("#{File.realpath(Dir.tmpdir)}/")

            File.write(File.join(dir, "actor.txt"), "the actor's work (#{object_id})\n")
            [%w[add -A], %w[commit -q -m actor-work]].each do |args|
              SeedRepo.git(dir, *args)
            end
            Lain::Tool::Result.ok("committed")
          end
        end)

        # Answers the first turn's commit, then fails the turn it returns to.
        stub_const("RetireFailingProvider", Class.new(Lain::Provider::Mock) do
          def complete(request, **)
            raise Lain::Error, "the provider failed after the commit" unless requests.empty?

            super
          end
        end)
      end

      around do |example|
        Dir.mktmpdir("lain-retire-repo") do |repo|
          Dir.mktmpdir("lain-retire-worktrees") do |worktrees|
            @repo_root = File.realpath(repo)
            @worktrees = File.realpath(worktrees)
            FileUtils.cp_r("#{SeedRepo.at({ "seed.txt" => "seed\n" })}/.", @repo_root)
            example.run
          end
        end
      end

      let(:journal) { Lain::Channel.new }
      let(:backend) do
        Lain::Isolation::Worktree.new(repo_root: @repo_root, root: @worktrees,
                                      base: Lain::Isolation::WorkingBranch.checked_out(repo_root: @repo_root))
      end
      let(:real_retirement) { Lain::Isolation::Worktree::Handback::Retirement.over(isolation: backend, journal:) }

      def git(dir, *args) = SeedRepo.git(dir, *args).stdout.strip

      def parent_state = [git(@repo_root, "rev-parse", "HEAD"), git(@repo_root, "status", "--porcelain")]

      def committing(provider)
        CoreGraph.subagent(provider:, toolset: CoreGraph.toolset([RetireCommitTool.new]),
                           parent: parent_timeline, journal:, observer: lifecycle_into(journal), mode: :actor, log:)
      end

      def commits = CoreGraph.provider(tool_response(["c1", "commit", {}]), text_response("done"))

      # @return [Array(Tools::Subagent::Actor, WorkerEnv)]
      def committed(supervisor, provider, **pause)
        env = nil
        actor = supervisor.adopt(role: "issue") do |worker_env|
          env = worker_env
          committing(provider).launch_actor("work", worker_env:, **pause)
        end
        [actor, env]
      end

      def records = @records ||= journal.drain

      it "anchors a settled actor's commit and returns its SHA, leaving the parent checkout as it was" do
        supervised(described_class.new(journal:, isolation: backend,
                                       retirement: real_retirement)) do |supervisor, _task|
          actor, env = committed(supervisor, commits)
          actor.settle
          expect(git(env.cwd, "log", "-1", "--format=%s")).to eq("actor-work")
          commit = git(env.cwd, "rev-parse", "HEAD")
          before = parent_state

          report = supervisor.retire(row_of(supervisor, actor))

          expect(report.sha).to eq(commit)
          expect(git(@repo_root, "rev-parse", report.ref)).to eq(commit)
          expect(parent_state).to eq(before)
          expect(Dir.exist?(env.cwd)).to be(false)
          supervisor.stop
        end
      end

      it "journals the actor's farewell, so the fleet no longer counts it" do
        actor = nil
        supervised(described_class.new(journal:, isolation: backend,
                                       retirement: real_retirement)) do |supervisor, _task|
          actor, = committed(supervisor, commits)
          supervisor.retire(row_of(supervisor, actor))
          supervisor.stop
        end

        messages = records.grep(Lain::Telemetry::Message)
        farewell = messages.select { |message| message.payload["lifecycle"] == "stopped" }
        expect(farewell.map(&:from)).to eq([actor.address])
        Dir.mktmpdir("supervisor-retire") do |dir|
          feed = Lain::StatusFeed.new(path: File.join(dir, "state.json"))
          messages.each { |message| feed << message }
          expect(JSON.parse(File.read(File.join(dir, "state.json")))["fleet"]).to eq([])
        end
      end

      it "surrenders a failed actor's commit with no self-sync, and #stop hands back and farewells neither twice" do
        handoff = Lain::Isolation::WorkerHandoff.over(repo_root: @repo_root, base: backend.base, journal:)
        failed_commit = nil
        report = nil
        addresses = []
        supervised(described_class.new(journal:, isolation: backend, handoff:,
                                       retirement: real_retirement)) do |supervisor, _task|
          settled, = committed(supervisor, commits)
          addresses << settled.address
          supervisor.retire(row_of(supervisor, settled))
          failing = RetireFailingProvider.new(responses: [tool_response(["c1", "commit", {}])])
          failed, env = committed(supervisor, failing)
          addresses << failed.address
          expect { failed.settle }.to raise_error(Lain::Error, /after the commit/)
          expect(git(env.cwd, "log", "-1", "--format=%s")).to eq("actor-work")
          failed_commit = git(env.cwd, "rev-parse", "HEAD")
          before = parent_state

          report = supervisor.retire(row_of(supervisor, failed))
          supervisor.stop

          expect(parent_state).to eq(before)
        end

        expect(git(@repo_root, "rev-parse", report.ref)).to eq(failed_commit)
        handbacks = records.grep(Lain::Telemetry::Handback)
        expect(handbacks.map { |record| [record.worker_key, record.sync] }).to eq([[worker(1), :current],
                                                                                   [worker(2), nil]])
        # One stopped farewell for the settled actor and a failed note, its own
        # farewell, for the failed one; #stop adds none. By position, since two
        # actors launched through separate Subagents over one parent head may
        # share an address.
        notes = records.grep(Lain::Telemetry::Message)
        expect(notes.select { |m| m.payload["lifecycle"] == "stopped" }.map(&:from)).to eq(addresses.first(1))
        expect(notes.select { |m| m.payload["lifecycle"] == "failed" }.map(&:from)).to eq(addresses.last(1))
      end

      def worker_refs = git(@repo_root, "for-each-ref", "--format=%(objectname)", "refs/lain/worker/").split

      # Two runs' supervisors each mint their first actor the same default id,
      # so the second run's retirement meets the first run's anchor on its ref.
      it "never moves an earlier run's anchor off its work, and refuses the later retirement loudly" do
        shas = []
        reports = []
        2.times do
          supervised(described_class.new(journal:, isolation: backend,
                                         retirement: real_retirement)) do |supervisor, _task|
            actor, env = committed(supervisor, commits)
            actor.settle
            shas << git(env.cwd, "rev-parse", "HEAD")
            reports << supervisor.retire(row_of(supervisor, actor))
            supervisor.stop
          end
        end

        expect(reports.map(&:kind)).to eq(%i[declined failed])
        expect(reports.last.detail).to include("already anchors #{shas.first}")
        expect(git(@repo_root, "rev-parse", reports.first.ref)).to eq(shas.first)
        expect(worker_refs).to include(shas.first, shas.last)
        # The refused commit is kept on a ref the report names, so an operator
        # can find it.
        kept = Lain::Isolation::Worktree::Handback::Naming.new("#{worker(1)} refused #{shas.last}").ref
        expect(reports.last.detail).to include("kept on #{kept}")
        expect(git(@repo_root, "rev-parse", kept)).to eq(shas.last)
      end

      # The working branch has moved past the parent's own HEAD, as an epic
      # branch does once an earlier issue lands on it.
      it "reads an actor that committed nothing as nothing, though its base is ahead of the parent" do
        scratch = File.join(@worktrees, "ahead")
        git(@repo_root, "worktree", "add", "-q", "-b", "epic", scratch)
        File.write(File.join(scratch, "landed.txt"), "an earlier issue landed\n")
        git(scratch, "add", "landed.txt")
        git(scratch, "commit", "-q", "-m", "landed")
        git(@repo_root, "worktree", "remove", "--force", scratch)
        epic = Lain::Isolation::WorkingBranch.new("epic", repo_root: @repo_root,
                                                          git: Lain::Isolation::Checkout.new(@repo_root))
        ahead = Lain::Isolation::Worktree.new(repo_root: @repo_root, root: @worktrees, base: epic)
        report = nil
        Sync do |task|
          retirement = Lain::Isolation::Worktree::Handback::Retirement.over(isolation: ahead, journal:)
          supervisor = described_class.new(journal:, isolation: ahead, retirement:).run(task)
          actor = supervisor.adopt(role: "issue") do |worker_env|
            committing(CoreGraph.provider(text_response("nothing to do")))
              .launch_actor("go", worker_env:)
          end
          report = supervisor.retire(row_of(supervisor, actor))
          supervisor.stop
        ensure
          supervisor&.stop
        end

        expect([report.kind, report.ref, report.sha]).to eq([:nothing_to_do, nil, nil])
        expect(worker_refs).to be_empty
      end

      # A BACKSTOP, recorded as one: an actor's first turn runs eagerly inside
      # its launch, so its first tool call has already run by the time adopt
      # can ask where it stands. What keeps an actor in its lease is the
      # required `worker_env:`; the mark left elsewhere is the limit, kept
      # inside a temp dir of this example's own.
      it "refuses an actor that stands anywhere but its lease's checkout, though its first tool already ran" do
        stub_const("RetireMarkTool", Class.new(Lain::Tool) do
          def name = "mark"
          def description = "Leaves a mark where it runs."
          def input_schema = { type: :object, properties: {} }

          def perform(_input, invocation)
            dir = session_of(invocation).worker_env.cwd
            raise Lain::Error, "refusing to mark #{dir}" unless dir.start_with?("#{File.realpath(Dir.tmpdir)}/")

            File.write(File.join(dir, "ran.txt"), "the first turn ran here\n")
            Lain::Tool::Result.ok("marked")
          end
        end)
        marker = CoreGraph.subagent(
          provider: CoreGraph.provider(tool_response(["m1", "mark", {}]), text_response("marked")),
          toolset: CoreGraph.toolset([RetireMarkTool.new]),
          parent: parent_timeline, journal:, mode: :actor, log:
        )

        Dir.mktmpdir("lain-elsewhere") do |dir|
          elsewhere = File.realpath(dir)
          supervised(described_class.new(journal:, isolation: backend,
                                         retirement: real_retirement)) do |supervisor, _task|
            expect do
              supervisor.adopt(role: "issue") do
                marker.launch_actor("go", worker_env: Lain::WorkerEnv.default.with(cwd: elsewhere))
              end
            end.to raise_error(Lain::Error, /stands in #{Regexp.escape(elsewhere)}/)
            expect(supervisor.to_a).to be_empty
            supervisor.stop
          end
          expect(File.exist?(File.join(elsewhere, "ran.txt"))).to be(true)
        end
        expect(Dir.children(@worktrees)).to be_empty
      end

      it "refuses by name an actor that cannot say where it stands" do
        stub_const("RetireStandIn", Class.new do
          def stop = self
          def stopped? = true
          def dead? = true
        end)
        supervised(described_class.new(journal:, isolation: backend,
                                       retirement: real_retirement)) do |supervisor, _task|
          expect { supervisor.adopt(role: "issue") { RetireStandIn.new } }
            .to raise_error(Lain::Error, /answers no session/)
          expect(supervisor.to_a).to be_empty
          supervisor.stop
        end
      end

      # The real supervisor builds the report over a real checkout and the real
      # run words it: nothing in the chain is a hand-built report.
      it "words a usage limit that outlasted every wait for a human, over a real retirement that kept the commit" do
        quota = self.quota
        stub_const("RetireQuotaProvider", Class.new(Lain::Provider::Mock) do
          define_singleton_method(:quota) { quota }
          def complete(request, **)
            raise self.class.quota unless requests.empty?

            super
          end
        end)
        launch = Struct.new(:actor, :worker_id, :branch, :tests)
        gate = lambda do |issue_id, sha:, **|
          address = Lain::Epic::Submission.implementation(slug: "demo", issue_id:, digest: sha).digest
          decision = Lain::Epic::GateDecision.new(artifact_digest: address, epic_slug: "demo", stage: "implementation",
                                                  verdict: Lain::Approval::Verdict::Deny.new, answered_by: "human",
                                                  policy: "hands_off", latency: 0.0, issue_id:)
          Lain::Epic::Signoff.unit.step(decision)
                             .view(Lain::Epic::SignoffQueue::Partition.new(epic_slug: "demo", stage: "implementation",
                                                                           issue_id:), current: address)
        end
        statuses = { "a" => "in_flight" }
        issue = Lain::Epic::Issue.new(id: "a", title: "the a issue", blocks: [],
                                      criteria: "```gherkin\nScenario: s\n  Given g\n  When w\n  Then t\n```\n")
        progress = lambda do
          graph = Lain::Epic::Graph.new(issues: [issue.with_status(statuses.fetch("a"))])
          Lain::Epic::Progress.new(graph:, stage: Lain::Epic::Stage.new("implementation"), epic_slug: "demo",
                                   parked: [])
        end
        result = nil
        supervised(described_class.new(journal:, isolation: backend,
                                       retirement: real_retirement)) do |supervisor, _task|
          actors = lambda do |issue_id, **|
            actor, = committed(supervisor, RetireQuotaProvider.new(responses: [tool_response(["c1", "commit", {}])]),
                               sleeper: clock)
            launch.new(actor, "issue.demo.#{issue_id}.1", "lain/issue/demo/#{issue_id}",
                       Lain::CLI::EpicDriver::IssueTests::Red.new(record: nil, run: nil, sha: "red-#{issue_id}"))
          end
          plans = ->(_id) { Lain::CLI::EpicDriver::PlanSubject.new(subject: "x") }
          reread = ->(shas) { shas.to_h { |issue_id, sha| [issue_id, gate.call(issue_id, sha:)] } }
          run = Lain::CLI::EpicDriver::Run.new(slug: "demo", progress:, plans:, actors:, supervisor:, gate:,
                                               landing: ->(*) { [] }, width: 1, reread:,
                                               red_only: Lain::CLI::EpicDriver::Run::Identical)
          result = run.call
          supervisor.stop
        end

        expect(clock.waits.size).to eq(16)
        expect(result.reported.map(&:reason))
          .to match([a_string_including("stopped by the provider's usage limit; resets at 2026-11-22T05:00:00Z")])
        expect(result.landed).to be_empty
      end

      # With no handoff wired, a reap is Retain's: it anchors nothing and
      # releases nothing, so the row is still the driver's to retire.
      it "retires a failed actor that a later adoption reaped with nothing to hand back, and keeps its work" do
        failing = RetireFailingProvider.new(responses: [tool_response(["c1", "commit", {}])])
        report = failed_sha = nil
        supervised(described_class.new(journal:, isolation: backend,
                                       retirement: real_retirement)) do |supervisor, _task|
          env = nil
          failed = supervisor.adopt(role: "issue", worker_id: "issue.demo.a") do |worker_env|
            env = worker_env
            committing(failing).launch_actor("work", worker_env:)
          end
          expect { failed.settle }.to raise_error(Lain::Error, /after the commit/)
          failed_sha = git(env.cwd, "rev-parse", "HEAD")
          supervisor.adopt(role: "issue", worker_id: "issue.demo.b") do |worker_env|
            committing(commits).launch_actor("work", worker_env:)
          end

          report = supervisor.retire(row_of(supervisor, failed))
          supervisor.stop
        end

        expect(report.sha).to eq(failed_sha)
        expect(git(@repo_root, "rev-parse", report.ref)).to eq(failed_sha)
      end
    end
  end

  # ---- The no-supervisor default -------------------------------------------

  describe Lain::Supervisor::Null do
    it "answers the whole duck: not running, an empty registry, an empty drain view, adoption refused loudly" do
      expect(described_class.running?).to be(false)
      expect(described_class.to_a).to eq([])
      expect(described_class.drain(within: 60)).to eq([])
      expect { described_class.adopt(role: "researcher") { nil } }
        .to raise_error(Lain::Supervisor::NotRunning)
    end

    # THE LIFETIME PAIR, once missing -- which made "the whole duck" above
    # untrue of the two messages every conversation sends FIRST
    # ({Repl::ConversationScope}), so a {CLI::Repl} taking this module as its
    # default died on NoMethodError at the top of `#run`.
    #
    # `run` is asserted with a REAL Async::Task rather than nil, because a
    # signature that only accepted nil would pass here and fail at the one call
    # site there is.
    it "answers the lifetime pair a conversation opens with, and stays chainable" do
      Sync do |task|
        expect(described_class.run(task)).to be(described_class)
        expect(described_class.stop).to be(described_class)
        expect(described_class.running?).to be(false)
      end
    end

    # The real Supervisor refuses a second `#run` (AlreadyRunning); this one
    # deliberately does not. That guard protects a reactor task that can be had
    # exactly once, and there is no reactor here to lose -- a Null that raised
    # would turn "nothing is wired" into a crash on the second conversation.
    it "takes a second run, where the real one refuses" do
      Sync do |task|
        described_class.run(task)
        expect { described_class.run(task) }.not_to raise_error
      end
    end
  end
end
