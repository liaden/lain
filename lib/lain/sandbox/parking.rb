# frozen_string_literal: true

module Lain
  module Sandbox
    # Parks a question for the human on a thread that must never wait for the answer, and remembers what the human
    # refused, so a command that retries is not asked again. The caller says what the answer does, in a block run on
    # whatever answered.
    class Parking
      ABANDONED = "abandoned"
      private_constant :ABANDONED

      def initialize
        @parked = Set.new
        @refused = Set.new
        @open = {}
        @lock = Mutex.new
      end

      # @param queue [#hold_decision, nil] the approval queue; nil, or one that cannot hold a decision, is nobody
      # @param requester [Requester] who the question is for, and so whose refusal is remembered
      # @param kind [String] what the decision is named
      # @param subject [String] what is asked, such as `host:example.org`; one question per requester and subject
      # @param spawn [String, nil] the lineage that asked, which a reader of the park places it by
      # @param foreign [Boolean] whether the subject came from tool output
      # @yieldparam pending [#approved?, #human?, #postponed?] the settled decision
      # @return [Symbol] `:nobody` for no queue, `:refused` for a subject this requester was refused before,
      #   otherwise `:held`, whether this call parked it or an earlier one is still waiting
      def hold(queue, requester:, kind:, subject:, spawn: nil, foreign: false, &answered)
        return :nobody unless queue.respond_to?(:hold_decision)

        key = [requester.name, subject]
        return :refused if @lock.synchronize { @refused.include?(key) }

        fresh = @lock.synchronize { @parked.add?(key) }
        park(queue, decision(requester, kind, subject, spawn, foreign), key, answered) if fresh
        :held
      end

      # Closes a question whose subject is gone, which nobody should be asked any more.
      #
      # @param requester [Requester]
      # @param subject [String]
      # @return [void]
      def withdraw(requester:, subject:)
        pending = @lock.synchronize { @open[[requester.name, subject]] }
        pending&.decide(Approval::Verdict::Deny.new, surface: ABANDONED)
      end

      # @param requester [Requester]
      # @param subject [String]
      # @return [Boolean] whether a human refused this requester the subject, which no admit of it may override
      def refused?(requester:, subject:) = @lock.synchronize { @refused.include?([requester.name, subject]) }

      # Remembers a refusal given under another subject, so a refusal of a group covers each member by name.
      #
      # @param requester [Requester]
      # @param subject [String]
      # @return [void]
      def refuse(requester:, subject:) = @lock.synchronize { @refused << [requester.name, subject] }

      private

      def decision(requester, kind, subject, spawn, foreign)
        Approval::Parked::Queue::Decision.new(requester:, kind:, summary: subject, grant: subject, spawn:, foreign:,
                                              digest: Canonical.digest([kind, subject, requester.name]))
      end

      def park(queue, decision, key, answered)
        opened = queue.hold_decision(decision) do |pending|
          settle(pending, key)
          answered.call(pending)
        end
        @lock.synchronize { @open[key] = opened unless opened.decided? }
      rescue StandardError
        @lock.synchronize { @parked.delete(key) }
        raise
      end

      # A no is held here, for the chat, since nothing else would stop a command that retries from asking the human the
      # same question again; a postponement or an answer that is no human's asks again.
      def settle(pending, key)
        @lock.synchronize do
          @parked.delete(key)
          @open.delete(key)
          @refused << key if pending.human? && !pending.approved? && !pending.postponed?
        end
      end
    end
  end
end
