# frozen_string_literal: true

module Lain
  module Telemetry
    Escalation = Data.define(:tool, :tool_use_id, :requester, :rule, :ruling)

    # The one `escalation` journal record, whichever rung or middleware ruled.
    # Beside {Approval::Escalation}, so call sites inside Approval root-qualify it.
    class Escalation
      include Journalable

      # Evidence about a call must never cost the call: some writers sit above
      # the interpreter, with nothing below to turn an exception into a result.
      #
      # @param journal [#<<] where the record goes
      # @param ruling [Approval::Escalation::Ruling]
      # @param effect [Effect::ToolCall]
      # @param requester [String] who the record names; the call being made names it by default
      # @param extra [Hash] further fields; nil values are left off. Any
      #   `input_digest` given is replaced by the digest of the effect's input,
      #   so a replay can tell which bytes were ruled on.
      # @return [void]
      def self.write(journal, ruling, effect, requester: requester_of, **extra)
        record = new(tool: effect.name, tool_use_id: effect.tool_use_id,
                     requester:, rule: ruling.rule, ruling:)
        extra = { **extra, input_digest: Effect.input_digest(effect.input) }
        journal << record.to_journal.merge(extra.compact.transform_keys(&:to_s)).merge(ruling.record)
        nil
      rescue StandardError
        nil
      end

      # @param call [CallContext] the call asked about; the one the tool runner is inside by default
      # @return [String] the name of the call's origin, because a record keeps a String and not the value
      def self.requester_of(call = CallContext.current) = call.origin.name

      # `tool_use_id` rides beside the name because parallel calls of one tool are in flight together.
      def to_journal
        { "type" => journal_type, "tool" => tool, "tool_use_id" => tool_use_id,
          "requester" => requester, "rule" => rule }.compact
      end
    end
  end
end
