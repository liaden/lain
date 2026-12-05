# frozen_string_literal: true

module Lain
  module Telemetry
    module Carriers
      # `restarted` is a real boolean for the reason {ConsolidationLineage}'s `wrote` is: `presence:` would reject the
      # `false` of a restart that failed.
      class ProxyDown < Declarative::Carrier
        attribute :call, :lain_interned
        attribute :restarted
        validates :call, presence: { message: "must name the call that found the proxy down" }
        validates :restarted, inclusion: { in: [true, false], message: "must be true or false, got %<value>s" }
      end
    end

    # A call that found the sandbox's proxy down, and whether the restart that followed brought it back. The call
    # that finds it refused is the second death, or a restart that failed.
    ProxyDown = Data.define(:call, :restarted) do
      include Journalable

      def initialize(call:, restarted:) = super(**Carriers::ProxyDown.settle!(call:, restarted:))
    end
  end
end
