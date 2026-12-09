# frozen_string_literal: true

module Lain
  module Shell
    class Executable
      class RunFiles
        # The virtualenvs a uv or poetry stage runs its program from or builds. Both put a virtualenv's bin/ first on
        # PATH, so a program they run is looked for there before anywhere.
        class Venvs
          VENV = ".venv"
          BIN = "bin"
          # uv reads VIRTUAL_ENV under --active, and outside a project without it; poetry whenever it is set.
          ACTIVE = %w[VIRTUAL_ENV CONDA_PREFIX].freeze
          PROJECT_ENVIRONMENT = "UV_PROJECT_ENVIRONMENT"
          BUILDS = { "uv" => %w[sync venv], "poetry" => %w[install] }.freeze
          UV_VENV = "venv"
          POETRY = "poetry"
          # Where poetry keeps a project's virtualenv when the project holds none, one directory per project.
          CACHES = [%w[POETRY_CACHE_DIR], %w[XDG_CACHE_HOME pypoetry], %w[HOME .cache pypoetry],
                    %w[HOME Library Caches pypoetry]].freeze
          VIRTUALENVS = "virtualenvs"
          # Its config can move the virtualenvs or the cache they sit in, and its TOML is not parsed here.
          MOVES = /\b(?:path|cache-dir)\b/
          CONFIG = "poetry.toml"
          CONFIGS = [%w[POETRY_CONFIG_DIR config.toml], %w[XDG_CONFIG_HOME pypoetry config.toml],
                     %w[HOME .config pypoetry config.toml]].freeze

          # @param cwd [String] where the stage runs
          # @param stat [Stat]
          # @param directories [Array<String>] the cwd and each directory above it, up to the project root
          def initialize(cwd:, stat:, directories:)
            @cwd = cwd
            @stat = stat
            @directories = directories
          end

          # @param argv [Array<String>] one stage
          # @return [Boolean] whether it is a `uv sync`, `uv venv` or `poetry install` stage, wrapped by nothing
          def build?(argv) = !build_words(argv).nil?

          # @param argv [Array<String>] one stage
          # @param env [Hash{String=>String}] what the stage inherits
          # @return [Array<String>] absolute; each virtualenv a `uv sync`, `uv venv` or `poetry install` stage could
          #   build, existing or not; none for any other stage, a wrapped one included
          def built(argv, env)
            words = build_words(argv)
            words ? [*of(Programs.canonical(File.basename(argv.first)), env), *operands(words)] : []
          end

          # @param argv [Array<String>] one stage, wrappers not yet peeled
          # @param env [Hash{String=>String}] what the stage inherits
          # @return [Boolean] false for `poetry run` under a config that can move its virtualenv
          def placed?(argv, env)
            peel = Resolver::Peel.of(argv, env)
            return true unless peel&.command&.any?
            return placed?(peel.command, peel.env) unless peel.outcome == :hidden_env

            Programs.canonical(File.basename(argv.first.to_s)) != POETRY || configs(env).none? { moves?(_1) }
          end

          # @param argv [Array<String>] a uv or poetry stage
          # @param env [Hash{String=>String}]
          # @return [Array<String>] absolute; the program it runs, in each virtualenv that holds it
          def programs(argv, env)
            peel = Resolver::Peel.of(argv, env)
            name = peel.command.first if peel&.outcome == :hidden_env
            return [] if name.nil? || name.include?("/")

            of(Programs.canonical(File.basename(argv.first)), peel.env)
              .map { File.join(_1, BIN, name) }.select { exist?(_1) }
          end

          # Both ask the environment's interpreter what it is before most subcommands, so it runs even without `run`.
          #
          # @param program [String] uv or poetry
          # @param env [Hash{String=>String}]
          # @return [Array<String>] absolute; each python in each virtualenv it could use
          def interpreters(program, env)
            bins = of(program, env).map { File.join(_1, BIN) }
            bins.flat_map { |bin| children(bin).grep(/\Apython/).map { File.join(bin, _1) } }
          end

          private

          def of(program, env)
            [*@directories.map { File.join(_1, VENV) }, *active(env), *project_environments(env),
             *(cache(env) if program == POETRY)].uniq
          end

          def active(env) = env.values_at(*ACTIVE).reject { _1.to_s.empty? }.map { File.absolute_path(_1, @cwd) }

          def project_environments(env)
            value = env[PROJECT_ENVIRONMENT].to_s
            return [] if value.empty?

            value.start_with?("/") ? [value] : @directories.map { File.join(_1, value) }
          end

          def cache(env)
            directories = under(env, CACHES).map { File.join(_1, VIRTUALENVS) }
            directories.flat_map { |directory| children(directory).map { File.join(directory, _1) } }
          end

          def configs(env)
            [*@directories.map { File.join(_1, CONFIG) }, *under(env, CONFIGS)].select { exist?(_1) }
          end

          def moves?(path)
            File.read(path).match?(MOVES)
          rescue SystemCallError
            true
          end

          def under(env, spellings)
            spellings.filter_map { |name, *rest| File.join(env[name], *rest) unless env[name].to_s.empty? }
          end

          def build_words(argv)
            program = Programs.canonical(File.basename(argv.first.to_s))
            words = Resolver::Peel::LAUNCHERS[program]&.rest(argv.drop(1))
            words if words && BUILDS.fetch(program).include?(words.first)
          end

          # `uv venv` takes the directory to build as its operand; a word an option took is only one more candidate.
          def operands(words)
            return [] unless words.first == UV_VENV

            words.drop(1).reject { _1.start_with?("-") }.map { File.absolute_path(_1, @cwd) }
          end

          def exist?(path)
            @stat.lstat(path)
            true
          rescue SystemCallError
            false
          end

          def children(directory)
            @stat.children(directory)
          rescue SystemCallError
            []
          end
        end
      end
    end
  end
end
