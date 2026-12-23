# frozen_string_literal: true

module Lain
  module Shell
    class Named
      # The words a program reads everything below, and whether it reads the directory it runs in without being
      # told. A program outside this list that reads a tree is not known to, so its operands stay plain paths.
      #
      # Only a handful of flags are known to take no value. Any other option might take the next word, which would
      # then be the pattern or a source instead of a root, so a program given one reads every word as a root and
      # the directory it runs in as well: it parks for more than it reads and never for less.
      class Recursive
        GREPS = %w[grep egrep fgrep zgrep].freeze
        SEARCHES = %w[rg ag ack].freeze
        COPIES = %w[cp rsync scp].freeze
        FIND_FLAGS = %w[-H -L -P].freeze
        FIND_EXPRESSION = /\A[-(!]/
        TARGET = ["t", %w[--target-directory]].freeze

        # What turns each program into one that reads below its operands, and the flags it takes no value for.
        GREP_LETTERS = "rRnilHhsvwxcEFIoqaLzZ"
        GREP_LONGS = %w[recursive dereference-recursive line-number ignore-case files-with-matches count
                        no-messages with-filename no-filename word-regexp line-regexp invert-match quiet
                        extended-regexp fixed-strings only-matching text].freeze
        SEARCH_LETTERS = "nilSswvcuaHhFIqUo"
        SEARCH_LONGS = %w[files hidden no-ignore line-number ignore-case smart-case word-regexp invert-match count
                          files-with-matches with-filename no-filename fixed-strings only-matching text].freeze
        COPY_LETTERS = "rRavfnpiulsLPTxdHbzhqt"
        COPY_LONGS = %w[recursive archive force interactive no-clobber verbose update link dereference
                        no-dereference parents dry-run progress compress target-directory].freeze
        PLAIN = {
          **GREPS.to_h { [_1, [GREP_LETTERS, GREP_LONGS]] }, **SEARCHES.to_h { [_1, [SEARCH_LETTERS, SEARCH_LONGS]] },
          **COPIES.to_h { [_1, [COPY_LETTERS, COPY_LONGS]] },
          "zip" => ["rqjumXy0123456789", %w[recurse-paths quiet junk-paths]],
          "diff" => ["rqsuiwbBNc", %w[recursive brief report-identical-files unified ignore-case]],
          "tar" => ["cruAvzjJpPkhOwWSlf", %w[create append update concatenate file verbose gzip bzip2 xz]]
        }.freeze
        DIRECTORIES_PREFIX = "--di"
        RECURSES = {
          **GREPS.to_h { [_1, ["rR", %w[--recursive --dereference-recursive]]] },
          "cp" => ["rRa", %w[--recursive --archive]], "rsync" => ["ra", %w[--recursive --archive]],
          "scp" => ["r", []], "zip" => ["r", %w[--recurse-paths]], "diff" => ["r", %w[--recursive]],
          "tar" => ["cruA", %w[--create --append --update --concatenate]]
        }.freeze

        # @param command [String] the program's canonical name
        # @param words [Array<String>] its arguments, unquoted
        def initialize(command, words)
          @command = command
          @argv = Argv.new(words, command)
        end

        # @return [Array<Integer>] the words that name a directory, or a file, it reads whole
        def roots
          return find_roots if @command == "find"
          return [] unless reads?

          placed? ? named_roots : @argv.operands
        end

        # @return [Integer, nil] the word that is the pattern searched for, when the options leave it certain
        def needle
          return unless searches? && placed? && !@argv.flag?("", %w[--files])

          @argv.operands.first
        end

        # @return [Boolean] it reads the directory it runs in, and names none or may not have named it
        def cwd?
          return find_roots.empty? if @command == "find"

          reads? && (!placed? || (searches? && named_roots.empty?))
        end

        private

        def searches? = SEARCHES.include?(@command) || GREPS.include?(@command)

        def reads?
          SEARCHES.include?(@command) || (GREPS.include?(@command) && directories_recurse?) ||
            (RECURSES.key?(@command) && @argv.flag?(*RECURSES.fetch(@command)))
        end

        # grep -d recurse is grep -r, and getopt takes its value attached, apart, or cut to a prefix of the word,
        # so any -d or abbreviated --directories whose value could be recurse counts, as does one with no value.
        def directories_recurse?
          words = @argv.words
          words.each_with_index.any? do |word, index|
            value = directories_value(word, words[index + 1])
            value && "recurse".start_with?(value)
          end
        end

        # @return [String, nil] what the word hands --directories, nil when it is not that option
        def directories_value(word, following)
          if word.start_with?("--")
            name, equals, value = word.partition("=")
            return unless name.size >= DIRECTORIES_PREFIX.size && "--directories".start_with?(name)

            equals.empty? ? following.to_s : value
          elsif word.start_with?("-") && (at = word.index("d"))
            word.size > at + 1 ? word[(at + 1)..] : following.to_s
          end
        end

        # A searcher's first operand is its pattern and a copy's last is its destination, which is written, not read.
        def named_roots
          operands = @argv.operands
          case @command
          when *SEARCHES, *GREPS then @argv.flag?("", %w[--files]) ? operands : operands.drop(1)
          when "zip" then operands.drop(1)
          when *COPIES then @argv.flag?(*TARGET) ? operands : operands[0...-1]
          else operands
          end
        end

        # Every option is one the program takes no value for, so each operand is what it appears to be.
        def placed?
          letters, longs = PLAIN.fetch(@command)
          @argv.options.all? { plain?(@argv.words[_1], letters, longs) }
        end

        def plain?(word, letters, longs)
          return true if word == "--"

          return longs.include?(word.delete_prefix("--")) if word.start_with?("--")

          word.delete_prefix("-").delete(letters).empty?
        end

        def find_roots
          indexes = @argv.words.each_index.drop_while { FIND_FLAGS.include?(@argv.words[_1]) }
          indexes.take_while { !FIND_EXPRESSION.match?(@argv.words[_1]) }
        end
      end
    end
  end
end
