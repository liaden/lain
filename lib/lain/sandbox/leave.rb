# frozen_string_literal: true

module Lain
  module Sandbox
    Leave = Data.define(:kind, :subject, :scope, :from_tool_output)

    # What a call needs that the sandbox's profile does not hold: one grant subject, and how long its answer lasts.
    # A `:once` leave is asked every time and never settled by a held grant.
    class Leave
      KINDS = %i[danger device write install host].freeze
      SCOPES = %i[once session].freeze

      def initialize(kind:, subject:, scope:, from_tool_output: false)
        raise ArgumentError, "kind must be one of #{KINDS}, got #{kind.inspect}" unless KINDS.include?(kind)
        raise ArgumentError, "scope must be one of #{SCOPES}, got #{scope.inspect}" unless SCOPES.include?(scope)

        super(kind:, subject: -subject.to_s, scope:, from_tool_output: from_tool_output ? true : false)
      end
    end
  end
end
