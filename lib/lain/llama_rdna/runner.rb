# frozen_string_literal: true

require "open3"

module Lain
  module LlamaRdna
    # The host seam under `bin/llama-rdna`: one command at a time, run to
    # completion, its output read only up to a bound. A double replaces it in
    # the specs so none of them needs podman.
    class Runner
      # What a finished command wrote, and how it ended (nil when a signal killed it).
      Result = Struct.new(:stdout, :stderr, :exitstatus) do
        # A command a signal killed has no exit status, and is no success.
        def success? = exitstatus.eql?(0)
      end

      TIMEOUT = 30
      # Creating and starting a container, not waiting on its server.
      START_TIMEOUT = 60
      # A container's log line can be any size, and the script prints a few of them.
      LIMIT = 8 * 1024
      GRACE = 2
      CHUNK = 4096

      # @param grace [Numeric] seconds a command whose output has been read gets to exit before it is killed
      def initialize(grace: GRACE)
        @grace = grace
      end

      # @param argv [Array<String>] never given to a shell
      # @param timeout [Numeric] seconds before the command is killed
      # @param limit [Integer] bytes kept from each of stdout and stderr; the rest is never read
      # @return [Result]
      # @raise [Shell::Out::Timeout, SystemCallError]
      def capture(argv, timeout: TIMEOUT, limit: LIMIT)
        Open3.popen3([argv.first, argv.first], *argv.drop(1), pgroup: true) do |stdin, out, err, waiter|
          stdin.close
          texts = read_both([out, err], limit, timeout)
          waiter.join(@grace) || kill(waiter)
          Result.new(*texts, waiter.value.exitstatus)
        rescue Shell::Out::Timeout => e
          raise Shell::Out::Timeout, "#{e.message}: #{argv.join(" ")}"
        ensure
          # popen3's own ensure joins the child, so a signal or a timeout would otherwise wait for it.
          kill(waiter) unless waiter.join(0)
        end
      end

      private

      def read_both(pipes, limit, timeout)
        deadline = now + timeout
        buffers = pipes.to_h { |io| [io, +""] }
        open = pipes
        open = step(open, buffers, limit, deadline) until open.empty?
        buffers.values
      end

      def step(open, buffers, limit, deadline)
        ready, = IO.select(open, nil, nil, [deadline - now, 0].max)
        raise Shell::Out::Timeout, "timed out" unless ready

        open - ready.select { |io| finished?(io, buffers.fetch(io), limit) }
      end

      # Closing at the limit lets a child that keeps writing see a broken pipe and exit.
      def finished?(io, buffer, limit)
        chunk = io.read_nonblock(CHUNK, exception: false)
        return false if chunk == :wait_readable
        return true if chunk.nil?

        buffer << chunk.byteslice(0, limit - buffer.bytesize)
        return false if buffer.bytesize < limit

        io.close
        true
      end

      def kill(waiter)
        Process.kill("KILL", -waiter.pid)
        waiter.join
      rescue Errno::ESRCH
        nil
      end

      def now = RunClock::MONOTONIC.call
    end
  end
end
