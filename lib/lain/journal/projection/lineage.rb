# frozen_string_literal: true

module Lain
  class Journal
    class Projection
      # Which message records belong to each spawn, and which of them ended it. A spawn's lineage
      # is the spawn and every {Telemetry::Message} whose `from`, `to` or `causal_parents` names a
      # record already in it, so it reads off the records' own fields with no Store.
      #
      # Membership grows by a record's own digest only. A spawn's causal parent is the parent's
      # head, and absorbing it would pull the parent's whole chain into the lineage.
      #
      # It declares no `combine`: a record joins a lineage through one that landed before it, so
      # two halves folded apart lose every link that crosses the cut.
      class Lineage < Projection
        # One spawn's lineage.
        #
        # @!attribute [r] records
        #   @return [Array<Telemetry::Message>] the spawn first, then each member in the order it landed
        # @!attribute [r] completions
        #   @return [Array<String>] the digests of the members that ended the spawn
        # @!attribute [r] state
        #   @return [Symbol] the spawn's state in {Tools::Subagent::SpawnMoves::TABLE}
        Followed = Data.define(:records, :completions, :state) do
          # @return [Boolean] whether a member ended the spawn
          def complete? = completions.any?

          # @param record [Telemetry::Message]
          # @param spawn [String] the digest of the spawn this lineage follows
          # @return [Followed]
          def with(record, spawn) = after(record, spawn).first

          # A member moves only the spawn it cites, so a grandchild's completion, which chains to
          # the child through the grandchild's spawn, does not end the child. A move the table
          # refuses keeps the record as a member and the state as it was.
          #
          # @param record [Telemetry::Message]
          # @param spawn [String] the digest of the spawn this lineage follows
          # @return [Array(Followed, TransitionTable::IllegalMove), Array(Followed, nil)] the lineage
          #   after the record, and the move the table refused, if it refused one
          def after(record, spawn)
            event = Tools::Subagent::SpawnMoves.event_of(record) if Tools::Subagent::SpawnMoves.moves?(record, spawn)
            return [joined(record, state), nil] if event.nil?
            return [joined(record, state), refusal(spawn, event, record)] unless TABLE.legal?(state, event)

            [joined(record, TABLE.move(state, event)), nil]
          end

          private

          def joined(record, to)
            ends = to != state && ENDED.include?(to)
            Followed.new(records: [*records, record], completions: [*completions, *(record.digest if ends)],
                         state: to)
          end

          def refusal(spawn, event, record)
            TransitionTable::IllegalMove.new(state:, event:, subject: spawn, at: record.digest)
          end
        end

        TABLE = Tools::Subagent::SpawnMoves::TABLE
        ENDED = (TABLE.states - TABLE.edges.map(&:first)).freeze
        private_constant :TABLE, :ENDED
        NOT_FOLLOWED = Followed.new(records: [], completions: [], state: TABLE.initial)
        NO_SPAWNS = [].freeze

        # @param strict [Boolean] raise a move the table refuses, for a reader holding the whole file
        # @return [Lineage]
        def self.unit(strict: false) = new({ lineages: {}, owners: {}, illegal: [], strict: })

        # @param records [Enumerable<Telemetry::Journalable, Telemetry::Untyped>]
        # @param strict [Boolean] raise a move the table refuses, for a reader holding the whole file
        # @return [Lineage]
        # @raise [TransitionTable::IllegalMove] when strict, at the first refused move
        def self.over(records, strict: false) = unit(strict:).over(records)

        # Only the lineages a record joins are rebuilt; every other one is carried over as the same
        # frozen value, and which ones it joins is read off the owners index, never by scanning spawns.
        # A record already in that index is a redelivery, and moves nothing.
        #
        # @param record [Telemetry::Journalable, Telemetry::Untyped]
        # @return [Lineage] self for a record that joins no lineage
        # @raise [TransitionTable::IllegalMove] when strict, on a move the table refuses
        def step(record)
          return self unless record.is_a?(Telemetry::Message)
          return self if owners.key?(record.digest)

          spawns = joined(record)
          return self if spawns.empty?

          moved(record, spawns.to_h { |spawn| [spawn, self[spawn].after(record, spawn)] })
        end

        # @return [Hash{String=>Followed}] each spawn's lineage by the spawn's digest
        def value = lineages

        # @return [Array<TransitionTable::IllegalMove>] each move the table refused, in arrival order
        def illegal = state.fetch(:illegal)

        # @param spawn [String] a spawn's digest
        # @return [Followed] {NOT_FOLLOWED} for a spawn never seen
        def [](spawn) = lineages.fetch(spawn, NOT_FOLLOWED)

        # @param spawn [String] a spawn's digest
        # @param digest [String] the record asked about, by its content address
        # @return [Boolean] whether the record is in the spawn's lineage
        def member?(spawn, digest) = spawns_owning(digest).include?(spawn)

        # @param digest [String] the member that may have ended a spawn, by its content address
        # @yieldparam digest [String] when no spawn's lineage ends with it
        # @return [String] the digest of the spawn the member ended, or what the block answers
        def completing(digest)
          spawns_owning(digest).find(-> { yield digest }) { |spawn| self[spawn].completions.include?(digest) }
        end

        private

        def lineages = state.fetch(:lineages)

        def owners = state.fetch(:owners)

        def strict? = state.fetch(:strict)

        def moved(record, after)
          refused = after.values.filter_map(&:last)
          raise refused.first if strict? && refused.any?

          self.class.new(lineages: lineages.merge(after.transform_values(&:first)),
                         owners: owners.merge(record.digest => after.keys),
                         illegal: [*illegal, *refused], strict: strict?)
        end

        def spawns_owning(digest) = owners.fetch(digest, NO_SPAWNS)

        def joined(record)
          own = record.kind == :spawn ? [record.digest] : []
          cited = [record.digest, record.from, record.to, *record.causal_parents].compact
          (own + cited.flat_map { |digest| spawns_owning(digest) }).uniq
        end
      end
    end
  end
end
