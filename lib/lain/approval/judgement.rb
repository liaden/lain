# frozen_string_literal: true

module Lain
  module Approval
    # Whether the judge may weigh a call, decided once, before a request is
    # paid for: {Weighable} with the facts it is told, or {Unweighable} with
    # the one reason it is not asked.
    #
    # A call that runs under the workspace profile has two things guarding its
    # output that a walk cannot see: the sandbox hides each secret the
    # session's mask list masks, and the values a sensitive file held in the
    # project's history are masked in what the command prints. So under it a
    # secret the list masks does not stop a walk, and a git read of the
    # project's own reachable history is not walked at all; the judge is told
    # both. Anything else is walked: a secret the list does not name, a path
    # the call names outright, and a git read of another repository or of an
    # object the project's refs may not reach.
    module Judgement
      REASONS = %i[opaque barred below_top git_store git_change rewrite discards rebase filter_branch ref_moved
                   force_push stash_dropped clean protected_target too_many written untellable
                   unreadable unknown_option crowded].freeze

      # @!attribute [r] facts
      #   @return [Judge::Facts] what the judge is told, the sandbox's masks included
      # @!attribute [r] scripted
      #   @return [Boolean] whether it is weighed from a short quoted heredoc script, whose body the judge reads
      Weighable = Data.define(:facts, :scripted)

      Unweighable = Data.define(:reason, :details)

      # Reopened so the enumeration is read where the class body runs.
      #
      # @!attribute [r] reason
      #   @return [Symbol] one of {REASONS}
      # @!attribute [r] details
      #   @return [Array<String>] the path a protected target names, the revision a rewrite moves to, the
      #     paths a discard names, each reason a bar gives, or what a call runs that the run wrote; else none
      class Unweighable
        def initialize(reason:, details: [])
          raise ArgumentError, "#{reason.inspect} is not one of #{REASONS.inspect}" unless REASONS.include?(reason)

          super(reason:, details: Ractor.make_shareable(details.map { -_1.to_s }))
        end

        # Only {Unvouched} finds a call the run wrote, and only where nobody is attached, so there is nobody to
        # hand it down to: it is refused here, in words the model can act on, as a leased run refuses it.
        #
        # @param rung [String] the rung that refuses it
        # @return [Escalation::Ruling, nil] a final refusal of a call no human can vouch for; nil for any other
        def refusal(rung: Judged::NAME)
          because = Unvouched::REFUSED[reason]
          because && Escalation::Ruling.deny(rung:, because: format(because, detail: details.join(", ")), final: true)
        end
      end

      # What a session someone attends hands the judged rung: every call the judge would weigh, it may.
      module Vouched
        # @param judgement [Weighable, Unweighable]
        # @param _effect [Effect::ToolCall]
        # @param _context [Object, nil]
        # @return [Weighable, Unweighable] `judgement`
        def self.held(judgement, _effect, _context) = judgement
      end

      # What a session nobody attends hands the judged rung: a call the judge would weigh that runs code the run
      # wrote is handed down unasked. Asked only once a call would be weighed, so one already handed down keeps the
      # record it was handed down with.
      class Unvouched
        REFUSED = {
          written: "no human is attached: %<detail>s was written during this run; an unattended run cannot " \
                   "execute code it wrote",
          untellable: "no human is attached, and this command hands an interpreter a directory, which picks its " \
                      "own entry point there, so what it would run cannot be told; run the file itself by its path",
          unreadable: "no human is attached, and what this command would run cannot be read (a variable, " \
                      "$(...), eval, a loop, a glob, cd then ;, xargs, sh -c, an interpreter's -c, -m or " \
                      "stdin, or a setting before the command), so whether it runs code this run wrote cannot be " \
                      "told; send the steps as separate calls, naming each file by its path",
          unknown_option: "no human is attached, and this command gives a launcher, wrapper or interpreter an " \
                          "option or setting lain does not read, so lain cannot tell what it makes it run; drop " \
                          "that option or setting, or run the file itself by its path",
          crowded: "no human is attached: the tests %<detail>s would collect are too many to check; name the " \
                   "test files or directories to run"
        }.freeze

        # A judge's yes would vouch for what nobody read, so a call whose stages cannot be read is held with
        # the loops; a short quoted heredoc script is the one exception, since the judge is shown its body whole.
        #
        # @param runs [CLI::ToolGuard::WrittenRuns::Runs] what the call would execute that the run wrote
        # @param unreadable [Boolean] whether a call whose stages cannot be read is held
        # @return [Unweighable, nil] why the call is held; nil when nothing it runs was written
        def self.of(runs, unreadable: false)
          return Unweighable.new(reason: :unknown_option) if runs.unknown_option?
          return Unweighable.new(reason: :crowded, details: runs.crowded) if runs.crowded.any?
          return Unweighable.new(reason: :unreadable) if unreadable && !runs.known?
          return Unweighable.new(reason: :untellable) if runs.untellable?

          Unweighable.new(reason: :written, details: runs.paths) if runs.paths.any?
        end

        # @param written [#call] `(effect, context) -> CLI::ToolGuard::WrittenRuns::Runs`, what the call would
        #   execute that the run wrote
        def initialize(written)
          @written = written
          freeze
        end

        # @param judgement [Weighable, Unweighable]
        # @param effect [Effect::ToolCall]
        # @param context [Object, nil]
        # @return [Weighable, Unweighable]
        def held(judgement, effect, context)
          return judgement unless judgement.is_a?(Weighable)

          self.class.of(@written.call(effect, context), unreadable: !judgement.scripted) || judgement
        end
      end

      # With nobody attached, a wrapper that runs its command in place (`timeout`, `env`, `nice`, `time`, `nohup`,
      # `stdbuf`, `setsid`, `ionice`, `command`, `builtin`, `exec`) is read through, so the command it runs is what
      # is named and judged, as a headless `timeout 600 cargo test` needs. Only literal wrapper words whose every
      # option is read are dropped, never a redirect, and an `env`'s assignments stay with the command as the
      # shell's own.
      module ReadThrough
        Named = ::Lain::Shell::Named
        Command = ::Lain::Middleware::ParsedCommand
        PEEL = ::Lain::Shell::Executable::Resolver::Peel

        module_function

        # @param effect [Effect::ToolCall]
        # @param context [Object, nil] as the gate threads it through
        # @param home [String, nil] what a `~` in a command names
        # @return [Object] the context, its named command the one each wrapper runs; itself when no wrapper is read
        def of(effect, context, home:)
          command = effect.name == "bash" ? Named.field_of(effect.input, Named::COMMAND) : nil
          return context unless command.is_a?(String) && Command.named_in(effect, context, home:).opaque?

          carried = Command.carried(command, context)
          inner = unwrapped(carried || ::Lain::Shell::Parse.new.call(command))
          return context if inner.nil?

          named = Named.for_call(effect.with(input: input_with(effect.input, inner)), context, home:)
          Command::Parsed.new(context, carried, named, -> { Disclosure.in(context) })
        end

        # @param parsed [Shell::Parse::Result]
        # @return [String, nil] the command with each wrapper's own words cut; nil when one is not literal
        def unwrapped(parsed)
          cuts = parsed.stages.map { wrapper_spans(parsed, _1) }
          return if cuts.include?(nil)

          cuts.flatten(1).sort_by(&:begin).reverse
              .inject(parsed.source.b) { |text, cut| text.tap { |cutting| cutting[cut] = "" } }
              .force_encoding(parsed.source.encoding)
        end

        # @return [Array<Range>, nil] the byte span of each word a wrapper takes; nil when one is not literal
        def wrapper_spans(parsed, stage)
          assigned = parsed.assignments.count { stage.byte_range.cover?(_1.begin) }
          texts = stage.argv.map { Named::Word.literal_text(_1) }
          taken = taken(texts.drop(assigned))
          return [] if taken.zero?

          spans = word_spans(parsed.source, stage).drop(assigned).first(taken)
          spans if (texts.drop(assigned).first(taken) + spans).none?(&:nil?) && plain_settings?(stage,
                                                                                                assigned + taken, texts)
        end

        # An `env` leaves its assignments to the command, and only a bare `NAME=` word is one: a quoted word that
        # reads as `NAME=value` becomes the command's name once the `env` is cut, where bash would run it as a setting.
        def plain_settings?(stage, from, texts)
          return true unless texts.first(from).any? { File.basename(_1.to_s) == PEEL::ENV_WRAPPER }

          settings = stage.argv.drop(from).take_while { _1.include?("=") || Named::Word.literal_text(_1).to_s.include?("=") }
          settings.all? { _1.match?(Named::UnreadMoves::ASSIGNMENT) }
        end

        # @return [Integer] how many leading words are wrappers' own, each read through in turn
        def taken(texts, from = 0)
          own = PEEL.own_words(texts.drop(from).map { _1 || "" })
          own ? taken(texts, from + own) : from
        end

        def word_spans(source, stage)
          from = stage.byte_range.begin
          stage.argv.map do |word|
            at = from && source.byteindex(word, from)
            from = at && (at + word.bytesize)
            at && (at...from)
          end
        end

        def input_with(input, command)
          input.key?(:command) ? input.merge(command:) : input.merge("command" => command)
        end
      end

      # The workspace profile's sandbox around a call, read off the session's
      # mask list: what it hides is what the list masks when asked, as the
      # sandbox asks it. A project git cannot list is walked instead; one the
      # walk cannot read either hides only what an earlier ask masked.
      class Masking
        # @param list [#masks] the session's {Confine::MaskList}
        def initialize(list)
          @list = list
          freeze
        end

        # @return [Boolean] true: the call runs under the profile's masks
        def on? = true

        # The masks as 1 listing left them.
        class Listing
          # @param paths [Set<String>] absolute; each path masked
          def initialize(paths)
            @paths = paths
            freeze
          end

          # @param landed [String] absolute, where a file lands
          # @return [Boolean] whether the path is masked or lies under a masked one
          def covers?(landed)
            up = Enumerator.produce(landed) { File.dirname(_1) }.take_while { _1 != File.dirname(_1) }
            [*up, File::SEPARATOR].any? { @paths.include?(_1) }
          end
        end

        # @return [Listing] what the list masks as of now, to be asked of any number of paths
        def listing = Listing.new(@list.masks.to_set(&:path))
      end

      # A call no workspace sandbox wraps.
      module Unmasked
        # @return [Boolean] false
        def self.on? = false

        # @return [Unmasked] itself
        def self.listing = self

        # @return [Boolean] false
        def self.covers?(_landed) = false
      end

      # @param effect [Effect::ToolCall]
      # @param bounds [Sensitivity::Policy::Confined] the requester's, as {Sensitivity::Policy.confined_at} answers
      # @param named [Shell::Named] every path the command names
      # @param facts [#call] `-> Judge::Facts`, asked only for a call whose paths were named and walked
      # @param masks [Masking, Unmasked, Sandbox::Hidden] the sandbox a call the judge approves runs under
      # @param verdict [#call] `path -> Sensitivity::Verdict`, as the gate judges the path
      # @param barred [Boolean] whether the session barred the command from automatic approval
      # @param env [Hash{String=>String}] the environment the call runs with
      # @param script [#call, nil] `Judge::Facts::Script -> Judge::Facts`, asked instead of `facts` for a short
      #   quoted interpreter heredoc under the workspace masks, with the script read; nil where no route reads one
      # @return [Weighable, Unweighable]
      def self.of(effect, bounds:, named:, facts:, masks:, verdict:, barred: false, env: {}, script: nil)
        return Unweighable.new(reason: :barred) if barred

        Weighing.new(bounds:, masks:, verdict:, env:).call(effect, named, facts, script)
      end

      # Whether a git command prints only history the output mask was read
      # from: the project's own objects as `rev-list --all --reflog` reaches
      # them ({Sensitivity::HistoryLiterals}). Never the working tree or the
      # index, whose files below the mask's depth no mask covers. An allowlist
      # of forms, failing closed: a word that could name an object, a ref
      # outside `refs/`, a read past the object database, an environment that
      # could point git elsewhere, or any form it cannot classify keeps the walk.
      class OwnHistory
        STASH_READS = %w[show list].freeze
        # Only the listing forms: every other branch, tag or reflog form writes a ref, or runs an editor.
        LISTS = { "branch" => %w[-a --all -r --remotes -l --list -v -vv --verbose --show-current --color --no-color
                                 --column --no-column --sort --format --abbrev --no-abbrev],
                  "tag" => %w[-l --list -n --sort --format --color --no-color --column --no-column] }.freeze
        REFLOG_READS = [nil, "show"].freeze
        VERBOSE = /\A(-[^-]*v|--verbose\z)/
        RANGE = ".."
        PATHS = "--"
        VALUED = %w[-C -c].freeze
        # The git variables that cannot change which repository, objects or working tree git reads, or what
        # it prints; any other, an unknown one included, could point a read past the history the mask holds.
        HARMLESS_ENV = %w[GIT_EDITOR GIT_SEQUENCE_EDITOR GIT_PAGER GIT_TERMINAL_PROMPT GIT_ASKPASS
                          GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_AUTHOR_DATE
                          GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL GIT_COMMITTER_DATE
                          GIT_OPTIONAL_LOCKS GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM].freeze
        # A bare hex run of 4 or more is what git takes as an abbreviated object id.
        OBJECT = /(?<![[:alnum:]])\h{4,}(?![[:alnum:]])|\w_HEAD\b/
        SHA = /\A\h{4,64}\z/
        # A word bash hands git as written: no expansion, glob, brace or substitution could make it an option.
        PLAIN = %r{\A[[:alnum:]_./@^~=,:+-]+\z}
        COMMIT = "commit"
        DOTGIT = ".git"
        PAST_REFS = /\A(--(no-index|stdin|untracked|no-exclude-standard|git-dir|work-tree|
                           indexed-objects|alternate-refs)\b|GIT_)/x
        WORDS = /[;&|()<>]+|[^\s;&|()<>]+/
        BETWEEN = /\A[;&|()<>]+\z/
        # A diff driver runs a program over each blob a history read prints, and that program can print any
        # file at all; with none configured, an attribute naming one runs nothing.
        DRIVERS = '^diff\..*\.(textconv|command)$|^diff\.external$'
        CONFIG_ENV = %w[GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM HOME XDG_CONFIG_HOME].freeze
        NO_MATCH = 1
        GIT_TIMEOUT = 10

        # @param command [Object] as the model sent it; anything but a String covers nothing
        # @param root [String, nil] absolute; the project's
        # @param files [FileFacts::Live, FileFacts::Recorded]
        # @param env [Hash{String=>String}] the environment the call runs with
        def initialize(command, root:, files:, env:)
          @words = command.is_a?(String) ? command.scan(WORDS).map { _1.delete(%q('")) } : nil
          @root = root
          @files = files
          @env = env
          @pointed = env.keys.any? { GitEnv.git_variable?(_1) && !HARMLESS_ENV.include?(_1) }
        end

        # @param path [Shell::Named::Path] a git read's whole tree
        # @return [Boolean]
        def covers?(path)
          !@words.nil? && !@root.nil? && !@pointed && reached_only? && own?(path.resolved) && driverless?
        end

        # @return [Boolean] whether the command runs git at all
        def runs_git? = !@words.nil? && @words.any? { git?(_1) }

        private

        def reached_only?
          @reached_only = history_words? if @reached_only.nil?
          @reached_only
        end

        def history_words?
          @words.none? { _1.match?(PAST_REFS) } && invocations.all? { history_only?(*_1) } && objects_reached?
        end

        # An object id leaves the history the mask was read from unless it is the whole of a word a stat-only
        # diff or show names, and a commit the refs or reflog reach, as `HistoryLiterals` walks them.
        def objects_reached?
          object_indices = @words.each_index.select { object?(@words[_1]) }
          object_indices.empty? ||
            ((object_indices - stat_sha_indices).empty? && reachable_commits?(@words.values_at(*object_indices)))
        end

        # A path is not an object name, but an object name can lead a `<rev>:<path>`.
        def object?(word) = word.split(File::SEPARATOR, 2).first.to_s.match?(OBJECT)

        def stat_sha_indices
          invocations.select { stats_only?(*_1) }.flat_map { _1[1] }.select { @words[_1].match?(SHA) }
        end

        def stats_only?(command, at, global)
          args = @words.values_at(*at, *global)
          args.all? { _1.match?(PLAIN) } &&
            Shell::Named.git_stats_only?(command, options: @words.values_at(*at).select { _1.start_with?("-") },
                                                  global: @words.values_at(*global))
        end

        # Asked with each name's full id, of the commits no ref or reflog reaches; none means all are reached.
        def reachable_commits?(names)
          ids = commit_objects(names)
          !ids.nil? && git_out("rev-list", *ids, "--not", "--all", "--reflog") == ""
        end

        # rev-list peels a tag to the commit it points at, so each object's own type is read first.
        #
        # @return [Array<String>, nil] each name's full id, or nil unless every one names a commit
        def commit_objects(names)
          found = git_out("cat-file", "--batch-check", input: "#{names.join("\n")}\n")&.lines&.map(&:split)
          found.map(&:first) if found&.size == names.size && found.all? { _1[1] == COMMIT }
        end

        def invocations = @words.each_index.select { git?(@words[_1]) }.map { invoked(_1 + 1) }

        def git?(word) = word == "git" || word.end_with?("/git")

        # @return [Array(String, Array<Integer>, Array<Integer>)] the subcommand, where each word after it up to
        #   the next command is, and where each option before it is
        def invoked(from)
          own = (from...@words.size).take_while { !@words[_1].match?(BETWEEN) }
          at = own.index { |index| !@words[index].start_with?("-") && !valued?(index, from) }
          at ? [@words[own[at]], own.drop(at + 1), own.first(at).select { @words[_1].start_with?("-") }] : [nil, [], []]
        end

        def valued?(index, from) = index > from && VALUED.include?(@words[index - 1])

        # A stat-only diff prints names and counts, and a stat-only show adds the commit's message and notes;
        # neither prints a file's contents.
        def history_only?(command, at, global)
          stats_only?(command, at, global) || reads_history?(command, @words.values_at(*at))
        end

        def reads_history?(command, args)
          case command
          when ->(subcommand) { Shell::GitReads.facet?(subcommand, :history_only) } then true
          when *LISTS.keys then args.all? { LISTS.fetch(command).include?(_1.split("=", 2).first) }
          when "reflog" then REFLOG_READS.include?(args.find { !_1.start_with?("-") })
          when "status" then args.none? { _1.match?(VERBOSE) }
          when "stash" then STASH_READS.include?(args.find { !_1.start_with?("-") })
          when "diff" then ranges_only?(args)
          else false
          end
        end

        # A diff with no range compares a commit with the working tree or the index.
        def ranges_only?(args)
          revisions = args.take_while { _1 != PATHS }.reject { _1.start_with?("-") }
          revisions.any? && revisions.all? { _1.include?(RANGE) }
        end

        def driverless?
          @driverless = no_driver_configured? if @driverless.nil?
          @driverless
        end

        # Asked of git itself, under the config the call would read; an answer other than "none" keeps the walk.
        # `git config` answers outside a repository too, so a `.git` git cannot open is refused first.
        def no_driver_configured?
          !git_out("rev-parse", "--absolute-git-dir").nil? &&
            git("config", "--get-regexp", DRIVERS).exitstatus.eql?(NO_MATCH)
        rescue Shell::Out::Timeout, SystemCallError
          false
        end

        def git_out(*, input: nil)
          shell = git(*, input:)
          shell.stdout if shell.exitstatus.eql?(0)
        rescue Shell::Out::Timeout, SystemCallError
          nil
        end

        # `Isolation::WalkedCheckout` pins each ask to the nearest `.git`, so a `.git` git would skip fails the
        # ask instead of letting git answer from a repository farther up.
        def git(*, input: nil)
          Isolation::WalkedCheckout.of(@root).run(*, env: config_env, timeout: GIT_TIMEOUT, input:)
        end

        # This process's own git variables are dropped, so the answer is the call's.
        def config_env
          GitEnv.ambient.merge(CONFIG_ENV.to_h { [_1, @env[_1]] }, GitEnv::NO_LAZY_FETCH)
        end

        def own?(directory)
          own = store_of(directory)
          own && own == (@project ||= store_of(@root))
        end

        # The object database the nearest `.git` above a directory reads, a linked worktree's its common one.
        def store_of(directory)
          marker = top_of(directory)&.then { File.join(_1, DOTGIT) }
          return unless marker

          @files.file?(marker) ? pointed(marker) : File.realpath(marker)
        rescue SystemCallError
          nil
        end

        # @return [String, nil] the nearest directory at or above this one holding a `.git`
        def top_of(directory)
          marker = File.join(directory, DOTGIT)
          return directory if @files.file?(marker) || @files.directory?(marker)

          parent = File.dirname(directory)
          top_of(parent) unless parent == directory
        end

        def pointed(marker)
          gitdir = Isolation::GitPointer.target(marker)
          return unless gitdir

          common = File.join(gitdir, "commondir")
          File.realpath(File.file?(common) ? File.expand_path(File.read(common).strip, gitdir) : gitdir)
        end
      end

      # One call's weighing, holding what every step reads.
      class Weighing
        WHOLE_TREE = "**"
        GIT_DIR = ".git"

        def initialize(bounds:, masks:, verdict:, env:)
          @env = env
          @bounds = bounds
          @files = bounds.file_facts
          @masks = masks
          @listing = nil
          @verdicts = Hash.new { |known, path| known[path] = verdict.call(path) }
        end

        # A short quoted script stays opaque to the gate and the disclosure, since its body reads files no
        # word names; only the judge is shown it, and only under the masks.
        def call(effect, named, facts, script = nil)
          read = script && script_in(effect)
          return walked(effect, named, -> { script.call(read) }, scripted: true) if read
          return Unweighable.new(reason: :opaque) if named.opaque?
          return discarded(named.paths.filter_map(&:discard).first) if named.paths.any?(&:discard)
          return Unweighable.new(reason: :git_change) if named.paths.any?(&:destructive?)
          return below_top(effect, named) if named.paths.any? { below_top?(_1) }

          walked(effect, named, facts)
        end

        private

        # Decided from the named path, not the command's words, so a quoted, compound or abbreviated form
        # parks for what it does; none of these reasons is one a remembered yes replays.
        def discarded(discard) = Unweighable.new(reason: discard.kind, details: discard.details)

        def walked(effect, named, facts, scripted: false)
          own = OwnHistory.new(command_of(effect), root: @bounds.root, files: @files, env: @env)
          history, walking = named.paths.partition { history_masked?(_1, own) }
          reached = walking.map { Judged::Reach.of(_1, facts: @files) }
          return Unweighable.new(reason: :too_many) if reached.any?(&:nil?)

          walks = walking.zip(reached)
          return stored(effect, named, walks) if reached_store?(walking, reached)

          resolved = facts.call
          barred(resolved) || weighed(effect, walks, resolved, history: history.any?, own:, scripted:)
        end

        # A secret the call also reaches is named first, since a yes to the replayable reason is no yes to that.
        def below_top(effect, named)
          walks = named.paths.filter_map { |path| (reach = Judged::Reach.of(path, facts: @files)) && [path, reach] }
          protected_in(effect, walks) || Unweighable.new(reason: :below_top)
        end

        def stored(effect, named, walks)
          protected_in(effect, walks, hidden: store_files(walks)) || store_reason(named)
        end

        # What the store holds is what the store reason is for, so it is not named as a secret of its own.
        def store_files(walks) = walks.flat_map(&:last).select { _1.split("/").include?(GIT_DIR) }

        # A secret file a command names or a walk reaches parks as itself, ahead of the store it also reaches.
        def protected_in(effect, walks, hidden: [])
          named = [*Sensitivity::Policy.path_in(effect), *walks.reject { |path, _| path.needle }.flat_map(&:last)]
          target = (named - hidden).find { !@verdicts[_1].oracle_approvable? }
          Unweighable.new(reason: :protected_target, details: [target]) if target
        end

        # A read or an ordinary write of the store may be replayed after a human's yes; a command that can
        # discard work or rewrite history is never replayed, whatever it is.
        def store_reason(named) = Unweighable.new(reason: named.paths.any?(&:destructive?) ? :git_change : :git_store)

        def script_in(effect) = (Judge::Facts::Script.of(command_of(effect)) if @masks.on?)

        def barred(facts) = (Unweighable.new(reason: :barred, details: facts.bar) unless facts.bar.empty?)

        def command_of(effect) = effect.input.is_a?(Hash) ? effect.input["command"] || effect.input[:command] : nil

        # The sandbox hides a file on disk, never the index or an object a git command reads, and a
        # rev-path names its file as a walk would, so a command that runs git has nothing hidden.
        def weighed(effect, walks, facts, history:, own:, scripted:)
          found = own.runs_git? ? [] : walks.flat_map { |_, entries| entries.drop(1) }
          hidden = found.select { hidden?(_1) }
          protected = protected_in(effect, walks, hidden:)
          return protected if protected

          Weighable.new(facts: hidden.empty? && !history ? facts : facts.masking(hidden, history:), scripted:)
        end

        def history_masked?(path, own)
          @masks.on? && path.git && !path.written && path.pattern == File.join(path.resolved, WHOLE_TREE) &&
            own.covers?(path)
        end

        # Found by a walk or a glob, never named outright.
        def hidden?(entry)
          verdict = @verdicts[entry]
          !verdict.oracle_approvable? && Sensitivity::Policy.masks?(verdict) && listed?(entry)
        end

        def listed?(entry)
          landed = @files.realpath(entry)
          (@listing ||= @masks.listing).covers?(landed)
        rescue SystemCallError
          false
        end

        # Only what a pattern or recursive reach found counts: naming `.git/HEAD` is a file, not the store.
        # A pointer file, as in a linked worktree, is a store only to a path a git command implies.
        def reached_store?(paths, reached)
          paths.zip(reached).any? do |path, found|
            found.drop(1).any? { store_entry?(path.resolved, _1.delete_prefix(path.resolved), git: path.git) }
          end
        end

        # A checkout-local git write names the `.git` beside its cwd; with none
        # there, its pathspecs and `-A` are relative to a top level it never named.
        def below_top?(path)
          path.checkout_git? && !(@files.directory?(path.resolved) || @files.file?(path.resolved))
        end

        def store_entry?(root, relative, git:)
          segments = relative.split(File::SEPARATOR)
          index = segments.index(".git")
          index && begin
            dotgit = File.join(root, *segments.first(index + 1))
            @files.directory?(dotgit) || (git && @files.file?(dotgit))
          end
        end
      end
      private_constant :Weighing, :OwnHistory
    end
  end
end
