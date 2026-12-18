# frozen_string_literal: true

module Lain
  module Bench
    module Replay
      # One way a call is decided, as the row it answers names it: an approval level, a rule set's file (none
      # when nil) and who answers a parked call.
      # The name keys the frozen ladder baseline's arm strings, so the approver and rules file stay in it.
      Arm = Data.define(:approval, :rules_path, :approver) do
        # @return [String] the level, the rule set's file name and the approver, as a report heads it
        def name = [approval, rules_path ? File.basename(rules_path) : "no rules", approver].join(" ")
      end
    end
  end
end
