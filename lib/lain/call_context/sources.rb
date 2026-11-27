# frozen_string_literal: true

module Lain
  class CallContext
    # Where a call's grants and marks are read from, asked once per origin at dispatch. The real
    # readers are wired where the chat and the subagent seam are built; {NULL} answers for a run
    # that has none.
    class Sources
      # @param grants [#call] origin -> Array<String>
      # @param marks [#call] origin -> Set<Symbol>
      def initialize(grants:, marks:)
        @grants = grants
        @marks = marks
        freeze
      end

      # @param origin [Origin]
      # @return [Array<String>] grant subjects, e.g. "host:crates.io"
      def grants_for(origin) = @grants.call(origin)

      # @param origin [Origin]
      # @return [Set<Symbol>]
      def marks_for(origin) = @marks.call(origin)

      NULL = new(grants: ->(_origin) { [].freeze }, marks: ->(_origin) { Set[].freeze })
    end
  end
end
