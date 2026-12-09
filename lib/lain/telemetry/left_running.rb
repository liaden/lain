# frozen_string_literal: true

module Lain
  module Telemetry
    module Carriers
      # The stage is shell text, masked before it is built, so it is kept as given.
      class LeftRunning < Declarative::Carrier
        attribute :tool_use_id
        attribute :stage
      end
    end

    # A stage a bash call left running past its end: one it put in the background, or a program that put
    # itself there. Whatever that stage writes later, no record of the call can name, so a lineage's freshness
    # stops reading a package manager's later build as its own. It changes nothing else: a server the run
    # started costs it no build grant.
    #
    # Durable journal only; nothing on the display shows it.
    LeftRunning = Data.define(:tool_use_id, :stage) do
      include Journalable

      # @param tool_use_id [String] the `tool_use` block that ran the call
      # @param stage [String] the stage's text, with every secret the call's output would hide masked
      def initialize(tool_use_id:, stage:)
        settled = Carriers::LeftRunning.settle!(tool_use_id:, stage:)

        super(**settled, tool_use_id: -settled[:tool_use_id].to_s, stage: -settled[:stage].to_s)
      end
    end
  end
end
