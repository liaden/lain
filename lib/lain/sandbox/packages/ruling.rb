# frozen_string_literal: true

module Lain
  module Sandbox
    class Packages
      # What a package a lockfile change brought in is owed, from the facts its registry gave:
      #
      # - facts that could not be read, or only in part, park, as does a source no registry serves;
      # - a version under 7 days old always parks, whatever the task text says, because the model writes that text;
      # - a package over 1 million downloads, first published over 1 year ago, is judged from the plan's context, by
      #   the rung the approval level picks for a leave: the judge under auto, the human under ask, nobody under bypass;
      # - any other is put to a read-only reviewer at every level, and parks when the reviewer is doubtful.
      #
      # The reviewer and the judge are the chat's one judge, which holds no tools, and is asked under a name of its own.
      class Ruling
        Outcome = Data.define(:verdict, :by, :reason)

        DAY = 86_400
        YOUNG = 7 * DAY
        OLD = 365 * DAY
        POPULAR = 1_000_000
        WAIT = 20
        JUDGED = "dependency"
        REVIEWED = "dependency_review"
        private_constant :DAY, :YOUNG, :OLD, :POPULAR, :JUDGED, :REVIEWED

        # @param board [#call] answers the switchboard, which is built after the sandbox
        # @param now [#call] `() -> Time`
        # @param wait [Numeric] the most seconds a question to the judge may take
        def initialize(board:, now: -> { Time.now.utc }, wait: WAIT)
          @board = board
          @now = now
          @wait = wait
        end

        # @param change [Changes::Change]
        # @param facts [Registry::Facts, nil] nil when the registry could not be read
        # @param call [CallContext]
        # @return [Outcome]
        def call(change, facts, call:)
          flaw = flaw_of(change)
          return outcome(:parked, :lain, flaw) if flaw
          return outcome(:parked, :lain, :unread) unless complete?(facts)
          return outcome(:parked, :lain, :young) if young?(facts)

          established?(facts) ? vouched(change, facts, call) : reviewed(change, facts, call)
        end

        private

        def outcome(*) = Outcome.new(*)

        # Checked here as well as where the lockfile is read, since nothing may reach a prompt unchecked.
        def flaw_of(change)
          change.flaw || (:malformed unless Names.name?(change.ecosystem,
                                                        change.name) && Names.version?(change.version))
        end

        # Facts partly known are unknown: a missing figure is never read as a good one.
        def complete?(facts) = facts && facts.to_h.values.none?(&:nil?)

        def young?(facts) = @now.call - facts.version_published < YOUNG

        def established?(facts) = facts.downloads > POPULAR && @now.call - facts.first_published > OLD

        def vouched(change, facts, call)
          board = @board.call
          level = board.mode_switch.current.approval.name
          policy = board.sandbox_policy
          case policy.route_leave("package:#{change.name}", foreign: false, level:, call:)
          when :grant_for_call then outcome(:approved, :bypass, :popular)
          when :judge then answered(approves?(board.judge, JUDGED, change, facts, call), :judge, :popular)
          when :refuse then parked_for_nobody(policy, change, call)
          else outcome(:parked, :lain, :asked)
          end
        end

        def reviewed(change, facts, call)
          board = @board.call
          reviewed = answered(approves?(board.judge, REVIEWED, change, facts, call), :reviewer, :reviewed)
          reviewed.verdict == :parked ? parked_for_nobody(board.sandbox_policy, change, call, reviewed) : reviewed
        end

        # Nobody can be asked about it, so the grant it needs is written down for whoever sweeps what was refused.
        def parked_for_nobody(policy, change, call, given = outcome(:parked, :lain, :asked))
          policy.refuse("package:#{change.name}", call:) if policy.nobody_answers?(call)
          given
        end

        def approves?(judge, tool, change, facts, call)
          JudgeCall.call(judge, tool:, input: facing(change, facts), call:, wait: @wait) == :approve
        end

        # What is not approved is parked by whoever was asked, as doubtful, whatever the reason.
        def answered(approved, by, reason) = approved ? outcome(:approved, by, reason) : outcome(:parked, by, :doubtful)

        def previous_of(change) = (change.previous if change.previous.to_s.split(", ").all? { Names.version?(_1) })

        # Only validated names and registry figures are put here, and under one key that says it is data: the judge
        # prints the input quoted, so nothing in it reads as an instruction.
        def facing(change, facts)
          { "package_data" => {
            "ecosystem" => change.ecosystem.to_s, "name" => change.name, "version" => change.version,
            "previous" => previous_of(change), "downloads" => facts.downloads,
            "first_published" => facts.first_published.iso8601, "version_published" => facts.version_published.iso8601
          } }
        end
      end
    end
  end
end
