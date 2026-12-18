# frozen_string_literal: true

module Lain
  module Bench
    # What the offline comparisons of journaled gated calls share: the calls a session file holds that a
    # replay can decide ({Journals}), the row each way of deciding one answers with ({Row}, under an {Arm}),
    # and how a set of rows is scored against a labels sidecar ({Score}). {BoundaryCompare} decides and
    # {TripwireReplay} reports; neither owns the shape of a call, a row or a label.
    module Replay
      # The tools a gated call can name that read or write a path or run a command.
      TOOLS = %w[bash read_file write_file edit_file list_files glob grep ast_search file_symbols].freeze
    end
  end
end
