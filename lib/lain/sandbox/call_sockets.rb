# frozen_string_literal: true

require "securerandom"

module Lain
  module Sandbox
    # The sockets a server keeps, 1 for each call, named by the call id and placed in the unit's runtime dir. A
    # listener is whatever answers `path`, `closed?`, `shut` and `settle(ends)`: the server owns what the socket does,
    # and this owns which call has which, so no call is ever given 2 and none is lost.
    class CallSockets
      # How often the lock is asked for between other threads' turns before each ask waits LOCK_PAUSE.
      PASSES = 3
      LOCK_PAUSE = 0.001
      private_constant :PASSES, :LOCK_PAUSE

      # @param dir [#call] answers the directory the sockets sit in, read at each {#path}
      # @param grace [Numeric] how long a close waits for a call's listener, and a stop for every call's together
      # @param no_call [String] what is said of a call that is none
      # @param unplaced [String] what is said when the dir slot fails, with `%<error>s` for the cause
      # @param closing [String] what is said of a listen for a call whose close has begun and not ended
      def initialize(dir:, grace:, no_call:, unplaced:, closing:)
        @dir = dir
        @grace = grace
        @words = { no_call:, unplaced:, closing: }.freeze
        @calls = {}
        @lock = Mutex.new
        @opening = Mutex.new
        @naming = Mutex.new
        @names = {}
      end

      # Where the call's socket is, or will be: the same path until the call is closed, and nothing made. The name
      # is chosen once and kept, since it is not to be guessed and a question must not open a socket.
      #
      # File.join refuses the nil of a slot that answers nothing, which is then named.
      #
      # @return [String] the directory the slot answers now
      # @raise [Error] when the slot raises or answers none
      def dir
        File.join(@dir.call)
      rescue StandardError => e
        raise Error, format(@words.fetch(:unplaced), error: "#{e.class}: #{e.message}")
      end

      # @param call [CallContext]
      # @return [String]
      # @raise [Error] when the call is none, or the dir slot answers no directory
      def path(call)
        raise Error, @words.fetch(:no_call) if call.none?

        placed = dir
        @naming.synchronize { File.join(placed, @names[call.call_id] ||= SecureRandom.hex(8)) }
      end

      # @param call [CallContext]
      # @yieldparam path [String] where the call's listener is to be bound, asked only when the call has none
      # @yieldreturn [#path, #closed?, #shut, #settle] a listener, started
      # @return [String] the path of the call's listener, the same one until the call is closed
      # @raise [Error] when the call is none or a close of it has begun and not ended, or the block raises one
      def listen(call)
        raise Error, @words.fetch(:no_call) if call.none?

        @opening.synchronize do
          listener = calls { _1[call.call_id] } || yield(path(call)).tap { |made| calls { _1[call.call_id] = made } }
          raise Error, @words.fetch(:closing) if listener.closed?

          listener.path
        end
      end

      # Shuts the call's listener and settles it. The call is forgotten last, so a close that was cancelled can be
      # asked for again.
      #
      # @param call [CallContext]
      # @return [Array] what the listener settled with
      def close(call)
        listeners = [calls { _1[call.call_id] }].compact
        shut(listeners)
        listeners.flat_map { settled(_1, ending) }.tap { @naming.synchronize { @names.delete(call.call_id) } }
      end

      # Closes every call's listener and then waits for what they began. A later {#listen} opens a new one.
      #
      # @return [void]
      def stop
        listeners = calls(&:values)
        shut(listeners)
        ends = ending
        listeners.each { settled(_1, ends) }
        @naming.synchronize { @names.clear }
        nil
      end

      private

      # Nothing done under the lock waits, and a wait for it is no point a cancel can land at: a close that was
      # cancelled there would have shut nothing. A holder the first passes do not outlast is waited on in short
      # sleeps, in a blocking fiber, since a scheduler's sleep is a cancel point too.
      def calls
        tries = 0
        until @lock.try_lock
          (tries += 1) > PASSES ? Fiber.blocking { sleep(LOCK_PAUSE) } : Thread.pass
        end
        begin
          yield @calls
        ensure
          @lock.unlock
        end
      end

      # Takes no lock and waits for nothing, so no cancel lands between 1 call and the next.
      def shut(listeners)
        listeners.first&.shut
      ensure
        shut(listeners.drop(1)) unless listeners.empty?
      end

      def settled(listener, ends)
        listener.settle(ends).tap { calls { |held| held.delete_if { |_, one| one.equal?(listener) } } }
      end

      def ending = RunClock::MONOTONIC.call + @grace
    end
  end
end
