# frozen_string_literal: true

module Lain
  module Shell
    class Executable
      # The bin entries a call's `uv sync`, `uv venv` or `poetry install` made or changed, told apart by
      # inode and ctime taken before and after it. They count as built rather than written, so a launcher may run
      # them unattended. The snapshot cannot tell writers apart: whatever lands in those directories while the call
      # runs is credited to it. So only a call made of build stages alone is snapshotted, since a stage beside them,
      # a write it names or a part it cannot read could write into the venv under the build's name. A stage an
      # earlier call left running could too, and {Fresh} reads every build after one as a write. A project whose
      # own code the build runs, through an in-tree backend, a workspace member or a path source, is not
      # snapshotted. What another agent writes into the venv during the build is still credited to it.
      class VenvBuilds
        BIN = RunFiles::Venvs::BIN
        # A call knows no project root, so a venv is looked for in every directory above it.
        ROOTS = ["/"].freeze
        PYPROJECT = "pyproject.toml"
        # A source that points into the tree, rather than at an index, git or a URL.
        LOCAL_SOURCE = %w[path workspace].freeze

        # A call that is not builds alone answers this, so what it put in a venv stays written.
        module None
          # @return [Array]
          def self.records(**) = []
        end

        # @param parse [Parse::Result] the call's command
        # @param cwd [String] where it runs
        # @param home [String, nil] what a `~` in it names
        # @param named [Named] the paths the call names
        # @yieldreturn [Hash{String=>String}] what its stages inherit, asked only of a call of builds alone
        # @return [VenvBuilds, None] snapshotted now, before the call runs
        def self.before(parse, cwd:, home:, named:)
          return None if named.opaque? || named.written.any?

          placed = Named.stages(parse, cwd:, home:)
          placed&.any? && placed.all? { |argv, directory| builds?(argv, directory) } ? new(placed, env: yield) : None
        end

        def self.builds?(argv, directory)
          RunFiles.new(cwd: directory, stat: Stat.new).venvs.build?(argv) &&
            upward(directory).none? { runs_own_code?(File.join(_1, PYPROJECT)) }
        end

        # A workspace's root can sit above the member a build runs in.
        def self.upward(directory) = directory == "/" ? [directory] : [directory, *upward(File.dirname(directory))]

        def self.runs_own_code?(path)
          tree = Ext::Toml.parse(File.read(path))
          !tree.dig("build-system", "backend-path").nil? || !tree.dig("tool", "uv", "workspace").nil? ||
            local_sources?(tree.dig("tool", "uv", "sources"))
        rescue Errno::ENOENT
          false
        rescue StandardError
          true
        end

        def self.local_sources?(sources)
          return false if sources.nil?
          return true unless sources.is_a?(Hash)

          sources.values.flat_map { _1.is_a?(Array) ? _1 : [_1] }
                 .any? { !_1.is_a?(Hash) || _1.keys.intersect?(LOCAL_SOURCE) }
        end
        private_class_method :builds?, :upward, :runs_own_code?, :local_sources?

        # @param placed [Array<Array(Array<String>, String)>] each stage's words and the directory it runs in
        # @param env [Hash{String=>String}]
        # @param stat [Stat]
        def initialize(placed, env:, stat: Stat.new)
          @placed = placed
          @env = env
          @stat = stat
          @directories = directories
          @before = identities(@directories)
        end

        # A directory a stage names only once it exists, such as poetry's per-project cache, is looked for again.
        #
        # @param tool_use_id [String] the call that ran
        # @return [Array<Telemetry::VenvBuilt>] one per entry, by each spelling a resolver reads it under
        def records(tool_use_id:)
          changed = identities(@directories | directories).reject { |path, identity| @before[path] == identity }
          changed.map { |path, (_, ctime)| Telemetry::VenvBuilt.new(tool_use_id:, path:, ctime:) }
        end

        private

        def directories
          @placed.flat_map do |argv, directory|
            RunFiles.new(cwd: directory, stat: @stat, roots: ROOTS).venvs.built(argv, @env)
          end.uniq
        end

        def identities(directories)
          directories.flat_map { |directory| entries(File.join(directory, BIN)) }.uniq
                     .filter_map { |path| identity(path)&.then { [path, _1] } }.to_h
        end

        # The bin directory as written and as the disk resolves it, since a resolver checks both.
        def entries(bin)
          names = @stat.children(bin)
          [bin, @stat.real(bin)].uniq.product(names).map { File.join(*_1) }
        rescue SystemCallError
          []
        end

        def identity(path)
          stat = @stat.lstat(path)
          [stat.ino, Fresh.nanoseconds(stat.ctime)]
        rescue SystemCallError
          nil
        end
      end
    end
  end
end
