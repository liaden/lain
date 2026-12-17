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
            dispatched = @judge.answering(placed) { dispatch.call(Decider.unmasked(placed, placed.place)) }
            own = dispatched.records.select { _1["tool_use_id"] == call.tool_use_id }
            ruled = TripwireReplay::Call.ruling_of(own) || ApprovalReplay::UNRULED
            rung, rule, verdict = ruled.values_at("rung", "rule", "verdict")
            Decider.row(call, ARM, rung:, rule:, verdict:,
                                   prompted: approver.prompted?(call.tool_use_id),
                                   unanswered: approver.unanswered?(call.tool_use_id),
                                   state: dispatched.guessed ? "unknown" : "recorded", judge: @judge.state)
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
