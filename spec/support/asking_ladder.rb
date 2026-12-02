# frozen_string_literal: true

# The ask ladder over a real queue, for a spec that gates through the queue: the
# queue alone answers a Boolean, so a Gate holding it would drop who answered.
# Production builds no such ladder; its ladders are the switchboard's.
module AskingLadder
  def asking_ladder(queue, tools: Lain::Toolset.new([]), journal: Lain::Channel::Null.instance, rules: [],
                    triage: Lain::Approval::Escalation::Triage.new)
    asking = Lain::Approval::Escalation::Surfaces.new(queue)
    ruling = Lain::Approval::Escalation::Rules.new(rules:, tools:, faults: Lain::Approval::Escalation::Faults.new(journal))
    Lain::Approval::Escalation.new([triage, ruling, asking], tools:, journal:, asking:, label: "ask")
  end
end

RSpec.configure { |config| config.include(AskingLadder) }
