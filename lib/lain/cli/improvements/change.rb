# frozen_string_literal: true

require "prism"

module Lain
  module CLI
    class Improvements
      # One verb line appended to a config file: whether it loosens access, how it
      # reads as a diff, and whether the file it would make still ends in exactly
      # that line. The one home of the list a plain `y` may rely on.
      class Change
        # Rows that can only refuse. Nothing else is safe to wave through: a verb that
        # looks cosmetic (`theme`) can hide the approval prompt, `roles` picks the model,
        # and `approval` timeouts and `budget` are limits, so every other call loosens.
        TIGHTENING_ROWS = %i[deny deny_tool].freeze

        CONTEXT = 3

        # @param call [Config::VerbLine::Call] the line, already checked
        # @param line [String] the verb line as stored
        # @param current [String] the file's bytes, "" when it does not exist
        # @param file [String] the path the diff names
        def initialize(call:, line:, current:, file:)
          @call = call
          @line = line
          @current = current.empty? || current.end_with?("\n") ? current : "#{current}\n"
          @file = file
        end

        # @return [String] the file with the line as its last row
        def updated = "#{@current}#{@line}\n"

        def loosens? = !tightens?

        # @return [String] a unified diff of the append, the last rows as context
        def diff
          context = @current.lines.last(CONTEXT).map(&:chomp)
          ["--- #{@current.empty? ? File::NULL : @file}", "+++ #{@file}", hunk(@current.lines.size, context.size),
           *context.map { |row| " #{row}" }, "+#{@line}"].join("\n")
        end

        # Parses the result rather than trusting the parts: a file ending in `approval do`,
        # a backslash or `__END__` would swallow the appended line into something else.
        #
        # @raise [Improvements::Refused]
        def check!
          result = Prism.parse(updated)
          raise Improvements::Refused, "#{@file} does not parse as Ruby, so nothing was added" if result.failure?

          raise Improvements::Refused, "#{@file} holds text after __END__, so nothing was added" if result.data_loc

          *earlier, last = result.value.statements.body
          refuse_declared(earlier)
          return if ends_in_line?(last)

          raise Improvements::Refused, "#{@file} would not end in the line, so nothing was added"
        end

        private

        def tightens?
          return false unless @call.verb == :approval && @call.kwargs.empty?

          rows = @call.block.to_a
          rows.any? && rows.all? { |row| TIGHTENING_ROWS.include?(row.verb) }
        end

        def refuse_declared(statements)
          return unless statements.any? { |node| plain_call?(node) && node.name == @call.verb }

          raise Improvements::Refused, "#{@file} already declares #{@call.verb}; change that line by hand"
        end

        def ends_in_line?(node)
          node.location.start_line == updated.lines.size
        end

        def plain_call?(node) = node.is_a?(Prism::CallNode) && node.receiver.nil?

        # A diff with no context counts from the line before it, as unified diffs do.
        def hunk(total, context)
          start = context.zero? ? 0 : total - context + 1
          "@@ -#{span(start, context)} +#{span(context.zero? ? 1 : start, context + 1)} @@"
        end

        def span(start, count) = count == 1 ? start.to_s : "#{start},#{count}"
      end
    end
  end
end
