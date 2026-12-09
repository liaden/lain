# frozen_string_literal: true

module Lain
  module Shell
    class Executable
      # Names the files a stage will execute or load without its argv showing
      # them as programs: an interpreter's script, a test runner's spec files, a
      # build tool's config, git's hooks. A planted one runs as surely as a
      # planted binary, so each is classed like one. Under-reporting is the
      # unsafe direction, so whatever cannot be read from the words is nil.
      class RunFiles
        # One run file, classed the way its stage's program is.
        Entry = Data.define(:path, :klass, :fresh) do
          # @return [Hash{String=>Object}] JSON-safe, for a journal record
          def to_journal = { "path" => path, "klass" => klass.to_s, "fresh" => fresh }
        end

        # A path git reads as its own config. It is a String so every other reader of a run file list sees a plain
        # path; only the resolver asks, to let a config the sandbox vetted be no code for git alone.
        class GitConfig < String; end

        # The file that sends git where lain cannot look after the config it reads. It is a String for the same
        # reason, and the resolver classes it unresolved, which no later check can read as a vouched file.
        class Unreadable < String; end

        # `busybox` takes an applet first. `bun` takes a subcommand where the others take a script, so it is read apart.
        INTERPRETERS = (Programs::SHELLS - %w[busybox] + %w[perl python ruby node php lua bun]).freeze

        BUN = "bun"
        BUN_RUN = "run"
        # Its preload runs before any script, whatever the stage.
        BUNFIG = %w[bunfig.toml].freeze
        BUN_PRELOADS = %w[-r --preload].freeze
        # A directory move, or a preload whose value is attached, leaves the script unplaceable.
        BUN_REDIRECTS = /\A(?:--cwd(?:=|\z)|--preload=|-r.)/

        PYTHONS = %w[python].freeze
        # Python finds a `-m` module first in the cwd, as a file or a package run by its `__main__`.
        MODULE_FILES = ["%s.py", "%s/__init__.py", "%s/__main__.py"].freeze

        NODE = "node"
        NODE_EXTENSIONS = %w[.js .mjs .cjs .json .node].freeze

        BUN_EXEC = "exec"

        SHELL_VALUED = %w[-o -O +o +O --rcfile --init-file].freeze

        # Without these the next word would be taken for the script.
        VALUED = {
          "ruby" => %w[-I -r], "perl" => %w[-I -M], "python" => %w[-W -X], "node" => %w[-r --require --import],
          BUN => BUN_PRELOADS
        }.freeze

        # Options that move the directory or the search a script is found by.
        # Only flags that take no value may come before one in a cluster: in `-rx` the `x` is `-r`'s value.
        # `-X` is an undocumented alias of `-C`.
        RUBY_REDIRECTS = /\A(?:-[acdlnpsvwyU]*[CxSX]|--chdir)/

        BUILD_FILES = {
          "rake" => %w[Rakefile rakefile Rakefile.rb rakefile.rb], "bundle" => %w[Gemfile Gemfile.lock],
          "uv" => %w[pyproject.toml setup.py setup.cfg uv.toml .python-version],
          "poetry" => %w[pyproject.toml poetry.toml],
          "npm" => %w[package.json], "yarn" => %w[package.json], "pnpm" => %w[package.json], BUN => %w[package.json],
          "cargo" => %w[Cargo.toml build.rs Cargo.lock .cargo/config.toml], "direnv" => %w[.envrc]
        }.freeze

        # They find their project in the cwd or the nearest directory above it that holds one.
        UPWARD = %w[uv poetry].freeze
        # It builds what it is told to, and the cwd's project is read too, so its settings are not missed.
        PROJECTLESS = %w[uvx].freeze

        UNPLACEABLE = :unplaceable
        OUTSIDE = :outside

        # GNU make's own search order.
        MAKEFILES = %w[GNUmakefile makefile Makefile].freeze

        # What each runner reads when given no operand; `*` matches within a name.
        TEST_RUNNERS = {
          "rspec" => %w[spec .rspec],
          "pytest" => %w[tests test pytest.ini conftest.py pyproject.toml setup.cfg],
          "py.test" => %w[tests test pytest.ini conftest.py pyproject.toml setup.cfg],
          "jest" => %w[package.json jest.config.*], "vitest" => %w[package.json vitest.config.*],
          "mocha" => %w[test package.json .mocharc.*], "phpunit" => %w[tests phpunit.xml phpunit.xml.dist]
        }.freeze

        # Flags after which an interpreter prints and exits instead of reading stdin.
        INFORMATION = %w[-v -V -h --version --help].freeze

        # Git options known to take no value and to leave the repository alone. An allowlist,
        # so an option git adds later abstains rather than being read as the subcommand.
        GIT_PLAIN_OPTIONS = %w[
          -p -P --paginate --no-pager --no-replace-objects --no-optional-locks --no-lazy-fetch --no-advice
          --literal-pathspecs --glob-pathspecs --noglob-pathspecs --icase-pathspecs
        ].freeze

        # Git prints and exits before it opens a repository, but only as the first word.
        GIT_PRINTS = %w[--version -h].freeze

        GIT_PATH_OPTION = /\A--(git-dir|work-tree)(?:=(.*))?\z/

        # Only the attached spelling reads through: git takes these as 2 words too, and that form stays unread
        # on purpose, since nothing here proves what the next word is.
        GIT_ATTACHED_OPTION = /\A--(?:namespace|attr-source)=/

        # `-c` and `--config-env` only for a key no command or file hangs off. Every other key can name a program
        # git then runs (fsmonitor, pager, an alias, sshCommand), so it reads as unknown.
        GIT_INERT_KEY = /\A(?:(?:color|advice|log|format)\.[a-z0-9.-]+|user\.(?:name|email)|core\.quotepath|
                          init\.defaultbranch|diff\.noprefix)\z/x

        SAMPLE = ".sample"
        private_constant :SAMPLE

        # @param cwd [String]
        # @param stat [Stat]
        # @param roots [Array<String>] the project root and any lease, the highest directory a project is
        #   looked for in
        # @param written [#written_under] what a test runner would load that the lineage wrote
        def initialize(cwd:, stat:, roots: [], written: Fresh::Unmarked)
          @cwd = cwd
          @stat = stat
          @roots = roots
          @venvs = Venvs.new(cwd:, stat:, directories: to_root(cwd))
          @python_builds = PythonBuilds.new(stat:)
          @written = written
        end

        # @return [Venvs] the virtualenvs a uv or poetry stage here runs from or builds
        attr_reader :venvs

        # @param argv [Array<String>] one stage, wrappers not yet peeled
        # @param env [Hash{String=>String}] what the stage inherits, which can name the virtualenv a launcher uses
        # @return [Array<String>, nil] absolute paths; nil when they cannot be told from the words
        def of(argv, env = {})
          program = Programs.canonical(File.basename(argv.first.to_s))
          args = argv.drop(1)
          return bun(args) if program == BUN
          return script(program, args) if INTERPRETERS.include?(program)
          return makefile(args) if program == "make"
          return git(args) if program == "git"
          return launcher(program, argv, env) if [*UPWARD, *PROJECTLESS].include?(program)
          return existing(BUILD_FILES.fetch(program)) if BUILD_FILES.key?(program)

          TEST_RUNNERS.key?(program) ? runner(program, args) : []
        end

        # @param argv [Array<String>] an interpreter's stage, wrappers peeled
        # @return [String, nil] absolute; nil when it runs a module, inline code, stdin, or is no interpreter
        def script_of(argv)
          program = Programs.canonical(File.basename(argv.first.to_s))
          args = program == BUN ? bun_target(argv.drop(1)) : argv.drop(1)
          word = Inline.operand(program, args) if INTERPRETERS.include?(program)
          absolute(word) if word.is_a?(String)
        end

        # @param argv [Array<String>] a stage, wrappers peeled
        # @return [Boolean] whether it is an interpreter reading its program from stdin
        def stdin?(argv)
          program = Programs.canonical(File.basename(argv.first.to_s))
          args = argv.drop(1)
          return false unless INTERPRETERS.include?(program) && program != BUN

          Inline.operand(program, args).nil? && !Inline.information?(args)
        end

        # @param argv [Array<String>] an interpreter's stage, wrappers peeled
        # @return [Boolean] false when an option moves or hides the script, so what it runs cannot be told
        def placed?(argv)
          program = Programs.canonical(File.basename(argv.first.to_s))
          args = program == BUN ? bun_target(argv.drop(1)) : argv.drop(1)
          return !of(argv).nil? if TestRunner::PROGRAMS.include?(program)

          !INTERPRETERS.include?(program) || Inline.operand(program, args) != UNPLACEABLE
        end

        # @param argv [Array<String>] a stage, wrappers peeled
        # @return [Boolean] whether it is a test runner whose run files are unknown because the tests it would
        #   collect are too many to check
        def crowded?(argv)
          program = Programs.canonical(File.basename(argv.first.to_s))
          TestRunner::PROGRAMS.include?(program) &&
            TestRunner.new(cwd: @cwd, stat: @stat, roots: @roots, written: @written).crowded?(program, argv.drop(1))
        end

        private

        def launcher(program, argv, env)
          built = @python_builds.of(argv, to_root(@cwd), env)
          return built if PROJECTLESS.include?(program)

          built && [*upward(BUILD_FILES.fetch(program)), *built, *@venvs.programs(argv, env),
                    *@venvs.interpreters(program, env)].uniq
        end

        def bun(args)
          found = bun_runs(bun_target(args))
          found && [*preloads(args), *found, *existing(BUNFIG)]
        end

        def bun_runs(rest)
          word = Inline.operand(BUN, rest)
          return script(BUN, rest) unless word.is_a?(String)

          exist?(absolute(word)) ? [absolute(word)] : existing(BUILD_FILES.fetch(BUN))
        end

        def preloads(args)
          args.each_cons(2).filter_map { |word, value| absolute(value) if BUN_PRELOADS.include?(word) }
        end

        def bun_target(args)
          word = Inline.operand(BUN, args)
          word == BUN_RUN ? bun_target(args.drop(args.index(word) + 1)) : args
        end

        def script(program, args)
          operand = Inline.operand(program, args)
          return if operand == UNPLACEABLE
          return script_files(program, absolute(operand)) if operand.is_a?(String)
          return module_files(*operand) if operand.is_a?(Array)

          operand.nil? && !Inline.information?(args) ? nil : []
        end

        # Node runs a name it cannot find as given with each extension it loads.
        def script_files(program, path)
          return [path] unless program == NODE && !file?(path)

          found = NODE_EXTENSIONS.map { "#{path}#{_1}" }.find { file?(_1) }
          [found || path]
        end

        # A module no file in the cwd holds is found on a path this does not read, so it cannot be told.
        def module_files(name, rest)
          return unless name
          return runner("pytest", rest) if name == "pytest"

          found = module_paths(name.split(".")).select { exist?(_1) }
          found unless found.empty?
        end

        # Importing `a.b` runs `a/__init__.py` first.
        def module_paths(parts)
          parts.each_index.flat_map do |at|
            stem = absolute(parts.take(at + 1).join("/"))
            at == parts.size - 1 ? MODULE_FILES.map { format(_1, stem) } : [format(MODULE_FILES[1], stem)]
          end
        end

        def makefile(args)
          file = makefile_option(args)
          return nil if file == "-"

          base = make_directory(args)
          return [File.absolute_path(file, base)] if file

          found = existing_at(base, MAKEFILES).first(1)
          found.empty? ? existing(MAKEFILES).first(1) : found
        end

        def make_directory(args)
          flag = args.index { |word| word.match?(/\A(?:-C|--directory)(?:=|\z)/) || word.start_with?("-C") }
          return @cwd unless flag

          word = args.fetch(flag)
          attached = word.sub(/\A(?:--directory=|-C)/, "")
          absolute(attached.empty? ? args[flag + 1].to_s : attached)
        end

        def makefile_option(args)
          flag = args.index { |word| word.match?(/\A(?:-f|--file|--makefile)(?:=|\z)/) || word.start_with?("-f") }
          return unless flag

          word = args.fetch(flag)
          attached = word.sub(/\A(?:--file=|--makefile=|-f)/, "")
          attached.empty? ? args[flag + 1] : attached
        end

        def runner(program, args)
          return listed(program, args) unless TestRunner::PROGRAMS.include?(program)

          found = TestRunner.new(cwd: @cwd, stat: @stat, roots: @roots, written: @written).files(program, args)
          return unless found

          usual = args.none? { !_1.start_with?("-") } ? conventional(TEST_RUNNERS.fetch(program)) : []
          [*usual, *found].reject { @stat.directory?(_1) }.uniq
        end

        def listed(program, args)
          given = operands(args)
          given.empty? ? conventional(TEST_RUNNERS.fetch(program)) : given
        end

        def operands(args)
          args.reject { |word| word.start_with?("-") }
              .map { |word| absolute(word.sub(/(?::\d+)+\z/, "")) }.select { |path| exist?(path) }.uniq
        end

        def conventional(names)
          present = children(@cwd)
          names.flat_map { |name| present.select { |child| File.fnmatch(name, child, File::FNM_DOTMATCH) } }
               .map { |child| File.join(@cwd, child) }.uniq
        end

        def git(args)
          return [] if GIT_PRINTS.include?(args.first)

          git_files(args) || [Unreadable.new(File.join(@cwd, ".git"))]
        end

        def git_files(args)
          start = git_start(args, @cwd)
          return unless start

          from, named = start
          directories = named.key?("git-dir") ? named_directories(from, named) : git_directories(from)
          return [] if directories == :none
          return unless directories

          gitdir, common, top = directories
          top = File.absolute_path(named.fetch("work-tree"), from) if named.key?("work-tree")
          return [Unreadable.new(File.join(gitdir, "commondir"))] if common == OUTSIDE

          hooks = hooks_directory(common, gitdir, top)
          hooks && [*git_configs(common, %w[config]), *git_configs(gitdir, %w[config.worktree]), *hook_files(hooks)]
        end

        def git_configs(directory, names) = existing_at(directory, names).map { GitConfig.new(_1) }

        # Where git starts looking for a repository: each `-C` before the subcommand moves it,
        # and git chdirs physically, so a symlink is followed before the next one applies.
        # `--git-dir` and `--work-tree` are kept raw, because git resolves them after every `-C` has applied.
        #
        # @return [Array(String, Hash{String=>String}), nil] where git starts and the paths the options named;
        #   nil on an option not known to leave the repository alone, or a `-C` or path option with no value
        #   or naming no directory
        def git_start(args, from, named = {})
          word = args.first
          return [from, named] unless word&.start_with?("-")

          inert = inert_words(args)
          return git_start(args.drop(inert), from, named) if inert
          return git_path_option(args, from, named) if word.match?(GIT_PATH_OPTION)
          return unless word == "-C" && args[1]

          target = @stat.real(args[1].start_with?("/") ? args[1] : File.join(from, args[1]))
          git_start(args.drop(2), target, named) if @stat.directory?(target)
        end

        def git_path_option(args, from, named)
          name, attached = args.first.match(GIT_PATH_OPTION).captures
          value = attached || args[1]
          return if value.nil? || value.empty?

          git_start(args.drop(attached ? 1 : 2), from, named.merge(name => value))
        end

        # @return [Integer, nil] how many words an option that leaves the repository and its config alone takes
        def inert_words(args)
          word = args.first
          return 1 if GIT_PLAIN_OPTIONS.include?(word) || word.match?(GIT_ATTACHED_OPTION) || inert_config?(word)

          2 if %w[-c --config-env].include?(word) && inert_key?(args[1])
        end

        def inert_config?(word) = word.start_with?("--config-env=") && inert_key?(word.delete_prefix("--config-env="))

        def inert_key?(setting)
          key, separator, = setting.to_s.partition("=")
          !separator.empty? && key.downcase.match?(GIT_INERT_KEY)
        end

        def named_directories(from, named)
          dot = File.absolute_path(named.fetch("git-dir"), from)
          return layout(dot, from) if @stat.directory?(dot)

          linked(dot, from) if exist?(dot)
        end

        # @return [Array(String, String, String), :none, nil] git dir, common dir and
        #   work tree top; :none outside a repository; nil when the pointer cannot be read
        def git_directories(from)
          dot = File.join(from, ".git")
          return layout(dot, from) if @stat.directory?(dot)
          return linked(dot, from) if exist?(dot)

          parent = File.dirname(from)
          parent == from ? :none : git_directories(parent)
        end

        def linked(dot, top)
          gitdir = Isolation::GitPointer.target(dot)
          layout(gitdir, top) if gitdir && @stat.directory?(gitdir)
        end

        # Git reads its config from the common dir a `commondir` file names, opened by its real path, so a git dir that
        # holds one is no longer where the config is. One that leads out of the checkout, and that no `worktrees`
        # layout vouches for, is a config lain cannot look after, so git there is read as unknown.
        def layout(gitdir, top)
          common = File.join(gitdir, "commondir")
          return [gitdir, gitdir, top] unless exist?(common)

          real = real_common(gitdir, common)
          [gitdir, inside_roots?(real) || laid_out?(gitdir, real) ? real : OUTSIDE, top]
        rescue SystemCallError
          nil
        end

        def real_common(gitdir, common)
          @stat.real(File.absolute_path(File.read(common).sub(Isolation::GitPointer::LINE_END, ""), gitdir))
        end

        # With no root named there is no checkout to leave.
        def inside_roots?(path) = @roots.empty? || @roots.any? { path == _1 || path.start_with?("#{_1}/") }

        # A linked worktree's git dir is `<common>/worktrees/<name>`, and its common dir is outside its checkout.
        def laid_out?(gitdir, common)
          real = @stat.real(gitdir)
          File.basename(File.dirname(real)) == "worktrees" && File.dirname(real, 2) == common
        end

        # core.hooksPath moves the hooks, and an include can hide it, so an
        # include, an unreadable config or a value in config syntax this does
        # not parse leaves them unknown.
        def hooks_directory(common, gitdir, top)
          texts = [common, gitdir].uniq.map { |directory| config_text(directory) }
          return if texts.any? { |text| text.match?(/^\s*\[include/i) }

          value = texts.filter_map { |text| text[/^\s*hookspath\s*=\s*(.*?)\s*$/i, 1] }.last
          return File.join(common, "hooks") unless value
          return if value.empty? || value.match?(/["\\#;~$]/)

          File.absolute_path(value, top)
        rescue SystemCallError
          nil
        end

        def config_text(directory)
          %w[config config.worktree].filter_map do |name|
            path = File.join(directory, name)
            File.read(path) if exist?(path)
          end.join("\n")
        end

        # git runs a hook only by its exact name, so a `.sample` that `git init` wrote never runs.
        def hook_files(directory)
          children(directory).reject { |name| name.end_with?(SAMPLE) }.map { |name| File.join(directory, name) }
                             .reject { |path| @stat.directory?(path) }
        end

        def existing(names) = existing_at(@cwd, names)

        def upward(names) = to_root(@cwd).flat_map { existing_at(_1, names) }

        def to_root(directory)
          root = @roots.find { directory == _1 || directory.start_with?(_1.end_with?("/") ? _1 : "#{_1}/") }
          root.nil? || directory == root ? [directory] : [directory, *to_root(File.dirname(directory))]
        end

        def existing_at(directory, names)
          names.map { |name| File.join(directory, name) }.select { |path| exist?(path) }
        end

        def exist?(path)
          @stat.lstat(path)
          true
        rescue SystemCallError
          false
        end

        def file?(path) = exist?(path) && !@stat.directory?(path)

        def absolute(path) = File.absolute_path(path, @cwd)

        def children(directory)
          @stat.children(directory)
        rescue SystemCallError
          []
        end
      end
    end
  end
end
