# frozen_string_literal: true

module Lain
  class CallContext
    Origin = Data.define(:requester, :task, :spawn)

    # Who is acting: the chat's own agent, or one spawned child. The spawn digest, not the role,
    # tells two children of the same role apart.
    class Origin
      MAIN = new(requester: Requester.main, task: nil, spawn: nil)

      # @param requester [Requester, #to_s]
      # @param task [String, nil]
      # @param spawn [String, nil] the digest of the :spawn event
      # @return [Origin]
      def self.child(requester:, task: nil, spawn: nil)
        new(requester:, task:, spawn:)
      end

      def initialize(requester:, task: nil, spawn: nil)
        super(requester: Requester.of(requester), task: task && -task, spawn: spawn && -spawn)
      end

      # Identity, not a nil spawn: a child whose spawn was never recorded is still not the chat.
      def main? = equal?(MAIN)

      def name = requester.name
    end
  end
end
