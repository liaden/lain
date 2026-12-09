# frozen_string_literal: true

module Lain
  module Shell
    class Executable
      class RunFiles
        class PythonBuilds
          # The directories whose pyproject uv reads for a call made in one directory: the project it finds and the
          # workspace root over it. Any other parent is never read, so what it names is not built.
          #
          # The walk goes to the top of the filesystem and only reads: where the project root sits decides what a
          # run may write, never which pyproject is the project's. One instance is one call, so each pyproject is
          # parsed once.
          class Workspace
            include Tables

            PROJECT_TABLES = [%w[project], %w[tool uv workspace], %w[tool poetry]].freeze
            WORKSPACE = %w[tool uv workspace].freeze
            private_constant :PROJECT_TABLES, :WORKSPACE

            # @param stat [Stat]
            def initialize(stat:)
              @stat = stat
              @trees = Hash.new { |trees, directory| trees[directory] = read(directory) }
            end

            # @param directory [String] absolute; where the stage runs
            # @return [Array<String>] the project's directory, then the workspace root's when it is another; the
            #   directory itself when no project is above it
            # @raise [Unreadable] a pyproject on the way, or a members or exclude glob, that cannot be read to the end
            def of(directory)
              project = ancestors(directory).find { project?(_1) } || directory
              root = workspace_root(project)
              root && covers?(root, project) ? [project, root].uniq : [project]
            end

            private

            def ancestors(directory)
              parent = File.dirname(directory)
              directory == parent ? [directory] : [directory, *ancestors(parent)]
            end

            def project?(directory) = PROJECT_TABLES.any? { !lookup(@trees[directory], *_1).nil? }

            def workspace?(directory) = !lookup(@trees[directory], *WORKSPACE).nil?

            # uv stops at the first workspace root over the project, and at a project of another kind before one.
            def workspace_root(project)
              above = ancestors(project)
              stop = above.find { |directory| workspace?(directory) || own_project?(directory, project) }
              stop if stop && workspace?(stop)
            end

            def own_project?(directory, project) = directory != project && !lookup(@trees[directory], "project").nil?

            def covers?(root, project)
              spec = lookup(@trees[root], *WORKSPACE)
              raise Unreadable unless spec.is_a?(Hash)

              places = [[root, project], [@stat.real(root), @stat.real(project)]]
              listed = places.any? { |base, path| matches?(globs(spec["members"]), base, path) }
              listed && !places.all? { |base, path| matches?(globs(spec["exclude"]), base, path) }
            end

            # Without a separator rule, as uv matches them: a star runs across directories.
            def matches?(patterns, base, path)
              patterns.any? { File.fnmatch?(File.absolute_path(_1, escaped(base)), path, File::FNM_DOTMATCH) }
            end

            # A root named `ws[1]` is that text, not a class.
            def escaped(path) = path.gsub(/[\[\]\\*?{}]/) { "\\#{_1}" }

            def read(directory)
              path = File.join(directory, PYPROJECT)
              file?(path) ? Ext::Toml.parse(File.read(path)) : {}
            end

            def file?(path)
              @stat.lstat(path)
              !@stat.directory?(path)
            rescue SystemCallError
              false
            end
          end
        end
      end
    end
  end
end
