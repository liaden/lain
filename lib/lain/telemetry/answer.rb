# frozen_string_literal: true

require "active_support/core_ext/object/blank"

module Lain
  module Telemetry
    module Carriers
      # The verdict is one of the three a human or a rule can give, and the park is checked as given:
      # an interned nil is a blank that passes for a name.
      class Answer < Declarative::Carrier
        VERDICTS = %w[approve deny postpone].freeze
        SCOPES = %w[project once].freeze

        attribute :park_id, :lain_interned
        attribute :verdict, :lain_interned
        attribute :surface, :lain_interned
        attribute :answered_by, :lain_interned
        attribute :latency
        attribute :reason
        attribute :note
        attribute :scope, :lain_interned
        attribute :grant
        validates :park_id, raw_present: { message: "must name the park it answers" }
        validates :verdict, inclusion: { in: VERDICTS, message: "must be approve, deny or postpone, got %<value>s" }
        validates :surface, raw_present: { message: "must name what answered" }
        validates :answered_by, raw_present: { message: "must say who stood behind the answer" }
        validates :scope, inclusion: { in: SCOPES, message: "must be project or once, got %<value>s" }
      end
    end

    # What a park was answered: by which surface, with whose authority, how long it took and, for a
    # yes, how far it reaches. Written when the answer lands, not when the requester resumes, so a
    # reader counting what waits sees it close at once.
    #
    # `reason` is a refusal's words and `note` an approval's, kept apart because only the first is told
    # to the model. `grant` is written only for the grant a human's yes took, since a row that named one
    # and was refused granted nothing.
    #
    # @!attribute [r] park_id
    #   @return [String] the park this answers
    # @!attribute [r] verdict
    #   @return [String] approve, deny or postpone
    # @!attribute [r] surface
    #   @return [String] the entry point that answered, by its family name, or `timeout`, `abandoned`
    # @!attribute [r] answered_by
    #   @return [String] `human` or `automatic`: the authority the surface declared
    # @!attribute [r] latency
    #   @return [Numeric] seconds from the park to the answer
    # @!attribute [r] scope
    #   @return [String] `once` for a yes that stands for one call, else `project`
    Answer = Data.define(:park_id, :verdict, :surface, :answered_by, :latency, :reason, :note, :scope, :grant) do
      include Journalable

      # @param pending [Approval::Parked::Queue::Pending] a decided one
      # @return [Answer]
      def self.of(pending)
        new(park_id: pending.park, verdict: pending.decision.to_s, surface: pending.surface,
            answered_by: pending.authority.to_s, latency: pending.latency, reason: pending.reason,
            note: pending.approval_note, scope: pending.scope.to_s, grant: (pending.grant if pending.taken?))
      end

      def initialize(park_id:, verdict:, surface:, answered_by:, latency:, scope:, reason: nil, note: nil, grant: nil)
        named = { reason:, note:, grant: }.transform_values { |value| value.presence && -value.to_s }
        super(**Carriers::Answer.settle!(park_id:, verdict:, surface:, answered_by:, latency:, scope:, **named))
      end

      def to_journal = super.compact
    end
  end
end
