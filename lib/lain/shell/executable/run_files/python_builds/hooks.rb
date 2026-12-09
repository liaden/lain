# frozen_string_literal: true

module Lain
  module Shell
    class Executable
      class RunFiles
        class PythonBuilds
          # The project files a PyPI backend imports during a build, which a run can write although the backend is
          # not in the tree. Only a backend listed here is understood; any other, with no in-tree backend-path to
          # read, is unknown, because what it runs from the project cannot be told.
          class Hooks
            include Tables

            SETUPTOOLS = %w[setuptools.build_meta setuptools.build_meta:__legacy__].freeze
            HATCH = "hatchling.build"
            PDM = "pdm.backend"
            FLIT = "flit_core.buildapi"
            POETRY = "poetry.core.masonry.api"
            HATCH_DEFAULT = "hatch_build.py"
            PDM_DEFAULT = "pdm_build.py"
            SETUP = "setup.py"
            HATCH_CONFIGS = %w[hatch.toml .hatch.toml].freeze
            HATCH_HOOKS = [%w[tool hatch build hooks custom], %w[tool hatch metadata hooks custom]].freeze
            HATCH_TARGETS = %w[tool hatch build targets].freeze
            # Flit imports the module to read these, when pyproject leaves them dynamic.
            FLIT_IMPORTS = %w[version description].freeze
            SOURCE_ROOTS = [".", "src"].freeze
            private_constant :SETUPTOOLS, :HATCH, :PDM, :FLIT, :POETRY, :HATCH_DEFAULT, :PDM_DEFAULT, :SETUP,
                             :HATCH_CONFIGS, :HATCH_HOOKS, :HATCH_TARGETS, :FLIT_IMPORTS, :SOURCE_ROOTS

            # @param stat [Stat]
            def initialize(stat:)
              @stat = stat
            end

            # @param directory [String] what a relative hook path resolves against
            # @param tree [Hash] the directory's parsed pyproject
            # @return [Array<String>] absolute; the hook files that exist
            # @raise [Unreadable] a backend, hooks table, hook path or hatch config that cannot be read to the end
            def of(directory, tree)
              names(directory, tree).map { File.absolute_path(_1, directory) }.select { exist?(_1) }
            end

            private

            def names(directory, tree)
              backend = lookup(tree, "build-system", "build-backend")
              raise Unreadable unless backend.nil? || backend.is_a?(String)

              case backend
              when nil, *SETUPTOOLS then [SETUP]
              when HATCH then hatch(directory, tree)
              when PDM then pdm(tree)
              when FLIT then flit(tree)
              when POETRY then []
              else in_tree?(tree) ? [] : raise(Unreadable)
              end
            end

            # An in-tree backend's own files are counted by its backend-path.
            def in_tree?(tree) = !lookup(tree, "build-system", "backend-path").nil?

            # hatch.toml holds what pyproject holds under tool.hatch, and the two are merged.
            def hatch(directory, tree)
              trees = [tree, *HATCH_CONFIGS.map { File.join(directory, _1) }.select { exist?(_1) }.map do |path|
                { "tool" => { "hatch" => parse(path) } }
              end]
              trees.flat_map { hatch_hooks(_1) }
            end

            def hatch_hooks(tree)
              targets = lookup(tree, *HATCH_TARGETS)
              raise Unreadable unless targets.nil? || targets.is_a?(Hash)

              customs = HATCH_HOOKS.map { lookup(tree, *_1) }
              customs.concat((targets || {}).keys.map { lookup(targets, _1, "hooks", "custom") })
              [*customs.compact.map { hook_path(_1, HATCH_DEFAULT, "path") }, *builder(targets), *version_source(tree)]
            end

            def version_source(tree)
              version = lookup(tree, "tool", "hatch", "version")
              return [] if version.nil?
              raise Unreadable unless version.is_a?(Hash) && (version["source"].nil? || version["source"].is_a?(String))

              version["source"] == "custom" ? [hook_path(version, HATCH_DEFAULT, "path")] : []
            end

            def builder(targets)
              custom = targets&.fetch("custom", nil)
              custom.nil? ? [] : [hook_path(custom, HATCH_DEFAULT, "path")]
            end

            def pdm(tree)
              build = lookup(tree, "tool", "pdm", "build")
              raise Unreadable unless build.nil? || build.is_a?(Hash)

              script = build&.fetch("setup-script", nil)
              raise Unreadable unless script.nil? || script.is_a?(String)

              [hook_path(build || {}, PDM_DEFAULT, "custom-hook"), *script]
            end

            def flit(tree)
              dynamic = lookup(tree, "project", "dynamic")
              raise Unreadable unless dynamic.nil? || (dynamic.is_a?(Array) && dynamic.all?(String))
              return [] unless dynamic&.intersect?(FLIT_IMPORTS)

              flit_module(tree).flat_map { |name| SOURCE_ROOTS.flat_map { module_files(name, _1) } }
            end

            def module_files(name, root) = [File.join(root, "#{name}.py"), File.join(root, name, "__init__.py")]

            def flit_module(tree)
              name = lookup(tree, "tool", "flit", "module", "name") || lookup(tree, "project", "name")
              raise Unreadable unless name.is_a?(String)

              [name, name.tr("-", "_")].uniq
            end

            def hook_path(table, default, key)
              raise Unreadable unless table.is_a?(Hash)

              path = table.fetch(key, default)
              raise Unreadable unless path.is_a?(String)

              path
            end

            def parse(path) = Ext::Toml.parse(File.read(path))
          end
        end
      end
    end
  end
end
