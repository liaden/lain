# frozen_string_literal: true

module Lain
  module Bench
    module Replay
      # What one arm decided of one gated call, in the shape every arm's rows share so one scorer reads them all.
      Row = Data.define(:session, :call_digest, :tool, :tool_use_id, :requester, :arm, :rung, :rule, :verdict,
                        :prompted, :unanswered, :state)
    end
  end
end
