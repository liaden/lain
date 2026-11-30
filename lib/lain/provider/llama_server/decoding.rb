# frozen_string_literal: true

module Lain
  class Provider
    class LlamaServer < Provider
      # The `/v1/chat/completions` body -> neutral {Lain::Response} decoding.
      # Whole bodies and bodies assembled from a stream converge here, so the two
      # paths cannot read a reply differently.
      #
      # Unlike the Ollama arm, tool calls arrive structured with their own ids
      # and the model's tool markup is not repaired: a turn whose text carries
      # markup is read as the server wrote it.
      #
      # The journal is an argument rather than something read off `self`,
      # because {Provider::Reassembly} includes this with no session record.
      module Decoding
        # The reasons {Agent::LoopMachine} settles a run on as an answer; a
        # silent turn may not reach one whatever the wire spelled.
        SETTLES_AS_ANSWER = [StopReason::END_TURN, StopReason::STOP_SEQUENCE].freeze

        private

        # `ceiling` is the max_tokens the request sent, which is what tells a
        # spent cap from a full window: both arrive as finish_reason "length".
        # A body of the wrong shape decodes as the empty one: a server's reply
        # is data, and nothing here may raise on it.
        def build_response(body, ceiling, journal)
          choice = choice_of(body)
          message = hash_or_empty(choice["message"])
          calls, defect = decode_calls(message)
          silent = said_nothing?(message)
          model = clean_text(body["model"])
          response = Response.new(id: clean_text(body["id"]), model:, content: decode_content(message, calls),
                                  stop_reason: decode_stop_reason(choice, message, defect, body, ceiling),
                                  usage: build_usage(body), raw: body, malformed: defect || (:empty_answer if silent))
          journal << Telemetry::MalformedResponse.new(kind: :empty_answer, model:) if silent
          response
        end

        def choice_of(body)
          choices = body["choices"]
          choices.is_a?(Array) ? hash_or_empty(choices.first) : {}
        end

        def hash_or_empty(value) = value.is_a?(Hash) ? value : {}

        def calls_of(message) = message["tool_calls"].is_a?(Array) ? message["tool_calls"] : []

        # A String that is not valid UTF-8 cannot be canonicalized, and the
        # Timeline is canonical, so what a model said is scrubbed on the way in.
        def clean_text(value) = value.is_a?(String) ? value.dup.force_encoding(::Encoding::UTF_8).scrub("\uFFFD") : nil

        def text_of(message, key) = clean_text(message[key])

        # Reasoning counts as speech: a model that only thought has not been silent.
        def said_nothing?(message)
          calls_of(message).empty? && Blankness.blank?(text_of(message, "content")) &&
            Blankness.blank?(text_of(message, "reasoning_content"))
        end

        # Every call of the turn as a tool_use block, or none and the kind of
        # the first defect. One bad call takes the turn's others with it: a
        # malformed turn runs nothing, and a call left in the Timeline with no
        # result would be sent back to the model unanswered. Each call's
        # arguments are parsed once, here.
        # @return [Array(Array<Hash>, Symbol, nil)]
        def decode_calls(message)
          calls = calls_of(message)
          return [[], :unusable_tool_call] unless calls.all? { |call| shaped?(call) }
          return [[], :duplicate_tool_call] if calls.map { |call| call["id"] }.uniq.size < calls.size

          inputs = calls.map { |call| arguments_of(call) }
          return [[], :unparsable_tool_arguments] if inputs.any?(&:nil?)

          [calls.zip(inputs).map { |call, input| tool_use_block(call, input) }, nil]
        end

        # A tool_use block needs a String name and a non-empty String id: the
        # runner pairs each result to its call by that id.
        def shaped?(call)
          function = call.is_a?(Hash) ? call["function"] : nil
          function.is_a?(Hash) && named?(function["name"]) && named?(call["id"])
        end

        def named?(value) = value.is_a?(String) && value.valid_encoding? && !Blankness.blank?(value)

        # Reasoning first, then visible text, then the calls, as the Ollama arm
        # orders a mixed turn.
        def decode_content(message, calls)
          reasoning = text_of(message, "reasoning_content")
          text = text_of(message, "content")
          blocks = []
          blocks << { "type" => "thinking", "thinking" => reasoning } unless Blankness.blank?(reasoning)
          blocks << { "type" => "text", "text" => text } unless Blankness.blank?(text)
          blocks + calls
        end

        def tool_use_block(call, input)
          { "type" => "tool_use", "id" => call["id"], "name" => call.dig("function", "name"), "input" => input }
        end

        # The call's input as a Hash, or nil when it is not a plain object. A
        # call with no arguments is `{}`; a server may send an empty String for
        # it. Anything that parses to a non-object (5, [1], null), or holds a
        # value the Timeline cannot carry, is as unusable as bad JSON.
        def arguments_of(call)
          raw = call.dig("function", "arguments")
          parsed = raw.is_a?(String) ? parse_object(raw) : raw
          parsed = {} if parsed.nil? && !raw.is_a?(String)
          parsed if parsed.is_a?(Hash) && plain?(parsed)
        end

        def parse_object(text)
          Blankness.blank?(text) ? {} : JSON.parse(text)
        rescue JSON::ParserError
          nil
        end

        # Finite numbers and valid-UTF-8 strings, String keys included, all the way down.
        def plain?(value)
          case value
          when Hash then value.all? { |key, item| key.is_a?(String) && plain?(key) && plain?(item) }
          when Array then value.all? { |item| plain?(item) }
          when String then value.valid_encoding?
          when Float then value.finite?
          when Integer, true, false, nil then true
          else false
          end
        end

        # One reason per arm, in the order they win:
        # - No finish_reason is a stream that ended with no terminal chunk. It
        #   wins over a tool call, because a half-received turn must not act.
        # - A "length" cut wins over the calls it holds, so none of them runs.
        # - A defective call is malformed whatever the wire says.
        # - Presence of tool_calls otherwise forces :tool_use, since the server
        #   may say "stop" on a tool turn.
        # - Silence may not settle as an answer.
        def decode_stop_reason(choice, message, defect, body, ceiling)
          return StopReason::TRUNCATED if choice["finish_reason"].nil?
          return wire_stop_reason(choice, body, ceiling) if choice["finish_reason"] == "length"
          return StopReason::MALFORMED if defect
          return StopReason::TOOL_USE unless calls_of(message).empty?

          reason = wire_stop_reason(choice, body, ceiling)
          said_nothing?(message) && SETTLES_AS_ANSWER.include?(reason) ? StopReason::MALFORMED : reason
        end

        # StopReason.normalize closes the open enum, so the mapping stays total.
        def wire_stop_reason(choice, body, ceiling)
          case choice["finish_reason"]
          when "stop" then StopReason::END_TURN
          when "length" then window_cut?(body, ceiling) ? StopReason::CONTEXT_FULL : StopReason::MAX_TOKENS
          else StopReason.normalize(choice["finish_reason"].to_s)
          end
        end

        # A zero count is a server that did not report one, not a reply of no length.
        def window_cut?(body, ceiling)
          generated = count(hash_or_empty(body["usage"])["completion_tokens"])
          !ceiling.nil? && generated.positive? && generated < ceiling
        end

        def count(value) = value.is_a?(Integer) && value.positive? ? value : 0

        # The server's prompt_tokens includes cached ones, but Anthropic's
        # input_tokens excludes cache reads, so subtracting keeps
        # Usage#total_input_tokens equal to what the server counted.
        def build_usage(body)
          usage = hash_or_empty(body["usage"])
          prompt = count(usage["prompt_tokens"])
          cached = count(hash_or_empty(usage["prompt_tokens_details"])["cached_tokens"]).clamp(0, prompt)
          Usage.new(input_tokens: prompt - cached, output_tokens: count(usage["completion_tokens"]),
                    cache_read_input_tokens: cached)
        end
      end
    end
  end
end
