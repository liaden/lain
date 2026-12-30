# frozen_string_literal: true

module Lain
  module Sandbox
    # Each secret file the session's path policy names in the checkout reads as its decoy in the box, bound read-only
    # over it ({Confine::MaskList} lists them, {Confine::Decoys} says what each reads as), and nothing is asked. The
    # list is asked at each call, so a secret made after launch is covered from the next one. A tracked file the work
    # tree holds as its recorded blob is left as itself, since `git show` prints it anyway. The index is recorded as
    # the first unit starts and again after it moves outside any call, so a blob a call stages never counts.
    #
    # It comes last, so no later bind shows a file again. A decoy beneath a writable directory is pinned by binding
    # the shallowest directory between it and the checkout over itself, past any an earlier part mounts at, under or
    # above. In a lease's overlay the decoys are a {DecoyLayer} instead, and the copy-back leaves them out. Every
    # hard link of a decoyed file in the checkout is decoyed too, wherever the listing stops walking.
    #
    # {Confine::DecoyGuard} keeps a decoy out of git's index; a tracked one is padded to its blob's size.
    class CheckoutSecrets
      include Part

      # What a unit with no checkout decoys holds: a lease's overlay then lays no layer.
      class None
        include Part

        def initialize = freeze

        # @param _call [#call_id]
        # @return [DecoyLayer::None]
        def layer_for(_call) = DecoyLayer::NONE
      end

      REFUSED = "%<path>s is a secret file the sandbox shows as a decoy, so the write to it was refused and the file " \
                "on disk is unchanged."
      REFUSALS = [*RunLaterBinds::REFUSALS, "Permission denied"].freeze
      # GNU sed 4.9's `-i` names only the file it staged the edit in, beside the one it could not replace.
      SED_STAGED = /\Ased: cannot rename (.*sed\w{6}): Device or resource busy$/
      OVERMASK = "it lands on the checkout or above it, and a decoy there would empty the checkout"
      UNFOUND = "%<path>s is a secret file with %<links>d hard links, %<found>d of them in the checkout, where lain " \
                "shows each as a decoy; another would read its bytes, so lain ran nothing. Remove the other links, " \
                "or copy the file where they stand."
      FIND_TIMEOUT = 10
      CAPABILITY = :sandbox_checkout_secret
      # A write within one clock tick of the last leaves the stamp as it was, so a file changed that recently is
      # judged afresh at each call, as {Confine::MaskList} judges a directory; a whole-second clock ticks coarsely.
      COARSE_TICK = 2.0
      FINE_TICK = 0.01

      # A decoyed file has a hard link this part cannot decoy.
      class UnfoundLink < Error; end

      # Each checkout's index blobs, held for the life of the process and asked again only when the index or HEAD
      # moved while no call ran, as a pull does: a blob a call staged is never taken for the one recorded, by a
      # later call or a later unit.
      class Records
        def initialize
          @held = {}
          @running = Hash.new(0)
          @lock = Mutex.new
        end

        # @param top [String]
        # @param stamps [Object] the repository's, as {Confine::DecoyGuard.stamps} answers now
        # @yieldreturn [Hash{String => String}] the blobs, asked when none is held or the stamps moved outside a call
        # @return [Hash{String => String}]
        def for(top, stamps)
          @lock.synchronize do
            blobs, seen = @held[top]
            return blobs if blobs && (seen == stamps || @running[top].positive?)

            yield.freeze.tap { @held[top] = [_1, stamps] }
          end
        end

        # @param top [String]
        # @return [void]
        def enter(top) = @lock.synchronize { @running[top] += 1 }

        # A move made inside the call is the call's own, so the stamps it left are the ones the next call compares.
        #
        # @param top [String]
        # @param stamps [Object]
        # @return [void]
        def leave(top, stamps)
          @lock.synchronize do
            @running[top] -= 1
            @held[top] = [@held[top].first, stamps] if @held.key?(top)
          end
        end
      end
      RECORDS = Records.new

      Snapshot = Data.define(:binds, :env, :guard, :decoyed, :parents, :layer)
      Taken = Data.define(:stamps, :entries, :pristine, :parents)
      NOTHING = Snapshot.new(binds: [].freeze, env: {}.freeze, guard: Confine::DecoyGuard::NONE, decoyed: {}.freeze,
                             parents: [].freeze, layer: DecoyLayer::NONE)
      private_constant :Records, :RECORDS, :Snapshot, :Taken, :NOTHING

      # @param root [String] the checkout, absolute
      # @param list [#masks, #prime] the session's listing of the checkout's secret files
      # @param hidden_roots [Array<String>] each directory the sandbox starts empty, where a mask is absent already
      # @param overlaid [#call] whether a lease's overlay is on, asked at each call since it starts after the parts
      # @param earlier [#call] the words of the parts before this one, given the call
      # @param decoy_files [DecoyFiles] where the decoys' bytes are bound from
      # @param journal [#<<] where a mask that would empty the checkout or has an unlisted link is said, once
      # @param decoys [Confine::Decoys]
      # @param tmp [String] where a lease's decoy layer is made
      def initialize(root:, list:, hidden_roots:, overlaid:, earlier:, decoy_files:, journal:,
                     decoys: Confine::Decoys.new, tmp: Dir.tmpdir)
        @root = root
        @list = list
        @hidden_roots = hidden_roots
        @overlaid = overlaid
        @earlier = earlier
        @decoy_files = decoy_files
        @journal = journal
        @decoys = decoys
        @tmp = tmp
        @asking = Mutex.new
        @held = Mutex.new
        @snapshots = {}
        @told = Set.new
        @last = nil
      end

      # The first classification runs off the chat's thread, so a slow one does not land on the first call.
      #
      # @return [void]
      def start
        @list.prime
        recorded
        nil
      end

      # @param call [#call_id, #checkout]
      # @return [void]
      # @raise [StandardError] whatever the policy or the listing raises, so nothing runs unmasked
      def arm(call)
        return if call.call_id == CallContext::NONE_ID

        snapshot = snapshot_of(call, guarded: true)
        @held.synchronize { @snapshots[call.call_id] = snapshot }
        RECORDS.enter(top)
        nil
      end

      # @param call [#call_id, #checkout]
      # @return [Array<String>] each parent bind, then each decoy, then the guard's attributes file
      def binds(call) = snapshot_for(call).binds

      # @param call [#call_id]
      # @return [Hash{String => String}] the guard's git config, which keeps a tracked decoy its blob
      def env(call) = snapshot_for(call).env

      # @param call [#call_id]
      # @return [DecoyLayer, DecoyLayer::None] the armed call's decoys as a layer of a lease's overlay
      def layer_for(call) = @held.synchronize { @snapshots[call.call_id] }&.layer || DecoyLayer::NONE

      # @param call [#call_id]
      # @param capture [::Lain::Exec::Capture, nil] nil when the call did not finish
      # @param command [String, Shell::Term, nil] what ran, whose named paths are told
      # @param cwd [String, nil] where it ran
      # @return [Array<String>] the guard's repairs, a note for each decoy a write was refused at, then one for each
      #   decoyed path the command named
      def after(call, capture: nil, command: nil, cwd: nil, **)
        snapshot = @held.synchronize { @snapshots.delete(call.call_id) }
        return [] unless snapshot

        typed = typed_paths(command, cwd)
        [*settled(snapshot.guard), *refused(snapshot, capture, typed, cwd), *named(snapshot, typed)]
      ensure
        snapshot&.layer&.remove
        RECORDS.leave(top, Confine::DecoyGuard.stamps(top)) if snapshot
      end

      private

      def settled(guard)
        settled = guard.settle
        tell(top, Confine::DecoyGuard::NO_ATTR_SOURCE) if settled.unshielded
        settled.notes
      end

      def snapshot_for(call) = @held.synchronize { @snapshots[call.call_id] } || snapshot_of(call, guarded: false)

      def snapshot_of(call, guarded:)
        kept = @asking.synchronize { @list.masks }.map(&:path).select { kept?(_1) }
        return NOTHING if kept.empty?

        taken = taken(call, kept)
        files = taken.entries.reject { taken.pristine.include?(_1.first) }
        guard = guarded ? guard_of(taken) : Confine::DecoyGuard::NONE
        layered, bound = split(call, files, guarded)
        layer = DecoyLayer.build(root: top, files: layered, tmp: @tmp)
        snapshot(call, bound, guard, taken.parents.call(bound), layer:, decoyed: files.select(&:last))
      end

      # Reused while the masks, their files, the repo and the earlier parts' words hold, since a chat's calls mostly
      # find the checkout as the last one left it.
      def taken(call, kept)
        held = @earlier.call(call).select { _1.start_with?(File::SEPARATOR) && inside?(_1) }
        stamps = [kept, call.checkout, @overlaid.call, held, Confine::DecoyGuard.stamps(top), *kept.map { stamp(_1) }]
        last = @held.synchronize { @last }
        return last if last&.stamps == stamps && stamps.none?(&:nil?)

        fresh(call, kept, stamps).tap { |taken| @held.synchronize { @last = taken } }
      end

      def fresh(call, kept, stamps)
        entries = linked(@decoys.entries(kept))
        guard = guarded_of(entries)
        sized = sized(entries, guard)
        parents = {}
        Taken.new(stamps:, entries: sized, pristine: guard.pristine(recorded).to_set,
                  parents: ->(bound) { parents[bound.map(&:first)] ||= parents_of(bound.map(&:first), call) })
      end

      def stamp(path)
        stat = File.lstat(path)
        changed = [stat.mtime, stat.ctime].max
        tick = changed.nsec.zero? ? COARSE_TICK : FINE_TICK
        [stat.dev, stat.ino, stat.size, stat.nlink, stat.mtime, stat.ctime] if Time.now - changed >= tick
      rescue SystemCallError
        nil
      end

      def recorded = RECORDS.for(top, Confine::DecoyGuard.stamps(top)) { Confine::DecoyGuard.recorded(root: top) }

      # A hard link reads the same bytes as the mask, so every name of it in the checkout is decoyed too.
      def linked(entries)
        extra = entries.select(&:last).flat_map do |path, bytes|
          links_of(path).select { kept?(_1) }.map { [_1, bytes].freeze }
        end
        [*entries, *extra].uniq(&:first)
      end

      # Found by inode, since the listing skips the directories it prunes, and found whole or the call fails. A bind
      # mount inside the checkout can show a name twice, so more names than links is not a failure.
      def links_of(path)
        stat = File.stat(path)
        return [] if stat.nlink < 2 || !inside?(path)

        found = found_links(stat)
        if found.size < stat.nlink
          raise UnfoundLink, format(UNFOUND, path: Utf8.escaped(relative(path)), links: stat.nlink, found: found.size)
        end

        found.reject { Landing.real(_1).b == Landing.real(path).b }
      end

      def found_links(stat)
        find = Shell::Out.new("find", top, "-xdev", "-inum", stat.ino.to_s, "-print0",
                              environment: ::Lain::Exec::SecretNames.unset, timeout: FIND_TIMEOUT)
        return [] unless Shell::Out.ok?(find.tap(&:run_command))

        find.stdout.b.split("\0").select { same_file?(_1, stat) }
      rescue Shell::Out::Timeout, SystemCallError
        []
      end

      def same_file?(path, stat) = File.lstat(path).then { _1.dev == stat.dev && _1.ino == stat.ino }

      def split(call, files, guarded) = guarded && layered?(call) ? in_lease(files) : [[], files]

      def in_lease(entries) = entries.partition { |path, bytes| bytes && inside?(path) }

      def guard_of(taken) = guarded_of(taken.entries).without(taken.pristine)

      def guarded_of(entries) = Confine::DecoyGuard.before(root: top, masks: entries.select(&:last).to_h, sized: true)

      def sized(entries, guard)
        files = guard.sized(entries.select(&:last).to_h)
        entries.map { |path, bytes| [path, bytes && files.fetch(path)].freeze }
      end

      # As the overlay decides it mounts: a read-only call has none, and is bound as outside a lease.
      def layered?(call) = call.checkout == :rw && @overlaid.call

      def snapshot(call, bound, guard, parents, layer:, decoyed:)
        option = call.checkout == :ro ? "--ro-bind" : "--bind"
        attributes = guard.binds.flat_map { |target, bytes| ["--ro-bind", @decoy_files.path_for(bytes), target] }
        binds = [*parents.flat_map { [option, _1, _1] }, *@decoy_files.binds(bound), *attributes]
        Snapshot.new(binds: binds.freeze, env: guard.env.freeze, guard:, decoyed: decoyed.to_h.freeze,
                     parents: parents.freeze, layer:)
      end

      # One outside the checkout that no emptied directory holds is shown by the read-only root bind, so its decoy
      # matters there too.
      def kept?(path)
        if Landing.under?(top, path)
          tell(path, OVERMASK)
          false
        elsif Landing.under?(path, top) then true
        else
          @hidden_roots.none? { Landing.under?(path, _1) }
        end
      end

      def tell(path, why)
        new = @held.synchronize { @told.add?([path, why]) }
        @journal << Telemetry::CapabilityDegraded.new(capability: CAPABILITY, requirer: path, provider: why) if new
      end

      # A rename beneath the pinned directory carries the decoy's mount along, so one pin a chain holds its decoy.
      def parents_of(files, call)
        chains = files.select { inside?(_1) }.map { between(_1) }.reject(&:empty?)
        return [] if chains.empty? || @overlaid.call

        held = @earlier.call(call).select { _1.start_with?(File::SEPARATOR) && inside?(_1) }
        pins = chains.filter_map { |chain| chain.find { free?(_1, held) } }
        pins.uniq.sort_by { _1.count(File::SEPARATOR) }
      end

      def free?(dir, held) = held.none? { Landing.under?(_1, dir) || Landing.under?(dir, _1) }

      def between(path)
        dir = File.dirname(path)
        inside?(dir) ? [*between(dir), dir] : []
      end

      def inside?(path) = path != top && Landing.under?(path, top)

      def top = @top ||= Landing.real(@root)

      def refused(snapshot, capture, typed, cwd)
        lines = refusal_lines(capture)
        return [] if lines.empty?

        beside = beside_staged(lines, snapshot.decoyed, typed, cwd)
        snapshot.decoyed.keys.select { |path| named?(lines, path, snapshot.parents) || beside.include?(path) }
                .map { |path| format(REFUSED, path: Utf8.escaped(relative(path))) }
      end

      def refusal_lines(capture)
        return [] unless capture

        capture.stderr.dup.force_encoding(Encoding::UTF_8).scrub.each_line
               .select { |line| REFUSALS.any? { line.include?(_1) } }
      end

      def named?(lines, path, parents)
        spelled = [path, *parents.select { Landing.under?(path, _1) }].map { spelling(_1) }
        lines.any? { |line| spelled.any? { line.match?(_1) } }
      end

      # Only where every path typed in that directory is a decoy, since the line could be about any of them.
      def beside_staged(lines, decoyed, typed, cwd)
        dirs = lines.filter_map { _1[SED_STAGED, 1] }.map { File.dirname(File.expand_path(_1, cwd)) }
        dirs.flat_map do |dir|
          there = typed.select { File.dirname(_1) == dir }
          there.all? { decoyed.key?(_1) } ? there : []
        end
      end

      def typed_paths(command, cwd)
        return [] unless command.is_a?(String) && cwd

        Shell::Named.of(command, cwd:, home: nil).paths.map(&:resolved).uniq
      end

      # Only a path the command typed is told, so the note shows the model nothing it did not already type.
      def named(snapshot, typed)
        snapshot.decoyed.slice(*typed).map do |path, bytes|
          template = bytes.empty? ? ::Lain::Exec::Sandboxed::NAMED_EMPTY : ::Lain::Exec::Sandboxed::NAMED_DECOY
          format(template, path: Utf8.escaped(relative(path)))
        end
      end

      # As the shell printed it, absolute or relative, and only the path itself.
      def spelling(path)
        shown = Regexp.union(path, relative(path))
        Regexp.new("(?<![\\w./-])(?:\\.{1,2}/)*#{shown}(?![\\w./-])")
      end

      def relative(path) = path.delete_prefix("#{top}/")
    end
  end
end
