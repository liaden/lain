# frozen_string_literal: true

module Lain
  module Bench
    class BoundaryCompare
      # One way of deciding a recorded call: it answers with the row a replay would have written, so the
      # arms are scored by the same code.
      module Decider
        # @param call [ApprovalReplay::Call] as joined from its session, whose digest a labels sidecar keys
        # @param place [ApprovalReplay::Place] where the call is decided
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

        # Today's ladder, as the replay builds it over a place: the production approval stack, the recorded
        # judge, and whoever the session's human answered.
        class Ladder
          include Decider

          ARM = ApprovalReplay::Arm.new(approval: :auto, rules_path: nil, approver: :recorded)

          # @param stack [ApprovalReplay::Stack] over the place its calls ran in
          # @param judge [ApprovalReplay::RecordedJudge] the one the stack was built with
          def initialize(stack:, judge:)
            @stack = stack
            @judge = judge
          end

          def decide(call, place)
            placed = call.with(place:)
            approver = ApprovalReplay::Approver.for(:recorded, [placed])
            @stack.session(approver:) { |dispatch| row(call, placed, approver, dispatch) }
          end

          private

          def row(call, placed, approver, dispatch)
            dispatched = @judge.answering(placed) { dispatch.call(placed) }
            own = dispatched.records.select { _1["tool_use_id"] == call.tool_use_id }
            ruled = ApprovalReplay::Call.ruling_of(own) || ApprovalReplay::UNRULED
            rung, rule, verdict = ruled.values_at("rung", "rule", "verdict")
            Decider.row(call, ARM, rung:, rule:, verdict:,
                                   prompted: approver.prompted?(call.tool_use_id),
                                   unanswered: approver.unanswered?(call.tool_use_id),
                                   state: dispatched.guessed ? "unknown" : "recorded", judge: @judge.state)
          end
        end

        # The sandbox's decision: a call asks only for what leaves the box, and a held grant answers it.
        class Sandbox
          include Decider

          ARM = ApprovalReplay::Arm.new(approval: :sandbox, rules_path: nil, approver: :recorded)
          RUNG = "sandbox"

          # @param decision [#for] {Lain::Sandbox::Decision}
          # @param grants [Array<String>] the grant subjects held for every call
          def initialize(decision: ::Lain::Sandbox::Decision, grants: [])
            @decision = decision
            @grants = grants
          end

          def decide(call, place)
            effect = Effect::ToolCall.new(tool_use_id: call.tool_use_id, name: call.tool, input: call.input)
            context = CallContext.new(call_id: call.digest, tool_use_id: call.tool_use_id, root: place.root,
                                      grants: @grants)
            row(call, @decision.for(effect, context, home: place.home))
          end

          private

          def row(call, decided)
            return Decider.row(call, ARM, rung: RUNG, verdict: "inside", prompted: false) unless
              decided.is_a?(::Lain::Sandbox::Leave)

            Decider.row(call, ARM, rung: RUNG, rule: decided.subject, verdict: "park", prompted: true)
          end
        end
      end
    end
  end
end
