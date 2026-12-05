# frozen_string_literal: true

module Lain
  module Approval
    class Escalation
      # The asking rung, writing a human's y on the unmask grant row into the run's ledger as a release of the files
      # the call read whole. The queue holds no ledger, so the release is the settling caller's to write. Written
      # when the human answers, so a later read of those files finds it whichever tool makes the read.
      class Releasing
        # @param asking [#call, #name, #queue] the rung that parks the call, {Surfaces}
        # @param ledger [Sensitivity::Ledger] the run's one ledger
        def initialize(asking, ledger:)
          @asking = asking
          @ledger = ledger
          freeze
        end

        # @return [String] the name of the rung it wraps, which a ladder journals
        def name = @asking.name

        # @return [Parked::Queue] the session's one queue, which the rung it wraps asks through
        def queue = @asking.queue

        # @param effect [Effect::ToolCall]
        # @param context [Object, nil] as the ladder threads it through
        # @return [Ruling] the wrapped rung's ruling, unchanged
        def call(effect, context)
          @asking.call(effect, context).tap { |ruling| released(ruling, context) if ruling.allow? && ruling.unmasked? }
        end

        private

        def released(ruling, context)
          @ledger.release_files(Disclosure.in(context).whole_files, authority: ruling.authority,
                                                                    requester: Parked::Queue.identity_for.name)
        end
      end
    end
  end
end
