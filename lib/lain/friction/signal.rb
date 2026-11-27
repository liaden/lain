# frozen_string_literal: true

module Lain
  module Friction
    # One detected friction finding as a value: what kind, about which subject,
    # and the digests that back it. {Report} renders prose from the same
    # findings; this is the part a program can key on.
    #
    # `subject` is the tool name for a rephrase_loop or tool_steering signal
    # (a rephrase_loop's is "unknown" when the retried tool cannot be
    # recovered from the journal) and nil for the other kinds.
    Signal = Data.define(:kind, :subject, :evidence) do
      def initialize(kind:, subject:, evidence:)
        raise ArgumentError, "unknown signal kind #{kind.inspect}" unless Signal::KINDS.include?(kind)

        super(kind:, subject: subject&.then { -_1.to_s }, evidence: evidence.map { -_1.to_s }.freeze)
      end

      def key = subject ? "#{kind}:#{subject}" : kind.to_s
    end

    class Signal
      KINDS = %i[rephrase_loop tool_steering cache_rewrites cache_waste unbacked_claim].freeze
    end
  end
end
