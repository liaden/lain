# frozen_string_literal: true

module Lain
  module Frontend
    class Neovim
      class ApprovalView
        # What ONE parked call draws in lain://approval, and nothing else: no stamps, no ring, no decisions.
        # {ApprovalView} keeps the rendering and what a keypress does to it.
        #
        # `call` arrives computed, so a wrapped item runs `.inspect` on a tool's whole input once however many rows it
        # spans.
        class Row
          # A closed row is read in whatever window the human has, and 80 columns is the narrowest ordinary one, so a
          # row with no release sentence spends them all on {#head}; one with a sentence may use the fold's whole
          # width, which is what that sentence is worth.
          NARROW = 80

          # What stands where the call would, when nothing else fits beside what y does.
          OPEN = "(open the row)"

          # The room a requester gets first and the least it can be elided to; likewise a tool's name; a release
          # path's end.
          WHO = 16
          SMALL = 9
          PATH = 12

          # The least a target is elided to; below it the row says to open it instead.
          LEAST = 9

          # What `visible` rewrites, so that no typed text can draw as an escape, as the quote that closes a target,
          # or as the `[+` that opens an elision mark: a backslash, a quote, `[+`, and anything not printable ASCII.
          TYPED = /[\\"]|\[\+|\u{F0100}\h{3}|[^\x20-\x7e]/

          # The private-use characters {#safe} uses for its own purposes: one per byte that is not a character, and
          # the one that introduces a private-use character spelled out.
          TYPED_MARKER = /[\u{F0000}-\u{F01FF}]/
          ESCAPED = 0xF0100

          # {TYPED_MARKER} as the four bytes each is, for a string that is not all valid text.
          TYPED_BYTES = /\xF3\xB0[\x80-\x87][\x80-\xBF]/n

          # What a multibyte character of UTF-8 is, as bytes; and either a run of them, which stays, or a maximal run of
          # bytes that begin none, which does not.
          MULTIBYTE = "[\\xC2-\\xDF][\\x80-\\xBF]|\\xE0[\\xA0-\\xBF][\\x80-\\xBF]|" \
                      "[\\xE1-\\xEC\\xEE\\xEF][\\x80-\\xBF]{2}|\\xED[\\x80-\\x9F][\\x80-\\xBF]|" \
                      "\\xF0[\\x90-\\xBF][\\x80-\\xBF]{2}|[\\xF1-\\xF3][\\x80-\\xBF]{3}|" \
                      "\\xF4[\\x80-\\x8F][\\x80-\\xBF]{2}"
          INVALID_RUN = Regexp.new("(?:#{MULTIBYTE})+|((?:(?!#{MULTIBYTE})[\\x80-\\xFF])+)", Regexp::NOENCODING)

          CHANGING = %w[edit_file write_file].freeze

          # What an elision never cuts through: lain's own placeholder, and an escape `visible` wrote.
          WHOLE = Regexp.union(::Lain::Sensitivity::Regions::PLACEHOLDER_SHAPE,
                               /\\(?:[\\"abefnrtv]|\[\+|x\h\h|u\h{4}|u\{\h+\})/)

          Aim = Data.define(:text, :cwd, :hidden, :tail)
          private_constant :Aim

          # @param pending [Approval::Parked::Queue::Pending]
          # @param call [String] the pending's masked call face, computed once
          def initialize(pending, call)
            @pending = pending
            @call = call
          end

          # The whole row when it fits the narrowest window. Cut, its first line is a digest of its own ({#head})
          # rather than a prefix, because what a closed row must still say is WHICH call, and a prefix of a long row
          # is all preamble and reasons; the whole row stays beneath it, foldable away. An edit or a write has its
          # {Diff} after that, as lines of the same item.
          # @return [Array<String>]
          def lines
            whole = summary
            (whole.length <= NARROW ? [whole] : [Fold.cut(head)] + Fold.wrap(whole)) + block
          end

          # A block that cannot be drawn says so: a row with nothing beneath an edit reads as an edit of nothing.
          # @return [Array<String>] empty for a call that changes no file
          def block
            tool = @pending.tool.to_s
            return [] unless CHANGING.include?(tool)

            edit = tool == "edit_file"
            old = field("old_string") if edit
            new = edit ? field("new_string") : field("content")
            unless new.is_a?(String) && (!edit || old.is_a?(String))
              return [Diff.say("#{tool} not shown: its input is not text")]
            end

            Diff.new(old:, new:, label: tool, write: method(:written_out), mask: @pending.method(:masked),
                     prepare: method(:safe), guarded: -> { masked_input?(tool) }).lines
          end

          # {Frontend::ApprovalPolicy#prompt_for}'s facts in the terminal's own spelling. The release sentence is the
          # terminal's own ({Approval::Parked::Queue::Outstanding#preamble}), because `y` on a row is a FULL approval
          # signing `surface: "nvim"`: a row omitting it would let a human release a file's secrets having been shown
          # no warning.
          #
          # THE WHOLE ROW, never just the call, is what the body wraps. A body carrying only the call reads fine
          # until the cut falls INSIDE the preamble -- a deep enough path does it on its own -- and then "4 sensitive
          # regions outstanding" is in the buffer NOWHERE, on the one surface whose premise is that a human reads
          # what they approve.
          #
          # Both rows `lstrip`, which is not tidying: {Fold::INDENT} is the runtime's whole test for a continuation
          # line, so a line opening with it (a context naming NOBODY) reads as part of the item above.
          #
          # The choice sits in front of the call with the reasons, in the terminal's own sentence.
          # {Frontend::ApprovalPolicy.choice} masks it with the row's mask.
          # @return [String]
          def summary
            said = parenthesised([*reasons, *Frontend::ApprovalPolicy.choice(@pending)])
            "#{@pending.label}  #{@pending.outstanding.preamble}#{said}#{@call}  #{deadline}".lstrip
          end

          # The first line of a closed row, in the order of what must never be lost: who asks (elided), what a plain
          # y does, what a release would cost, and only then the call, which gets what is left. Two reads of one file
          # must differ here, or a y on the closed second row approves a command the human could not tell from the
          # first; so what is cut is marked where it is cut, with a count, and when even that does not fit the row
          # says to open it. What y does is in the row by construction, since nothing that can grow comes before it.
          # @return [String]
          def head
            limit = release.empty? ? NARROW : Fold::WIDTH
            [[WHO, nil, true], [WHO, nil, false], [WHO, SMALL, false], [SMALL, SMALL, false]].each do |who, tool, cwd|
              line = fitted(limit, who, tool, cwd) and return line
            end
            "#{requester(SMALL)}  #{face_part}#{release}#{OPEN}  #{rest}".lstrip
          end

          # @param width [Integer] at least {SMALL}
          # @return [String] who asks, elided in the middle so a long name still ends the way it does
          def requester(width = WHO) = fit(visible(@pending.label), width)

          # What a release of this call would cost, short: the count and the end of the path, since a path's end is
          # the file. The full sentence is the body's.
          # @return [String] empty when nothing is outstanding
          def release
            held = @pending.outstanding
            return "" unless held.any?

            "#{held.count} #{"region".pluralize(held.count)} in #{fit(visible(held.path), PATH, 0.75)}: "
          end

          # The tool and what it acts on, quoted, in `room` columns, then a count of whatever of the input is not
          # drawn: the rest of the input, a working directory that had to go, anything else. The target is masked,
          # then written with every control and non-ASCII character as an escape, and every backslash, quote and
          # `[+` escaped, so no typed text can draw as an escape, as the end of a target, or as a mark.
          #
          # @param room [Integer]
          # @param cwd [Boolean] whether a working directory the input names may take a share of the room
          # @param tool [Integer, nil] how wide the tool's name may be
          # @return [String, nil] nil when the room cannot hold even a marked target
          def glimpse(room, cwd: true, tool: nil)
            aim = target
            name = fit(visible(@pending.tool.to_s), tool)
            place = cwd ? place_for(aim, room) : ""
            mark = mark_for(aim.hidden + (cwd ? 0 : aim.cwd.to_s.length))
            space = room - name.length - 3 - place.length - mark.length
            quoted(aim, space) { |inside| %(#{name} "#{inside}"#{place}#{mark}) }
          end

          private

          def masked_input?(tool)
            @pending.masked("#{tool}(#{@pending.input.inspect})").match?(::Lain::Sensitivity::Regions::PLACEHOLDER_SHAPE)
          end

          def fitted(limit, who, tool, cwd)
            lead = "#{requester(who)}  #{face_part}#{release}"
            call = glimpse(limit - lead.length, cwd:, tool:) or return
            "#{lead}#{call}  #{rest}".lstrip
          end

          def quoted(aim, space)
            return unless aim.text.length <= space || space >= LEAST

            yield elide(aim.text, space, aim.tail)
          end

          def face_part = (face = Frontend::ApprovalPolicy.short_choice(@pending)) ? "(#{face}) " : ""

          def rest = "#{parenthesised([*@pending.containment.note, *@pending.reasons.map(&:to_s)])}#{deadline}"

          def fit(text, width, tail = 0.5)
            width && text.length > width ? Fold.middle(text, width, whole: WHOLE, tail:) : text
          end

          def elide(text, room, tail) = text.length <= room ? text : Fold.middle(text, room, whole: WHOLE, tail:)

          # What the call acts on, and how much of the input the row will not draw.
          def target
            @target ||= if path_target? then aimed_at_path
                        elsif command.is_a?(String) then aimed_at_command
                        else Aim.new(shown(@pending.input.inspect), nil, 0, 0.5)
                        end
          end

          def aimed_at_path = Aim.new(shown(@pending.path), session_cwd, weight(others([path_field])), 0.75)

          def aimed_at_command
            named = field("cwd")
            named = nil unless named.is_a?(String)
            hidden = weight(others(named ? %w[command cwd] : %w[command]))
            Aim.new(shown(command), named ? shown(named) : session_cwd, hidden, 0.5)
          end

          # Where the session runs the call, when it names a relative path there and that is not the directory the
          # chat itself runs in: two worktrees can park the same command under the same name.
          def session_cwd
            here = @pending.cwd.to_s
            shown(here) if here != Dir.pwd && relative?
          end

          # A path that is not valid text cannot be told, and is taken to be relative: showing where it lands is the
          # safe error.
          def relative?
            @pending.cwd_face
          rescue ArgumentError, EncodingError
            true
          end

          def place_for(aim, room)
            aim.cwd ? %( in "#{elide(aim.cwd, [room / 4, LEAST].max, 0.75)}") : ""
          end

          def mark_for(hidden) = hidden.positive? ? " [+#{hidden}]" : ""

          def path_target? = @pending.tool != Approval::Parked::Queue::BASH && @pending.path

          def path_field = ::Lain::Sensitivity::Policy::PATH_FIELDS[@pending.tool.to_s]

          def command = field("command")

          def field(name)
            input = @pending.input
            input.is_a?(Hash) ? input.fetch(name) { input[name.to_sym] } : nil
          end

          # @return [Hash] the input but for the keys the row draws
          def others(drawn)
            input = @pending.input
            input.is_a?(Hash) ? input.reject { |key, _| drawn.include?(key.to_s) } : {}
          end

          def weight(pairs) = pairs.sum { |key, value| key.to_s.length + text_length(value) }

          def text_length(value) = @pending.masked(safe(value.is_a?(String) ? value : value.inspect)).length

          # Text in the one encoding the row works in, with nothing in it the row could mistake for its own markers: a
          # byte that is not a character becomes a private-use character, one per byte, so a mask never meets an
          # invalid string and {#visible} can still write each byte; and a private-use character already in the text
          # is spelled out first, so it is not taken for one of those. Runs, not characters: a megabyte of invalid
          # bytes is a handful of matches rather than a megabyte of them.
          def safe(text)
            text = utf8(text)
            return text.gsub(TYPED_MARKER) { spelled(_1) } if text.valid_encoding?

            bytes = text.b.gsub(TYPED_BYTES) { spelled(_1.dup.force_encoding(Encoding::UTF_8)).b }
            bytes.gsub(INVALID_RUN) { Regexp.last_match(1) ? markers(_1).b : _1 }.force_encoding(Encoding::UTF_8)
          end

          def utf8(text)
            text = text.to_s
            return text.dup.force_encoding(Encoding::UTF_8) if text.encoding == Encoding::BINARY

            text.encoding == Encoding::UTF_8 ? text : text.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
          end

          def spelled(char) = [ESCAPED].pack("U") + (char.ord - 0xF0000).to_s(16).upcase.rjust(3, "0")

          def markers(bad) = bad.unpack("C*").map! { 0xF0000 + _1 }.pack("U*")

          def shown(text) = written_out(@pending.masked(safe(text)))

          def visible(text) = written_out(safe(text))

          # Every character that is not printable ASCII, and every backslash, quote and `[+`, as an escape.
          def written_out(text)
            text.gsub(TYPED) do |char|
              case char
              when "\\" then "\\\\"
              when '"' then '\\"'
              when "[+" then "\\[+"
              else spelled_out(char)
              end
            end
          end

          def spelled_out(char)
            if char.start_with?([ESCAPED].pack("U")) && char.length == 4
              return format("\\u{%X}",
                            0xF0000 + char[1..].hex)
            end

            (0xF0000..0xF00FF).cover?(char.ord) ? format("\\x%02X", char.ord - 0xF0000) : char.dump[1..-2]
          end

          def deadline = "#{@pending.remaining_face} left, #{@pending.settles_at_face}"

          def reasons = [*@pending.reasons.map(&:to_s), *@pending.containment.note]

          def parenthesised(said) = said.empty? ? "" : "(#{said.join("; ")}) "
        end
      end
    end
  end
end
