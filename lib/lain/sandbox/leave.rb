# frozen_string_literal: true

module Lain
  module Sandbox
    Leave = Data.define(:kind, :subject, :scope, :from_tool_output)

    # What a call needs that the sandbox's profile does not hold: one grant subject, and how long its answer lasts.
    # A `:once` leave is asked every time and never settled by a held grant.
    class Leave
      KINDS = %i[danger device write install host].freeze
      SCOPES = %i[once session].freeze

      # @param subject [Grants::Subject] whose kind is the leave's
      # @param scope [Symbol] one of {SCOPES}
      # @param kind [Symbol] the subject's; given only by {#with}
      # @param from_tool_output [Boolean]
      # @raise [ArgumentError] for a subject that is no value, or a kind or scope outside its list
      def initialize(subject:, scope:, kind: nil, from_tool_output: false)
        raise ArgumentError, "subject must be a Grants::Subject, got #{subject.inspect}" unless
          subject.is_a?(Grants::Subject)

        kind ||= subject.kind
        raise ArgumentError, "kind must be one of #{KINDS}, got #{kind.inspect}" unless
          KINDS.include?(kind) && kind == subject.kind
        raise ArgumentError, "scope must be one of #{SCOPES}, got #{scope.inspect}" unless SCOPES.include?(scope)

        super(kind:, subject:, scope:, from_tool_output: from_tool_output ? true : false)
      end

      # @return [Boolean] whether it is asked every time, so that no held grant answers it
      def once? = scope == :once
    end
  end
end
