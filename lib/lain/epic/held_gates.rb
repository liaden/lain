# frozen_string_literal: true

module Lain
  module Epic
    # The gates waiting on a human, parked or held, folded once so the phone's agenda and the chat's
    # inbox list the same ones. Where a draft stands is {Signoff}'s; this adds what a listing needs
    # beside it: the question a gate's own wait journaled and when it was asked.
    #
    # It reads raw journal records as well as {Telemetry::Untyped}, because the asking time is a record's
    # `ts`, which {Telemetry.read} drops. A record without one dates a gate by nothing, which is the
    # state a chunked read of the same bytes would have too.
    class HeldGates < Journal::Projection
      # @!attribute [r] artifact_digest
      #   @return [String]
      # @!attribute [r] question
      #   @return [String, nil] what the gate's own wait asked; nil for a gate that journaled none
      # @!attribute [r] asked_at
      #   @return [Time, nil] its wait's time, else its earliest decision's
      Gate = Data.define(:artifact_digest, :epic_slug, :stage, :issue_id, :question, :asked_at)

      WAIT_TYPE = "park"
      private_constant :WAIT_TYPE

      # @return [HeldGates]
      def self.unit = new({ signoff: Signoff.unit, waits: {}, first: {} })

      # @param record [Hash, Telemetry::Journalable, Telemetry::Untyped]
      # @return [HeldGates] self for a record that is not a gate's
      # @raise [SignoffQueue::UnreadableRecord] for a gate_decision it cannot read
      def step(record)
        fields, at = fields_and_ts(record)
        case fields["type"]
        when SignoffQueue::JOURNAL_TYPE then decided(fields, at)
        when WAIT_TYPE then waited(fields, at)
        else self
        end
      end

      # @return [Array<Gate>] the parked gates, then the held ones
      def value = [*parked, *held]

      # @return [Array<Gate>] each draft a deferral parked and nothing has answered
      def parked = gates(:drafts)

      # @return [Array<Gate>] each draft a human held and nothing has answered
      def held = gates(:held)

      private

      def fields_and_ts(record)
        return [record, record["ts"]] if record.is_a?(Hash)

        [record.is_a?(Telemetry::Untyped) ? record.fields : record.to_journal, nil]
      end

      def decided(fields, at)
        signoff = state.fetch(:signoff).step(Telemetry::Untyped.new(fields: Journal.payload_of(fields)))
        key = address(fields, "artifact_digest")
        earliest = [state.fetch(:first)[key], moment(at)].compact.min
        first = earliest ? state.fetch(:first).merge(key => earliest) : state.fetch(:first)
        self.class.new(state.merge(signoff:, first:))
      end

      def waited(fields, at)
        return self unless fields["kind"] == "gate" && fields["deferred"] == true

        wait = { question: fields["summary"], at: moment(at) }
        self.class.new(state.merge(waits: state.fetch(:waits).merge(address(fields.fetch("subject"), "ref") => wait)))
      end

      def gates(listing)
        signoff = state.fetch(:signoff)
        signoff.state.keys.flat_map do |partition|
          signoff.view(partition, current: nil).public_send(listing).map { gate(partition, _1) }
        end
      end

      def gate(partition, digest)
        key = [digest.to_s, partition.epic_slug, partition.stage]
        wait = state.fetch(:waits)[key]
        Gate.new(artifact_digest: digest, epic_slug: partition.epic_slug, stage: partition.stage,
                 issue_id: partition.issue_id, question: wait&.fetch(:question),
                 asked_at: wait&.fetch(:at) || state.fetch(:first)[key])
      end

      def address(fields, digest) = [fields[digest], fields["epic_slug"], fields["stage"]].map { |part| -part.to_s }

      def moment(at) = at && Time.iso8601(at)
    end
  end
end
