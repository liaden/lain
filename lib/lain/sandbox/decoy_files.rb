# frozen_string_literal: true

module Lain
  module Sandbox
    # The bytes a masked file reads as, kept as files on the host to bind from, since a part's words carry no
    # descriptor to bind data from as the ladder's do. Named by the bytes' digest, and trusted only while the name is
    # a regular file holding them, so a link planted there is replaced and never bound. Each process makes a random
    # Rails decoy pair, so a file more than a day old is swept when the directory is first used: that is simpler than
    # deriving the pair, and a chat that outlives a sweep makes its file again at the next call.
    class DecoyFiles
      STALE = 24 * 60 * 60

      # @param dir [String] absolute; made on first use, and no call is shown it
      def initialize(dir:)
        @dir = dir
        @lock = Mutex.new
        @swept = false
      end

      # @param bytes [String] what the masked file reads as
      # @return [String] a read-only file holding them
      def path_for(bytes)
        path = File.join(@dir, Digest::SHA256.hexdigest(bytes))
        @lock.synchronize do
          sweep
          write(path, bytes) unless intact?(path, bytes)
        end
        path
      end

      # @param entries [Array<Array(String, String)>] as {Confine::Decoys#entries} answers them
      # @return [Array<String>] a file bound read-only from the file of its bytes, and a directory as an empty
      #   read-only tmpfs
      def binds(entries)
        entries.flat_map do |path, bytes|
          bytes ? ["--ro-bind", path_for(bytes), path] : ["--tmpfs", path, "--remount-ro", path]
        end
      end

      private

      def intact?(path, bytes)
        File.lstat(path).file? && File.binread(path) == bytes.b
      rescue SystemCallError
        false
      end

      def sweep
        return if @swept

        @swept = true
        FileUtils.mkdir_p(@dir, mode: 0o700)
        Dir.children(@dir).each { |name| File.delete(File.join(@dir, name)) if stale?(File.join(@dir, name)) }
      rescue SystemCallError
        nil
      end

      def stale?(path) = File.lstat(path).mtime < Time.now - STALE

      # Renamed into place, so no bind ever sees a half-written file; the name is new to each write, so a leftover
      # a crash made cannot be hit again.
      def write(path, bytes) = AtomicFile.write(path, bytes, mode: 0o400, dir_mode: 0o700)
    end
  end
end
