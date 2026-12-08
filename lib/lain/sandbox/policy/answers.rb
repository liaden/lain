# frozen_string_literal: true

require "delegate"

module Lain
  module Sandbox
    class Policy
      # The asking rung of a sandboxed session. A human's answer is to what they were shown: it holds for that input,
      # that directory and that grant, checked again once it lands, and a plain yes keeps the grant.
      class Answers
        NAME = Approval::Escalation::Surfaces::NAME
        UNKEPT = "%<reason>s -- the grant was not kept: %<why>s"

        # The queue, holding the pending an ask settled, which says whether the yes was for this call alone.
        class Witness < SimpleDelegator
          # @return [Approval::Parked::Queue::Pending]
          attr_reader :pending

          # @return [Approval::Parked::Queue::Pending]
          def adjudicate(...) = @pending = super
        end
        private_constant :Witness

        # @return [Approval::Parked::Queue] the session's one queue
        attr_reader :queue

        # @param queue [Approval::Parked::Queue]
        # @param policy [Policy]
        def initialize(queue, policy:)
          @queue = queue
          @policy = policy
          freeze
        end

        # @return [String]
        def name = NAME

        # @param effect [Effect::ToolCall]
        # @param context [Object, nil] as the ladder threads it through
        # @return [Approval::Escalation::Ruling]
        def call(effect, context)
          return Approval::Escalation::Surfaces.new(queue).call(effect, context) unless @policy.bash?(effect)

          shown = @policy.shown(effect, context)
          witness = Witness.new(queue)
          ruling = Approval::Escalation::Surfaces.new(witness).call(effect, context)
          return ruling unless ruling.allow?

          held = @policy.unchanged(ruling, shown, effect, context)
          held.allow? && plain?(witness.pending) ? kept(held, shown.decided) : held
        end

        private

        def plain?(pending) = pending.human? && !(pending.once? || pending.network? || pending.unmasked?)

        # The human's yes is to this call whether or not the store can hold it for the next.
        def kept(ruling, decided)
          @policy.grant(decided.leave, CallContext.current) if decided.kept
          ruling
        rescue StandardError => e
          ruling.with(reason: format(UNKEPT, reason: ruling.reason, why: Policy.shown(e.message, most: SHOWN_ERROR)))
        end
      end
    end
  end
end
