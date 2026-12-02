# frozen_string_literal: true

module Lain
  module Sandbox
    class Pinning
      # The disk as 1 judgement reads it, each path looked at once: it is all 1 moment.
      class Seen
        def initialize
          @stats = {}
        end

        # @param path [String]
        # @return [Boolean]
        def symlink?(path) = at(path).then { _1.is_a?(File::Stat) && _1.symlink? }

        # @param path [String]
        # @return [Boolean]
        def exist?(path) = at(path).then { _1.is_a?(File::Stat) && (!_1.symlink? || File.exist?(path)) }

        # @return [String] its bytes, as every path here is: a target of another encoding could not be joined to one
        def readlink(path) = File.readlink(path).b

        # @return [File::Stat, Integer] what is there, with no link followed, or the errno that says why not
        def at(path)
          @stats[path] ||= begin
            File.lstat(path)
          rescue SystemCallError => e
            e.errno
          end
        end
      end
    end
  end
end
