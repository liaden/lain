# frozen_string_literal: true

module Lain
  class Response
    # Why a reply is not an answer, read off the response itself so the pane, the
    # exit status, a subagent's parent and the agent's own record all say the
    # same words. The reasons are root-qualified because {Agent::StopReason}
    # shadows the wire enum inside that class, where this table used to live.
    #
    # The malformed messages name the journal record rather than one shape of
    # failure, because `Telemetry::MalformedResponse#kind` is where a second shape
    # would go, and the record is what carries the evidence.
    Failure = Data.define(:stop_reason, :message) do
      # A malformed turn's text is the raw envelope the provider refused, so
      # printing it as the answer would present the failure as the result.
      def withholds_text? = stop_reason == ::Lain::StopReason::MALFORMED
    end

    Failure::MESSAGES = { ::Lain::StopReason::MAX_TOKENS => "model hit max_tokens before finishing",
                          ::Lain::StopReason::CONTEXT_FULL => "the reply filled the context window before the " \
                                                              "model finished",
                          ::Lain::StopReason::REFUSAL => "model refused to continue",
                          ::Lain::StopReason::TRUNCATED => "truncated stream: the connection ended before the model " \
                                                           "finished (see its truncated_stream journal record)",
                          ::Lain::StopReason::UNKNOWN => "unrecognized stop_reason from provider" }.freeze

    # Malformed has no entry above: its message depends on the decoder's kind
    # and the text. A provider fires it for a tool call written as prose AND for a turn
    # that said nothing at all; the text is what tells them apart.
    Failure::PROSE_CALL = "malformed response from model: a tool call written " \
                          "as prose, not an answer (see its malformed_response journal record)"
    Failure::SILENT = "malformed response from model: it said nothing at all, " \
                      "not an answer (see its malformed_response journal record)"
    Failure::BAD_ARGUMENTS = "malformed response from model: a tool call's arguments were not a JSON object, " \
                             "so none of the turn's calls were run"
    Failure::UNUSABLE_CALL = "malformed response from model: a tool call had no name or no id, " \
                             "so none of the turn's calls were run"

    Failure::DUPLICATE_CALL = "malformed response from model: two tool calls shared one id, " \
                              "so none of the turn's calls were run"

    # The kinds that name their own reading, whatever text the reply carries.
    Failure::BY_KIND = { unparsable_tool_arguments: Failure::BAD_ARGUMENTS,
                         unusable_tool_call: Failure::UNUSABLE_CALL,
                         duplicate_tool_call: Failure::DUPLICATE_CALL }.freeze
  end
end
