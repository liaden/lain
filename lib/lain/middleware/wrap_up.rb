# frozen_string_literal: true

module Lain
  module Middleware
    # Tells an agent, once, that its own iteration ceiling is near. A loop
    # stopped by the ceiling hands back only what it already wrote down, so the
    # warning is its one chance to finish the step and say where it stands.
    #
    # It runs in the turn phase, before the step captures the agent's inbox,
    # so the note posted here is folded into the very request it precedes.
    class WrapUp < Base
      FLOOR = 3
      FRACTION = 0.2

      PARENT_NOTE = lambda do |left:, ceiling:|
        "#{left} of #{ceiling} iterations remain. Finish the step you are on and report where you are, " \
          "so the work can be picked up after the ceiling."
      end

      FINAL_NOTE = lambda do |ceiling:|
        "The #{ceiling} iterations are used. This is the last turn: start no new work, " \
          "and write down where you got to so it can be picked up."
      end

      # @param mailbox [#post] the agent's inbox
      # @param ceiling [#call] `() -> Integer, nil`, read on every turn because an ask can raise it
      # @param note [#call] `(left:, ceiling:) -> String`, the words of the warning
      # @param grace [Integer] iterations the agent may run past its ceiling
      # @param final [#call] `(ceiling:) -> String`, the words posted when the grace iteration starts
      def initialize(mailbox:, ceiling:, note: PARENT_NOTE, grace: 0, final: FINAL_NOTE)
        super()
        @mailbox = mailbox
        @ceiling = ceiling
        @note = note
        @grace = grace
        @final = final
        @warned = false
        @closed = false
      end

      def call(env, &app)
        iteration = env.fetch(:iteration)
        @warned = @closed = false if iteration.zero?
        warn_of(@ceiling.call, iteration) unless @warned
        close_out(@ceiling.call, iteration) unless @closed
        downstream(env, &app)
      end

      private

      def close_out(ceiling, iteration)
        return unless ceiling && @grace.positive? && iteration >= ceiling

        @closed = true
        @mailbox.post(from: "lain", text: @final.call(ceiling:))
      end

      def warn_of(ceiling, iteration)
        return if ceiling.nil?

        left = ceiling - iteration
        return if left > [ceiling * FRACTION, FLOOR].max

        @warned = true
        @mailbox.post(from: "lain", text: @note.call(left:, ceiling:))
      end
    end
  end
end
