# frozen_string_literal: true

module Lain
  class StatusFeed
    # The {Telemetry::EgressRefused::Flagged} records the human has not looked at yet. Read from the
    # tee's thread and cleared from the one that typed `/egress`, hence the lock.
    class EgressFlags
      def initialize
        @flags = [].freeze
        @lock = Mutex.new
      end

      # @param event [Object] any journal record; only a flag is kept
      # @return [void]
      def observe(event)
        @lock.synchronize { @flags = [*@flags, event].freeze } if event.is_a?(Telemetry::EgressRefused::Flagged)
      end

      # @return [Array<Telemetry::EgressRefused::Flagged>] frozen
      def to_a = @flags

      # @return [Array<Telemetry::EgressRefused::Flagged>] what was held, which is now empty
      def take = @lock.synchronize { @flags.tap { @flags = [].freeze } }
    end
  end
end
