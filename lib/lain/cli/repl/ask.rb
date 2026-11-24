# frozen_string_literal: true

module Lain
  module CLI
    class Repl
      # ONE ask, and what the human is owed when it does not finish. The
      # conversation owns reading lines and delivering answers; this owns the
      # narrower question of what an ask PRODUCED -- a response, or a refusal
      # that has to be journaled and said in one line. The refusal is carried
      # out of the ask as a value by {#attempt} precisely so {#settle} can be
      # the single place deciding between the two, whichever frame produced it.
      #
      # A usage limit is not a refusal but a wait: the ask pauses until the
      # reset and resumes, as a child's does, and is refused only for a limit
      # too far off to wait for.
      #
      # THE VALUE PATH IS THE WHOLE POINT, and it is not a style preference.
      # {Conductor#supervise} runs the ask inside an `Async::Task`, and
      # `Async::Task#run` rescues its block and logs `Task may have ended with
      # unhandled exception.` plus the full backtrace `unless @promise.waiting?`
      # (async-2.42.0, `lib/async/task.rb:224-228`). The supervisor spawns with
      # `task.async`, which resumes the fiber EAGERLY and only reaches
      # `run.wait` after building the shutdown and spawning the coordinator and
      # the ticker -- so a refusal raised in that window is reported as a crash.
      # Measured on every budget ceiling (0, 2, 4, and the token ceiling):
      # ~2.6KB of stderr in front of the correct one-line refusal,
      # deterministically, 5 runs out of 5.
      #
      # ONLY {Lain::Error} COMES BACK AS A VALUE. Quietening Async instead would
      # also hide a genuine crash inside an ask, which is strictly worse than
      # over-reporting, so anything outside the harness's own vocabulary still
      # raises inside the task and still leaves the conversation.
      #
      # A TOOL CANNOT REACH THAT SECOND DIRECTION, which is worth knowing before
      # writing a spec for it: `Effect::Handler::Live` contains every
      # tool raise as a `Tool::Result.error`. The nearest real bug that reaches
      # an ask is a PROVIDER that raises, which is what those specs use.
      class Ask
        # @param agent [Lain::Agent] asked, and the Timeline an interrupt anchors from
        # @param tty [#render_error] the one boundary a refusal is said at
        # @param clock [#call] monotonic seconds; the elapsed time of {#settle}'s record
        # @param chronicle [#catch_up, #interrupted, #settled] the session record
        # @param sleeper [#now, #until] the clock a usage limit is waited out on
        def initialize(agent:, tty:, chronicle:, clock: RunClock::MONOTONIC, sleeper: Agent::QuotaWait::Sleeper.new)
          @agent = agent
          @tty = tty
          @chronicle = chronicle
          @clock = clock
          @pausing = Pausing.new(sleeper, clock)
          @anchor = Anchor.new(agent:, chronicle:, tty:)
          @told_paused = nil
          @unfold = NOTHING_FOLDED
          @settled = []
          # An Ask is built per prompt, so construction time is the prompt's start.
          @started = @clock.call
        end

        # The record of an ask that settled, held back rather than announced: the terminal draws it from a
        # render thread, so announcing before the reply is on screen puts the line above the reply.
        #
        # @return [Array<Telemetry::AskSettled>] empty until {#settle} has seen a reply
        attr_reader :settled

        # A usage limit pauses the ask as it pauses a child's, inside the
        # supervised task, so a /stop ends the wait like any other stop.
        #
        # @param text [String] the line to ask
        # @param iterations [Integer, nil] this line's iteration ceiling; nil leaves the agent's own
        # @return [Lain::Response, Lain::Error] the model's answer, or the
        #   refusal as a value -- never a raise, so the task that ran this ENDS
        #   rather than dying.
        def attempt(text, iterations: nil)
          @unfold = NOTHING_FOLDED
          waiting.call { @agent.ask(text, on_fold: method(:resending), **{ iterations: }.compact) }
        rescue Lain::Error => e
          e
        end

        # {Repl#settle_command}'s shape, and the same reason for asking `is_a?`
        # of a returned value rather than sending it a message: two genuinely
        # different kinds of answer arrive on one return.
        #
        # @param outcome [Lain::Response, Lain::Error, nil]
        # @return [Lain::Response, nil] what is left to render: nil for a refusal
        #   or a failed stop, both already said
        def settle(outcome)
          return refuse(outcome) if outcome.is_a?(Lain::Error)

          return say_failure(outcome) if outcome&.failure

          return if outcome.nil?

          record_settled(outcome)
          unshown(outcome)
        end

        RESENDING = "the prompt at the head has no answer on this chain, so this ask carries it too -- " \
                    "/rewind 1 before asking to leave it out"

        RAISE_MAX_TOKENS = "raise --max-tokens (now %d); a thinking model's reasoning counts against it"

        FILLED_WINDOW = "raise LAIN_NUM_CTX or start a shorter chat"

        WAIT_LONGER = "set LAIN_STREAM_STALL_TIMEOUT to wait longer (in seconds; 0 turns the stall check off)"

        NOTHING_FOLDED = -> {}
        private_constant :NOTHING_FOLDED

        # The one place an interruption is recorded and told, a pause's included: catch up, anchor, announce.
        class Anchor
          # @param agent [Lain::Agent] whose committed turns are caught up first
          # @param chronicle [#catch_up, #interrupted] the session record
          # @param tty [#announce] told the interruption as it was recorded
          def initialize(agent:, chronicle:, tty:)
            @agent = agent
            @chronicle = chronicle
            @tty = tty
          end

          # @param record [Telemetry::RunInterrupted]
          # @return [self]
          def <<(record)
            @chronicle.catch_up(@agent.timeline)
            optional = { status: record.status, detail: record.detail, reset_at: record.reset_at }.compact
            @chronicle.interrupted(head: record.head, reason: record.reason, paused: record.paused, **optional)
            @tty.announce(record)
            self
          end
        end

        # The sleeper a wait runs on, counting the seconds it held the ask, which the ask's own time leaves out.
        class Pausing
          # @return [Numeric] the seconds spent waiting so far
          attr_reader :seconds

          # @param sleeper [#now, #until] the clock waited on
          # @param clock [#call] monotonic seconds
          def initialize(sleeper, clock)
            @sleeper = sleeper
            @clock = clock
            @seconds = 0
          end

          # @return [Time]
          def now = @sleeper.now

          # @param time [Time] the moment to wait until
          def until(time)
            started = @clock.call
            @sleeper.until(time)
            @seconds += @clock.call - started
          end
        end
        private_constant :Anchor, :Pausing

        private

        def waiting
          Agent::QuotaWait.new(agent: @agent, sleeper: @pausing, journal: @anchor, on_pause: method(:paused))
        end

        # A limit with no reset is probed every few minutes, and the same line at every probe would bury the chat.
        def paused(error, resume)
          text = Agent::QuotaWait.note(error, resume)
          @tty.render_warning(text) unless text == @told_paused
          @told_paused = text
        end

        # A failed stop is said as an error, after whatever text the model got
        # out that is worth keeping.
        def say_failure(response)
          failure = response.failure
          anchor(reason: failure.stop_reason)
          @tty.render_response(response) unless failure.withholds_text? || response.text.empty?
          @tty.render_error(failure.message)
          remedy_for(response).each { |line| @tty.render_error(line) }
          nil
        end

        # A held turn's own text was shown beside its call as the tools ran, so
        # only what the tool said is left to render.
        def unshown(response)
          return response unless response.stop_reason == ::Lain::StopReason::HELD

          response.with(content: [{ "type" => "text", "text" => response.held_text }])
        end

        def record_settled(response)
          @chronicle.catch_up(@agent.timeline)
          seconds = @clock.call - @started - @pausing.seconds
          record = Telemetry::AskSettled.new(head: @agent.timeline.head_digest, stop_reason: response.stop_reason,
                                             turns: @agent.iterations, seconds:)
          @chronicle.settled(record)
          @settled << record
        end

        def remedy_for(response)
          case response.stop_reason
          when ::Lain::StopReason::CONTEXT_FULL then [FILLED_WINDOW]
          when ::Lain::StopReason::MAX_TOKENS then [format(RAISE_MAX_TOKENS, @agent.context.max_tokens)]
          else []
          end
        end

        # A torn ask: journal the turns that did commit, anchor the stop, then
        # say what stopped it in one line and nothing else. Why it stopped is
        # read off the error's type ({Agent::StopReason}), so the record can be
        # triaged from the file.
        def refuse(error)
          record_interruption(error)
          @tty.render_error(error.message)
          @tty.render_error(WAIT_LONGER) if Agent::StopReason.for(error) == :stalled_stream
          nil
        end

        # catch_up FIRST: a raise can land AFTER commits (the ask tore
        # mid-loop), so the committed turns are journaled before the stop is
        # recorded and `interrupted` then names the true last commit. A folded
        # ask the Agent withdrew is the exception: the record holds the folded
        # turn the Agent stepped back from, so it follows the Agent back first.
        def record_interruption(error)
          @unfold.call if error.is_a?(Lain::Withdrawal) && error.withdrawn?
          anchor(reason: Agent::StopReason.for(error), status: Agent::StopReason.status(error),
                 detail: Agent::StopReason.detail(error), reset_at: Agent::StopReason.reset_at(error))
        end

        def anchor(reason:, status: nil, detail: nil, reset_at: nil)
          @anchor << Telemetry::RunInterrupted.new(head: @agent.timeline.head_digest, reason:, status:, detail:,
                                                   reset_at:)
        end

        # The Agent is about to send a turn cut from the stranded turn's parent.
        # The record catches up on the stranded chain -- the retreat's target has
        # to be written -- then trades the stranded turn for the folded one in
        # ONE write, before the request can reach the wire: a crash at any point
        # resumes onto a turn carrying the earlier text.
        def resending(stranded, folded)
          parent = stranded.head.parent
          @chronicle.catch_up(stranded)
          @chronicle.replaced(to: parent, with: folded)
          @unfold = -> { @chronicle.replaced(to: parent, with: stranded) }
          @tty.render_warning(RESENDING)
        end
      end
    end
  end
end
