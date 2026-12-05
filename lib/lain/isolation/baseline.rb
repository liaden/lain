# frozen_string_literal: true

require "tmpdir"

module Lain
  module Isolation
    # What a filter driver wrote into a fresh cut, so that can be told from a worker's edit without running the
    # driver again. Recorded as the cut is made, before any child runs, in a file beside the tree, where no child
    # writes: each path whose attributes choose a driver and whose raw bytes are not its blob's.
    #
    # A path is unchanged while it holds the same raw bytes and HEAD holds the same blob and mode for it.
    class Baseline
      RECORD = ".baseline"

      # Past this many paths nothing is recorded, and every one of them reads as changed.
      LIMIT = 10_000

      ENTRY = /\A(\h+) (\d+) (\h+) (.+)\z/mn
      private_constant :ENTRY

      # @param path [String] a lease's checkout
      # @return [String] its record
      def self.record(path) = File.join(File.dirname(path), ".#{File.basename(path)}#{RECORD}")

      # A baseline that cannot be taken or written is none, which keeps more.
      #
      # @param path [String] a lease's checkout, just cut
      # @param tree [Checkout] how lain runs git there
      def self.take(path, tree)
        write(path, driven(path, tree))
      rescue StandardError
        nil
      end

      # After lain's own rebase, which wrote the paths between its 2 ends; one it left alone keeps what it had, so
      # an edit made while the rebase ran is not taken in. Nor is one made to a path it wrote: such a path is taken
      # only while the stat git recorded as it wrote it still stands, the change time included, which no call can set.
      #
      # @param path [String] a lease's checkout
      # @param tree [Checkout] how lain runs git there
      # @param from [String] the commit HEAD was at before the rebase
      def self.retake(path, tree, from:)
        found = Dir.mktmpdir("lain-index") { |dir| driven(path, tree, unstatted(dir, tree)) }
        return if found.empty?

        shell = tree.run("diff-tree", "-r", "-z", "--name-only", "--no-renames", from, "HEAD")
        rebased = Shell::Out.ok?(shell) ? shell.stdout.b.split("\0") : []
        write(path, at(path).entries.merge(found.slice(*written(path, tree, found.keys & rebased))))
      rescue StandardError
        nil
      end

      # `ls-files --debug` prints each entry's stat as git recorded it; the size is left out when git zeroed it for
      # an entry it could not trust by its stat alone. Each record is read through its last line, so the next name
      # starts where it ended and never carries its tail.
      STAT = Regexp.new('([^\0]+)\0  ctime: (\d+):(\d+)\n  mtime: (\d+):(\d+)\n  dev: \d+\tino: (\d+)\n[^\n]*\n  ' \
                        'size: (\d+)\tflags: (\h+)\n', Regexp::NOENCODING)
      private_constant :STAT

      def self.written(path, tree, names)
        return [] if names.empty?

        shell = tree.run("ls-files", "--debug", "-z", "--", *names.map { ":(literal)".b + _1 })
        recorded = Shell::Out.ok?(shell) ? shell.stdout.b.scan(STAT) : []
        recorded.select { |name, *stat| unwritten?(File.join(path.b, name), *stat) }.map(&:first)
      end

      # An entry flagged skip-worktree or assume-valid was not written by the rebase, whatever stat is on it.
      SKIP_WORKTREE = 0x4000_0000
      ASSUME_VALID = 0x8000
      UNTRUSTED_FLAGS = SKIP_WORKTREE | ASSUME_VALID
      private_constant :SKIP_WORKTREE, :ASSUME_VALID, :UNTRUSTED_FLAGS

      def self.unwritten?(file, *stat, flags)
        return false unless flags.to_i(16).nobits?(UNTRUSTED_FLAGS)

        stands?(file, stat.map(&:to_i))
      end

      def self.stands?(file, (ctime, ctime_ns, mtime, mtime_ns, ino, size))
        now = File.lstat(file)
        stands = [now.ctime.to_i, now.ctime.nsec, now.mtime.to_i, now.mtime.nsec, now.ino]
        stands == [ctime, ctime_ns, mtime, mtime_ns, ino] && (size.zero? || size == now.size % (2**32))
      rescue SystemCallError
        false
      end

      # An index read from HEAD holds no stat, so git hashes every file rather than trusting one the rebase wrote
      # before the index's own timestamp; only a file the clock's tick left racy would be looked at otherwise.
      def self.unstatted(dir, tree)
        return {} unless tree.drivers?

        env = { "GIT_INDEX_FILE" => File.join(dir, "index") }
        Shell::Out.ok?(tree.run("read-tree", "HEAD", env:)) ? env : {}
      end

      # Taken with no optional lock, so the index a worker starts from is the one the cut left.
      def self.driven(path, tree, env = {})
        return {} unless tree.drivers?

        shell = tree.run(*Changes::STATUS, "--untracked-files=no", env: { "GIT_OPTIONAL_LOCKS" => "0", **env })
        listed = Shell::Out.ok?(shell) ? Changes.entries(shell.stdout).to_h { [_1.name, _1] } : {}
        listed.slice(*tree.driven(listed.keys)).to_h { |name, entry| [name, seen(path, entry)] }
      end

      def self.seen(path, entry) = [Changes.seen(path, entry.name, entry.blob.size).to_s, entry.mode, entry.blob]

      def self.write(path, entries)
        return if entries.empty? || entries.size > LIMIT

        AtomicFile.write(record(path), entries.map { |name, held| "#{held.join(" ")} ".b + name }.join("\0"),
                         mode: 0o600)
      rescue SystemCallError
        nil
      end
      private_class_method :driven, :unstatted, :write, :written, :unwritten?, :stands?

      # @param path [String] a lease's checkout
      # @return [Baseline] what was recorded for it, which is nothing when no record can be read
      def self.at(path)
        held = record(path)
        stat = File.lstat(held)
        lines = stat.file? && stat.owned? ? File.binread(held).split("\0") : []
        new(path, lines.filter_map { ENTRY.match(_1) }.to_h { [_1[4], _1[1..3]] })
      rescue SystemCallError
        new(path, {})
      end

      # @param from [String] a lease's checkout, as it was
      # @param to [String] where it is now
      def self.move(from, to)
        File.rename(record(from), record(to))
      rescue SystemCallError
        nil
      end

      # @param path [String]
      def self.forget(path)
        File.delete(record(path))
      rescue SystemCallError
        nil
      end

      # @return [Hash{String=>Array<String>}] each path's raw id, and the mode and blob HEAD held for it
      attr_reader :entries

      # @param path [String]
      # @param entries [Hash{String=>Array<String>}]
      def initialize(path, entries)
        @path = path
        @entries = entries
      end

      # @param entry [Changes::Entry] a path that reads as changed
      # @return [Boolean] whether it reads as it did when it was recorded
      def accounts_for?(entry) = @entries[entry.name] == self.class.seen(@path, entry)
    end
  end
end
