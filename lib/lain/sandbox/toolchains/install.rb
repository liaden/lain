# frozen_string_literal: true

module Lain
  module Sandbox
    class Toolchains
      # One bound dir. What a tool keeps in its own install and shows no one else, a database's rows or a key, is
      # masked or left out, read at each call because an install can gain it while the chat runs.
      class Install
        DEPTH = 2
        CLUSTER = "PG_VERSION"
        # The read bits alone: a root others may only pass through tells as little of its children as a closed one.
        OTHERS = 0o044
        OWNER_RUNS = 0o100

        # @param dir [String] real
        # @param masked [Array<String>] names in it that are always masked
        def initialize(dir, masked: [])
          @dir = dir
          @masked = masked.map { File.join(dir, _1) }
          @names = Names.new(dir)
        end

        # @return [Install] itself
        # @raise [Refused] when it holds a private file
        def checked
          file = found.last.first
          return self unless file

          raise Refused, "#{@dir} is not bound, because it holds #{file}, which is private"
        end

        # The masks are read before bwrap mounts, and nothing holds the install still between. No command in this
        # sandbox can write it, but that does not cover a process on the host, nor a second chat whose checkout holds
        # the source: either can add a cluster or swap a dir after the read, and that call shows it.
        #
        # An install removed while the chat runs leaves its tool absent rather than failing every call, so the bind
        # is a try and a mask is made only of a dir that is there.
        # @return [Array<String>] none while it holds a private file
        def words
          masks, files = found
          files.any? ? [] : ["--ro-bind-try", @dir, @dir, *masks.flat_map { ["--tmpfs", _1] }]
        end

        private

        # @return [Array(Array<String>, Array<String>)] the dirs to mask, and the files
        def found = entries(@dir, 1, shared).partition { _2.directory? }.map { |kind| kind.map(&:first) }

        # Under a umask that closes every file, a child's bits tell nothing about it, so they are read against the
        # root's own.
        # @return [Integer] the read bits the install's root gives group and others; 0 where it gives none
        def shared
          File.stat(@dir).mode & OTHERS
        rescue SystemCallError
          0
        end

        # Each private entry to the depth, with nothing of what is in a dir that is masked.
        def entries(dir, depth, shared)
          kept, open = children(dir).partition { |path, stat| private?(path, stat, shared) }
          return kept if depth == DEPTH

          kept + open.select { _2.directory? }.flat_map { |path, _stat| entries(path, depth + 1, shared) }
        end

        def private?(path, stat, shared)
          return closed?(path, stat, shared) unless stat.directory?

          @masked.include?(path) || closed?(path, stat, shared) || File.exist?(File.join(path, CLUSTER))
        end

        def closed?(path, stat, shared)
          return @names.secret?(path, stat) if shared.zero?

          (stat.file? || stat.directory?) && stat.mode.nobits?(shared) && !program?(path, stat)
        end

        # 1 program that an installer left to its owner must not cost the rest of a bin.
        def program?(path, stat) = stat.file? && stat.mode.anybits?(OWNER_RUNS) && @names.plain?(path)

        def children(dir)
          Dir.children(dir).sort.filter_map { |name| entry(File.join(dir, name)) }
        rescue SystemCallError
          []
        end

        def entry(path)
          [path, File.lstat(path)]
        rescue SystemCallError
          nil
        end
      end
    end
  end
end
