# frozen_string_literal: true

module Lain
  class Provider
    class LlamaServer < Provider
      # The neutral-Request -> OpenAI-style `/v1/chat/completions` body. Rebuilt
      # field by field, like the ollama encoding, so no neutral marker has a
      # field to land in. Thinking history, `is_error`, a tool's `strict` and
      # unknown `extra` keys are dropped on purpose, as on the ollama arm: the
      # wire has no field for them.
      module Encoding
        TOOL_USE = "tool_use"
        TOOL_RESULT = "tool_result"

        # Sampler fields that ride the body top level. `num_batch`, `num_ctx`
        # and `keep_alive` are absent on purpose: a llama-server fixes them at
        # launch and cannot take them per request.
        SAMPLER_KEYS = %w[temperature seed].freeze

        # A thinking switch lives in the chat template here, not in a `think`
        # field the server would ignore.
        THINK_KEY = "think"

        THINK_LEVELS = { "on" => true, "off" => false }.freeze

        STRUCTURED_OUTPUT_KEY = "structured_output"

        # `response_format` needs a name and the neutral marker may carry none.
        DEFAULT_FORMAT_NAME = "response"

        # OpenAI's limit on a json_schema name.
        FORMAT_NAME_PATTERN = /[^A-Za-z0-9_-]/
        FORMAT_NAME_LIMIT = 64

        def encode(request)
          refuse_images!(request.messages)
          body = { "model" => request.model, "messages" => encode_messages(request),
                   "max_tokens" => request.max_tokens, "stream" => request.stream }
          body["stream_options"] = { "include_usage" => true } if request.stream
          body["tools"] = encode_tools(request.tools) unless request.tools.empty?
          body.merge(sampler_fields(request.extra), thinking_fields(request.extra), format_fields(request))
        end

        private

        # Nothing in this provider claims vision, so a picture is refused
        # rather than lost in the flattening to text.
        def refuse_images!(messages)
          return if Attachment::Reference.data_in(messages).empty?

          raise Error, "llama-server takes no images here: the request carries one and it would be dropped"
        end

        # Constrained decoding suppresses a tool call in silence, so the pair
        # is refused by name rather than trusted to the model.
        def format_fields(request)
          marker = request.extra[STRUCTURED_OUTPUT_KEY]
          return {} if marker.nil?
          raise Error, "#{STRUCTURED_OUTPUT_KEY} must be a Hash, got #{marker.class}" unless marker.is_a?(Hash)
          return {} if marker["schema"].nil?
          raise Error, "a structured_output format and tools in one llama-server request: send one or the other" \
            unless request.tools.empty?

          { "response_format" => { "type" => "json_schema",
                                   "json_schema" => { "name" => format_name(marker["tool"]),
                                                      "schema" => marker["schema"], "strict" => true } } }
        end

        def format_name(tool)
          name = tool.to_s.gsub(FORMAT_NAME_PATTERN, "_")[0, FORMAT_NAME_LIMIT]
          name.empty? ? DEFAULT_FORMAT_NAME : name
        end

        def sampler_fields(extra)
          SAMPLER_KEYS.select { |key| extra.key?(key) }.to_h { |key| [key, extra[key]] }
        end

        def thinking_fields(extra)
          return {} if extra[THINK_KEY].nil?

          { "chat_template_kwargs" => { "enable_thinking" => thinking_switch(extra[THINK_KEY]) } }
        end

        def thinking_switch(level)
          return level if [true, false].include?(level)

          THINK_LEVELS.fetch(level) do
            raise ArgumentError, "think must be on, off, true or false, got #{level.inspect}"
          end
        end

        def encode_messages(request)
          Attachment::Reference.refuse_unresolved!(request.messages)
          system = request.system.nil? ? [] : [{ "role" => "system", "content" => flat_text_of(request.system) }]
          system + request.messages.flat_map { |message| encode_message(message) }
        end

        def encode_message(message)
          blocks = message["content"]
          return [{ "role" => message["role"], "content" => blocks.to_s }] unless blocks.is_a?(Array)

          results, beside = blocks.partition { |block| block_type(block) == TOOL_RESULT }
          return [role_message(message, blocks)] if results.empty?

          results.map { |block| tool_message(block) } + (beside.empty? ? [] : [role_message(message, beside)])
        end

        def role_message(message, blocks)
          rebuilt = { "role" => message["role"], "content" => flat_text_of(blocks) }
          calls = blocks.select { |block| block_type(block) == TOOL_USE }.map { |block| tool_call(block) }
          calls.empty? ? rebuilt : rebuilt.merge("tool_calls" => calls)
        end

        def tool_message(block)
          { "role" => "tool", "tool_call_id" => block["tool_use_id"], "content" => flat_text_of(block["content"]) }
        end

        # The OpenAI wire carries arguments as a JSON String, not an object.
        def tool_call(block)
          { "id" => block["id"], "type" => "function",
            "function" => { "name" => block["name"], "arguments" => Canonical.dump(block["input"]) } }
        end

        def encode_tools(tools)
          tools.map do |tool|
            { "type" => "function",
              "function" => { "name" => tool["name"], "description" => tool["description"],
                              "parameters" => tool["input_schema"] } }
          end
        end

        def flat_text_of(value)
          return value if value.is_a?(String)
          return "" unless value.is_a?(Array)

          value.select { |block| block_type(block) == "text" }.map { |block| block["text"] }.join
        end

        def block_type(block)
          block["type"] if block.is_a?(Hash)
        end
      end
    end
  end
end
