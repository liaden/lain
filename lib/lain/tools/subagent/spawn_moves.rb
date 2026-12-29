# frozen_string_literal: true

module Lain
  module Tools
    class Subagent < Tool
      # A spawn's lifecycle, read off the records its writers already put down:
      # the :spawn sets the initial state, and each lifecycle :message citing
      # it is one move. A one-shot's :spawn carries no `launched` mark, so the
      # table starts there whatever the record says.
      module SpawnMoves
        TABLE = TransitionTable.declare(initial: :launched) do
          %i[launched paused].each do |from|
            state(from) do
              event :settled, transitions_to: :settled
              event :answered, transitions_to: :answered
              event :stopped, transitions_to: :stopped
              event :limited, transitions_to: :paused
              event :raised, transitions_to: :failed
            end
          end
          state(:settled) do
            event :stopped, transitions_to: :stopped
            # the settled note's own write raised
            event :raised, transitions_to: :failed
          end
          state(:answered)
          state(:stopped)
          state(:failed)
        end

        EVENT_BY_MARK = { settled: :settled, paused: :limited, failed: :raised }.freeze
        private_constant :EVENT_BY_MARK

        # An ending_not_recorded names an ending that either landed already or
        # was lost, and no rebuild reads it, so it moves nothing.
        #
        # @param record [Telemetry::Message, Ext::Event]
        # @return [Symbol, nil] the table event the record is, nil for none
        def self.event_of(record)
          return nil if record.is_a?(Lineage::EndingNotRecorded)

          lifecycle = StatusFeed::SpawnLifecycle.new(record)
          return EVENT_BY_MARK[lifecycle.mark] unless lifecycle.mark == :stopped

          lifecycle.finished? ? :answered : :stopped
        end

        # Cited anywhere in the parents, never by position: they are a sorted
        # set, so the spawn may sort after the child's head. A nested spawn's
        # marks cite that spawn, not this one, and a resume's :spawn is a
        # spawn, not a move.
        #
        # @param record [Telemetry::Message, Ext::Event]
        # @param spawn_digest [String]
        # @return [Boolean]
        def self.moves?(record, spawn_digest)
          record.kind == :message && record.causal_parents.include?(spawn_digest) && !event_of(record).nil?
        end
      end
    end
  end
end
