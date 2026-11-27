# frozen_string_literal: true

module Lain
  module Approval
    # What `auto` does with a judge's refusals: `off` applies a deny, `escalate_only` hands it down to the
    # asking rung.
    module DenialBreaker
      # One arm's answer to whether a judge's deny is handed down.
      class Unbroken
        def initialize(maps_deny:)
          @maps_deny = maps_deny
          freeze
        end

        def maps_deny? = @maps_deny
      end

      Off = Unbroken.new(maps_deny: false)
      EscalateOnly = Unbroken.new(maps_deny: true)

      # @param arm [Symbol, String] one of {CLI::Arms::JUDGE_DENIALS}
      # @return [Unbroken]
      # @raise [ArgumentError] on any other arm
      def self.for(arm)
        case arm.to_sym
        when :off then Off
        when :escalate_only then EscalateOnly
        else raise ArgumentError, "judge denials are off or escalate_only, not #{arm}"
        end
      end
    end
  end
end
