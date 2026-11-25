# frozen_string_literal: true

module Lain
  module Tools
    class Subagent < Tool
      # A child's display, stamping the child's name on each tool call it forwards so the
      # chat pane can say whose line it is. A grandchild's call passes through its own
      # labelled display first, so a call that already names an agent keeps that name.
      class LabelledDisplay
        # @param inner [#<<] the display this one forwards to
        # @param label [String] the agent's name
        def initialize(inner, label:)
          @inner = inner
          @label = label
        end

        def <<(event)
          @inner << (stamp?(event) ? event.with(who: @label) : event)
        end

        private

        def stamp?(event) = event.is_a?(Telemetry::ToolCalled) && event.who.empty?
      end
    end
  end
end
