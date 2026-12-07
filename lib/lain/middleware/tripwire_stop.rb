# frozen_string_literal: true

require "delegate"

module Lain
  module Middleware
    # Refuses every call from a requester the tripwire stopped, and holds a
    # paused main agent's calls for a human. It acts from the next call on: a
    # call already running when the tripwire tripped is left to finish.
    #
    # A paused call is handed down rather than refused, barred from automatic
    # approval, so the ladder's asking rung parks it whatever rung would have
    # approved it. Under `bypass`, or with nobody attending, no human can be
    # asked, so the call is refused here instead.
    #
    # A trip can land while a call is judged or parked, so {#over} reads the
    # standing again once the gate's ladder has approved it.
    #
    # It sits ahead of {RememberedDenials} for that one's reason: a refusal
    # here must reach calls the gate would never have asked about.
    class TripwireStop < Base
      RUNG = "tripwire"

      # The approval levels whose ladder ends in a rung that asks a human.
      ASKING = %i[ask auto].freeze

      STOPPED = "the tripwire stopped %<requester>s; a call already running when it tripped was left to finish, " \
                "and every call from the next call on is refused"
      PAUSED = "the tripwire paused the main agent after %<tripped>s tripped it, and no human approved this call; " \
               "a call already running when it tripped was left to finish. %<resume>s"
      RESUME = "To resume, switch approval to ask, and a human is asked about each of main's calls"
      UNATTENDED = "Nobody attends this session, so main's calls stay refused"
      MARKS_PAUSED = "the tripwire paused %<requester>s because it holds the marks %<marks>s, and no human approved " \
                     "this call. %<resume>s"
      MARKS_HELD = "%<requester>s holds the marks %<marks>s, so a human decides each of its calls"
      MARKS_SIGNAL = "marks_pause"
      HELD = "the tripwire paused the main agent after %<tripped>s tripped it, so a human decides each of its calls"

      # A run with no approval level asks nobody, so a pause there refuses.
      module NoMode
        def self.approval = Mode::Approval.for(:bypass)
      end

      # The context a paused call is judged in.
      class Paused < SimpleDelegator
        def automatic_approval_barred? = true
      end

      # The gate policy, read again once its ladder approves.
      class Rechecked
        def initialize(policy, layer)
          @policy = Gate::Callable.of(policy)
          @layer = layer
          freeze
        end

        def rule(effect, context)
          ruling = @policy.rule(effect, context)
          ruling.allow? ? @layer.rechecked(ruling, effect) : ruling
        end

        def call(effect, context) = rule(effect, context).allow?
      end

      # @param stops [#standing, #first_tripped] who the tripwire has stopped
      # @param journal [#<<] where each refusal lands as an `escalation` record
      # @param mode [#approval] the session's mode, read at each call because `/mode` flips it
      # @param attended [Boolean] whether a human is there to be asked at all
      def initialize(stops:, journal:, mode: NoMode, attended: true)
        @stops = stops
        @journal = journal
        @mode = mode
        @attended = attended
        super()
        freeze
      end

      def call(env, &app)
        effect = ::Lain::Sensitivity::Policy.unwrapped(env.fetch(:effect))
        return downstream(env, &app) unless effect.tool_call?

        requester = Telemetry::Escalation.requester_of(env.call_context)
        reading = read(requester, env.call_context, observing: true)
        return downstream(env, &app) if reading.standing == Tripwire::Stops::FREE
        return downstream(paused(env, requester, reading), &app).merge(context: env[:context]) if held?(reading)

        env.merge(result: Tool::Result.error(told(refusal(effect, requester, reading), effect)))
      end

      # @param policy [#rule, #call] what the gate asks, whose approve is read again here
      # @return [Rechecked]
      def over(policy) = Rechecked.new(policy, self)

      # @param ruling [Approval::Escalation::Ruling] the ladder's approve
      # @param effect [Effect::ToolCall] the call it approved
      # @return [Approval::Escalation::Ruling] it, or a refusal if the requester stands stopped,
      #   or paused with no human behind the approve
      def rechecked(ruling, effect)
        requester = Telemetry::Escalation.requester_of
        reading = read(requester, CallContext.current)
        standing = reading.standing
        return ruling if standing == Tripwire::Stops::FREE || (standing == Tripwire::Stops::PAUSED && ruling.human?)

        refusal(effect, requester, reading)
      end

      private

      Reading = Data.define(:standing, :marks)
      private_constant :Reading

      def held?(reading)
        reading.standing == Tripwire::Stops::PAUSED && @attended && ASKING.include?(@mode.approval.name)
      end

      # One read of the stops, so a trip landing during it cannot answer a mix of before and after. Marks pause only
      # where the stop arm is on: with the stops None the arm is observe, which journals what would have paused.
      def read(requester, call, observing: false)
        standing = @stops.standing(requester)
        return Reading.new(standing, nil) unless standing == Tripwire::Stops::FREE

        pausing = Tripwire::Response.at_least?(call.marks, :paused)
        return observe(requester, call, observing) if pausing && Tripwire::Stops::None.equal?(@stops)

        pausing ? Reading.new(Tripwire::Stops::PAUSED, Tripwire::Response.named(call.marks, call.marked)) : free
      end

      def free = Reading.new(Tripwire::Stops::FREE, nil)

      # Journaled by the call alone: the recheck of an approved call reads the same marks again.
      def observe(requester, call, observing)
        return free unless observing

        evidence = call.marks.map { |name| { "mark" => name.to_s, **held_of(call.marked[name]) } }
        @journal << Telemetry::Tripwire.new(requester:, signal: MARKS_SIGNAL, weight: MARKS_SIGNAL, score: 0,
                                            stop: Tripwire::Rules::WOULD_STOP, evidence:)
        free
      end

      def held_of(held) = held ? { "kind" => held.kind, "subject" => held.subject, "at" => held.at }.compact : {}

      def paused(env, requester, reading)
        effect = env.fetch(:effect)
        why = reading.marks ? format(MARKS_HELD, requester:, marks: reading.marks) : format(HELD, tripped:)
        noted = Approval::Escalation::Noted.new(env[:context] || Session::Null.instance,
                                                Approval::Parked::Queue::Reason.own(why))
        env.merge(effect: effect.approval? ? effect : Effect::Approval.new(effect:), context: Paused.new(noted))
      end

      def refusal(effect, requester, reading)
        standing = reading.standing
        resume = @attended ? RESUME : UNATTENDED
        because = if standing == Tripwire::Stops::STOPPED then format(STOPPED, requester:)
                  elsif reading.marks then format(MARKS_PAUSED, requester:, marks: reading.marks, resume:)
                  else format(PAUSED, tripped:, resume:)
                  end
        liftable = @attended && standing == Tripwire::Stops::PAUSED
        Approval::Escalation::Ruling.deny(rung: RUNG, because:, final: true, liftable:).tap do |ruling|
          Telemetry::Escalation.write(@journal, ruling, effect, requester:)
        end
      end

      # In the gate's own words for the same ruling.
      def told(ruling, effect)
        format(ruling.liftable? ? Gate::LIFTABLE : Gate::FINAL, name: effect.name.inspect, because: ruling.told)
      end

      def tripped = @stops.first_tripped
    end
  end
end
