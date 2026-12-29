# frozen_string_literal: true

require "async"

module Lain
  module CLI
    # A `#<<` sink on the live-view tee ({Journal::Tee}) that gives each spawned
    # subagent a tmux window running `lain watch <spawn-digest>`, and marks the
    # window title done when that actor's lineage closes. The window is never
    # killed: the human closes it, after reading whatever the watch showed.
    #
    # The sink ONLY enqueues. Its `#<<` runs inside the tee fan-out -- the path
    # every telemetry record traverses -- so a synchronous shell-out there
    # would put tmux's process-spawn latency on every record. This class owns
    # OBSERVATION (what a record means); the nested {Pump} owns EXECUTION (the
    # queue, the fiber that drains it, the {TmuxSurface}), and the two never
    # share a stack.
    #
    # Spawns can burst (`fan_out`), so windows are capped per turn. Beyond the
    # cap nothing is silently dropped: the un-windowed actors are collected
    # and, at the next turn boundary (see {#boundary?}) or at latest on the
    # teardown {#drain_pending}, ONE {WindowsCapped} record lands on the pump's
    # `notice` sink naming each actor and the exact `lain watch <digest>`
    # command that window would have run.
    #
    # A pane cannot run a bare `lain watch`. tmux hands its command to a
    # NON-interactive `$SHELL -c`, where zsh reads `.zshenv` and never
    # `.zshrc`, direnv's hook does not run, and nothing has put lain on PATH
    # -- measured, a window that died of status 127 within milliseconds of
    # opening. So the command is {PaneCommand.call}'s recipe, the same one
    # /fork's window and /btw's popup carry, and the window opens in a
    # working directory the same way both of those do, so the pane resolves
    # the project its parent was looking at. The bare line survives in one
    # place only: the {WindowsCapped} notice, which is read by a human who
    # will type it into their own shell.
    #
    # Opening a window is still not the same as the window working. tmux
    # answers the instant its SERVER accepts `new-window`, so a command a
    # pane cannot run leaves a window that blinks out with the client told
    # nothing -- which is how the PATH failure above went unreported for the
    # life of this feature. Each opened window is therefore asked about once,
    # a turn later, and a {WindowDied} record names the ones that did not
    # survive.
    #
    # That readability is bought with screen space, and the bill lands on the
    # human named above as the one who closes windows. A watch command that
    # fails now leaves its pane on screen reading `Pane is dead (status ...)`
    # instead of vanishing, and nothing here reaps it: one corpse per FAILED
    # spawn, up to {CAP_PER_TURN} a turn and unbounded across a session, all
    # of it cleared by hand. `failed` and not `on` is what keeps the bill
    # proportional -- a watch that exits cleanly still closes its own window,
    # so a healthy fleet accumulates nothing and only a broken one litters.
    #
    # The spawn record carries no role name, so "named for its role" rides the
    # injected `role_for:` seam; unwired, windows fall back to
    # {FALLBACK_ROLE} plus the digest short form.
    class FleetWindows
      # At most this many windows open per turn; the rest are named in a
      # {WindowsCapped} notice instead.
      CAP_PER_TURN = 4

      # Appended to a window's title when its actor's lineage closes.
      DONE_MARK = "[done]"

      # Appended instead when a one-shot was stopped before it answered.
      STOPPED_MARK = "[stopped]"

      # Appended instead when the lineage closed on a child that raised, so a
      # window over a child that hit its ceiling does not read as work that
      # came back.
      FAILED_MARK = "[failed]"

      # The digest-hex width a window name carries -- enough to disambiguate
      # siblings, short enough for a tmux status line.
      SHORT = 8

      # The {Tools::Subagent} tool's own default name, restated rather than
      # imported: reaching into the Tools tree from the CLI would invert a
      # dependency this class does not have.
      FALLBACK_ROLE = "subagent"

      # No role seam wired: every spawn falls back to {FALLBACK_ROLE}.
      ROLELESS = ->(_record) {}

      # The same duck with nothing behind it: outside tmux, or without
      # --windows, no window machinery constructs and spawn behavior is
      # unchanged.
      class Null
        def <<(_event) = self
        def notice=(sink); end
        def drain_pending = self
        def close = self
      end

      # The one attributed record for a capped burst: `actors` names each
      # un-windowed actor -- spawn digest, role (nil when no seam resolves
      # one), and the `lain watch <digest>` command the human can run by hand
      # -- so the watch capability is never silently dropped.
      WindowsCapped = Data.define(:actors) do
        include Telemetry::Journalable

        def initialize(actors:) = super(actors: Canonical.normalize(actors))
      end

      # The one attributed record for a window that did not outlive its own
      # opening: the spawn it was for, the window name that carried the role,
      # the command tmux was asked to run, and the status the pane died with.
      # Written only when there IS a status -- see {Pump::Check} for why that
      # is the whole evidence. Without this record, a `lain` missing from a
      # pane's non-interactive `$SHELL -c` PATH is a window that blinks out
      # with nobody told.
      #
      # `command` is the whole {PaneCommand.call} recipe, which puts a few
      # hundred bytes of environment into a durable NDJSON record -- GEM_HOME
      # and GEM_PATH, so the home directory and the username, plus every
      # allowlisted LAIN_ value. Weighed and kept, because the preamble IS the
      # evidence: a 127 is a question about what the pane could and could not
      # resolve, and a record naming only the subcommand cannot answer it.
      # {PaneCommand} already keeps secrets out of that string on the
      # stronger ground that it is legible from `tmux list-panes` and the
      # process table, so what lands here is bounded by that same rule.
      WindowDied = Data.define(:digest, :window, :command, :status) do
        include Telemetry::Journalable

        def initialize(**fields) = super(**fields.transform_values { |value| Canonical.normalize(value) })
      end

      # The execution half. Everything here happens OFF the tee fan-out path
      # -- that separation is this object's whole reason to exist apart from
      # the sink.
      class Pump
        ThreadTask = Struct.new(:thread) do
          def finished? = !thread.alive?

          # Bounded so a wedged tmux call cannot hold the chat's exit; the
          # rescue because join re-raises the thread's death inside an ensure.
          def close
            thread.join(CLOSE_JOIN_SECONDS)
          rescue StandardError
            nil
          end
        end

        CLOSE_JOIN_SECONDS = 2

        # A failure here must not reach $stderr, which belongs to the cockpit.
        def self.pump_thread(&pump)
          Thread.current.report_on_exception = false
          Sync(&pump)
        end

        # Transient under whatever task first fed the sink: the reactor stops
        # it at its queue park when that parent finishes, so an idle pump can
        # never hang shutdown. A spawn observed off the reactor thread has no
        # task to hang under, and waiting for a later enqueue would hold its
        # window until chat exit, so it gets a thread running a reactor of its
        # own, ended by {#close}.
        DEFAULT_SPAWNER = lambda do |&pump|
          if Async::Task.current?
            Async::Task.current.async(transient: true, &pump)
          else
            ThreadTask.new(Thread.new { pump_thread(&pump) })
          end
        end

        # One queued window-open, asking the surface to hold the pane if its
        # command exits non-zero -- a pane that cannot start is destroyed in
        # milliseconds, and holding it is the only thing that leaves {Check}
        # anything to read.
        Open = Data.define(:command, :name, :session, :cwd, :opened) do
          def perform(pump)
            pump.surface.window(command:, name:, target_session: session, cwd:, keep_failed: true)
            opened.stamp
            self
          rescue TmuxSurface::TmuxUnavailable
            self
          end
        end

        # When a window's open actually returned. The slack a pane is owed
        # runs from here and not from when the open was queued: a pump that was
        # late to start performs the open and its check back to back.
        Opened = Struct.new(:at) do
          def stamp = self.at = RunClock::MONOTONIC.call

          # A full SETTLE while the open has not returned, so a check never waits on
          # a window that was refused.
          def age = at ? RunClock::MONOTONIC.call - at : SETTLE
        end

        # Longer than the server takes to reap a pane whose command cannot be
        # found, which is milliseconds; asking inside it reads a pane that has
        # not died yet and loses the record for good.
        SETTLE = 0.25

        # One queued liveness question, and the record it may produce. Held
        # back a whole turn by {FleetWindows#release_checks} before it is
        # queued -- see there for why the wait is a turn and not a timer.
        #
        # The evidence is the STATUS, never the window's presence. A pane held
        # by `remain-on-exit failed` always leaves a status behind when its
        # command died, so a window merely gone is a clean exit or a human who
        # closed it -- and journalling either as a death would put a lie in
        # the experiment record, which is worse there than a gap. Keying on
        # the status is also what lets a done-marked window still be asked
        # about: a `[done]` title sitting over a dead pane is exactly the case
        # presence cannot tell apart and a status can.
        #
        # {Mark}'s rescue, for {Mark}'s reason, and here it is load-bearing
        # twice over: a check that cannot ask tmux anything has no evidence,
        # which is the same as no record -- and {FleetWindows#drain_pending}
        # performs on the CALLER's stack, which at teardown is an `ensure`
        # that may already be unwinding another exception.
        Check = Data.define(:target, :digest, :window, :command, :opened) do
          def perform(pump)
            status = pump.surface.window_state(target:).status
            status ||= settled_state(pump)
            pump.notice << WindowDied.new(digest:, window:, command:, status:) if status
            self
          rescue TmuxSurface::TmuxUnavailable
            self
          end

          private

          # An undead pane reads alive, so a pane read inside {SETTLE} of its
          # open is read again once that has passed.
          def settled_state(pump)
            wait = SETTLE - opened.age
            return unless wait.positive?

            sleep(wait)
            pump.surface.window_state(target:).status
          end
        end

        # One queued done-marker rename. A vanished target means the human
        # already closed the window, so the loud
        # {TmuxSurface::TmuxUnavailable} is caught HERE, the one place
        # "already gone" is known to be benign.
        Mark = Data.define(:target, :title) do
          def perform(pump)
            pump.surface.rename_window(target:, name: title)
          rescue TmuxSurface::TmuxUnavailable
            self
          end
        end

        # Queued like the shell-outs: the notice sink is a journal (fsync) or
        # a channel, and neither write belongs on the tee fan-out path.
        Notice = Data.define(:record) do
          def perform(pump) = pump.notice << record
        end

        attr_reader :surface

        # Writable because the tee this sink rides is built around it:
        # {LiveViews} wires the sink into the tee, then points `notice` at the
        # session journal the tee wraps.
        attr_accessor :notice

        def initialize(surface:, notice:, spawner:)
          @surface = surface
          @notice = notice
          @spawner = spawner
          @queue = Thread::Queue.new
          @task = nil
          @spawn_lock = Mutex.new
        end

        # Ends the pump: a closed queue wakes the parked pop with nil, and a
        # pump thread is joined so none outlives the chat.
        #
        # @return [self]
        def close
          @queue.close
          @task.close if @task.respond_to?(:close)
          self
        end

        # @return [self]
        def enqueue(command)
          return self if @queue.closed?

          @queue << command
          ensure_task
          self
        end

        # Perform everything queued, on the CALLER's stack: the deterministic
        # seam a spec (or a teardown flush) drives instead of racing the fiber.
        #
        # The pop never blocks: the fallback thread of {DEFAULT_SPAWNER} may
        # steal the last item between an `empty?` check and a blocking pop.
        #
        # @return [self]
        def drain_pending
          while (command = @queue.pop(timeout: 0))
            perform(command)
          end
          self
        end

        private

        # Spawned lazily (construction happens before any reactor exists) and
        # respawned when a prior task finished. Safe to call mid-fan-out:
        # {#drain} yields before its first pop, so the eager depth-first start
        # of `.async` parks instead of performing.
        def ensure_task
          @spawn_lock.synchronize do
            @task = @spawner.call { drain } if @task.nil? || @task.finished?
          end
        end

        # `sleep(0)` FIRST: `.async` runs a new task eagerly on the caller's
        # stack up to its first await, and the caller here is the tee fan-out
        # -- yielding before the first pop is what keeps every perform on this
        # fiber. A reactor task is stopped at its queue park when the parent
        # finishes; a pump thread ends when {#close} closes the queue.
        def drain
          sleep(0)
          while (command = @queue.pop)
            perform(command)
          end
        end

        def perform(command) = command.perform(self)
      end

      # Live only when the operator asked (--windows) AND there is somewhere to
      # open windows in: a tmux, or a herdr surface.
      #
      # @param options [Hash] the invoked command's parsed flags
      # @param env [Hash] the process environment, read for TMUX
      # @param surface [#window] where windows open; {WindowSurface}'s choice for this chat
      # @param child_argv [ChildArgv] the live run's command lines
      # @option options [Boolean] :windows whether the operator asked for windows
      # @return [FleetWindows, Null]
      def self.for(options, child_argv:, env: ENV, surface: TmuxSurface.new)
        return Null.new unless options[:windows] && surface.windows_from_here?(env)

        new(surface:, child_argv:)
      end

      # @param surface [TmuxSurface] the one object that shells out to tmux
      # @param child_argv [ChildArgv] the lain `watch` command a window runs, which
      #   tails this chat's session; the spawn digest is appended and the whole
      #   thing composed by {PaneCommand.call}
      # @param cap [Integer] windows allowed per turn before capping
      # @param role_for [#call] record -> role name (nil for no role); the
      #   seam a roster-aware wiring can fill later
      # @param notice [#<<] where a {WindowsCapped} record lands
      # @param session [String, nil] tmux session to open windows in; nil
      #   lets tmux pick the current one (the production case -- this sink
      #   only constructs live inside $TMUX)
      # @param cwd [String] the pane's start directory, pinning the project
      #   the watch resolves against exactly as /fork and /btw pin theirs.
      #   The resolved project answers this, not `Dir.pwd`: a window opened in
      #   the working directory is a window whose watch resolves against a
      #   project the chat itself never agreed to, and nothing about it looks
      #   wrong from inside the pane.
      # @param spawner [#call] takes the pump block, answers a task duck
      #   (#finished?) or nil; injectable so specs drain deterministically
      def initialize(surface:, child_argv:, cap: CAP_PER_TURN, role_for: ROLELESS,
                     notice: Channel::Null.instance, session: nil,
                     cwd: Project::Resolver.default_project.cwd,
                     spawner: Pump::DEFAULT_SPAWNER)
        @child_argv = child_argv
        @cap = cap
        @role_for = role_for
        # Both deduped-frozen, the house idiom for a value a Data will carry
        # ({TmuxSurface::WindowState}). These two reach a queued command from
        # HERE rather than from {#open_window}, which freezes the rest -- see
        # there for what the pair of them is for. Dedup is right for both: a
        # session name and a working directory repeat across every window.
        @session = session && -session
        @cwd = -cwd
        @pump = Pump.new(surface:, notice:, spawner:)
        start_ledgers
      end

      # The tee leg: duck-typed recognition exactly like {StatusFeed}.
      # Anything unrecognized is inert. Never blocks, never shells out.
      #
      # @return [self]
      def <<(event)
        turn_boundary if boundary?(event)
        observe_progress(event) if event.is_a?(Telemetry::ChildProgress)
        observe(event) if event.respond_to?(:kind)
        self
      end

      # See {Pump#notice=} -- the wiring's late-binding seam.
      def notice=(sink)
        @pump.notice = sink
      end

      # Stops the pump; call after the final {#drain_pending}.
      #
      # @return [self]
      def close
        @pump.close
        self
      end

      # The teardown flush: release any still-held {WindowsCapped} notice and
      # any held liveness check FIRST, because a session can end without any
      # boundary record reaching this sink at all (the closers land in the raw
      # session journal, not the tee) and neither must be stranded. A session
      # that ends between a window opening and the next boundary would
      # otherwise lose the death record permanently, leaving an operator whose
      # only signal is a corpse pane they may never look at. See
      # {Pump#drain_pending} for why the drain is safe beside a live pump
      # fiber.
      #
      # @return [self]
      def drain_pending
        release_notice
        release_checks
        @pump.drain_pending
        self
      end

      private

      # Every spawn digest ever observed, windowed or capped, open or closed
      # -- membership, not state, so @seen never shrinks, and @windows holds
      # only the OPEN windows and their names. The remaining three are the
      # per-turn ones {#turn_boundary} clears.
      def start_ledgers
        @seen = Set.new
        @windows = {}
        @unnamed = Set.new
        @overflow = []
        @unverified = []
        @opened = 0
      end

      # A turn ends in one of three records: the {Telemetry::TurnUsage} a
      # successful round trip journals, or the `#head`-anchoring closers a
      # failure path writes instead ({Telemetry::RunInterrupted} for Ctrl-C or
      # grace expiry, {Telemetry::SessionClosed}). Waiting for TurnUsage alone
      # stranded the held notice on every interrupted turn.
      def boundary?(event) = event.respond_to?(:usage) || event.respond_to?(:head)

      def observe(event)
        case event.kind
        when :spawn then observe_spawn(event)
        when :message then observe_close(event)
        end
      end

      # Keyed by the standing @seen set, NOT by open-window membership: a
      # redelivered spawn -- the tee replaying, a record landing again after
      # its terminal already closed the window, a warm start feeding recorded
      # history back through the sinks -- must never re-window an actor this
      # process has already seen, done-marked or not.
      def observe_spawn(record)
        digest = record.digest
        return if @seen.include?(digest)

        @seen << digest
        @opened < @cap ? open_window(record, digest) : hold_back(record, digest)
      end

      # Every string a queued command carries is frozen at this one boundary,
      # which is what makes {Pump::Open} and {Pump::Check} answer
      # `Ractor.shareable?` -- this codebase's mechanical statement that a
      # value object reaches no mutable state. Freezing three of the four and
      # calling it done is the trap: the predicate is all-or-nothing, so a
      # single fresh String anywhere in the Data answers false for the whole.
      #
      # `.freeze` here and NOT `-@`, which is where the two differ in
      # consequence: dedup-freezing interns a string in the global fstring
      # table, and every string built here is unique per spawn digest, so it
      # would grow that table once per spawn and never give any of it back.
      # The two members that DO dedup are the ones that repeat across every
      # window, and they are frozen in {#initialize} instead.
      def open_window(record, digest)
        role = @role_for.call(record)
        @unnamed << digest unless role
        name = window_name(window_role(role || FALLBACK_ROLE), digest)
        command = PaneCommand.call(*@child_argv.watch, digest).freeze
        @windows[digest] = name
        @opened += 1
        opened = Pump::Opened.new
        @pump.enqueue(Pump::Open.new(command:, name:, session: @session, cwd: @cwd, opened:))
        @unverified << Pump::Check.new(target: window_target(name), digest:, window: name, command:, opened:)
      end

      # The spawn record names no role, so a window opened without a role seam
      # carries the fallback until the child's progress record, which follows
      # it, says what it is. A window the seam named is left as it was.
      def observe_progress(record)
        window = @windows[record.spawn]
        return unless window && record.role && @unnamed.delete?(record.spawn)

        role = window_role(record.role)
        rename_window(record.spawn, window, window_name(role, record.spawn))
      end

      def rename_window(digest, from, name)
        @windows[digest] = name
        @pump.enqueue(Pump::Mark.new(target: window_target(from), title: name))
        @unverified = @unverified.map { |check| check.digest == digest ? retargeted(check, name) : check }
      end

      def retargeted(check, name) = check.with(target: window_target(name), window: name)

      def window_name(role, digest) = "#{role}-#{short(digest)}".freeze

      def hold_back(record, digest)
        @overflow << { "digest" => digest, "role" => @role_for.call(record), "watch" => watch_line(digest) }
      end

      # The bare line, for a human to type. The window itself runs the pane
      # recipe instead -- unreadable in a notice, and useless in a shell that
      # already has lain on its PATH.
      def watch_line(digest) = ChildArgv.printable([*@child_argv.watch, digest])

      # A lineage closes on a terminal message -- the actor farewell's
      # `lifecycle: "stopped"` marker (a one-shot's completion speaks it too),
      # or a one-shot's `lifecycle: "failed"` -- and the closed spawn is
      # whichever windowed digest the record's causal_parents name. Deleting the window
      # entry makes a redelivered terminal a no-op, so the rename never fires
      # twice at a title that no longer matches. {StatusFeed::SpawnLifecycle}
      # is asked rather than tested inline, so {StatusFeed} can ask the same
      # question of the same records instead of growing its own copy of it.
      def observe_close(record)
        lifecycle = StatusFeed::SpawnLifecycle.new(record)
        return unless lifecycle.terminal?

        digest = Array(record.causal_parents).find { |parent| @windows.key?(parent) }
        released = digest && @windows.delete(digest)
        mark = close_mark(record, lifecycle)
        @pump.enqueue(Pump::Mark.new(target: window_target(released), title: "#{released} #{mark}")) if released
      end

      # An actor's farewell carries text and a one-shot's answer carries a
      # result; a "stopped" with neither is a one-shot that was killed.
      def close_mark(record, lifecycle)
        return FAILED_MARK if lifecycle.failed?

        body = record.respond_to?(:body) ? record.body : record.payload
        unanswered = lifecycle.terminal? && !lifecycle.finished? && !body.to_h.key?("text")
        unanswered ? STOPPED_MARK : DONE_MARK
      end

      def turn_boundary
        @opened = 0
        release_notice
        release_checks
      end

      def release_notice
        return if @overflow.empty?

        @pump.enqueue(Pump::Notice.new(record: WindowsCapped.new(actors: @overflow)))
        @overflow = []
      end

      # A window is asked about ONCE, and not until the turn that opened it
      # has ended. The tmux server reaps a pane asynchronously to the client
      # that opened it, so a question issued straight behind the open reads a
      # pane that has not died yet -- measured at roughly one miss in eight
      # against a real server. A turn is slack enough, and it is slack the
      # sink already has: no timer, no second fiber, and nothing that polls.
      #
      # Every held check is released, none filtered. Asking too soon cannot
      # lie -- an undead pane reads alive and writes nothing -- while not
      # asking loses the record permanently, and these windows outlive the
      # sink that opened them, so there is no teardown during which the
      # question stops being fair.
      def release_checks
        @unverified.each { |check| @pump.enqueue(check) }
        @unverified = []
      end

      # Allowlisted to [A-Za-z0-9 _-] because tmux format-expands `new-window
      # -n` names (a role spelling `#{pane_pid}` would render as a PID in the
      # status line), and `.` / `:` are pane/window separators inside the
      # `=name` rename target -- either silently swallows the done marker.
      def window_role(role) = role.gsub(/[^A-Za-z0-9 _-]/, "-")

      # "blake3:5aaa1111…" -> "5aaa1111": the algorithm prefix earns nothing
      # in a status line; the watch COMMAND keeps the full digest.
      def short(digest) = Canonical.abbreviate(digest, hex: SHORT, scheme: false)

      # One spelling for every question this sink asks about a window it
      # opened -- the done-marker rename and the liveness check both. See
      # {TmuxSurface.exact_window} for why the match has to be exact.
      def window_target(name) = TmuxSurface.exact_window(name, session: @session).freeze
    end
  end
end
