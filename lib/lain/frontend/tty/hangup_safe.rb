# frozen_string_literal: true

module Lain
  module Frontend
    class TTY
      # The one owner of what a hung-up terminal does to a write. The terminal's
      # owner closing its end (a killed tmux server, a closed pty master) turns
      # every later write into EIO; drawing to a screen nobody holds is moot, so
      # the first such failure marks the stream gone and every write after it does
      # nothing. EIO, EPIPE, ENXIO and EBADF count only on a terminal: on a pipe
      # (`lain chat | less`) the reader leaving is the pipeline's news, a disk's
      # EIO under `> file` is real, and a full disk is never a hangup.
      class HangupSafe
        ON_A_TERMINAL = [Errno::EIO, Errno::EPIPE, Errno::ENXIO, Errno::EBADF].freeze

        # @param output [#print, #puts, #write, #flush, #tty?, #winsize] the stream TTY draws on
        def initialize(output)
          @output = output
          # Asked once: isatty on a hung-up pty answers false, which would flip
          # every writer to its plain-pipe path at the moment it must not.
          @tty = output.tty?
          @gone = false
        end

        def gone? = @gone

        def tty? = @tty

        def winsize = @output.winsize

        def print(*parts) = attempt(nil) { @output.print(*parts) }

        def puts(*lines) = attempt(nil) { @output.puts(*lines) }

        def write(*parts) = attempt(parts.sum { |part| part.to_s.bytesize }) { @output.write(*parts) }

        def flush = attempt(self) { @output.flush }

        private

        def attempt(answer)
          return answer if @gone

          yield
        rescue SystemCallError => e
          raise unless hung_up?(e)

          @gone = true
          answer
        end

        def hung_up?(error)
          @tty && ON_A_TERMINAL.any? { |kind| error.is_a?(kind) }
        end
      end
    end
  end
end
