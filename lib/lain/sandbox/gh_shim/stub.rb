# frozen_string_literal: true

module Lain
  module Sandbox
    class GhShim
      # The `gh` file the sandbox sees: `stub.sh` with the shim's port in it, made in the unit's directory because
      # the port is a setting of the shim, and a file in the repo cannot hold it for every build.
      class Stub
        TEMPLATE = File.join(__dir__, "stub.sh")
        MARK = "__PORT__"
        NAME = "gh-stub"

        # @param dir [#call] answers the directory the file sits in, read at each {#write}
        # @param port [Integer] the port the stub dials inside the sandbox
        def initialize(dir:, port:)
          @dir = dir
          @port = port
        end

        # @return [String] where the file is, made or not
        def path = File.join(@dir.call, NAME)

        # Replaced whole, so a call already holding the old file never reads half of the new.
        #
        # @return [String] the path
        def write
          AtomicFile.write(path, File.read(TEMPLATE).gsub(MARK, @port.to_s), mode: 0o755)
          path
        end
      end
    end
  end
end
