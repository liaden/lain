# frozen_string_literal: true

module Lain
  module Approval
    # A policy that changes under it, a mode flip's {Parked::PolicySwitch} or a leased worker's ladders, seen
    # by one agent: each call asks whichever ladder is in force with the agent's own cell seated on it.
    #
    # Seated per ladder and kept, so a flip back reuses the copy rather than rebuilding it, and the board's own
    # ladders are never touched.
    class Held
      # @param source [#current] the policy slot, whose `current` is the ladder in force
      # @param cell [Sensitivity::Bounds::Cell] the agent's bounds
      def initialize(source, cell)
        @source = source
        @cell = cell
        @seated = {}.compare_by_identity
        @lock = Mutex.new
        freeze
      end

      def call(effect, context) = rule(effect, context).allow?

      def rule(effect, context) = seated(@source.current).rule(effect, context)

      private

      def seated(policy)
        @lock.synchronize do
          @seated[policy] ||= Middleware::Gate::Callable.of(held_by_cell(policy))
        end
      end

      def held_by_cell(policy) = policy.respond_to?(:holding) ? policy.holding(@cell) : policy
    end
  end
end
