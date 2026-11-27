# frozen_string_literal: true

module Lain
  module AgentStates
    # Tells the person, outside the terminal, about an agent that has waited on them past a delay:
    # a desktop notification and the `notify-feed` entry. A wait settled inside the delay costs
    # nobody anything, and a person already at the window is not told but marked as having seen.
    class Notices
      SLEEP = ->(seconds) { Async::Task.current.sleep(seconds) }

      # The chat with no tracker: it spawns no task, so nothing is sent.
      module Never
        def self.spawn(_task) = self
        def self.stop = nil
      end

      # @param tracker [#on_change, #seen] the chat's {Tracker}
      # @param notifier [#notify] takes the note's text ({Frontend::TTY::Notifier})
      # @param focus [#focused?] asked only when a notice falls due
      # @param delay [Numeric] seconds an agent waits before it is told
      # @param layers [#call] answers the {Mode::LayerSet} in force
      # @param clock [#now] a spec hands in its own
      # @param poll [Numeric] seconds between looks
      # @param repeat [Numeric] seconds before the same note to the same agent is sent again
      # @param sleeper [#call] waits the given seconds
      def initialize(tracker:, notifier:, focus:, delay:, layers:, clock: Time, poll: 1, sleeper: SLEEP, repeat: 3600)
        @tracker = tracker
        @notifier = notifier
        @focus = focus
        @delay = delay
        @layers = layers
        @clock = clock
        @poll = poll
        @sleeper = sleeper
        @repeat = repeat
        @waiting = {}
        @told = {}
        tracker.on_change { hear(_1.agent) }
      end

      # @param task [Async::Task] the task the loop is spawned under
      # @return [Async::Task] loops sleeper then tick until stopped
      def spawn(task)
        task.async do
          loop do
            @sleeper.call(@poll)
            tick
          end
        end
      end

      # A fault is swallowed: one failed look must not end the loop and silence every later notice.
      def tick
        due = @waiting.select { |_id, (_agent, at)| at <= @clock.now }.values.map(&:first)
        settle(due) unless due.empty?
      rescue StandardError
        nil
      end

      private

      def hear(agent)
        if %i[blocked stopped done].include?(agent.state)
          @waiting[agent.id] = [agent, @clock.now + @delay]
        else
          @waiting.delete(agent.id)
        end
      end

      def settle(due)
        due.each { @waiting.delete(_1.id) }
        return if @layers.call.include?(:quiet)

        @focus.focused? ? due.each { glance(_1) } : due.each { tell(_1) }
      end

      # Only a wait is re-parked unchanged, so only a wait is held back; a stop or a finish is news each time.
      def tell(agent)
        key = [note(agent), agent.what]
        last = @told[agent.id]
        return if agent.state == :blocked && last && last.first == key && last.last + @repeat > @clock.now

        remember(agent, key)
        @notifier.notify(key.first)
      end

      def remember(agent, key)
        if agent.state == :blocked
          @told[agent.id] = [key, @clock.now]
        else
          @told.delete(agent.id)
        end
      end

      def glance(agent) = agent.state == :done ? @tracker.seen(agent.id) : nil

      def note(agent)
        subject = agent.what || named(agent.id)
        return waiting_note(agent) if agent.state == :blocked && agent.waits.any?
        return "stopped: #{subject} (#{stop_clause(agent)})" if agent.state == :stopped

        agent.failure ? "failed: #{subject} (#{agent.failure})" : "#{agent.state}: #{subject}"
      end

      def waiting_note(agent)
        wait = agent.waits.first
        return "blocked: #{agent.what}" unless wait.kind == "gate" ? wait.epic_slug : wait.requester

        wait.kind == "gate" ? held_note(wait) : approval_note(agent, wait)
      end

      def held_note(wait)
        "held: #{[wait.epic_slug, wait.stage].compact.join(" ")} gate (answer with lain epic approve|deny)"
      end

      def approval_note(agent, wait)
        tools = agent.waits.map(&:tool).uniq
        counted = [(tools.first if tools.one?), "#{agent.waits.size} waiting"].compact.join(", ")
        "blocked: #{wait.requester} waits on approval (#{counted})"
      end

      # A digest names no one a person knows.
      def named(id) = DigestPrefix.bare(id) == id ? id : Requester::UNNAMED.name

      def stop_clause(agent)
        resumes = agent.reset_at && Time.iso8601(agent.reset_at).localtime.strftime("%H:%M")
        [agent.failure, resumes && "resumes #{resumes}"].compact.join(", ")
      rescue ArgumentError
        agent.failure
      end
    end
  end
end
