# frozen_string_literal: true

module Lain
  class Agent
    # What an ask does at a provider's usage limit: wait out the window, then
    # resume the same agent from its last committed turn, as often as the limit
    # holds. It resumes rather than asks again, because a fresh ask would fold
    # the stranded prompt into a second copy of itself.
    #
    # Shared by every child that runs an ask to its end -- a long-lived actor
    # and a one-shot spawn alike -- so the limit is met the same way wherever
    # it lands. Each try is kept as a value and raised only after the loop, so
    # a later error never carries an earlier limit as its cause.
    class QuotaWait
      # A usage window runs 5 hours, so a reset further off is a longer limit,
      # a weekly one say: the ask stops for good, naming the reset, rather
      # than hold its checkout and its slot for days.
      LONGEST_WAIT = 6 * 60 * 60

      UNNAMED_WINDOW = "usage"

      # The clock an ask waits on. `Kernel#sleep` yields the fiber under
      # Async's scheduler, so a wait holds no thread, and a stop lands on it at once.
      class Sleeper
        # @return [Time]
        def now = Time.now

        # @param time [Time] the moment to wait until
        def until(time) = sleep([time - now, 0].max)
      end

      # An error whose limit this wait has already sat through to the end, so a
      # parent above it does not probe the same limit again.
      module Waited; end

      # @param error [Exception] a usage-limit stop
      # @param resume [Time] when it resumes
      # @param probe_every [Integer] the seconds between tries when the provider names no reset
      # @return [String] what a human is told while the ask is paused
      def self.note(error, resume, probe_every: 900)
        window = StopReason.window(error) || UNNAMED_WINDOW
        unless StopReason.reset_at(error)
          return "paused: #{window} quota, checking again every #{probe_every / 60} minutes"
        end

        "paused: #{window} quota, resumes at #{resume.getlocal.strftime("%H:%M %Z")}"
      end

      # @param agent [Agent] the one resumed after each wait
      # @param sleeper [#now, #until] the clock waited on
      # @param journal [#<<] where the pause is recorded, once per run
      # @param spawn [String, nil] the spawn the pause is attributed to
      # @param probe_every [Integer] seconds between tries when the provider names no reset
      # @param probe_limit [Integer] how many waits at most
      # @param on_pause [#call] told the error and the moment it resumes, before each wait
      # @param on_stream_started [#call, nil] handed to every resume, as the first try's was
      def initialize(agent:, sleeper: Sleeper.new, journal: Channel::Null.instance, spawn: nil, probe_every: 900,
                     probe_limit: 16, on_pause: ->(_error, _resume) {}, on_stream_started: nil)
        @agent = agent
        @sleeper = sleeper
        @journal = journal
        @spawn = spawn
        @probe_every = probe_every
        @probe_limit = probe_limit
        @on_pause = on_pause
        @on_stream_started = on_stream_started
      end

      # @yieldreturn [Object] the first try, which may raise
      # @return [Object] what the first try or a resume answered
      # @raise [StandardError] the last try's error, a usage limit included once it cannot be waited out
      def call(&first)
        outcome = (1..@probe_limit).inject(tried(&first)) { |last, wait| resumed(last, wait) }
        raise(gave_up(outcome)) if outcome.is_a?(Exception)

        outcome
      end

      private

      # A spawn's own stop is journaled here because nothing else does: the child's failure reaches its parent
      # as a message, which reads as the child finishing.
      def gave_up(error)
        return error unless StopReason.quota?(error)

        stopped(error) if @spawn
        error.extend(Waited)
      end

      def stopped(error)
        @journal << Telemetry::RunInterrupted.new(
          head: @agent.timeline.head_digest&.to_s, reason: :quota, detail: StopReason.detail(error),
          reset_at: StopReason.reset_at(error, now: @sleeper.now), spawn: @spawn
        )
      end

      def resumed(last, wait)
        resume = resume_at(last) if last.is_a?(Exception) && StopReason.quota?(last)
        return last unless resume && resume - @sleeper.now <= LONGEST_WAIT

        paused(last) if wait == 1
        @on_pause.call(last, resume)
        @sleeper.until(resume)
        tried { @agent.resume(on_stream_started: @on_stream_started) }
      end

      def tried
        yield
      rescue StandardError => e
        e
      end

      # A limit already waited on below is probed no more: only a date the provider gave is waited for.
      def resume_at(error)
        reset = StopReason.reset_at(error, now: @sleeper.now)
        return Time.iso8601(reset) if reset

        @sleeper.now + @probe_every unless error.is_a?(Waited)
      end

      def paused(error)
        @journal << Telemetry::RunInterrupted.new(
          head: @agent.timeline.head_digest&.to_s, reason: :quota, detail: StopReason.detail(error),
          reset_at: StopReason.reset_at(error, now: @sleeper.now), spawn: @spawn, paused: true
        )
      end
    end
  end
end
