# frozen_string_literal: true

module Lain
  module Frontend
    module Decorators
      # The step an agent has moved on to, one line, led by the agent's name when a child holds it.
      class StepChanged
        def initialize(event) = @event = event

        def line_shaped? = true

        def stamped? = true

        # @param theme [Frontend::Theme]
        # @return [String] `name · step` for a child, the bare step for main
        def render(theme) = theme.paint(:tool_header, [label, @event.step].compact.join(" · "))

        private

        def label = (@event.who unless @event.who.empty?)
      end
    end
  end
end
