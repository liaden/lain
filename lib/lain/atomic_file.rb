# frozen_string_literal: true

require "fileutils"
require "securerandom"

module Lain
  # Write-then-rename, so a reader sharing the directory never opens half a file.
  #
  # The scratch name is unique per WRITER and not merely per process: subagents
  # run as threads over one process, and a name keyed on the pid alone is one
  # name for all of them, so the first rename would move the inode away from
  # the rest. The scratch is removed on every exit, so a full disk or a refused
  # rename leaves the target as it was and nothing beside it.
  module AtomicFile
    # @param path [String] the target; its parent directories are created
    # @param bytes [String]
    # @param mode [Integer, nil] permission bits for the new file; nil keeps the replaced file's bits,
    #   or the umask default for a new one
    # @param fsync [Boolean] fsync the scratch before the rename and the directory after it
    # @param dir_mode [Integer, nil] mode for directories created on the way
    # @return [void]
    # @raise [SystemCallError] when the write or the rename is refused
    def self.write(path, bytes, mode: nil, fsync: false, dir_mode: nil)
      publish(path, mode, fsync, dir_mode) do |scratch, bits|
        File.binwrite(scratch, bytes, mode: File::WRONLY | File::CREAT | File::EXCL, perm: bits || 0o666)
        File.chmod(bits, scratch) if bits
        File.open(scratch, File::RDONLY, &:fsync) if fsync
      end
    end

    # The streaming form of {.write}: the block fills the scratch IO, which is
    # synced and closed after it returns and renamed over the target. A block
    # that raises leaves the target as it was and no scratch beside it.
    #
    # @param path [String] the target; its parent directories are created
    # @param mode [Integer, nil] see {.write}
    # @param fsync [Boolean] see {.write}
    # @param dir_mode [Integer, nil] see {.write}
    # @yieldparam io [File] the binary scratch, opened for writing
    # @return [void]
    # @raise [SystemCallError] when the write or the rename is refused
    def self.stream(path, mode: nil, fsync: false, dir_mode: nil)
      publish(path, mode, fsync, dir_mode) do |scratch, bits|
        File.open(scratch, File::WRONLY | File::CREAT | File::EXCL, perm: bits || 0o666, binmode: true) do |io|
          io.chmod(bits) if bits
          yield io
          io.fsync if fsync
        end
      end
    end

    # Created at the final bits so a secret is never readable wider, even briefly; the chmod undoes the umask.
    def self.publish(path, mode, fsync, dir_mode)
      make_parents(File.dirname(path), dir_mode)
      scratch = "#{path}.#{Process.pid}-#{SecureRandom.hex(8)}.partial"
      begin
        yield scratch, mode || existing_bits(path)
        File.rename(scratch, path)
        sync_directory(File.dirname(path)) if fsync
      ensure
        FileUtils.rm_f(scratch)
      end
    end

    def self.existing_bits(path)
      File.stat(path).mode & 0o777
    rescue Errno::ENOENT
      nil
    end

    def self.make_parents(dir, dir_mode)
      return FileUtils.mkdir_p(dir) unless dir_mode
      return if File.directory?(dir)

      make_parents(File.dirname(dir), dir_mode)
      Dir.mkdir(dir, dir_mode)
      File.chmod(dir_mode, dir)
    rescue Errno::EEXIST
      nil
    end

    def self.sync_directory(dir)
      File.open(dir, File::RDONLY, &:fsync)
    end
    private_class_method :publish, :existing_bits, :make_parents, :sync_directory
  end
end
