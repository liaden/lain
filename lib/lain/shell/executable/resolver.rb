# frozen_string_literal: true

module Lain
  module Shell
    class Executable
      # Answers which file each stage of a term runs, the way execvp would find
      # it, and classes it by who could have put it there. One per session, so
      # that the bash call, the approval ladder and the judge read one answer.
      #
      # `:system` is decided by writability, never by owner: a file is `:user`
      # when this process could write it or any directory above it, since either
      # lets a user swap what runs without root.
      class Resolver
        # The freshness answer before any journal has been read.
        module NeverFresh
          # @param _path [String]
          # @return [false]
          def self.fresh?(_path) = false

          # @param _path [String]
          # @return [false]
          def self.vetted?(_path) = false

          # @param _deep [Array<String>]
          # @param _shallow [Array<String>]
          # @param _skips [Tree::Skips, nil]
          # @return [Array<String>] none
          def self.written_under(_deep, _shallow = [], _skips = nil) = []
        end

        # @param root [String] the project root; a file under it is `:project`
        # @param fresh [#fresh?] whether a path changed during this lineage
        # @param stat [Stat] the filesystem port
        # @param host_env [#to_h] what a child inherits before the worker's env is laid over it
        def initialize(root:, fresh:, stat: Stat.new, host_env: ENV)
          @fresh = fresh
          @stat = stat
          @host_env = host_env
          @roots = [root, stat.real(root)].uniq.freeze
        end

        # The child inherits the host env with the worker's laid over it, a nil
        # value deleting, so its PATH and its anomalies are read from that. A
        # checkout a lease cut is a copy of the project, so its files are the
        # project's too.
        #
        # @param worker_env [WorkerEnv]
        # @return [Bound]
        def for(worker_env)
          Bound.new(roots: roots_of(worker_env.checkout), fresh: @fresh, stat: @stat,
                    env: @host_env.to_h.merge(worker_env.env).compact, cwd: worker_env.cwd)
        end

        # A {Resolver} bound to one worker's env and cwd.
        class Bound
          # glibc's execvp searches this when PATH is unset.
          DEFAULT_PATH = "/bin:/usr/bin"

          DESCRIPTORS = %w[/proc/ /dev/fd/].freeze

          # A program word, then plain arguments: nothing a shell would expand or split on.
          PLAIN_WORDS = %r{\A[\w./+@%:,-]+(?: [\w./+@%:,=-]+)*\z}

          # A word still holding an expansion was never a literal program name.
          EXPANSION = /[$`]/

          # The kernel reads a script's first line for the program it runs; one word, or env and one word, is
          # all this reads, since a flag such as `env -S` changes what runs in ways the words alone do not show.
          SHEBANG = %r{\A#![ \t]*(/\S+)(?:[ \t]+(\S+))?[ \t]*\n}n
          SHEBANG_BYTES = 256

          # @param roots [Array<String>] the project root, as given and as its realpath
          # @param fresh [#fresh?, #vetted?]
          # @param stat [Stat]
          # @param env [Hash{String=>String}] what the child would inherit
          # @param cwd [String]
          def initialize(roots:, fresh:, stat:, env:, cwd:)
            @roots = roots
            @fresh = fresh
            @stat = stat
            @env = env
            @cwd = cwd
            @run_files = RunFiles.new(cwd:, stat:, roots:, written: fresh, inherited: env)
          end

          # @return [Array<String>] the project root, as given and by realpath, and the worker's checkout
          attr_reader :roots

          # @param term [Term]
          # @return [Array<Executable>] one per stage, wrappers unwrapped to the program they run
          def call(term) = term.stages.map { |stage| unwrap(stage.argv, @env, []) }

          # A file a program reads, classed as a stage's run files are.
          #
          # @param path [String] absolute
          # @return [RunFiles::Entry]
          def run_file(path)
            if path.is_a?(RunFiles::Unreadable)
              return RunFiles::Entry.new(path: path.to_s, klass: :unresolved, fresh: false)
            end

            chain = links([path])
            return RunFiles::Entry.new(path: path.to_s, klass: :unresolved, fresh: false) if descriptor_chain?(chain)

            paths = paths_of(chain, @stat.realpath(path))
            fresh = path.is_a?(RunFiles::GitConfig) ? unvetted_fresh?(paths) : fresh?(paths)
            RunFiles::Entry.new(path: path.to_s, klass: klass(paths), fresh:)
          rescue SystemCallError
            RunFiles::Entry.new(path: path.to_s, klass: :unresolved, fresh: false)
          end

          private

          def unwrap(argv, env, wrappers, files = [])
            found = @run_files.of(argv, env)
            return unresolved(argv.first.to_s, env, wrappers) unless found

            files += [*found, *program_files(argv, env)]
            peel = Peel.of(argv, env)
            return interpreted(argv, env, wrappers, files) unless peel

            inner = [*wrappers, resolve(argv.first, env, [])]
            case peel.outcome
            when :run then unwrap(peel.command, peel.env, inner, files)
            when :hidden_env then hidden(peel, env, inner, files)
            else with_run_files(unresolved(argv.first, env, inner), files)
            end
          end

          # A program a GIT_ variable hands git runs as surely as git does, so its words are read as a stage's words
          # are: a wrapper or an interpreter in them reaches the script. A value a shell would expand, or whose
          # words cannot be read that way, is no program this can place.
          def program_files(argv, env)
            return [] unless File.basename(argv.first.to_s) == "git"

            @run_files.git_programs(env).flat_map { program_paths(_1, env) }
          end

          def program_paths(value, env)
            return [unreadable] unless value.match?(PLAIN_WORDS)

            unwrap(value.split, env, []).programs.flat_map { |program| program_path(program) }
          end

          def program_path(program) = [placed(program), *program.run_files.map { |entry| run_path(entry) }]

          def run_path(entry) = entry.klass == :unresolved ? RunFiles::Unreadable.new(entry.path) : entry.path

          # An interpreter with no script of its own to run reads its code from an option or stdin, which a value's
          # words do not show.
          def placed(program)
            scriptless = RunFiles::INTERPRETERS.include?(Programs.canonical(File.basename(program.name))) &&
                         program.run_files.empty?
            program.klass == :unresolved || scriptless ? unreadable : (program.realpath || program.resolved)
          end

          def unreadable = RunFiles::Unreadable.new(File.join(@cwd, ".git"))

          # A project script resolves as `ruby bin/rails` does: the interpreter its shebang names is the
          # program, and the script one of its run files. The script stays a wrapper too, since the kernel
          # execs it first, so what runs a script the project holds is never classed by its interpreter alone.
          def interpreted(argv, env, wrappers, files)
            script = resolve(argv.first.to_s, env, [])
            interpreter = shebang(script, env)
            found = interpreter && resolve(interpreter, env, [*wrappers, script])
            return with_run_files(script.with(wrappers:), files) if found.nil? || found.klass == :unresolved

            with_run_files(found, [*files, *@run_files.of([interpreter, script.resolved, *argv.drop(1)], env),
                                   script.resolved])
          end

          # Read on the host, not through the Stat port, and only a file inside the root, which the project's
          # mount holds. Only a system env searches for the name it is given, and never an option or assignment
          # it would read instead; any other two-word line runs its own program.
          #
          # @return [String, nil] the interpreter, by path or by the name env searches for; nil to keep the script
          def shebang(script, env)
            return unless script.klass == :project && inside_root?(script.realpath)

            program, operand = shebang_words(script.realpath)
            return program if operand.nil?

            operand if File.basename(program) == "env" && !operand.start_with?("-") && !operand.include?("=") &&
                       resolve(program, env, []).klass == :system
          end

          # A path that is not UTF-8 could not be journaled, so it keeps the script. Only a regular file is
          # read, checked on the opened descriptor: a FIFO swapped in after the resolve would wait on its writer.
          # The open is nonblocking because opening a FIFO with no writer waits too.
          def shebang_words(path)
            words = head(path).match(SHEBANG)&.captures.to_a.compact.map { _1.dup.force_encoding(Encoding::UTF_8) }
            words if words.any? && words.all?(&:valid_encoding?)
          rescue SystemCallError, IOError
            nil
          end

          def head(path)
            File.open(path, File::RDONLY | File::NONBLOCK) { |io| io.binmode.read(SHEBANG_BYTES) if io.stat.file? }.to_s
          end

          # What the wrapper's own env hides is the program, but its words still name files.
          def hidden(peel, env, wrappers, files)
            with_run_files(unresolved(peel.command.first, env, wrappers),
                           [*files, *@run_files.of(peel.command, peel.env)])
          end

          def with_run_files(executable, paths)
            entries = paths.uniq.filter_map do |path|
              entry = run_file(path)
              entry unless path.is_a?(RunFiles::Pointer) && !entry.fresh
            end
            Executable.new(**executable.to_h, run_files: entries)
          end

          def unresolved(name, env, wrappers, anomalies: anomalies_of(env), skipped: [])
            Executable.unresolved(name, anomalies:, wrappers:, skipped:)
          end

          def resolve(name, env, wrappers)
            return unresolved(name, env, wrappers) if opaque?(name)

            found = name.include?("/") ? by_path(name, env, wrappers) : search(name, env, wrappers)
            descriptor?(found) ? unresolved(name, env, wrappers) : found
          rescue SystemCallError
            unresolved(name, env, wrappers)
          end

          # The file behind a process's own entry or descriptor is whatever that process holds, never a path
          # the words name.
          def descriptor?(found) = descriptor_chain?([found.resolved, *found.chain].compact)

          def descriptor_chain?(paths) = paths.any? { |path| path.start_with?(*DESCRIPTORS) }

          def opaque?(name) = name.empty? || name.match?(EXPANSION)

          def by_path(name, env, wrappers)
            path = absolute(name)
            return unresolved(name, env, wrappers) unless @stat.executable?(path)

            identify(name, path, [], anomalies_of(env), wrappers)
          end

          def search(name, env, wrappers)
            entries = path_entries(env)
            hits = entries.map { |entry| File.join(absolute(entry), name) }
            index = hits.index { |hit| @stat.executable?(hit) }
            anomalies = path_anomalies(index ? entries.take(index + 1) : entries) | anomalies_of(env)
            skipped = skipped_before(hits, index)
            return unresolved(name, env, wrappers, anomalies:, skipped:) unless index

            identify(name, hits[index], shadowed(hits, index), anomalies, wrappers).with(skipped:)
          end

          # A candidate written or changed this lineage is left out: one made
          # executable between resolve and exec is a plant, not a stray.
          def skipped_before(hits, index)
            hits.take(index || hits.size).select { |hit| present?(hit) && !@fresh.fresh?(hit) }
          end

          # Every hit before the resolved one failed {Stat#executable?}, so one that exists is one execvp is refused.
          def present?(path)
            @stat.lstat(path)
            true
          rescue SystemCallError
            false
          end

          # execvp reads an empty PATH as one empty entry, which is the cwd.
          def path_entries(env)
            path = env.fetch("PATH", DEFAULT_PATH)
            path.empty? ? [""] : path.split(":", -1)
          end

          def identify(name, resolved, shadowed, anomalies, wrappers)
            chain = links([resolved])
            realpath = @stat.realpath(resolved)
            paths = paths_of(chain, realpath)
            Executable.new(name:, resolved:, realpath:, chain:, shadowed:, anomalies:,
                           klass: klass(paths), fresh: fresh?(paths), run_files: [],
                           wrappers:)
          end

          def paths_of(chain, realpath) = [*chain, *chain.map { |link| canonical(link) }, realpath].uniq

          def fresh?(paths) = paths.any? { |path| @fresh.fresh?(path) }

          # What git reads as its own config is no code for it once the sandbox took out what git would run.
          def unvetted_fresh?(paths) = paths.any? { |path| @fresh.fresh?(path) && !@fresh.vetted?(path) }

          def shadowed(hits, index)
            own = @stat.realpath(hits[index])
            hits.drop(index + 1).select { |hit| @stat.executable?(hit) }
                .uniq { |hit| @stat.realpath(hit) }.reject { |hit| @stat.realpath(hit) == own }
          end

          # execvp does not expand a tilde, so neither does this.
          def absolute(path)
            Pathname.new(path.start_with?("/") ? path : File.join(@cwd, path)).cleanpath(true).to_s
          end

          def links(chain)
            last = chain.last
            return chain unless chain.size < Landing::HOPS && @stat.lstat(last).symlink?

            # The kernel reads `..` after following a symlinked directory, so a
            # textual fold could name a different file than the one that runs.
            target = @stat.readlink(last)
            links([*chain, target.start_with?("/") ? target : File.join(@stat.real(File.dirname(last)), target)])
          end

          def klass(paths)
            return :project if paths.any? { |path| inside_root?(path) }

            paths.any? { |path| replaceable?(path) } ? :user : :system
          end

          def replaceable?(path) = ancestry(path).any? { |each| @stat.writable?(each) }

          def ancestry(path)
            parent = File.dirname(path)
            parent == path ? [path] : [path, *ancestry(parent)]
          end

          def path_anomalies(entries)
            entries.flat_map do |entry|
              [(:empty_path_entry if entry.empty?),
               (:relative_path_entry unless entry.empty? || entry.start_with?("/")),
               (:project_path_entry if project_entry?(absolute(entry)))].compact
            end.uniq
          end

          def project_entry?(directory) = [directory, @stat.real(directory)].any? { |path| inside_root?(path) }

          # An exported function reaches any bash a stage starts, whatever its
          # name, so every one counts against every stage.
          def anomalies_of(env)
            [(:exported_function if env.keys.any? { |key| key.start_with?("BASH_FUNC_") }),
             (:ld_preload unless env["LD_PRELOAD"].to_s.empty?)].compact
          end

          def inside_root?(path) = @roots.any? { |root| path == root || path.start_with?("#{root}/") }

          def canonical(path) = File.join(@stat.real(File.dirname(path)), File.basename(path))
        end

        Peel = Data.define(:command, :env, :outcome)
        Options = Data.define(:flags, :valued)

        # A wrapper's options: `flags` are patterns a whole word matches, and a
        # `valued` option takes the next word, or its value attached (`-n19`,
        # `--adjustment=19`).
        class Options
          # @param args [Array<String>] the words after the wrapper
          # @param stop [Array<String>] options that end the wrapper's own, kept as the first word of the rest
          # @return [Array<String>, nil] the words after its options; nil when one is not known
          def rest(args, stop: [])
            word = args.first.to_s
            return args unless word.start_with?("-") && word != "-" && !stop.include?(word)
            return args.drop(1) if word == "--"
            return rest(args.drop(1), stop:) if flag?(word) || attached?(word)
            return rest(args.drop(2), stop:) if valued.include?(word)

            nil
          end

          private

          def flag?(word) = flags.any? { |flag| word.match?(flag) }

          def attached?(word) = valued.any? { |option| word != option && word.start_with?(attachment(option)) }

          def attachment(option) = option.start_with?("--") ? "#{option}=" : option
        end

        # A wrapper stage taken apart: the command it runs and the env that
        # command inherits. `:hidden_env` means the wrapper rewrites that env
        # from somewhere this cannot read (bundler's bin path, an `.envrc`, a
        # virtualenv), {UNKNOWN_OPTION} that it takes an option or a setting
        # this does not read, and `:unreadable` that it is a runner this does
        # not model at all.
        class Peel
          UNKNOWN_OPTION = :unknown_option
          NICE = Ractor.make_shareable(Options.new(flags: [/\A-[+-]?\d+\z/], valued: %w[-n --adjustment]))
          TIME = Ractor.make_shareable(
            Options.new(flags: [/\A-[pvqa]\z/, /\A--(?:portability|verbose|quiet|append)\z/],
                        valued: %w[-f -o --format --output])
          )
          TIMEOUT = Ractor.make_shareable(
            Options.new(flags: [/\A-v\z/, /\A--(?:preserve-status|foreground|verbose)\z/],
                        valued: %w[-s -k --signal --kill-after])
          )
          NO_OPTIONS = Ractor.make_shareable(Options.new(flags: [], valued: []))
          STDBUF = Ractor.make_shareable(Options.new(flags: [], valued: %w[-i -o -e --input --output --error]))
          SETSID = Ractor.make_shareable(Options.new(flags: [/\A-[cfw]+\z/, /\A--(?:ctty|fork|wait)\z/], valued: []))
          # `-p`, `-P` and `-u` name a running process instead of a command, so they are left out.
          IONICE = Ractor.make_shareable(
            Options.new(flags: [/\A-t\z/, /\A--ignore\z/], valued: %w[-c -n --class --classdata])
          )
          # The shell's own wrappers: they run the word after them as though it stood bare. `command -v` and `-V`
          # only look a name up, so they are left out and read separately.
          COMMAND = Ractor.make_shareable(Options.new(flags: [/\A-p\z/], valued: []))
          EXEC = Ractor.make_shareable(Options.new(flags: [/\A-[cl]+\z/], valued: %w[-a]))
          LOOKUP = /\A-[pvV]*[vV][pvV]*\z/
          WRAPPING = { "nice" => NICE, "time" => TIME, "timeout" => TIMEOUT, "nohup" => NO_OPTIONS, "stdbuf" => STDBUF,
                       "setsid" => SETSID, "ionice" => IONICE, "command" => COMMAND, "builtin" => NO_OPTIONS,
                       "exec" => EXEC }.freeze
          ENV_WRAPPER = "env"
          BUNDLE_EXEC = Ractor.make_shareable(
            Options.new(flags: [/\A--keep-file-descriptors\z/], valued: %w[--gemfile])
          )
          # An option that moves the directory or the project, such as `--directory`, is left out, so the script
          # it hands on is never looked for in the wrong place; so is one naming a file whose contents decide what
          # runs, such as `--env-file` (a `PYTHONPATH`) or `--with-requirements` (an editable path).
          UV = Ractor.make_shareable(
            Options.new(flags: [/\A-[qvn]+\z/,
                                /\A--(?:quiet|verbose|offline|no-cache|frozen|locked|no-sync|isolated|no-project|
                                     dev|no-dev|all-extras|all-packages|all-groups|exact|active|no-active|
                                     no-progress|no-config|no-env-file)\z/x],
                        valued: %w[--with -w --with-editable --python -p --extra --group --only-group --no-group
                                   --package --color])
          )
          # uv reads these as it reads `--directory`, `--project`, `--env-file`, `--python` and `--config-file`.
          UV_SETTINGS = %w[UV_WORKING_DIR UV_PROJECT UV_ENV_FILE UV_PYTHON UV_CONFIG_FILE].freeze
          # A home-relative project environment is expanded by uv against a home this does not resolve.
          UV_HOMED = "UV_PROJECT_ENVIRONMENT"
          # It moves poetry's virtualenvs out of the project and its cache.
          POETRY_SETTINGS = %w[POETRY_VIRTUALENVS_PATH].freeze
          # A local path given to these is built or run, from bytes this does not read; an editable is always one.
          UV_LOCAL = %w[--with -w --with-editable --python -p].freeze
          UV_EDITABLE = "--with-editable"
          LOCAL_PATH = %r{/|\A[.~]|\Afile:|\.(?:whl|zip|tar\.gz)\z}
          UV_MODULE = %w[-m --module].freeze
          # `uvx` and `uv tool run` build the tool from `--from`, which may name a local path too.
          UV_TOOL = Ractor.make_shareable(Options.new(flags: UV.flags, valued: [*UV.valued, "--from"]))
          UV_TOOL_LOCAL = [*UV_LOCAL, "--from"].freeze
          UV_TOOL_RUN = %w[tool run].freeze
          POETRY = Ractor.make_shareable(
            Options.new(flags: [/\A-(?:q|n|v+)\z/, /\A--(?:quiet|verbose|no-interaction|ansi|no-ansi|no-plugins|
                                                         no-cache)\z/x],
                        valued: [])
          )
          LAUNCHERS = { "uv" => UV, "poetry" => POETRY }.freeze
          LAUNCH = "run"
          # `uv run` hands a Python script to the environment's interpreter.
          UV_SCRIPT = /\.pyw?\z/
          PYTHON = "python"

          # Every program whose words can name another program to run.
          RUNNERS = (Programs::WRAPPERS + Programs::PRIVILEGE + Programs::TAKES_A_COMMAND).uniq.freeze

          # The actions through which find runs a program; without one it runs nothing.
          FIND_EXECS = %w[-exec -execdir -ok -okdir].freeze

          # @param argv [Array<String>] a stage
          # @param env [Hash{String=>String}] what the stage inherits
          # @return [Peel, nil] nil when the stage runs no other program
          def self.of(argv, env)
            args = argv.drop(1)
            program = File.basename(argv.first.to_s)
            case program
            when ENV_WRAPPER then build(*env_run(args, env), :run)
            when *WRAPPING.keys then build(*carried(program, args, env), :run) unless lookup?(program, args)
            when "eval" then unknown_option(env)
            when "bundle", "direnv", *LAUNCHERS.keys then subcommand_of(program, args, env)
            when "uvx" then tool_run(args, env)
            when "find" then unreadable(env) if args.intersect?(FIND_EXECS)
            else unreadable(env) if RUNNERS.include?(program)
            end
          end

          # @param argv [Array<String>] a stage, its own assignments left off
          # @return [Integer, nil] how many of its first words are a wrapper's name and options, which run what
          #   follows in place: an `env`'s assignments are left to what follows; nil for any other stage
          def self.own_words(argv)
            program = File.basename(argv.first.to_s)
            rest = program == ENV_WRAPPER ? env_options(argv.drop(1), {}).first : wrapped(program, argv.drop(1))
            peel = of(argv, {}) if rest
            argv.size - rest.size if peel&.outcome == :run
          end

          # @param program [String]
          # @param args [Array<String>] the words after it
          # @return [Boolean] whether it is a `command` whose options ask only where a name lives
          def self.lookup?(program, args)
            program == "command" && args.take_while { _1.start_with?("-") && _1 != "--" }.any? { _1.match?(LOOKUP) }
          end

          # @param program [String] one of {WRAPPING}
          # @param args [Array<String>]
          # @return [Array<String>, nil] the command it runs; nil when an option is not known
          def self.wrapped(program, args)
            rest = WRAPPING[program]&.rest(args)
            program == "timeout" ? rest&.drop(1) : rest
          end

          # A virtualenv rewrites what the command finds on PATH, so its program is named but cannot be resolved here.
          #
          # @param program [String] `uv` or `poetry`
          # @param args [Array<String>]
          # @param env [Hash{String=>String}]
          # @return [Peel, nil] nil when the subcommand is not `run`
          def self.launched(program, args, env)
            options = LAUNCHERS.fetch(program)
            subcommand = options.rest(args)
            return unknown_option(env) unless subcommand
            return tool_run(subcommand.drop(2), env) if program == "uv" && subcommand.take(2) == UV_TOOL_RUN
            return unless subcommand.first == LAUNCH
            return uv_run(subcommand.drop(1), env) if program == "uv"
            return unknown_option(env) if POETRY_SETTINGS.any? { !env[_1].to_s.empty? }

            build(options.rest(subcommand.drop(1)), env, :hidden_env)
          end

          # @param words [Array<String>] after `run`
          # @param env [Hash{String=>String}]
          # @return [Peel, nil]
          def self.uv_run(words, env)
            return unknown_option(env) if uv_unread?(env)

            command = UV.rest(words, stop: UV_MODULE)
            return unknown_option(env) if command && local?(words.take(words.size - command.size))

            build(UV_MODULE.include?(command&.first) ? [PYTHON, "-m", *command.drop(1)] : scripted(command), env,
                  :hidden_env)
          end

          # @param env [Hash{String=>String}]
          # @return [Boolean] whether a uv setting this does not read is set
          def self.uv_unread?(env) = UV_SETTINGS.any? { !env[_1].to_s.empty? } || env[UV_HOMED].to_s.start_with?("~")

          # The tool is named but not resolved, since uv installs it where this does not look.
          #
          # @param words [Array<String>] after `uvx` or `uv tool run`
          # @param env [Hash{String=>String}]
          # @return [Peel, nil]
          def self.tool_run(words, env)
            return unknown_option(env) if uv_unread?(env)

            command = UV_TOOL.rest(words)
            return unknown_option(env) if command && local?(words.take(words.size - command.size), UV_TOOL_LOCAL)

            build(command, env, :hidden_env)
          end

          # @param options [Array<String>] the words before the command
          # @param local [Array<String>] the options a local path is built or run from
          # @return [Boolean] whether one of `local` is given a local path, attached or as the next word
          def self.local?(options, local = UV_LOCAL)
            given = options.each_cons(2).filter_map { |word, value| [word, value] if local.include?(word) }
            [*given, *options.filter_map { attached(_1, local) }].any? do |option, value|
              option == UV_EDITABLE || value.match?(LOCAL_PATH)
            end
          end

          # @param word [String]
          # @param local [Array<String>]
          # @return [Array(String, String), nil] one of `local` and the value it carries in the same word
          def self.attached(word, local)
            local.filter_map do |option|
              prefix = option.start_with?("--") ? "#{option}=" : option
              [option, word.delete_prefix(prefix).delete_prefix("=")] if word.start_with?(prefix) && word != option
            end.first
          end

          # @param command [Array<String>, nil]
          # @return [Array<String>, nil]
          def self.scripted(command) = command&.first&.match?(UV_SCRIPT) ? [PYTHON, *command] : command

          # @param program [String] `bundle`, `direnv`, or one of {LAUNCHERS}
          # @param args [Array<String>]
          # @param env [Hash{String=>String}]
          # @return [Peel, nil]
          def self.subcommand_of(program, args, env)
            return exec_of(program, args, env) unless LAUNCHERS.key?(program)

            launched(program, args, env) if args.include?(LAUNCH)
          end

          # Both rewrite the env of what they run, so its program is named but
          # cannot be resolved here.
          #
          # @param program [String] `bundle` or `direnv`
          # @param args [Array<String>]
          # @param env [Hash{String=>String}]
          # @return [Peel, nil]
          def self.exec_of(program, args, env)
            return unless args.first == "exec"

            build(program == "bundle" ? BUNDLE_EXEC.rest(args.drop(1)) : args.drop(2), env, :hidden_env)
          end

          # @param env [Hash{String=>String}]
          # @return [Peel]
          def self.unreadable(env) = new(command: [], env:, outcome: :unreadable)

          # @param env [Hash{String=>String}]
          # @return [Peel]
          def self.unknown_option(env) = new(command: [], env:, outcome: UNKNOWN_OPTION)

          # @param command [Array<String>, nil]
          # @param env [Hash{String=>String}]
          # @param outcome [Symbol]
          # @return [Peel, nil]
          def self.build(command, env, outcome)
            return unknown_option(env) if command.nil?

            new(command:, env:, outcome:) unless command.empty?
          end

          # @param args [Array<String>]
          # @param env [Hash{String=>String}]
          # @return [Array(Array<String>, Hash), Array(nil, Hash)]
          def self.env_run(args, env)
            rest, kept = env_options(args, env)
            rest ? env_assignments(rest, kept) : [nil, kept]
          end

          # @param args [Array<String>]
          # @param env [Hash{String=>String}]
          # @return [Array(Array<String>, Hash), Array(nil, Hash)] the words after its options, assignments first
          def self.env_options(args, env)
            case args.first
            when "-i", "--ignore-environment", "-" then env_options(args.drop(1), {})
            when "-u" then env_options(args.drop(2), env.except(args[1].to_s))
            when /\A(?:-u|--unset=)(.+)\z/m then env_options(args.drop(1), env.except(Regexp.last_match(1)))
            when "--" then [args.drop(1), env]
            when /\A-/ then [nil, env]
            else [args, env]
            end
          end

          # @param args [Array<String>]
          # @param env [Hash{String=>String}]
          # @return [Array(Array<String>, Hash)]
          def self.env_assignments(args, env)
            name, value = args.first.to_s.split("=", 2)
            return [args, env] if value.nil? || name.empty?

            env_assignments(args.drop(1), env.merge(name => value))
          end

          # @param program [String] one of {WRAPPING}
          # @param args [Array<String>]
          # @param env [Hash{String=>String}]
          # @return [Array(Array<String>, Hash), Array(nil, Hash)] the command it runs and the env that command gets
          def self.carried(program, args, env)
            rest = wrapped(program, args)
            program == "time" ? assigned(rest, env) : [rest, env]
          end

          # `time` is a keyword, so a `NAME=value` word after its options is an assignment for the command, as the
          # shell walk reads it in {Named::UnreadMoves.inside}. A setting that may choose the program or load code
          # (`BASH_ENV`, `PATH`) leaves the option unread, as such a setting before any stage does.
          #
          # @param rest [Array<String>, nil] the words after its options
          # @param env [Hash{String=>String}]
          # @return [Array(Array<String>, Hash), Array(nil, Hash)]
          def self.assigned(rest, env)
            return [nil, env] unless rest

            leading = rest.take_while { _1.match?(Named::UnreadMoves::ASSIGNMENT) }
            return [nil, env] unless leading.all? { Named::UnreadMoves.harmless?(_1) }

            [rest.drop(leading.size), leading.to_h { _1.split("=", 2) }.then { env.merge(_1) }]
          end

          private_class_method :subcommand_of, :exec_of, :launched, :uv_run, :uv_unread?, :tool_run, :local?,
                               :attached, :scripted, :wrapped, :unreadable, :unknown_option, :build, :env_run,
                               :env_options, :env_assignments, :assigned, :carried
        end

        # Resolves every stage `:unresolved`, each carrying the same anomalies:
        # the resolver where no session exists, and where the file that runs is
        # out of sight.
        class Null
          # @param anomalies [Array<Symbol>] what every stage carries; none by default
          def initialize(anomalies: [])
            @anomalies = anomalies.freeze
          end

          # @param _worker_env [WorkerEnv]
          # @return [Null]
          def for(_worker_env) = self

          # @return [Array<String>] none: it holds no project
          def roots = []

          # @param term [Term]
          # @return [Array<Executable>]
          def call(term) = term.stages.map { |stage| Executable.unresolved(stage.program.to_s, anomalies: @anomalies) }

          # @param path [String]
          # @return [RunFiles::Entry] unresolved, as every stage is
          def run_file(path) = RunFiles::Entry.new(path: path.to_s, klass: :unresolved, fresh: false)
        end

        NULL = Null.new.freeze

        # The fallback under `--exec docker`, for a call whose image cannot be listed: the host's
        # path would name the wrong file, so every stage stays unresolved.
        CONTAINER = Null.new(anomalies: [:container_backend]).freeze

        private

        def roots_of(checkout) = checkout ? [*@roots, checkout, @stat.real(checkout)].uniq : @roots
      end
    end
  end
end
