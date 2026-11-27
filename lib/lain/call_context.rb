# frozen_string_literal: true

module Lain
  CallContext = Data.define(:call_id, :tool_use_id, :origin)

  # The facts about one tool call, built once where the call is dispatched and handed down by
  # `with` rather than wrapped. A later member takes a default in {#initialize} and a null in
  # {NONE}, so every value built before it stays legal.
  #
  # The call id comes from the turn and the block position, never the provider's tool_use id,
  # which a replay or a different provider does not repeat.
  class CallContext
    KEY = :lain_call_context
    NONE_ID = "call-none"
    NONE = new(call_id: NONE_ID, tool_use_id: "", origin: Origin::MAIN)

    # @param turn [String] the digest of the turn holding the tool_use
    # @param index [Integer] the tool_use's position among the turn's blocks
    # @param tool_use_id [String] the provider's id, kept for the result block
    # @param origin [Origin]
    # @return [CallContext]
    def self.mint(turn:, index:, tool_use_id:, origin: Origin::MAIN)
      new(call_id: Canonical.digest(["call", turn, index]), tool_use_id: tool_use_id.to_s, origin:)
    end

    # @param value [CallContext, nil]
    # @return [CallContext] the value, or {NONE} for nil
    # @raise [TypeError] for anything else
    def self.of(value)
      case value
      when nil then NONE
      when CallContext then value
      else raise TypeError, "expected a CallContext or nil, got #{value.class}"
      end
    end

    # @return [CallContext] the call this fiber is inside, or {NONE}
    def self.current = Fiber[KEY] || NONE

    # @param call [CallContext]
    # @yield with the call current
    # @return the block's value
    def self.within(call)
      previous = Fiber[KEY]
      Fiber[KEY] = call
      yield
    ensure
      Fiber[KEY] = previous
    end

    def initialize(call_id:, tool_use_id:, origin: Origin::MAIN)
      super(call_id: -call_id, tool_use_id: -tool_use_id, origin:)
    end

    # @return [String, nil] the digest of the spawn that made the calling child
    def spawn = origin.spawn

    def none? = call_id == NONE_ID

    # @return [Hash{String => String}] what a journal record of this call carries
    def journal_fields = { "call_id" => call_id, "spawn" => spawn }.compact
  end
end
