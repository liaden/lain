# frozen_string_literal: true

module Lain
  module Epic
    # What an issue with no scripted tests takes in place of the red step.
    module IssueTests
      # The red step's stand-in for a manual issue, which has no generated
      # tests: `base` is the commit its lease was cut at.
      Manual = Data.define(:base) do
        # @return [Boolean] whether the tip changes nothing past the base
        def unworked?(tip, judge:) = judge.untouched?(base, tip)

        # @return [Telemetry::TestsRan] an unjournaled stand-in: a manual issue's suite says nothing of its acceptance
        def tip_tested(issue_id, sha) = Telemetry::TestsRan.unrun(issue_id:, sha:, why: Manual::JUDGED_BY_HUMAN)

        def briefed(brief) = brief.unscripted
      end

      Manual::JUDGED_BY_HUMAN = "judged by a human"

      # The red step a manual issue takes: nothing generated, nothing run.
      module Unscripted
        def self.call(_criteria, _worker_env, since:, **) = Manual.new(base: since)
      end
    end
  end
end
