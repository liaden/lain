# frozen_string_literal: true

module Lain
  module Epic
    # The question a gate asks, still the String every consumer reads, plus the
    # two facts a surface cannot recover from the bytes without guessing: that
    # it is a gate, of which kind, and which trailing words are the reply
    # instruction. A frontend that tells a gate from a question that merely
    # quotes the instruction asks this value, never the text.
    class GateQuestion < String
      KINDS = %i[gate wave].freeze

      # @return [Symbol] `:gate` for one decision, `:wave` for one decision per issue
      attr_reader :gate_kind

      # @return [String] the reply instruction the text ends with
      attr_reader :reply

      # @param text [String] the whole question, ending with `reply`
      # @param kind [Symbol] one of {KINDS}
      # @param reply [String] the instruction the human is told, which a surface may shorten
      # @raise [ArgumentError] when `kind` is unknown or `text` does not end with `reply`
      def initialize(text, kind:, reply:)
        unless KINDS.include?(kind)
          raise ArgumentError,
                "a gate kind is one of #{KINDS.join(", ")}, got #{kind.inspect}"
        end
        raise ArgumentError, "a gate question ends with its reply instruction" unless text.end_with?(reply)

        super(text)
        @gate_kind = kind
        @reply = -reply
        freeze
      end

      # @return [Array<String>] the question's lines with the reply instruction taken off the end
      def preface_lines = delete_suffix(reply).rstrip.lines.map(&:chomp)

      # The row a one-line surface shows.
      def summary = preface_lines.first.to_s

      # What `/inbox` draws below its listing: the whole question.
      def document = self

      # @param prefix [String] what leads the question when it is asked again
      # @return [GateQuestion] the same kind of gate, led by `prefix`
      def led(prefix) = self.class.new("#{prefix} #{self}", kind: gate_kind, reply:)
    end
  end
end
