# frozen_string_literal: true

module Lain
  class Journal
    class Projection
      # Each agent of one chat as blocked, stopped, working, done or idle. The main chat is working from a
      # request of its own to the ask that settles it, and the judge's and summarizer's requests are
      # not its work. A spawned child is working from its spawn to a terminal completion. An agent
      # is blocked for as long as {Waits} holds an open wait that names it, whatever else it was
      # doing, and returns to that when the wait closes. A child whose run ended on something other
      # than a pause or the human's stop is stopped until it makes progress again.
      #
      # Records arrive as {Telemetry.read} answers them, so a record read back from a file and a
      # live one fold alike; the one that arrives untyped is matched by its journal type.
      class AgentStates < Projection
        # @!attribute [r] id
        #   @return [String] {::Lain::AgentStates::MAIN} or a spawn's digest
        # @!attribute [r] state
        #   @return [Symbol] one of {::Lain::AgentStates::ORDER}
        # @!attribute [r] what
        #   @return [String, nil] what the human is asked, for a blocked agent; the spawn's role, for a finished
        #     or stopped child
        # @!attribute [r] failure
        #   @return [String, nil] why the main chat's last ask failed, for a done agent that did not finish;
        #     why a stopped child stopped
        # @!attribute [r] reset_at
        #   @return [String, nil] when a stopped child's usage limit resets, ISO 8601
        # @!attribute [r] waits
        #   @return [Array<Waits::Wait>] every open wait that names the agent, for a blocked one
        Agent = Data.define(:id, :state, :what, :failure, :reset_at, :waits) do
          def initialize(id:, state:, what:, failure: nil, reset_at: nil, waits: [].freeze) = super
        end

        # @return [AgentStates]
        def self.unit
          new({ waits: Waits.unit, base: { ::Lain::AgentStates::MAIN => :idle }, roles: {}, failure: nil, stops: {} })
        end

        # @param record [Telemetry::Journalable, Telemetry::Untyped, ::Lain::AgentStates::Seen]
        # @return [AgentStates]
        def step(record)
          with(waits: waits.step(record), base: advanced(record), roles: named(record), failure: failure_after(record),
               stops: stops_after(record))
        end

        # A wait naming a spawn with no spawn record is not shown as an agent.
        #
        # @return [Array<Agent>] main first, then each spawn in the order it appeared
        def agents = base.map { |id, state| agent(id, state) }

        # @return [Symbol] the most urgent state of any agent
        def rollup = ::Lain::AgentStates::ORDER.find { |state| agents.any? { _1.state == state } }

        # @return [Array<Agent>] the agents finished that no {::Lain::AgentStates::Seen} has cleared
        def done_unseen = agents.select { _1.state == :done }

        # @return [Array<Agent>]
        def value = agents

        private

        def waits = state.fetch(:waits)

        def base = state.fetch(:base)

        def roles = state.fetch(:roles)

        def failure = state.fetch(:failure)

        def stops = state.fetch(:stops)

        def with(**changes) = self.class.new(state.merge(changes))

        def agent(id, resting)
          asked = waits.open_for(id)
          return Agent.new(id:, state: :blocked, what: asked.first.summary, waits: asked) if asked.any?
          return stopped_agent(id) if resting == :stopped

          Agent.new(id:, state: resting, what: resting == :done ? roles[id] : nil,
                    failure: resting == :done && id == ::Lain::AgentStates::MAIN ? failure : nil)
        end

        def stopped_agent(id)
          why, reset_at = stops.fetch(id)
          Agent.new(id:, state: :stopped, what: roles[id], failure: why, reset_at:)
        end

        def named(record)
          spawned = record.is_a?(Telemetry::Message) && record.kind == :spawn && record.payload.to_h["role"]
          spawned ? { record.digest => spawned }.merge(roles) : roles
        end

        # Why main's last ask failed, until a later stop or a settled ask replaces it.
        def failure_after(record)
          reason = stop_reason(record)
          return nil if record.is_a?(Telemetry::AskSettled)
          return failure if reason.nil? || child_of(record)

          Telemetry::RunInterrupted.human?(reason) ? nil : reason.to_s
        end

        # The reason a run ended, whether the record is live or read back untyped from a file.
        def stop_reason(record)
          case record
          when Telemetry::RunInterrupted then record.reason
          when Telemetry::Untyped then record["reason"] || :torn if record["type"] == "run_interrupted"
          end
        end

        # What stopped a child, kept apart from {Agent} until the child is read as stopped.
        def stops_after(record)
          reason = stop_reason(record)
          return stops unless reason && child_of(record) && halts?(record, reason)

          stops.merge(child_of(record) => [reason.to_s, field(record, :reset_at)])
        end

        def halts?(record, reason) = !paused?(record) && !Telemetry::RunInterrupted.human?(reason)

        def field(record, name) = record.is_a?(Telemetry::Untyped) ? record[name.to_s] : record.public_send(name)

        def advanced(record)
          reason = stop_reason(record)
          return stopped(record, reason) unless reason.nil?

          case record
          when Telemetry::RequestSent then Telemetry::RequestSent.agent?(record.to_journal) ? main(:working) : base
          when Telemetry::AskSettled then main(:done)
          when Telemetry::Message then messaged(record)
          when Telemetry::ChildProgress then progressed(record.spawn)
          when ::Lain::AgentStates::Seen then seen(record.agent)
          else base
          end
        end

        # The spawn a stopped run belongs to; nil for main's, which a record with no spawn always is.
        def child_of(record)
          case record
          when Telemetry::RunInterrupted then record.spawn
          when Telemetry::Untyped then record["spawn"]
          end
        end

        def stopped(record, reason)
          return halted(child_of(record), record, reason) if child_of(record)
          return main(:working) if paused?(record)

          main(Telemetry::RunInterrupted.human?(reason) ? :idle : :done)
        end

        def halted(spawn, record, reason)
          return progressed(spawn) unless halts?(record, reason)

          base[spawn] == :done ? base : set(spawn, :stopped)
        end

        # A run waiting out a usage limit has not stopped, so it is still at work.
        def paused?(record)
          case record
          when Telemetry::RunInterrupted then record.paused
          when Telemetry::Untyped then record["paused"] == true
          else false
          end
        end

        def set(id, resting) = base.merge(id => resting)

        def main(resting) = set(::Lain::AgentStates::MAIN, resting)

        def messaged(record)
          return set(record.digest, :working) if record.kind == :spawn && !base.key?(record.digest)

          ended = record.causal_parents.select { base.key?(_1) }
          if ended.empty? || !finished?(record)
            base
          else
            ended.inject(base) do |rest, id|
              rest.merge(id => ended_as(record, rest[id]))
            end
          end
        end

        # A failure told after a child's own stop does not take back that it stopped.
        def ended_as(record, resting)
          resting == :stopped && StatusFeed::SpawnLifecycle.new(record).failed? ? :stopped : :done
        end

        def finished?(record)
          lifecycle = StatusFeed::SpawnLifecycle.new(record)
          record.kind == :message && (lifecycle.terminal? || lifecycle.finished?)
        end

        def progressed(spawn)
          base[spawn] == :done ? base : set(spawn, :working)
        end

        def seen(agent)
          base.to_h { |id, resting| [id, resting == :done && (agent.nil? || agent == id) ? :idle : resting] }
        end
      end
    end
  end
end
