# frozen_string_literal: true

module Lain
  module Shell
    class Named
      # The words a program writes, from the few programs whose writing is the point of running them. An option
      # nobody listed might take the next word as its value, so when a program is given one every non-option word
      # counts as written, and so does a value attached to it with `=`. A program outside the list writes nothing
      # here, and one that gets its destination from an option this does not place is named only by that.
      class Writes
        EVERY_OPERAND = %w[tee touch mkdir rm rmdir mv truncate chmod chown chgrp].freeze
        DESTINATION = %w[cp ln install rsync scp].freeze
        TARGET = ["t", %w[--target-directory]].freeze
        OUTPUTS = {
          "sort" => ["o", %w[--output]], "curl" => ["o", %w[--output]],
          "wget" => ["OP", %w[--output-document --directory-prefix]],
          **%w[cc gcc g++ c++ clang clang++ ld as rustc go].to_h { [_1, ["o", %w[--output]]] }
        }.freeze
        GIT_OUTPUTS = ["o", %w[--output --output-directory]].freeze
        GIT_DIR = ["", %w[--git-dir]].freeze
        BUNDLE_PATH = ["", %w[--path]].freeze
        SED_SCRIPT = ["ef", %w[--expression --file]].freeze
        TAR_CREATES = ["cruA", %w[--create --append --update --concatenate]].freeze
        TAR_ARCHIVE = ["f", %w[--file]].freeze
        TOP_LEVEL = "--one-top-level="
        OF = "of="

        # The options each program takes no value for beyond those {#values} places. One not here might take the
        # next word, so what that word is cannot be told and every non-option word may be what is written.
        COPY_PLAIN = ["rRaAfinpvulsLPTxdHbzhqtCDc", %w[recursive archive force interactive no-clobber verbose update
                                                       link symbolic-link dereference no-dereference parents
                                                       directory target-directory dry-run progress compress times
                                                       perms delete]].freeze
        GIT_PLAIN = ["qvnlsfo0123456789", %w[quiet verbose bare mirror no-checkout progress recursive
                                             recurse-submodules shallow-submodules force detach checkout lock stdout
                                             output output-directory git-dir]].freeze
        GIT_WRITES = %w[clone init worktree archive format-patch].freeze
        PLAIN = {
          **DESTINATION.to_h { [_1, COPY_PLAIN] },
          "sed" => ["inEsrzuef", %w[in-place regexp-extended quiet silent separate null-data expression file sandbox
                                    posix debug unbuffered]],
          "tar" => ["cruAxtvzjJpPkhOwWSlf", %w[create append update concatenate file verbose gzip bzip2 xz
                                               one-top-level]],
          "zip" => ["rqjumXy0123456789", %w[recurse-paths quiet junk-paths]],
          "bundle" => ["q", %w[quiet local frozen deployment path no-cache]],
          "git" => GIT_PLAIN
        }.freeze
        IN_PLACE_SUFFIX = /\A-i/

        # @param command [String] the program's canonical name
        # @param words [Array<String>] its arguments, unquoted
        # @param subcommand [Integer, nil] git's subcommand, among the words
        def initialize(command, words, subcommand: nil)
          @command = command
          @argv = Argv.new(words, command)
          @subcommand = subcommand
        end

        # @return [Array<Array(Integer, Integer)>] each written word's index and the offset in it where the
        #   file name starts, 0 when the whole word is the name
        def targets
          odd = unplaced
          odd.empty? ? chosen.uniq : (chosen + whole(@argv.operands) + attached(odd)).uniq
        end

        # @return [Boolean] it writes the directory it runs in, because it names no other
        def here?
          case [@command, git_name]
          in ["git", "clone"] then git_operands.size < 2
          in ["git", "init"] then git_operands.empty?
          in ["bundle", _] then @argv.words.first == "install"
          else false
          end
        end

        private

        def chosen
          case @command
          when "sed" then in_place
          when "dd" then @argv.operands.select { @argv.words[_1].start_with?(OF) }.map { [_1, OF.size] }
          when "tar" then tar
          when "zip" then whole(@argv.operands.first(1))
          when "bundle" then values(*BUNDLE_PATH)
          when "git" then git
          else listed
          end
        end

        def listed
          return whole(@argv.operands) + values(*TARGET) if EVERY_OPERAND.include?(@command)
          return destination if DESTINATION.include?(@command)

          OUTPUTS.key?(@command) ? values(*OUTPUTS[@command]) : []
        end

        # The options of a listed program that it might give a value to, which nothing here places.
        def unplaced
          return [] unless PLAIN.key?(@command) && (@command != "git" || GIT_WRITES.include?(git_name))

          letters, longs = PLAIN.fetch(@command)
          @argv.options.reject { plain?(@argv.words[_1], letters, longs) }
        end

        # An unplaced option given its value attached is the one word where the value is certain.
        def attached(indexes)
          indexes.filter_map do |index|
            word = @argv.words[index]
            [index, word.index("=") + 1] if word.start_with?("--") && word.include?("=")
          end
        end

        def plain?(word, letters, longs)
          return true if word == "--" || (@command == "sed" && IN_PLACE_SUFFIX.match?(word))
          return @argv.abbreviates?(word, longs.map { "--#{_1}" }) if word.start_with?("--")

          word.delete_prefix("-").delete(letters).empty?
        end

        def whole(indexes) = indexes.map { [_1, 0] }

        def destination
          return whole(@argv.operands) if @command == "install" && @argv.flag?("d", %w[--directory])

          targeted = values(*TARGET)
          targeted.empty? ? whole(@argv.operands.last(1)) : targeted
        end

        # The script is the first operand unless an option gave it, and what it gave is not a file operand.
        def in_place
          return [] unless @argv.flag?("i", %w[--in-place])

          scripted = values(*SED_SCRIPT)
          files = @argv.operands - scripted.map(&:first)
          whole(@argv.flag?(*SED_SCRIPT) ? files : files.drop(1))
        end

        def tar
          archive = @argv.flag?(*TAR_CREATES) ? values(*TAR_ARCHIVE) : []
          top = @argv.words.each_index.select { @argv.words[_1].start_with?(TOP_LEVEL) }
          archive + top.map { [_1, TOP_LEVEL.size] }
        end

        def git
          return [] if @subcommand.nil?

          git_dir + case git_name
                    when "clone" then git_operands.size >= 2 ? whole(git_operands.last(1)) : []
                    when "init" then whole(git_operands)
                    when "worktree" then @argv.words[git_operands.first] == "add" ? whole(git_operands.drop(1)) : []
                    when "archive", "format-patch", "diff" then values(*GIT_OUTPUTS)
                    else []
                    end
        end

        def git_name = @subcommand && @argv.words[@subcommand]

        def git_operands = @argv.operands.select { _1 > @subcommand }

        # A read-only subcommand does not write the directory it is pointed at.
        def git_dir = GitReads.facet?(git_name, :read_only) ? [] : values(*GIT_DIR)

        # Each option's value as [index, offset]; a value given apart is the whole of the word after.
        def values(letters, longs)
          @argv.options.flat_map do |index|
            word = @argv.words[index]
            word.start_with?("--") ? long_value(index, word, longs) : short_value(index, letters)
          end
        end

        def long_value(index, word, longs)
          return [] unless @argv.abbreviates?(word, longs)

          word.include?("=") ? [[index, word.index("=") + 1]] : apart(index)
        end

        def short_value(index, letters)
          return [] if letters.empty?

          at = @argv.cluster(index).each_char.find_index { letters.include?(_1) }
          return [] if at.nil?

          attached = at + 2 < @argv.words[index].size && !@argv.old_tar?(index)
          attached ? [[index, at + 2]] : apart(index)
        end

        def apart(index) = index + 1 < @argv.words.size ? [[index + 1, 0]] : []
      end
    end
  end
end
