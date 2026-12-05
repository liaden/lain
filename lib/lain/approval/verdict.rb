# frozen_string_literal: true

require "active_support/core_ext/object/blank"

module Lain
  module Approval
    # What a human's answer, a silence default or a gate decision can be:
    # approve, hold or deny, each with an optional note. A closed sum, so a
    # stray `true` or symbol fails loudly instead of answering in silence.
    #
    # `scope` is how far an approval reaches: `:project` lets it stand for
    # calls like it, `:once` for this call alone.
    #
    # A row that asks to leave the sandbox names 1 grant, which a plain approval takes; the grant is a string id,
    # `kind:subject`, a label for the human and the journal that nothing parses.
    module Verdict
      SCOPES = %i[project once].freeze
      GRANTS = %i[unconfined unmask].freeze
      GRANT_SEPARATOR = ":"

      Base = Data.define(:note, :scope) do
        def initialize(note: nil, scope: :project)
          super(note: clean(note), scope: checked(scope))
        end

        def approved? = false
        def held? = false
        def denied? = false
        def once? = scope == :once

        private

        def checked(scope)
          raise ArgumentError, "scope must be :project or :once, got #{scope.inspect}" unless SCOPES.include?(scope)
          raise ArgumentError, "only an approval can choose the :once scope" if scope != :project && !approved?

          scope
        end

        def clean(note)
          unless note.nil? || note.is_a?(String)
            raise ArgumentError,
                  "note must be a String or nil, got #{note.inspect}"
          end

          note.presence&.dup&.freeze
        end
      end
      private_constant :Base

      Approve = Class.new(Base) { def approved? = true }
      Hold = Class.new(Base) { def held? = true }
      Deny = Class.new(Base) { def denied? = true }

      VARIANTS = [Approve, Hold, Deny].freeze

      # @param kind [Symbol] one of {GRANTS}
      # @param subject [String] what the grant is for: the call it runs unconfined, or the files it unmasks
      # @return [String] the grant's id
      # @raise [ArgumentError] for a kind outside {GRANTS}
      def self.grant(kind, subject)
        raise ArgumentError, "a grant is one of #{GRANTS.join(", ")}, got #{kind.inspect}" unless GRANTS.include?(kind)

        "#{kind}#{GRANT_SEPARATOR}#{subject}".freeze
      end

      # @param value [Approve, Hold, Deny]
      # @return [Approve, Hold, Deny] the same value
      # @raise [ArgumentError] for anything that is not one of the 3 variants
      def self.coerce(value)
        return value if VARIANTS.any? { value.is_a?(_1) }

        raise ArgumentError, "not a verdict: #{value.inspect}; expected Approve, Hold or Deny"
      end
    end
  end
end
