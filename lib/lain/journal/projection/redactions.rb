# frozen_string_literal: true

module Lain
  class Journal
    class Projection
      # How many regions a session masked and how many it released to the model. The `lain export`
      # command and the html footer both read these 2 counts, so they come from 1 fold and cannot
      # disagree.
      class Redactions < Projection
        REDACTIONS = %w[source_masked command_redacted search_redacted].freeze
        COUNTED = [*REDACTIONS, "read_released", "over_masked"].freeze

        # @return [Redactions]
        def self.unit = new({ masked: 0, released: 0, over_masked: 0, arms: {} })

        # @param record [Telemetry::Journalable, Telemetry::Untyped]
        # @return [Redactions] self for a record that counts toward neither
        def step(record)
          case record
          when Telemetry::SourceMasked, Telemetry::CommandRedacted, Telemetry::SearchRedacted
            tallied(record, masked: masked + record.regions)
          when Telemetry::OverMasked
            tallied(record, over_masked: over_masked + 1)
          when Telemetry::ReadReleased
            self.class.new(state.merge(released: released + record.regions))
          else self
          end
        end

        # @param other [Redactions]
        # @return [Redactions] the counts of both halves
        def combine(other)
          self.class.new({ masked: masked + other.masked, released: released + other.released,
                           over_masked: over_masked + other.over_masked,
                           arms: arms.merge(other.arms) { |_, mine, theirs| mine + theirs } })
        end

        # @return [Integer] regions masked as placeholders, the count the html footer shows
        def masked = state.fetch(:masked)

        # @return [Integer] tool results that held a span masked whole because a scan could not finish
        def over_masked = state.fetch(:over_masked)

        # @return [Integer] regions the model was shown in clear after a release
        def released = state.fetch(:released)

        # @return [Hash{String => Integer}] how many masking records name each detector arm
        def arms = state.fetch(:arms)

        private

        def tallied(record, **counts)
          named = record.arms.each_with_object(arms.dup) { |arm, by_arm| by_arm[arm] = by_arm.fetch(arm, 0) + 1 }
          self.class.new(state.merge(counts, arms: named))
        end
      end
    end
  end
end
