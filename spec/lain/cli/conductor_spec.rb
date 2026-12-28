# frozen_string_literal: true

require "timeout"

# The per-ask supervision conductor. It co-locates the run task, a
# {Lain::CLI::Shutdown} coordinator, and the countdown ticker in ONE reactor (so
# Agent#interrupt stops a task on its own reactor -- never cross-thread), routes
# OS signals to that coordinator for the ask's duration, drives the TTY countdown,
# and reports whether the session closed. Its own {#close} is the guarded closer
# both the coordinator and chat's normal-exit ensure share.
#
# Driven with REAL signals delivered to self (the SIGUSR2 idiom): a parking
# provider makes the reactor provably inside a model call, and an injected clock
# makes grace expiry synchronous, so no example races a real 60s window.
RSpec.describe Lain::CLI::Conductor do
  let(:toolset) { Lain::Toolset.new([EchoTool.new]) }
  let(:context) { Lain::Context.new(model: "claude-opus-4-8", max_tokens: 1024) }

  # Records the session-record calls in order, so an example can pin the
  # catch_up -> interrupted -> close ordering a later amendment fixed.
  let(:chronicle) do
    Class.new do
      def initialize = @events = []
      attr_reader :events

      def catch_up(_timeline) = tap { @events << :catch_up }
      def interrupted(head:, reason:) = tap { @events << [:interrupted, head, reason] }
      def close(reason:) = tap { @events << [:close, reason] }
    end.new
  end

  # The ticker's target. render_countdown pushes onto a queue so an example can
  # synchronize on "the countdown has rendered at least once" without a sleep.
  let(:tty) do
    Class.new do
      def initialize
        @renders = []
        @stops = 0
        @warnings = []
        @rendered = Async::Queue.new
      end
      attr_reader :renders, :stops, :rendered, :warnings

      def render_warning(text) = tap { @warnings << text }

      def render_countdown(deadline:, **)
        @renders << deadline
        @rendered.enqueue(deadline)
        self
      end

      def stop_countdown = tap { @stops += 1 }

      # Whether a line editor still holds the terminal, which the countdown
      # waits out; a spec that draws nothing leaves it false.
      attr_accessor :drawn

      def prompt_drawn? = drawn || false
    end.new
  end

  # Where the conductor's reads take their lines from.
  let(:rail) { Lain::Frontend::Intake.new }

  around do |example|
    saved = Lain::Frontend::Signals::MAP.keys.to_h { |name| [name, Signal.trap(name, "DEFAULT")] }
    example.run
  ensure
    saved.each { |name, handler| Signal.trap(name, handler) }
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

  def clock_returning(*values)
    seq = values.dup
    -> { seq.size > 1 ? seq.shift : seq.first }
  end

  def build_agent(entered:, release:, responses:)
    Lain::Agent.new(provider: ParkProvider.new(entered:, release:, responses:), toolset:, context:)
  end

  def build_conductor(grace:, clock:, signals:, tick: 0.005, run_clock: Lain::RunClock.new,
                      countdown: described_class::RailCountdown::Unoffered, rail: self.rail, **rest)
    described_class.new(tty:, chronicle:, signals:, rail:, grace:, clock:, tick:,
                        run_clock:, countdown:, **rest)
  end

  def while_terming_at_prompt
    killer = Thread.new do
      sleep(0.002) until rail.published.generation.positive?
      Process.kill("TERM", Process.pid)
    end
    yield killer
  ensure
    killer.kill.join
  end

  # A human at the rail, on a thread of their own because an idle prompt is read
  # with no reactor under it: each line typed at the next prompt published, and
  # a nil the stream ending there.
  def human_typing(*lines)
    Thread.new do
      lines.each do |text|
        sleep(0.002) until rail.published.generation.positive?
        prompt = rail.published
        rail << typed(text, prompt)
        sleep(0.002) while rail.open?(prompt)
      end
    end
  end

  def typed(text, prompt)
    return Lain::Frontend::Intake::Eof.new if text.nil?

    Lain::Frontend::Intake::Line.new(text:, generation: prompt.generation)
  end

  # Waits, on the reactor, for a prompt of `kind` and types `text` at it.
  def typed_at(task, kind, text)
    pumped_until(task, reason: "a #{kind} prompt published") { rail.published.kind == kind }
    rail << Lain::Frontend::Intake::Line.new(text:, generation: rail.published.generation)
  end

  # Delivers `os_name` once the run is provably parked, then lets the supervised
  # ask settle. Returns the Outcome.
  def supervise_and_signal(agent:, conductor:, entered:, os_name:)
    outcome = nil
    Sync do |task|
      driver = task.async do
        entered.dequeue
        Process.kill(os_name, Process.pid)
      end
      outcome = conductor.supervise(task, -> { agent.timeline }) { agent.ask("hi") }
      driver.wait
    end
    outcome
  end

  describe "SIGTERM, grace expiry" do
    it "interrupts the run, closes grace_expired, and records catch_up->interrupted->close in order" do
      entered = Async::Queue.new
      release = Async::Queue.new
      agent = build_agent(entered:, release:, responses: [text_response])
      # arm reads 1000 -> deadline 1060; the next poll reads 1061 -> expired at once.
      signals = Lain::Frontend::Signals.new.install
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0, 1061.0), signals:)

      outcome = supervise_and_signal(agent:, conductor:, entered:, os_name: "TERM")

      expect(outcome.closed?).to be(true)
      expect(outcome.response).to be_nil
      head = agent.timeline.head_digest
      expect(chronicle.events)
        .to eq([:catch_up, [:interrupted, head, :grace_expired], %i[close grace_expired]])
      expect(tty.stops).to be >= 1
    ensure
      signals.uninstall
    end
  end

  describe "SIGTERM with nobody at the terminal" do
    it "interrupts at once and closes interrupted, with no grace window" do
      entered = Async::Queue.new
      release = Async::Queue.new
      agent = build_agent(entered:, release:, responses: [text_response])
      signals = Lain::Frontend::Signals.new.install
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals:, attended: false)

      outcome = supervise_and_signal(agent:, conductor:, entered:, os_name: "TERM")

      expect(outcome.closed?).to be(true)
      head = agent.timeline.head_digest
      expect(chronicle.events).to eq([:catch_up, [:interrupted, head, :interrupted], %i[close interrupted]])
    ensure
      signals.uninstall
    end
  end

  describe "SIGINT with a call parked and nobody at the terminal" do
    it "cancels the parked call, which denies, and journals no postpone" do
      journal_io = StringIO.new
      queue = Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: journal_io), timeout: 30,
                                                silence: Lain::Approval::Silence::HOLD)
      call = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => "make deploy" })
      signals = Lain::Frontend::Signals.new.install
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals:, attended: false)
      agent = build_agent(entered: Async::Queue.new, release: Async::Queue.new, responses: [])
      approved = :never_returned

      Sync do |task|
        driver = task.async do
          task.with_timeout(5) { queue.dequeue }
          Process.kill("INT", Process.pid)
        end
        conductor.supervise(task, -> { agent.timeline }) { approved = queue.adjudicate(call, nil).approved? }
        driver.wait
      end

      decisions = journal_io.string.lines.map { JSON.parse(_1) }.select { _1["type"] == "answer" }
                            .map { _1.values_at("verdict", "surface") }
      expect([approved, decisions]).to eq([:never_returned, [%w[deny abandoned]]])
    ensure
      signals.uninstall
    end
  end

  describe "SIGQUIT, immediate" do
    it "interrupts at once and closes interrupted, skipping the grace window" do
      entered = Async::Queue.new
      release = Async::Queue.new
      agent = build_agent(entered:, release:, responses: [text_response])
      signals = Lain::Frontend::Signals.new.install
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals:)

      outcome = supervise_and_signal(agent:, conductor:, entered:, os_name: "QUIT")

      expect(outcome.closed?).to be(true)
      head = agent.timeline.head_digest
      expect(chronicle.events)
        .to eq([:catch_up, [:interrupted, head, :interrupted], %i[close interrupted]])
    ensure
      signals.uninstall
    end
  end

  describe "double SIGINT inside the window" do
    it "promotes to an immediate interrupt, closing interrupted" do
      entered = Async::Queue.new
      release = Async::Queue.new
      agent = build_agent(entered:, release:, responses: [text_response])
      signals = Lain::Frontend::Signals.new.install
      # A constant clock: the window never expires on its own, so the SECOND
      # sigint (buffered in the pipe behind the first) is provably what promotes.
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals:)
      outcome = nil

      Sync do |task|
        driver = task.async do
          entered.dequeue
          2.times { Process.kill("INT", Process.pid) }
        end
        outcome = conductor.supervise(task, -> { agent.timeline }) { agent.ask("hi") }
        driver.wait
      end

      expect(outcome.closed?).to be(true)
      expect(chronicle.events.last).to eq(%i[close interrupted])
    ensure
      signals.uninstall
    end
  end

  # A producer on the rail -- an input pane, one day -- has no process to send
  # an OS signal from, so its signal is routed exactly where the traps are.
  describe "a signal put on the input rail during an ask" do
    it "reaches the coordinator as the OS signal would, and nothing once the ask settles" do
      entered = Async::Queue.new
      release = Async::Queue.new
      agent = build_agent(entered:, release:, responses: [text_response])
      conductor = build_conductor(grace: 60, clock: -> { 1000.0 }, signals: Lain::Frontend::Signals.new)
      armed = nil

      Sync do |task|
        driver = task.async do
          entered.dequeue
          rail << Lain::Frontend::Intake::Signal.new(name: :sigint)
          pumped_until(task, reason: "the countdown armed") { conductor.counting_down? }
          armed = true
          rail << Lain::Frontend::Intake::Signal.new(name: :cancel)
          release.enqueue(true)
        end
        conductor.supervise(task, -> { agent.timeline }) { agent.ask("hi") }
        driver.wait
      end
      rail << Lain::Frontend::Intake::Signal.new(name: :sigint)

      expect([armed, conductor.closed?]).to eq([true, false])
    end
  end

  # The human is in another pane, so the grace window cannot be a status line on
  # a screen they are not looking at: it is published on the rail instead, and
  # answered with one of its own keys.
  describe "the countdown drawn as a rail prompt" do
    it "offers its keys, and a key answers it where an OS signal would" do
      entered = Async::Queue.new
      release = Async::Queue.new
      agent = build_agent(entered:, release:, responses: [text_response])
      railed = described_class::RailCountdown.new(rail:, clock: -> { 1030.0 }, tick: 0.005)
      conductor = build_conductor(grace: 60, clock: -> { 1000.0 }, countdown: railed,
                                  signals: Lain::Frontend::Signals.new)
      offered = nil

      Sync do |task|
        driver = task.async do
          entered.dequeue
          rail << Lain::Frontend::Intake::Signal.new(name: :sigint)
          pumped_until(task, reason: "the countdown published") { rail.published.kind == :countdown }
          offered = rail.published
          rail << Lain::Frontend::Intake::Signal.new(name: offered.keys.fetch("c"))
          release.enqueue(true)
        end
        conductor.supervise(task, -> { agent.timeline }) { agent.ask("hi") }
        driver.wait
      end

      expect(offered.keys).to eq({ "c" => :cancel, "w" => :extend, "r" => :wait_responses, "s" => :stop })
      expect(offered.text)
        .to eq("closing in 30s -- [c] cancel  [w] wait longer  [r] respond then exit  [s] stop this ask")
      expect(conductor.closed?).to be(false)
    end
  end

  # `/stop` and the countdown's `s` both arrive here as one input, and it is
  # the only one that ends the ask while the conversation carries on: the
  # record holds a run_interrupted and no session_closed, and the ask answers
  # with the cause so the repl says it in one line.
  describe "a stop during an ask" do
    it "ends the ask, records run_interrupted stopped, closes nothing" do
      entered = Async::Queue.new
      release = Async::Queue.new
      agent = build_agent(entered:, release:, responses: [text_response])
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals: Lain::Frontend::Signals.new)
      outcome = nil

      Sync do |task|
        driver = task.async do
          entered.dequeue
          rail << Lain::Frontend::Intake::Signal.new(name: :stop)
        end
        outcome = conductor.supervise(task, -> { agent.timeline }) { agent.ask("hi") }
        driver.wait
      end

      expect(chronicle.events).to eq([:catch_up, [:interrupted, agent.timeline.head_digest, :stopped]])
      expect([outcome.response.class, outcome.closed?, conductor.closed?]).to eq([Lain::Stopped, false, false])
    end
  end

  # A chat whose ask holds no prompt has nothing drawn for a producer to type
  # at, and the stop must still reach it before the ask would have finished.
  describe "a /stop line delivered while the ask has published nothing" do
    it "records run_interrupted stopped" do
      entered = Async::Queue.new
      release = Async::Queue.new
      agent = build_agent(entered:, release:, responses: [text_response])
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals: Lain::Frontend::Signals.new)

      Sync do |task|
        driver = task.async do
          entered.dequeue
          rail << Lain::Frontend::Intake::Line.new(text: "/stop", generation: 0)
        end
        conductor.supervise(task, -> { agent.timeline }) { agent.ask("hi") }
        driver.wait
      end

      expect(chronicle.events).to eq([:catch_up, [:interrupted, agent.timeline.head_digest, :stopped]])
    end
  end

  # At `you>` the conversation is between asks by construction, so a stop that
  # reaches the idle routing has nothing to stop and must not break the prompt.
  describe "a stop with nothing running" do
    it "says no ask is running and leaves the prompt reading" do
      signals = Lain::Frontend::Signals.new
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals:)
      typist = Thread.new do
        sleep(0.002) until rail.published.generation.positive?
        rail << Lain::Frontend::Intake::Signal.new(name: :stop)
        sleep(0.002) until tty.warnings.any?
        rail << typed("still here", rail.published)
      end
      line = conductor.read_prompt("you> ")
      typist.join

      expect([line, tty.warnings]).to eq(["still here", [Lain::CLI::Command::Stop::NOTHING_RUNNING]])
      expect(conductor.closed?).to be(false)
    end
  end

  # The closer every idle `you>` coordinator is built with. The duck the
  # coordinator declares is #close, #ask_in_flight? and #stopped; a closer
  # answering only the first would have the coordinator cancel the read and
  # then die of NoMethodError, wedging the prompt.
  describe "the idle prompt's closer" do
    it "answers the coordinator's whole duck, and a stop there cancels nothing" do
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals: Lain::Frontend::Signals.new)
      idle = described_class::IdleClose.new(conductor)
      answers = nil

      Sync do |task|
        run = task.async { task.sleep(5) }
        shutdown = Lain::CLI::Shutdown.new(run_task: run, closer: idle,
                                           clock: clock_returning(1000.0))
        coordinator = task.async { shutdown.coordinate }
        shutdown.signal(:stop)
        shutdown.signal(:sigint)
        pumped_until(task, reason: "the window armed") { shutdown.state == :grace }
        answers = [idle.respond_to?(:stopped), idle.ask_in_flight?, run.running?]

        coordinator.stop
        run.stop
        shutdown.dispose
      end

      expect(answers).to eq([true, false, true])
      expect(conductor.closed?).to be(false)
    end
  end

  # `/stop` and the countdown's `s` both arrive here as one input, and it is
  # the only one that ends the ask while the conversation carries on: the
  # record holds a run_interrupted and no session_closed, and the ask answers
  # with the cause so the repl says it in one line.
  # What the rail asks before it lifts a `/stop` off as a signal.
  describe "#ask_in_flight?" do
    it "says an ask is in flight only while one is supervised" do
      entered = Async::Queue.new
      release = Async::Queue.new
      agent = build_agent(entered:, release:, responses: [text_response])
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals: Lain::Frontend::Signals.new)
      inside = nil

      Sync do |task|
        driver = task.async do
          entered.dequeue
          inside = conductor.ask_in_flight?
          release.enqueue(true)
        end
        conductor.supervise(task, -> { agent.timeline }) { agent.ask("hi") }
        driver.wait
      end

      expect([inside, conductor.ask_in_flight?]).to eq([true, false])
    end
  end

  # A slash command drives its own work inside the repl's dispatch, outside
  # every supervision, so a `/stop` typed at a prompt it parked reaches no run.
  # It must not vanish: before this it would have been the answer or a held
  # line the human was told about, and it still is.
  describe "/stop at a prompt no supervision owns" do
    it "answers the prompt rather than disappearing into a coordinator that is not there" do
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals: Lain::Frontend::Signals.new)

      answer = Sync do |task|
        reading = task.async { conductor.read_reply("[y/N] run bash? ") }
        typed_at(task, :human, "/stop")
        reading.wait
      end

      expect([answer, tty.warnings]).to eq(["/stop", []])
    end
  end

  describe "a clean ask with no signal" do
    it "returns the response, does not close (chat's ensure owns :exit), and routes signals back to Null" do
      entered = Async::Queue.new
      release = Async::Queue.new
      agent = build_agent(entered:, release:, responses: [text_response])
      signals = Lain::Frontend::Signals.new.install
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals:)
      outcome = nil

      Sync do |task|
        driver = task.async do
          entered.dequeue
          release.enqueue(true)
        end
        outcome = conductor.supervise(task, -> { agent.timeline }) { agent.ask("hi") }
        driver.wait
      end

      expect(outcome.response).to be_a(Lain::Response)
      expect(outcome.closed?).to be(false)
      expect(chronicle.events).to be_empty
      # Routed back to Null: a signal now is dropped, not delivered to the retired coordinator.
      expect { Process.kill("TERM", Process.pid) }.not_to raise_error
    ensure
      signals.uninstall
    end
  end

  describe "the countdown ticker" do
    it "renders the grace window on the TTY while it is open, then stops it" do
      entered = Async::Queue.new
      release = Async::Queue.new
      agent = build_agent(entered:, release:, responses: [text_response])
      signals = Lain::Frontend::Signals.new.install
      # A real, long window so it never expires mid-example; the run finishing is
      # what ends the ask, and the ticker renders throughout.
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals:)

      Sync do |task|
        driver = task.async do
          entered.dequeue
          Process.kill("TERM", Process.pid) # arm grace
          tty.rendered.dequeue               # the countdown has rendered at least once
          release.enqueue(true)              # let the run finish -> ends the ask
        end
        conductor.supervise(task, -> { agent.timeline }) { agent.ask("hi") }
        driver.wait
      end

      expect(tty.renders).not_to be_empty
      expect(tty.renders).to all(eq(1060.0))
      expect(tty.stops).to be >= 1
    ensure
      signals.uninstall
    end
  end

  describe "while_terming_at_prompt" do
    it "leaves no live thread behind when the block raises before the signal is sent" do
      thread = nil
      expect do
        while_terming_at_prompt do |killer|
          thread = killer
          raise "read_prompt failed"
        end
      end.to raise_error("read_prompt failed")

      expect(thread).not_to be_alive
    end
  end

  describe "read_prompt at an idle prompt" do
    it "breaks the prompt out on a signal and closes the session :exit, returning nil" do
      signals = Lain::Frontend::Signals.new.install
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals:)
      # Nothing feeds the rail, so the read waits as it would on a human who
      # types nothing; the breaker raises the reader out of that wait.
      line = while_terming_at_prompt { conductor.read_prompt("you> ") }

      expect(line).to be_nil
      expect(conductor).to be_closed
      # No run was interrupted at an idle prompt: a clean session_closed, no
      # run_interrupted, no catch_up (no ask ever set a timeline).
      expect(chronicle.events).to eq([%i[close exit]])
    ensure
      signals.uninstall
    end

    it "returns the typed line and leaves the session open when no signal arrives" do
      signals = Lain::Frontend::Signals.new
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals:)
      human_typing("hello")

      expect(conductor.read_prompt("you> ")).to eq("hello")
      expect(conductor).not_to be_closed
      expect(chronicle.events).to be_empty
    end

    # The ensure-race the review panel flagged: a Break can surface not during
    # the read but during the cleanup's dispose->join. Stubbing dispose to raise
    # Break pins that the INNER begin/ensure feeds it to the OUTER rescue, so it
    # closes cleanly instead of escaping as a backtrace + nonzero exit.
    it "catches a Break raised during dispose and still closes cleanly, not propagating" do
      breaker = instance_double(Lain::CLI::PromptBreaker, signal: nil)
      allow(breaker).to receive(:dispose).and_raise(Lain::CLI::PromptBreaker::Break.new(:sigterm))
      allow(Lain::CLI::PromptBreaker).to receive(:new).and_return(breaker)
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals: Lain::Frontend::Signals.new)
      human_typing("hi")
      line = :unset

      expect { line = conductor.read_prompt("you> ") }.not_to raise_error

      expect(line).to be_nil
      expect(conductor).to be_closed
      expect(chronicle.events).to eq([%i[close exit]])
    end
  end

  # The breaker's Break is raised into the prompt thread from another thread, so
  # it can land between a fiber being spawned and the local that names it being
  # assigned. The countdown here spawns and is then broken before it can keep its
  # task, which is that race held still: a fiber nobody can name used to keep the
  # reactor, and so the chat, alive forever with every later signal dropped.
  describe "a Break landing while the idle prompt is still being set up" do
    it "leaves none of the prompt's fibers running, so the read returns" do
      broken_mid_offer = Class.new do
        def offering(_shutdown, task, **)
          task.async { loop { Async::Task.current.sleep(0.01) } }
          raise Lain::CLI::PromptBreaker::Break, :sigterm
        end

        def withdraw = nil
      end.new
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals: Lain::Frontend::Signals.new,
                                  countdown: broken_mid_offer)
      line = :unset
      # Inside a chat-wide reactor, as the repl reads it: that reactor returns
      # only once every fiber under it has ended.
      reader = Thread.new { Sync { line = conductor.read_prompt("you> ") } }

      expect(reader.join(5)).to be(reader)
      expect([line, conductor.closed?]).to eq([nil, true])
    ensure
      reader&.kill
    end
  end

  # Conductor is the one place a user prompt is answered, so #read_prompt
  # is the run clock's one write site -- a signal-ended (Break) or EOF (nil)
  # prompt is NOT user input and must not record.
  describe "the run clock's one write site" do
    def build_with_run_clock(run_clock:, signals: Lain::Frontend::Signals.new)
      build_conductor(grace: 60, clock: clock_returning(1000.0), signals:, run_clock:)
    end

    it "records input when a real line is read" do
      run_clock = instance_double(Lain::RunClock, record_input: nil)
      conductor = build_with_run_clock(run_clock:)
      human_typing("hello")

      conductor.read_prompt("you> ")

      expect(run_clock).to have_received(:record_input)
    end

    it "does not record on a nil (EOF) return" do
      run_clock = instance_double(Lain::RunClock, record_input: nil)
      conductor = build_with_run_clock(run_clock:)
      human_typing(nil)

      conductor.read_prompt("you> ")

      expect(run_clock).not_to have_received(:record_input)
    end

    it "does not record when the prompt breaks on a signal (PromptBreaker::Break)" do
      run_clock = instance_double(Lain::RunClock, record_input: nil)
      signals = Lain::Frontend::Signals.new.install
      conductor = build_with_run_clock(run_clock:, signals:)

      while_terming_at_prompt { conductor.read_prompt("you> ") }

      expect(run_clock).not_to have_received(:record_input)
    ensure
      signals.uninstall
    end

    it "records input when a human> answer is read" do
      run_clock = instance_double(Lain::RunClock, record_input: nil)
      conductor = build_with_run_clock(run_clock:)
      human_typing("postgres")

      Sync { conductor.read_reply("human> ") }

      expect(run_clock).to have_received(:record_input)
    end

    it "does not record an approval answer" do
      run_clock = instance_double(Lain::RunClock, record_input: nil)
      conductor = build_with_run_clock(run_clock:)
      human_typing("y")
      asked = Lain::Frontend::ApprovalPolicy::Asked.new(
        Lain::Frontend::ApprovalPolicy.tail(scope: true),
        instance_double(Lain::Approval::Parked::Queue::Pending,
                        drawn: nil, decided?: false, offers_once?: true)
      )

      Sync { conductor.read_reply(asked) }

      expect(run_clock).not_to have_received(:record_input)
    end

    it "answering a prompt resets a REAL RunClock's idle measure (the AC, end to end)" do
      now = 1000.0
      run_clock = Lain::RunClock.new(clock: -> { now })
      conductor = build_with_run_clock(run_clock:)
      human_typing("hello")

      conductor.read_prompt("you> ")
      now = 1030.0

      expect(run_clock.idle).to eq(30.0)
    end
  end

  describe "#guard" do
    it "installs traps for the block and restores the prior handlers after, even when the block raises" do
      sentinel = ->(_signo) {}
      Signal.trap("INT", sentinel)
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals: Lain::Frontend::Signals.new)

      expect { conductor.guard { raise "boom" } }.to raise_error("boom")

      # Trapping again returns the handler currently in force -- proof the
      # sentinel installed before #guard is back, via the same install/uninstall
      # path Signals.guarding uses (Conductor#guard delegates to it).
      expect(Signal.trap("INT", "DEFAULT")).to be(sentinel)
    end

    it "routes a real signal to the injected Signals instance while the block runs" do
      signals = Lain::Frontend::Signals.new
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals:)
      sink = Class.new do
        def initialize = @received = []
        attr_reader :received

        def signal(name) = @received << name
      end.new

      conductor.guard do
        signals.route(sink)
        Process.kill("INT", Process.pid)
        Timeout.timeout(2) { sleep(0.001) until sink.received.size == 1 }
      end

      expect(sink.received).to eq([:sigint])
    end

    # MEASURED, not deduced: `PromptBreaker` delivers with `Thread#raise`, and
    # under a fiber scheduler that lands at the SCHEDULER's checkpoint rather
    # than inside the fiber sitting in the prompt read. On async 2.42.0 the
    # Break surfaced at `Repl#run`'s `Sync` boundary -- past `#read_prompt`'s
    # rescue entirely -- so `lain chat` died OF SIGNAL 2 with a backtrace where
    # it meant to exit 0, and `lain up`'s `remain-on-exit failed` then held the
    # corpse: a chat pane that would not go away, and a tmux session that would
    # not either.
    #
    # A Break exists only while a breaker is routed, so one arriving ANYWHERE
    # means "the human interrupted an idle prompt". Where it lands is a
    # scheduler detail that has already changed once.
    it "closes cleanly on a Break that surfaced above #read_prompt, rather than propagating" do
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals: Lain::Frontend::Signals.new)
      answer = :unset

      expect { answer = conductor.guard { raise Lain::CLI::PromptBreaker::Break, :sigint } }.not_to raise_error

      expect(answer).to be_nil
      expect(conductor).to be_closed
      expect(chronicle.events).to eq([%i[close exit]])
    end

    # The two rescues cannot double-close, which is what makes rescuing in both
    # places safe rather than merely redundant.
    it "does not write a second session_closed when #read_prompt already closed" do
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals: Lain::Frontend::Signals.new)
      conductor.close(reason: :exit)

      conductor.guard { raise Lain::CLI::PromptBreaker::Break, :sigint }

      expect(chronicle.events).to eq([%i[close exit]])
    end
  end

  describe "the guarded closer" do
    it "writes session_closed once, so a signal-close and a later close(:exit) do not double up" do
      entered = Async::Queue.new
      release = Async::Queue.new
      agent = build_agent(entered:, release:, responses: [text_response])
      signals = Lain::Frontend::Signals.new.install
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0, 1061.0), signals:)

      supervise_and_signal(agent:, conductor:, entered:, os_name: "TERM")
      conductor.close(reason: :exit) # chat's ensure -- must be a no-op now

      expect(chronicle.events.count { |e| e.is_a?(Array) && e.first == :close }).to eq(1)
      expect(conductor).to be_closed
    ensure
      signals.uninstall
    end

    it "on a plain exit (no ask ever supervised) closes without catch_up or interrupted" do
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals: Lain::Frontend::Signals.new)

      conductor.close(reason: :exit)

      expect(chronicle.events).to eq([%i[close exit]])
    end
  end

  # The failure was said where it happened, so the close writes what it can and raises it no second time.
  describe "a close once the record could not be made durable" do
    let(:session_io) { Class.new(StringIO) { def fsync = raise(Errno::EIO) }.new }
    let(:session_file) { Lain::Journal.new(io: session_io, fsync: :on_sync, owns_io: true) }
    let(:chronicle) do
      Lain::CLI::Chronicle.new(journal: session_file).start(context:, toolset:, sections: SessionSections.complete)
    end
    # A fleet whose farewell writes to the record, as a lease release does.
    let(:supervisor) do
      journal = session_file
      Class.new do
        define_method(:stop) { journal << { "type" => "farewell" } }
        def drain(**) = []
      end.new
    end
    let(:timeline) { Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store).commit(role: :user, content: "hi") }

    # With the turns already caught up, the close's first write is the interrupt, or the fleet's farewell.
    def failed_conductor(caught_up:)
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals: Lain::Frontend::Signals.new,
                                  supervisor:)
      Sync { |task| conductor.supervise(task, -> { timeline }) { :answered } }
      chronicle.catch_up(timeline) if caught_up
      expect { chronicle.sync }.to raise_error(Lain::Journal::Unsynced)
      conductor
    end

    { "the catch-up" => [:exit, false], "the interrupt record" => [:interrupted, true],
      "the fleet's farewell" => [:exit, true] }.each do |writer, (reason, caught_up)|
      it "raises nothing when #{writer} meets the failure, and still closes the record" do
        conductor = failed_conductor(caught_up:)

        expect(conductor.close(reason:)).to be(conductor)
        expect(session_io).to be_closed
      end
    end
  end

  # A signal closes the session record DURING the conversation, and the fleet is
  # only stopped later, as the conversation's own scope unwinds. Every farewell
  # writes -- a lease release, a crashed row's reap, an actor's last message -- so
  # the fleet has to be stopped while the record is still open.
  describe "a signal close with an adopted fleet" do
    let(:session_io) { StringIO.new }
    let(:session_file) { Lain::Journal.new(io: session_io) }
    let(:chronicle) do
      Lain::CLI::Chronicle.new(journal: session_file).start(context:, toolset:, sections: SessionSections.complete)
    end
    let(:supervisor) do
      Lain::Supervisor.new(journal: session_file,
                           isolation: Lain::Isolation::Journal.new(backend: Lain::Isolation::Null.new,
                                                                   journal: session_file))
    end
    let(:worker_class) do
      Class.new do
        attr_reader :session

        def initialize(worker_env)
          @session = Lain::Session.new(worker_env:)
          @stopped = false
        end

        def settle = self

        def stop = tap { @stopped = true }

        def stopped? = @stopped

        def dead? = @stopped
      end
    end

    def types = session_io.string.each_line.map { |line| JSON.parse(line)["type"] }

    # The conversation scope's own stop, as a chat unwinds after the signal. A
    # raise is answered rather than propagated, and the reactor's children are
    # cancelled with it: a raise leaving a Sync that still has a live child task
    # hangs the Sync, and a red run should report, not hang.
    def unwind(supervisor, task)
      supervisor.stop
      nil
    rescue StandardError => e
      task.children&.each(&:stop)
      e
    end

    it "writes the fleet's lease release before the record closes, and leaves no supervisor task running" do
      entered = Async::Queue.new
      agent = build_agent(entered:, release: Async::Queue.new, responses: [text_response])
      signals = Lain::Frontend::Signals.new.install
      conductor = described_class.new(tty:, chronicle:, signals:, grace: 60, clock: clock_returning(1000.0),
                                      tick: 0.005, supervisor:)
      unwound = nil

      Sync do |task|
        supervisor.run(task)
        supervisor.adopt(role: "researcher") { |worker_env| worker_class.new(worker_env) }
        supervise_and_signal(agent:, conductor:, entered:, os_name: "QUIT")
      ensure
        unwound = unwind(supervisor, task)
      end

      expect(unwound).to be_nil
      expect(supervisor).not_to be_running
      expect(types.grep(/\A(isolation_lease|session_closed)\z/))
        .to eq(%w[isolation_lease isolation_lease session_closed])
    ensure
      signals.uninstall
    end

    # A farewell can raise -- a worktree release git refuses -- and the record
    # must still close, or a clean quit reads as a torn run.
    it "still closes the record when stopping the fleet raises, and lets the raise through" do
      refusing = Object.new
      refusing.define_singleton_method(:stop) { raise Lain::Error, "git worktree remove refused" }
      conductor = described_class.new(tty:, chronicle:, signals: Lain::Frontend::Signals.new, grace: 60,
                                      clock: clock_returning(1000.0), supervisor: refusing)

      expect { conductor.close(reason: :exit) }.to raise_error(Lain::Error, /refused/)
      expect(types).to include("session_closed")
    end

    # A stopped child keeps its checkout live for a resume, and the run's close
    # is what gives it back: its handback writes, so the record must be open.
    it "gives back the checkouts stopped children kept, after the fleet and before the record closes" do
      order = []
      fleet = Object.new.tap { |stub| stub.define_singleton_method(:stop) { order << :fleet } }
      stops = Object.new.tap { |stub| stub.define_singleton_method(:close) { order << :stops } }
      conductor = described_class.new(tty:, chronicle:, signals: Lain::Frontend::Signals.new, grace: 60,
                                      clock: clock_returning(1000.0), supervisor: fleet, stops:)

      conductor.close(reason: :exit)
      conductor.close(reason: :exit)

      expect(order).to eq(%i[fleet stops])
      expect(types.last).to eq("session_closed")
    end

    it "gives back the kept checkouts and closes the record when stopping the fleet raises" do
      closed = []
      refusing = Object.new.tap { |stub| stub.define_singleton_method(:stop) { raise Lain::Error, "refused" } }
      stops = Object.new.tap { |stub| stub.define_singleton_method(:close) { closed << :stops } }
      conductor = described_class.new(tty:, chronicle:, signals: Lain::Frontend::Signals.new, grace: 60,
                                      clock: clock_returning(1000.0), supervisor: refusing, stops:)

      expect { conductor.close(reason: :exit) }.to raise_error(Lain::Error, /refused/)
      expect(closed).to eq([:stops])
      expect(types).to include("session_closed")
    end
  end

  # FB (interrupt-readline UX fix): while an ask_human reply is outstanding, Reline
  # owns stdin -- so the countdown ticker must NEITHER render its status line NOR
  # make its non-blocking key read (which would otherwise STEAL a keystroke out of
  # the operator's typed answer, e.g. an 'r' silently firing :wait_responses). The
  # The countdown owns the terminal while it runs -- its status line and its
  # key read -- so it draws only once no line editor holds the terminal. What
  # makes that moment come is the reads themselves stepping aside (below).
  describe "the countdown ticker and a drawn prompt" do
    def grace_shutdown(deadline: 1060.0)
      Struct.new(:state, :deadline).new(:grace, deadline)
    end

    # A tty-shaped input the countdown would read from: a real terminal duck
    # (tty?/raw!/console_mode) feeding successive bytes of `answer`, then EAGAIN.
    let(:key_reader_class) do
      Class.new do
        def initialize(answer)
          @bytes = answer.chars
          @reads = 0
        end
        attr_reader :reads

        def tty? = true
        def raw!(**) = nil
        def console_mode = :saved

        def console_mode=(_mode)
          nil
        end

        def read_nonblock(_size)
          @reads += 1
          @bytes.empty? ? raise(IO::EAGAINWaitReadable) : @bytes.shift
        end

        def remaining = @bytes.join
      end
    end

    def key_reader(answer) = key_reader_class.new(answer)

    def grace_coordinator
      Class.new do
        def initialize = @signals = []
        attr_reader :signals

        def state = :grace
        def deadline = 1060.0
        def signal(action) = @signals << action
      end.new
    end

    # A real Frontend::TTY over `input` so the stolen-keystroke path is the actual
    # Countdown#read_nonblock, not a stub -- output is a tty-presenting sink.
    def real_tty(input:)
      sink = Class.new do
        def tty? = true
        def print(*) = nil
        def puts(*) = nil
        def flush = nil
      end.new
      Lain::Frontend::TTY.new(channel: Lain::Channel.new, input:, output: sink,
                              pastel: Pastel.new(enabled: false),
                              history_path: File.join(Dir.mktmpdir, "history"), clock: -> { 1000.0 })
    end

    it "renders nothing while a prompt is drawn, then from the next tick once it has gone" do
      tty.drawn = true
      ticker = Lain::CLI::Conductor::CountdownTicker.new(tty:, tick: 0.001)

      Sync do |task|
        runner = task.async { ticker.run(grace_shutdown, task) }
        task.sleep(0.02) # many ticks elapse with the editor still holding the terminal
        expect(tty.renders).to be_empty
        tty.drawn = false
        expect(tty.rendered.dequeue).to eq(1060.0)
        runner.stop
      end
    end

    it "does not read (steal) a keystroke while a prompt is drawn" do
      key_input = key_reader("ready")
      coordinator = grace_coordinator
      terminal = real_tty(input: key_input)
      ticker = Lain::CLI::Conductor::CountdownTicker.new(tty: terminal, tick: 0.001)

      Sync do |task|
        drawn = task.async { terminal.drawing(-> { true }) { task.sleep(0.05) } }
        runner = task.async { ticker.run(coordinator, task) }
        task.sleep(0.02)
        runner.stop
        drawn.stop
      end

      expect(key_input.reads).to eq(0)
      expect(coordinator.signals).to be_empty
      expect(key_input.remaining).to eq("ready")
    end

    # The theft waiting prevents, pinned as a characterization: a tick with no
    # prompt drawn reads the answer's first byte ('r') and fires :wait_responses.
    it "characterizes the theft: a tick beside nothing drawn takes the leading 'r'" do
      key_input = key_reader("ready")
      coordinator = grace_coordinator
      ticker = Lain::CLI::Conductor::CountdownTicker.new(tty: real_tty(input: key_input), tick: 0.001)

      Sync do |task|
        runner = task.async { ticker.run(coordinator, task) }
        task.sleep(0.02)
        runner.stop
      end

      expect(coordinator.signals).to include(:wait_responses)
      expect(key_input.remaining).not_to eq("ready")
    end
  end

  # A Ctrl-C at `human>` opens the countdown, and the countdown needs the
  # terminal the prompt holds. So an open answer or command read STEPS ASIDE:
  # its prompt is withdrawn while the countdown runs -- whatever was half typed
  # there is gone -- and it is published again, empty, once the countdown is
  # cancelled.
  describe "a read open when the countdown starts" do
    def signalled_grace(task, conductor)
      Process.kill("TERM", Process.pid) # arm grace; the constant clock never expires it
      pumped_until(task, reason: "the countdown armed") { conductor.counting_down? }
    end

    it "withdraws its prompt so the countdown draws, and asks again once the countdown is cancelled" do
      entered = Async::Queue.new
      release = Async::Queue.new
      agent = build_agent(entered:, release:, responses: [text_response])
      signals = Lain::Frontend::Signals.new.install
      conductor = build_conductor(grace: 60, clock: -> { 1000.0 }, signals:)
      answer = withdrawn = nil

      Sync do |task|
        question = task.async { conductor.read_reply("human> ") }
        driver = task.async do
          entered.dequeue
          pumped_until(task, reason: "human> published") { rail.published.kind == :human }
          signalled_grace(task, conductor)
          task.with_timeout(2) { tty.rendered.dequeue }
          pumped_until(task, reason: "the read stepped aside") { rail.published.kind.nil? }
          withdrawn = rail.published.kind
          rail << Lain::Frontend::Intake::Signal.new(name: :cancel)
          typed_at(task, :human, "postgres")
          answer = question.wait
          release.enqueue(true)
        end
        conductor.supervise(task, -> { agent.timeline }) { agent.ask("hi") }
        driver.wait
      end

      expect([withdrawn, answer]).to eq([nil, "postgres"])
    ensure
      signals.uninstall
    end

    it "does the same for the chat's command read" do
      entered = Async::Queue.new
      release = Async::Queue.new
      agent = build_agent(entered:, release:, responses: [text_response])
      signals = Lain::Frontend::Signals.new.install
      conductor = build_conductor(grace: 60, clock: -> { 1000.0 }, signals:)
      line = withdrawn = nil

      Sync do |task|
        command = task.async { conductor.read_command("command> ") }
        driver = task.async do
          entered.dequeue
          pumped_until(task, reason: "command> published") { rail.published.kind == :command }
          signalled_grace(task, conductor)
          task.with_timeout(2) { tty.rendered.dequeue }
          pumped_until(task, reason: "the read stepped aside") { rail.published.kind.nil? }
          withdrawn = rail.published.kind
          rail << Lain::Frontend::Intake::Signal.new(name: :cancel)
          typed_at(task, :command, "/approve")
          line = command.wait
          release.enqueue(true)
        end
        conductor.supervise(task, -> { agent.timeline }) { agent.ask("hi") }
        driver.wait
      end

      expect([withdrawn, line]).to eq([nil, "/approve"])
    ensure
      signals.uninstall
    end
  end

  # An answer can take the terminal from an idle `you>` (a parked call's
  # `[y/N]`), and a Ctrl-C there is a Ctrl-C at a question: the countdown opens
  # and the question steps aside, as at `human>`, rather than the prompt being
  # broken and the chat closed. At `you>` itself it still breaks the prompt.
  describe "a signal while an answer stands in front of an idle you>" do
    it "opens the countdown, and a cancel gives the answer's prompt back" do
      signals = Lain::Frontend::Signals.new.install
      conductor = build_conductor(grace: 60, clock: -> { 1000.0 }, signals:)
      rail.attach(Struct.new(:none) do
        def sweep = nil
        def untouched?(_prompt) = true
      end.new(nil))
      answer = line = nil

      Sync do |task|
        you = task.async { line = conductor.read_prompt("you> ") }
        pumped_until(task, reason: "you> published") { rail.published.kind == :you }
        asked = Class.new(String) { def kind = :approval }.new("[y/N] ")
        approval = task.async { answer = conductor.read_reply(asked) }
        pumped_until(task, reason: "the [y/N] preempted you>") { rail.published.kind == :approval }
        Process.kill("INT", Process.pid)
        pumped_until(task, reason: "the countdown armed") { conductor.counting_down? }
        task.with_timeout(2) { tty.rendered.dequeue }
        pumped_until(task, reason: "the [y/N] stepped aside") { rail.published.kind.nil? }
        rail << Lain::Frontend::Intake::Signal.new(name: :cancel)
        typed_at(task, :approval, "n")
        approval.wait
        typed_at(task, :you, "hello")
        you.wait
      end

      expect([answer, line, conductor.closed?]).to eq(["n", "hello", false])
    ensure
      signals.uninstall
    end
  end

  # A Ctrl-C is never lost. The trap records the signal and the prompt
  # generation it arrived at; a fiber routes it against what is drawn when it is
  # handled. A Break raised into a `you>` read that is at that instant being
  # stopped for a prompt taking the terminal is absorbed by that stop, so the
  # delivery is confirmed and an absorbed one goes to the countdown instead.
  describe "a signal whose Break is absorbed" do
    it "reaches the countdown rather than being lost" do
      # A breaker that absorbs the Break, as a stop of the read it is raised into does.
      absorbed = []
      inert = Class.new do
        def initialize(absorbed) = @absorbed = absorbed
        def signal(name) = @absorbed << name
        def dispose = nil
      end.new(absorbed)
      allow(Lain::CLI::PromptBreaker).to receive(:new).and_return(inert)
      conductor = build_conductor(grace: 60, clock: -> { 1000.0 }, signals: Lain::Frontend::Signals.new)

      Sync do |task|
        you = task.async { conductor.read_prompt("you> ") }
        pumped_until(task, reason: "you> published") { rail.published.kind == :you }
        rail << Lain::Frontend::Intake::Signal.new(name: :sigint)
        pumped_until(task, reason: "the countdown armed", timeout: 10) { conductor.counting_down? }

        expect(absorbed).to eq([:sigint])
        you.stop
      end
    end
  end

  # A Ctrl-C at a plain chat's `you>` over a typed line takes the line back,
  # as the input pane does, and only over an empty one ends the chat.
  describe "a Ctrl-C at an idle you>" do
    # The human, on a thread of their own as an idle prompt is read with no
    # reactor under it: Ctrl-C at the first you>, then a line at the next.
    def interrupted_at_you(conductor, name = :sigint)
      human = Thread.new { interrupting(conductor, name) }
      conductor.read_prompt("you> ").tap { human.join }
    end

    def interrupting(conductor, name)
      sleep(0.002) until rail.published.kind == :you
      first = rail.published.generation
      rail << Lain::Frontend::Intake::Signal.new(name:)
      sleep(0.002) until conductor.closed? || rail.published.generation > first
      rail << typed("hello", rail.published) unless conductor.closed?
    end

    # The line editor drawing `you>`, as the rail's producer: whether it holds
    # typed words is all the rail asks of it here.
    def editor(typed:)
      Struct.new(:typed) do
        def sweep = nil
        def untouched?(_prompt) = !typed
        def typed?(_prompt) = typed
        def discard_draft = nil
      end.new(typed)
    end

    def conductor_over(typed:)
      rail.attach(editor(typed:))
      described_class.new(tty:, chronicle:, signals: Lain::Frontend::Signals.new, rail:)
    end

    it "clears a typed line and draws you> again, and the chat lives" do
      conductor = conductor_over(typed: true)

      expect([interrupted_at_you(conductor), conductor.closed?, conductor.counting_down?])
        .to eq(["hello", false, false])
    end

    it "ends the chat on a SIGTERM even over a typed line" do
      conductor = conductor_over(typed: true)

      expect([interrupted_at_you(conductor, :sigterm), conductor.closed?]).to eq([nil, true])
    end

    it "ends the chat over an empty line" do
      conductor = conductor_over(typed: false)

      expect([interrupted_at_you(conductor), conductor.closed?]).to eq([nil, true])
    end
  end

  # A countdown that expires closes the session, and the reads it moved aside
  # must not come back: a `[y/N]` drawn after the close is a question on a
  # screen the chat has finished with, and nobody is left to answer it.
  describe "a read once the session has closed" do
    it "draws no prompt, and waits to be stopped with the surface it belongs to" do
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals: Lain::Frontend::Signals.new)
      conductor.close(reason: :exit)

      Sync do |task|
        reply = task.async { conductor.read_reply("[y/N] ") }
        settle_for(task, 0.15)

        expect(rail.published.kind).to be_nil
        reply.stop
      end
    end
  end

  # The ticker asks the terminal whether a prompt is drawn on every tick. A
  # terminal that cannot answer used to kill the ticker inside Async with one
  # warning, and the countdown then never drew for that ask.
  describe "a terminal the countdown cannot ask" do
    it "is refused when the conductor is built, by the message it lacks" do
      mute = Class.new do
        def render_countdown(**) = nil
        def stop_countdown = nil
      end.new

      expect { described_class.new(tty: mute, chronicle:, signals: Lain::Frontend::Signals.new) }
        .to raise_error(ArgumentError, /prompt_drawn\?/)
    end
  end

  # Whether the chat is waiting at `you>` for its next line -- what a cockpit's
  # `command>` asks, since a command can be typed at `you>` itself.
  describe "#prompting?" do
    it "is true only while you> is being read" do
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0), signals: Lain::Frontend::Signals.new)
      during = nil
      watcher = Thread.new do
        sleep(0.002) until rail.published.kind == :you
        during = conductor.prompting?
        rail << typed("hi", rail.published)
      end

      before = conductor.prompting?
      conductor.read_prompt("you> ")
      watcher.join

      expect([before, during, conductor.prompting?]).to eq([false, true, false])
    end
  end

  # Whether the grace countdown is running for the ask this conductor is
  # supervising -- what a reader open beside the run asks, so it can get out of
  # the countdown's way rather than swallow its keys.
  describe "#counting_down?" do
    it "is false with no ask supervised" do
      expect(build_conductor(grace: 60, clock: -> { 1000.0 }, signals: Lain::Frontend::Signals.new))
        .not_to be_counting_down
    end

    it "is true once a signal arms the grace window, and false again once the ask settles" do
      entered = Async::Queue.new
      release = Async::Queue.new
      agent = build_agent(entered:, release:, responses: [text_response])
      signals = Lain::Frontend::Signals.new.install
      conductor = build_conductor(grace: 60, clock: -> { 1000.0 }, signals:)
      before_signal = during_grace = nil

      Sync do |task|
        driver = task.async do
          entered.dequeue
          before_signal = conductor.counting_down?
          Process.kill("TERM", Process.pid)
          pumped_until(task, reason: "the countdown armed") { conductor.counting_down? }
          during_grace = conductor.counting_down?
          release.enqueue(true)
        end
        conductor.supervise(task, -> { agent.timeline }) { agent.ask("hi") }
        driver.wait
      end

      expect([before_signal, during_grace, conductor.counting_down?]).to eq([false, true, false])
    ensure
      signals.uninstall
    end
  end

  # A countdown still running when the ask answers is the human's terminate
  # and nothing they did since withdrew it, so the session ends with the ask.
  describe "an ask that finishes inside the grace window" do
    it "closes the session with reason exit" do
      entered = Async::Queue.new
      release = Async::Queue.new
      agent = build_agent(entered:, release:, responses: [text_response])
      signals = Lain::Frontend::Signals.new.install
      conductor = build_conductor(grace: 60, clock: -> { 1000.0 }, signals:)
      outcome = nil

      Sync do |task|
        driver = task.async do
          entered.dequeue
          Process.kill("TERM", Process.pid)
          pumped_until(task, reason: "the countdown armed") { conductor.counting_down? }
          release.enqueue(true)
        end
        outcome = conductor.supervise(task, -> { agent.timeline }) { agent.ask("hi") }
        driver.wait
      end

      expect([outcome.closed?, conductor.closed?, chronicle.events.last]).to eq([true, true, %i[close exit]])
    ensure
      signals.uninstall
    end

    it "leaves the session open when the cancel is still queued as the ask ends" do
      signals = Lain::Frontend::Signals.new.install
      conductor = build_conductor(grace: 60, clock: -> { 1000.0 }, signals:)
      outcome = nil

      Sync do |task|
        outcome = conductor.supervise(task, -> { Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store) }) do
          task.yield # the block starts before supervise routes signals
          Process.kill("INT", Process.pid)
          pumped_until(task, reason: "the countdown armed") { conductor.counting_down? }
          rail << Lain::Frontend::Intake::Signal.new(name: :cancel)
          "answered"
        end
      end

      expect([outcome.response, outcome.closed?, conductor.closed?]).to eq(["answered", false, false])
    ensure
      signals.uninstall
    end

    it "leaves the session open when the countdown was cancelled first" do
      entered = Async::Queue.new
      release = Async::Queue.new
      agent = build_agent(entered:, release:, responses: [text_response])
      signals = Lain::Frontend::Signals.new.install
      conductor = build_conductor(grace: 60, clock: -> { 1000.0 }, signals:)
      outcome = nil

      Sync do |task|
        driver = task.async do
          entered.dequeue
          Process.kill("INT", Process.pid)
          pumped_until(task, reason: "the countdown armed") { conductor.counting_down? }
          rail << Lain::Frontend::Intake::Signal.new(name: :cancel)
          pumped_until(task, reason: "the countdown cancelled") { !conductor.counting_down? }
          release.enqueue(true)
        end
        outcome = conductor.supervise(task, -> { agent.timeline }) { agent.ask("hi") }
        driver.wait
      end

      expect([outcome.closed?, conductor.closed?]).to eq([false, false])
    ensure
      signals.uninstall
    end
  end

  # The expiry-during-reply path (the PTY probe is the evidence for the
  # terminal-restore half). A run parks inside the model call while a reply is
  # outstanding at human>; a SIGTERM arms grace, the jumped clock expires it, and
  # the coordinator interrupts the run and closes grace_expired, with the reply's
  # prompt withdrawn out of the countdown's way.
  describe "grace expiry while a reply is outstanding at human>" do
    it "still interrupts the run and closes grace_expired, the reply stepped aside" do
      entered = Async::Queue.new
      release = Async::Queue.new
      agent = build_agent(entered:, release:, responses: [text_response])
      signals = Lain::Frontend::Signals.new.install
      conductor = build_conductor(grace: 60, clock: clock_returning(1000.0, 1061.0), signals:)
      outcome = nil

      Sync do |task|
        replier = task.async { conductor.read_reply("human> ") }
        driver = task.async do
          entered.dequeue # the run is provably inside the model call
          pumped_until(task, reason: "the reply parked") { rail.published.kind == :human }
          Process.kill("TERM", Process.pid) # arm grace; the jumped clock expires it
        end
        outcome = conductor.supervise(task, -> { agent.timeline }) { agent.ask("hi") }
        replier.stop
        driver.wait
      end

      expect(outcome.closed?).to be(true)
      expect(chronicle.events.last).to eq(%i[close grace_expired])
      expect(rail.published.kind).to be_nil
    ensure
      signals.uninstall
    end
  end

  describe "#hold of a control command with nothing to act on" do
    let(:commands) do
      Struct.new(:unused) do
        def disposition(text)
          refused = text == "/approve"
          Lain::Frontend::Intake::Disposition.new(refused ? :refuse : :hold, refused ? "no pending approvals" : text)
        end

        def run_now(_text) = nil
      end.new
    end
    let(:noted) { [] }
    let(:screen) { Struct.new(:noted) { def render_note(text) = noted << text }.new(noted) }
    let(:rail) { Lain::Frontend::Intake.new(screen:, commands:) }

    it "is refused through the rail, not held for you>" do
      conductor = build_conductor(grace: 1, clock: -> { 0.0 }, signals: Lain::Frontend::Signals.new)
      conductor.hold("/approve")

      expect([noted, conductor.take_held]).to eq([["no pending approvals"], nil])
    end
  end

  # A closed terminal sends its 1 HUP at whatever moment it goes. Process.kill on this process runs
  # the trap before it returns, so a signal has arrived by the next line.
  describe "a signal no coordinator reads" do
    let(:conductor) { described_class.open(tty:, chronicle:, rail:) }
    let(:timeline) { instance_double(Lain::Ext::Timeline, head_digest: "head") }

    def arrive(name) = Process.kill(name, Process.pid)

    def guarded
      conductor.guard { Sync { |task| task.with_timeout(20) { yield task } } }
    end

    def asked(task, &) = conductor.supervise(task, -> { timeline }, &)

    def prompted(task, text = "hello")
      typing = task.async { typed_at(task, :you, text) }
      conductor.read_prompt("you> ")
    ensure
      typing.stop
    end

    def settled(what, task) = what == "an ask" ? asked(task) { :answered } : prompted(task)

    # Once, beside the first coordinator's retiring: while its pipe still holds
    # the signal unread, or once the pipe is closed.
    def arriving_at_dispose(name, moment)
      pending = [name]
      once = -> { pending.shift&.then { |signal| arrive(signal) } }
      allow(Lain::CLI::Shutdown).to receive(:new).and_wrap_original do |build, **parts|
        build.call(**parts).tap do |shutdown|
          shutdown.define_singleton_method(:dispose) do
            once.call if moment == "unread"
            super().tap { once.call if moment == "closed" }
          end
        end
      end
    end

    sent_again = %w[INT TERM QUIT]

    ["an ask", "a you>"].product(%w[unread closed]).each do |what, moment|
      it "is a HUP that ends the chat at the next you> (#{what} settling, pipe #{moment})" do
        arriving_at_dispose("HUP", moment)
        line = guarded do |task|
          settled(what, task)
          prompted(task)
        end

        expect([line, chronicle.events]).to eq([nil, [*(:catch_up if what == "an ask"), %i[close exit]]])
      end

      sent_again.each do |name|
        it "is a dropped #{name}, which a human can send again (#{what} settling, pipe #{moment})" do
          arriving_at_dispose(name, moment)
          line = guarded do |task|
            settled(what, task)
            prompted(task)
          end

          expect([line, chronicle.events]).to eq(["hello", []])
        end
      end
    end

    it "is a HUP that interrupts the next ask when no you> comes first" do
      arriving_at_dispose("HUP", "closed")
      outcome = guarded do |task|
        asked(task) { :answered }
        asked(task) { task.sleep(10) }
      end

      expect([outcome.closed?, chronicle.events.last]).to eq([true, %i[close interrupted]])
    end

    it "is a HUP that ends the read opened next, when its pipe was closed as an ask settled" do
      arriving_at_dispose("HUP", "closed")
      heard = guarded do |task|
        asked(task) { :answered }
        conductor.read_reply("[y/N] ")
      end

      expect([heard, conductor.closed?]).to eq([nil, true])
    end

    # Sends HUP at the nth step of the conductor's own code, any of which a trap can land between.
    # A Break can climb past the caller, so whether it was sent is kept rather than returned.
    def hang_up_at(step, &)
      @steps = 0
      trace = TracePoint.new(:line, :c_return, :return) do |point|
        arrive("HUP") if point.path.end_with?("lain/cli/conductor.rb") && (@steps += 1) == step
      end
      trace.enable(target_thread: Thread.current, &)
    end

    def hung_up_run(what, step)
      rail = Lain::Frontend::Intake.new
      chat = described_class.open(tty:, chronicle:, rail:)
      chat.guard { Sync { |task| hung_up_chat(what, chat, rail, task, step) } }
      [@steps >= step, chat.closed?]
    end

    def hung_up_chat(what, chat, rail, task, step)
      task.with_timeout(2) do
        hang_up_at(step) { run_once(what, chat, rail, task) }
        chat.read_prompt("you> ") if @steps >= step && !chat.closed?
      end
    rescue Async::TimeoutError
      nil
    end

    def run_once(what, chat, rail, task)
      return chat.supervise(task, -> { timeline }) { :answered } if what == "an ask"

      typing = task.async do
        pumped_until(task, reason: "you> published") { rail.published.kind == :you }
        rail << typed("hello", rail.published)
      end
      chat.read_prompt("you> ")
    ensure
      typing&.stop
    end

    where(:what) { [["an ask"], ["a you>"]] }
    with_them do
      it "is a HUP that ends the chat, whichever step of that input it lands on", budget: 120 do
        ended = (1..).lazy.map { |step| hung_up_run(what, step) }.take_while(&:all?).count

        expect(ended).to be > 20
        expect(hung_up_run(what, ended + 1)).to eq([false, false])
      end
    end
  end

  # A slash command asks with no ask supervised and no `you>` drawn, so no coordinator hears a signal.
  describe "a read a slash command opens between asks" do
    let(:conductor) { described_class.open(tty:, chronicle:, rail:) }

    def arrive(name) = Process.kill(name, Process.pid)

    def published?(kind) = rail.published.kind == kind

    def between_asks(read, signal)
      heard = after = nil
      conductor.guard do
        Sync do |task|
          task.with_timeout(20) do
            heard = reading(task, read, signal)
            heard.nil? ? after = conductor.read_prompt("you> ") : typed_after(task)
          end
        end
      end
      [heard, after, chronicle.events]
    end

    def typed_after(task)
      you = task.async { conductor.read_prompt("you> ") }
      typed_at(task, :you, "hello")
      you.wait
    end

    def reading(task, read, signal)
      kind = { read_reply: :human, read_command: :command }.fetch(read)
      open = task.async { conductor.public_send(read, "#{kind}> ") }
      pumped_until(task, reason: "#{kind}> published") { published?(kind) }
      arrive(signal)
      settle_for(task, 0.2)
      typed_at(task, kind, "yes") if published?(kind) && signal != "HUP"
      task.with_timeout(3) { open.wait }
    ensure
      open&.stop
    end

    sent_again = %w[INT TERM QUIT]

    %i[read_reply read_command].each do |read|
      it "ends as its stream ending does on a HUP, and the chat closes at the next you> (#{read})" do
        expect(between_asks(read, "HUP")).to eq([nil, nil, [%i[close exit]]])
      end

      it "reads as closed from a HUP that ended it, so a command driving work stops (#{read})" do
        closed = conductor.guard do
          before = conductor.closed?
          arrive("HUP")
          Sync { |task| task.with_timeout(3) { conductor.public_send(read, "[y/N] ") } }
          [before, conductor.closed?]
        end

        expect(closed).to eq([false, true])
      end

      it "tells the human once that the command ended because the terminal went away (#{read})" do
        conductor.guard do
          arrive("HUP")
          Sync { |task| task.with_timeout(3) { 2.times { conductor.public_send(read, "[y/N] ") } } }
        end

        expect(tty.warnings).to eq([described_class::TERMINAL_GONE])
      end

      it "ends on a HUP kept from before it opened (#{read})" do
        heard = conductor.guard do
          arrive("HUP")
          Sync { |task| task.with_timeout(3) { conductor.public_send(read, "[y/N] ") } }
        end

        expect([heard, rail.published.kind]).to eq([nil, nil])
      end

      sent_again.each do |name|
        it "drops a #{name} and goes on reading (#{read})" do
          expect(between_asks(read, name)).to eq(["yes", nil, []])
        end
      end
    end

    it "ends on a HUP once an ask before it has settled" do
      heard = conductor.guard do
        Sync do |task|
          conductor.supervise(task, -> { instance_double(Lain::Ext::Timeline, head_digest: "head") }) { :answered }
          reading(task, :read_reply, "HUP")
        end
      end

      expect([heard, conductor.closed?]).to eq([nil, true])
    end

    # A surface's own read, which its owner stops: ended instead, it would answer a call with the terminal's nil.
    it "leaves a HUP to the ask in flight, and an open read to be stopped with its surface" do
      outcome = nil
      heard = { in_flight: :unanswered, closed: :unanswered }
      conductor.guard do
        Sync do |task|
          answer = :unanswered
          reply = task.async { answer = conductor.read_reply("human> ") }
          outcome = conductor.supervise(task, -> { instance_double(Lain::Ext::Timeline, head_digest: "head") }) do
            arrive("HUP")
            task.sleep(10)
          ensure
            settle_for(task, 0.2)
            heard[:in_flight] = answer
          end
          settle_for(task, 0.2)
          heard[:closed] = answer
          reply.stop
        end
      end

      expect([outcome.closed?, heard, chronicle.events.last])
        .to eq([true, { in_flight: :unanswered, closed: :unanswered }, %i[close interrupted]])
    end
  end

  describe "the hangup" do
    let(:signals) { Lain::Frontend::Signals.new(map: described_class::Hangup::MAP) }

    def sink(heard) = Struct.new(:heard) { def signal(name) = heard << name }.new(heard)

    def each_step(action)
      steps = 0
      trace = TracePoint.new(:line, :call, :c_call, :c_return, :return) do |point|
        yield(steps += 1) if point.path.match?(%r{lain/cli/(conductor|signals)\.rb\z})
      end
      trace.enable(target_thread: Thread.current, &action)
      steps
    end

    around { |example| signals.guarding { example.run } }

    it "is told once to each sink routed in turn, until the chat closes on it" do
      hangup = described_class::Hangup.new(signals)
      heard = Array.new(3) { [] }
      Process.kill("HUP", Process.pid)
      heard.each do |received|
        hangup.route(sink(received))
        hangup.route(Lain::Frontend::Signals::NULL)
      end

      expect(heard).to eq([[:sigquit]] * 3)
    end

    # What the next sink hears of 1 HUP sent at each step of routing `to`, over every step there is.
    def heard_at_each_step(to)
      (1..).lazy.map { |at| heard_at(at, to) }.take_while { |sent, _| sent }.map(&:last).to_a
    end

    def heard_at(step, to)
      received = []
      hangup = described_class::Hangup.new(signals).tap { |fresh| fresh.route(sink([])) }
      routing = -> { hangup.route(to || sink(received)) }
      steps = each_step(routing) { |at| Process.kill("HUP", Process.pid) if at == step }
      hangup.route(sink(received)) if to
      hangup.route(Lain::Frontend::Signals::NULL)
      [steps >= step, received]
    end

    { "the next sink" => nil, "nothing" => Lain::Frontend::Signals::NULL }.each do |what, to|
      it "is told once to the sink routed next, at whichever step of routing #{what} it lands" do
        heard = heard_at_each_step(to)

        expect(heard.size).to be > 4
        expect(heard).to all(eq([:sigquit]))
      end
    end
  end
end

RSpec.describe Lain::CLI::Conductor::Stops do
  let(:tty) { instance_spy(Lain::Frontend::TTY) }

  def board_saying(words, given = [])
    Object.new.tap { |board| board.define_singleton_method(:give_back) { words.tap { given << :scope } } }
  end

  def leases(&close) = Object.new.tap { |stub| stub.define_singleton_method(:close, &close) }

  it "gives the checkouts back, then the scope, and says what the scope's give-back told" do
    order = []

    described_class.new(leases { order << :leases }, board_saying("lain/plan/x is kept", order), tty:).close

    expect(order).to eq(%i[leases scope])
    expect(tty).to have_received(:render_warning).with("lain/plan/x is kept")
  end

  it "says nothing when the scope's give-back has nothing to tell" do
    described_class.new(leases { nil }, board_saying(""), tty:).close

    expect(tty).not_to have_received(:render_warning)
  end

  it "still gives the scope back when the checkouts raise, and lets the raise through" do
    given = []
    stops = described_class.new(leases { raise Lain::Error, "refused" }, board_saying("", given), tty:)

    expect { stops.close }.to raise_error(Lain::Error, "refused")
    expect(given).to eq([:scope])
  end
end
