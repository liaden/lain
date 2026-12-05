# frozen_string_literal: true

module Lain
  module Telemetry
    module Carriers
      # `reason` is checked against the 4 the proxy admits for, so a typo cannot become a record nobody reads.
      class ProxyAdmitted < Declarative::Carrier
        attribute :host, :lain_interned
        attribute :reason, :lain_interned
        attribute :call, :lain_interned
        attribute :source
        validates :host, presence: { message: "must name the host that was let in" }
        validates :call, presence: { message: "must name the call that was admitted" }
        validates :reason, inclusion: { in: %w[lockfile judge human bypass],
                                        message: "must be a known reason, got %<value>s" }
      end
    end

    ProxyAdmitted = Data.define(:host, :reason, :call, :source) do
      include Journalable

      def initialize(host:, reason:, call:, source: nil)
        settled = Carriers::ProxyAdmitted.settle!(host:, reason:, call:, source:)
        super(**settled, reason: settled.fetch(:reason).to_sym, source: source && -source.to_s)
      end
    end

    # A host the sandbox's proxy let a call reach without a grant held for it, and why: a lockfile named its registry,
    # the judge said yes, or the approval level let the call through alone. `source` names the lockfile that grants a
    # lockfile host, and is nil for the rest. Never the rest of the request.
    class ProxyAdmitted
      REASONS = %i[lockfile judge human bypass].freeze
    end
  end
end
