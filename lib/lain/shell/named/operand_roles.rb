# frozen_string_literal: true

module Lain
  module Shell
    class Named
      # What each operand of a program means, so a pattern, a script or a
      # filter is not named as a path. Every reader of {Named} decides which
      # files a call touches from what it names, so an operand left unnamed
      # here is one no secret check sees: a program is listed only where its
      # operands' roles are certain, and any option that could move its text
      # elsewhere puts every operand back to `:file`.
      module OperandRoles
        PATTERN = [:pattern].freeze
        SCRIPT = [:script].freeze

        # A role per leading operand, by index, or one Symbol for every operand.
        ROLES = {
          **%w[grep egrep fgrep zgrep rg ag ack].to_h { [_1, PATTERN] },
          # Safe only because displaced? answers true for every git call but a plain grep.
          "git" => %i[file pattern].freeze,
          **Programs::AWKS.to_h { [_1, SCRIPT] },
          "sed" => SCRIPT, "jq" => [:filter].freeze, "printf" => [:format].freeze, "echo" => :text
        }.freeze

        GREP = ["ef", %w[--regexp --file].freeze].freeze
        # The options that give the program its text, or take a value Argv
        # cannot separate, so the first operand may be a file. awk needs none:
        # any of its options that could is already opaque.
        DISPLACING = {
          **%w[grep egrep fgrep zgrep].to_h { [_1, GREP] },
          "rg" => ["ef", %w[--regexp --file --files].freeze].freeze,
          "ack" => ["fABCg", %w[
            --files --match --files-from --after-context --before-context --context --ignore-dir --noignore-dir
            --ignore-directory --noignore-directory --ignore-file --type-add --type-set --type-del --output
            --pager --lines --ackrc --color-filename --color-match --color-lineno
          ].freeze].freeze,
          "ag" => ["gpABCWXE", %w[
            --filename-pattern --path-to-ignore --after --before --context --width --depth --ignore --ignore-dir
            --invert-file-search-regex --extension --workers --agrc --color-line-number --color-match --color-path
          ].freeze].freeze,
          "sed" => ["ef", %w[--expression --file].freeze].freeze,
          "jq" => ["fL", %w[
            --from-file --library-path --arg --argjson --slurpfile --rawfile --indent
          ].freeze].freeze
        }.freeze
        NONE = ["", [].freeze].freeze
        LONG_NAME = /\A--[^=]+/
        # These read an rc file that may hold the option giving the pattern, so
        # only a call that skips it can say its first operand is the pattern.
        SKIPS_RC = { "ag" => %w[--noagrc --no-agrc].freeze, "ack" => %w[--noenv].freeze }.freeze

        # git grep takes its pattern from the first operand after the subcommand
        # unless an option gives it, and Argv reads `-c` and `-o` as git's own
        # value options, which would move a file into the pattern's place; so
        # only options that surely take no value leave the pattern a pattern.
        GIT_GREP_SHORT = /\A-[nivwlLhHIaEFGPzqpW0-9]+\z/
        GIT_GREP_LONG = %w[
          --no-index --untracked --cached --no-exclude-standard --exclude-standard --line-number --ignore-case
          --files-with-matches --files-without-match --full-name --fixed-strings --extended-regexp
          --basic-regexp --perl-regexp --word-regexp --invert-match --text --recurse-submodules --heading
          --break --show-function --function-context --null --quiet --count --only-matching --no-color
        ].freeze

        # @param program [String] the program's canonical name
        # @param count [Integer] how many operands it was given
        # @param displaced [Boolean] what {.displaced?} answers for its words
        # @return [Array<Symbol>] one role per operand; `:file` is named as a path
        def self.of(program, count, displaced: false)
          roles = displaced ? [] : ROLES.fetch(program, [])
          Array.new(count) { roles.is_a?(Symbol) ? roles : roles.fetch(_1, :file) }
        end

        # GNU getopt takes any unambiguous prefix of a long option, so a long
        # option counts when it starts one of the displacing names; an
        # ambiguous prefix the program's getopt would refuse then over-names,
        # the safe side.
        #
        # @param program [String] the program's canonical name
        # @param argv [Argv] the words after the program, as Program read them
        # @return [Boolean] an option carries the program's text, or git is not
        #   running a plain grep, so every operand is a file
        def self.displaced?(program, argv)
          return !plain_git_grep?(argv) if program == "git"

          reads_rc?(program, argv) || carries_text?(program, argv)
        end

        def self.reads_rc?(program, argv)
          skips = SKIPS_RC.fetch(program, nil)
          !skips.nil? && argv.options.none? { skips.include?(argv.words[_1]) }
        end

        def self.carries_text?(program, argv)
          letters, longs = DISPLACING.fetch(program, NONE)
          argv.options.any? do |index|
            long = argv.words[index][LONG_NAME]
            long ? longs.any? { _1.start_with?(long) } : argv.cluster(index).count(letters).positive?
          end
        end

        # @param argv [Argv] the words after `git`
        # @return [Boolean] the subcommand is grep, no option can hold or move its pattern, and `--` comes after it
        def self.plain_git_grep?(argv)
          subcommand, pattern = argv.operands
          return false unless pattern && argv.words[subcommand] == "grep"

          fence = argv.words.index("--")
          (fence.nil? || pattern < fence) && git_grep_options(argv, subcommand).all? { git_grep_flag?(_1) }
        end

        def self.git_grep_options(argv, subcommand)
          argv.options.select { _1 > subcommand }.map { argv.words[_1] }.reject { _1 == "--" }
        end

        def self.git_grep_flag?(word) = GIT_GREP_SHORT.match?(word) || GIT_GREP_LONG.include?(word)
        private_class_method :reads_rc?, :carries_text?, :plain_git_grep?, :git_grep_options, :git_grep_flag?
      end
    end
  end
end
