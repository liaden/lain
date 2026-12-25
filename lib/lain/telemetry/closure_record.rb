# frozen_string_literal: true

module Lain
  module Telemetry
    module Carriers
      # A closure pointer must name the closure it points at, the step it
      # closed, and the plan that step belongs to.
      class ClosureRecord < Declarative::Carrier
        attribute :closure_digest
        attribute :step_id
        attribute :plan_digest
        validates :closure_digest, presence: { message: "must name the closure in the Store, got nil" }
        validates :step_id, presence: { message: "must name the step it closed, got nil" }
        validates :plan_digest, presence: { message: "must name the plan the step belongs to, got nil" }
      end
    end

    # The Journal-resident pointer to one {Plan::Closure}: `closure_digest`
    # addresses the frozen record in the Store, `step_id` and `plan_digest` are
    # the join keys a report groups closures by. Deeply frozen (interned
    # digests) so the record stays Ractor-shareable.
    #
    # Emitted by {Plan::Closure#record}, the same pairing {MemoryRoot} makes: a
    # {Plan::Closure} is put into the in-memory Store by its content address, and
    # this record journals that address so a later process, such as a
    # resumed session, recovers the closure from the Journal alone, the Store
    # having died with its process.
    ClosureRecord = Data.define(:closure_digest, :step_id, :plan_digest) do
      include Journalable

      def initialize(closure_digest:, step_id:, plan_digest:)
        super(**Carriers::ClosureRecord.settle!(closure_digest:, step_id:, plan_digest:))
      end
    end
  end
end
