# frozen_string_literal: true

module Lain
  module Chores
    # The moves a chore line can take. A finish event is named for the
    # {Outcome#finished} it writes, so no map sits between them.
    module ItemMoves
      TABLE = TransitionTable.declare(initial: :open) do
        state(:open) { event :claim, transitions_to: :claimed }
        state(:abandoned) { event :claim, transitions_to: :claimed }
        state(:claimed) do
          event :done, transitions_to: :done
          event :failed, transitions_to: :failed
        end
        state(:done)
        state(:failed)
      end
    end
  end
end
