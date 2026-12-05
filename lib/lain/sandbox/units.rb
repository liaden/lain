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

      # The units of a run whose bash is in no sandbox, or in the chat's alone.
      class None
        # @return [WorkerEnv] as given, since no lease has a unit
        def holding(_lease, worker_env, **) = yield(worker_env)

        # @return [Unit::None]
        def for(_env) = Unit::NONE

        # @return [Object] the block's value, at once
        def writing(_env) = yield
      end

      NONE = None.new.freeze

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
        @monitor = Monitor.new
      end

      # @param lease [Isolation::Lease]
      # @param worker_env [WorkerEnv] the lease's
      # @param shield [#call] takes a block and runs it where a cancel cannot cut it short
      # @yieldparam worker_env [WorkerEnv] naming the lease's unit, or as given for a lease with no checkout
      # @return [Object] the block's value
      def holding(lease, worker_env, shield:, &block)
        return yield(worker_env) if lease.origin.path.nil?

        unit = @chat.call.for_lease(lease)
        lit(unit, shield, worker_env.with(env: worker_env.env.merge(KEY => unit.id)), &block)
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

      # @param env [Hash] a call's
      # @return [Unit] the one it names, or the chat's when it names none
      # @raise [Error] when it names a unit that is gone, since the chat's checkout is not that call's to read
      def for(env)
        return @chat.call unless env.key?(KEY)

        @monitor.synchronize { @live.fetch(env.fetch(KEY)) { raise Error, format(GONE, name: env.fetch(KEY)) } }
      end

      private

      def lit(unit, shield, worker_env)
        crash = nil
        shield.call do
          unit.start
          @monitor.synchronize { @live[unit.id] = unit }
        end
        yield worker_env
      rescue Exception => e # rubocop:disable Lint/RescueException
        crash = e
        raise
      ensure
        shield.call do
          @monitor.synchronize { @live.delete(unit.id) }
          unit.stop(crash)
        end
      end
    end
  end
end
