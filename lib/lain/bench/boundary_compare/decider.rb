# frozen_string_literal: true

module Lain
  module Bench
    class BoundaryCompare
      # One way of deciding a recorded call: it answers with the row a replay would have written, so the
      # arms are scored by the same code.
      module Decider
        # @param call [TripwireReplay::Call] as joined from its session, whose digest a labels sidecar keys
        # @param place [TripwireReplay::Place] where the call is decided
        # @return [ApprovalReplay::Row]
        def decide(call, place) = raise(NotImplementedError, "#{self.class} does not decide a call")

        # @return [ApprovalReplay::Row] in the shape every arm's rows share
        def self.row(call, arm, prompted:, verdict:, rung:, rule: nil, unanswered: false, state: "recorded",
                     judge: nil)
          ApprovalReplay::Row.new(session: call.session, call_digest: call.digest, tool: call.tool,
                                  tool_use_id: call.tool_use_id, requester: call.requester, arm:, rung:, rule:,
                                  verdict:, prompted:, unanswered:, state:, judge:, rerouted: false,
                                  extra_prompt: false)
        end

        # The journal holds a command with the account masked as `/home/<lain:user>` and the home as
        # `/home/<lain:home>`, which a parse takes for a redirect. Read back to the place's home and its name, because
        # a replay runs under a scratch HOME; the call's digest stays that of the input as journaled, so a labels
        # sidecar still finds it.
        #
        # @param call [TripwireReplay::Call] as joined from its session
        # @param place [TripwireReplay::Place] whose home the placeholders stand for
        # @return [TripwireReplay::Call] the call with its bash command restored, or the call itself
        def self.unmasked(call, place)
          command = Shell::Named.field_of(call.input, "command")
          return call unless call.tool == "bash" && command.is_a?(String)

          identity = ::Lain::Sensitivity::Secrets::Identity.current(
            env: { "HOME" => place.home, "USER" => File.basename(place.home) }, git: ->(_key) {}, hostname: ""
          )
          call.with(input: call.input.merge("command" => identity.restore_paths(command)))
        end

        # The ladder's answer as the frozen baseline stored it: the ladder that gave it is gone, so a call the
        # baseline holds no row for is "not recorded" and is never decided live.
        class Stored
          include Decider

          ARM = ApprovalReplay::Arm.new(approval: :auto, rules_path: nil, approver: :recorded)
          NOT_RECORDED = "not recorded"
          # The rung a not-recorded row carries, so a reader of a report can tell it from a ladder rung.
          RUNG = "baseline"

          # @param baseline [LadderBaseline]
          def initialize(baseline:)
            @baseline = baseline
          end

          def decide(call, _place)
            stored = @baseline.row_for(call.session, call.tool_use_id)
            return unrecorded(call) unless stored

            rung, rule, verdict, prompted = stored.values_at("rung", "rule", "verdict", "prompted")
            Decider.row(call, ARM, rung:, rule:, verdict:, prompted:)
          end

          private

          def unrecorded(call)
            Decider.row(call, ARM, rung: RUNG, verdict: NOT_RECORDED, prompted: false, unanswered: true,
                                   state: "unknown")
          end
        end

        # The sandbox's decision: a call asks only for what leaves the box, and a held grant answers it, save a
        # once leave, which is asked every time.
        class Sandbox
          include Decider

          ARM = ApprovalReplay::Arm.new(approval: :sandbox, rules_path: nil, approver: :recorded)
          RUNG = "sandbox"
          BASH = "bash"
          COMMAND = "command"

          # @param grants [Array<String>] the grant subjects held for every call
          def initialize(grants: [])
            @grants = grants
          end

          def decide(call, place)
            leave = leaves(call, place).find { _1.once? || !@grants.include?(_1.subject.to_s) }
            return Decider.row(call, ARM, rung: RUNG, verdict: "inside", prompted: false) unless leave

            Decider.row(call, ARM, rung: RUNG, rule: leave.subject.to_s, verdict: "park", prompted: true)
          end

          private

          def leaves(call, place)
            command = Shell::Named.field_of(Decider.unmasked(call, place).input, COMMAND)
            return [] unless call.tool == BASH && command.is_a?(String)

            parsed = Shell::Parse.new.call(command)
            ::Lain::Sandbox::Decision.leaves(parsed, root: place.root, home: place.home)
          end
        end
      end
    end
  end
end
