# frozen_string_literal: true

module Lain
  module Frontend
    module Decorators
      # A call the judge denied, or an earlier approval let run again, as one line the frontend stamps. A fresh
      # judge approval prints nothing: the escalation record in the journal already says the judge ran.
      class JudgeRuled
        # A model-written command can run to kilobytes; the line is a reminder, not a copy.
        WIDTH = 120
        UNSAFE = /[[:cntrl:]\p{Cf}]/
        SAID = { "denied" => "the judge denied",
                 "remembered" => "the judge approved this earlier:",
                 "human_remembered" => "you approved this earlier:" }.freeze
        REMINDERS = %w[remembered human_remembered].freeze

        def initialize(event) = @event = event

        def line_shaped? = true

        def stamped? = true

        # @param theme [Frontend::Theme] dims a remembered approval, which is a reminder rather than news
        # @return [String, nil] `the judge denied tool(input)`, or the dim
        #   `the judge approved this earlier: tool(input)` or `you approved this earlier: tool(input)`;
        #   nil for an approval
        def render(theme)
          return if @event.verdict == "approved"

          line = "#{SAID.fetch(@event.verdict)} #{@event.call.gsub(UNSAFE, " ").truncate(WIDTH)}"
          REMINDERS.include?(@event.verdict) ? theme.paint(:label, line) : line
        end
      end
    end
  end
end
