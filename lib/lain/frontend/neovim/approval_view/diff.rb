# frozen_string_literal: true

module Lain
  module Frontend
    class Neovim
      class ApprovalView
        # The lines an edit or a write draws beneath its {ApprovalView::Row}, in the fold's own indent so the runtime
        # reads them as part of the item above.
        #
        # A diff is the one place a human is shown a file's own text beside a `y`, so it draws plain text or none: it is
        # withheld whole when the row's mask would change the two texts joined, either one alone, or the call's input.
        # Joined with line breaks round the seam so line anchors hold there, and alone because some patterns need a
        # text's own start.
        #
        # A line's first character after the indent is its mark, so content beginning with `-`, `+` or the indent
        # cannot pass for one, and a header or note begins with `@` or `\`, which no mark is. Everything is bounded,
        # because drawing runs on the reactor under the view's lock and a write can be a megabyte.
        class Diff
          MAX_LINES = 40

          # Per side, counted on bytes before any masking, which is the dear part.
          MAX_BYTES = 16 * 1024
          MAX_SIDE_LINES = 400

          ROOM = Fold::WIDTH - Fold::INDENT.length - 1
          COUNT = 10
          CONTEXT = 20

          # Writing a line out is a conversion per unusual character, and it only ever lengthens, so no more of a line
          # than its room is converted.
          WINDOW = ROOM

          NO_NEWLINE = "\\ No newline at the end of this text"

          # A private-use character that the row spells out of any text before it gets here, so no text holds the seam.
          SEAM = "\n\u{F0000}\n"

          # Where a spelled-out private-use character is, which a window never starts inside.
          UNSPLIT = /#{[Row::ESCAPED].pack("U")}\h{3}/

          Line = Data.define(:text, :bare)

          # @param line [String] what stands between the `@@` marks
          # @return [String]
          def self.say(line) = "#{Fold::INDENT}@@ #{line} @@"

          # @param old [String, nil] nil for a write
          # @param new [String]
          # @param write [#call] spells a line out as the row spells what it draws
          # @param mask [#call] the row's mask, which takes a text
          # @param prepare [#call] makes a text one the row works in
          # @param label [String] the tool, already spelled out
          # @param guarded [#call] whether the row's own masking withholds anything in the call's input. It reads the
          #   input by the names of its keys, as a text alone cannot, and the texts are masked by something else, so
          #   what it withheld may be shown here unless the diff is withheld as a whole
          def initialize(old:, new:, write:, mask:, prepare:, label:, guarded: -> { false })
            @old = old
            @new = new
            @write = write
            @mask = mask
            @prepare = prepare
            @label = label
            @guarded = guarded
          end

          # @return [Array<String>] a header, the changed lines, and a note where some were left out; or the one line
          #   saying why none are drawn
          def lines = @lines ||= build

          private

          def build
            return [too_large] if too_large?

            @old = @prepare.call(@old) if @old
            @new = @prepare.call(@new)
            return [header([], [])] if @old == @new

            return [say("not shown: what it changes holds a secret")] if withheld?

            drawn_lines(*changed(rows(@old), rows(@new)))
          end

          def drawn_lines(gone, came)
            took_gone, took_came = shares(gone.size, came.size)
            shown = marked("-", gone, came, took_gone) + marked("+", came, gone, took_came)
            [header(gone, came), *shown, *note(gone.size - took_gone, came.size - took_came)]
          end

          def say(line) = self.class.say("#{@label} #{line}")

          def too_large?
            [@old, @new].compact.any? { _1.bytesize > MAX_BYTES || count(_1) > MAX_SIDE_LINES }
          end

          def too_large
            counts = [("-#{count(@old)}" if @old), "+#{count(@new)}"].compact.join(" ")
            say("#{counts} lines, #{[@old, @new].compact.sum(&:bytesize)} bytes: too large to show")
          end

          # Bytes, since the text may not be valid and counting characters of one raises.
          def count(text)
            bytes = text.b
            bytes.count("\n") + (bytes.empty? || bytes.end_with?("\n") ? 0 : 1)
          end

          def withheld?
            return true if @guarded.call

            texts = @old ? [@new, @old, "#{@old}#{SEAM}#{@new}"] : [@new]
            texts.any? { |text| @mask.call(text) != text }
          end

          def rows(text)
            text ? text.each_line.map { |line| Line.new(line.delete_suffix("\n"), !line.end_with?("\n")) } : []
          end

          def header(gone, came)
            counts = [("-#{gone.size}" if @old), "+#{came.size}"].compact.join(" ")
            say("#{counts}#{" (no change)" if @old && gone.empty? && came.empty?}")
          end

          def note(gone, came)
            counts = [("-#{gone}" if gone.positive?), ("+#{came}" if came.positive?)].compact
            counts.empty? ? [] : [self.class.say("not shown: #{counts.join(" ")} lines")]
          end

          # How many of each side's lines are drawn: at least half the room each, unless the other needs less.
          def shares(gone, came)
            took_gone = [gone, MAX_LINES - [came, MAX_LINES / 2].min].min
            [took_gone, [came, MAX_LINES - took_gone].min]
          end

          def marked(mark, rows, others, took)
            rows.first(took).each_with_index.flat_map do |line, at|
              [drawn(mark, line, others[at]), *(["#{Fold::INDENT}#{NO_NEWLINE}"] if line.bare && ending?)]
            end
          end

          def drawn(mark, line, partner)
            start = partner ? window_start(line.text, partner.text) : 0
            slice = line.text[start, WINDOW]
            shown = clip(@write.call(slice), ROOM, start, line.text.length - start - slice.length)
            "#{Fold::INDENT}#{mark}#{shown}"
          end

          # An unterminated last line on both sides is not a change, and a note under every line of a one-line edit
          # would bury it.
          def ending?
            return !@new.empty? && !@new.end_with?("\n") unless @old

            @old.end_with?("\n") != @new.end_with?("\n")
          end

          # Lines keep their terminators while compared, so a change of line ending is a change.
          def changed(before, after)
            lead = common(before, after)
            trail = common(before.drop(lead).reverse, after.drop(lead).reverse)
            [before.drop(lead).take(before.size - lead - trail), after.drop(lead).take(after.size - lead - trail)]
          end

          def common(one, other)
            reach = [one.size, other.size].min
            (0...reach).find { |at| one[at] != other[at] } || reach
          end

          # A change past the width would be cut off, so a line is read from just before it.
          def window_start(text, other)
            same = common_prefix(text, other)
            return 0 if same < ROOM - COUNT - CONTEXT

            Fold.away_from(text, same - CONTEXT, UNSPLIT) { _1.begin(0) }
          end

          def common_prefix(one, other)
            low = 0
            high = [one.length, other.length].min
            while low < high
              mid = (low + high + 1) / 2
              one[0, mid] == other[0, mid] ? low = mid : high = mid - 1
            end
            low
          end

          # `before` and `after` are what lies beyond the text on either side. Cutting only between whole spans also
          # keeps a mark from following a lone backslash.
          def clip(text, room, before, after)
            head = before.zero? ? "" : "[+#{before}]"
            space = room - head.length
            return "#{head}#{text}" if after.zero? && text.length <= space

            stop = Fold.away_from(text, space - COUNT, Row::WHOLE) { |span| span.begin(0) }
            "#{head}#{text[0, stop]}[+#{text.length - stop + after}]"
          end
        end
      end
    end
  end
end
