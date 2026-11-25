# frozen_string_literal: true

module Lain
  module Frontend
    class TTY
      # Calls started and not yet finished. One still open after `delay` seconds is
      # handed to the block, so a long command is not silent; a call that finishes
      # sooner is never announced, and its finish line is the only one printed.
      class LongCalls
        # Runs a block on its own thread after a delay. A failure in the block is
        # dropped: the chat may have closed its output while the timer slept, and a
        # thread's own report would land on the terminal the cockpit is painting.
        class Timer
          # @param sleeper [#call] waits the given seconds; injectable so a spec need not wait
          def initialize(sleeper: Kernel.method(:sleep)) = @sleeper = sleeper

          # @param delay [Numeric] seconds to wait before the block runs
          # @return [Thread] the timer's thread
          def call(delay)
            Thread.new do
              Thread.current.report_on_exception = false
              @sleeper.call(delay)
              yield
            rescue StandardError
              nil
            end
          end
        end

        # @param after [#call] `after.call(delay) { ... }` runs the block once `delay` seconds have passed
        # @param delay [Numeric] seconds a call may run unannounced
        # @yieldparam event [Telemetry::ToolCalled] the start event of a call still open at the delay
        def initialize(after: Timer.new, delay: 2, &announce)
          @after = after
          @delay = delay
          @announce = announce
          @open = {}
          @lock = Mutex.new
        end

        # @param event [Telemetry::ToolCalled] a start edge
        def start(event)
          @lock.synchronize { @open[key(event)] = event }
          @after.call(@delay) { announce(event) }
        end

        # @param event [Telemetry::ToolCalled] an end edge
        def finish(event) = @lock.synchronize { @open.delete(key(event)) }

        # Forgets every open call, so a timer that fires late announces nothing.
        def clear = @lock.synchronize { @open.clear }

        private

        # Ids repeat across turns and across children, so an id alone names no call.
        def key(event) = [event.who, event.tool_use_id]

        # Identity, not the key: a finished call's timer must not announce a later call that reused its id.
        def announce(event) = @lock.synchronize { @announce.call(event) if @open[key(event)].equal?(event) }
      end
    end
  end
end
