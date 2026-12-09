# frozen_string_literal: true

module Lain
  module Shell
    class Executable
      # What a pytest or rspec call would load that the run wrote. It asks the lineage what it wrote under the
      # directories the runner collects from, which walks them once under that runner's skip rules, bounded in the
      # entries it reads; the run files it names are files, since the walk covers each directory.
      #
      # A word it cannot read is nil, never an empty list, so a caller refuses what it cannot tell: an option that
      # moves the config, the root or the files, an argument file, or a lineage that cannot say what it wrote.
      class TestRunner
        PYTEST = %w[pytest py.test].freeze
        RSPEC = "rspec"
        PROGRAMS = [*PYTEST, RSPEC].freeze

        # What a runner takes per option: `load` values name code it runs, `valued` ones are not operands, and
        # only `flags` and `clusters` are known to change nothing about what it loads.
        Options = Data.define(:load, :valued, :flags, :clusters)

        PYTEST_OPTIONS = Options.new(
          load: %w[-p],
          valued: %w[-k -m --maxfail --tb --durations --junitxml --junit-xml --color --capture -n --timeout --cov
                     --cov-report --cov-fail-under --import-mode --log-level --log-cli-level -W --show-capture],
          flags: %w[-q --quiet -v --verbose -x --exitfirst -s -l --showlocals --lf --last-failed --ff
                    --failed-first --nf --new-first --sw --stepwise --co --collect-only --strict-markers
                    --strict-config --no-header --no-summary --no-cov --cov-append --disable-warnings --version -V -h
                    --help --setup-show --runxfail],
          clusters: /\A-(?:[qvxsl]+|r[A-Za-z]+)\z/
        ).freeze
        RSPEC_OPTIONS = Options.new(
          load: %w[-r --require], valued: %w[-f --format -o --out -e --example -t --tag --seed --order --profile],
          flags: %w[-b --backtrace --no-color --color -c --force-color --dry-run --fail-fast --only-failures
                    --next-failure --warnings --no-warnings -v --version -h --help --tty --no-tty],
          clusters: /\A\z/
        ).freeze

        # What a config's words may also hold, which the files themselves are read for: a pattern or an override of
        # a setting changes which files are collected, and {RunnerConfig} and {#specs_moved?} count those.
        PYTEST_CONFIG_OPTIONS = PYTEST_OPTIONS.with(valued: [*PYTEST_OPTIONS.valued, "-o", "--override-ini"]).freeze
        RSPEC_CONFIG_OPTIONS = RSPEC_OPTIONS.with(
          valued: [*RSPEC_OPTIONS.valued, "-P", "--pattern", "--exclude-pattern", "--default-path"]
        ).freeze

        # Options whose value may be left off, so the next word is theirs only unless it is an option.
        OPTIONAL_VALUE = %w[--fail-fast --profile --cov].freeze
        ARGUMENT_FILE = "@"
        DEFAULT_PATH = "--default-path"
        PATTERN_FLAGS = %w[--pattern -P].freeze
        PATTERN_OPTION = /\A(?:--pattern|--exclude-pattern|--default-path|-P)/
        IDS = /::.*\z|\[[\d:]+\]\z|(?::\d+)+\z/

        PYTEST_LOADED = %w[conftest.py __init__.py pytest.ini .pytest.ini pytest.toml .pytest.toml pyproject.toml
                           setup.cfg tox.ini].freeze
        # `test*.txt` is the doctest plugin's, on by default.
        PYTEST_COLLECTED = %w[test_*.py *_test.py test*.txt].freeze
        RSPEC_HELPERS = %w[spec_helper.rb rails_helper.rb].freeze
        RSPEC_CONFIGS = %w[.rspec .rspec-local].freeze
        SPEC = "spec"
        SUPPORT = "support"

        # @param cwd [String]
        # @param stat [Stat]
        # @param roots [Array<String>] the project root and any lease, the highest directory a config is looked for in
        # @param written [#written_under] what the lineage wrote deep under some directories and directly inside
        #   others; nil answers unknown
        def initialize(cwd:, stat:, roots:, written:)
          @cwd = cwd
          @stat = stat
          @roots = roots
          @written = written
          @config = RunnerConfig.new(stat:)
        end

        # @param program [String] one of {PROGRAMS}
        # @param args [Array<String>] the words after the program
        # @return [Array<String>, nil] the run files, absolute; nil when what it would load cannot be told
        def files(program, args)
          @crowded = false
          pytest = PYTEST.include?(program)
          parsed = parse(args, pytest ? PYTEST_OPTIONS : RSPEC_OPTIONS)
          return unless parsed

          operands, loads = parsed
          paths = operands.map { absolute(_1.sub(IDS, "")) }.select { exist?(_1) }.uniq
          around = both(pytest ? pytest_chain(paths) : [@cwd, File.join(@cwd, SPEC)])
          walked = collecting(operands, paths, pytest)
          settings = configuration(pytest, around)
          configured = settings && configured_loads(pytest, walked, settings)
          hits = configured && written_hits(walked, around, pytest, custom?(pytest, settings))
          hits && named(program, paths, [*configured, *loads], hits)
        end

        # @param program [String] one of {PROGRAMS}
        # @param args [Array<String>]
        # @return [Boolean] whether {#files} is nil because the lineage would have listed too many entries,
        #   rather than because of a word it cannot read
        def crowded?(program, args)
          files(program, args)
          @crowded
        end

        private

        # @return [Array(Array<String>, Array<String>), nil] the operands and the values of the options that load code
        def parse(args, table)
          operands = []
          loads = []
          pending = args.dup
          while (word = pending.shift)
            return operands.concat(pending) && [operands, loads] if word == "--"
            return if word.start_with?(ARGUMENT_FILE)

            if word.start_with?("-") && word != "-"
              return unless option?(word, pending, table, loads)
            else
              operands << word
            end
          end
          [operands, loads]
        end

        # @return [Boolean] false when the option is one it does not read
        def option?(word, pending, table, loads)
          return true if table.flags.include?(word) || word.match?(table.clusters)

          name, attached = split(word, table)
          return !attached.nil? && OPTIONAL_VALUE.include?(name) unless taking?(name, table)

          valued?(name, attached, pending, table, loads)
        end

        def taking?(name, table) = table.load.include?(name) || table.valued.include?(name)

        def valued?(name, attached, pending, table, loads)
          optional = OPTIONAL_VALUE.include?(name)
          value = attached || (pending.shift unless optional && pending.first.to_s.start_with?("-"))
          loads << value if value && table.load.include?(name)
          optional || !value.nil?
        end

        # `--name=value`, or `-Xvalue` for an option that takes one.
        def split(word, table)
          return word.split("=", 2) if word.start_with?("--")

          short = word[0, 2]
          return [word, nil] unless table.load.include?(short) || table.valued.include?(short)

          [short, word[2..].delete_prefix("=").then { _1.empty? ? nil : _1 }]
        end

        # Plugins and required files, as the paths they would load from the cwd.
        def loaded(program, loads)
          return [] if loads.empty?

          candidates = loads.flat_map { |name| PYTEST.include?(program) ? modules(name) : required(name) }
          candidates.select { exist?(_1) }
        end

        def modules(name)
          return [] if name.start_with?("no:")

          parts = name.split(".")
          parts.each_index.flat_map do |at|
            stem = absolute(parts.take(at + 1).join("/"))
            at == parts.size - 1 ? ["#{stem}.py", File.join(stem, "__init__.py")] : [File.join(stem, "__init__.py")]
          end
        end

        def required(name)
          [name, *[@cwd, File.join(@cwd, "lib"), File.join(@cwd, SPEC)].map { File.expand_path("#{name}.rb", _1) }]
            .map { absolute(_1) }
        end

        # The directories pytest reads conftest.py and its config from: up from the cwd and from each operand.
        def pytest_chain(paths)
          [@cwd, *paths.map { directory?(_1) ? _1 : File.dirname(_1) }].flat_map { to_root(_1) }.uniq
        end

        def to_root(directory)
          root = @roots.find { directory == _1 || directory.start_with?("#{_1}/") }
          root.nil? || directory == root ? [directory] : [directory, *to_root(File.dirname(directory))]
        end

        def collecting(operands, paths, pytest)
          operands.any? ? both(paths.select { directory?(_1) }) : both([default_root(pytest)])
        end

        def named(program, paths, loads, hits)
          [*paths.reject { directory?(_1) }, *loaded(program, loads), *hits].uniq
        end

        # Whether a config changes where the runner looks, which a walk of the usual places would then miss.
        def moved?(pytest, walked, settings)
          pytest ? walked.any? && settings.norecursedirs : specs_moved?(settings.words)
        end

        # Whether a config changes which files are collected, so any written one of the language may be.
        def custom?(pytest, settings)
          pytest ? settings.python_files : settings.words.any? { _1.match?(PATTERN_OPTION) }
        end

        def default_root(pytest) = pytest ? @cwd : File.join(@cwd, SPEC)

        # Each as given and by its realpath, since a record names a file by the real one and a cwd may be a link.
        def both(directories) = directories.flat_map { [_1, @stat.real(_1)] }.uniq

        def configuration(pytest, around) = pytest ? @config.pytest(around) : @config.rspec(@cwd)

        # @return [Array<String>, nil] the values of the config's options that load code; nil when it holds one
        #   that cannot be read, or an operand, which would change what is collected
        def configured_loads(pytest, walked, settings)
          parsed = parse(settings.words, pytest ? PYTEST_CONFIG_OPTIONS : RSPEC_CONFIG_OPTIONS)
          parsed.last if parsed&.first&.empty? && !moved?(pytest, walked, settings)
        end

        # @return [Array<String>, nil] nil when the lineage cannot say what it wrote
        def written_hits(collecting, around, pytest, custom)
          hits_in(collecting, around, pytest, custom)
        rescue Tree::Exceeded
          @crowded = true
          nil
        end

        def hits_in(collecting, around, pytest, custom)
          wrote = @written.written_under([*collecting, *support], around, pytest ? Tree::Skips::PYTEST : Tree::Skips::RSPEC)
          return unless wrote

          wrote.select do |path|
            pytest ? pytest_hit?(path, collecting, around, custom) : rspec_hit?(path, collecting, around, custom)
          end
        end

        def pytest_hit?(path, collecting, around, custom)
          name = File.basename(path)
          (around.include?(File.dirname(path)) && PYTEST_LOADED.include?(name)) ||
            (under_any?(path, collecting) && (collected?(name, PYTEST_COLLECTED) || PYTEST_LOADED.include?(name) ||
                                              (custom && name.end_with?(".py"))))
        end

        def rspec_hit?(path, collecting, around, custom)
          name = File.basename(path)
          (around.include?(File.dirname(path)) && (RSPEC_HELPERS + RSPEC_CONFIGS).include?(name)) ||
            under_any?(path, support) ||
            (under_any?(path, collecting) && (name.end_with?("_spec.rb") || RSPEC_HELPERS.include?(name) ||
                                              (custom && name.end_with?(".rb"))))
        end

        def support = @support ||= both([File.join(@cwd, SPEC, SUPPORT)])

        def collected?(name, patterns) = patterns.any? { File.fnmatch(_1, name) }

        # A default path, or a pattern that does not stay under `**`, names files outside the usual `spec`.
        def specs_moved?(words)
          words.any? { _1 == DEFAULT_PATH || _1.start_with?("#{DEFAULT_PATH}=") } ||
            patterns_in(words).any? { |value| !beneath?(value) }
        end

        # @return [Array<String>] the values of `--pattern` and `-P`, whether attached or the next word
        def patterns_in(words)
          words.each_with_index.filter_map do |word, at|
            if PATTERN_FLAGS.include?(word) then words[at + 1].to_s
            elsif word.start_with?("--pattern=") then word.delete_prefix("--pattern=")
            elsif word.start_with?("-P") && !word.start_with?("--") then word.delete_prefix("-P")
            end
          end
        end

        # Every comma-separated piece, relative to the spec directory, begins at `**` and goes nowhere else.
        def beneath?(value)
          value.split(",").map(&:strip).all? do |piece|
            piece.start_with?("**") && !piece.include?("..") && !piece.include?("{")
          end
        end

        def under_any?(path, directories) = directories.any? { under?(path, _1) }

        def under?(path, directory) = path == directory || path.start_with?("#{directory}/")

        def absolute(path) = File.absolute_path(path, @cwd)

        def directory?(path) = @stat.directory?(path)

        def exist?(path)
          @stat.lstat(path)
          true
        rescue SystemCallError
          false
        end
      end
    end
  end
end
