# frozen_string_literal: true

module Lain
  module Telemetry
    module Carriers
      # Interned, since a project's venv holds the same few bin entries call after call.
      class VenvBuilt < Declarative::Carrier
        attribute :tool_use_id
        attribute :path, :lain_interned
        attribute :ctime
      end
    end

    # A virtualenv bin entry that a `uv sync`, `uv venv` or `poetry install` call made or changed, and the ctime
    # it left. A lineage's freshness reads that ctime as the entry's own start, so what the manager built is not
    # code the run wrote, in this session or one resumed from it, until something else changes it.
    #
    # Durable journal only; nothing on the display shows it.
    VenvBuilt = Data.define(:tool_use_id, :path, :ctime) do
      include Journalable

      # @param tool_use_id [String] the manager's `tool_use` block
      # @param path [String] absolute; the bin entry, unresolved
      # @param ctime [Integer] the entry's ctime once the call ended, in nanoseconds
      def initialize(tool_use_id:, path:, ctime:)
        settled = Carriers::VenvBuilt.settle!(tool_use_id:, path:, ctime:)

        super(**settled, tool_use_id: -settled[:tool_use_id].to_s, ctime: Integer(settled[:ctime]))
      end
    end
  end
end
