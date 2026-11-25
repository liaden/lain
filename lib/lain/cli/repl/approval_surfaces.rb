# frozen_string_literal: true

module Lain
  module CLI
    class Repl
      # Up to four watch the SAME parked-approval queue, and FIRST ANSWER WINS
      # (Pending's own doctrine): the terminal's surface, the editor's under
      # --nvim, the secret oracle under --secret-oracle, and the phone's when
      # `remote relay:` is set.
      #
      # Every one of them can be absent, the queue included: under
      # --non-interactive nobody is there to drain a parked call, so `watch`
      # honestly spawns nothing at all. All of them watch for the whole
      # conversation ({ConversationScope}).
      class ApprovalSurfaces
        # The oracle keyword is REQUIRED though it is a nil-by-default
        # capability: a defaulted keyword turns "the caller forgot to wire it"
        # into a surface that is silently inert. Forgetting it is an
        # ArgumentError. `remote:` is defaulted, because nil is what every chat
        # without `remote relay:` is, and the Repl passes what Wiring built.
        # `terminal:` is false under `--human remote`, where the phone is the
        # one who answers and nobody reads the terminal.
        def initialize(approvals:, secret_surface:, tty:, conductor:, remote: nil, terminal: true)
          @approvals = approvals
          @secret_surface = secret_surface
          @remote = remote
          @tty = tty
          @conductor = conductor
          @terminal = terminal
        end

        # Bound rather than injected because {Repl} builds this collaborator in
        # its constructor and the frontend only exists once {Repl#run} has
        # attached one. nil is the honest value for a headless chat: there is
        # nothing to construct, so there is nothing left unwired.
        #
        # @param view [Frontend::Neovim::ApprovalView, nil]
        # @return [void]
        def bind_editor(view)
          @editor = view
          nil
        end

        # WHY the reader routes through the conductor: a bare `@input.gets` in
        # the surface fiber bypasses the input rail every other prompt waits its
        # turn on, and -- being a thread-blocking read -- freezes the whole
        # reactor, so the queue's fail-closed timer could never fire while the
        # prompt sat unanswered. read_reply parks the fiber instead.
        def approval_surface
          @approval_surface ||= Lain::Frontend::ApprovalPolicy.new(
            reader: ->(prompt) { @conductor.read_reply(prompt) }
          )
        end

        # WHICH terminal surface depends on the editor. A plain chat gets
        # {#approval_surface}, the ONE surface here that reads a line, off the
        # same input rail every other prompt waits its turn on. A cockpit gets
        # {Arrivals}, which reads nothing: lain://approval is where the human
        # answers there, and a `[y/N]` in the chat pane beside it is a second
        # reader for a line typed ahead to land in.
        #
        # {#approval_surface} is also the only surface that CONSUMES the queue's
        # arrivals, so a cockpit leaves that buffer undrained -- harmless,
        # because every other surface reads the parked set and never needed an
        # arrival to find a pending.
        #
        # The splats rest on a NEGATIVE fact about a third-party class:
        # `Async::Task` does not respond to `to_a`, so `*task` yields the task
        # itself rather than flattening it. An async release that added `to_a`
        # would silently change what this returns, which is why
        # approval_surfaces_spec pins both the SIZE of this set and the class of
        # every member -- so that upgrade fails in a test rather than in a
        # session's shutdown path.
        #
        # @param task [Async::Task] the conversation's task, which every watcher is spawned on
        # @param attention [ConversationScope::Attention] told, in a cockpit,
        #   that an undecided parked call is outstanding, so the chat's command
        #   reader is open while one is
        def watch(task, attention: ConversationScope::Attention.new)
          @approvals && [*(terminal_surface(task, attention) if @terminal),
                         *(@secret_surface && task.async { @secret_surface.watch(@approvals) }),
                         *(@editor && task.async { @editor.watch(@approvals) }),
                         *(@remote && task.async { @remote.watch })]
        end

        private

        # In a cockpit the parked set is outstanding whoever parked it.
        def terminal_surface(task, attention)
          return task.async { approval_surface.watch(@approvals) } unless @editor

          attention.track { @approvals.any? { |pending| !pending.decided? } }
          task.async { arrivals.watch(@approvals) }
        end

        # Memoized for {Arrivals}' reason: it remembers what it has announced.
        def arrivals
          @arrivals ||= Arrivals.new(notice: @tty.method(:render_wait), lapsed: @tty.method(:render_warning))
        end
      end

      class ApprovalSurfaces
        # A parked call announced in a cockpit's chat pane as its call, then a
        # final line naming where it is answered, and nothing read.
        #
        # It OBSERVES the parked set rather than draining the arrival queue,
        # because {Frontend::ApprovalPolicy} is the one consumer that queue may
        # have (the `Lain/ApprovalConsumer` cop), and it POLLS for the
        # reason {Frontend::Neovim::ApprovalView} does: a sibling fiber on the
        # reactor, woken by its own tick, needs nothing from the queue to find a
        # pending.
        #
        # A call is announced ONCE, and forgotten the moment it leaves the parked
        # set, so the memory is bounded by what is parked right now.
        #
        # `notice:` is the frontend's wait line ({Frontend::TTY#render_wait}), so a
        # parked call rings unless the `quiet` layer is up: a blocked run is the
        # one thing the human must hear about. `lapsed:` takes
        # the lapse line, which only informs: the human was already summoned.
        class Arrivals
          TICK = 0.05

          # The requester is a wired name, never model text. The CALL shows a
          # model-written command line by line with its control characters
          # escaped, so it cannot forge another line, and a shell command's tail gets
          # a final line of its own; the preamble is the
          # sentence every human surface leads with. The buffer is a format
          # argument rather than interpolated here, so the caller that knows
          # which buffer it is fills it in.
          NOTE = "! %<preamble>s%<requester>s asks %<call>s"
          LAPSED = "! %<requester>s asks %<call>s"
          TAIL = "answer in %<buffer>s, or /approve; %<silence>s%<notes>s"
          UNANNOUNCED = "the chat could not announce a parked call (%<failure>s) -- lain://approval still lists it"

          def initialize(notice:, lapsed:, wall_clock: -> { Time.now })
            @notice = notice
            @lapsed = lapsed
            @wall_clock = wall_clock
            @announced = Set.new.compare_by_identity
          end

          def watch(queue)
            loop do
              sweep(queue)
              Async::Task.current.sleep(TICK)
            end
          end

          private

          # The snapshot is taken before anything is written, and a write is
          # where this fiber can yield, so a park or a settle landing mid-sweep
          # is met on the next tick rather than inside this one.
          def sweep(queue)
            parked = queue.reject(&:decided?)
            @announced.select(&:unanswered?).reject(&:drawn_at).each { |pending| lapse(pending) }
            @announced.keep_if { |pending| parked.include?(pending) }
            parked.select { |pending| @announced.add?(pending) }.each { |pending| announce(pending) }
          end

          # Guarded for {Frontend::ApprovalPolicy#asked}'s reason: this fiber
          # announces every later call, and the likeliest raise is the terminal
          # going away -- unguarded it ended the watcher and left Async's own
          # warning in the chat pane. A call whose note failed is not retried;
          # lain://approval lists it regardless.
          def announce(pending)
            tail = format(TAIL, buffer: Frontend::Neovim::ApprovalView::BUFFER, silence: pending.silence_face,
                                notes: said(pending))
            @notice.call(stamp(format(NOTE, preamble: pending.outstanding.preamble, requester: pending.label,
                                            call: pending.ask_then(tail))))
          rescue StandardError => e
            report(e)
          end

          # The chat is the only place a cockpit's human is looking when the
          # clock denies a call, so the denial is said here as well as in the
          # approval list. A call whose [y/N] prompt drew already ended that line with the lapse.
          def lapse(pending)
            @lapsed.call(stamp(format(LAPSED, requester: pending.label,
                                              call: pending.ask_then(pending.closure))))
          rescue StandardError => e
            report(e)
          end

          def said(pending)
            [*pending.reasons, *pending.containment.note].map { "; #{_1}" }.join
          end

          def stamp(line) = "#{@wall_clock.call.strftime("%H:%M:%S")} #{line}"

          # Through the same note, once, and swallowed if that fails too: a
          # terminal that cannot take the note cannot take the note about it.
          def report(error)
            @notice.call(format(UNANNOUNCED, failure: "#{error.class}: #{error.message}"))
          rescue StandardError
            nil
          end
        end
      end
    end
  end
end
