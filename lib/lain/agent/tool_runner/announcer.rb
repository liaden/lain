# frozen_string_literal: true

module Lain
  class Agent
    class ToolRunner
      # Draws the tool-call line a call's two edges show. A child's display is also the session journal, and
      # the start edge is its one record of which spawn made the call; the main chat's is display only.
      # Nothing here may fail a tool run.
      class Announcer
        TARGET_KEYS = %w[path file_path command pattern query url].freeze

        # One call in flight; {#finish} or, failing that, {#abandon} closes it.
        class Call
          def initialize(announcer, tool_use, context, call_context)
            @announcer = announcer
            @tool_use = tool_use
            @context = context
            @call_context = call_context
            @started = announcer.clock.call
            @open = true
            announcer.emit(tool_use, context, call_context, "start")
          end

          def finish(block) = close { ended(@announcer.outcome(block, @context)) }

          def abandon = close { ended("interrupted") }

          private

          def ended(outcome)
            seconds = @announcer.clock.call - @started
            @announcer.emit(@tool_use, @context, @call_context, "end", outcome:, seconds:)
          end

          def close
            return unless @open

            @open = false
            yield
          end
        end

        # Shows nothing and builds nothing: a Null display never pays for masking.
        class Silent
          def begin(*) = self
          def finish(_block) = nil
          def abandon = nil
        end

        def self.for(display:, mask:, clock:)
          display.is_a?(Channel::Null) ? Silent.new : new(display:, mask:, clock:)
        end

        # @return [#call] the monotonic clock a call's duration is read from
        attr_reader :clock

        # @param display [#<<] where the lines go
        # @param mask [Sensitivity::LineMask] what a line is masked with
        # @param clock [#call] the monotonic clock a call's duration is read from
        def initialize(display:, mask:, clock:)
          @clock = clock
          @display = display
          @mask = mask
        end

        def begin(tool_use, context, call_context) = Call.new(self, tool_use, context, call_context)

        # @api private
        def emit(tool_use, context, call_context, phase, outcome: nil, seconds: nil)
          @display << Telemetry::ToolCalled.new(tool_use_id: tool_use.id, tool: tool_use.name,
                                                summary: summary(tool_use, context), phase:, outcome:, seconds:,
                                                spawn: call_context.spawn.to_s)
        # A display line is best effort: losing one must never fail the tool it describes.
        rescue StandardError
          nil
        end

        # @api private
        def outcome(block, context)
          return "ok" unless block["is_error"]

          "failed #{masked(shown_failure(block), context)}".strip
        end

        private

        def shown_failure(block)
          Tool::ResultBlock.wrap(block).human || block["content"].to_s.lines.first.to_s.chomp
        end

        def summary(tool_use, context)
          input = tool_use.input
          text = input.is_a?(Hash) ? target(input).to_s.lines.first.to_s.chomp : ""
          clipped(masked(text, context))
        end

        def target(input)
          key = TARGET_KEYS.find { |name| input[name].is_a?(String) }
          key ? input[key] : input.values.find { |value| value.is_a?(String) }
        end

        def masked(text, context) = @mask.text(text, context)

        # Cut after masking, so a secret is never left half-cut and unrecognisable, and
        # past the end of any placeholder the cut lands in.
        def clipped(text)
          cut = StatusFeed::Fleet::Row.clamped(text)
          return text if cut == text

          kept = cut.delete_suffix(StatusFeed::Fleet::Row::ELLIPSIS)
          "#{text[0, whole_placeholder_end(text, kept.size)]}#{StatusFeed::Fleet::Row::ELLIPSIS}"
        end

        def whole_placeholder_end(text, cut)
          inside = text.to_enum(:scan, Sensitivity::Regions::PLACEHOLDER_SHAPE).map { Regexp.last_match }
                       .find { |found| found.begin(0) < cut && cut < found.end(0) }
          inside ? inside.end(0) : cut
        end
      end
    end
  end
end
