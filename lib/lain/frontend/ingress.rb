# frozen_string_literal: true

require "async"

module Lain
  module Frontend
    # The self-pipe: the signal-safe ingress the policy machine reads from.
    #
    # Ruby defers Signal.trap bodies to safe VM checkpoints -- they do NOT
    # run in C's async-signal context, so allocation and GC are safe inside
    # one. What is still forbidden is anything that can BLOCK or that touches
    # fiber machinery: a Mutex another fiber on this same thread holds is a
    # self-deadlock (the holder cannot run until the trap returns), a
    # `Thread::Queue` unblocked from trap context on the reactor thread is
    # version-sensitive, and no fiber may be resumed or yielded from a trap.
    # The invariant {#signal} keeps is therefore: no locks, no Thread::Queue,
    # no fiber operations -- one nonblocking `write(2)` of a byte to a pipe.
    # The coordinator's fiber parks on the read end; under async's fiber
    # scheduler that park is reactor-native (`IO#read` yields through the
    # `io_wait` hook), so it costs nothing while idle and wakes the instant a
    # byte lands. The {Frontend::Neovim::RpcThread} wake-pipe trick, moved
    # onto a fiber.
    class Ingress
      # One distinct byte per input a trap (or a UI) may send. `expired` and
      # `retired` are deliberately absent: nobody writes them -- one is
      # synthesized from the reactor timeout, the other from the pipe closing.
      BYTES = {
        sigint: "\x01", sigterm: "\x02", sigquit: "\x03",
        cancel: "\x04", extend: "\x05", wait_responses: "\x06", promote: "\x07",
        stop: "\x08"
      }.freeze

      DECODE = BYTES.invert.freeze

      def initialize
        @read, @write = IO.pipe
      end

      # The trap-side write: one nonblocking `write(2)` of a pre-frozen byte
      # -- no locks, no Thread::Queue, no fiber ops (the class comment says
      # why that, and not zero allocation, is the trap-safety invariant; this
      # call does allocate its kwargs, which deferred traps make safe).
      #
      # `exception: false` on a FULL pipe drops the byte, and not only a
      # redundant duplicate -- a DISTINCT input behind a heterogeneous flood
      # (a cancel behind 64KiB of queued sigints) is lost too. Accepted
      # because the coordinator drains the pipe one byte per dispatch, so a
      # backlog near the ~64KiB capacity means the coordinator is long dead,
      # not busy -- and 64KiB of pending sigints has already promoted the
      # shutdown many times over.
      #
      # Safe to call from a real Signal.trap, with one ordering asterisk:
      # after {#dispose} the pipe is closed and the write raises IOError
      # instead of returning -- rescued here to nil, so a trap firing in the
      # teardown race window still never raises. The conductor removes traps
      # BEFORE disposing; this rescue is the belt under that ordering, not a
      # license to skip it.
      def signal(name)
        @write.write_nonblock(BYTES.fetch(name), exception: false)
      rescue IOError
        nil
      end

      # A closed ingress reads as retirement whichever way it closes: EOF
      # (the write end went first) is a nil byte, a mid-park {#dispose} of
      # the read end raises IOError -- both mean no input will ever arrive.
      def read
        byte = @read.read(1)
        byte.nil? ? :retired : DECODE.fetch(byte)
      rescue IOError
        :retired
      end

      # {#read}, bounded: the deadline passing before a byte lands is the
      # policy's `:expired` input.
      def read_before(remaining)
        Async::Task.current.with_timeout(remaining) { read }
      rescue Async::TimeoutError
        :expired
      end

      # Explicit, not folded into the coordinator's exit, so the teardown
      # order is the OWNER's choice: disposing under a parked coordinator
      # wakes its read with IOError, which {#read} folds into retirement. The
      # conductor still removes the traps first -- see {#signal}'s ordering
      # asterisk.
      def dispose
        [@read, @write].each { |io| io.close unless io.closed? }
        self
      end

      def disposed? = @read.closed? && @write.closed?
    end
  end
end
