# frozen_string_literal: true

module Lain
  module Sandbox
    class Pinning
      # Where the mounts of 1 argv land. Each directory is asked about once, however many mounts are in it.
      class Real
        # @param facts [#symlink?, #readlink, #exist?]
        def initialize(facts)
          @facts = facts
          @plain = { File::SEPARATOR => true }
          @masked = []
        end

        # @return [Array<String>] each destination of what is the sandbox's own that a link is on the way to, or is
        attr_reader :masked

        # @param mount [Mount]
        # @return [Mount] itself where no path of it meets a link
        def land(mount)
          dest = landing(mount.dest)
          source = mount.source && landing(mount.source)
          return mount if dest.equal?(mount.dest) && source.equal?(mount.source)

          @masked << mount.spelled.dest if mount.kind == :own
          mount.at(dest, source)
        end

        private

        def landing(path)
          return path if !Steps.unclean?(path) && plain?(path)

          walk = Landing.walk(path, facts: @facts)
          Landing.lexical(File.join(walk.path, *walk.tail))
        end

        def plain?(path)
          @plain.fetch(path) { @plain[path] = plain?(Steps.above(path)) && !@facts.symlink?(path) }
        end
      end
    end
  end
end
