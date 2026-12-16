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
        attribute :spawn
        attribute :foreign, default: false
        validates :host, presence: { message: "must name the host that was let in" }
        validates :call, presence: { message: "must name the call that was admitted" }
        validates :reason, inclusion: { in: %w[lockfile judge human bypass],
                                        message: "must be a known reason, got %<value>s" }
      end
    end

    ProxyAdmitted = Data.define(:host, :reason, :call, :source, :spawn, :foreign) do
      include Journalable

      def initialize(host:, reason:, call:, source: nil, spawn: nil, foreign: false)
        settled = Carriers::ProxyAdmitted.settle!(host:, reason:, call:, source:, spawn: spawn.presence && -spawn.to_s,
                                                  foreign: foreign == true)
        super(**settled, reason: settled.fetch(:reason).to_sym, source: source && -source.to_s)
      end

      # Left off at their default, so an admit that names no lineage and no foreign host is the line it always was.
      def to_journal = omitting_defaults(super, Carriers::ProxyAdmitted, :spawn, :foreign)
    end

    # A host the sandbox's proxy let a call reach without a grant held for it, and why: a lockfile named its registry,
    # the judge said yes, or the approval level let the call through alone. `source` names the lockfile that grants a
    # lockfile host, and is nil for the rest. `spawn` names the lineage that asked, written when it was a child's, and
    # `foreign` is written only on a session admit of a host that first appeared in tool output for that lineage,
    # which the tripwire marks as a foreign park does. Never the rest of the request.
    class ProxyAdmitted
      REASONS = %i[lockfile judge human bypass].freeze
    end
  end
end
