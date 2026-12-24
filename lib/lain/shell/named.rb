# frozen_string_literal: true

require "strscan"

module Lain
  module Shell
    Named = Data.define(:paths, :opaque, :plain_opaque, :wrapped) do
      def initialize(paths:, opaque:, plain_opaque: opaque, wrapped: [].freeze) = super
    end

    # The paths a bash command names, resolved against the directory each stage
    # runs in, so an approval rung can ask about the files a call touches rather
    # than about its `cwd`.
    #
    # Opaque is the answer whenever a path could be named under the wrong
    # directory or spelled differently from what bash would pass, or when the
    # program opens paths its argv does not name: a parse that was not fully
    # read, an expansion, a quoting form this object does not undo, a `cd` that
    # might not bind the stages after it, a directory option, a `..` a symlink
    # could redirect, a program that runs other programs. Opaque is the safe
    # direction, because every consumer parks on it, so nothing here guesses.
    # A bare word is named as a path too (`frobnicate password src` names
    # `/p/password`): a word that is not a file costs a false positive, while
    # skipping one that is would be a bypass. Two short lists, {Writes} and
    # {Recursive}, say which operands a program writes and which it reads
    # whole; every other operand is named and none goes unnamed.
    #
    # A program no list names may run one that is (`uv run grep -r KEY .`), so each later word that names a runner
    # or a reader of trees is also read as a command of its own. `opaque` is then the whole command's,
    # `plain_opaque` the same without those readings, and `wrapped` each of them by itself, so a consumer can pair
    # a reading's opacity with every word of the call but the ones that only hand it on. A writer among them is
    # read for what it writes alone, and past a few such words the stage is opaque and none is read.
    class Named
      # @!attribute word [String] as the model wrote it, quotes included
      # @!attribute resolved [String] absolute; for a glob, its fixed directory
      # @!attribute written [Boolean] an output redirect's target, or a file {Writes} says its program writes
      # @!attribute directory [Boolean] a `cd` target the later stages run in
      # @!attribute pattern [String, nil] the absolute glob this path stands
      #   for, with a quoted glob character escaped: the word's own glob, or
      #   `<root>/**` for a search root such as find's
      # @!attribute guess [Boolean] one of several places an unknown program's
      #   attached value could start, so most of them name no real file
      # @!attribute git [Boolean] a tree a git subcommand reads, so its history is
      #   reached through `.git` even where that is a pointer file
      # @!attribute needle [Boolean] the pattern a searcher looks for, which names no file
      # @!attribute discard [Discard, nil] what the git command that names this path throws away, if anything
      # @!attribute destructive [Boolean] the git command that names this path can discard work or rewrite
      #   history, or is one nothing here can classify
      Path = Data.define(:word, :resolved, :written, :directory, :pattern, :guess, :git, :discard, :destructive,
                         :needle) do
        # Data has no per-member defaults, so the keywords are defaulted here.
        def initialize(guess: false, git: false, discard: nil, destructive: false, needle: false, **) = super

        # The `.git` beside the directory a git write runs in, which is not there when it runs below the top.
        def checkout_git? = git && pattern.nil?

        def destructive? = destructive

        # Whether the command wrote it so that the directory it runs in cannot
        # move it: a rooted path, or a `~` the home resolves.
        def absolute? = word.delete(%q('")).start_with?("/", "~")
      end

      # What a git command throws away that no later command can get back, as the reason the judge is not
      # asked about it and the words that complete that reason.
      #
      # @!attribute kind [Symbol] one of `Approval::Judgement::REASONS`
      # @!attribute details [Array<String>] the revision it moves to, or the paths it discards; else none
      Discard = Data.define(:kind, :details) do
        def initialize(kind:, details: [])
          super(kind:, details: Ractor.make_shareable(details.map { -_1.to_s }))
        end
      end

      # One program a wrapper may run, read as the command its words would make from there on.
      #
      # @!attribute opaque [Boolean] whether its words leave out what it opens
      # @!attribute words [Array<String>] the words it was read from, program first
      # @!attribute before [Array<String>] the words of its stage ahead of it, which only hand it on
      # @!attribute scripts [Array<String>] those of its words that are program text, quotes removed, which name no file
      # @!attribute stage [Integer] where the stage it was read from starts in the command
      # @!attribute writes [Array<Path>] what a writer among them writes, kept apart from the call's paths so
      #   that it is no leave
      Reading = Data.define(:opaque, :words, :before, :scripts, :stage, :writes) do
        # @param named [Array<Path, Symbol>] a reading's paths, and `:opaque` when it leaves out what it opens
        # @param hop [Handed::Hop] the words it was read from, those ahead of them, and whether it is a writer's
        # @param stage [Integer]
        def self.of(named, hop, stage:)
          texts = hop.words.texts
          new(opaque: !hop.writer && named.include?(:opaque), words: texts.map(&:-@).freeze,
              before: hop.before.map(&:-@).freeze, stage:,
              scripts: Spelled.script_words(texts).map { -texts[_1] }.freeze,
              writes: (hop.writer ? named.grep(Path).select(&:written) : []).freeze)
        end
      end

      # @param command [String] the command as the model wrote it
      # @param cwd [String] absolute directory the call runs in
      # @param home [String, nil] for `~`, from {Sensitivity::Policy#home}; a
      #   `~` word with none makes the command opaque
      # @return [Named]
      def self.of(command, cwd:, home:) = from(Parse.new.call(command), cwd:, home:)

      # The tilde bash expands from HOME alone; {Verdict} expands the same one.
      HOMED = %r{\A~(/|\z)}
      PROCESS_FILE = %r{\A/(proc|dev/fd)/}
      COMMAND = "command"
      HEAD = "HEAD"
      RUNS_IN = "cwd"
      UNPLACED = "/.lain-unplaced-cwd"
      private_constant :RUNS_IN, :UNPLACED

      # Measured against a committed canary: given one of these and nothing outside its quiet set, a diff
      # prints names and counts only, and a show adds the commit's header, message and notes. Any other option, a
      # cluster included, could add a patch, a note, a signature check's output, or a file from outside the
      # project, and a global one could point git at another config.
      GIT_STATS = %w[--stat --numstat --shortstat --name-only --name-status].freeze
      GIT_STAT_QUIET = { "diff" => %w[--no-color --cached --staged --], "show" => %w[--no-color] }.freeze
      GIT_GLOBAL_QUIET = %w[-C --no-pager].freeze
      GIT_STAT_WIDTH = /\A--stat=/

      # @param subcommand [String, nil]
      # @param options [Array<String>] each option word after the subcommand
      # @param global [Array<String>] each option word before it
      # @return [Boolean] whether a diff or show prints no file contents and no patch
      def self.git_stats_only?(subcommand, options:, global:)
        names = options.map { _1.match?(GIT_STAT_WIDTH) ? "--stat" : _1 }
        GIT_STAT_QUIET.key?(subcommand) && global.all? { GIT_GLOBAL_QUIET.include?(_1) } &&
          names.intersect?(GIT_STATS) && (names - GIT_STATS - GIT_STAT_QUIET.fetch(subcommand)).empty?
      end

      # The one reading of where a call runs, so the rungs that read one call
      # cannot place its paths under different directories.
      #
      # @param effect [Lain::Effect::ToolCall] its `cwd` field resolves against the session's
      # @param context [Object] answers `worker_env` as a session does
      # @param home [String, nil] as for {.of}
      # @param parsed [Parse::Result, nil] the command's parse when the caller already holds it
      # @return [Named] {UNREADABLE} when the call names no command or the session's directory is not absolute;
      #   opaque when only the call's own `cwd` cannot be resolved
      def self.for_call(effect, context, home:, parsed: nil)
        cwd = ::Lain::Session.cwd_of(context)
        return UNREADABLE unless cwd.is_a?(String) && cwd.start_with?("/")

        for_input(effect.input, cwd:, home:, parsed:)
      end

      # @param input [Object] as the model sent it; only the command and `cwd` fields are read
      # @param cwd [String] absolute; the session's directory for the call
      # @param home [String, nil] as for {.of}
      # @param directory [String, nil] where the call runs, for a caller that already resolved it
      # @param parsed [Parse::Result, nil] the command's parse when the caller already holds it
      # @return [Named] {UNREADABLE} when the input holds no command String; opaque when the
      #   directory cannot be resolved
      def self.for_input(input, cwd:, home:, directory: directory_of(input, cwd:, home:), parsed: nil)
        command = field_of(input, COMMAND)
        return UNREADABLE unless command.is_a?(String)

        result = parsed || Parse.new.call(command)
        directory ? from(result, cwd: directory, home:) : unplaced(result, home:)
      end

      # A command whose directory cannot be resolved still names the words it
      # wrote as absolute, but a relative one lands nowhere known, so the whole
      # is opaque.
      def self.unplaced(result, home:)
        read = from(result, cwd: UNPLACED, home:)
        new(paths: read.paths.select(&:absolute?).freeze, opaque: true)
      end
      private_class_method :unplaced

      # Where a call runs: its `cwd` field resolved against the session's, or
      # the session's when it has none.
      #
      # @param input [Object] as the model sent it
      # @param cwd [String] absolute; the session's directory for the call
      # @param home [String, nil] for a leading `~`
      # @return [String, nil] nil for a field no tool could resolve
      def self.directory_of(input, cwd:, home:)
        at = field_of(input, RUNS_IN) || "."
        at.is_a?(String) ? resolved(at, cwd, home:) : nil
      end

      # A `~` is the session's home when one is known, as the policy reads it,
      # so a path tool and a command spelling the same file meet.
      #
      # @param path [String] as the call wrote it
      # @param cwd [String] absolute; where the call resolves a relative path
      # @param home [String, nil] for a leading `~`; nil leaves it to the process
      # @return [String, nil]
      def self.resolved(path, cwd, home: nil)
        homed = home && path.match?(HOMED) ? File.join(home, path.delete_prefix("~")) : path
        File.expand_path(homed, cwd)
      rescue ArgumentError, EncodingError
        nil
      end

      # @param input [Object] as the model sent it
      # @param name [String] the field
      # @return [Object, nil] the field under its String or Symbol key; nil for an input that is not a Hash
      def self.field_of(input, name) = input.is_a?(Hash) ? input[name] || input[name.to_sym] : nil

      # @param result [Parse::Result] a parse a caller already holds
      # @param cwd [String] absolute directory the call runs in
      # @param home [String, nil] as for {.of}
      # @return [Named] opaque on a relative or missing cwd, against which no
      #   path resolves to where the call lands
      def self.from(result, cwd:, home:)
        return UNREADABLE unless cwd.is_a?(String) && cwd.start_with?("/")

        Walk.new(result, cwd:, home:).named
      end

      # Read by the same walk that binds each `cd`, so a stage's words and its directory come from one reading.
      # A plain glob is expanded as bash would, sorted, and kept as written when
      # it matches nothing. A stage's assignments are handed to `env`, unless
      # the program is a builtin.
      #
      # @param result [Parse::Result]
      # @param cwd [String] absolute directory the call runs in
      # @param home [String, nil] what a leading `~` names; with none, a `~` word cannot be told
      # @return [Array<Array(Array<String>, String)>, nil] one per stage: its words as bash passes them, and
      #   the directory it runs in or nil; nil for a `**` or brace, an expansion, an escape, a word that is not
      #   literal, or a glob in a stage it cannot place
      def self.stages(result, cwd:, home:) = Walk.new(result, cwd:, home:).stages

      def opaque? = opaque

      # @return [Boolean] the command is opaque without the readings of a program a wrapper may run
      def plain_opaque? = plain_opaque

      # A lower bound: an output redirect's target and what {Writes} knows. A
      # program not listed there may write any path it names, which is named as read.
      #
      # @return [Array<Path>]
      def written = paths.select(&:written)

      # What every command this object cannot read answers.
      UNREADABLE = new(paths: [].freeze, opaque: true)

      # One word's quoting undone, when every span of it is literal: a
      # single-quoted span as written, a double-quoted one only when it holds
      # nothing bash would interpret but `$?`, `$$` or `$#`, and bare text with
      # no backslash, expansion or brace. A quoted `*` is a file name and a bare
      # one is not, so the pattern escapes what was quoted. Inside double
      # quotes a backslash bash would not remove is kept, and `!` is text: a
      # shell that is not interactive expands no history.
      class Word
        SINGLE = /'([^'\0]*)'/
        DIGITS = /\$[?$#]/
        DOUBLE = /"((?:[^"$`\\\0]|\\[^"$`\\\0\n]|#{DIGITS})*)"/
        DOUBLE_PARTS = /(#{DIGITS})/
        BARE = /[^'"\\$`{\0]+/
        GLOB = /[*?\[]/
        GLOB_CHARACTER = /[*?\[\]\\{}]/
        OPEN_WILDCARD = /(?<!\\)(?:\\\\)*\*\z/
        LEADING_WILDCARDS = /\A\*+/

        # @!attribute filled [Boolean] the shell fills in digits the text
        #   only names, so the word is known as a pattern and not as text
        # @!attribute wild [Boolean] it holds a bare glob character, not only a fill
        Literal = Data.define(:text, :glob_at, :tilde, :pattern, :filled, :wild) do
          def glob? = !glob_at.nil?

          # @return [String, nil] a relative word with its `..` folded, which a link may make wrong; nil for any
          #   other, which resolves as it stands or not at all
          def folded_in(dir)
            File.expand_path(text, dir).freeze unless glob? || tilde || text.start_with?("/")
          end

          def take(count)
            with(text: text[...count], glob_at: (glob_at if glob_at && glob_at < count),
                 pattern: pattern.scan(/\\.|./m).take(count).join)
          end

          # The literal after its first `count` characters, as an option's
          # value is read. A `~` there is not at the start of a word.
          def drop(count)
            with(text: text[count..], glob_at: glob_at&.-(count), tilde: false,
                 pattern: pattern.scan(/\\.|./m).drop(count).join)
          end
        end

        # @param raw [String]
        # @return [String, nil] the word's text when it is the same wherever the shell runs it: nil for a
        #   fill, a glob, a leading `~`, or a span that cannot be read
        def self.literal_text(raw)
          literal = read(raw)
          literal.text if literal && !literal.glob? && !literal.tilde
        end

        # @param raw [String]
        # @return [Literal, nil] nil when any span cannot be read for certain
        def self.read(raw)
          scanner = StringScanner.new(raw)
          literal = Literal.new(text: "", glob_at: nil, tilde: raw.start_with?("~"), pattern: "", filled: false,
                                wild: false)
          literal = span(scanner, literal) until literal.nil? || scanner.eos?
          literal
        end

        def self.span(scanner, literal)
          if scanner.scan(SINGLE)
            quoted(literal, scanner[1])
          elsif scanner.scan(DOUBLE)
            double(literal, scanner[1])
          elsif scanner.scan(BARE)
            bare = scanner.matched
            glob = bare =~ GLOB
            literal.with(text: literal.text + bare, pattern: wildcard_joined(literal.pattern, bare),
                         glob_at: literal.glob_at || (glob && (literal.text.size + glob)),
                         wild: literal.wild || !glob.nil?)
          end
        end

        # A fill beside another wildcard matches what one does, and the `**`
        # they would spell reads as recursive.
        def self.wildcard_joined(pattern, addition)
          pattern.match?(OPEN_WILDCARD) ? pattern + addition.sub(LEADING_WILDCARDS, "") : pattern + addition
        end

        def self.double(literal, quoted)
          quoted.split(DOUBLE_PARTS).inject(literal) do |read, part|
            part.match?(DIGITS) ? filled(read, part) : quoted(read, part)
          end
        end

        def self.quoted(literal, text)
          literal.with(text: literal.text + text, pattern: literal.pattern + text.gsub(GLOB_CHARACTER) { "\\#{_1}" })
        end

        # An exit status, a process id or an argument count names no file of
        # its own, but it can finish a word that does, so it matches as `*`.
        def self.filled(literal, parameter)
          literal.with(text: literal.text + parameter, pattern: wildcard_joined(literal.pattern, "*"), filled: true,
                       glob_at: literal.glob_at || literal.text.size)
        end
        private_class_method :span, :wildcard_joined, :double, :quoted, :filled
      end

      # A program's words read as options and operands. Unquoted, because bash passes `'-C'` as `-C`. No program's
      # value-taking options are known here ({Writes} lists the few it needs), so a cluster is read as all of its
      # letters and a value that starts with `-` as an option: both can only find more than is there, which every
      # reader treats as the safe direction.
      class Argv
        TAR_CLUSTER = /\A[A-Za-z]+\z/
        LETTERS = /\A[A-Za-z0-9]*/

        attr_reader :words

        # @param words [Array<String>] unquoted, after the program
        # @param command [String] the program's canonical name
        def initialize(words, command)
          @old_tar = command == "tar" && TAR_CLUSTER.match?(words.first.to_s)
          @words = @old_tar ? ["-#{words.first}", *words.drop(1)] : words
          @end = @words.index("--") || @words.size
        end

        # @param index [Integer]
        # @return [Boolean] an option, or the `--` that ends them
        def option?(index) = index == @end || (index < @end && @words[index].start_with?("-") && @words[index] != "-")

        def options = @words.each_index.select { option?(_1) }

        # @return [Boolean] the word is the old-style tar cluster, whose values all come from the words after it
        def old_tar?(index) = @old_tar && index.zero?

        # @return [Array<Integer>] the words that are not options
        def operands = @words.each_index.reject { option?(_1) }

        # @param letters [String] short options
        # @param longs [Array<String>] long options
        # @param before [Integer, nil] only options before this word count
        # @return [Boolean]
        def flag?(letters, longs, before: nil)
          options.take_while { before.nil? || _1 < before }.any? do |index|
            word = @words[index]
            abbreviates?(word, longs) || (!word.start_with?("--") && cluster(index).count(letters).positive?)
          end
        end

        # @param index [Integer] a short option's word
        # @return [String]
        def cluster(index) = @words[index][1..][LETTERS]

        # GNU getopt takes any unambiguous prefix of a long option, so one that is not still counts, which can
        # only find more than is there.
        #
        # @param word [String]
        # @param longs [Array<String>]
        # @return [Boolean]
        def abbreviates?(word, longs)
          name = word.partition("=").first
          word.start_with?("--") && name.size > 2 && longs.any? { _1.start_with?(name) }
        end
      end

      # The one table of git commands that must never replay, and the wording of why a park says so. A
      # subcommand in no table is refused too: what lain cannot classify it cannot call ordinary.
      module GitDiscard
        HARD = %w[--hard --merge --keep].freeze
        DROPS = %w[drop clear].freeze
        WORKING_TREE = "the working tree"
        TOP = %w[. ./].freeze
        # git expands these itself, so the files they match are known only to it.
        MAGIC = /\A:|[*?\[]/

        # @param rest [Array<String>] the words after the subcommand, up to its `--`
        # @param letters [String] the short options that count
        # @param longs [Array<String>] the long options that count, each also taken by any prefix of it
        def self.flag?(rest, letters, longs)
          rest.any? do |word|
            name = word.partition("=").first
            if word.start_with?("--")
              name.size > 2 && longs.any? { _1.start_with?(name) }
            else
              word.match?(/\A-./) && word[1..].count(letters).positive?
            end
          end
        end

        def self.forcing?(rest)
          flag?(rest, "fd", %w[--force --force-with-lease --force-if-includes --delete --mirror]) ||
            rest.any? { _1.start_with?("+", ":") }
        end

        def self.dropping?(rest) = DROPS.include?(rest.reject { _1.start_with?("-") }.first)

        # With no revision named a reset is to HEAD; a word it cannot place may be an option's value, so it is
        # reported as the first word that is not an option.
        def self.reset(rest)
          Discard.new(kind: :rewrite, details: [rest.find { !_1.start_with?("-") } || HEAD])
        end

        def self.always(kind) = ->(_) { Discard.new(kind:) }

        def self.with(kind, letters, longs) = ->(rest) { Discard.new(kind:) if flag?(rest, letters, longs) }

        def self.lacking(kind, letters, longs) = ->(rest) { Discard.new(kind:) unless flag?(rest, letters, longs) }

        # Without a `--` git guesses between a revision and a path; a word after the first operand cannot be
        # the revision, and a first one ending in `/` or holding a glob is not a branch name.
        def self.pathspecs(rest)
          operands = rest.reject { _1.start_with?("-") }
          path = ->(word) { TOP.include?(word) || word.end_with?("/") || MAGIC.match?(word) }
          operands.size > 1 ? operands.drop(1) : operands.select(&path)
        end

        def self.forced(subcommand)
          lambda do |rest|
            if flag?(rest, subcommand == "checkout" ? "B" : "", subcommand == "switch" ? %w[--force-create] : [])
              Discard.new(kind: :ref_moved)
            elsif flag?(rest, "f", %w[--force --discard-changes])
              Discard.new(kind: :discards, details: [WORKING_TREE])
            elsif subcommand == "checkout" && !flag?(rest, "bt", %w[--track --orphan])
              found = pathspecs(rest)
              Discard.new(kind: :discards, details: found) if found.any?
            end
          end
        end

        # A detach moves HEAD off its branch, so commits made there can be left behind.
        def self.moved(subcommand)
          lambda do |rest|
            forced(subcommand).call(rest) ||
              (Discard.new(kind: :rewrite, details: [rest.reject { _1.start_with?("-") }.last || HEAD]) if
                flag?(rest, subcommand == "switch" ? "d" : "", %w[--detach]))
          end
        end

        RULES = {
          "reset" => ->(rest) { reset(rest) if flag?(rest, "", HARD) },
          "checkout" => moved("checkout"), "switch" => moved("switch"),
          "rebase" => lacking(:rebase, "", %w[--abort --quit]), "filter-branch" => always(:filter_branch),
          "filter-repo" => always(:filter_branch), "update-ref" => always(:ref_moved),
          "clean" => lacking(:clean, "n", %w[--dry-run]),
          "branch" => with(:ref_moved, "fDM", %w[--force]), "tag" => with(:ref_moved, "f", %w[--force]),
          "push" => ->(rest) { Discard.new(kind: :force_push) if forcing?(rest) },
          "stash" => ->(rest) { Discard.new(kind: :stash_dropped) if dropping?(rest) }
        }.freeze

        # What may never replay, grouped by why. A subcommand in no table is refused too, so a shape nothing
        # here can classify fails closed.
        #
        # Moves the branch or the index, or overwrites files, in every form of it.
        MOVES_OR_OVERWRITES = %w[reset restore].freeze
        # Deletes files or saved state in every form of it.
        DELETES = %w[clean rm].freeze
        # Rewrites commits or refs in every form of it.
        REWRITES = %w[rebase filter-branch filter-repo replace update-ref].freeze
        # Deletes objects nothing points at in every form of it.
        PRUNES = %w[gc prune].freeze
        ALWAYS = (MOVES_OR_OVERWRITES + DELETES + REWRITES + PRUNES).freeze
        # Subcommands refused only in the forms that discard or rewrite; each lambda reads the words before a
        # `--` and then all of them.
        SHAPES = {
          "checkout" => ->(rest, words) { words.include?("--") || checkout_overwrites?(rest) },
          "switch" => ->(rest, _) { flag?(rest, "fC", %w[--force --discard-changes --force-create]) },
          "commit" => ->(rest, _) { flag?(rest, "", %w[--amend]) },
          "branch" => ->(rest, _) { flag?(rest, "dDfmMcC", %w[--delete --force --move --copy]) },
          "tag" => ->(rest, _) { flag?(rest, "df", %w[--delete --force]) },
          "push" => ->(rest, _) { forcing?(rest) || flag?(rest, "", %w[--prune]) },
          "pull" => ->(rest, _) { flag?(rest, "r", %w[--rebase]) },
          "stash" => ->(rest, _) { dropping?(rest) },
          "worktree" => ->(rest, _) { rest.reject { _1.start_with?("-") }.first == "remove" },
          "read-tree" => ->(rest, _) { flag?(rest, "u", %w[--reset]) },
          "reflog" => ->(rest, _) { rest.intersect?(%w[expire delete]) },
          "notes" => ->(rest, _) { rest.include?("remove") },
          "merge" => ->(rest, _) { flag?(rest, "", ABANDONS) },
          "cherry-pick" => ->(rest, _) { flag?(rest, "", ABANDONS) },
          "revert" => ->(rest, _) { flag?(rest, "", ABANDONS) },
          "am" => ->(rest, _) { flag?(rest, "", ABANDONS) },
          "remote" => ->(rest, _) { %w[remove rm].include?(rest.reject { _1.start_with?("-") }.first) },
          "submodule" => ->(rest, _) { flag?(rest, "f", %w[--force]) },
          "fetch" => ->(rest, _) { forces_a_local_ref?(rest) }
        }.freeze
        # Subcommands that write ordinarily: a human's yes to one of these replays.
        ORDINARY = %w[add mv config symbolic-ref ls-remote apply init clone].freeze
        # Each throws away the state of an operation half done.
        ABANDONS = %w[--abort --quit].freeze
        NEVER = ->(*) { false }
        KNOWN = (ALWAYS + SHAPES.keys + ORDINARY + GitReads::TABLE.keys).freeze

        # @param subcommand [String]
        # @param words [Array<String>] every word after the subcommand
        # @return [Boolean] whether the command can discard work or rewrite history, or is not one this knows
        def self.destructive?(subcommand, words)
          return true unless KNOWN.include?(subcommand)

          before = words.take_while { |word| word != "--" }
          ALWAYS.include?(subcommand) || SHAPES.fetch(subcommand, NEVER).call(before, words)
        end

        # A fetch moves only remote-tracking refs unless a refspec names a local destination, and only a
        # forced one can move a local branch backwards.
        def self.forces_a_local_ref?(rest)
          refspecs = rest.reject { _1.start_with?("-") }.select { _1.include?(":") }
          refspecs.any? && (flag?(rest, "f", %w[--force]) || refspecs.any? { _1.start_with?("+") })
        end

        def self.checkout_overwrites?(rest)
          flag?(rest, "fB",
                %w[--force --discard-changes]) || (!flag?(rest, "bt", %w[--track --orphan]) && pathspecs(rest).any?)
        end

        # @param subcommand [String]
        # @param words [Array<String>] those after the subcommand; an option stops at `--`
        # @return [Discard, nil]
        def self.of(subcommand, words) = RULES[subcommand]&.call(words.take_while { _1 != "--" })
      end

      # What a stage's program does that no word shows: whether it runs other programs, moves to another
      # directory or extracts outside it, so its paths cannot be named; and what a git command does to work and
      # history. It knows no program's operands: every other word is a path, or a guess at one.
      class Runs
        RUNS_OTHERS = (Programs::TAKES_A_COMMAND - %w[find bundle] + Programs::WRAPPERS + Programs::PRIVILEGE +
                       Programs::SHELL_ESCAPES).freeze
        ALWAYS_OPAQUE = %w[irb deno busybox].freeze
        FROM_A_FILE = (Programs::INTERPRETERS - %w[sed] - Programs::AWKS).freeze
        NO_FLAGS = ["", [].freeze].freeze
        STDIN_SCRIPT = %r{\A(-|/dev/stdin|/dev/fd/\d+|/proc/[^/]+/fd/\d+)\z}
        ASKS_FOR_HELP = %w[--version -v -V --help -h -version -help].freeze

        TARS = %w[bsdtar gtar].freeze
        BUNDLES = %w[bundle bundler].freeze

        # The options through which these name a program to run.
        PROGRAM_OPTIONS = {
          "git" => ["c", %w[--config-env --exec-path]],
          "tar" => ["IF", %w[
            --to-command --use-compress-program --checkpoint-action --info-script --new-volume-script
          ]],
          "rsync" => ["e", %w[--rsh --rsync-path]],
          "sort" => ["", %w[--compress-program]],
          "fd" => ["xX", %w[--exec --exec-batch]], "fdfind" => ["xX", %w[--exec --exec-batch]],
          "rg" => ["", %w[--pre]], "ag" => ["", %w[--pager]]
        }.freeze

        # git's own options that take the next word, so it is not the subcommand.
        GIT_VALUED = %w[-C -c --git-dir --work-tree --namespace --super-prefix --config-env --attr-source].freeze
        STAGING = %w[add commit].freeze
        STORES = %w[add commit stash rm mv].freeze
        FILE_LETTERS = { "curl" => "TK" }.freeze
        PLAIN_STAGING_OPTION = /\A(-[mqsv]+|--(message(=.*)?|quiet|signoff|verbose))\z/
        GIT_PATCH = ["puSGLUc", %w[
          --patch --unified --patch-with-stat --patch-with-raw --word-diff --color-words --cc --remerge-diff
        ]].freeze
        # The last of these git reads decides the format. A bare `--pretty` is
        # medium, which prints the body, as `log`'s default does.
        GIT_FORMAT_OPTION = /\A--(oneline\z|format(=|\z)|pretty(=|\z))/
        GIT_BODY_FORMATS = %w[medium full fuller raw email mboxrd].freeze
        GIT_BODY = /%[-+ ]?[bB]/
        # The git subcommands that take a `<rev>:<path>` whose path is relative to the tree, not to the cwd.
        GIT_REV_PATHS = %w[show cat-file diff grep ls-tree archive blame log].freeze
        REV_PATH = /\A[^:]*:(?:[0-3]:)?(.*)\z/m
        UNZIP_ABSOLUTE = /\A-[^-]*:/
        # The one sed form read as a script: a line or range, then `p`, `d` or `q`. Any other script, and any
        # option that could hand it one, may hold an `e`, `r` or `w` command that nothing here reads.
        SED_OPTION = /\A(-[nsEzur]+|-i\S*|--quiet|--silent|--sandbox|--in-place(=\S*)?)\z/
        # A print, delete or quit over a line range, or a substitution whose flags cannot run or write anything.
        SED_SCRIPT = Regexp.union(
          /\A\s*(?:\d+|\$)?(?:,\s*(?:\d+|\$))?\s*[pdq]\s*\z/,
          /\As(.)(?:(?!\1)[^\\\n])*\1(?:(?!\1)[^\\\n])*\1[gIiMmp0-9]*\s*\z/
        )

        FIND_ACTIONS = %w[-exec -execdir -ok -okdir -delete -fprint -fprint0 -fprintf -fls].freeze

        # Derived from the readings themselves, so a program is listed when something here already knows it.
        # A writer alone is read through for what it writes and no more: `pip install -r /etc/r.txt` runs no
        # `install` the call must leave for.
        HANDS_ON = [*Programs::RUNNERS, *Recursive::PLAIN.keys].to_set.freeze
        WRITERS = [*Writes::EVERY_OPERAND, *Writes::DESTINATION, *Writes::OUTPUTS.keys,
                   *Writes::PLAIN.keys].to_set.freeze
        LISTED = (HANDS_ON | WRITERS).freeze

        # A list of exceptions rather than of directory changers, so a program
        # nobody listed -- ninja, bsdtar, pnpm -- stays opaque on `-C`.
        DIRECTORY_LETTERS = Hash.new("C").merge(
          %w[grep egrep fgrep zgrep rg ag ack diff ls].to_h { [_1, ""] },
          "patch" => "Cd", "unzip" => "Cd", "ruby" => "Cx", "perl" => "x"
        ).freeze
        DIRECTORY_LONG = %w[--directory --chdir --cwd --work-tree].freeze
        OWN_FLAG = { "ls" => %w[--directory], "install" => %w[--directory] }.freeze
        # jq reads a module's file, from its library path, for each of these; a filter file may hold any of them.
        JQ_LOADS = /\b(?:import|include|modulemeta)\b/

        # @param name [String] a program's last path segment
        # @return [String] the name the readings are keyed by
        def self.command_of(name)
          return "tar" if TARS.include?(name)

          BUNDLES.include?(name) ? "bundle" : Programs.canonical(name)
        end

        # @param word [String] a program as written, path included
        # @return [Boolean] whether some reading here knows the program, as a runner, a reader of trees or a writer
        def self.listed?(word) = LISTED.include?(command_of(word.rpartition("/").last))

        # @param word [String] a program as written, path included
        # @return [Boolean] whether it is a runner or a reader of trees, which a wrapper may hand its words to
        def self.hands_on?(word) = HANDS_ON.include?(command_of(word.rpartition("/").last))

        # @param word [String] a program as written, path included
        # @return [Boolean] whether the lists of what a program writes know it
        def self.writes?(word) = WRITERS.include?(command_of(word.rpartition("/").last))

        # A bare `.` is a directory far oftener than the `source` builtin it spells.
        PROGRAM_NAME = /\A[A-Za-z][\w.+-]*\z/

        # @param literals [Array<Word::Literal, nil>] a stage's words, program first
        # @return [Array<Integer>] each later word whose last path segment names a program some reading lists
        def self.wrapped_at(literals)
          literals.each_index.drop(1).select do |index|
            name = literals[index]&.text.to_s.rpartition("/").last
            PROGRAM_NAME.match?(name) && LISTED.include?(command_of(name)) && !bundled_exec?(literals, index)
          end
        end

        # The `exec` of `bundle exec` is bundle's own word, read with it, and no builtin of that name.
        def self.bundled_exec?(literals, index)
          literals[index].text == "exec" && BUNDLES.include?(literals[index - 1]&.text.to_s.rpartition("/").last)
        end
        private_class_method :bundled_exec?

        # @param texts [Array<String>] the stage's unquoted words, program first
        # @param untrusted [Boolean] the name may not be the program that runs,
        #   so only a reading that makes it opaque applies, never one that
        #   claims to know what a git command does
        # @param unread [Boolean] a word is not the literal bash hands the program, so it may be any option
        # @param wrapped [Boolean] an unlisted program runs this one, so it is read as an untrusted name is, except
        #   that no word it names is marked as possibly written: the plain reading of the words already stands
        def initialize(texts, untrusted: false, unread: false, wrapped: false)
          @written_name = texts.first.to_s
          @name = @written_name.rpartition("/").last
          @command = Runs.command_of(@name)
          @untrusted = untrusted
          @unread = unread
          @wrapped = wrapped
          @argv = Argv.new(texts.drop(1), @command)
          @subcommand = git_subcommand if @command == "git"
          @writes = Writes.new(@command, texts.drop(1), subcommand: @subcommand)
          @recursive = Recursive.new(@command, texts.drop(1))
          @scripts = Spelled.script_words(texts).map { _1 - 1 }.freeze
        end

        # @param index [Integer] into the words after the program
        # @return [Boolean] the word is program text or a commit's message, which names no file
        def script?(index) = @scripts.include?(index)

        def git? = @command == "git" && !@untrusted

        # @return [Discard, nil] what this git command throws away
        def discard
          return unless git? && @subcommand

          GitDiscard.of(word(@subcommand), @argv.words.drop(@subcommand + 1))
        end

        # A git run through a wrapper is built untrusted, so its subcommand cannot be told and it counts
        # whatever it says; any other is judged by {GitDiscard.destructive?}.
        def destructive?
          return true if @command == "git" && @untrusted
          return false unless git? && @subcommand

          GitDiscard.destructive?(word(@subcommand), @argv.words.drop(@subcommand + 1))
        end

        # A written pathspec such as `.` reaches the store without being a path the command implies, so every
        # path of its stage carries what it discards and whether it can discard or rewrite.
        def marked_with_git_effect(paths)
          found = discard
          changes = destructive?
          paths.map { _1.is_a?(Path) ? _1.with(discard: found, destructive: changes) : _1 }
        end

        # @param index [Integer] into the words after the program
        # @return [Integer, nil] where the file name this word writes starts, or nil when it writes nothing
        def writes_at(index) = (@writes_at ||= @untrusted ? {} : @writes.targets.to_h)[index]

        # @return [Boolean] it writes the directory it runs in, because it names no other
        def writes_here? = !@untrusted && @writes.here?

        # @return [Boolean] every word it names may be written, since the name may not be the program that runs
        def writes_anything? = @untrusted && !@wrapped

        # An untrusted name's operands are still read whole when the program it names is the reader, because a
        # reading that leaves out a tree only hides one.
        #
        # Kept, since asking the words each time is as long as the words, once per word.
        #
        # @return [Set<Integer>] the words it reads everything below
        def roots = (@roots ||= @recursive.roots.to_set)

        # @param index [Integer] into the words after the program
        # @return [Boolean] the word is the pattern a search looks for, which names no file
        def needle?(index) = !@untrusted && (@needle ||= [@recursive.needle]).first == index

        # @return [Boolean] it reads everything below the directory it runs in, and names no other
        def reads_cwd? = (@reads_cwd ||= [@recursive.cwd?]).first

        # @param indexes [Array<Integer>] into the words, program first, of program text a wrapped shell runs
        # @return [Runs] this, with those words program text too
        def skipping(indexes) = tap { @scripts = [*@scripts, *indexes.map { _1 - 1 }].freeze }

        # @return [Boolean] a git command that adds to the checkout's own store, so the `.git` beside its
        #   directory is written
        def writes_store? = git? && STORES.include?(word(@subcommand))

        # @return [String] the letters of the options whose attached value is a file the program reads
        def file_letters = @untrusted ? "" : FILE_LETTERS.fetch(@command, "")

        def opaque? = runs_others? || changes_directory? || extracts_outside?

        # @param index [Integer] into the words after the program
        def option?(index) = @argv.option?(index)

        # Whether it reads the working tree the directory it runs in holds, without a word naming it.
        def reads_tree?
          return false unless git?

          subcommand = word(@subcommand)
          return widens_staging? if STAGING.include?(subcommand)
          return false if GitReads.facet?(subcommand, :tree_free) || git_stats_only?

          subcommand != "log" || @argv.flag?(*GIT_PATCH) || git_body?
        end

        # A git's one `-C DIR`, written before the subcommand, names the directory it runs in, so its stage can
        # be read from there. A subcommand that is not read-only is read so only where the `-C` leads it alone,
        # because another global option could move where its write lands.
        #
        # @return [Integer, nil] the word, among those after the program, that holds the directory
        def git_directory
          return unless git? && @subcommand

          moves = (0...@subcommand).select { @argv.option?(_1) && word(_1).start_with?("-C") }
          at = moves.first
          at + 1 if moves.one? && word(at) == "-C" && (GitReads.facet?(word(@subcommand), :read_only) ||
                                                           (at.zero? && at + 2 == @subcommand))
        end

        # @return [Array<String>] each `<rev>:<path>` operand's path
        def rev_paths
          return [] unless git? && GIT_REV_PATHS.include?(word(@subcommand))

          @argv.operands.select { _1 > @subcommand }.filter_map { REV_PATH.match(word(_1))&.[](1) }
        end

        private

        def word(index) = index ? @argv.words[index].to_s : ""

        # An add or commit that names files stages those files, and one the thin check does not know, a
        # whole-tree pathspec or an option that could widen it reaches everything in the tree.
        def widens_staging?
          rest = @argv.words.each_index.select { _1 > @subcommand }
          rest.any? do |index|
            text = word(index)
            @argv.option?(index) ? !PLAIN_STAGING_OPTION.match?(text) : GitDiscard::TOP.include?(text) || GitDiscard::MAGIC.match?(text)
          end
        end

        # The first word that is not an option or the value of one of git's own.
        def git_subcommand
          words = @argv.words
          index = 0
          index += GIT_VALUED.include?(words[index]) ? 2 : 1 while index < words.size && @argv.option?(index)
          index if index < words.size
        end

        def runs_others?
          ([@name, @command].intersect?(RUNS_OTHERS) && !bare_env?) || ALWAYS_OPAQUE.include?(@command) ||
            (@command == "find" && @argv.words.intersect?(FIND_ACTIONS)) ||
            (PROGRAM_OPTIONS.key?(@command) && @argv.flag?(*PROGRAM_OPTIONS[@command], before: @subcommand)) ||
            (@command == "bundle" && @argv.words.first != "install") || runs_code? || runs_a_helper?
        end

        def runs_a_helper? = sed_runs? || jq_loads? || opens_in_program?

        # `--sandbox` refuses the commands that reach outside, so it lets any script by.
        def sed_runs?
          return false if @command != "sed" || @argv.flag?("", %w[--sandbox])

          script = @argv.operands.first
          !(script && SED_SCRIPT.match?(word(script)) && @argv.options.all? { SED_OPTION.match?(word(_1)) })
        end

        # `git grep -O<cmd>` runs the command on the files it matched.
        def opens_in_program?
          git? && word(@subcommand) == "grep" && @argv.options.any? { |index| pager_option?(word(index)) }
        end

        def pager_option?(option)
          name = option.partition("=").first
          option.match?(/\A-[^-]*O/) || (name.size > 4 && "--open-files-in-pager".start_with?(name))
        end

        # With nothing to run, env prints the environment the child was lent.
        def bare_env? = @written_name == "env" && !@untrusted && @argv.words.empty?

        # Each of these may write a name the archive or patch chose, anywhere.
        def extracts_outside?
          case @command
          when "tar" then @argv.flag?("P", %w[--absolute-names])
          when "cpio" then @argv.flag?("i", %w[--extract]) && !@argv.flag?("", %w[--no-absolute-filenames])
          when "git" then word(@subcommand) == "apply" && @argv.words.include?("--unsafe-paths")
          when "unzip" then @argv.options.any? { UNZIP_ABSOLUTE.match?(word(_1)) }
          else false
          end
        end

        # An awk program could call `system` or pipe to a command, and nothing here reads one.
        def runs_code?
          if Programs::SHELLS.include?(@command)
            @argv.flag?("cs", %w[--command]) || stdin_script?
          elsif Programs::AWKS.include?(@command)
            true
          elsif FROM_A_FILE.include?(@command)
            @argv.flag?(*Programs::INLINE_CODE.fetch(@command, NO_FLAGS)) || stdin_script?
          else
            false
          end
        end

        # An option before the script could take it as a value, so the program may read stdin; only a first word
        # that is no option is the script, unless all it asked for was a version or help.
        def stdin_script?
          return STDIN_SCRIPT.match?(word(0)) if @argv.words.any? && !@argv.option?(0)

          !@argv.words.intersect?(ASKS_FOR_HELP)
        end

        def jq_loads?
          @command == "jq" && (@argv.flag?("f", %w[--from-file]) || @argv.operands.any? { JQ_LOADS.match?(word(_1)) })
        end

        def changes_directory?
          own = git_directory && (git_directory - 1)
          @argv.options.any? { _1 != own && moves?(_1) }
        end

        def moves?(index)
          option = word(index)
          (DIRECTORY_LONG.include?(option.partition("=").first) && !own_flag?(option)) ||
            (!option.start_with?("--") && @argv.cluster(index).count(directory_letters).positive?)
        end

        def own_flag?(option) = !@untrusted && OWN_FLAG.fetch(@command, []).include?(option)

        # An exception for `-C` narrows; an untrusted program keeps the default.
        def directory_letters = @untrusted ? "C#{DIRECTORY_LETTERS[@command]}" : DIRECTORY_LETTERS[@command]

        # Only a subcommand `GitReads` calls tree-free prints no file contents, because nearly every other one
        # can print a blob, a patch or a commit body (a body can quote any file); `log` joins them
        # when it prints neither, and `diff` when it prints only names and counts.
        def git_stats_only?
          return false unless word(@subcommand) == "diff" && !@unread

          global, own = @argv.options.map { [_1, word(_1)] }.partition { |index, _| index < @subcommand }
          Named.git_stats_only?("diff", options: own.map(&:last), global: global.map(&:last))
        end

        def git_body?
          chosen = @argv.options.map { @argv.words[_1] }.grep(GIT_FORMAT_OPTION).last
          return true if chosen.nil?

          format = chosen == "--oneline" ? "oneline" : chosen.partition("=").last
          format.empty? || GIT_BODY_FORMATS.include?(format) || GIT_BODY.match?(format)
        end
      end

      # Where a parse's compound statements bound its stages and redirects:
      # which subshell a stage runs in, which loop repeats it, and which
      # redirect bash applies to a whole compound rather than to one stage.
      # Mutable while a walk enters and leaves subshells.
      class Compounds
        SUBSHELL = "subshell"
        LOOP = "while_statement"

        # @param result [Parse::Result]
        def initialize(result)
          @result = result
          @open = []
        end

        # Bash opens one where its compound starts, so it lands where the walk
        # started only when no stage before it moved the shell.
        #
        # @yieldparam stage [Parse::Stage] one that starts before a redirect no stage owns
        # @yieldreturn [Boolean] whether that stage may move the shell
        # @return [Array<Parse::Redirect>, nil] those no stage owns; nil when a stage before one moved
        def unowned_at_start
          found = unowned
          found unless found.any? { |redirect| @result.stages.any? { before?(_1, redirect) && yield(_1) } }
        end

        # Each unowned redirect follows a compound with no stage or join
        # between, so bash applies it to the whole of that compound.
        def readable? = unowned.all? { trailing?(_1.byte_range.begin) }

        # @param at [Integer] where a stage starts
        def looped?(at) = !ranges(LOOP, at).empty?

        # Bash runs a subshell in a copy of the shell, so leaving one restores
        # the state it was entered with.
        #
        # @param at [Integer] where the next stage starts
        # @param state [Object] the walk's state before it
        # @return [Object] the state the stage runs with
        def enter(at, state)
          left = @open.reject { |range, _| range.cover?(at) }
          state = left.first.last unless left.empty?
          @open -= left
          entered = ranges(SUBSHELL, at).reject { |range| @open.any? { _1.first == range } }
          @open.concat(entered.map { [_1, state] })
          state
        end

        private

        def unowned = @result.redirects - @result.stages.flat_map(&:redirects)

        def before?(stage, redirect) = stage.byte_range.begin < redirect.byte_range.begin

        def ranges(kind, at)
          @result.compounds.select { _1.kind == kind && _1.byte_range.cover?(at) }.map(&:byte_range)
        end

        # A later-ending compound leaves less room for a mark before the redirect, so only the
        # last to end before it need be checked, and both lookups bisect lists sorted once.
        def trailing?(at)
          @ends ||= @result.compounds.map { _1.byte_range.end }.sort
          @marks ||= [*@result.stages, *@result.separators].map { _1.byte_range.begin }.sort
          last = (@ends.bsearch_index { _1 > at } || @ends.size) - 1
          return false if last.negative?

          mark = @marks.bsearch { _1 >= @ends.fetch(last) }
          mark.nil? || mark > at
        end
      end

      # The grammar reads a digit touching a redirect as a word of the command and leaves the redirect without
      # a descriptor, where bash takes the digit for the descriptor: `python3 0< run.py` runs its stdin, not a
      # script named `0`. This is the stage as bash reads it.
      class Descriptors
        Placed = Data.define(:argv, :redirects)
        TOUCHING = /(?:\A|[ \t])(\d+)\z/
        REDIRECT_LEADING = /\A\d*[<>]/

        # @param result [Parse::Result]
        # @param stage [Stages::Stage, Parse::Stage]
        # @return [Placed, nil] the stage's words and redirects with each such digit made a descriptor; nil when
        #   the digit is not where the grammar leaves it, so the stage cannot be placed
        def self.placed(result, stage)
          argv = without_leading_redirects(result, stage)
          return unless argv

          stage.redirects.each_index.inject(Placed.new(argv:, redirects: stage.redirects)) do |placed, at|
            placed && claim(result.source, placed, at)
          end
        end

        # A redirect written before the command word is left in the stage's words too, in the order the redirects
        # come, so it would be taken for the program.
        def self.without_leading_redirects(result, stage)
          assigned = result.assignments.count { stage.byte_range.cover?(_1.begin) }
          head = stage.argv.take(assigned)
          kept = stage.argv.drop(assigned).drop(leading(result, stage, assigned))
          head + kept unless [*head, kept.first].any? { _1&.match?(REDIRECT_LEADING) }
        end
        private_class_method :without_leading_redirects

        def self.leading(result, stage, assigned)
          words = stage.argv.drop(assigned)
          stage.redirects.each_with_index.take_while { |redirect, at| words[at] == slice(result, redirect) }.size
        end
        private_class_method :leading

        def self.slice(result, redirect) = result.source.byteslice(redirect.byte_range)
        private_class_method :slice

        def self.claim(source, placed, at)
          redirect = placed.redirects.fetch(at)
          digits = source.byteslice(0, redirect.byte_range.begin).b[TOUCHING, 1] if redirect.descriptor.empty?
          return placed unless digits

          words = at.zero? ? placed.argv : placed.redirects.fetch(at - 1).extra_words
          return unless words.last == digits

          claimed(placed, at, redirect.with(descriptor: digits), words[...-1])
        end
        private_class_method :claim

        def self.claimed(placed, at, redirect, rest)
          redirects = placed.redirects.dup.tap { _1[at] = redirect }
          return Placed.new(argv: rest, redirects:) if at.zero?

          redirects[at - 1] = redirects.fetch(at - 1).with(extra_words: rest)
          Placed.new(argv: placed.argv, redirects:)
        end
        private_class_method :claimed
      end

      # Whether a heredoc's body is text bash passes on unread.
      module LiteralHeredoc
        # Quoted whole, so the body is not expanded and the word bash ends it on is known for certain.
        QUOTED_DELIMITER = /\A(?:'(\w+)'|"(\w+)"|\\(\w+))\z/
        BLANK_LINE = /\A[ \t]*\z/
        DASHED = "<<-"
        LEADING_TABS = /\A\t+/

        # The rest of its line must be blank, since a word or command there is
        # folded into the heredoc and would run unread. The grammar also ends
        # one on lines bash does not, ` EOF` or `EOF;x`, so the line it ended
        # on must be the word exactly. And it can run past an exact end line,
        # as it does after a lone `\` line, so no body line may match the word.
        #
        # @param heredoc [Parse::Heredoc]
        # @return [Boolean]
        def self.literal?(heredoc)
          word = heredoc.delimiter[/\w+/] if heredoc.delimiter.match?(QUOTED_DELIMITER)
          lines = heredoc.lines.map { heredoc.operator == DASHED ? _1.sub(LEADING_TABS, "") : _1 }
          *body, ending = lines
          !word.nil? && heredoc.rest_of_line.match?(BLANK_LINE) && ending == word &&
            body.none? { _1.match?(/\A\s*#{word}(?:[\s;&|#]|\z)/) }
        end
      end

      # Stages that run words this cannot read in the shell itself, or change what later words mean to it, where a
      # `cd` may be among them: a trap's action runs at a later command, `hash -p` and `enable` change which
      # program a name runs, and `command` or `builtin` runs the word after it as the shell does.
      module UnreadMoves
        UNREADABLE = %w[source . eval].freeze
        SHELL_WRAPPERS = %w[command builtin time !].freeze
        TRAP_READS = %w[-p -l -].freeze
        HASH_PATH = /\A-\w*p/
        # The one pattern for a `NAME=value` word. {.inside} skips it after any wrapper; {Executable::Resolver::Peel}
        # reads it only after `time` and `env`, where bash does, so the walk holds for it after `command`.
        ASSIGNMENT = /\A[A-Za-z_][A-Za-z0-9_]*=/

        # @param inner [Array<String>] a stage's words, as {.inside} leaves them
        # @return [Boolean] whether the stage may leave the shell in a directory no word names
        def self.unreadable?(inner)
          UNREADABLE.include?(inner.first) || sets_a_trap?(inner) || redirects_a_name?(inner)
        end

        # The looser of the two readers on purpose: {Executable::Resolver::Peel} reads what a wrapper runs, and this
        # only has to say where the words stop being the wrapper's. A word skipped here that Peel keeps (a `NAME=`
        # after `command`, a `!`, a `-v` after `--`) can only make the walk hold, never clear.
        #
        # @param texts [Array<String>] a stage's words
        # @return [Array<String>] the words `command`, `builtin`, `time` and `!` run in the shell, stacked in any
        #   order, with their options and any `NAME=value` words left off
        def self.inside(texts)
          texts.drop_while { SHELL_WRAPPERS.include?(_1) || _1.start_with?("-") || _1.match?(ASSIGNMENT) }
        end

        # @param word [String] a `NAME=value` word
        # @return [Boolean] whether it is one no program can be chosen or loaded by, as {Walk} allows before a stage
        def self.harmless?(word) = Walk::HARMLESS_ASSIGNMENT.match?(word)

        # @param texts [Array<String>] a stage's words
        # @return [Boolean] whether the stage, wrappers read through, is a `cd`, `pushd` or `popd`
        def self.changes_directory?(texts) = Walk::DIRECTORY_CHANGERS.include?(inside(texts).first)

        # @param texts [Array<String>] a stage's words, the in-shell wrappers already left off by {.inside}
        # @return [Boolean] whether it sets a trap's action, a string the shell runs at a later command
        def self.sets_a_trap?(texts) = texts.first == "trap" && texts.size > 1 && !TRAP_READS.include?(texts[1])

        def self.redirects_a_name?(texts)
          (texts.first == "enable" && texts.size > 1) || (texts.first == "hash" && texts.drop(1).any?(HASH_PATH))
        end
        private_class_method :redirects_a_name?
      end

      # What a `set` or `shopt` changes of how the shell reads the words after it.
      module SetOptions
        NEUTRAL_LETTERS = %w[e u x v E T a].freeze
        GLOB_LETTERS = %w[f B].freeze
        NEUTRAL_NAMES = %w[errexit nounset pipefail xtrace verbose errtrace functrace allexport].freeze
        # Each changes how bash expands the words after it: `dotglob` lets `*` match `.env`, `set -f` stops
        # globbing, `globstar` makes `**` recurse.
        GLOB_NAMES = %w[noglob braceexpand extglob nullglob globstar dotglob nocaseglob failglob].freeze
        CLUSTER = /\A[-+]([A-Za-z]+)\z/
        RANK = %i[neutral globs unknown].freeze

        # @param texts [Array<String>] a stage's words, as {UnreadMoves.inside} leaves them
        # @return [Symbol, nil] nil for any other program; else `:neutral`, `:globs` for an option that changes how
        #   a glob or brace expands, or `:unknown`
        def self.kind(texts)
          case texts.first
          when "set" then worst(kinds_of_set(texts.drop(1)))
          when "shopt" then shopt_kind(texts.drop(1))
          end
        end

        def self.kinds_of_set(args)
          return [:neutral] if args.empty?

          args.each_with_index.map { |word, at| word_kind(word, previous: (args[at - 1] if at.positive?)) }
        end

        def self.word_kind(word, previous:)
          return name_kind(word) if %w[-o +o].include?(previous)
          return :neutral if %w[-o +o].include?(word)

          letters = word[CLUSTER, 1]&.chars
          return :unknown unless letters

          worst(letters.map { letter_kind(_1) })
        end

        def self.letter_kind(letter)
          return :neutral if NEUTRAL_LETTERS.include?(letter)

          GLOB_LETTERS.include?(letter) ? :globs : :unknown
        end

        def self.name_kind(name)
          return :neutral if NEUTRAL_NAMES.include?(name)

          GLOB_NAMES.include?(name) ? :globs : :unknown
        end

        def self.shopt_kind(args)
          flag, *names = args
          return :neutral if %w[-p -q].include?(flag) && names.empty?
          return :unknown unless %w[-s -u].include?(flag) && names.any?

          worst(names.map { GLOB_NAMES.include?(_1) ? :globs : :unknown })
        end

        def self.worst(kinds) = kinds.max_by { RANK.index(_1) }
        private_class_method :kinds_of_set, :word_kind, :letter_kind, :name_kind, :shopt_kind, :worst
      end

      # Whether one stage's words leave the walk unable to name what it touches.
      Opacity = Data.define(:dir, :home) do
        # A mover leaves later words where the walk cannot place them, so the flag it sets is what tells a gate that
        # a relative path after it may be somewhere else; those later paths are still named, for a disclosure scan.
        #
        # @param program [Runs]
        # @param words [Words]
        # @return [Boolean]
        def stage?(program, words)
          program.opaque? || filled_option?(words) || descriptor?(words.texts.first) ||
            UnreadMoves.unreadable?(words.inside)
        end

        private

        # The file behind a process's own entry or descriptor is whatever that process holds, so no word names it.
        def descriptor?(word) = word&.include?("/") && Named.resolved(word, dir, home:).to_s.match?(PROCESS_FILE)

        # Argv reads an option's letters from its text, but bash hands the
        # program digits where a fill sits, so the cluster it runs is unknown.
        def filled_option?(words) = words.literals.any? { _1&.filled && _1.text.start_with?("-") }
      end

      # What a call spells out that no stage's reading covers: the words a `for` loop runs over, which its body reads
      # through a variable, and every word of every stage.
      module Spelled
        LIST = /\bfor\s+[A-Za-z_]\w*\s+in\s+([^;\n]*?)\s*[;\n]\s*do\b/

        MESSAGE_COMMANDS = %w[commit tag merge notes revert stash].freeze
        AWK_VALUED = %w[-F -v].freeze
        ASSIGNMENT = /\A\w+=/

        # @param result [Parse::Result]
        # @param scripts [#call] given a stage and its words, the indexes of program text a wrapped shell runs
        # @return [Array<Array(String, Word, Boolean)>] each word of each stage, and each a redirect folds into its
        #   target, as written, as read, and whether it is program text, a message or from a broken parse; one that
        #   cannot be read is left out
        def self.words(result, scripts = ->(*) { [] })
          result.stages.flat_map { |stage| stage_words(stage, result.broken?, scripts) }
        end

        def self.stage_words(stage, broken, scripts)
          seen = stage.argv.map(&:scrub)
          lead = seen.take_while { _1.match?(ASSIGNMENT) }.size
          program = program_words(stage, seen, lead, scripts)
          [*stage.argv, *stage.redirects.flat_map(&:extra_words)].each_with_index.filter_map do |raw, index|
            (literal = Word.read(raw)) && [raw, literal, broken || program.include?(index)]
          end
        end

        # @return [Array<Integer>] the argv indexes of program text, the stage's own and a wrapped shell's
        def self.program_words(stage, seen, lead, scripts)
          own = script_words(seen.drop(lead).map { Word.literal_text(_1) })
          [*own, *wrapped_scripts(stage, lead, scripts)].map { _1 + lead }
        end
        private_class_method :program_words

        # The program text a shell run through an unlisted program takes is no file's name there either.
        def self.wrapped_scripts(stage, lead, scripts)
          raws = stage.argv.drop(lead)
          words = Words.new(raws:, literals: raws.map { Word.read(_1) })
          inner = Handed.unbundled(words)
          scripts.call(stage, inner).map { _1 + words.texts.size - inner.texts.size }
        end
        private_class_method :wrapped_scripts

        # @param texts [Array<String, nil>] a stage's unquoted words, program first
        # @return [Array<Integer>] the words that are program text or a commit's message, which name no file
        def self.script_words(texts)
          name = Programs.canonical(texts.first.to_s.rpartition("/").last)
          rest = texts.drop(1).map(&:to_s)
          found =
            if Programs::AWKS.include?(name) then awk_program(rest)
            elsif name == "git" then message(rest)
            elsif Programs::SHELLS.include?(name) then inline(rest, "c", [])
            elsif Programs::INLINE_CODE.key?(name) then inline(rest, *Programs::INLINE_CODE.fetch(name))
            else []
            end
          found.map { _1 + 1 }
        end

        def self.inline(words, letters, longs)
          words.each_with_index do |word, index|
            return [] unless word.start_with?("-")

            name, equals, = word.partition("=")
            return [equals.empty? ? index + 1 : index] if word.start_with?("--") && longs.include?(name)

            cluster = word.delete_prefix("-")
            at = cluster.index(/[#{letters}]/) unless word.start_with?("--")
            return [cluster.size > at + 1 ? index : index + 1] if at && cluster[0, at].match?(/\A[a-zA-Z]*\z/)
          end
          []
        end

        def self.awk_program(words)
          skip = false
          words.each_with_index do |word, index|
            return [] if word.start_with?("-f", "--file")

            if skip then skip = false
            elsif AWK_VALUED.include?(word) then skip = true
            elsif !word.start_with?("-") then return [index]
            end
          end
          []
        end

        def self.message(words)
          return [] unless MESSAGE_COMMANDS.include?(words.find { !_1.start_with?("-") })

          words.each_with_index.flat_map do |word, index|
            attached = word.match?(/\A--message=|\A-[a-z]*m./)
            apart = word == "--message" || word.match?(/\A-[a-z]*m\z/)
            if attached
              [index]
            else
              (apart ? [index + 1] : [])
            end
          end
        end
        private_class_method :stage_words, :inline, :awk_program, :message

        # @param source [String] the command
        # @param cwd [String] absolute
        # @param home [String, nil]
        # @return [Array<Path>] what the lists name, each as a read
        def self.reads(source, cwd:, home:)
          source.b.scan(LIST).flat_map do |(list)|
            text = "cat #{list.force_encoding(source.encoding)}"
            Named.from(Parse.new.call(text), cwd:, home:).paths.map { |path| path.with(written: false) }
          end
        end
      end

      # `inside` is read by several checks per stage on the bash-call path, so it is taken once, here. An
      # unreadable word stays as written in `texts`; naming it makes the command opaque.
      Words = Data.define(:raws, :literals, :texts, :inside) do
        def initialize(raws:, literals:)
          texts = literals.zip(raws).map { |literal, raw| literal&.text || raw }
          super(raws:, literals:, texts:, inside: UnreadMoves.inside(texts))
        end

        # A cd the walk would bind, found behind `time`, `command`, `builtin` or `!`, which it does not read through.
        def cd_behind_a_wrapper? = inside.size < texts.size && Walk::DIRECTORY_CHANGERS.include?(inside.first)
      end

      # Words that only hand the stage on to the program they name, so what runs is read from there.
      module Handed
        # `bundle exec X` runs X as the bundle resolves it -- a binstub, or a gem's code loaded first -- so X may
        # not be the program its name says, and only the readings that make it opaque still apply.
        #
        # @param words [Words]
        # @return [Words] those after `bundle exec`, or the same words
        def self.unbundled(words)
          bundle, exec, program = words.texts
          return words unless Runs::BUNDLES.include?(bundle.to_s.rpartition("/").last) && exec == "exec" &&
                              program && !program.start_with?("-")

          from(words, 2)
        end

        # Past this many readings in one stage, the stage is read as opaque and none is made. Each reading walks
        # the words from its own start, so a stage costs readings times words, and a command may be as long as
        # {Parse::MAX_BYTES} of one-letter operands.
        MOST_READINGS = 8

        # One reading a stage's later word asks for: a runner or a reader of trees is read as an untrusted name, a
        # writer as written and only for what it writes, which the call's paths do not carry.
        Hop = Data.define(:words, :before, :writer)

        # A program no reading lists may hand its words to a runner or a reader of trees: `uv run grep -r KEY .`
        # runs grep. Any later word may be that program, since an option's value can come first, so each is also
        # read as the command it would run, from there on.
        #
        # @param words [Words]
        # @return [Array<Hop>, nil] none for a listed program; nil past {MOST_READINGS}
        def self.hops(words)
          return [] if Runs.listed?(words.texts.first.to_s)

          asked = readings_asked(words)
          return if asked.size > MOST_READINGS

          asked.map { |at, writer| Hop.new(words: unbundled(from(words, at)), before: words.texts.first(at), writer:) }
        end

        def self.readings_asked(words)
          Runs.wrapped_at(words.literals).flat_map do |at|
            program = words.texts[at].to_s
            [(false if Runs.hands_on?(program)), (true if Runs.writes?(program))].compact.map { [at, _1] }
          end
        end
        private_class_method :readings_asked

        # @param words [Words]
        # @param opaque [Array<Hop>] the readers among the words that read as opaque: only a shell's program text
        #   names no file
        # @return [Array<Integer>] the indexes in the words of the program text those readers run
        def self.script_indexes(words, opaque)
          opaque.flat_map do |hop|
            shift = words.texts.size - hop.words.texts.size
            Spelled.script_words(hop.words.texts).map { _1 + shift }
          end
        end

        def self.from(words, at) = Words.new(raws: words.raws.drop(at), literals: words.literals.drop(at))
        private_class_method :from
      end

      # The walk's reading of a stage that an unlisted program may hand on to another: its own words, then one
      # reading for each later word that names a program. Mixed into {Walk}, which owns `reading` and the state.
      module Wrapping
        private

        def name(stage, words)
          return if @placing

          inner = Handed.unbundled(words)
          readings = (Handed.hops(inner) || halt)&.to_h { [_1, through(stage, _1)] }.to_h
          plain = reading(stage, inner, untrusted: !inner.equal?(words), scripts: scripts_of(inner, readings))
          @opaque ||= plain.include?(:opaque)
          @paths.concat(plain.grep(Path))
          readings.each { |hop, found| keep(stage, hop, found) }
        end

        # @return [Array<Integer>] the program text of the opaque readers among a stage's later words
        def opaque_scripts(stage, words)
          scripts_of(words, (Handed.hops(words) || []).to_h { [_1, through(stage, _1)] })
        end

        def scripts_of(words, readings)
          opaque = readings.select { |_, found| found.include?(:opaque) }.keys
          Handed.script_indexes(words, opaque)
        end

        def through(stage, hop) = reading(stage, hop.words, untrusted: !hop.writer, wrapped: !hop.writer)

        def keep(stage, hop, found)
          @wrapped << Reading.of(found, hop, stage: stage.byte_range.begin)
          @paths.concat(found.grep(Path)) unless hop.writer
        end
      end

      # One pass over a parse, stage by stage, carrying the directory a bound
      # `cd` moved to. Mutable while it walks; what it hands back is frozen.
      class Walk
        include Wrapping

        # Literal structure and the compound statements whose keywords the parse
        # places. Anything else -- an expansion, a function, a case -- is read as
        # opaque. A simple expansion, an assignment and a heredoc are here only
        # because {Word}, {HARMLESS_ASSIGNMENT} and the heredoc check read the few
        # they can and refuse every other. A substitution is here so the walk
        # reaches it, and it never reads, since bash splits and globs what it prints.
        READABLE_KINDS = %w[
          program list pipeline command command_name word number concatenation
          raw_string string simple_expansion file_redirect redirected_statement comment
          variable_assignment heredoc_redirect command_substitution
          subshell compound_statement while_statement if_statement
        ].freeze

        # An allowlist, because a name nobody listed may choose the program
        # (`PATH`), load code (`LD_PRELOAD`, `BASH_ENV`) or name a file the
        # words do not; a value with no slash keeps a locale or zone off disk.
        HARMLESS_ASSIGNMENT = /\A(?:RUST_BACKTRACE|RUST_LOG|NO_COLOR|FORCE_COLOR|CLICOLOR(?:_FORCE)?|COLUMNS|
                                LANG|LANGUAGE|LC_[A-Z]+|TZ)=[A-Za-z0-9_.,:@+-]*\z/x
        ENV = "env"
        # bash expands a `~` after the `=` or a `:` of an assignment, which the argv would not show.
        ASSIGNED_TILDE = /[=:]~/
        # A builtin's prefix assignments can outlive the stage, and these run another command in the shell.
        IN_THE_SHELL = %w[exec command builtin eval source .].freeze

        DIRECTORY_CHANGERS = %w[cd pushd popd].freeze
        AND = "&&"
        AFTER_A_CD = [AND, "|"].freeze
        LONG_VALUE = /\A--[^=]+=/
        SHORT_LETTERS = /\A-[A-Za-z0-9]*/
        DUPLICATIONS = %w[>& <&].freeze
        DESCRIPTOR = /\A(\d+|-)\z/
        NOT_A_NAME = ["", ".", ".."].freeze
        LONE_DASH = "-"
        RECURSIVE = "**"

        def initialize(result, cwd:, home:)
          @result = result
          @home = home if home.is_a?(String) && home.start_with?("/")
          @dir = @start = cwd
          @moved = false
          @placing = false
          @globs_changed = false
          @paths = []
          @opaque = false
          @wrapped = []
          @directories = []
          @compounds = Compounds.new(result)
        end

        # @return [Named]
        def named
          return Named.new(paths: swept.freeze, opaque: true) unless readable?

          compound_redirects && @result.stages.each_index.all? { |index| step(index) }
          @paths.concat(swept) if opaque_somewhere?
          Named.new(paths: @paths.uniq.freeze, opaque: opaque_somewhere?, plain_opaque: @opaque,
                    wrapped: @wrapped.freeze)
        end

        # What lain cannot follow may read any file the command spells out, so every literal word, every redirect
        # target and every word a `for` loop lists counts as a read. A `cd` it could not bind may have moved the
        # shell, so the words are placed from where the call began as well as from where the walk stopped.
        def swept = [@start, @dir].uniq.flat_map { Walk.new(@result, cwd: _1, home: @home).spelled }.uniq

        # @return [Array<Path>] every word and redirect target the call spells out, read as it would be from here,
        #   each a guess when it is program text or the parse is broken, since the words are then no file's
        def spelled
          found = Spelled.words(@result, method(:opaque_scripts)).map do |raw, lit, guess|
            path(raw, lit, written: false, guess:, fold: true)
          end
          [*found, *@result.redirects.map { redirect_path(_1) }].grep(Path) +
            Spelled.reads(@result.source, cwd: @dir, home: @home)
        end

        # @return [Array<Array(Array<String>, String)>, nil]
        def stages
          return unless readable?

          placed = directories
          argvs = @result.stages.each_with_index.map { |stage, index| argv_of(stage, placed[index]) }
          argvs.zip(placed) if argvs.all? { |argv| argv&.any? && argv.none?(&:nil?) }
        end

        # @return [Array<String, nil>]
        def directories
          stages = @result.stages.size
          return Array.new(stages) unless readable?

          @placing = true
          @result.stages.each_index.all? { |index| step(index) }
          @directories + Array.new(stages - @directories.size)
        end

        private

        def readable?
          @result.covered? && (@result.kinds - READABLE_KINDS).empty? && @compounds.readable? &&
            @result.stages.all? { Descriptors.placed(@result, _1) } && literal_heredocs? &&
            @result.assignments.all? { prefixes_a_stage?(_1) }
        end

        def literal_heredocs? = @result.heredocs.all? { LiteralHeredoc.literal?(_1) }

        def compound_redirects
          unowned = @compounds.unowned_at_start { |stage| UnreadMoves.changes_directory?(words_of(stage).texts) }
          return halt unless unowned

          found = unowned.filter_map { redirect_path(_1) }
          @opaque ||= found.include?(:opaque)
          @paths.concat(found.grep(Path))
          true
        end

        # One standing alone sets the variable for every stage after it.
        def prefixes_a_stage?(range) = @result.stages.any? { _1.byte_range.cover?(range.begin) }

        def assigned(stage) = stage.argv.take(@result.assignments.count { stage.byte_range.cover?(_1.begin) })

        # @return [Boolean, nil] nil once the rest of the command is opaque
        def step(index)
          stage = @result.stages[index]
          @dir, @moved = @compounds.enter(stage.byte_range.begin, [@dir, @moved])
          return halt if @moved && !AFTER_A_CD.include?(join_before(index))

          words = words_of(stage)
          @directories << @dir
          return halt if halts?(stage, words)

          @globs_changed ||= SetOptions.kind(words.inside) == :globs
          return change_directory(index, stage, words) if DIRECTORY_CHANGERS.include?(words.texts.first)

          name(stage, words)
          true
        end

        def changes_the_shell?(stage, words)
          assigned = assigned(stage)
          !assigned.all?(HARMLESS_ASSIGNMENT) || (assigned.any? && in_the_shell?(words.inside.first))
        end

        # Placing a stage asks only where it runs, which a `set` or `shopt` leaves alone, so only an option this does
        # not know stops it there; the naming walk also stops at one that changes how a glob expands.
        def halts?(stage, words)
          return true if changes_the_shell?(stage, words) || words.cd_behind_a_wrapper?

          kind = SetOptions.kind(words.inside)
          return true if kind == :unknown || (kind == :globs && !@placing)

          @placing && UnreadMoves.unreadable?(words.inside)
        end

        def in_the_shell?(program)
          (Verdict.builtin?(program) || IN_THE_SHELL.include?(program)) && !DIRECTORY_CHANGERS.include?(program)
        end

        def argv_of(stage, directory)
          literals = words_of(stage).literals
          return if assigned(stage).any? { _1.match?(ASSIGNED_TILDE) }

          assignments = assigned(stage).map { Word.read(_1) }
          return if [*literals, *assignments].any? { _1.nil? || _1.filled }

          argv = literals.flat_map { |literal| literal.glob? ? expanded(literal, directory) : [bash_text(literal)] }
          wrapped(assignments.map(&:text), argv)
        end

        # A stage's own assignments reach its program as `env` would lend them,
        # and a cd's stay with the shell, which runs it; nil for any other builtin.
        def wrapped(assignments, argv)
          return argv if assignments.empty? || argv.empty? || DIRECTORY_CHANGERS.include?(argv.first)

          [ENV, *assignments, *argv] unless in_the_shell?(argv.first)
        end

        def expanded(literal, directory)
          return [nil] if directory.nil? || @globs_changed || literal.tilde || literal.pattern.include?(RECURSIVE)

          matches = Dir.glob(literal.pattern, base: directory).sort
          matches.empty? ? [literal.text] : matches
        end

        def bash_text(literal)
          return literal.text unless literal.tilde

          @home && literal.text.match?(HOMED) ? @home + literal.text.delete_prefix("~") : nil
        end

        def words_of(stage)
          placed = Descriptors.placed(@result, stage)
          raws = [*placed.argv.drop(assigned(stage).size), *placed.redirects.flat_map(&:extra_words)]
          Words.new(raws:, literals: raws.map { Word.read(_1) })
        end

        def halt
          @opaque = true
          nil
        end

        # A `cd` binds what follows only when its directory is literal and `&&`
        # joins it on both sides: after `;`, `||` or `&` the next stage may run
        # where the cd failed to leave, a cd after `||` may never run, and a cd
        # in a pipeline runs in a subshell. In a loop, each pass starts where the
        # last one left.
        def change_directory(index, stage, words)
          target = cd_target(words)
          return halt unless target && joined_by_and?(index) && !@compounds.looped?(stage.byte_range.begin)

          @paths << Path.new(word: -words.raws.last, resolved: target, written: false, directory: true, pattern: nil)
          @dir = target
          @moved = true
          true
        end

        def joined_by_and?(index)
          (index.zero? || join_before(index) == AND) &&
            (index == @result.stages.size - 1 || join_before(index + 1) == AND)
        end

        def cd_target(words)
          return unless words.texts in ["cd", _]

          literal = words.literals.last
          resolve(literal) if literal && !literal.text.start_with?("-") && !literal.glob?
        end

        def opaque_somewhere? = @opaque || @wrapped.any?(&:opaque)

        def reading(stage, words, untrusted:, wrapped: false, scripts: [])
          runs = Runs.new(words.texts, untrusted:, wrapped:,
                                       unread: words.literals.any? { _1.nil? || _1.filled || _1.glob? })
          opaque = Opacity.new(dir: @dir, home: @home).stage?(runs, words)
          opaque ? [:opaque, *opaque_reads(stage, words, runs)] : stage_paths(stage, words, runs.skipping(scripts))
        end

        # What an opaque stage's own words name outright, placed as a plain program's would be, on top of the
        # sweep of the whole call.
        def opaque_reads(stage, words, runs)
          [*word_paths(words, runs).grep(Path).map { _1.with(written: false) }, *redirect_paths(stage)]
        end

        def stage_paths(stage, words, runs)
          [*possibly(runs, [*program_path(words)]), *program_paths(words, runs),
           *possibly(runs, redirect_paths(stage))]
        end

        def possibly(runs, named) = runs.writes_anything? ? named.flat_map { possibly_written(_1) } : named

        # What an untrusted name runs is not known, so anything it names may be what it writes.
        def possibly_written(found) = found.is_a?(Path) ? [found.with(written: true), found] : found

        def program_paths(words, runs)
          index = runs.git_directory
          return within_directory(words, runs) if index.nil?

          entered = word_paths(words, runs, only: index).map { _1.is_a?(Path) ? _1.with(directory: true) : _1 }
          return [:opaque] unless entered.one? && entered.first.is_a?(Path) && entered.first.pattern.nil?

          [*entered, *in_directory(entered.first.resolved) { within_directory(words, runs, except: index) }]
        end

        def within_directory(words, runs, except: nil)
          runs.marked_with_git_effect([*word_paths(words, runs, except:), *implied_paths(runs)])
        end

        # Every later `..` is unsafe there, as after a `cd`.
        def in_directory(directory)
          before = [@dir, @moved]
          @dir = directory
          @moved = true
          yield
        ensure
          @dir, @moved = before
        end

        def implied_paths(runs)
          [*runs.rev_paths.map { rev_path(_1.delete_prefix("./")) }, *(dotgit if runs.writes_store?),
           *(tree(git: true) if runs.reads_tree?),
           *(tree if runs.reads_cwd?), *(tree(written: true, git: runs.git?) if runs.writes_here?)]
        end

        # A path inside a revision is relative to the tree's root, which may sit
        # above the cwd, so it may match anywhere below it.
        def rev_path(inside)
          return :opaque if inside.start_with?("/") || inside.split("/").include?("..")

          Path.new(word: -inside, resolved: File.expand_path(File.join(@dir, inside)).freeze, written: false,
                   directory: false, pattern: File.join(@dir, "**", inside).freeze)
        end

        def tree(written: false, git: false)
          Path.new(word: "", resolved: @dir, written:, directory: false, pattern: File.join(@dir, "**").freeze, git:)
        end

        def dotgit
          Path.new(word: "", resolved: File.join(@dir, ".git").freeze, written: true, directory: false, pattern: nil,
                   git: true)
        end

        def redirect_paths(stage) = stage.redirects.map { redirect_path(_1) }

        def program_path(words)
          literal = words.literals.first
          return :opaque if literal.nil? || literal.filled

          path(words.raws.first, literal, written: false) if literal.text.include?("/")
        end

        def word_paths(words, runs, only: nil, except: nil)
          chosen = words.raws.drop(1).each_index.select { (only.nil? || _1 == only) && _1 != except }
          chosen.flat_map { runs.script?(_1) ? [] : word_path(words.raws[_1 + 1], words.literals[_1 + 1], runs, _1) }
        end

        def word_path(raw, literal, runs, index)
          return [:opaque] if literal.nil?

          found = argument_paths(raw, literal, runs.option?(index), runs.file_letters)
          trees = runs.roots.include?(index) ? found.grep(Path).map { whole_tree(_1) } : []
          found = [*trees, *possibly(runs, found)]
          found = found.map { _1.is_a?(Path) ? _1.with(needle: true) : _1 } if runs.needle?(index)
          offset = runs.writes_at(index)
          offset ? as_written(found, raw, literal, offset) : found
        end

        def whole_tree(found) = found.pattern ? found : found.with(pattern: File.join(found.resolved, "**").freeze)

        def as_written(found, raw, literal, offset)
          return found.map { _1.is_a?(Path) ? _1.with(written: true) : _1 } if offset.zero?

          target = path(raw, literal.drop(offset), written: true)
          found.reject { target.is_a?(Path) && _1.is_a?(Path) && _1.resolved == target.resolved } + [target].compact
        end

        def argument_paths(raw, literal, option, file_letters = "")
          return option_paths(raw, literal, file_letters) if option

          operand_paths(raw, literal)
        end

        # No program's value letters are known, so an attached value could start after any letter:
        # `-xzf/x` might be `zf/x`, `f/x` or `/x`.
        def option_paths(raw, literal, file_letters)
          text = literal.text
          return [] if text == "--"

          unless text.start_with?("--")
            cuts = 2..text[SHORT_LETTERS].to_s.size
            return cuts.flat_map { cut_paths(raw, literal.drop(_1), guess: !file_letters.include?(text[_1 - 1])) }
          end

          match = LONG_VALUE.match(text)
          return [] if match.nil?

          value_paths(raw, literal, match.end(0))
        end

        # `cat a=b` opens `a=b`, and `dd if=x` opens only `x`; nothing here knows which program it is, so
        # a name=value operand names the whole word and its value.
        # The files a word holds come first, so a park that names one names a file and not `if=` plus its value.
        def operand_paths(raw, literal) = [*reads_inside(raw, literal), path(raw, literal, written: false)].compact

        # What a word holds that is read as well as the word: the file after `=`, or one after a leading `@`.
        def reads_inside(raw, literal)
          match = UnreadMoves::ASSIGNMENT.match(literal.text)
          return [at_file(raw, literal)].compact if match.nil?

          value_paths(raw, literal, match.end(0))
        end

        def cut_paths(raw, value, guess:)
          [*reads_inside(raw, value), path(raw, value, written: false, guess:)].compact
        end

        # curl reads the file an `@` names, wherever the option that carries it is spelled.
        def at_file(raw, literal)
          path(raw, literal.drop(1), written: false) if literal.text.start_with?("@")
        end

        # Bash expands a `~` after the `=` of an argument shaped like an
        # assignment, and after a `:` in one; `/bin/sh` in posix mode expands
        # neither. Which applies depends on the shell and the argument's shape,
        # so a leading `~` is named both ways, and one after a `:` is opaque.
        def value_paths(raw, literal, offset)
          value = literal.drop(offset)
          tilde = value.text.start_with?("~")
          return [:opaque] if value.text.include?(":~") || value.glob_at&.negative?

          [path(raw, value, written: false), (path(raw, value.with(tilde: true), written: false) if tilde),
           at_file(raw, value)].compact
        end

        def redirect_path(redirect)
          return if DUPLICATIONS.include?(redirect.operator) && DESCRIPTOR.match?(redirect.target)

          literal = Word.read(redirect.target)
          return :opaque if literal.nil?

          found = path(redirect.target, literal, written: redirect.operator.include?(">"))
          found unless found.is_a?(Path) && found.resolved == File::NULL
        end

        # `fold` names a relative word that climbs out of a directory by folding the `..`, which a link in between
        # may make wrong, for the sweep that would rather name too many files than miss one. An absolute one stays
        # unnamed: the park for it is a human's, and the output mask resolves the file once it is read.
        def path(raw, literal, written:, guess: false, fold: false)
          return if literal.text.empty? || literal.text == LONE_DASH

          resolved = resolve(literal) || (literal.folded_in(@dir) if fold)
          return :opaque if resolved.nil?

          Path.new(word: -raw, resolved:, written:, directory: false, pattern: pattern(literal, resolved), guess:)
        end

        def pattern(literal, resolved)
          return unless literal.glob?

          fixed = literal.text[0...literal.glob_at][%r{\A.*/}].to_s
          File.join(resolved, literal.pattern.split("/", -1).drop(fixed.count("/")).join("/")).freeze
        end

        # A quoted `~` is a file name, so a relative path is joined rather than
        # handed to `File.expand_path`, which would expand it.
        def resolve(literal)
          return unless lexical?(literal.text)

          text = literal.glob? ? literal.text[0...literal.glob_at][%r{\A.*/}].to_s : literal.text
          return home_path(text) if literal.tilde

          File.expand_path(text.start_with?("/") ? text : File.join(@dir, text)).freeze
        end

        # `File.expand_path` folds `a/..` without asking where `a` leads, and a
        # symlink decides that. A leading `..` is safe only in the directory the
        # call was given, not in one a `cd` entered.
        def lexical?(text)
          segments = text.split("/")
          segments.each_index.none? do |index|
            segments[index] == ".." && (@moved || segments.take(index).any? { !NOT_A_NAME.include?(_1) })
          end
        end

        def home_path(text)
          return unless @home && (text == "~" || text.start_with?("~/"))

          File.expand_path(File.join(@home, text.delete_prefix("~"))).freeze
        end

        # The operator joining a stage to the one before it, or nil when there is
        # none -- a newline, which the grammar reports as no separator at all.
        # Anything else between two stages is uncovered, and opaque already.
        def join_before(index)
          from = stage_end(@result.stages[index - 1])
          to = @result.stages[index].byte_range.begin
          between = @result.separators.select { from <= _1.byte_range.begin && _1.byte_range.end <= to }
          between.first.text if between.size == 1
        end

        def stage_end(stage) = [stage.byte_range.end, *stage.redirects.map { _1.byte_range.end }].max
      end

      private_constant :Argv, :Runs, :Walk, :Handed, :Words, :Wrapping
    end
  end
end
