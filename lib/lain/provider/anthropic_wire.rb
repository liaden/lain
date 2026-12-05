# frozen_string_literal: true

require "json"
require "time"

module Lain
  class Provider
    # `AnthropicEncoding`'s counterpart on the wire side, for the backend that
    # speaks the Anthropic Messages API over the vendored Faraday transport:
    # {Provider::Anthropic} (api.anthropic.com). It stays a module rather than
    # collapsing into that class because the split it draws is the one below --
    # neutral kwargs against actual bytes -- and the oracle reads the kwargs
    # half.
    #
    # The split between the two modules is the split between the neutral kwargs
    # and the actual bytes. `AnthropicEncoding#encode` produces the SDK's
    # `system_:` kwargs so the dry differential can byte-compare it against the
    # official-SDK oracle, which is why the wire rewrite does NOT live there --
    # the oracles include that module and must keep seeing kwargs.
    #
    # It deliberately does NOT own `#complete` or `#dispatch`. A shared
    # `#complete` would have to reconcile which error arms each backend rescues,
    # and those arms are the loud part: they stay written out, per backend,
    # where a missing one is visible.
    module AnthropicWire
      # Which reset header feeds faraday-retry's backoff. Both endpoints return
      # several `anthropic-ratelimit-*-reset` headers as RFC3339 timestamps;
      # token limits bind first on large agentic prompts, so the tokens reset is
      # the default until a live 429 confirms otherwise.
      #
      # Confirming it against a live 429 is still owed: this transport carries
      # ordinary chat traffic, so a wrong header throttles -- or fails to
      # throttle -- real conversations rather than only `bench record` runs.
      RATE_LIMIT_RESET_HEADER = "anthropic-ratelimit-tokens-reset"

      NUMERIC_SECONDS = /\A\d+(\.\d+)?\z/

      # faraday-retry's default header parser understands only seconds or an
      # RFC2822 date. The reset headers are RFC3339 and `retry-after` is plain
      # seconds, so one parser must handle both: a bare number is seconds,
      # anything else is a timestamp turned into seconds-from-now (never
      # negative). nil for anything unparseable, which is faraday-retry's own
      # signal to fall back to its schedule rather than raise inside the retry.
      RESET_HEADER_PARSER = lambda do |value|
        string = value.to_s
        return if string.empty?
        return string.to_f if string.match?(NUMERIC_SECONDS)

        [Time.iso8601(string) - Time.now, 0.0].max
      rescue ArgumentError
        nil
      end

      private

      # Both backends' `#build_config` differ in credentials and envelope; the
      # backoff policy is the part they share.
      def apply_rate_limit_backoff(config)
        config.rate_limit_reset_header = RATE_LIMIT_RESET_HEADER
        config.header_parser_block = RESET_HEADER_PARSER
        config
      end

      # The wire body: encode's `system_` kwarg becomes `system`, and `stream` is
      # added as the top-level field the SDK expressed by method choice instead.
      def wire_payload(request)
        payload = encode(request)
        payload[:system] = payload.delete(:system_) if payload.key?(:system_)
        payload[:stream] = request.stream
        payload
      end

      # The FULL, ordered block list with every extended-thinking signature
      # intact -- never the SDK's or RubyLLM's flattened text.
      def build_response(assembled)
        blocks = assembled.content.map { |block| parsed_input(block) }
        defect = blocks.filter_map { |block| call_defect(block) }.first
        defect = nil if cut?(assembled)
        Response.new(id: Plain.scrub(assembled.id), model: Plain.scrub(assembled.model),
                     content: settled(blocks), stop_reason: defect ? StopReason::MALFORMED : assembled.stop_reason,
                     usage: Usage.from_anthropic_wire(assembled.usage), raw: assembled,
                     stop_details: Plain.scrub(assembled.stop_details), malformed: defect)
      end

      # Calls go whenever any one is bad: a call left on the Timeline with no
      # result is sent back to the model unanswered.
      def settled(blocks)
        kept = blocks.any? { |block| call_defect(block) } ? blocks.reject { |block| tool_use?(block) } : blocks
        kept.map { |block| scrubbed(block) }
      end

      # A turn cut at the token ceiling is continued, so a call cut with it is
      # dropped and the turn keeps its stop reason rather than reading as malformed.
      def cut?(assembled) = assembled.stop_reason.to_s == "max_tokens"

      # The Timeline is canonical and refuses what Plain.plain? refuses, so every
      # field is repaired on the way in; a call's input is judged by #call_defect instead.
      def scrubbed(block)
        return Plain.scrub(block) unless tool_use?(block)

        block.to_h { |key, value| [key, key == "input" ? value : Plain.scrub(value)] }
      end

      def tool_use?(block) = block.is_a?(Hash) && block["type"] == "tool_use"

      # A max_tokens cut leaves an input String the assembler could not parse.
      def call_defect(block)
        return unless tool_use?(block)
        return :unusable_tool_call unless named?(block["name"]) && named?(block["id"])

        :unparsable_tool_arguments unless block["input"].is_a?(Hash) && Plain.plain?(block["input"])
      end

      def named?(value) = value.is_a?(String) && value.valid_encoding? && !Blankness.blank?(value)

      # The Response#tool_uses contract is a parsed Hash. A String the assembler
      # could not parse stays one, which #call_defect then refuses.
      def parsed_input(block)
        return block unless tool_use?(block) && block["input"].is_a?(String)

        block.merge("input" => JSON.parse(block["input"]))
      rescue JSON::ParserError
        block
      end
    end
  end
end
