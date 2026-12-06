# frozen_string_literal: true

require "async"

module Lain
  module Sandbox
    # One question to the judge from a sandbox thread, which has no reactor of its own.
    module JudgeCall
      # @param judge [#call] as {Approval::Judge#call}
      # @param tool [String] what the judge is told the call is
      # @param input [Hash]
      # @param call [CallContext]
      # @param wait [Numeric] the most seconds to wait, after which the answer is `:fault`
      # @return [Symbol] `:approve`, `:deny`, `:defer` or `:fault`
      def self.call(judge, tool:, input:, call:, wait:)
        place = Approval::Judge::Place.new(root: call.root, cwd: call.root, requester: call.origin.requester.name,
                                           outside: [])
        Sync do |task|
          task.with_timeout(wait) { judge.call(tool:, input:, place:) }
        end
      rescue Async::TimeoutError
        :fault
      end
    end
  end
end
