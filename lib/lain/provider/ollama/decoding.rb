# frozen_string_literal: true

module Lain
  class Provider
    class Ollama < Provider
      # The Ollama `/api/chat` body -> neutral {Lain::Response} decoding, and
      # {Encoding}'s counterpart.
      #
      # A FILE SPLIT, not a responsibility split: every method below is still on
      # {Ollama}'s own private surface once mixed in. What it buys is reading
      # order -- the class stays about the ROUND TRIP while the two open-enum
      # quirks the native API forces (a synthesized tool-call id, a
      # `done_reason` that never says "tool_calls") are read together. An object
      # would be a worse answer, since every method here is a pure function of
      # the body Hash with no transport, configuration or state to own.
      #
      # Both legs converge on {#build_response}, which is what makes path parity
      # structural rather than asserted: {StreamAssembler} reassembles the NDJSON
      # lines into the very Hash the non-streaming endpoint returns, and this
      # decodes that one shape once. The path-parity assertions therefore live
      # in the CLASS's spec and cannot move here; `decoding_spec.rb` holds only
      # the readings this file makes of one already-assembled body.
      #
      # ONE COLLABORATOR, HANDED IN: the `#note_*` records go to the journal
      # {#build_response} is given. A mixin cannot declare an ivar, and the
      # second includer, {Provider::Reassembly}, has no session record to write
      # to, so the journal is an argument rather than something read off `self`.
      module Decoding
        # The shape `qwen3-coder:30b` writes when it expresses a tool call as
        # assistant TEXT instead of as a tool call.
        #
        # PRECISION IS A GOAL AND NOT A CONTRACT. A model EXPLAINING
        # `<function=bash>` and a model EMITTING it produce byte-identical text
        # with no `tool_calls`, so the degenerate case is undecidable and the
        # answer can only be structural. Three narrowings, each REASONED rather
        # than measured:
        #
        #   * a well-formed `</function>`, so a `<function=` quoted mid-sentence
        #     is not read as a call the model finished expressing;
        #   * trailing-content anchoring, so a model that closes the envelope and
        #     goes on talking was writing ABOUT a call. An illustration that ENDS
        #     the turn is still a fire -- the residual false positive, not an
        #     oversight -- and this is the single point of OVER-FIT here, tuned
        #     to how qwen ends a turn;
        #   * a lowercase snake_case identifier, the only spelling any tool in
        #     this harness has, so `<function=Enumerable#each>` in quoted source
        #     cannot read as a tool that was asked for.
        #
        # == What the narrowings were measured to be worth: nothing, so far
        #
        # Over 1,267 recorded assistant turns from nine QA corpora, 181 of them
        # carrying no `tool_calls`: 20 fires, 0 false positives on hand
        # classification -- but a naive `/<function=/` scores THE SAME 20. The
        # narrowings declined nothing there, so their false-positive reduction is
        # UNMEASURED rather than demonstrated, and this comment must not be read
        # as though it were earned. The corpus cannot show it by construction,
        # since the QA driver restarts a session at the first literal
        # `<function=` and a turn merely DISCUSSING one is essentially never
        # recorded.
        #
        # The residual false positive now costs more than one NDJSON line. A
        # direct turn still renders its text in chat exactly as before; what
        # changes is that the run lands in `:failed`, so `--non-interactive`
        # exits 1, and a one-shot child's answer is replaced by an error result
        # for its parent. That is the price accepted for the other direction: a
        # missed prose call settled as a finished answer and was handed to a
        # parent as one, which nothing downstream could tell from success.
        #
        # Because the anchor needs the LAST closer, the lazy `.*?` spans from the
        # FIRST opener to it, so a turn holding two envelopes reports the first
        # one's tool name and quotes the excerpt from there.
        #
        # A fourth narrowing -- the name being live in the request's own toolset
        # -- is deliberately NOT here: `#build_response` is handed the body and
        # not the Request, and reaching for one would put this decision above the
        # provider that owns its model family's failure modes.
        # {Lain::Blankness}'s set as a regex fragment. The anchor below and
        # `#said_nothing?` both decide what counts as nothing, on the same text,
        # one line apart -- `\s` would have left a zero-width character ending a
        # turn for one of them and not the other. Blankness answers over a WHOLE
        # string and this needs a fragment, which is why the set is spelled
        # twice; `decoding_spec.rb` pins the behaviour they must share.
        NOTHING_AFTER_IT = /[[:space:]\u{200B}-\u{200D}\u{2060}\u{FEFF}]*/

        PROSE_TOOL_CALL = %r{
          <function=(?<tool_name>[a-z][a-z0-9_]*)>   # the envelope, naming a tool
          .*?                                        # whatever it wrote for arguments
          </function>                                # closed, not merely opened
          (?:#{NOTHING_AFTER_IT}</tool_call>)?       # the stray closer, with no opener
          #{NOTHING_AFTER_IT}\z                      # and nothing said after it
        }mx

        # An envelope opened and never closed, to the end of the text: what a
        # tool call looks like when the token ceiling lands inside it. A bare
        # `<function=` counts only at a line start, so prose quoting one is not cut.
        CUT_TOOL_CALL = %r{(?:<tool_call>|^<function=)(?!.*</function>).*\z}m

        # Narrower than a cut, because at a stop the rest of the text was the
        # answer: openers with at most a name and nothing after them, or a
        # named envelope never closed whose TAIL is still argument markup. An
        # answer about the format ends in prose or a fence, and keeps every word.
        # The name admits a hyphen, unlike a prose call's, because nothing here
        # is failed for it.
        STOPPED_TOOL_CALL = %r{
          (?:<tool_call>#{NOTHING_AFTER_IT})+(?:^<function=[a-z0-9_-]*>?)?#{NOTHING_AFTER_IT}\z
          | (?:<tool_call>#{NOTHING_AFTER_IT})?^<function=[a-z][a-z0-9_-]*>(?!.*</function>)
            (?:.*</parameter>#{NOTHING_AFTER_IT}                 # ends at a closed argument
             | .*<parameter=(?:(?!</parameter>|```).)*)\z       # or inside an open one
        }mx

        # Without it a withheld envelope leaves its own opener behind as the answer.
        TRAILING_OPENER = /(?:<tool_call>#{NOTHING_AFTER_IT})+\z/

        # Markup the decode stripped, and which reading found it.
        Stray = Data.define(:kind, :markup)

        # Stands in for a prose call that was the whole of the text, so the turn
        # still has a text block and never reaches the chain as thinking alone.
        WITHHELD_CALL = "(a tool call written as text was withheld)"

        # The reasons {Agent::LoopMachine} settles a run on as an ANSWER. A turn
        # that said nothing may not reach one, whatever the wire spelled: the
        # test is the reason the decode arrives at, because `StopReason.normalize`
        # admits the whole of `KNOWN` and an ollama-compatible server is free to
        # answer `"end_turn"` where ollama itself says `"stop"`.
        SETTLES_AS_ANSWER = [StopReason::END_TURN, StopReason::STOP_SEQUENCE].freeze

        # Servers behind the ollama wire name the trace differently; the first
        # non-blank one is the reasoning.
        REASONING_FIELDS = %w[thinking reasoning reasoning_content].freeze

        # The speech fields only: a tool call's strings are judged, not repaired.
        SCRUBBED_FIELDS = (%w[content] + REASONING_FIELDS).freeze

        # The one precedence rule, shared with the stream assembler. `usable`
        # differs because a whole body must carry words but a stream fragment
        # may be spacing that belongs in the trace.
        # @return [String, nil] the first reasoning field `usable` accepts
        def self.reasoning_in(message, &usable)
          REASONING_FIELDS.map { |field| message[field] }.find(&usable)
        end

        private

        # `ceiling` is the generation cap the request sent, which is what tells
        # a spent cap from a full window: both arrive as done_reason "length".
        def build_response(body, ceiling, journal)
          message = scrubbed(body["message"])
          envelope = prose_tool_call(message)
          stray = stray_markup(body, message, envelope)
          spoken = withheld(without_stray(message, stray), envelope)
          silent = said_nothing?(heard(message, spoken, stray))
          calls, defect = decode_calls(message)
          response = Response.new(id: nil, model: body["model"], content: decode_content(spoken, calls),
                                  stop_reason: decode_stop_reason(body, message, envelope || defect, silent, ceiling),
                                  usage: build_usage(body), raw: body,
                                  malformed: finding(defect, envelope, silent, stray))
          note_prose_tool_call(journal, body, envelope) unless envelope.nil?
          note_stray_markup(journal, body, stray) unless stray.nil?
          note_empty_answer(journal, body) if silent
          response
        end

        # The Timeline is canonical and refuses a String that is not valid UTF-8,
        # so what a model said is scrubbed on the way in; the regexes below
        # would raise on one too. Tool calls are judged, not scrubbed.
        def scrubbed(message)
          return {} unless message.is_a?(Hash)

          message.to_h { |key, value| [key, SCRUBBED_FIELDS.include?(key) ? scrub(value) : value] }
        end

        def scrub(value) = value.is_a?(String) ? value.dup.force_encoding(::Encoding::UTF_8).scrub("\uFFFD") : value

        # Markup no parser will act on, and left in the text it would be
        # replayed to the model as something it said.
        def stray_markup(body, message, envelope)
          return nil unless envelope.nil?

          cut = body["done_reason"] == "length"
          markup = (cut ? CUT_TOOL_CALL : STOPPED_TOOL_CALL).match(message["content"].to_s)
          markup && Stray.new(kind: cut ? :cut_tool_call : :bare_tool_call, markup:)
        end

        # A cut call was speech the ceiling stopped, so silence is judged with
        # it; markup at a stop said nothing, so silence is judged without it.
        def heard(message, spoken, stray) = stray&.kind == :cut_tool_call ? message : spoken

        def without_stray(message, stray)
          return message if stray.nil?

          message.merge("content" => stray.markup.pre_match.rstrip)
        end

        def withheld(message, envelope)
          return message if envelope.nil?

          said = envelope.pre_match.sub(TRAILING_OPENER, "").rstrip
          message.merge("content" => Blankness.blank?(said) ? WITHHELD_CALL : said)
        end

        # The one kind the Response carries, so a reader of a stripped text can
        # still tell a withheld call from silence.
        def finding(defect, envelope, silent, stray)
          return defect if defect
          return :prose_tool_call unless envelope.nil?

          silent ? :empty_answer : stray&.kind
        end

        # A cut call keeps :max_tokens and a bare opener keeps the wire's reason,
        # so the record is the only place either is named.
        def note_stray_markup(journal, body, stray)
          journal << Telemetry::MalformedResponse.new(kind: stray.kind, model: body["model"],
                                                      excerpt: stray.markup[0])
        end

        # The witness for a turn that decoded perfectly and asked for nothing. A
        # prose tool call carries no `tool_calls`, so the wire alone reads
        # :end_turn and nothing above here can tell it from a model that simply
        # finished talking -- which is why the reading is made in the provider
        # that knows this model family, and why it becomes the turn's stop
        # reason as well as this record: the record carries the evidence, the
        # stop reason is what fails the turn.
        #
        # It REPORTS and does not repair: salvaging the envelope would execute a
        # call the model never properly expressed, and the approval gate is no
        # help when the parse itself is what is wrong.
        def note_prose_tool_call(journal, body, envelope)
          journal << Telemetry::MalformedResponse.new(kind: :prose_tool_call, model: body["model"],
                                                      tool_name: envelope[:tool_name], excerpt: envelope[0])
        end

        # The witness for a turn that decoded perfectly and SAID nothing --
        # every field a model can speak through left blank under an HTTP 200.
        # It carries no quote and names no tool because there was nothing to
        # quote: the absence is the whole finding, and the model is what a
        # reader needs to know which one went quiet.
        def note_empty_answer(journal, body)
          journal << Telemetry::MalformedResponse.new(kind: :empty_answer, model: body["model"])
        end

        # Every field a model can speak through, blank at once.
        def said_nothing?(message)
          Array(message["tool_calls"]).empty? &&
            Blankness.blank?(message["content"]) && reasoning_of(message).nil?
        end

        # nil unless the message asked for nothing AND ends in a closed
        # envelope. The tool_calls test comes first because it is the cheap,
        # total one: a message that made a real call is not malformed however
        # its text reads, and a model may legitimately discuss an envelope in
        # the same turn it calls a tool properly.
        def prose_tool_call(message)
          return nil unless Array(message["tool_calls"]).empty?

          PROSE_TOOL_CALL.match(message["content"].to_s)
        end

        def reasoning_of(message)
          Decoding.reasoning_in(message) { |text| !Blankness.blank?(text) }
        end

        # Order mirrors what a mixed assistant turn carries: reasoning first, then
        # visible text, then the calls -- thinking and text ride their own message
        # fields, tool_calls its own array.
        def decode_content(message, calls)
          blocks = []
          reasoning = reasoning_of(message)
          blocks << { "type" => "thinking", "thinking" => reasoning } if reasoning
          blocks << { "type" => "text", "text" => message["content"] } unless Blankness.blank?(message["content"])
          blocks + calls
        end

        # Every call of the turn as a tool_use block, or none and the kind of
        # the first defect: one bad call takes the turn's others with it, since
        # a call left on the Timeline with no result is sent back unanswered.
        # @return [Array(Array<Hash>, Symbol, nil)]
        def decode_calls(message)
          calls = Array(message["tool_calls"])
          return [[], :unusable_tool_call] unless calls.all? { |call| shaped?(call) }

          blocks = calls.each_with_index.map { |call, index| tool_use_block(call, index) }
          defect = defect_in(blocks)
          [defect ? [] : blocks, defect]
        rescue JSON::ParserError
          [[], :unparsable_tool_arguments]
        end

        def defect_in(blocks)
          return :duplicate_tool_call if blocks.map { |block| block["id"] }.uniq.size < blocks.size

          :unparsable_tool_arguments unless blocks.all? { |block| block["input"].is_a?(Hash) && plain?(block["input"]) }
        end

        # A wire id is optional here, but one that is sent must be usable.
        def shaped?(call)
          function = call.is_a?(Hash) ? call["function"] : nil
          function.is_a?(Hash) && named?(function["name"]) && (call["id"].nil? || named?(call["id"]))
        end

        def named?(value) = value.is_a?(String) && value.valid_encoding? && !Blankness.blank?(value)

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

        # Ollama has no tool-call id, so one is synthesized from the call's
        # position -- deterministic and unique within the response, which is all
        # ToolRunner's id-keyed result matching needs (a later turn reusing the
        # same synthetic id is harmless: Encoding resolves tool_name in message
        # order, so each result names the tool its own turn called). A wire-
        # provided id is honored if one is ever present (forward-compat, and how
        # the parity harness replays canned ids); synthesis is the fallback.
        def tool_use_block(call, index)
          function = call["function"] || {}
          { "type" => "tool_use", "id" => call["id"] || "ollama-tool-#{index}",
            "name" => function["name"], "input" => parse_arguments(function["arguments"]) }
        end

        # Native `/api/chat` returns arguments as a parsed object; the String
        # branch is belt-and-suspenders on Response#tool_uses' Hash contract --
        # a String must never reach the Timeline.
        def parse_arguments(arguments)
          return arguments unless arguments.is_a?(String)

          JSON.parse(arguments)
        end

        # One reason per arm, in the order they win:
        # - `"done" => false` is a stream that ended with no terminal frame,
        #   which no wire reason can say. It wins over a tool call, because a
        #   half-received turn must not act.
        # - A `"length"` cut wins over the calls it holds, so none of them runs;
        #   the arguments may be whole and the turn still was not finished.
        # - A prose envelope, or a call the Timeline could not carry, reads
        #   :malformed whatever done_reason says, since "stop" is exactly the
        #   lie it tells.
        # - Presence of tool_calls otherwise forces :tool_use, since done_reason
        #   stays "stop" on a tool turn.
        # - Silence may not settle as an answer.
        # - Every other reason is left saying what it said, because a spent
        #   ceiling already names a cause a caller can act on.
        def decode_stop_reason(body, message, envelope, silent, ceiling)
          return StopReason::TRUNCATED if body["done"] == false
          return wire_stop_reason(body, ceiling) if body["done_reason"] == "length"
          return StopReason::MALFORMED if envelope
          return StopReason::TOOL_USE unless Array(message["tool_calls"]).empty?

          reason = wire_stop_reason(body, ceiling)
          silent && SETTLES_AS_ANSWER.include?(reason) ? StopReason::MALFORMED : reason
        end

        # The two enum values Ollama can express, with StopReason.normalize
        # closing the open enum ("" -> :unknown, and any load/unload edge string
        # likewise) so the mapping stays total.
        def wire_stop_reason(body, ceiling)
          case body["done_reason"]
          when "stop" then StopReason::END_TURN
          when "length" then window_cut?(body, ceiling) ? StopReason::CONTEXT_FULL : StopReason::MAX_TOKENS
          else StopReason.normalize(body["done_reason"])
          end
        end

        # A zero count is a server that did not report one, not a reply of no length.
        def window_cut?(body, ceiling)
          generated = body["eval_count"].to_i
          body["done_reason"] == "length" && !ceiling.nil? && generated.positive? && generated < ceiling
        end

        # Anthropic's input_tokens excludes cache reads but Ollama's prompt_eval_count includes
        # them, so subtracting keeps Usage#total_input_tokens equal to what the server reported.
        def build_usage(body)
          prompt = body["prompt_eval_count"].to_i
          cached = body["prompt_eval_cached_count"].to_i.clamp(0, prompt)
          Usage.new(input_tokens: prompt - cached, output_tokens: body["eval_count"],
                    cache_read_input_tokens: cached)
        end
      end
    end
  end
end
