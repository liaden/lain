# frozen_string_literal: true

module Lain
  module Telemetry
    module Carriers
      # `refused` is a real boolean for the reason {ProxyDown}'s `restarted` is: `presence:` would reject `false`.
      class LeaveRequested < Declarative::Carrier
        attribute :tool_use_id
        attribute :kind
        attribute :subject, :lain_interned
        attribute :refused
        attribute :told
        validates :kind, presence: { message: "must name what was asked for" }
        validates :subject, presence: { message: "must name what the call asked to leave for" }
        validates :refused, inclusion: { in: [true, false], message: "must be true or false, got %<value>s" }
      end
    end

    # A call asked to go beyond what its sandbox holds, as a record of the finished call: `kind` says what for, and
    # `subject` names it. `refused` is true when the sandbox stopped the attempt, false when the call got through and
    # the record only says so. A `host_run_write` from a file tool records the attempt: `refused` false there only
    # means the sandbox did not stop it, not that the call got through. `told` is what
    # the tool result said of it, which the chat shows its human. Never the command's own output.
    LeaveRequested = Data.define(:tool_use_id, :kind, :subject, :refused, :told) do
      include Journalable

      def initialize(tool_use_id:, kind:, subject:, refused:, told: "")
        settled = Carriers::LeaveRequested.settle!(tool_use_id:, kind:, subject:, refused:, told:)
        super(**settled, kind: settled.fetch(:kind).to_sym)
      end
    end
  end
end
