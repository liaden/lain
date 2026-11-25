# frozen_string_literal: true

module Lain
  module CLI
    class Repl
      # What a conversation was worth, as the one number a process can exit
      # with. Only one caller has ever needed the answer: `lain chat
      # --non-interactive`, which has no human in front of it to read the
      # refusal that was already rendered.
      #
      # == What counts as finished is an ALLOW-LIST, and it has to be
      #
      # A refusal is the obvious torn turn and not the only one: a `max_tokens`
      # turn is a sentence cut in half, a `refusal` stop reason is the model
      # declining, a `pause_turn` has not ended at all. All three render text to
      # the terminal, and all three used to exit 0. So {SETTLED} names the
      # reasons that mean COMPLETE and everything else is unfinished by default.
      # The wire enums are non-exhaustive ({Lain::StopReason} normalizes the
      # rest to `:unknown`), so a deny-list would silently welcome every reason
      # Anthropic adds next -- which is precisely how the three above got through.
      #
      # STICKY, deliberately: a chat that recovers from a torn turn and goes on
      # to a good one still had a turn tear, and there is no way back to
      # {COMPLETED} once a line has failed. Unreachable under
      # `--non-interactive` today, which runs exactly one line; it is the
      # property that keeps the answer correct if that stops being true.
      class Outcome
        # A run that reached the end of what it was asked.
        COMPLETED = 0

        # And one that did not. A single number, not a vocabulary: "which turn
        # tore, and why" is the Journal's answer and the terminal's. This exists
        # so a caller with neither -- a script -- can tell the two apart.
        UNFINISHED = 1

        # An attended chat that asked to be started again in its own pane. The herdr host's hold
        # wrapper waits on this status, since herdr has no server-side respawn as tmux does, and
        # restarts only when the chat also left its restart file, so any other exit with 75 is held.
        RESTART = 75

        # The stop reasons that mean the ask ended where it was meant to.
        # `stop_sequence` belongs beside `end_turn`: the generation stopped
        # where the CALLER asked it to, a completed answer and not an
        # interruption. `held` is a tool asking the agent to wait for the human.
        SETTLED = [Lain::StopReason::END_TURN, Lain::StopReason::STOP_SEQUENCE, Lain::StopReason::HELD].freeze

        # Records whatever one line produced, and hands it straight back so a
        # call site reads as the single expression it was. {SETTLED} stays its own
        # allow-list rather than reading {Lain::Response#failure}: a `tool_use` or
        # `pause_turn` stop is unfinished and has no failure, so "no failure"
        # would welcome both.
        #
        # @param product [Lain::Response, Lain::Error, nil] the line's answer,
        #   the refusal it came back with, or nil where the ask was torn before
        #   it committed one ({CLI::Conductor::Outcome#response} on an
        #   interrupt)
        # @return [Object] `product`, untouched
        def note(product)
          torn unless settled?(product)
          product
        end

        # A line that failed in a way no VALUE describes -- a middleware that
        # broke its own contract. Hands the reason back the way {#note} hands
        # its product back, so marking the tear rides along with the render
        # rather than being a second statement a future edit could drop.
        #
        # @param reason [String] what {Repl#render_missing_response} says
        # @return [String] `reason`, untouched
        def torn_by(reason)
          torn
          reason
        end

        # @return [Integer]
        def exit_status = @unfinished ? UNFINISHED : COMPLETED

        private

        def torn = @unfinished = true

        # A Response, and one that ENDED. Anything else -- an error, a nil, a
        # reason not on the list -- did not finish: the allow-list's whole point.
        def settled?(product)
          product.is_a?(Lain::Response) && SETTLED.include?(product.stop_reason)
        end
      end
    end
  end
end
