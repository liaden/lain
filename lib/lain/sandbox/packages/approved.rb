# frozen_string_literal: true

require "json"

module Lain
  module Sandbox
    class Packages
      # The pins a lockfile may hold without being asked about, and the ones the human refused. Approved: the pins at
      # HEAD the first time lain started a part for the project (or the pins on disk, for a root with no HEAD), and each
      # one a human or the judge approved since. Nothing else enters it, so a pin that was parked or merely read is
      # judged for as long as it is present, whatever a commit or a restart does to HEAD. Refused: a pin a human
      # refused, which is not asked about again while it is present, and which no approval turns around.
      #
      # It is kept per project as one file in lain's state directory, which the sandbox cannot reach, beside a marker
      # written at the first start. Trust on first use is for a project lain has never started a part for: once the
      # marker is there, a store that is missing or cannot be parsed trusts nothing, so every pin present is judged.
      # Every write takes a lock beside the store, reloads it, merges what another chat wrote and replaces the file
      # whole, synced before it returns. A lock another lain holds for over 2 seconds leaves the change in memory, which
      # still holds for this part, and {#locked?} says so.
      #
      # Deleting the project's directory in lain's state resets it to first use, which trusts HEAD again. That is
      # accepted: no sandboxed call can reach the state directory, since `Unit` refuses a root that holds it.
      class Approved
        STORE = "approved.json"
        MARKER = "started"
        LOCKFILE = "approved.lock"
        WAIT = 2
        RETRY = 0.05
        private_constant :MARKER, :LOCKFILE, :WAIT, :RETRY

        # Keyed on the root's real path and on nothing under it: a sandboxed call writes all of `.git`, so anything read
        # from there could move the store. A lease shares its chat's by injection, and a chat started separately in
        # another worktree has its own root, and so its own store.
        #
        # @param paths [Paths]
        # @param root [String] the project root
        # @return [String] the directory the project's store, marker and lock are in
        def self.dir_for(paths, root) = paths.container("packages", key: paths.project_hash(root))

        # @param path [String, nil] the store file; none keeps the sets in memory only
        # @param wait [Numeric] the most seconds a write waits for another lain's lock on the store
        def initialize(path: nil, wait: WAIT)
          @path = path
          @wait = wait
          @trouble = nil
          @dirty = false
          @approved = {}
          @refused = {}
          @started = false
          @lock = Mutex.new
        end

        # Does nothing once started, so a lease that shares a unit's set cannot reset it.
        #
        # @param head [Hash{String => Hash}] {Changes.head}: each lockfile's pins at HEAD, or on disk with no HEAD
        # @return [void]
        def start(head)
          @lock.synchronize do
            return if @started

            @started = true
            stored = read
            trusting = first_start? && stored != :bad
            @approved = (Lockfile::ECOSYSTEMS.keys | head.keys).to_h { |file| [file, first(stored, file, head, trusting)] }
            @refused = stored == :bad ? {} : stored.fetch(:refused)
            save
          end
        end

        # @return [Boolean] whether the last write gave up on another lain's lock, so what is held is in memory only
        def locked? = @trouble == :locked

        # @return [Symbol, nil] why what is held is in memory only: `:locked`, or `:unwritable` when the write failed
        attr_reader :trouble

        # Writes what an earlier write left in memory, when the lock allows it now.
        #
        # @return [void]
        def flush = @lock.synchronize { save if @dirty }

        # Takes up what another chat on the project has stored since.
        #
        # @return [void]
        def reload = @lock.synchronize { merge(read) if @path }

        # @param file [String] a lockfile name
        # @return [Hash{String => Array<Lockfile::Pin>}] what may be held without asking: approved, and never refused
        def pins(file)
          @lock.synchronize do
            @approved.fetch(file, {}).filter_map do |name, found|
              kept = found.reject { refused_pin?(file, name, _1) }
              [name, kept] unless kept.empty?
            end.to_h
          end
        end

        # @param change [Changes::Change] one that was approved; one with no pin, an unreadable lockfile, adds nothing
        # @return [void]
        def approve(change) = remember(change, @approved)

        # @param change [Changes::Change] one a human refused
        # @return [void]
        def refuse(change) = remember(change, @refused)

        # @param change [Changes::Change]
        # @return [Boolean] whether a human refused this pin
        def refused?(change)
          @lock.synchronize { change.pin && refused_pin?(change.file, change.raw, change.pin) }
        end

        private

        def first(stored, file, head, trusting)
          known = stored.fetch(:approved)[file] unless stored == :bad
          known || (trusting ? head.fetch(file, {}) : {})
        end

        def refused_pin?(file, name, pin) = @refused.fetch(file, {}).fetch(name, []).include?(pin)

        def remember(change, into)
          return unless change.pin

          @lock.synchronize do
            held = (into[change.file] ||= {})
            held[change.raw] = [*held[change.raw], change.pin].uniq
            save
          end
        end

        # Trusting HEAD is only for the start that made the marker: one that cannot make it, or finds it made, trusts
        # nothing, since a start whose marker is not there to be found would be trusted again by the next.
        def first_start?
          return true unless @path
          return false if marked?

          mark
          true
        rescue SystemCallError
          false
        end

        # A lock file already there is a start already made, whether or not its marker was written.
        def marked? = @path && [MARKER, LOCKFILE].any? { File.exist?(File.join(File.dirname(@path), _1)) }

        # What the file holds: `:bad` when it cannot be parsed, and nothing for one that is not there.
        def read
          return empty unless @path && File.exist?(@path)

          parsed = JSON.parse(File.read(@path, encoding: Encoding::UTF_8), max_nesting: 8)
          { approved: revive(parsed.fetch("approved")), refused: revive(parsed.fetch("refused")) }
        rescue SystemCallError, JSON::ParserError, TypeError, KeyError, ArgumentError, NoMethodError
          :bad
        end

        def empty = { approved: {}, refused: {} }

        # A key is a lockfile's path from the root, so a forged one cannot name a file out of it.
        def inside?(file)
          parts = file.to_s.split("/", -1)
          Lockfile.ecosystem_of(file.to_s) && !file.start_with?("/") && !parts.intersect?(["", ".", ".."])
        end

        def revive(sets)
          sets.select { |file, _| inside?(file) }.transform_values do |rows|
            rows.each_with_object({}) do |(name, version, flaw, source), found|
              (found[String(name)] ||= []) << Lockfile::Pin.new(version: String(version), flaw: flaw&.to_sym,
                                                                source: source&.to_s)
            end
          end
        end

        # Under a lock beside the store: reloaded, merged with what is held here, and written whole and synced. A
        # store that cannot be written leaves the sets in memory, which still hold for this part.
        def save
          return unless @path

          mark
          File.open(File.join(File.dirname(@path), LOCKFILE), File::RDWR | File::CREAT, 0o600) do |lock|
            @trouble = acquired?(lock) ? nil : :locked
            write unless @trouble
          end
          @dirty = !@trouble.nil?
        rescue SystemCallError
          @trouble = :unwritable
          @dirty = true
        end

        # Outside the lock: an idempotent create needs none, and a start must leave it whatever the lock does.
        def mark
          FileUtils.mkdir_p(File.dirname(@path), mode: 0o700)
          marker = File.join(File.dirname(@path), MARKER)
          AtomicFile.write(marker, "1", mode: 0o600, fsync: true) unless File.exist?(marker)
        end

        # Never waits past the deadline: a lain that holds the lock for longer leaves this one's sets in memory.
        def acquired?(lock)
          deadline = RunClock::MONOTONIC.call + @wait
          until lock.flock(File::LOCK_EX | File::LOCK_NB)
            return false if RunClock::MONOTONIC.call >= deadline

            sleep RETRY
          end
          true
        end

        def write
          merge(read)
          AtomicFile.write(@path, JSON.generate(approved: rows(@approved), refused: rows(@refused)),
                           mode: 0o600, fsync: true, dir_mode: 0o700)
        end

        def merge(stored)
          return if stored == :bad

          @approved = union(@approved, stored.fetch(:approved))
          @refused = union(@refused, stored.fetch(:refused))
        end

        def union(mine, theirs)
          (mine.keys | theirs.keys).to_h do |file|
            names = mine.fetch(file, {}).merge(theirs.fetch(file, {})) { |_, one, two| (one + two).uniq }
            [file, names]
          end
        end

        def rows(sets)
          sets.transform_values do |held|
            held.flat_map { |name, found| found.map { [name, _1.version, _1.flaw, _1.source] } }
          end
        end
      end
    end
  end
end
