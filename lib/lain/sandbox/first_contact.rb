# frozen_string_literal: true

require "async"
require "resolv"

module Lain
  module Sandbox
    # What the proxy does with a host no grant covers, when a sandboxed command first connects to it. A lockfile's
    # registry is let in and journaled. Any other host is a leave, and the approval level in force picks who answers
    # it: the judge for a host the human named, under auto; the human; or, under bypass, nobody, for this call alone.
    # A host that first appeared in a tool result, or an IP literal, is the human's at every level.
    #
    # The proxy's connection thread never waits on a human: a host that goes to one is refused at once and parked as
    # a decision no one awaits, and the answer writes the grant and tells the model. It waits on the judge only up to
    # a bound that sits under a client's own connect timeout, and a judge that overruns is the human's to settle.
    class FirstContact
      # Under cargo's 30 seconds, with room for the dial that follows.
      WAIT = 20
      GRANT = "grant"
      JUDGE = "judge"
      HUMAN = "human"
      NOTE_FROM = "lain"
      TOOL = "connect"
      PARKED = "host %s needs a grant; the human has been asked; do not retry until told"
      REFUSED_BY_JUDGE = "host %s was refused by the judge; ask the human to grant it, or stop and say it is needed"
      REFUSED_BEFORE = "the human already refused host %s: do not retry it"
      NOBODY = "host %s is not granted, and no human can be asked, so it is refused"
      UNWRITTEN = "host %<host>s could not be granted (%<error>s)"
      GRANTED = "the human granted host %s: the command that needed it may be run again"
      DENIED = "the human refused host %s: do not retry it"
      POSTPONED = "the human postponed host %s: do not retry it until told"
      # Every spelling of an address the floor reads as one, since a name the judge takes for a host is a literal there.
      LITERALS = [Resolv::AddressRegex, AddressClass::ADDRESS_SHAPED].freeze

      # The board of a run with no chat. What refuses a host is that {SeenHosts.unknown} calls every host foreign, so
      # the policy sends it to a human, and that there is no queue to hold the question. The level decides nothing; it
      # is here because {FirstContact#call} reads it before the policy is asked.
      class Unattended
        # What {FirstContact} reads of the level: `mode_switch.current.approval.name`.
        Level = Data.define(:name) do
          def current = self

          def approval = self
        end
        ASK = Level.new(:ask)
        private_constant :ASK

        # @return [Policy]
        attr_reader :sandbox_policy

        # @param grants [Grants]
        def initialize(grants) = @sandbox_policy = Policy.new(decision: Decision, grants:)

        # @return [nil] there is no queue
        def approvals = nil

        # @return [Level]
        def mode_switch = ASK
      end

      # @param grants [Grants]
      # @param journal [#<<]
      # @return [FirstContact] that settles a host by its grant alone
      def self.unattended(grants:, journal:)
        board = Unattended.new(grants)
        new(board: -> { board }, grants:, seen: -> { SeenHosts.unknown }, lockfile_hosts: {}, journal:,
            tell: ->(**) {})
      end

      # @param board [#call] answers the switchboard, read at each connection since it is built after the parts
      # @param grants [Grants] the unit's
      # @param seen [#call] answers the chat's {SeenHosts}, read at each connection
      # @param lockfile_hosts [Hash{String => String}] {LockfileHosts.under}
      # @param journal [#<<]
      # @param tell [#call] `(from:, text:)`, as a chat's live mailbox posts a note, which is how the model learns
      #   of an answer
      # @param wait [Numeric] the most seconds a connection waits on the judge
      def initialize(board:, grants:, seen:, lockfile_hosts:, journal:, tell:, wait: WAIT)
        @board = board
        @grants = grants
        @seen = seen
        @lockfile_hosts = lockfile_hosts
        @journal = journal
        @tell = tell
        @wait = wait
        @parked = Set.new
        @refused = Set.new
        @lock = Mutex.new
      end

      # @param host [String]
      # @param call [CallContext]
      # @return [Symbol, Proxy::Server::Declined] `:admit`, or a refusal naming whether a human was asked
      def call(host, call:)
        host = SeenHosts.normalize(host)
        return admit(host, call, :lockfile, source: @lockfile_hosts.fetch(host)) if @lockfile_hosts.key?(host)

        board = @board.call
        case board.sandbox_policy.route_leave("host:#{host}", foreign: foreign?(host, call), level: level(board))
        when :grant_for_call then admit(host, call, :bypass)
        when :judge then judged(board, host, call)
        else park(board, host, call)
        end
      rescue StandardError => e
        Proxy::Server::Declined.new(reason: format(UNWRITTEN, host:, error: "#{e.class}: #{e.message}"),
                                    parked: false)
      end

      private

      def tell(text) = @tell.call(from: NOTE_FROM, text:)

      def level(board) = board.mode_switch.current.approval.name

      def foreign?(host, call)
        LITERALS.any? { _1.match?(host) } || @seen.call.foreign?(host, lineage: call.spawn || SeenHosts::MAIN)
      end

      def admit(host, call, reason, source: nil)
        @journal << Telemetry::ProxyAdmitted.new(host:, reason:, call: call.call_id, source:)
        :admit
      end

      def judged(board, host, call)
        case ruling(board.judge, host, call)
        when :approve then granted(host, call)
        when :deny then Proxy::Server::Declined.new(reason: format(REFUSED_BY_JUDGE, host), parked: false,
                                                    klass: :judge_denied)
        else park(board, host, call)
        end
      end

      def granted(host, call)
        @grants.grant(kind: :host, subject: host, requester: call.origin.requester, by: JUDGE)
        admit(host, call, :judge)
      end

      # A proxy thread has no reactor, so the judge runs in one of its own, which the wait bounds and cancels.
      def ruling(judge, host, call)
        Sync do |task|
          task.with_timeout(@wait) do
            judge.call(tool: TOOL, input: { "host" => host }, place: place(call))
          end
        end
      rescue Async::TimeoutError
        :fault
      end

      def place(call)
        Approval::Judge::Place.new(root: call.root, cwd: call.root, requester: call.origin.requester.name, outside: [])
      end

      def park(board, host, call)
        queue = board.approvals
        unless queue.respond_to?(:hold_decision)
          return Proxy::Server::Declined.new(reason: format(NOBODY, host),
                                             parked: false)
        end

        key = [call.origin.requester.name, host]
        return Proxy::Server::Declined.new(reason: format(REFUSED_BEFORE, host), parked: false) if refused?(key)

        hold(queue, host, call) if @lock.synchronize { @parked.add?(key) }
        Proxy::Server::Declined.new(reason: format(PARKED, host), parked: true)
      end

      def refused?(key) = @lock.synchronize { @refused.include?(key) }

      def hold(queue, host, call)
        requester = call.origin.requester
        key = [requester.name, host]
        decision = Approval::Parked::Queue::Decision.new(requester:, kind: GRANT, summary: "host:#{host}",
                                                         digest: Canonical.digest([GRANT, host, requester.name]))
        queue.hold_decision(decision) do |pending|
          @lock.synchronize { @parked.delete(key) }
          answered(pending, host, call, key)
        end
      rescue StandardError
        @lock.synchronize { @parked.delete(key) }
        raise
      end

      def refused(pending, key)
        @lock.synchronize { @refused << key } if pending.human? && !pending.approved? && !pending.postponed?
      end

      # The grant store and the approval decision hold a yes; a no is held here, for the chat, since nothing else
      # would stop a command that retries from asking the human the same question again.
      def answered(pending, host, call, key)
        if pending.approved? && pending.human?
          @grants.grant(kind: :host, subject: host, requester: call.origin.requester, by: HUMAN)
          tell(format(GRANTED, host))
        else
          refused(pending, key)
          tell(format(pending.postponed? ? POSTPONED : DENIED, host))
        end
      rescue StandardError => e
        tell(format(UNWRITTEN, host:, error: "#{e.class}: #{e.message}"))
      end
    end
  end
end
