# frozen_string_literal: true

module Lain
  module Approval
    # The whole ladder of a session with nobody to ask: one rung, refusing.
    #
    # A RUNG rather than a policy standing beside the ladder, so `#ladder`
    # answers the same kind of thing on both arms and the refusal lands in
    # the journal like every other rung's ruling ({CLI::Switchboard#build_ladder} has the
    # rest). It names itself rather than borrowing {Escalation::LADDER},
    # because a reader tallying denials by rung must be able to tell "this
    # run had no human" from "the rungs ran out".
    #
    # What the MODEL is told is {CLI::Switchboard#denial}'s question, one layer up
    # at the Gate.
    class NobodyToAsk
      NAME = "unattended"
      BECAUSE = "no human is attached to this session, so no rung can ask anybody and nothing can approve"

      # Frozen on {Escalation::Triage}'s terms: a rung holds no
      # state, and a ladder is a value.
      def initialize = freeze

      def name = NAME

      def call(_effect, _context) = Escalation::Ruling.deny(rung: NAME, because: BECAUSE)
    end
  end
end
