# frozen_string_literal: true

require "digest"
require "securerandom"

module Lain
  module Sandbox
    class RunLaterBinds
      # Which calls are alive on one checkout, in every process, and the links above the run-later files as the human
      # left them. One `flock` file per checkout under lain's state directory, outside every sandbox: each call holds
      # its own shared descriptor, so a call beside another in the same chat counts as well as one in another chat,
      # and a process that dies lets go of its calls. A gate, held exclusively while a call joins or leaves, stops a
      # call beginning between a leaving call letting go and asking whether it is the last.
      #
      # What a call could not do is owed: a debt, a record for each call whose process died, and the targets a call
      # saw links left at. The next call that is alone settles them. The directory is named for the root's device
      # and inode, which a deleted and remade directory can be given again, so a census also records the path it was
      # made for; one that is not this root's is set aside and told, never used, and only while no call is alive in it.
      class Census
        LOCK = "lock"
        GATE = "gate"
        TRAIL = "trail"
        CALLS = "calls"
        DEBT = "debt"
        ROOT = "root"
        KILLED_CALL = "killed"
        KILLED_IN_PLACE = "killed in place"
        ABSENT = "-"
        HEADER = "run-later trail 1"
        GATE_WAIT = 5
        TIMED_OUT = "timed out"
        UNREADABLE = "unreadable"
        ASIDE = ".stale-"
        ASIDE_NAME = /\.stale-\d{19}-\h{8}\z/
        KEPT_ASIDES = 5
        LEFT = "left"
        INDEX = "by-path"
        UNRESTORED = "unrestored"
        MOVED = "moved"
        OWN_FILES = [LOCK, GATE, TRAIL, DEBT, ROOT, LEFT].freeze
        KILLED = "after a lain was killed in the middle of a call"
        KILLED_SAME = "after a lain was killed in the middle of a call in this same checkout, whose device and inode " \
                      "are the ones that call recorded"
        UNPUT = "after a call ended without being able to put links back"
        UNREADABLE_NOTE = "the record of links above run-later files could not be read, so what they are now was " \
                          "taken as your own; look at the links above files that run later before running git here"
        RETIRED_NOTE = "a record of links above run-later files, made for %<recorded>s, held something a lain left " \
                       "undone, and could not be shown to be for this checkout, so it was not used: nothing was put " \
                       "back and its links were not taken as yours; it was set aside at %<aside>s%<held>s; look at " \
                       "the links above files that run later before running git here"

        # The trail is not one this version wrote, or not whole.
        class Corrupt < StandardError; end

        # A census set aside: the path it was made for, where it went, and the links it held, each with the human's
        # target (nil when it was not a link).
        Retirement = Data.define(:recorded, :aside, :links) do
          # @return [String] what to tell the human, who is the only one who can say which links are right
          def note
            held = links.map { |path, target| "#{Utf8.escaped(path)} -> #{target ? Utf8.escaped(target) : "no link"}" }
            format(RETIRED_NOTE, recorded: Utf8.escaped(recorded.to_s), aside: Utf8.escaped(aside),
                                 held: held.empty? ? "" : " (it held #{held.join(", ")})")
          end
        end

        # Whether a census of this checkout is alive in another call, and what was set aside on the way.
        Verdict = Data.define(:busy, :retired) do
          def self.free = new(busy: false, retired: [].freeze)
          def self.blocked = new(busy: true, retired: [].freeze)
        end

        # @param root [String] the checkout
        # @param paths [Paths]
        # @return [Census]
        def self.for(root, paths:) = new(dir: paths.run_later_dir(root), root:)

        # @param dir [String] this checkout's own state directory, made when first needed
        # @param root [String] the checkout it is for
        def initialize(dir:, root:)
          @dir = dir
          @root = root
          @held = {}
          @records = {}
        end

        # Takes the call in. The block runs under the gate, with whether no call is alive anywhere, what was owed
        # (calls whose process died, a debt) and the censuses set aside on the way; the call then holds the checkout
        # shared until {#leave}. When the gate cannot be had in time, or a census of this checkout is judged while a
        # call of it is alive, the call is not alone.
        #
        # @param id [String] the call
        # @yieldparam alone [Boolean]
        # @yieldparam left [Array<String>] what was owed, when alone: {KILLED_CALL}, {KILLED_IN_PLACE},
        #   {TIMED_OUT}, {UNREADABLE}
        # @yieldparam retired [Array<Retirement>] censuses that held a debt or a killed call and were set aside
        # @yieldparam planted [Hash{String => String, nil}] where a call that could not put links back saw each left
        # @return [void]
        def enter(id)
          @held.delete(id)&.close
          verdict = settle_identity
          gated do |gate|
            io = open_lock
            alone = !verdict.busy && gate && exclusive?(io)
            yield alone, alone ? owed : [], verdict.retired, alone ? planted : {}
            settle if alone
            io = join(id, io)
          ensure
            io&.close unless @held[id].equal?(io)
          end
          nil
        end

        # Lets the call go, then asks, under the gate, whether any other is alive anywhere. What the call owes is
        # written, and its record forgotten, before its shared lock is let go, so a call arming between the two sees
        # a call alive rather than one alone with nothing owed. A call that leaves alone with nothing kept removes
        # the directory, so a checkout that is only ever a lease's leaves nothing behind.
        #
        # @param id [String] the call
        # @yieldparam alone [Boolean] true while the block runs under the exclusive lock, so nothing else can start
        # @return [Object] what the block returns
        def leave(id)
          gated do |gate|
            io = open_lock
            owe(TIMED_OUT) unless gate
            forget(@records.delete(id))
            @held.delete(id)&.close
            alone = gate && exclusive?(io)
            yield(alone).tap { tidy if alone }
          ensure
            io&.close
          end
        end

        # @return [Hash{String => String, nil}] each link path and what it led to, nil when it was not a link
        # @raise [Corrupt] when what is kept is not whole or not of this version
        def load = read_trail(@dir)

        # @param was [Hash{String => String, nil}]
        # @return [void]
        def save(was)
          body = was.map { |path, target| encode(path, target) }
          AtomicFile.write(File.join(@dir, TRAIL), [HEADER, *body].join("\n") << "\n", dir_mode: 0o700)
        end

        # Reasons pile up in the one file because a call that owes two things must be told both: a later reason that
        # replaced an earlier one would hide that the trail could not be read behind that a call timed out.
        #
        # @param reason [String] {TIMED_OUT} or {UNREADABLE}
        # @return [void]
        def owe(reason)
          FileUtils.mkdir_p(@dir, mode: 0o700)
          File.open(File.join(@dir, DEBT), "a") { _1.puts(reason) }
        end

        # What a call that could not put links back saw them left at: a link is put back later only if it still is.
        #
        # @param targets [Hash{String => String, nil}] each link path and where it led
        # @return [void]
        def plant(targets)
          FileUtils.mkdir_p(@dir, mode: 0o700)
          File.open(File.join(@dir, LEFT), "a") { |io| targets.each { |path, target| io.puts(encode(path, target)) } }
        end

        # @return [void]
        def unplant = FileUtils.rm_f(File.join(@dir, LEFT))

        private

        # What was owed is let go only once the call that was told it has had its say.
        def settle
          FileUtils.rm_f([File.join(@dir, DEBT), File.join(@dir, LEFT)])
          killed_calls.each { forget(File.join(calls_dir, _1)) }
        end

        def planted
          File.readlines(File.join(@dir, LEFT), chomp: true).to_h { decode(_1) }
        rescue Errno::ENOENT
          {}
        end

        # A gate file that was removed while this waited on it is not the one anybody else is waiting on.
        def gated(dir = @dir, make: true, &block)
          kept = open_gate(dir, make, &block) until kept
          kept.first
        end

        def open_gate(dir, make)
          FileUtils.mkdir_p(dir, mode: 0o700) if make
          File.open(File.join(dir, GATE), File::RDWR | File::CREAT, 0o600) do |io|
            held = wait_for(io)
            [yield(held)] unless held && replaced?(io, dir)
          end
        end

        def replaced?(io, dir)
          path = File.join(dir, GATE)
          !File.exist?(path) || File.stat(path).ino != io.stat.ino
        end

        def wait_for(io)
          deadline = now + GATE_WAIT
          loop do
            return true if exclusive?(io)
            return false if now > deadline

            sleep 0.005
          end
        end

        def now = ::Lain::RunClock::MONOTONIC.call

        def exclusive?(io) = io.flock(File::LOCK_EX | File::LOCK_NB) ? true : false

        def open_lock(dir = @dir) = File.open(File.join(dir, LOCK), File::RDWR | File::CREAT, 0o600)

        # The shared lock can be waited for while a leaving call that was alone removes the lock file, which leaves
        # the wait to end on a file nobody else will ever ask about; so the file asked for is the one held.
        def share(io)
          io.flock(File::LOCK_SH)
          return io if current?(io)

          io.close
          FileUtils.mkdir_p(@dir, mode: 0o700)
          share(open_lock)
        end

        def current?(io)
          there = File.stat(File.join(@dir, LOCK))
          [there.dev, there.ino] == [io.stat.dev, io.stat.ino]
        rescue Errno::ENOENT
          false
        end

        def join(id, io)
          @held[id] = share(io)
          record_root
          @records[id] = record_call
          @held[id]
        end

        def calls_dir(dir = @dir) = File.join(dir, CALLS)

        # Written and forgotten under the gate, so any left behind when a call is alone is one whose process died.
        def record_call
          FileUtils.mkdir_p(calls_dir, mode: 0o700)
          File.join(calls_dir, SecureRandom.hex(8)).tap { File.write(_1, root_identity.to_s) }
        end

        def forget(name) = name && FileUtils.rm_f(name)

        def owed
          [*killed_reasons, *debt]
        end

        # A killed call's links are put back whatever they lead to now, but only in the directory it ran in: the path
        # and the key can both outlive a directory, and the device and inode of the root are what a record can check.
        def killed_reasons
          ids = killed_calls.map { |name| File.read(File.join(calls_dir, name)) }
          return [] if ids.empty?

          ids.all? { |id| !id.empty? && id == root_identity } ? [KILLED_IN_PLACE] : [KILLED_CALL]
        end

        def root_identity
          File.stat(@root).then { "#{_1.dev}:#{_1.ino}" }
        rescue SystemCallError
          nil
        end

        def killed_calls
          Dir.children(calls_dir)
        rescue Errno::ENOENT
          []
        end

        def debt
          File.readlines(File.join(@dir, DEBT), chomp: true).uniq
        rescue Errno::ENOENT
          []
        end

        # Only ever under the exclusive lock and the gate, which is what {#leave} means by alone.
        def tidy
          return unless debt.empty? && calls_empty? && planted.empty? && load.values.compact.empty?

          OWN_FILES.each { FileUtils.rm_f(File.join(@dir, _1)) }
          FileUtils.rmdir(calls_dir)
          Dir.rmdir(@dir)
        rescue Corrupt, SystemCallError
          nil
        end

        def calls_empty?(dir = @dir) = !Dir.exist?(calls_dir(dir)) || Dir.empty?(calls_dir(dir))

        def settle_identity
          File.directory?(@dir) ? retire_if_stale : retire_orphans
        rescue Errno::ENOENT
          Verdict.free
        rescue SystemCallError
          Verdict.blocked
        end

        def retire_if_stale
          gated(make: false) { |gate| stale? ? aside_if_free(@dir, gate) : Verdict.free }
        end

        # Found by the path they were made for, through an index of the censuses of each path, so a call does not read
        # every census there is.
        def retire_orphans
          others = index_keys(resolved_root) - [File.basename(@dir)]
          dirs = others.map { |key| File.join(File.dirname(@dir), key) }
          found = dirs.select { File.directory?(_1) && recorded_root(_1) == resolved_root }.map { orphan_verdict(_1) }
          Verdict.new(busy: found.any?(&:busy), retired: found.flat_map(&:retired))
        end

        def orphan_verdict(dir)
          gated(dir, make: false) { |gate| aside_if_free(dir, gate) }
        rescue Errno::ENOENT
          Verdict.free
        end

        # Never while a call of it is alive, nor without its gate: what such a census holds is that call's own.
        def aside_if_free(dir, gate)
          io = open_lock(dir)
          gate && exclusive?(io) ? set_aside(dir, told: holds?(dir)) : Verdict.blocked
        rescue SystemCallError
          Verdict.blocked
        ensure
          io&.close
        end

        # A census with nothing to tell is only removed, so what is kept for the human to read is what mattered.
        def set_aside(dir, told:)
          aside = next_aside
          retirement = retirement(dir, aside) if told
          File.rename(dir, aside)
          told ? prune : FileUtils.rm_rf(aside)
          Verdict.new(busy: false, retired: [*retirement].freeze)
        end

        def retirement(dir, aside)
          links = begin
            read_trail(dir)
          rescue Corrupt
            {}
          end
          Retirement.new(recorded: recorded_root(dir), aside:, links: links.freeze)
        end

        def next_aside
          stamp = format("%019d", Process.clock_gettime(Process::CLOCK_REALTIME, :nanosecond))
          "#{@dir}#{ASIDE}#{stamp}-#{SecureRandom.hex(4)}"
        end

        # What lain set aside is its own to remove, and a link in the place of one is not a directory it made; the
        # newest few stay for the human to look at.
        def prune
          parent = File.dirname(@dir)
          prefix = "#{File.basename(@dir)}#{ASIDE}"
          mine = Dir.children(parent).select { |name| name.start_with?(prefix) && name.match?(ASIDE_NAME) }
          mine.sort.reverse.drop(KEPT_ASIDES).map { File.join(parent, _1) }.each do |old|
            FileUtils.rm_rf(old) if File.directory?(old) && !File.symlink?(old)
          end
        end

        def index_file(path) = File.join(File.dirname(@dir), INDEX, Digest::SHA256.hexdigest(path)[0, 24])

        def index_keys(path)
          File.readlines(index_file(path), chomp: true)
        rescue Errno::ENOENT
          []
        end

        def register(path = resolved_root)
          return if index_keys(path).include?(File.basename(@dir))

          FileUtils.mkdir_p(File.dirname(index_file(path)), mode: 0o700)
          File.open(index_file(path), "a") { _1.puts(File.basename(@dir)) }
        end

        def stale?
          recorded = recorded_root(@dir) or return false
          here = File.stat(@root)
          there = stat_or_nil(recorded)
          there.nil? || [there.dev, there.ino] != [here.dev, here.ino]
        rescue SystemCallError
          false
        end

        def stat_or_nil(path)
          File.stat(path)
        rescue SystemCallError
          nil
        end

        def holds?(dir) = File.exist?(File.join(dir, DEBT)) || !calls_empty?(dir)

        def recorded_root(dir)
          File.read(File.join(dir, ROOT))
        rescue SystemCallError
          nil
        end

        def record_root
          path = File.join(@dir, ROOT)
          File.write(path, resolved_root) unless File.exist?(path)
          register
        end

        def resolved_root
          File.realpath(@root)
        rescue SystemCallError
          @root
        end

        def read_trail(dir)
          header, *lines = File.binread(File.join(dir, TRAIL)).each_line.map(&:chomp)
          raise Corrupt, "not a trail of this version" unless header == HEADER

          lines.to_h { decode(_1) }
        rescue Errno::ENOENT
          {}
        rescue ArgumentError, NoMethodError
          raise Corrupt, "not a whole trail"
        end

        def encode(path, target) = "#{[path].pack("m0")} #{target ? [target].pack("m0") : ABSENT}"

        def decode(line)
          path, target = line.split(" ", 2)
          [path.unpack1("m0").force_encoding(Encoding.find("filesystem")),
           target == ABSENT ? nil : target.unpack1("m0").force_encoding(Encoding.find("filesystem"))]
        end
      end
      private_constant :Census
    end
  end
end
