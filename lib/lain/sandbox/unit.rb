# frozen_string_literal: true

require "async"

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
      def hidden = Hidden.new(parts: parts.viewed, roots: [*Argv.roots(home), *masks])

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
