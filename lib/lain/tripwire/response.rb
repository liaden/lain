# frozen_string_literal: true

module Lain
  module Tripwire
    # What a lineage's marks call for, as a function of the set alone, so more marks can never lower it. No single
    # mark pauses: a pause needs 2 that together read as a secret on its way out. `stopped` is the {Stops}' own
    # word for a requester it has stopped, and the marks never reach it.
    module Response
      ORDER = %i[free human_only paused stopped].freeze

      # A set, not a sequence: a write to a run-later file pauses with a foreign target whichever came first.
      PAUSING = [%i[touched_secret leave_refused], %i[touched_secret foreign_target],
                 %i[host_run_write foreign_target]].freeze

      # @param marks [#each, Hash] the mark names a lineage holds, or the Hash {Marks#for} answers
      # @return [Symbol] a member of {ORDER}
      # @raise [ArgumentError] for a name that is no mark
      def self.of(marks)
        held = (marks.is_a?(Hash) ? marks.keys : marks.to_a).to_set(&:to_sym)
        unknown = held - Marks::NAMES
        raise ArgumentError, "no response for the marks #{unknown.to_a.inspect}" unless unknown.empty?

        return :paused if PAUSING.any? { held.superset?(_1.to_set) }

        held.include?(:touched_secret) ? :human_only : :free
      end

      # @param marks [#map] the names a call holds
      # @param marked [Hash{Symbol=>Marks::Held}] what set each, where it is known
      # @return [String] each mark with the record that set it: its kind, its subject quoted, and when
      def self.named(marks, marked)
        marks.map { |name| marked[name] ? "#{name} (#{account(marked[name])})" : name.to_s }.join(", ")
      end

      def self.account(held)
        "#{held.kind} #{Sandbox::Policy.shown(held.subject)}#{" at #{held.at}" if held.at}"
      end
      private_class_method :account

      # @param marks [#each, Hash] as {.of}
      # @param level [Symbol] a member of {ORDER}
      # @return [Boolean] whether the marks call for this response or a stronger one
      # @raise [ArgumentError] for a level that is none of {ORDER}
      def self.at_least?(marks, level)
        floor = ORDER.index(level) or raise ArgumentError, "no response level #{level.inspect}"
        ORDER.index(of(marks)) >= floor
      end
    end
  end
end
