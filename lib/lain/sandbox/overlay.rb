# frozen_string_literal: true

require "fileutils"
require "find"
require "open3"
require "tmpdir"

module Lain
  module Sandbox
    # A lease's calls, each writing into an upper directory of its own over the lease's tree as the lower. By
    # default each call's writes are copied into the lease as the call ends; with `keep: false` they wait there for
    # {#keep} or {#undo}. Only a lease has one, since under `--isolation none` the lower would be the human's live
    # checkout, which nobody may change under a mount.
    class Overlay
      include Part

      # What a unit with no lease holds: nothing is mounted, so a write is held still by nothing.
      class None
        include Part

        def initialize = freeze

        # @return [Boolean]
        def active? = false

        # @yield
        # @return [Object] the block's value
        def writing = yield
      end

      # What a refusal tells the call, since nothing yet settles a call's writes by hand: they are not in the lease.
      LOST = "none of them are in the lease, and they are dropped when its hold ends"
      ESCAPES = "the writes of a call hold the symlink %<path>s to %<target>s, which lies outside the lease, so " \
                "#{LOST}".freeze
      UNKNOWN_KIND = "the writes of a call hold %<path>s, which is neither a file, a directory, a link nor a " \
                     "deletion, so #{LOST}".freeze
      UNMARKED = "cannot tell which directories the call replaced, since getfattr failed: %<reason>s"
      UNREADABLE = "the writes of a call hold %<path>s, which cannot be read, so #{LOST}".freeze
      STOPPED = "keeping the writes of a call stopped part way: %<reason>s, so part of the lease may already have " \
                "changed and the rest of the writes are not in it; they are dropped when its hold ends"
      OPAQUE = /overlay\.opaque="y"/
      DECOYED = "%<path>s is a secret file the sandbox shows as a decoy, so the call's change to it was not kept and " \
                "the lease's file is unchanged."
      NO_LAYER = ->(_call) { DecoyLayer::NONE }
      # Built outside the overlay, so they last the lease and not the call.
      OUTSIDE = %w[target].freeze

      # One call holds a lease at a time, and so does one in-process write. An overlay is mounted over the very
      # tree a write would change, so a write that overlapped a call would land in the lower under the mount, and
      # 2 calls at once would each mount over the other's writes.
      class Gate
        def initialize
          @lock = Mutex.new
          @changed = ConditionVariable.new
          @holder = nil
        end

        # @param id [String] the call's; a call that holds the lease already holds it again, for each stage of a
        #   pipeline
        # @return [void]
        def enter(id)
          @lock.synchronize do
            @changed.wait(@lock) until @holder.nil? || @holder == id
            @holder = id
          end
        end

        # @param id [String]
        # @return [void]
        def leave(id)
          @lock.synchronize do
            @holder = nil if @holder == id
            @changed.broadcast
          end
        end

        # @yield once nothing holds the lease, and nothing takes it until the block returns
        # @return [Object] the block's value
        def exclusive
          token = Object.new
          enter(token)
          yield
        ensure
          leave(token)
        end
      end
      private_constant :Gate

      # The upper and work directory of one stage of one call: a pipeline's stages each mount their own, since
      # the kernel refuses a second mount of the same upper while the first is in use.
      Stage = Data.define(:upper, :work, :masked, :served)
      private_constant :Stage

      # @param lease [Isolation::Lease] with a checkout of its own, which is the lower
      # @param probe [#supports?] answers whether bwrap mounts an overlay here; asked at {#start}, where a no is
      #   journaled
      # @param tmp [String] where the uppers live, beside no lease, so landing never reads them
      # @param keep [Boolean] whether each call's writes are copied into the lease as the call ends
      # @param layer [#call] answers the call's decoy layer, which lies over the lease and whose files the call's
      #   writes never reach the lease at
      def initialize(lease:, probe:, tmp: Dir.tmpdir, keep: true, layer: NO_LAYER)
        @lower = lease.origin.path
        @probe = probe
        @tmp = tmp
        @keep = keep
        @layer = layer
        @gate = Gate.new
        @stages = Hash.new { |hash, id| hash[id] = [] }
        @pending = []
      end

      # @return [Boolean] whether a call's writes land in an upper; false means the shadow-git snapshot undoes them
      def active? = !@dir.nil?

      # @return [void]
      def start
        return unless @probe.supports?(:overlay)

        @dir = Dir.mktmpdir("lain-overlay", @tmp)
      end

      # @return [void]
      def stop
        discard_pending
        remove(@dir) if @dir
        @dir = nil
      end

      # Holds the lease for the call, and makes the upper its next stage mounts. A part has no hook before the argv,
      # and this runs once per stage, before {#binds} is read.
      #
      # @param call [#checkout, #call_id] `:ro` mounts nothing, since it can write nothing
      # @return [Array<String>] no words
      def prefix(call)
        return [] unless mounts?(call)

        @gate.enter(call.call_id)
        @stages[call.call_id] << new_stage(@layer.call(call))
        []
      end

      # @param call [#checkout, #call_id]
      # @return [Array<String>] none until {#prefix} made the stage, since the unit's mask also reads this
      def binds(call)
        stage = mounts?(call) && @stages.fetch(call.call_id, []).last
        return [] unless stage

        ["--overlay-src", @lower, *@layer.call(call).words, "--overlay", stage.upper, stage.work, @lower, *outside]
      end

      # Ends the call: its writes go into the lease, or wait for {#keep} or {#undo}, and the lease is free again.
      #
      # @return [Array<String>] a note when the writes could not be kept, since the call must say so
      def after(call, **)
        stages = @stages.delete(call.call_id)
        return [] unless stages

        settled(stages)
      ensure
        @gate.leave(call.call_id) if mounts?(call)
      end

      # Drops every write since the last {#keep} or {#undo}.
      #
      # @return [void]
      def undo
        settle { discard_pending }
      end

      # Copies every write since the last {#keep} or {#undo} into the lease, deletions included, and none of the
      # whiteouts and attributes the overlay marks them with.
      #
      # @return [void]
      # @raise [Error] naming a link out of the lease or an entry of no known kind, with nothing copied
      def keep
        settle { keep_stages(@pending.dup).tap { discard_pending } }
      end

      # Waits for the call that holds the lease, and holds the next out, while the block writes the lease.
      #
      # @yield
      # @return [Object] the block's value
      def writing(&block) = @gate.exclusive(&block)

      private

      def mounts?(call) = active? && call.checkout == :rw

      def new_stage(layer)
        dir = Dir.mktmpdir("call", @dir)
        Stage.new(upper: File.join(dir, "upper"), work: File.join(dir, "work"), masked: layer.masked,
                  served: layer.served).tap do |stage|
          FileUtils.mkdir([stage.upper, stage.work])
        end
      end

      def settle(&block)
        @gate.exclusive(&block) if active?
      end

      def settled(stages)
        return kept(stages) if @keep

        @pending.concat(stages)
        []
      end

      # What was not kept stays in its upper, so a refusal or a failed copy never costs the call's writes.
      def kept(stages)
        dropped = keep_stages(stages)
        stages.each { discard(_1) }
        dropped.map { format(DECOYED, path: Utf8.escaped(_1)) }
      rescue Error => e
        @pending.concat(stages)
        [e.message]
      end

      # Everything that can be known is checked before the first byte is copied, so a refusal is of the whole keep.
      # A directory's mode is applied last, since one the call made read-only could not be written into otherwise.
      #
      # @return [Array<String>] each decoyed file whose change was left out
      def keep_stages(stages)
        masked = stages.flat_map(&:masked).uniq
        covered, copies, found = sorted(stages, masked)
        found.each { refuse(_1) }
        opaque = found.select { replaces?(_1) }
        replaced = replaced_of(opaque, masked)
        found.each { copy(_1, replaced) }
        modes(found)
        [*left_out(masked, covered + opaque), *copies.map { _1[1] }].uniq
      rescue SystemCallError => e
        raise Error, format(STOPPED, reason: Utf8.escaped(e.message))
      end

      def discard_pending
        @pending.each { discard(_1) }
        @pending.clear
      end

      def discard(stage) = remove(File.dirname(stage.work))

      # The kernel leaves a directory in the work one that nobody may enter, and a call may leave one read-only,
      # which rm_rf then skips without a word. Find yields a directory before it reads it.
      def remove(dir)
        Find.find(dir) { File.chmod(0o700, _1) if File.lstat(_1).directory? }
        FileUtils.rm_rf(dir)
      rescue Errno::ENOENT
        nil
      end

      def outside = OUTSIDE.map { File.join(@lower, _1) }.select { File.directory?(_1) }.flat_map { ["--bind", _1, _1] }

      def entries(upper)
        found = []
        Find.find(upper, ignore_error: false) do |path|
          found << [path, path.delete_prefix("#{upper}/"), File.lstat(path)] unless path == upper
        end
        found
      end

      def refuse(entry)
        path, rel, stat = entry
        raise Error, format(UNKNOWN_KIND, path: Utf8.escaped(rel)) unless known?(stat)
        raise Error, format(UNREADABLE, path: Utf8.escaped(rel)) if stat.file? && !File.readable?(path)

        refuse_link(path, rel) if stat.symlink?
      end

      def refuse_link(path, rel)
        link = File.readlink(path)
        return if Landing.under?(File.expand_path(link, File.dirname(File.join(@lower, rel))).b, @lower.b)

        raise Error, format(ESCAPES, path: Utf8.escaped(rel), target: Utf8.escaped(link))
      end

      # The decoyed file itself, or what would remove or replace a directory holding one; a directory the call only
      # wrote inside is kept, and its decoyed files are left out one by one.
      def covers?(entry, masked)
        _, rel, stat = entry
        masked.any? { |file| file == rel || (Landing.under?(file, rel) && !stat.directory?) }
      end

      # What covers a decoyed file, what copies a decoy's bytes, and the rest, which is kept.
      def sorted(stages, masked)
        served = stages.flat_map(&:served).to_set
        covered, rest = stages.flat_map { entries(_1.upper) }.partition { covers?(_1, masked) }
        [covered, *rest.partition { served_copy?(_1, served) }]
      end

      def left_out(masked, over) = masked.select { |file| over.any? { Landing.under?(file, _1[1]) } }

      # A decoy's bytes the call copied under another name would land in the lease as a file of their own.
      def served_copy?(entry, served)
        path, _, stat = entry
        stat.file? && served.any? { _1.bytesize == stat.size } && served.include?(File.binread(path))
      end

      # A directory holding a decoyed file is never emptied whole, since the lease's file would go with it.
      def replaced_of(opaque, masked)
        opaque.select { |entry| masked.none? { Landing.under?(_1, entry[1]) } }.map(&:first)
      end

      def known?(stat) = stat.file? || stat.directory? || stat.symlink? || whiteout?(stat)

      # What a deletion leaves in the upper is a character device numbered 0, 0.
      def whiteout?(stat) = stat.chardev? && stat.rdev.zero?

      def copy(entry, replaced)
        path, rel, stat = entry
        into = File.join(@lower, rel)
        if whiteout?(stat) then FileUtils.rm_rf(into)
        elsif stat.directory? then directory(into, replaced.include?(path))
        elsif stat.symlink? then replace(into) { File.symlink(File.readlink(path), into) }
        else replace(into) { FileUtils.cp(path, into, preserve: true) }
        end
      end

      # A directory the call emptied and made again hides what the lower held there.
      def directory(into, opaque)
        FileUtils.rm_rf(into) if opaque || (!File.directory?(into) && present?(into))
        FileUtils.mkdir_p(into)
      end

      def replaces?(entry)
        path, rel, stat = entry
        stat.directory? && File.directory?(File.join(@lower, rel)) && opaque?(path)
      end

      def modes(found)
        found.select { _1.last.directory? }.each do |_, rel, stat|
          File.chmod(stat.mode & 0o7777, File.join(@lower, rel))
        end
      end

      def present?(path) = File.exist?(path) || File.symlink?(path)

      def replace(into)
        FileUtils.rm_rf(into)
        yield
      end

      def opaque?(path)
        out, status = Open3.capture2e(::Lain::Exec::SecretNames.unset, "getfattr", "-h", "-d", "-m", "overlay.opaque",
                                      path)
        raise Error, format(UNMARKED, reason: out.strip) unless status.success?

        OPAQUE.match?(out)
      rescue SystemCallError => e
        raise Error, format(UNMARKED, reason: e.message)
      end
    end
  end
end
