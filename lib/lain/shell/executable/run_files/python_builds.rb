# frozen_string_literal: true

module Lain
  module Shell
    class Executable
      class RunFiles
        # The code a uv or poetry call builds before it runs anything, beyond the project's own pyproject: an in-tree
        # backend, each workspace member, each path source or dependency, each PEP 508 direct reference, and
        # poetry's build script. A run that wrote one has it run unattended, so each is a run file. Whatever cannot
        # be read to the end is nil, since a file left out is the unsafe direction.
        class PythonBuilds
          include Tables

          # A release can add a subcommand that builds, so only a listed one is taken for inert.
          INERT = {
            "uv" => %w[auth init format audit python venv cache self publish generate-shell-completion help],
            "poetry" => %w[about cache check config help list new init search show source env completions]
          }.freeze
          INERT_UNDER = {
            %w[uv pip] => %w[uninstall freeze list show tree check], %w[uv tool] => %w[list uninstall update-shell dir]
          }.freeze
          UV = "uv"
          UVX = "uvx"
          # uvx is `uv tool run`, with its options after the tool, which the launcher's own do not cover.
          UV_TOOL_RUN = %w[tool run].freeze
          # What `run` hands on is the stage's other program, not a path to build.
          NO_OPERANDS = %w[run].freeze
          # A requirements file can name any path (`-e ../m`), and its lines are not read here. Not for `run`, whose
          # own program takes flags of the same spelling.
          REQUIREMENT_FILES = /\A(?:-[rc]|--(?:requirements?|constraints?|with-requirements?|overrides?|
                                              build-constraints?|script)(?:=|\z))/x
          FILE_READERS = %w[sync compile].freeze
          # They move the project the tool reads, or name a requirements file, so the cwd's is not all that is built.
          SETTINGS = [*Resolver::Peel::UV_SETTINGS, *Resolver::Peel::POETRY_SETTINGS, "UV_OVERRIDE", "UV_CONSTRAINT",
                      "UV_BUILD_CONSTRAINT"].freeze
          # A local index or find-links directory can hold a source archive uv builds.
          INDEX_SETTINGS = %w[UV_FIND_LINKS UV_INDEX UV_INDEX_URL UV_EXTRA_INDEX_URL UV_DEFAULT_INDEX].freeze
          INDEX_OPTION = /\A(?:--(?:find-links|index|index-url|extra-index-url|default-index)|-[fi])(?:=(.*))?\z|
                          \A-[fi](.+)\z/x
          CONFIG = "uv.toml"
          CONFIG_OPTION = "--config-file"
          NO_CONFIG = "--no-config"
          SYSTEM_CONFIG = "/etc/uv/uv.toml"
          DEFAULT_CONFIG_DIRS = "/etc/xdg"
          # Walking a tree this large would cost more than the reading is worth, and a venv is not a backend.
          LIMIT = 10_000
          Walk = Struct.new(:found, :seen, :visited)
          private_constant :Walk
          IMPORTABLE = /\.(?:py|pyc|so)\z/
          SOURCE_FILES = [PYPROJECT, "setup.py", "setup.cfg"].freeze
          REQUIREMENTS = [%w[project dependencies], %w[build-system requires]].freeze
          REQUIREMENT_TABLES = [%w[project optional-dependencies], %w[dependency-groups]].freeze

          class Unreadable < StandardError
          end
          private_constant :Unreadable
          # A path with a null byte raises where a missing one does not.
          UNREADING = [Unreadable, SystemCallError, Ext::Toml::Invalid, ArgumentError].freeze
          private_constant :UNREADING

          # @param stat [Stat]
          def initialize(stat:)
            @stat = stat
          end

          # @param argv [Array<String>] one stage
          # @param directories [Array<String>] the cwd and each directory above it, up to the project root, which
          #   is as far as a uv config is looked for; the project and workspace are looked for to the top
          # @param env [Hash{String=>String}] what the stage inherits
          # @return [Array<String>, nil] absolute; none for a stage that builds nothing; nil when the project it
          #   builds cannot be told or read to the end
          def of(argv, directories, env = {})
            program = Programs.canonical(File.basename(argv.first.to_s))
            tool = program == UVX ? UV : program
            return [] unless INERT.key?(tool)

            words = program == UVX ? [*UV_TOOL_RUN, *argv.drop(1)] : Resolver::Peel::LAUNCHERS.fetch(tool).rest(argv.drop(1))
            return [] if words && inert?(tool, words)
            return unless words && readable?(words, env)

            files(directories, words, env, scope(argv, env, tool))
          end

          private

          def files(directories, words, env, scope)
            found = []
            seen = []
            roots = Workspace.new(stat: @stat).of(directories.first)
            nearest = nearest_configs(directories, roots)
            configs(scope, env, words, directories, nearest).each { config(_1, found, seen) }
            roots.each { project(_1, found, seen, settings: nearest.include?(_1)) }
            (nearest - roots).each { refuse_local_index(_1) }
            operands(words, directories.first).each { adopt(_1, SOURCE_FILES, found, seen) }
            found.uniq
          rescue *UNREADING
            nil
          end

          # uv reads its config from the project or workspace root, or from where it runs, and which one is not the
          # same for every command; reading both only finds more local sources, so a call holds on either.
          def nearest_configs(directories, roots)
            start = directories.include?(roots.last) ? directories.drop_while { _1 != roots.last } : [roots.last]
            [directories, start].uniq.filter_map { |chain| chain.find { config_here?(_1) } }.uniq
          end

          def config_here?(directory)
            pyproject = File.join(directory, PYPROJECT)
            exist?(File.join(directory, CONFIG)) || (exist?(pyproject) && !lookup(parse(pyproject), "tool", "uv").nil?)
          end

          def parse(path) = Ext::Toml.parse(File.read(path))

          # A local index in a nearest config can hold an archive uv builds, in a pyproject that is no project.
          def refuse_local_index(directory)
            path = File.join(directory, PYPROJECT)
            Locations.settings(lookup(parse(path), "tool", "uv"), directory) if exist?(path)
          end

          # Every uv.toml uv would read for this call: the nearest config's, the one named, the user's and the
          # system's. `--no-config` drops the user's and the system's, as uv does.
          def configs(scope, env, words, directories, nearest)
            return [] if scope == :none

            own = [*nearest.map { File.join(_1, CONFIG) }, *named_configs(words, directories.first)]
            scope == :all ? [*own, *user_and_system_configs(env)] : own
          end

          # Poetry reads no uv.toml, and `--no-config` leaves only the project's own.
          def scope(argv, env, tool)
            return :none unless tool == UV

            argv.include?(NO_CONFIG) || !env["UV_NO_CONFIG"].to_s.empty? ? :project : :all
          end

          def named_configs(words, cwd)
            separate = words.each_cons(2).filter_map { |word, value| value if word == CONFIG_OPTION }
            attached = words.filter_map { _1.delete_prefix("#{CONFIG_OPTION}=") if _1.start_with?("#{CONFIG_OPTION}=") }
            [*separate, *attached].map { File.absolute_path(_1, cwd) }
          end

          def user_and_system_configs(env)
            home = env["HOME"].to_s.empty? ? nil : File.join(env["HOME"], ".config")
            user = env["XDG_CONFIG_HOME"].to_s.empty? ? home : env["XDG_CONFIG_HOME"]
            shared = env.fetch("XDG_CONFIG_DIRS", DEFAULT_CONFIG_DIRS).split(":").reject(&:empty?)
            [*user, *shared].map { File.join(_1, "uv", CONFIG) } << SYSTEM_CONFIG
          end

          def config(path, found, seen)
            return unless exist?(path)

            Locations.settings(parse(path), File.dirname(path)).each do |location|
              adopt(location, SOURCE_FILES, found, seen)
            end
          end

          def inert?(tool, words)
            under = INERT_UNDER[[tool, words.first]]
            return INERT.fetch(tool).include?(words.first) || words.empty? unless under

            under.include?(words.drop(1).find { !_1.start_with?("-") })
          end

          def readable?(words, env)
            return false if redirected?(env)

            words.first == "run" || !names_files?(words)
          end

          def redirected?(env)
            SETTINGS.any? { !env[_1].to_s.empty? } || INDEX_SETTINGS.any? { Locations.local?(env[_1].to_s) }
          end

          def names_files?(words)
            words.any? { _1.match?(REQUIREMENT_FILES) } || (words.first == "pip" && words.intersect?(FILE_READERS)) ||
              words.each_with_index.any? { |word, at| local_option?(word, words[at + 1]) }
          end

          def local_option?(word, following)
            match = word.match(INDEX_OPTION)
            match && Locations.local?(match[1] || match[2] || following.to_s)
          end

          def operands(words, cwd)
            return [] if NO_OPERANDS.include?(words.first)

            words.drop(1).map { _1.start_with?("-") ? _1.split("=", 2)[1] : _1 }.compact
                 .map { File.absolute_path(_1, cwd) }
          end

          def project(directory, found, seen, settings: true)
            seen << @stat.real(directory)
            path = File.join(directory, PYPROJECT)
            return unless exist?(path)

            tree = parse(path)
            uv_settings(directory, tree, found, seen, settings)
            found.push(*backend(directory, tree))
            members(directory, tree).each { adopt(_1, SOURCE_FILES, found, seen) }
            [*references(directory, tree), *poetry(directory, tree)].each { adopt(_1, SOURCE_FILES, found, seen) }
          end

          # A directory is read once per real path, so a cycle of sources ends.
          def adopt(path, names, found, seen)
            return found.push(path) if !@stat.directory?(path) && exist?(path)
            return if !@stat.directory?(path) || seen.include?(@stat.real(path))

            found.push(*names.map { File.join(path, _1) }.select { exist?(_1) })
            project(path, found, seen)
          end

          def uv_settings(directory, tree, found, seen, indexes)
            sources = lookup(tree, "tool", "uv", "sources")
            raise Unreadable unless sources.nil? || (sources.is_a?(Hash) && sources.values.all? { source?(_1) })

            Locations.settings(lookup(tree, "tool", "uv"), directory, indexes:).each do |location|
              adopt(location, SOURCE_FILES, found, seen)
            end
          end

          def source?(entry) = entry.is_a?(Hash) || (entry.is_a?(Array) && entry.all?(Hash))

          def backend(directory, tree)
            paths = lookup(tree, "build-system", "backend-path")
            return [] if paths.nil?
            raise Unreadable unless strings?(paths)

            paths.flat_map { python_files(File.absolute_path(_1, directory)) }
          end

          # A backend imports its siblings, and a directory without an __init__ is still importable.
          def python_files(directory)
            raise Unreadable unless @stat.directory?(directory)

            real = @stat.realpath(directory)
            walk = Walk.new([], Set.new, 0)
            importable(real, walk)
            walk.found
          end

          # A venv holds no module the backend imports by its own name, but its pyvenv.cfg is what makes it one,
          # so it is a run file. A link is followed once per real path, and one that leads nowhere is unknown.
          def importable(directory, walk)
            walk.seen << directory
            @stat.children(directory).each do |name|
              path = File.join(directory, name)
              target = @stat.lstat(path).symlink? ? @stat.realpath(path) : path
              visit(path, target, name, walk)
              raise Unreadable if (walk.visited += 1) > LIMIT
            end
          end

          def visit(path, target, name, walk)
            if @stat.directory?(target)
              descend(target, name, walk)
            elsif name.match?(IMPORTABLE)
              walk.found << path
            end
          end

          def descend(directory, name, walk)
            config = File.join(directory, "pyvenv.cfg")
            return if name.start_with?(".") || walk.seen.include?(directory)

            exist?(config) ? walk.found << config : importable(directory, walk)
          end

          def members(directory, tree)
            patterns = globs(lookup(tree, "tool", "uv", "workspace", "members"))
            patterns.flat_map { |pattern| Dir.glob(pattern, File::FNM_DOTMATCH, base: directory) }
                    .reject { %w[. ..].include?(File.basename(_1)) }
                    .map { File.absolute_path(_1, directory) }.select { @stat.directory?(_1) }
          end

          def entry_paths(directory, entry, keys)
            raise Unreadable unless entry.is_a?(Hash)

            paths = keys.filter_map { entry[_1] }
            raise Unreadable unless strings?(paths)

            paths.map { File.absolute_path(_1, directory) }
          end

          def references(directory, tree)
            lists = REQUIREMENTS.map { lookup(tree, *_1) }
            tables = REQUIREMENT_TABLES.map { lookup(tree, *_1) }
            raise Unreadable unless tables.all? { _1.nil? || _1.is_a?(Hash) }

            [*lists, *tables.flat_map { _1&.values }].compact.flat_map { requirements(directory, _1) }
          end

          # A dependency group may include another by name, which is a table.
          def requirements(directory, list)
            raise Unreadable unless list.is_a?(Array)

            list.grep_v(Hash).filter_map { Locations.reference(directory, _1) }
          end

          def poetry(directory, tree)
            poetry = lookup(tree, "tool", "poetry")
            return [] if poetry.nil?
            raise Unreadable unless poetry.is_a?(Hash)

            [*poetry_dependencies(directory, poetry), *poetry_build(directory, poetry)]
          end

          def poetry_dependencies(directory, poetry)
            groups = poetry["group"]
            raise Unreadable unless groups.nil? || groups.is_a?(Hash)

            tables = [poetry["dependencies"], poetry["dev-dependencies"], *groups&.values&.map { _1["dependencies"] }]
            tables.compact.flat_map do |table|
              raise Unreadable unless table.is_a?(Hash)

              table.values.grep_v(String).flat_map { _1.is_a?(Array) ? _1 : [_1] }
                   .flat_map { entry_paths(directory, _1, %w[path file]) }
            end
          end

          # The string form is the older spelling of the same key.
          def poetry_build(directory, poetry)
            build = poetry["build"]
            script = build.is_a?(Hash) ? build["script"] : build
            raise Unreadable unless script.nil? || script.is_a?(String)

            script ? [File.absolute_path(script, directory)] : []
          end

          def strings?(list) = list.is_a?(Array) && list.all?(String)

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
end
