# frozen_string_literal: true

module Lain
  CallContext = Data.define(:call_id, :tool_use_id, :origin, :checkout, :grants, :marks, :intent, :root, :marked)

  # The facts about one tool call, built once where the call is dispatched and handed down by
  # `with` rather than wrapped. A later member takes a default in {#initialize} and a null in
  # {NONE}, so every value built before it stays legal.
  #
  # The call id comes from the turn and the block position, never the provider's tool_use id,
  # which a replay or a different provider does not repeat.
  #
  # The sandbox inputs are what the sandbox rung decides from: `checkout` (`:rw` or `:ro`), the
  # `grants` and `marks` in force for the origin (`marked` says what set each, where the reader knew), the
  # `intent` the call was made for (nil means the judge was not told), and the `root` of the checkout the call
  # works in. A call with no known root is {Unrooted}, which raises when read: an empty string would be a prefix of
  # every path.
  # `checkout` defaults to `:rw`, which says nothing about whether any reader wired it.
  class CallContext
    KEY = :lain_call_context
    NONE_ID = "call-none"
    CHECKOUTS = %i[rw ro].freeze

    # The root of a call whose context could not name its environment. Reading it raises, so a call
    # that never asks where it works still runs, and one that does ask is refused with the cause.
    Unrooted = Data.define(:cause) do
      def initialize(cause:) = super(cause: -cause.to_s)
    end

    NO_ROOT = Unrooted.new(cause: "no root was given")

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

    # @param value [Symbol, String]
    # @return [Symbol] `:rw` or `:ro`
    # @raise [ArgumentError] for anything else
    def self.checkout(value)
      mode = value.to_s.to_sym
      return mode if CHECKOUTS.include?(mode)

      raise ArgumentError, "checkout must be one of #{CHECKOUTS}, got #{value.inspect}"
    end

    # @param intent [Approval::Judge::Request, nil]
    # @return [Approval::Judge::Request, nil] the same request over a frozen text
    def self.frozen_intent(intent)
      intent && Approval::Judge::Request.new(text: -intent.text, model_written: intent.model_written)
    end

    def initialize(call_id:, tool_use_id:, origin: Origin::MAIN, checkout: :rw, grants: [], marks: Set[],
                   intent: nil, root: NO_ROOT, marked: {})
      marked = marks.to_h if marks.is_a?(Hash)
      marks = marks.keys if marks.is_a?(Hash)
      super(call_id: -call_id, tool_use_id: -tool_use_id, origin:, checkout: self.class.checkout(checkout),
            grants: grants.map(&:-@).freeze, marks: Set.new(marks, &:to_sym).freeze,
            intent: self.class.frozen_intent(intent), root: root.is_a?(Unrooted) ? root : -root,
            marked: marked.to_h.freeze)
    end

    # `marks` replaced alone leaves no stale account of what set the old ones.
    def with(**changes)
      return super unless changes.key?(:marks) && !changes.key?(:marked)

      marks = changes.fetch(:marks)
      named = marks.is_a?(Hash) ? marks.keys : marks
      super(**changes, marks: Set.new(named, &:to_sym).freeze, marked: (marks.is_a?(Hash) ? marks : {}).freeze)
    end

    RAW_MEMBERS = instance_method(:to_h)
    private_constant :RAW_MEMBERS

    # @return [String] the checkout this call works in
    # @raise [Error] when the call has no root
    def root
      value = RAW_MEMBERS.bind_call(self).fetch(:root)
      return value unless value.is_a?(Unrooted)

      raise Error, "this call has no root (#{value.cause})"
    end

    # @raise [Error] when the call has no root, rather than handing out the placeholder
    def to_h(&block)
      members = super().merge(root:)
      block_given? ? members.to_h(&block) : members
    end

    def deconstruct_keys(keys)
      members = super
      members.key?(:root) ? members.merge(root:) : members
    end

    # @return [String, nil] the digest of the spawn that made the calling child
    def spawn = origin.spawn

    def none? = call_id == NONE_ID

    # @return [Hash{String => String}] what a journal record of this call carries
    def journal_fields = { "call_id" => call_id, "spawn" => spawn }.compact

    NONE = new(call_id: NONE_ID, tool_use_id: "", origin: Origin::MAIN)
  end
end
