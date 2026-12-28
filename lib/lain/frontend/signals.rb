# frozen_string_literal: true

module Lain
  module Frontend
    # Installs the OS signal handlers that drive a {CLI::Shutdown} coordinator, and
    # restores whatever was installed before on teardown.
    #
    # The trap bodies are PUSH-ONLY. Each does one `sink.signal(symbol)`, HUP's
    # also keeping the symbol in an ivar when no sink is routed, and the sink is a
    # {CLI::Shutdown} (or another object satisfying its `#signal` duck) whose body is a
    # single async-signal-safe `write(2)` -- see {Frontend::Ingress} for why that
    # one write, and nothing else, is the only thing a deferred trap may safely
    # do. No locks, no `Thread::Queue`, no fiber operations run in the trap:
    # reading the current sink is a plain ivar read, and the sink's `#signal` is
    # the pipe write.
    #
    # The sink is SWAPPABLE ({#route}): a chat installs the traps once for the
    # whole session, then points them at the fresh per-ask coordinator while a run
    # is in flight and back at a Null between asks. A signal with nothing routed
    # is dropped, which is exactly right -- there is no run to interrupt, and the
    # human who sent it can send it again. A hangup cannot be sent again, so one
    # that meets no sink is kept for the next.
    class Signals
      # OS signal name -> the {CLI::Shutdown} input symbol it maps to. INT and TERM
      # open a grace window (or promote a second time); QUIT skips the countdown
      # and interrupts at once. HUP is a closed terminal and ends like QUIT:
      # nobody is left to answer a countdown, and left at its default it kills
      # the process before any ensure closes the record. A hangup, a Ctrl-\ and
      # a second Ctrl-C therefore all end as the same `interrupted` record.
      MAP = { "INT" => :sigint, "TERM" => :sigterm, "HUP" => :sigquit, "QUIT" => :sigquit }.freeze

      # The absent-coordinator sink: between asks there is no run to stop, so a
      # signal is dropped. {Sink::Null}'s idiom -- the same `#signal` duck with
      # nothing behind it, so {#route} never needs a nil check.
      class Null
        def signal(_name) = self

        # Nothing is routed, so nothing a stop could reach.
        def ask_in_flight? = false
      end

      NULL = Null.new

      # The absent hangup listener, for the same reason {Null} is the absent sink.
      module NoHangup
        def self.hangup = self
      end

      # The convenience form, for a caller with no Signals instance of its own
      # yet. A caller that already holds one ({CLI::Conductor} must keep
      # routing ITS instance for the ask's duration) calls {#guarding} directly.
      #
      # @param sink [#signal] the initial routing target
      def self.guarding(sink: NULL, &block)
        new(sink:).guarding(&block)
      end

      # @param sink [#signal] the current routing target; defaults to {NULL}
      # @param map [Hash{String => Symbol}] which input each trapped signal sends; {MAP} by default
      def initialize(sink: NULL, map: MAP)
        @sink = sink
        @map = map
        @previous = {}
        @kept = nil
        @hangup = NoHangup
      end

      # Tell `listener` of every hangup, beside whatever sink is routed, for the block only.
      # A hangup kept before this began is told at once without being taken: the sink
      # still owes it its own hearing. Told twice when one lands between the two steps,
      # so the listener's `hangup` must be idempotent and trap-safe.
      #
      # @param listener [#hangup]
      def listening(listener)
        @hangup = listener
        listener.hangup unless @kept.nil?
        yield
      ensure
        @hangup = NoHangup
      end

      # Point the traps at a new sink. It is set before the kept hangup is read:
      # traps run on the main thread, as this does, so a HUP landing between the 2
      # goes to the new sink, and this swap neither loses nor repeats it.
      def route(sink)
        @sink = sink
        deliver_kept(sink) unless sink.equal?(NULL)
        self
      end

      # This object is itself a sink, which is how a producer that is not an OS
      # trap reaches the same place the traps do: `Frontend::Intake` routes
      # here once and never again, and every later {#route} redirects the rail
      # WITH the traps rather than beside them, so the two cannot drift.
      def signal(name)
        @sink.signal(name)
        self
      end

      # The sink's other answer, asked by `Frontend::Intake` before it lifts
      # a `/stop` line off the rail as a signal: a line lifted while nothing is
      # routed would be dropped here and never seen again, which is worse than
      # any prompt's refusal of it. Read without a lock, like the sink itself,
      # so the whole question stays safe in trap context.
      def ask_in_flight? = @sink.ask_in_flight?

      # Install INT/TERM/HUP/QUIT, capturing each prior handler for {#uninstall}. The
      # trap body reads @sink at delivery time, so a later {#route} redirects
      # already-installed traps without reinstalling.
      def install
        @map.each { |name, symbol| @previous[name] = Signal.trap(name, &trap_for(name, symbol)) }
        self
      end

      # Restore the handlers that were in force before {#install}. The teardown
      # order removes traps FIRST, then disposes the coordinator's pipe -- see
      # {Frontend::Ingress#signal}'s ordering asterisk.
      def uninstall
        @previous.each { |name, handler| Signal.trap(name, handler) }
        @previous = {}
        @kept = nil
        self
      end

      # {#install}, yield self, {#uninstall} -- even on a raise. Both {.guarding}
      # and {CLI::Conductor#guard} delegate here, so the ordering is written in
      # exactly one place.
      def guarding
        install
        yield self
      ensure
        uninstall
      end

      private

      def trap_for(name, symbol)
        name == "HUP" ? proc { hung_up(symbol) } : proc { @sink.signal(symbol) }
      end

      def hung_up(symbol)
        sink = @sink
        @kept = symbol if sink.equal?(NULL)
        @hangup.hangup
        sink.signal(symbol)
      end

      def deliver_kept(sink)
        kept = @kept
        @kept = nil
        sink.signal(kept) if kept
      end
    end
  end
end
