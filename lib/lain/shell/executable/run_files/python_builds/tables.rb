# frozen_string_literal: true

module Lain
  module Shell
    class Executable
      class RunFiles
        class PythonBuilds
          # How a parsed pyproject is read, shared by what reads project data and what finds the project.
          module Tables
            PYPROJECT = "pyproject.toml"
            # The classes uv and Ruby match alike. Past these, a glob is unknown: uv reads `[^b]` as 2 characters,
            # lets `**/` match no directory, and takes `]` first in a class literally, where Ruby does none of that.
            PLAIN_CLASS = /\[!?(?:\w-\w|\w|\.)+\]/
            UNEXPANDABLE = /[{}\\\[\]]|\*\*/

            private

            def lookup(node, *keys)
              keys.inject(node) do |at, key|
                raise Unreadable unless at.nil? || at.is_a?(Hash)

                at&.fetch(key, nil)
              end
            end

            # @return [Array<String>] a members or exclude list; nil is none, and a list uv's globs would read
            #   differently from Ruby's is unknown
            def globs(list)
              return [] if list.nil?
              raise Unreadable unless list.is_a?(Array) && list.all?(String) && list.none? { unexpandable?(_1) }

              list
            end

            def exist?(path)
              @stat.lstat(path)
              true
            rescue SystemCallError
              false
            end

            def unexpandable?(glob) = glob.gsub(PLAIN_CLASS, "").match?(UNEXPANDABLE)
          end
        end
      end
    end
  end
end
