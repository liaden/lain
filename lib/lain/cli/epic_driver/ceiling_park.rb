# frozen_string_literal: true

module Lain
  module CLI
    module EpicDriver
      # The issues whose role child or actor ended at a ceiling, held until a human says relaunch or stop. Held
      # rather than reported, so the run still launches the issues that are ready while it waits.
      class CeilingPark
        STOPPED = "%<why>s, and the run stopped before a human answered relaunch or stop"

        Parked = Data.define(:issue_id, :issue, :ceiling)

        # All a launch reads of an issue, for one launched again after its actor settled.
        Issue = Data.define(:id)

        # @param relaunch [#call] `call(issue_id, ceiling) -> Boolean`
        # @param asking [Run::Asking] the run's, so a stop ends the wait for an answer
        # @param interrupted [#call] answers whether the run has been stopped
        def initialize(relaunch:, asking:, interrupted:)
          @relaunch = relaunch
          @asking = asking
          @interrupted = interrupted
          @ceilinged = []
        end

        # @return [Array<Run::Reported>] the issue reported at once for any refusal but a ceiling, which is held
        def refused(issue, error)
          return [Run::Reported.new(issue_id: issue.id, reason: error.message)] unless error.is_a?(IssueActor::Ceiling)

          @ceilinged << Parked.new(issue_id: issue.id, issue:, ceiling: error)
          []
        end

        # Holds an issue whose actor ended at a ceiling with nothing to gate, instead of reporting it.
        #
        # @param issue_id [String]
        # @param row [#exceeded] the actor's retired row; its ceiling is data, never read from its cause words
        # @return [Array, nil] nil when the actor did not end at a ceiling
        def park(issue_id, row)
          exceeded = row.exceeded
          return if exceeded.nil?

          ceiling = IssueActor::Ceiling.new(role: IssueActor::ROLE, kind: exceeded.kind, detail: exceeded.message)
          @ceilinged << Parked.new(issue_id:, issue: Issue.new(id: issue_id), ceiling:)
        end

        def any?(&block) = @ceilinged.any?(&block)

        # Asked one at a time, because the chat's asker admits one outstanding question, and only while the run
        # has room, so a relaunch never widens it.
        #
        # @param reported [Array<Run::Reported>] where each issue the human stopped, or the run ended on, is added
        # @param room [Boolean] whether the run can carry one more issue
        # @yield [issue] each held issue the human said to relaunch
        # @return [Integer] how many held issues were asked about
        def answer(reported, room:)
          return 0 unless room

          asked = @ceilinged.shift(@ceilinged.size)
          asked.each do |parked|
            case verdict(parked)
            when :relaunch then yield parked.issue
            when :stop then reported << Run::Reported.new(issue_id: parked.issue_id, reason: parked.ceiling.message)
            else reported << unanswered(parked)
            end
          end
          asked.size
        end

        # @return [Array<Run::Reported>] every held issue, for a run that ended before it could ask
        def release = @ceilinged.shift(@ceilinged.size).map { |parked| unanswered(parked) }

        private

        def verdict(parked)
          return :ended if @interrupted.call

          relaunch = @asking.watching { @relaunch.call(parked.issue_id, parked.ceiling) }
          return :ended if relaunch == Run::Asking::STOPPED

          relaunch ? :relaunch : :stop
        end

        def unanswered(parked)
          Run::Reported.new(issue_id: parked.issue_id, reason: format(STOPPED, why: parked.ceiling.message))
        end
      end
    end
  end
end
