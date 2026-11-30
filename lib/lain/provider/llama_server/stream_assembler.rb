# frozen_string_literal: true

require "json"

module Lain
  class Provider
    class LlamaServer < Provider
      # Folds llama-server's `text/event-stream` chat stream into the body the
      # non-streaming endpoint returns, so one decoder reads both paths.
      #
      # Bytes accumulate in a BINARY buffer and a line is cut only once its `\n`
      # has arrived: a read boundary can split a line or a multibyte codepoint,
      # and `\n` never occurs inside a UTF-8 sequence. Nothing carries a retry
      # marker, so the discard is driven by {#reset}, and every piece of state
      # must be cleared there (the constructor delegates to it).
      #
      # The peer is untrusted, so what is held is bounded: an unterminated line
      # and the accumulated message text each have a ceiling, past which the
      # stream fails as a provider error rather than growing without end.
      class StreamAssembler
        NEWLINE = "\n".b.freeze
        MAX_PENDING_BYTES = 8 * 1024 * 1024
        MAX_ACCUMULATED_BYTES = 64 * 1024 * 1024
        MAX_TOOL_CALLS = 128
        DEFAULT_CALL_TYPE = "function"

        def initialize = reset

        # Must not raise: a retry abandons the attempt before it journals.
        def reset
          @buffer = +"".b
          @scanned = 0
          @content = +""
          @reasoning = +""
          @tool_calls = {}
          @accumulated = 0
          @frames = 0
          @done = false
          @model = @id = @created = @finish_reason = @usage = @timings = nil
          self
        end

        # @param chunk [String] raw bytes off the wire, any boundary
        # @raise [Provider::HTTP::Error] past a bound, or on an error frame
        # @raise [JSON::ParserError] on a data line that is not JSON
        def feed(chunk)
          @buffer << chunk.to_s.b
          drain_complete_lines
          refuse_oversized_line
          self
        end

        # @return [Hash] a `chat.completion` object; `finish_reason` is nil for
        #   a stream that never reported one
        def result
          flush_trailing_line
          build_body
        end

        # @return [Hash{Symbol=>Object}, nil] frozen; `kind` is `:unterminated`
        #   when no finish_reason arrived, `:counts_absent` when it did without usage
        def truncation
          flush_trailing_line
          kind = unreported
          return nil if kind.nil?

          { kind:, model: @model, frames: @frames, tool_calls: @tool_calls.size,
            accumulated_bytes: @content.bytesize + @reasoning.bytesize }.freeze
        end

        private

        def unreported
          return :unterminated if @finish_reason.nil?

          @usage.nil? ? :counts_absent : nil
        end

        # The slice and the cursor reset come BEFORE the parse: a torn line
        # raises, and a stale cursor would otherwise skip the next line's newline.
        def flush_trailing_line
          line = @buffer.slice!(0, @buffer.bytesize)
          @scanned = 0
          ingest(line)
        end

        # Lines are read by offset and the consumed prefix is cut ONCE, because
        # cutting the front of the buffer per line copies the rest each time and
        # a big chunk of short lines goes quadratic. The cut is in `ensure` and
        # the offset moves before the line is parsed, so a line that raises is
        # consumed rather than read again, and the cursor stays 0 on that path:
        # lines after the bad one have not been scanned.
        def drain_complete_lines
          start = 0
          search = @scanned
          @scanned = 0
          while (index = @buffer.index(NEWLINE, search))
            line = @buffer.byteslice(start, index + 1 - start)
            start = search = index + 1
            ingest(line)
          end
          @scanned = @buffer.bytesize - start
        ensure
          @buffer.slice!(0, start)
        end

        def refuse_oversized_line
          return if @buffer.bytesize <= MAX_PENDING_BYTES

          raise Provider::HTTP::Error, "llama-server stream line exceeds #{MAX_PENDING_BYTES} bytes without ending"
        end

        # Only `data` fields carry a payload; blank lines, comments and other
        # SSE fields are framing. Frames after `[DONE]` are ignored: the
        # stream is over, and a peer that keeps talking must not edit the body.
        def ingest(line)
          text = utf8(line).strip
          payload = text.delete_prefix("data:").lstrip if text.start_with?("data:")
          return if payload.nil? || payload.empty? || @done

          payload == "[DONE]" ? @done = true : add(JSON.parse(payload))
        end

        # `strip` raises ArgumentError on invalid bytes, which would escape as
        # something other than a provider failure.
        def utf8(line)
          text = line.force_encoding(::Encoding::UTF_8)
          return text if text.valid_encoding?

          raise Provider::HTTP::Error, "llama-server stream line is not valid UTF-8"
        end

        def add(data)
          @frames += 1
          raise Provider::HTTP::Error, "llama-server stream frame is not an object" unless data.is_a?(Hash)
          raise Provider::HTTP::Error, error_message(data["error"]) if data["error"]

          capture_envelope(data)
          choices = typed(data["choices"], Array, "choices") || []
          accumulate_choice(first_choice(choices)) unless choices.empty?
        end

        def first_choice(choices)
          return choices.first if choices.first.is_a?(Hash)

          raise Provider::HTTP::Error, "llama-server stream choice is a #{choices.first.class}, not a Hash"
        end

        # Each field is kept only at its own type; a wrong one is dropped
        # rather than refused, because none of them carries the answer.
        def capture_envelope(data)
          @model = data["model"] if data["model"].is_a?(String)
          @id = data["id"] if data["id"].is_a?(String)
          @created = data["created"] if data["created"].is_a?(Integer)
          @usage = data["usage"] if data["usage"].is_a?(Hash)
          @timings = data["timings"] if data["timings"].is_a?(Hash)
        end

        def error_message(error)
          message = error["message"] if error.is_a?(Hash)
          message.is_a?(String) ? message : error.to_s
        end

        def accumulate_choice(choice)
          delta = typed(choice["delta"], Hash, "delta") || {}
          append(@content, typed(delta["content"], String, "content"))
          append(@reasoning, typed(delta["reasoning_content"], String, "reasoning_content"))
          (typed(delta["tool_calls"], Array, "tool_calls") || []).each do |call|
            fold_tool_call(typed(call, Hash, "tool call"))
          end
          reason = typed(choice["finish_reason"], String, "finish_reason")
          @finish_reason = reason unless reason.nil?
        end

        # nil is absent, anything else of the wrong type is a malformed frame.
        def typed(value, type, what)
          return value if value.nil? || value.is_a?(type)

          raise Provider::HTTP::Error, "llama-server stream #{what} is a #{value.class}, not a #{type}"
        end

        def append(target, fragment)
          return if fragment.nil?

          note_bytes(fragment)
          target << fragment
        end

        def note_bytes(text)
          @accumulated += text.bytesize
          return if @accumulated <= MAX_ACCUMULATED_BYTES

          raise Provider::HTTP::Error, "llama-server stream exceeds #{MAX_ACCUMULATED_BYTES} bytes of message text"
        end

        # The call count is bounded by the index range in #call_index, so a frame
        # per new index cannot grow the table past MAX_TOOL_CALLS.
        #
        # Later deltas carry only `index` and an arguments fragment, no id. A
        # delta with no index at all is folded by position: a new id opens the
        # next call, a bare fragment extends the last. An id, type or name is
        # set once: the first wins and a different later one is refused, so a
        # peer cannot rename a call the caller may already have seen.
        def fold_tool_call(call)
          slot = tool_slot(call_index(call))
          set_once(slot, "id", typed(call["id"], String, "tool call id"))
          set_once(slot, "type", typed(call["type"], String, "tool call type"))
          function = typed(call["function"], Hash, "function") || {}
          set_once(slot["function"], "name", typed(function["name"], String, "tool call name"))
          fragment = typed(function["arguments"], String, "tool call arguments")
          return if fragment.nil?

          note_bytes(fragment)
          slot["function"]["arguments"] << fragment
        end

        def tool_slot(index)
          @tool_calls[index] ||= { "function" => { "arguments" => +"" } }
        end

        def set_once(target, key, value)
          return if value.nil? || target[key] == value
          raise Provider::HTTP::Error, "llama-server stream changes a tool call #{key}" if target.key?(key)

          note_bytes(value)
          target[key] = value
        end

        def call_index(call)
          index = call["index"]
          index = (call["id"] ? @tool_calls.size : [@tool_calls.size - 1, 0].max) if index.nil?
          return index if index.is_a?(Integer) && index.between?(0, MAX_TOOL_CALLS - 1)

          raise Provider::HTTP::Error, "llama-server stream tool call index #{index.inspect} is out of range"
        end

        # An absent `type` reads as "function", which is all llama-server sends.
        def ordered_tool_calls
          @tool_calls.sort.map { |_, call| { "type" => DEFAULT_CALL_TYPE }.merge(call) }
        end

        def build_body
          message = { "role" => "assistant", "content" => @content }
          message["reasoning_content"] = @reasoning unless @reasoning.empty?
          message["tool_calls"] = ordered_tool_calls unless @tool_calls.empty?
          { "id" => @id, "object" => "chat.completion", "created" => @created, "model" => @model,
            "choices" => [{ "index" => 0, "finish_reason" => @finish_reason, "message" => message }],
            "usage" => @usage, "timings" => @timings }
        end
      end
    end
  end
end
