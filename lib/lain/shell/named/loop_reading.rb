# frozen_string_literal: true

require "strscan"

module Lain
  module Shell
    class Named
      # A `for` loop over plain words, read as its body once per word, so each
      # pass names the paths its stages name.
      #
      # The loop is read off the source text, so the grammar has to agree with
      # that reading: it parsed clean, and the only bytes it left unread are the
      # loop's own `for`, name, `in`, `do` and `done`. A body holding a `do`,
      # `done` or `for` of its own could end the loop where bash would not, so
      # it is not read. A word is a bare run that bash neither splits, globs nor
      # expands, so the body sees exactly its text. The name is lowercase,
      # because bash's own variables, PATH and IFS among them, are not.
      #
      # A body may open with assignments of such a word, `f=logs/$i.err;`,
      # each read into the rest of the pass the same way. Unrolling makes a
      # command less opaque, so a body is not read where a name could change
      # under it some other way: an assignment to it, a builtin that assigns
      # a name it is handed, or a pass `break` or `continue` cuts short. A
      # builtin the walk already refuses where it runs, `eval` or `declare`,
      # is left to the walk, so a body that only passes its name as a word
      # stays readable.
      #
      # @api private
      class LoopReading
        NAME = /[a-z][a-z0-9_]*/
        WORD = %r{[A-Za-z0-9._/+,:@%=-]+}
        LOOP = /
          \A\s*for[ \t]+(?<name>#{NAME})[ \t]+in(?<words>(?:[ \t]+#{WORD})+)[ \t]*[;\n]
          \s*do\s(?<body>.*)[;\n]\s*done\s*\z
        /mx
        KEYWORDS = %w[for do done].freeze
        # Each the walk reads as a plain program: `break` and `continue` end a pass early, `trap` runs code
        # later, and the rest assign a name they are handed.
        REFUSED_TOKENS = (KEYWORDS + %w[break continue read readarray mapfile getopts wait let trap]).freeze
        # `printf -v` assigns, its name attached or not, and the walk reads printf as a plain program.
        PRINTF_SETS = /\bprintf\b[^;&|\n]*\s-v/
        ASSIGNMENT = /\A\s*(?<name>#{NAME})=(?<value>#{WORD})[ \t]*[;\n]/
        # A value bash would read as grammar once written in its place.
        RESERVED = %w[if then else elif fi case esac for select while until do done in function time coproc].freeze
        TOKEN_GAP = /[\s;&|()<>]+/
        FOR = "for_statement"
        # Copied as written: bash expands no `$` inside single quotes or after a backslash.
        LITERAL = /'[^']*'|\\./m
        COMMENT = "#"
        SINGLE = "'"
        DOUBLE = '"'

        # @param result [Parse::Result]
        # @return [Parse::Result, nil] the body's passes, one per line, parsed;
        #   nil for anything but a whole loop this object can read
        def self.unrolled(result)
          return unless result.kinds.include?(FOR) && result.breakages.empty?

          found = LOOP.match(result.source)
          new(found).unrolled if found && agrees?(result, found)
        end

        def self.agrees?(result, found)
          unread = result.uncovered.map { result.source.byteslice(_1) }
          body = found[:body]
          unread == ["for", found[:name], "in", "do", "done"] && quotes_read?(body) &&
            !body.split(TOKEN_GAP).intersect?(REFUSED_TOKENS) && !body.match?(PRINTF_SETS) &&
            !Variable.new(found[:name]).assigned_in?(body)
        end

        # {LITERAL} cannot tell a `'` inside double quotes or a comment from
        # one that opens a single-quoted span, so a body where that could
        # matter is not read.
        def self.quotes_read?(body) = !body.include?(COMMENT) && !(body.include?(SINGLE) && body.include?(DOUBLE))
        private_class_method :agrees?, :quotes_read?

        # @param found [MatchData] of {LOOP}
        def initialize(found)
          @words = found[:words].split
          @body = found[:body]
          @variables = Hash.new { |known, name| known[name] = Variable.new(name) }
          @loop = @variables[found[:name]]
        end

        # A newline between passes, not a `;`, so a comment ending one pass
        # cannot swallow the next.
        #
        # @return [Parse::Result]
        def unrolled = Parse.new.call(@words.map { pass(_1) }.join("\n"))

        private

        def pass(word) = with_assignments_read(substituted(@body, @loop.reference, word))

        # A refused assignment stays in the text, where the walk reads it as opaque.
        def with_assignments_read(text)
          found = ASSIGNMENT.match(text)
          variable = found && @variables[found[:name]]
          return text unless variable && bindable?(variable, found)

          with_assignments_read(substituted(found.post_match, variable.reference, found[:value]))
        end

        def bindable?(variable, found)
          !RESERVED.include?(found[:value]) && !variable.assigned_in?(found.post_match)
        end

        def substituted(text, reference, value)
          scanner = StringScanner.new(text)
          out = +""
          out << (scanner.scan(LITERAL) || (scanner.scan(reference) && value) || scanner.getch) until scanner.eos?
          out
        end

        # A loop or body variable's 2 patterns, built once per name.
        #
        # @api private
        class Variable
          # @return [Regexp] a plain `$name` or `${name}`
          attr_reader :reference

          # @param name [String] matching `NAME`
          def initialize(name)
            @reference = /\$(?:#{name}(?![A-Za-z0-9_])|\{#{name}\})/
            @assignment = /(?<![A-Za-z0-9_-])#{name}(?:\[[^\]]*\])?\+?=|\{#{name}\}/
            freeze
          end

          # An option letter or a plain word that spells the name is not an assignment; a builtin handed the
          # name as a word is refused by token or left to the walk.
          #
          # @param text [String]
          # @return [Boolean] whether text assigns the name, as `name=`, `name+=`, `name[k]=` or a `{name}` fd
          def assigned_in?(text) = text.gsub(reference, "").match?(@assignment)
        end
      end
    end
  end
end
