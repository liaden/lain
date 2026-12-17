# frozen_string_literal: true

module Lain
  module Bench
    class TripwireReplay
      # What a replay's ledger journals into: the records, as a reader parses them, never written.
      class Capture
        attr_reader :records

        def initialize
          @records = []
        end

        def record(entry)
          @records << Journal.parse(Journal.hash_of(entry))
          self
        end

        alias << record
      end
    end
  end
end
