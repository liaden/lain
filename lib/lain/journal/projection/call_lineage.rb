# frozen_string_literal: true

module Lain
  class Journal
    class Projection
      # Which lineage each tool call belongs to, for the readers that hold something per lineage. A call's start
      # names the spawn it ran in; a call no start placed is main's, since main's calls journal no start. A call
      # several children started counts for each, and a record naming no call counts for every lineage.
      #
      # The placing facts may sit in the other half of a split journal, so `combine` is associative and idempotent,
      # and an answer reads whatever the fold holds, in whatever order the records came.
      class CallLineage < Projection
        MAIN = "main"
        UNPLACED = "unplaced"
        EVERY = "every"

        # @param record [Telemetry::ToolCalled]
        # @return [String, nil] the lineage a start names, {UNPLACED} for one that carries a label and no spawn, nil
        #   for main's, which a tool call journals no spawn for
        def self.placing(record)
          return record.spawn unless record.spawn.empty?

          UNPLACED unless record.who.empty?
        end

        # @return [CallLineage]
        def self.unit = new({ starts: {}, turns: {}, placed: {} })

        # @param record [Telemetry::Journalable, Telemetry::Untyped]
        # @return [CallLineage] self for a record that places nothing
        def step(record)
          case record
          when Telemetry::ToolCalled then start(record)
          when Telemetry::ChildTurn then with_turn(record.digest, record.payload)
          when Telemetry::Park then parked(record)
          else self
          end
        end

        # @param id [String] a tool call id
        # @param lineage [String, nil] what {.placing} said of its start; nil for main's, which places nothing
        # @return [CallLineage]
        def with_start(id, lineage)
          known = starts.fetch(id, NO_LINEAGES)
          lineage.nil? || known.include?(lineage) ? self : moved(starts: starts.merge(id => [*known, lineage]))
        end

        # @param digest [String, nil]
        # @param body [Hash] a turn's payload, whose content holds the calls it made
        # @return [CallLineage]
        def with_turn(digest, body)
          ids = Array(body["content"]).select { _1.is_a?(Hash) && _1["type"] == "tool_use" }.map { _1["id"] }
          digest.nil? || ids.empty? ? self : moved(turns: turns.merge(digest => turns.fetch(digest, NO_LINEAGES) | ids))
        end

        # @param other [CallLineage]
        # @return [CallLineage]
        def combine(other)
          merged = starts.merge(other.starts) { |_, mine, theirs| mine | theirs }
          parked = placed_by.merge(other.placed_by) { |_, mine, theirs| mine | theirs }
          self.class.new(starts: merged, turns: turns.merge(other.turns) do |_, mine, theirs|
            mine | theirs
          end, placed: parked)
        end

        # @param id [String] a tool call id
        # @return [Array<String>] each lineage whose start named the call, in the order they did; none when no start did
        def starters(id) = starts.fetch(id, NO_LINEAGES)

        # @param id [String] a tool call id
        # @return [Array<String>] the lineages a record naming the call counts for
        def lineages_of(id)
          return [UNPLACED] if id.to_s.empty?

          starts.key?(id) ? starts.fetch(id) : [MAIN]
        end

        # @param call_id [String] the id of a call a park asked about
        # @return [Array<String>]
        def placed(call_id) = placed_by.fetch(call_id, [UNPLACED])

        # @param head [String, nil] a turn's digest
        # @return [String, nil] the one lineage that made the turn, {EVERY} when it cannot be told from the calls, nil
        #   when no record shows the turn
        def spawn_parent(head)
          ids = turns[head]
          return unless ids

          owners = ids.flat_map { lineages_of(_1) }.uniq
          owners.one? && owners != [UNPLACED] ? owners.first : EVERY
        end

        protected

        def starts = state.fetch(:starts)

        def turns = state.fetch(:turns)

        def placed_by = state.fetch(:placed)

        private

        NO_LINEAGES = [].freeze
        private_constant :NO_LINEAGES

        def moved(**changes) = self.class.new(state.merge(changes))

        def start(record)
          record.phase == "start" ? with_start(record.tool_use_id, self.class.placing(record)) : self
        end

        def parked(record)
          call = record.subject["call_id"]
          return self unless record.kind == "approval" && call

          lineage = record.spawn.to_s.then { _1.empty? ? MAIN : _1 }
          known = placed_by.fetch(call, NO_LINEAGES)
          known.include?(lineage) ? self : moved(placed: placed_by.merge(call => [*known, lineage]))
        end
      end
    end
  end
end
