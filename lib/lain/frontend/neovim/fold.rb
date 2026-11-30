# frozen_string_literal: true

module Lain
  module Frontend
    class Neovim
      # The one hard-wrap value {ApprovalView} and {InboxView} both render by,
      # in its own file rather than on either of them: it belongs to neither
      # view, and a constant read off a sibling makes one view the other's
      # dependency for a measurement that is really the pane's.
      #
      # `INDENT` is the runtime's own boundary test: `05_records.lua`'s
      # `CONTINUATION` pattern is this string anchored, so "does this line
      # start a record" is answerable on the editor side without parsing the
      # record's own text. Ruby is authoritative -- the Lua pattern is written
      # to match this constant, never the other way -- and `fold_spec.rb`
      # pins the two together by reading the Lua source.
      module Fold
        # The cockpit nvim pane measures 110 columns; this leaves room for
        # `10_folds.lua`'s "  (+N lines)" marker so a closed item still sits on
        # one screen line.
        WIDTH = 96

        # See the module doc: the Lua side's `CONTINUATION` pattern is this
        # string anchored, so changing it here changes what the editor reads
        # as a record's boundary.
        INDENT = "  "

        # ASCII, so a font with no ellipsis glyph shows a cut rather than a
        # replacement box.
        ELISION = "..."

        # A hard wrap, NEVER at a word boundary: what is folded here is bytes
        # that must survive intact (a command, a question's verbatim prose),
        # and a word-boundary break would still be legibility-only while
        # costing the property that the wrapped body is byte-for-byte the
        # input. `/m` carries a newline into a chunk rather than dropping it.
        BODY = /.{1,#{WIDTH - INDENT.length}}/m

        # The narrowest {.middle} will work in: a mark, and a character either side of it.
        MIDDLE = 9

        # The longest a span {.middle} is told to keep whole may be, which is all of the text around a cut it has to
        # look at to know whether the cut falls inside one.
        SPAN = 32

        module_function

        # The whole of a fold: unchanged when it already fits, or a cut first
        # line plus its indented remainder when it does not. This is the
        # shape both {ApprovalView::Row#lines} and {InboxView::Row#lines} draw
        # from a single string; a view folding two different strings (a
        # summary cut, a separately-wrapped whole) calls {.cut} and {.wrap}
        # directly instead of this.
        # @return [Array<String>]
        def lines(text) = text.length <= WIDTH ? [text] : [cut(text)] + wrap(text)

        # The first line alone: the text verbatim if short enough, otherwise
        # cut to leave room for {ELISION} at the end.
        def cut(text) = text.length <= WIDTH ? text : text[0, WIDTH - ELISION.length] + ELISION

        # The text in `width` columns with its MIDDLE replaced by `[+N]`, N being how many characters that hid: a
        # command's start says what it is and its end says what it does, and a mark at the place says that
        # something is missing and how much, which a cut at the end cannot. A span matching `whole` is never
        # split: one that straddles an end is left out entirely, so a placeholder is not torn in half.
        #
        # @param text [String]
        # @param width [Integer]
        # @param whole [Regexp, nil] spans to keep or drop as a unit
        # @param tail [Float] how much of what stays is the end: a path is read from its end, a command from both
        # @return [String] `text` when it fits, else at most `width` columns, give or take a digit
        # @raise [ArgumentError] for text that is not ASCII (a caller escapes first, so nothing is cut mid-character
        #   or drawn two columns wide) and for a width below {MIDDLE}, where the mark would not fit
        def middle(text, width, whole: nil, tail: 0.5)
          raise ArgumentError, "Fold.middle takes ASCII, so a caller escapes first" unless text.ascii_only?
          raise ArgumentError, "no room for a mark in #{width} columns" if width < MIDDLE

          return text if text.length <= width

          keep = middle_keep(text.length, width)
          left = (keep * (1 - tail)).round
          head_end = even_end(text, away_from(text, left, whole) { |span| span.begin(0) })
          tail_start = away_from(text, text.length - (keep - left), whole) { |span| span.end(0) }
          "#{text[0, head_end]}[+#{tail_start - head_end}]#{text[tail_start..]}"
        end

        # `index`, or the one before it when an odd run of backslashes ends there: a mark written after a lone
        # backslash reads as the escaped `\[+` a caller spells for text of its own, so a cut there forges text.
        #
        # @param text [String]
        # @param index [Integer] where a cut ends what is kept
        # @return [Integer]
        def even_end(text, index) = backslashes_before(text, index).odd? ? index - 1 : index

        # How long the run of backslashes that ends at `index` is, found in one look back and not by counting them
        # off, since a run of a megabyte is a plausible command.
        def backslashes_before(text, index)
          return 0 if index.zero?

          index - 1 - (text.rindex(/[^\\]/, index - 1) || -1)
        end
        private_class_method :backslashes_before

        # How many characters stay once the mark, whose width depends on its own count, is paid for.
        def middle_keep(length, width)
          once = width - "[+#{length - width}]".length
          width - "[+#{length - once}]".length
        end
        private_class_method :middle_keep

        # `index`, or where the span of `whole` reaching across it starts or ends, as the block picks.
        #
        # @param text [String]
        # @param index [Integer]
        # @param whole [Regexp, nil]
        # @yieldparam span [MatchData] the span reaching across `index`
        # @yieldreturn [Integer] the offset within the span to move to
        # @return [Integer]
        def away_from(text, index, whole)
          return index unless whole

          seen, offset = window(text, index)
          span = seen.to_enum(:scan, whole).map { Regexp.last_match }.find do |found|
            offset + found.begin(0) < index && index < offset + found.end(0)
          end
          span ? yield(span) + offset : index
        end

        # The slice of `text` that can hold a span reaching across `index`, and where it starts: {SPAN} either side,
        # so a cut costs the same in a command of a megabyte as in one of a line. It starts on a pair boundary of any
        # run of backslashes it begins in, since a scan that begins inside one pairs them wrongly and takes the lead
        # of an escape for half of a pair.
        #
        # @return [Array(String, Integer)]
        def window(text, index)
          from = [index - SPAN, 0].max
          from += 1 if backslashes_before(text, from).odd?
          [text[from, index + SPAN - from], from]
        end
        private_class_method :window

        # The text, hard-wrapped at {WIDTH} and marked with {INDENT} so the
        # runtime's `CONTINUATION` test finds every line of it.
        # @return [Array<String>]
        def wrap(text) = text.scan(BODY).map { |part| INDENT + part }

        # The wrap repeats the indent on every continuation row, which is what
        # keeps the runtime's `CONTINUATION` test true for a wrapped group.
        # @return [Array<String>]
        def prose_wrap(text) = Wrap.call(INDENT + text, width: WIDTH).split("\n")
      end
    end
  end
end
