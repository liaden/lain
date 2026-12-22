# frozen_string_literal: true

module Lain
  module Approval
    # Never decides. It tells the human why a call parked when a program it names resolves to the user's own file
    # standing in front of a system one, which is how a planted shim shows, and the rules rung carries the sentence
    # to the park row as the abstention's note.
    class ShadowedProgram < Rule
      TOOL = "bash"
      NOTE = "%<name>s resolved to %<path>s (user), shadowing %<shadowed>s"

      # @param sensitivity [#executables] the `cwd -> #classify` factory, which resolves what each stage runs
      def initialize(sensitivity:)
        super()
        @sensitivity = sensitivity
        freeze
      end

      # @param _call [Rule::Call]
      # @return [nil]
      def decide(_call) = nil

      # @param call [Rule::Call] a call this rule abstained on
      # @return [String, nil] which user program shadows a system one, nil when none does or the call has no term
      def why_not(call)
        term, cwd = read(call)
        stage = @sensitivity.executables(term, cwd).find { _1.klass == :user && _1.shadowed.any? } if term
        stage && format(NOTE, name: stage.name, path: stage.resolved, shadowed: stage.shadowed.join(", "))
      end

      private

      def read(call)
        return unless call.tool_name == TOOL && call.tool.respond_to?(:decision_for)

        decision = call.tool.decision_for(call.input)
        return [decision.term, call.input.cwd] if decision.allow?

        Shell::Reading.from(decision.parse, call.input.cwd) if decision.abstain?
      end
    end
  end
end
