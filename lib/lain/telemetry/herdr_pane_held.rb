# frozen_string_literal: true

module Lain
  module Telemetry
    module Carriers
      # Both fields are interned names; the holder is whatever agent herdr reported.
      class HerdrPaneHeld < Declarative::Carrier
        attribute :pane, :lain_interned
        attribute :holder, :lain_interned
      end
    end

    # Another agent already holds the herdr pane this chat runs in, so lain will not report there.
    # The human sees nothing of it on screen: the holder is the human's own choice, and the journal
    # keeps the reason a chat never showed up in that pane.
    HerdrPaneHeld = Data.define(:pane, :holder) do
      include Journalable

      def initialize(pane:, holder:) = super(**Carriers::HerdrPaneHeld.settle!(pane:, holder:))
    end
  end
end
