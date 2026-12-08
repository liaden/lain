# frozen_string_literal: true

require "async"
require "fileutils"
require "securerandom"

module Lain
  module Sandbox
    # What one sandbox is kept for, a chat: the parts it is built from, their start and stop, and the runtime
    # directory they put sockets in.
    class Unit
      # The unit of a run whose bash is in no sandbox.
      class None
        # @return [Array<Part>]
        def parts = [].freeze

        # @return [Grants::None]
        def grants = Grants::NONE

        # @return [void]
        def start = nil

        # @param _crash [Exception, nil]
        # @return [void]
        def stop(_crash = nil) = nil
      end

      NONE = None.new.freeze

      OVERLAP = "--boundary sandbox cannot run a lease at %<path>s: it holds %<held>s, the chat's checkout or the " \
                "home, so the lease would show what the chat's sandbox does not"
      OVERLAP_UNKNOWN = "cannot tell where the lease at %<path>s lands: %<reason>s"

      # What ends the chat or the call rather than failing it; an Interrupt is a SignalException and is ranked apart.
      LEAVING = [SystemExit, SignalException, ::Async::Cancel].freeze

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

      # What a unit may bind read-write, and what else it must empty so that nothing it hides reads elsewhere: both
      # compared by spelling and by mount, since the same files can be mounted at 2 places.
      class Bindable
        ELSEWHERE = "Start lain in a project directory, or run it with --boundary ladder"
        SHOWS = "--boundary sandbox cannot run with the root %<root>s, since the sandbox would show %<shown>s, " \
                "which it is there to hide. #{ELSEWHERE}".freeze
        KERNELS = "--boundary sandbox cannot run with the root %<root>s, since it is the kernel's and no project. " \
                  "#{ELSEWHERE}".freeze
        UNCOMPARED = "--boundary sandbox cannot run with the root %<root>s and the home %<home>s, since it cannot " \
                     "tell whether the 1 holds the other. #{ELSEWHERE}".freeze
        UNEMPTIED = "--boundary sandbox cannot run, since files of your home are mounted at %<path>s, which it " \
                    "cannot empty: %<reason>s. Unmount it, or run lain with --boundary ladder"
        NO_DIRECTORY = "it is not a directory"
        # Each holds what the kernel answers, and the sandbox's own stand in for the first 2.
        KERNEL = %w[/proc /dev /sys].freeze
        # No call runs without these, so none is emptied, whatever is mounted there.
        SYSTEM = (KERNEL + %w[/usr /bin /sbin /lib /lib64]).freeze
        # Nor without this, but a directory below it can be the home's. A container's hosts is a file there.
        ETC = "/etc"

        # Files of the home read where nothing can be mounted over them.
        class Unemptied < Error
          # @return [String] the path, escaped, and why
          attr_reader :path, :reason

          # @param path [String]
          # @param reason [String]
          def initialize(path, reason)
            @path = Utf8.escaped(path)
            @reason = reason
            super(format(UNEMPTIED, path: @path, reason:))
          end
        end

        # A root and a home that cannot be told apart.
        class Uncompared < Error
          # @param root [String]
          # @param home [String]
          def initialize(root, home) = super(format(UNCOMPARED, root: root.inspect, home: home.inspect))
        end

        # @param root [String] absolute
        # @param home [String]
        # @param mounts [Mountinfo, Mountinfo::Identity]
        # @raise [Uncompared] when the 2 cannot be compared
        def initialize(root, home, mounts:)
          raise Uncompared.new(root, home) unless root.start_with?(File::SEPARATOR) && [root, home].none? { nul?(_1) }

          @landing = File.expand_path(Landing.real(root))
          @home = Landing.real(home)
          @emptied = Argv.roots(home) + Hidden::OWN
          @names = [*@emptied, home].then { _1 + _1.map { |path| Landing.real(path) } }
          @mounts = mounts
        rescue ArgumentError, EncodingError
          raise Uncompared.new(root, home)
        end

        # @return [String] where the root lands
        # @raise [Error] when that shows what the sandbox hides, or is the kernel's, or a mask cannot be made
        def bound
          shown = @names.find { shows?(_1) } || others.find { beneath?(_1) && !own?(_1) } || held
          raise Error, format(SHOWS, root: text(@landing), shown: text(shown)) if shown
          raise Error, format(KERNELS, root: text(@landing)) if KERNEL.any? { kernels?(_1) }

          masks
          @landing
        end

        # @return [Array<String>] each directory outside the emptied ones where files of the home read
        # @raise [Unemptied] when 1 is no directory, so nothing can be mounted over it
        def masks
          @masks ||= topmost((homes + theirs.reject { system?(_1) }).uniq.reject { |path| spared?(path) })
                     .select { emptiable?(_1) }.freeze
        end

        private

        def text(path) = Utf8.escaped(path)

        # No file can hold a NUL in its path, and Landing.real answers such a path as given rather than refuse it.
        def nul?(path) = path.include?("\0")

        def under?(path, above) = Landing.under?(path.b, above.b)

        # The checkout is bound over what is beneath it, and the rest starts empty already.
        def spared?(path) = beneath?(path) || @emptied.any? { under?(path, _1) }

        def beneath?(path) = under?(path, @landing)

        # A compare that cannot be made answers nil, and is a hit here.
        def shows?(name)
          Approval::Root.new(@landing).holds(name) != false || @mounts.holds?(@landing, name) ||
            @mounts.shown(name).any? { beneath?(_1) }
        end

        def others = homes + theirs

        def homes = @homes ||= @mounts.shown(@home) + @mounts.parts(@home)

        def theirs = @theirs ||= within.flat_map { elsewhere(_1) }.uniq

        # Each mount below the home, but for the checkout's own.
        def within = @within ||= @mounts.below(@home).reject { beneath?(_1) }

        # What is mounted of a disk that holds the system's is not the home's for that disk being mounted there too:
        # a disk at ~/d, 1 directory of it at /usr and 1 at /data, leaves /data shown.
        def elsewhere(path)
          systems = [*SYSTEM, ETC].any? { @mounts.holds?(path, _1) }
          @mounts.shown(path) + (systems ? [] : @mounts.parts(path))
        end

        # A checkout spelled inside the home is the human's choice of those files.
        def held = under?(@landing, @home) ? nil : within.find { own?(_1) }

        # By spelling, since a disk can hold both what is the system's and what is the home's.
        def system?(path)
          SYSTEM.any? { under?(path, _1) || under?(_1, path) } || path == ETC ||
            (under?(path, ETC) && file?(path))
        end

        def file?(path)
          File.lstat(path).file?
        rescue SystemCallError
          false
        end

        # What is below an emptied directory goes with it, a file too.
        def topmost(paths)
          kept = paths.to_set(&:b)
          paths.reject { |path| Pathname.new(path.b).ascend.drop(1).any? { kept.include?(_1.to_s.b) } }
        end

        def own?(path) = @mounts.holds?(@landing, path)

        def kernels?(kernel) = under?(@landing, kernel) || @mounts.holds?(kernel, @landing)

        # What is not there, or is out of this user's reach, reads to no call either.
        def emptiable?(path)
          File.lstat(path).directory? || raise(Unemptied.new(path, NO_DIRECTORY))
        rescue Errno::ENOENT, Errno::EACCES
          false
        rescue SystemCallError => e
          raise Unemptied.new(path, Error.reason_of(e))
        end
      end

      # Where lain keeps what a call must not write (every project's grants, a checkout's link census), compared
      # with the root by spelling and by mount.
      class Apart
        TOGETHER = "--boundary sandbox cannot run with the root %<root>s and lain's %<held>s in %<dir>s, since " \
                   "a command could write its own %<held>s. Keep lain's state outside the project (XDG_STATE_HOME), " \
                   "or run lain with --boundary ladder"
        UNKNOWN = "--boundary sandbox cannot run with lain's %<held>s in %<dir>s, since it cannot tell where " \
                  "that is: %<reason>s"

        # @param root [String] where it lands
        # @param mounts [Mountinfo, Mountinfo::Identity]
        def initialize(root, mounts:)
          @root = root
          @mounts = mounts
        end

        # @param dir [String] absolute, there yet or not
        # @param held [String] what lain keeps there, as the refusal names it
        # @return [void]
        # @raise [Error] when either holds the other, or it cannot be told
        def check(dir, held: "grants")
          landing = Landing.eventual(dir, cwd: File::SEPARATOR).first
          return unless [[@root, landing], [landing, @root]].any? { |above, path| holds?(above, path) }

          raise Error, format(TOGETHER, root: Utf8.escaped(@root), dir: Utf8.escaped(landing), held:)
        rescue SystemCallError => e
          raise Error, format(UNKNOWN, dir: Utf8.escaped(dir), reason: Error.reason_of(e), held:)
        rescue Landing::Dangling => e
          raise Error, format(UNKNOWN, dir: Utf8.escaped(dir), reason: e.message, held:)
        end

        private

        def holds?(above, path) = Landing.under?(path.b, above.b) || @mounts.holds?(above, path)
      end

      # @param root [String] absolute
      # @param home [String]
      # @param mounts [Mountinfo, Mountinfo::Identity]
      # @return [String] where the root lands
      # @raise [Error] as {Bindable#bound}
      def self.bindable(root, home, mounts: Mountinfo.read) = Bindable.new(root, home, mounts:).bound

      # @param root [String] the checkout, absolute
      # @param paths [Paths] whose runtime dir holds the unit's, and whose state holds the project's grants
      # @param journal [#<<]
      # @param rest [Hash] what {#initialize} takes past these, which includes the keywords {Parts.standard} takes
      # @return [Unit]
      def self.for_chat(root:, paths:, journal:, **rest)
        new(root:, paths:, dir: RuntimeDir.for(paths), journal:, grants: -> { Grants.for(root:, paths:) }, **rest)
      end

      # @return [String]
      attr_reader :root, :home
      # @return [Paths]
      attr_reader :paths
      # @return [#<<]
      attr_reader :journal
      # @return [Array<String>] each directory emptied beside {Argv.roots}, since files of the home read there
      attr_reader :masks
      # @return [Grants] the project's
      attr_reader :grants
      # @return [#supports?] what the box offers
      attr_reader :probe
      # @return [Mountinfo, Mountinfo::Identity] the one read when the unit was built
      attr_reader :mounts

      # @param root [String] the checkout, absolute; bound where it lands, since a call's cwd is read there too
      # @param dir [RuntimeDir]
      # @param journal [#<<]
      # @param grants [#call] answers the project's grants, asked once the root is known to be one that can be bound
      # @param home [String] the user's home, which the sandbox hides
      # @param paths [Paths] lain's own directories, which no grant may bind
      # @param mounts [Mountinfo, Mountinfo::Identity] read once, so a mount made after the launch is not known
      # @param lease [Isolation::Lease, nil] the one this unit runs the calls of, which {Parts.for_lease} builds for
      # @param probe [#supports?] what the box offers; shared with a lease's unit, which asks it for an overlay
      # @param approved [Packages::Approved, nil] the project's, which a lease's unit shares with the chat's; none opens
      #   the store of this unit's own root
      # @param parts [#call, nil] `(unit:, root:, home:)` answers a {Parts::Fold}; none builds
      #   {Parts.standard} with `keywords`
      # @param keywords [Hash] what {Parts.standard} takes past `unit:`, `root:` and `home:`, which it refuses a
      #   misspelling of when the parts are built
      # @raise [Error] as {.bindable} and {Apart#check}, so no argv is ever built over such a root
      def initialize(root:, paths:, dir:, journal:, grants:, home:, mounts: Mountinfo.read, lease: nil,
                     probe: Confine::Probe::None.new, approved: nil, parts: nil, **keywords)
        @root, @masks = Bindable.new(root, home, mounts:).then { [_1.bound, _1.masks] }
        @paths = paths
        @dir = dir
        @journal = journal
        @grants = grants.call
        keep_apart(mounts)
        @home = home
        @mounts = mounts
        @parts_builder = parts
        @keywords = keywords
        @lease = lease
        @approved = approved
        @probe = probe
        @started = []
      end

      # @param lease [Isolation::Lease] with a checkout of its own
      # @return [Unit] over that checkout, with this one's journal, grants and home, and a runtime directory of its own
      # @raise [Error] as {#initialize}
      def for_lease(lease)
        path = refuse_overlap(lease.origin.path)
        self.class.new(root: path, paths: @paths, dir: @dir.sibling, journal:, grants: -> { grants }, home:,
                       mounts: @mounts, lease:, probe:, approved:, parts: @parts_builder, **@keywords,
                       first_contact: method(:first_contact))
      end

      # @return [Packages::Approved] what may be held without asking, one for the project and so shared with a lease
      def approved
        @approved ||= Packages::Approved.new(path: File.join(store_dir, Packages::Approved::STORE))
      end

      # @return [String] what its runtime directory is named by
      def id = File.basename(@dir.path)

      # @return [String]
      def runtime_dir = @dir.path

      # @return [void]
      # @raise [Error] as {RuntimeDir#remake}
      def remake_runtime_dir = @dir.remake

      # @return [Parts::Fold] built once
      def parts = @parts ||= built

      # @return [Proxy::Floor] the one the unit's proxy checks addresses with
      def floor = proxy.floor

      # @return [#call] what the unit's proxy asks of a host no grant covers
      def first_contact = proxy.first_contact

      # @return [void]
      # @raise [Error] when the runtime directory cannot be made
      # @raise [Project::Trust::Untrusted, Config::Refusal] when a config that grants cannot be read, so no call runs
      def start
        grants.declared
        [@dir, *parts].each do |part|
          part.start
          @started << part
        end
      end

      # A part that fails is journaled and never raises, so a stop cannot replace the crash it runs beside. What
      # {#in_turn} surfaces goes on once every part has stopped.
      #
      # @param crash [Exception, nil] what is unwinding past the caller
      # @return [void]
      def stop(crash = nil)
        in_turn(@started.slice!(0..).reverse, unwinding: crash, &:stop)
      end

      # Holds the lease's overlay still while the block writes the checkout it is mounted over.
      #
      # @yield
      # @return [Object] the block's value
      def writing(&block)
        parts.overlay.writing(&block)
      end

      # @return [Hidden]
      def hidden = Hidden.new(parts:, roots: [*Argv.roots(home), *masks])

      # Yields every part, whatever an earlier one raises or throws. An exit, a cancel or an interrupt waits for the
      # rest and then goes on, the first of them, an exit or a cancel before any other and an interrupt after. A
      # throw goes on only when nothing else does.
      #
      # @param parts [Array<Part>]
      # @param unwinding [Exception, nil] what is already unwinding: an interrupt yields to it, and everything yields
      #   to an exit or a cancel, so neither is ever swallowed. Passed in, since `$!` also holds one just rescued.
      # @yieldparam part [Part]
      # @return [Array] each block's value, nil where it failed
      def in_turn(parts, unwinding: nil, &block)
        raised = []
        values = each_guarded(parts, raised, &block)
      ensure
        surface(raised, unwinding, thrown: values.nil?)
      end

      private

      def proxy = parts.proxy

      attr_reader :store_dir

      def keep_apart(mounts)
        @store_dir = Packages::Approved.dir_for(paths, @root)
        apart = Apart.new(@root, mounts:)
        @grants.dirs.each { apart.check(_1) }
        apart.check(store_dir, held: "package store")
        apart.check(@paths.run_later_dir(@root), held: "link census")
      end

      def built
        fold = (@parts_builder || standard).call(unit: self, root:, home:)
        @lease ? Parts.for_lease(lease: @lease, probe:, parts: fold) : fold
      end

      # The run-later binds ask whether the overlay is on, which only the built parts can say.
      def standard
        keywords = @keywords
        lambda do |unit:, root:, home:|
          Parts.standard(unit:, root:, home:, overlaid: -> { unit.parts.overlay.active? }, **keywords)
        end
      end

      # A lease that holds the chat's checkout or the home would show a call what the chat's sandbox hides.
      def refuse_overlap(path)
        landing = Landing.eventual(path, cwd: File::SEPARATOR, facts: FileFacts::LIVE).first
        held = [@root, Landing.real(@home)].find { Landing.under?(_1.b, landing.b) }
        return landing unless held

        raise Error, format(OVERLAP, path: Utf8.escaped(landing), held: Utf8.escaped(held))
      rescue SystemCallError, Landing::Dangling => e
        raise Error, format(OVERLAP_UNKNOWN, path: Utf8.escaped(path), reason: e.message)
      end

      # A throw is no exception, so only an ensure sees it.
      def each_guarded(parts, raised, &block)
        return [] if parts.empty?

        begin
          value = guarded(parts.first, raised, &block)
        ensure
          rest = each_guarded(parts.drop(1), raised, &block)
        end
        [value, *rest]
      end

      def guarded(part, raised)
        begin
          yield part
        rescue StandardError, ScriptError => e
          record(part, e)
          nil
        end
      rescue Exception => e # rubocop:disable Lint/RescueException
        raised << e
        nil
      end

      def surface(raised, unwinding, thrown:)
        error = raised.find { leaving?(_1) } || raised.find { !_1.is_a?(Interrupt) }
        error ||= raised.first unless unwinding
        raise error if error && (unwinding.nil? || crash?(unwinding))
        raise unwinding if thrown && unwinding
      end

      def leaving?(error) = LEAVING.any? { error.is_a?(_1) } && !error.is_a?(Interrupt)

      def crash?(error) = !leaving?(error) && !error.is_a?(Interrupt)

      # A chat closing after a signal may find its journal already closed.
      def record(part, error)
        @journal << Telemetry::CapabilityDegraded.new(capability: :sandbox_part, requirer: part.class.name,
                                                      provider: "#{error.class}: #{error.message}")
      rescue StandardError
        nil
      end
    end
  end
end
