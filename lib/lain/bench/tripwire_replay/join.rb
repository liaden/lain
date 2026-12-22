# frozen_string_literal: true

module Lain
  module Bench
    class TripwireReplay
      # Which tool_use block each record about a call belongs to. A provider that mints its own ids
      # (Ollama's `ollama-tool-<index>`) repeats them in every turn and every child's turn, so the
      # provider's id says nothing; the `call_id` the journal stamps does. It is minted from the turn
      # holding the block and the block's position, so the id of each block is recomputed here and a
      # record is placed by the id it carries.
      class Join
        # A tool_use block, and whether a child's turn carried it.
        Block = Data.define(:block, :child)

        # One call's share of the records: its id, its block (nil when none was written), and its
        # records in journal order.
        Share = Data.define(:id, :block, :records)

        # @param records [Array<Hash>] one session file's, in journal order, each naming its call by `call_id`
        def initialize(records)
          @records = records
          @blocks = blocks
        end

        # @return [Array<Share>] one per gated call, in the order each was first ruled
        def shares
          @records.select { _1["call_id"] }.group_by { _1["call_id"] }
                  .select { |_, said| said.any? { Call::GATED.include?(_1["type"]) } }
                  .map { |id, said| Share.new(id:, block: @blocks[id], records: said) }
        end

        private

        def blocks
          @records.each_with_object({}) do |record, found|
            content, child = carried(record)
            tool_uses = Array(content).select { _1.is_a?(Hash) && _1["type"] == "tool_use" }
            tool_uses.each_with_index do |block, index|
              found[CallContext.mint(turn: record["digest"], index:, tool_use_id: block["id"]).call_id] =
                Block.new(block:, child:)
            end
          end
        end

        def carried(record)
          case record["type"]
          when SessionRecord::TURN_TYPE then [record["content"], false]
          when SessionRecord::CHILD_TURN_TYPE then [record.dig("payload", "content"), true]
          end
        end
      end
    end
  end
end
