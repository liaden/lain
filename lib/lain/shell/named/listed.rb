# frozen_string_literal: true

module Lain
  module Shell
    class Named
      # The programs some reading here already knows, derived from the readings themselves. Kept out of
      # {Named}'s own body because {Writes} and {Recursive} reopen {Named}: whichever loads first loads that
      # file, which must not then need the one still loading.
      module Listed
        # A writer alone is read through for what it writes and no more: `pip install -r /etc/r.txt` runs no
        # `install` the call must leave for.
        HANDS_ON = [*Programs::RUNNERS, *Recursive::PLAIN.keys].to_set.freeze
        WRITERS = [*Writes::EVERY_OPERAND, *Writes::DESTINATION, *Writes::OUTPUTS.keys,
                   *Writes::PLAIN.keys].to_set.freeze
        ALL = (HANDS_ON | WRITERS).freeze
      end
    end
  end
end
