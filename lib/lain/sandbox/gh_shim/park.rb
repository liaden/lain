# frozen_string_literal: true

module Lain
  module Sandbox
    class GhShim
      # What the shim does with a gh no grant covers. It never waits on a human: the call is refused at once and parked
      # as a decision no one awaits, and the answer is told to the model. A read's yes is written as the project's
      # grant; a write's yes lets that command, by the digest of its masked words, run again once. A human's no is kept
      # for the requester and the digest, so a retry is refused at once.
      class Park
        GRANT = "grant"
        HUMAN = "human"
        NOTE_FROM = "lain"
        PARKED = "gh %s needs a grant; the human has been asked; do not retry until told"
        PARKED_ONCE = "gh %s changes GitHub and needs the human's yes each time; the human has been asked; " \
                      "do not retry until told"
        NOBODY = "gh %s is not allowed, and no human can be asked, so it is refused"
        UNASKED = "gh %<what>s could not be asked about (%<error>s)"
        GRANTED = "the human granted gh %s: the command that needed it may be run again"
        ALLOWED = "the human allowed gh %s once: run exactly that command again"
        REFUSED_BEFORE = "the human already refused gh %s: do not retry it"
        DENIED = "the human refused gh %s: do not retry it"
        POSTPONED = "the human postponed gh %s: do not retry it until told"

        # @param board [#call] answers the switchboard, read at each ask since it is built after the parts
        # @param grants [Grants] the unit's
        # @param tell [#call] `(from:, text:)`, as a chat's live mailbox posts a note
        def initialize(board:, grants:, tell:)
          @board = board
          @grants = grants
          @tell = tell
          @parked = Set.new
          @allowed = Set.new
          @refused = Set.new
          @lock = Mutex.new
        end

        # @param question [Question]
        # @param call [CallContext]
        # @return [Symbol, Proxy::Server::Declined] `:admit` for a write the human allowed once, else a refusal
        def call(question, call:)
          key = [call.origin.requester.name, question.digest]
          return :admit if question.once && @lock.synchronize { @allowed.delete?(key) }
          return refusal(REFUSED_BEFORE, question, parked: false) if @lock.synchronize { @refused.include?(key) }

          queue = @board.call.approvals
          return refusal(NOBODY, question, parked: false) unless queue.respond_to?(:hold_decision)

          park(queue, question, call, key)
        rescue StandardError => e
          Proxy::Server::Declined.new(reason: format(UNASKED, what: named(question), error: "#{e.class}: #{e.message}"),
                                      parked: false)
        end

        private

        def park(queue, question, call, key)
          hold(queue, question, call, key) if @lock.synchronize { @parked.add?(key) }
          refusal(question.once ? PARKED_ONCE : PARKED, question, parked: true)
        end

        # A read is parked as the grant it would write, and a write as the command.
        def named(question) = question.once ? question.text.delete_prefix("gh ") : question.subject

        def refusal(text, question, parked:)
          Proxy::Server::Declined.new(reason: format(text, named(question)), parked:)
        end

        def hold(queue, question, call, key)
          requester = call.origin.requester
          summary = question.once ? question.text : "gh:#{question.subject}"
          decision = Approval::Parked::Queue::Decision.new(requester:, kind: GRANT, summary:, digest: question.digest)
          queue.hold_decision(decision) do |pending|
            @lock.synchronize { @parked.delete(key) }
            answered(pending, question, requester, key)
          end
        rescue StandardError
          @lock.synchronize { @parked.delete(key) }
          raise
        end

        def answered(pending, question, requester, key)
          what = named(question)
          if pending.approved? && pending.human?
            allow(question, requester, key)
            tell(format(question.once ? ALLOWED : GRANTED, what))
          else
            @lock.synchronize { @refused << key } if pending.human? && !pending.postponed?
            tell(format(pending.postponed? ? POSTPONED : DENIED, what))
          end
        rescue StandardError => e
          tell(format(UNASKED, what: named(question), error: "#{e.class}: #{e.message}"))
        end

        def allow(question, requester, key)
          if question.once then @lock.synchronize { @allowed << key }
          else @grants.grant(kind: :gh, subject: question.subject, requester:, by: HUMAN)
          end
        end

        def tell(text) = @tell.call(from: NOTE_FROM, text:)
      end
    end
  end
end
