# frozen_string_literal: true

module Lain
  module Sandbox
    # The sandbox units of a chat's leases beside the chat's own. Every child shares the chat's one {Exec}, so the
    # unit a call runs in is named in the env its lease handed it: a command has no field to set it from.
    class Units
      KEY = "LAIN_SANDBOX_UNIT"
      # A cancel must not land between a unit starting and being tracked, or its stop would be skipped.
      SHIELD = lambda do |&block|
        task = Async::Task.current?
        task ? task.defer_stop(&block) : block.call
      end

      GONE = "the sandbox unit %<name>s of this call has stopped, so nothing ran; the call's lease was given back"

      # A lease's unit, started and not yet stopped: for an owner that outlives any one block.
      Held = Data.define(:worker_env, :closer) do
        # @param crash [Exception, nil] what is unwinding past the lease, passed to the unit's stop
        # @return [void]
        def stop(crash = nil) = closer.call(crash)

        # @param lease [Isolation::Lease]
        # @return [Isolation::Lease] the lease, whose release stops this unit before it gives the checkout back
        def leasing(lease)
          held = self
          Isolation::Lease.new(worker_env:, origin: lease.origin, on_release: lambda { |discard: false|
            begin
              held.stop
            ensure
              lease.release(discard:)
            end
          })
        end
      end

      # What a lease with no unit holds.
      Unheld = Data.define(:worker_env) do
        def stop(_crash = nil) = nil

        def leasing(lease) = lease
      end

      # The units of a run whose bash is in no sandbox, or in the chat's alone.
      class None
        # @return [WorkerEnv] as given, since no lease has a unit
        def holding(_lease, worker_env, **) = yield(worker_env)

        # @return [Unheld]
        def start(_lease, worker_env, **) = Unheld.new(worker_env:)

        # @return [Unit::None]
        def for(_env) = Unit::NONE

        # @return [Object] the block's value, at once
        def writing(_env) = yield

        # @return [Array] nothing, since no lease has a unit to hold a package
        def blocking(_root, **) = []
      end

      NONE = None.new.freeze

      # Units read when a lease is cut, for an owner built before the units are: the chat's supervisor is made
      # ahead of the toolset that makes them.
      class Deferred
        # @yieldreturn [Units, None] the units as they stand at the call
        def initialize(&read)
          @read = read
        end

        # @return [Held, Unheld] as {Units#start}
        def start(lease, worker_env, **) = @read.call.start(lease, worker_env, **)
      end

      # @param from [WorkerEnv] a lease's
      # @param onto [WorkerEnv] the env a scope puts in its place
      # @return [WorkerEnv] onto, with the unit from names
      def self.carry(from:, onto:)
        return onto unless from.env.key?(KEY)

        onto.with(env: onto.env.merge(KEY => from.env.fetch(KEY)))
      end

      # @param chat [#call] answers the chat's unit, read at each call since it is made after this
      def initialize(chat:)
        @chat = chat
        @live = {}
        @packages = {}
        @monitor = Monitor.new
      end

      # @param lease [Isolation::Lease]
      # @param worker_env [WorkerEnv] the lease's
      # @param shield [#call] takes a block and runs it where a cancel cannot cut it short
      # @yieldparam worker_env [WorkerEnv] naming the lease's unit, or as given for a lease with no checkout
      # @return [Object] the block's value
      def holding(lease, worker_env, shield:)
        held = start(lease, worker_env, shield:)
        crash = nil
        yield held.worker_env
      rescue Exception => e # rubocop:disable Lint/RescueException
        crash = e
        raise
      ensure
        held&.stop(crash)
      end

      # The unit of a lease, started and left running, for an owner whose lease outlives a block. Whoever starts it
      # stops it, on every way out of that lease.
      #
      # @param lease [Isolation::Lease]
      # @param worker_env [WorkerEnv] the lease's
      # @param shield [#call] takes a block and runs it where a cancel cannot cut it short
      # @return [Held, Unheld] naming the lease's unit, or the env as given for a lease with no checkout
      def start(lease, worker_env, shield:)
        return Unheld.new(worker_env:) if lease.origin.path.nil?

        unit = @chat.call.for_lease(lease)
        lit(unit, lease, shield, worker_env.with(env: worker_env.env.merge(KEY => unit.id)))
      end

      # Runs a write of a lease's checkout once no call holds the checkout's overlay, and holds the next call out
      # until it ends.
      #
      # @param env [Hash] the lease's worker env, which names its unit
      # @yield
      # @return [Object] the block's value; run at once where the env names no unit
      def writing(env, &block)
        unit = @monitor.synchronize { @live[env[KEY]] }
        unit ? unit.writing(&block) : yield
      end

      # What a lease's checkout holds that a commit or a landing of it must wait on. A lease's unit is gone by the time
      # its work is landed, so the packages it held are kept, as they stood.
      #
      # @param root [String, nil] a lease's root, as the lease names it or as its checkout lands
      # @param landing [Packages::Changes::Landing, nil] as {Packages#blocking}
      # @return [Array<Packages::Block>]
      def blocking(root, landing: nil)
        held = @monitor.synchronize { @packages[root] }
        held ? held.blocking(landing:) : []
      end

      # @param env [Hash] a call's
      # @return [Unit] the one it names, or the chat's when it names none
      # @raise [Error] when it names a unit that is gone, since the chat's checkout is not that call's to read
      def for(env)
        return @chat.call unless env.key?(KEY)

        @monitor.synchronize { @live.fetch(env.fetch(KEY)) { raise Error, format(GONE, name: env.fetch(KEY)) } }
      end

      private

      # Kept past the unit's stop, since the landing of what it ran comes after. A lease whose unit has no Packages
      # (the ladder boundary judges none) blocks nothing, so a root it reuses must not keep the last unit's blocks.
      def track(unit, lease)
        @monitor.synchronize do
          @live[unit.id] = unit
          packages = unit.parts.grep(Packages).first
          [unit.root, lease.origin.path].each { packages ? @packages[_1] = packages : @packages.delete(_1) }
        end
      end

      # A cancel landing as the shield ends, before the unit is handed over, still reaches the stop.
      def lit(unit, lease, shield, worker_env)
        shield.call do
          unit.start
          track(unit, lease)
        end
        Held.new(worker_env:, closer: ->(crash) { stop_unit(unit, shield, crash) })
      rescue Exception => e # rubocop:disable Lint/RescueException
        stop_unit(unit, shield, e)
        raise
      end

      def stop_unit(unit, shield, crash)
        shield.call do
          @monitor.synchronize { @live.delete(unit.id) }
          unit.stop(crash)
        end
      end
    end
  end
end
