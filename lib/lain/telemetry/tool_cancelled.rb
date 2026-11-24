# frozen_string_literal: true

module Lain
  module Telemetry
    module Carriers
      # At least one cancelled call is required, and that is not pedantry: a
      # turn torn AFTER every tool returned commits its real results and is not
      # a cancellation, so an empty `cancelled` is the one shape that reads as a
      # cancellation while describing none.
      #
      # The optional lists take LAMBDA defaults so `settle!` hands each record a
      # fresh, deeply frozen Array -- a bare `default: []` would share ONE Array
      # across every record that omitted it.
      class ToolCancelled < Declarative::Carrier
        attribute :head
        attribute :cancelled
        attribute :running, default: -> { [] }
        attribute :never_ran, default: -> { [] }
        attribute :completed, default: -> { [] }
        attribute :reason, default: nil
        validates :head, presence: { message: "must name the assistant turn whose calls were cancelled, got nil" }
        validates :cancelled, presence: { message: "must name at least one cancelled call" }
      end
    end

    # A tool-calling turn the run was interrupted in the middle of, written by
    # {Agent::Transition} at the tear -- inside the same `defer_stop` region
    # as the Timeline commit it describes, so a record can never survive a
    # commit that did not happen, or vice versa.
    #
    # `head` is the ASSISTANT turn that made the calls, read before the
    # cancellation turn is committed: it is the join key onto the `tool_use`
    # blocks a reader wants to look at, and onto the {RunInterrupted} record
    # the closer writes moments later for the same tear.
    #
    # The id lists partition the turn's calls, and the partition IS the
    # record's content: `completed` kept the tool's own output, `running` passed
    # the gate and had not returned, `never_ran` were stopped before the gate
    # let them through, `cancelled` is every call with no output (`running` and
    # `never_ran` split it). The split is the one thing a load-side repair
    # can never reconstruct -- from a journal alone, "the tool never ran" and
    # "the tool ran and its effects are on disk" are indistinguishable, and only
    # the process present at the tear knows which.
    #
    # `reason` is nil for an interrupt, and "usage_limit" when the provider's limit cut the round short,
    # so the two tears can be told apart; a record written before the field existed reads as an interrupt.
    #
    # A turn whose tools all returned emits NOTHING: the presence of a record is
    # itself the signal.
    ToolCancelled = Data.define(:head, :cancelled, :running, :never_ran, :completed, :reason) do
      include Journalable

      # `settle!` rebuilds each id list as a frozen Array of frozen Strings,
      # which is what keeps the record `Ractor.shareable?` -- an Array of
      # Strings is only as immutable as its elements.
      #
      # `head`/`cancelled` are named so they stay REQUIRED; the optional lists
      # ride in `**optional` so omitting them reaches the carrier's default
      # rather than being re-defaulted here, in two places at once.
      def initialize(head:, cancelled:, **optional)
        super(**Carriers::ToolCancelled.settle!(head:, cancelled:, **optional))
      end
    end
  end
end
