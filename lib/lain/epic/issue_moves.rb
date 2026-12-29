# frozen_string_literal: true

module Lain
  module Epic
    # The moves an issue's writers may journal, checked by {Scribe#issue_moved}
    # before the record is written. {Progress.fold} does not check them: every
    # caller of the fold is live, and one runs after a merge has landed. The QA
    # gate releases a checkpoint from either live status, so its in-flight
    # release is the `land` edge: only the from and to pair is journaled.
    module IssueMoves
      # `abandoned` has no edge in, because only the epic document sets it. A
      # duplicate start from 2 processes is the same `start` edge journaled twice.
      TABLE = TransitionTable.declare(initial: :pending) do
        state(:pending) do
          event :start, transitions_to: :in_flight
          event :release, transitions_to: :done
        end
        state(:in_flight) { event :land, transitions_to: :done }
        state(:done) { event :reopen, transitions_to: :pending }
        state(:abandoned)
      end
    end
  end
end
