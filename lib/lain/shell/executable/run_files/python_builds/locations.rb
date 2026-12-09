# frozen_string_literal: true

module Lain
  module Shell
    class Executable
      class RunFiles
        class PythonBuilds
          # Where a uv setting or a PEP 508 requirement points. Every string of a settings table is read, whatever
          # its key, because a key uv adds next release would otherwise be a path nobody listed.
          module Locations
            REMOTE = %r{\A[a-z][a-z0-9+.-]*://}i
            FILE_URL = %r{\Afile:(?://(?:localhost)?)?}i
            SCHEME = /\A[a-z][a-z0-9+.-]*:/i
            # The only separator PEP 508 allows before a URL; a name cannot hold one.
            REFERENCE = /@\s*([^\s;]+)/
            NAME = /\A[\w.-]+(?:\[[^\]]*\])?\s*(?:[<>=!~(][^@]*)?\z/
            PROJECT_ROOT = "${PROJECT_ROOT}"
            PATH_KEY = "path"
            # A local one can hold a source archive uv builds, which no project file names.
            INDEX_KEYS = %w[find-links index-url extra-index-url default-index url].freeze
            # A local repository can hold code a run wrote, whatever the layer the setting sits in.
            GIT_KEY = "git"
            LOCAL_GIT = /\Agit\+file:/i

            # An index is a name, an `=`, then its location, and a setting can hold several.
            #
            # @param value [String]
            # @return [Boolean] whether any location in it is a path or a file URL
            def self.local?(value)
              value.split(/[\s,]+/).any? do |part|
                location = part.sub(%r{\A[^=\s/:]+=}, "")
                location.match?(/\Afile:/i) || !location.match?(REMOTE)
              end
            end

            # @param directory [String] what a relative path resolves against
            # @param requirement [String]
            # @return [String, nil] absolute; nil for a requirement that names no local path
            def self.reference(directory, requirement)
              raise Unreadable unless requirement.is_a?(String)

              target = requirement[REFERENCE, 1]
              raise Unreadable if target&.match?(LOCAL_GIT)

              location = target.sub(FILE_URL, "") if target&.match?(FILE_URL)
              location ||= target unless target.nil? || target.match?(SCHEME)
              location && File.absolute_path(
                location.sub("/#{PROJECT_ROOT}", directory).sub(PROJECT_ROOT, directory), directory
              )
            end

            # @param node [Hash, Array, String, Object, nil] a settings table, or part of one
            # @param directory [String] what a relative path resolves against
            # @param key [String, nil] the key the node sits under
            # @param indexes [Boolean] whether a local index or find-links is read as unknown, which is so only in
            #   the config uv takes its settings from; the project data beside it is read wherever it sits
            # @return [Array<String>] absolute; every local project or archive a string in it names
            def self.settings(node, directory, key = nil, indexes: true)
              case node
              when Hash then node.flat_map { |name, value| settings(value, directory, name, indexes:) }
              when Array then node.flat_map { settings(_1, directory, key, indexes:) }
              when String then strings(node, directory, key, indexes)
              else raise Unreadable if key == PATH_KEY

                   []
              end
            end

            def self.strings(value, directory, key, indexes)
              raise Unreadable if key == GIT_KEY && local?(value)
              raise Unreadable if indexes && INDEX_KEYS.include?(key) && local?(value)
              return [File.absolute_path(value, directory)] if key == PATH_KEY

              path = value.match?(FILE_URL) ? reference(directory, "x @ #{value}") : named(directory, value)
              path ? [path] : []
            end

            def self.named(directory, value)
              name, target = value.split("@", 2)
              reference(directory, value) if target && name.match?(NAME)
            end
            private_class_method :strings, :named
          end
        end
      end
    end
  end
end
