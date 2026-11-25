# frozen_string_literal: true

module Lain
  module Telemetry
    module Carriers
      # An empty `who` is main's, the shape every step change from the main chat has.
      class StepChanged < Declarative::Carrier
        attribute :step, :lain_interned
        attribute :who, :lain_interned, default: ""
      end
    end

    # The item an agent's todo list now marks in_progress, so the chat pane can say what each agent is on.
    # `who` names the child agent, and is empty for the main chat, which then journals no `who`.
    StepChanged = Data.define(:step, :who) do
      include Journalable

      def initialize(step:, who: "") = super(**Carriers::StepChanged.settle!(step:, who:))

      def to_journal = omitting_defaults(super, Carriers::StepChanged, :who)
    end
  end
end
