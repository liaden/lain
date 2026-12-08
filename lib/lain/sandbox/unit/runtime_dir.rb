# frozen_string_literal: true

require "fileutils"
require "securerandom"

module Lain
  module Sandbox
    class Unit
      # The unit's own directory, started first and stopped last.
      class RuntimeDir
        # sun_path holds 108 bytes, its NUL included; a socket's name beneath the directory is given this many,
        # its separator included.
        SUN_PATH = 107
        SOCKET = 33
        TOO_LONG = "the sandbox's runtime directory %<path>s is too long for a socket beneath it " \
                   "(%<size>d bytes, and at most %<most>d fit); set XDG_RUNTIME_DIR to a shorter directory of yours"
        NOT_OURS = "%<path>s is not yours or not a directory, so the sandbox keeps no socket beneath it"
        UNMADE = "cannot make the sandbox's runtime directory %<path>s: %<reason>s"
        # What `Paths#runtime_dir` answers with no XDG_RUNTIME_DIR: a directory any user could make first.
        SHARED = "/tmp/lain"

        # @param paths [Paths]
        # @return [RuntimeDir] under the user's runtime dir, or lain's state dir where there is none
        def self.for(paths)
          shared = paths.runtime_dir == SHARED
          new(File.join(shared ? paths.state_home : paths.runtime_dir, "sandbox", SecureRandom.hex(4)), bounded: shared)
        end

        # @return [String]
        attr_reader :path

        # @return [RuntimeDir] another beside this one, under the same limit
        def sibling = self.class.new(File.join(File.dirname(path), SecureRandom.hex(4)), bounded: @bounded)

        # @param path [String] absolute
        # @param bounded [Boolean] whether a path too long for a socket is refused
        def initialize(path, bounded: false)
          @path = path
          @bounded = bounded
        end

        # @return [void]
        # @raise [Error] when the directory cannot be made, or one above it is another user's
        def start = made { Dir.mkdir(path, 0o700) }

        # Makes the directory again after something removed it, as a started one is not made twice.
        #
        # @return [void]
        # @raise [Error] as {#start}, and when what is at the path is no directory
        def remake = made { Dir.mkdir(path, 0o700) unless File.directory?(path) }

        # @return [void]
        def stop
          FileUtils.rm_r(path)
        rescue Errno::ENOENT
          nil
        end

        private

        def made
          refuse_long
          FileUtils.mkdir_p(File.dirname(path), mode: 0o700)
          [lain, parent].each { refuse_foreign(_1) }
          File.chmod(0o700, parent)
          yield
        rescue SystemCallError => e
          raise Error, format(UNMADE, path:, reason: Error.reason_of(e))
        end

        def parent = File.dirname(path)

        def lain = File.dirname(parent)

        def refuse_long
          most = SUN_PATH - SOCKET
          raise Error, format(TOO_LONG, path:, size: path.bytesize, most:) if @bounded && path.bytesize > most
        end

        def refuse_foreign(dir)
          stat = File.lstat(dir)
          raise Error, format(NOT_OURS, path: dir) unless stat.directory? && stat.uid == Process.euid
        end
      end
    end
  end
end
