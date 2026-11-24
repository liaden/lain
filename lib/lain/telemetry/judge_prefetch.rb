# frozen_string_literal: true

module Lain
  module Telemetry
    module Carriers
      # `used` is a real boolean for the reason {ConsolidationLineage}'s `wrote` is: `presence:` would reject the
      # `false` that a wasted prefetch carries.
      class JudgePrefetch < Declarative::Carrier
        attribute :call, :lain_interned
        attribute :used
        validates :used, inclusion: { in: [true, false], message: "must be true or false, got %<value>s" }
      end
    end

    JudgePrefetch = Data.define(:call, :used)

    # A judge request started ahead of its call's turn, and whether the call's turn took its verdict. A request
    # the turn never used is judge spend that bought nothing, so these are what a reader counts it from.
    class JudgePrefetch
      include Journalable

      # @param call [String] the call as `JudgeRuled` names it
      # @param used [Boolean] whether the call was settled on the prefetched verdict
      def initialize(call:, used:) = super(**Carriers::JudgePrefetch.settle!(call:, used:))
    end
  end
end
