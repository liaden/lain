# frozen_string_literal: true

module Lain
  module Isolation
    class Worktree
      # One earlier attempt's uncommitted draft of a named file, read out of the tree held for a lease and
      # written, new, into the lease's own checkout. Linux only: each step opens a name through the descriptor
      # of the directory above it, so a directory swapped for a link after it was opened changes nothing, and
      # no step follows a link. Anything else a child may have planted -- a link, a hard link, a fifo, a file
      # where a directory should be -- ends the walk with nothing read or written. No git runs in either tree.
      #
      # What is written has the default mode of a new file, never the source's.
      class Draft
        MAX_BYTES = 262_144
        MAX_COMPONENTS = 64
        MAX_NAME = 4096
        DESCRIPTORS = "/proc/self/fd"
        STEP = ->(_name) {}
        SINK = ->(io, bytes) { io.write(bytes) }
        private_constant :DESCRIPTORS, :STEP, :SINK

        # What {Worktree#earlier_draft} answers where a tree is held but this platform cannot walk it.
        UNAVAILABLE = Object.new.freeze

        # @return [Boolean] whether this platform can open a path's steps through descriptors
        def self.available? = File.directory?(DESCRIPTORS)

        # @param root [String] the held tree
        # @param target [String] a relative path with no `.` or `..` in it
        # @param after_step [#call] told each directory name once opened, so a spec can swap it
        # @return [String, nil] the file's bytes, nil when it is not a plain, non-empty, UTF-8 file of at most
        #   {MAX_BYTES}
        def self.read(root, target, after_step: STEP)
          names = names_of(target)
          opening(root) do |dir|
            within(dir, names, make: false, after_step:) { |parent, name| plain(parent, name) }
          end
        rescue SystemCallError, ArgumentError, EncodingError
          nil
        end

        # @param root [String] the checkout
        # @param target [String] as for {.read}
        # @param bytes [String]
        # @param after_step [#call] as for {.read}
        # @param sink [#call] `call(io, bytes)`, how the bytes are written, so a spec can fail it
        # @return [Boolean] whether the file was created; it never replaces what is there, and one whose
        #   write failed is removed again
        def self.write(root, target, bytes, after_step: STEP, sink: SINK)
          names = names_of(target)
          opening(root) do |dir|
            within(dir, names, make: true, after_step:) { |parent, name| put_new(parent, name, bytes, sink) }
          end == :written
        rescue SystemCallError, ArgumentError, EncodingError, IOError
          false
        end

        def self.names_of(target)
          names = target.split("/", -1)
          valid = !target.include?("\0") && target.bytesize <= MAX_NAME && (1..MAX_COMPONENTS).cover?(names.size) &&
                  !names.intersect?(["", ".", ".."])
          raise ArgumentError, "not a relative path" unless valid

          names
        end

        def self.within(dir, names, make:, after_step:, &leaf)
          return yield(dir, names.first) if names.one?

          name, *rest = names
          below = step(dir, name)
          begin
            Dir.mkdir(below) if make
          rescue Errno::EEXIST
            nil
          end
          opening(below) do |child|
            after_step.call(name)
            within(child, rest, make:, after_step:, &leaf)
          end
        end

        # NONBLOCK so a fifo planted where a directory should be is refused rather than waited on; a file or fifo
        # there fails the next step through its descriptor.
        def self.opening(path, &block)
          File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK, &block)
        end

        def self.step(dir, name) = "#{DESCRIPTORS}/#{dir.fileno}/#{name}"

        # One byte past the bound is read, so a file that grew after it was sized is still refused.
        def self.plain(parent, name)
          opening(step(parent, name)) do |io|
            seen = io.stat
            plain = seen.file? && seen.nlink == 1 && seen.size <= MAX_BYTES
            plain ? decoded(String.new(io.read(MAX_BYTES + 1).to_s)) : nil
          end
        end

        def self.decoded(bytes)
          text = bytes.force_encoding(Encoding::UTF_8)
          text.empty? || text.bytesize > MAX_BYTES || !text.valid_encoding? ? nil : text.freeze
        end

        # Written with the fiber blocking: inside a reactor a write is nonblocking and a full disk or a size limit can
        # end it short without an error, so the size on disk is checked before the file is called written. The
        # ensure, not a rescue list, takes the file back on any failure, an interrupt or a cancel included, and
        # closes it there so the close that follows cannot replace the original error with its own. The close is
        # inside the guard too, since a close that fails can mean the bytes never reached the disk.
        def self.put_new(parent, name, bytes, sink)
          path = step(parent, name)
          File.open(path, File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW, 0o644) do |io|
            made = io.stat
            written = false
            begin
              Fiber.blocking { fill(io, bytes, sink) }
              io.close
              written = true
            ensure
              give_up(io, path, made) unless written
            end
            :written
          end
        end

        def self.fill(io, bytes, sink)
          sink.call(io, bytes)
          io.flush
          return if io.stat.size == bytes.bytesize

          raise IOError,
                "the file holds #{io.stat.size} of #{bytes.bytesize} bytes"
        end

        def self.give_up(io, path, made)
          retract(path, made)
          io.close
        rescue SystemCallError, IOError
          nil
        end

        # Only the file this call created: a name that was swapped for another file since is not ours to remove.
        def self.retract(path, made)
          now = File.lstat(path)
          File.unlink(path) if now.dev == made.dev && now.ino == made.ino
        rescue SystemCallError
          nil
        end

        private_class_method :names_of, :within, :opening, :step, :plain, :decoded, :put_new, :fill, :give_up, :retract
      end
    end
  end
end
