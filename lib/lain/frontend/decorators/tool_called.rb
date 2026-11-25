# frozen_string_literal: true

module Lain
  module Frontend
    module Decorators
      # One line per tool call, printed when it ends: the name and summary with the
      # outcome and the time. A start edge prints nothing, except as the running
      # line a caller asks for once a call has stayed open past its start delay.
      class ToolCalled
        # @param event [Telemetry::ToolCalled]
        # @param running [Boolean] render the start edge as a running line
        def initialize(event, running: false)
          @event = event
          @running = running
        end

        def line_shaped? = true

        def stamped? = true

        # @param theme [Frontend::Theme]
        # @return [String, nil] `name ▸ [call tag] tool summary`, plus `  outcome 400ms` once
        #   ended or ` … running` when asked to; nil for a start edge nobody asked to show
        def render(theme) = (theme.paint(:tool_header, [label, body].compact.join(" ")) if printed?)

        private

        def printed? = running? || @event.phase == "end"

        def running? = @running

        def body = [head, tail].compact.join("  ")

        def label = (@event.who unless @event.who.empty?)

        def head
          ["▸", "[#{@event.tool_use_id.to_s.chars.last(4).join}]", @event.tool, summary, running].compact.join(" ")
        end

        def running = ("… running" if running?)

        def summary = (@event.summary unless @event.summary.empty?)

        def tail
          return unless @event.phase == "end"

          "#{@event.outcome} #{elapsed}"
        end

        def elapsed
          millis = (@event.seconds * 1000).round
          millis < 1000 ? "#{millis}ms" : format("%<seconds>.1fs", seconds: @event.seconds)
        end
      end
    end
  end
end
