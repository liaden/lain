# frozen_string_literal: true

module Lain
  # A model's reply, in Lain's vocabulary. Providers translate into this; nothing
  # downstream ever touches a provider's own response type.
  #
  # `content` holds the FULL block list -- text, thinking and tool_use alike --
  # in normalized wire form, and the whole of it is what gets appended to the
  # Timeline. Extracting just the text and discarding thinking or tool_use blocks
  # corrupts the very next turn.
  #
  # `raw` carries the provider's own object for debugging and is deliberately not
  # part of #digest.
  Response = Data.define(:id, :model, :content, :stop_reason, :usage, :raw, :malformed, :stop_details) do
    def initialize(content:, stop_reason:, id: nil, model: nil, usage: Usage.zero, raw: nil, malformed: nil,
                   stop_details: nil)
      admitted = StopReason.admit(stop_reason)
      super(
        id: id&.to_s&.freeze,
        model: model&.to_s&.freeze,
        content: Canonical.normalize(content),
        stop_reason: admitted,
        usage:,
        raw:,
        malformed:,
        stop_details: (Canonical.normalize(stop_details) if admitted == StopReason::REFUSAL && stop_details)
      )
    end

    def blocks_of_type(type)
      content.select { |block| block["type"] == type.to_s }
    end

    # Every tool_use block, lensed by {ToolUse}, with `input` already a parsed
    # Hash -- which the Provider guarantees: on Anthropic's STREAMING path with
    # raw-hash tool schemas `tool_use.input` arrives as a raw JSON String, while
    # non-streaming `create` returns it parsed, and nothing above the Provider
    # should have to know that.
    #
    # `ToolUse` is spelled through `Response::` because a method body inside a
    # `Data.define` block resolves constants against its LEXICAL scope (`Lain`),
    # not the Data class -- the trap that sends `Request::SYSTEM_PREFIX` into a
    # reopened class body.
    def tool_uses
      blocks_of_type("tool_use").map { |block| Response::ToolUse.wrap(block) }
    end

    def tool_use?
      stop_reason == StopReason::TOOL_USE
    end

    def text
      blocks_of_type("text").map { |block| block["text"] }.join
    end

    # The tool's words a held turn ended on, kept apart from {#text}: a chat
    # has already shown the model's own text beside the call, while a parent
    # reading a child wants both.
    #
    # @return [String] the last block's text on a held turn, else empty
    def held_text = stop_reason == StopReason::HELD ? content.last&.then { _1["text"] }.to_s : ""

    # Nil for a turn that finished or is still mid-loop. Reads the admitted
    # stop_reason, so a wire value {StopReason.normalize} rewrote is reported
    # as the :unknown it became.
    #
    # @return [Response::Failure, nil]
    def failure
      message = failure_message
      Response::Failure.new(stop_reason:, message:) if message
    end

    def digest
      Canonical.digest({ "content" => content, "stop_reason" => stop_reason.to_s })
    end

    # Response:: for the same lexical-scope reason as #tool_uses.
    def failure_message
      return refusal_message if stop_reason == StopReason::REFUSAL
      return Response::Failure::MESSAGES[stop_reason] unless stop_reason == StopReason::MALFORMED

      kind = Response::Failure::BY_KIND[malformed]
      return kind if kind

      prose_call? ? Response::Failure::PROSE_CALL : Response::Failure::SILENT
    end
    private :failure_message

    def refusal_message
      base = Response::Failure::MESSAGES[StopReason::REFUSAL]
      category = stop_details&.fetch("category", nil)
      category ? "#{base} (category: #{category})" : base
    end
    private :refusal_message

    # The decoder's kind outlives a stripped text, which is what `text.empty?` alone could not tell from silence.
    def prose_call?
      malformed == :prose_tool_call || !text.empty?
    end
    private :prose_call?

    # Counts blocks rather than #tool_uses, which would allocate a lens per block
    # to reach a number, on the very path something has already gone wrong on.
    def to_s
      "#<Lain::Response #{stop_reason} blocks=#{content.size} tools=#{blocks_of_type("tool_use").size}>"
    end
    alias_method :inspect, :to_s
  end
end
