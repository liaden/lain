# frozen_string_literal: true

require "json"

module Lain
  module Bench
    class BoundaryCompare
      # The approval ladder's answers, frozen when the ladder could still be run: the comparison reads them
      # because no live ladder is left to ask, and a missing or unreadable file stops it rather than being
      # rebuilt from whatever the code decides today.
      class LadderBaseline
        # The file cannot serve as the ladder's side of a comparison.
        class Unusable < Lain::Error; end

        PATH = File.expand_path("../../../../planning/boundary-baseline-ladder.json", __dir__)

        # @param path [String]
        # @return [LadderBaseline]
        # @raise [Unusable] naming "ladder baseline" when the file is missing, does not parse or holds no rows
        def self.load(path = PATH)
          rows = JSON.parse(File.read(path)).fetch("rows")
          new(rows:)
        rescue SystemCallError, JSON::ParserError, KeyError, TypeError => e
          raise Unusable, "ladder baseline #{path} is unusable: #{e.class}"
        end

        # @param rows [Array<Hash>] stored rows of every arm
        def initialize(rows:)
          arm = Decider::Stored::ARM.name
          # The trial's session paths are relative to a directory that no longer exists, so the file name is the key.
          @rows = rows.select { _1["arm"] == arm }.to_h { [[File.basename(_1["session"]), _1["tool_use_id"]], _1] }
          @rows.freeze
        end

        # @param session [String] a journal path
        # @param tool_use_id [String]
        # @return [Hash, nil] the stored row of the ladder arm
        def row_for(session, tool_use_id) = @rows[[File.basename(session), tool_use_id]]
      end
    end
  end
end
