# frozen_string_literal: true

module Lain
  module Shell
    # The stages a call leaves running past its end, read from its parse: a list a `&` puts in the background, a
    # list a `&>` redirect does (which dash, the `sh` of Debian and Ubuntu, reads as `&` then `>`), any tmux or
    # screen call but one made of commands known only to read, and the forms of systemd-run, setsid,
    # start-stop-daemon, dtach, abduco, daemon and daemonize that detach what they start. A program that forks
    # itself by any other means, or one reached through a wrapper, is not seen; a wrapper makes the call one lain
    # cannot read, which counts the same way where it matters.
    module Lingering
      BACKGROUND = "&"
      AMPERSAND_REDIRECT = "&>"
      # A `&` backgrounds the list back to the last of these before it that no compound holds apart from it.
      BOUNDARIES = [";", BACKGROUND].freeze
      # tmux starts, splits, pipes and runs work in its server under too many names to list, so only these wait.
      TMUX_READS = %w[
        list-buffers lsb list-clients lsc list-commands lscm list-keys lsk list-panes lsp list-sessions ls
        list-windows lsw has-session has display-message display show-buffer showb show-environment showenv
        show-hooks show-messages showmsgs show-options show show-window-options showw show-prompt-history showphist
        capture-pane capturep info server-info
      ].freeze
      # Global option letters whose value is the rest of the word or the next one; `-c` runs a shell command.
      TMUX_VALUED = /[cfLST]/
      TMUX_RUNS = "c"
      TMUX_SEPARATOR = ";"
      # How tmux's own documentation spells its separator on a shell line; Word does not read a backslash.
      ESCAPED_SEPARATOR = "\\;"
      # A `#(...)` in a format is a shell command tmux runs in the background.
      TMUX_JOB = "#("
      SCREEN_READS = %w[-ls -list -v].freeze
      SYSTEMD_WAITS = %w[--scope --wait --pipe].freeze
      SESSION_MODES = %w[-n -c].freeze
      DETACHERS = %w[tmux screen systemd-run setsid start-stop-daemon dtach abduco daemon daemonize].freeze

      # @param parse [Parse::Result] the call's command
      # @return [Array<String>] each lingering stage's text, in the order it was written
      def self.of(parse)
        ranges = backgrounded(parse) + parse.stages.select { detaching?(_1.argv) }.map(&:byte_range)
        ranges.sort_by(&:begin).map { parse.source.byteslice(_1).strip }.reject(&:empty?).uniq
      end

      # Where the list cannot be told, the whole of the call before the `&` is named.
      def self.backgrounded(parse)
        compounds = parse.compounds.map(&:byte_range)
        boundaries = parse.separators.select { BOUNDARIES.include?(_1.text) }.map(&:byte_range)
        markers(parse).map do |separator|
          ends = boundaries.reject { apart?(_1, separator, compounds) }.map(&:end).select { _1 <= separator.begin }
          span(parse.source, ends.max || 0, separator.begin)
        end
      end

      def self.markers(parse)
        amps = parse.separators.select { _1.text == BACKGROUND }.map(&:byte_range)
        amps + parse.redirects.select { _1.text.start_with?(AMPERSAND_REDIRECT) }.map(&:byte_range)
      end

      def self.span(source, after, before)
        source.byteslice(after...before).strip.empty? ? (0...before) : (after...before)
      end

      def self.apart?(boundary, separator, compounds)
        compounds.any? { _1.cover?(boundary.begin) && !_1.cover?(separator.begin) }
      end

      # Each word is read as the shell will pass it, so `'tmux'` and `t""mux` are tmux. A word with a part that
      # cannot be read for certain could name anything, so in the program's place or a detacher's arguments it
      # counts as detaching.
      def self.detaching?(argv)
        program, *args = argv.map { _1 == ESCAPED_SEPARATOR ? TMUX_SEPARATOR : Named::Word.read(_1)&.text }
        return true if program.nil?

        # Not File.basename, which raises on a NUL byte a word can hold.
        program = program[%r{[^/]*\z}]
        args.include?(nil) ? DETACHERS.include?(program) : detaching_call?(program, args)
      end

      def self.detaching_call?(program, args)
        case program
        when "tmux" then !tmux_reads?(args)
        when "screen" then !screen_reads?(args)
        when "systemd-run" then args.none? { SYSTEMD_WAITS.include?(_1) || _1.match?(/\A-[a-zA-Z]*P/) }
        when "setsid" then flag?(args.take_while { _1.start_with?("-") }, "f", "--fork")
        when "start-stop-daemon" then flag?(args, "S", "--start") && flag?(args, "b", "--background")
        else detached?(program, args)
        end
      end

      def self.detached?(program, args)
        %w[dtach abduco].include?(program) ? args.intersect?(SESSION_MODES) : %w[daemonize daemon].include?(program)
      end

      def self.flag?(args, letter, long = nil)
        args.any? { _1 == long || _1.match?(/\A-[a-zA-Z]*#{letter}/) }
      end

      def self.screen_reads?(args)
        SCREEN_READS.include?(args.first) && args.size <= 2 && args.drop(1).none? { _1.start_with?("-") }
      end

      def self.tmux_reads?(args)
        commands = tmux_commands(after_globals(args) || [])
        commands.any? && commands.all? { tmux_read?(_1) }
      end

      # @return [Array<String>, nil] the words after tmux's global options; nil when one runs a shell command
      def self.after_globals(args)
        word = args.first
        return args unless word&.start_with?("-") && word != "-"

        letters = word.delete_prefix("-")
        return if letters.include?(TMUX_RUNS)

        valued = letters.index(TMUX_VALUED)
        after_globals(args.drop(valued == letters.size - 1 ? 2 : 1))
      end

      # tmux runs each command a `;` word separates.
      def self.tmux_commands(words)
        words.slice_when { |word, _| word == TMUX_SEPARATOR }.map { _1 - [TMUX_SEPARATOR] }
      end

      def self.tmux_read?(command)
        name, *rest = command
        TMUX_READS.include?(name) && !flag?(rest, "b") && rest.none? { tmux_runs?(_1) }
      end

      # tmux splits commands at an argument that ends in `;`.
      def self.tmux_runs?(word) = word.include?(TMUX_JOB) || word.end_with?(";")

      private_class_method :backgrounded, :span, :apart?, :markers, :detaching?, :detaching_call?, :detached?, :flag?,
                           :screen_reads?, :tmux_reads?, :after_globals, :tmux_commands, :tmux_read?, :tmux_runs?
    end
  end
end
