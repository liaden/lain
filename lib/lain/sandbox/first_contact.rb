# frozen_string_literal: true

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
      REASONS = { held: PARKED, refused: REFUSED_BEFORE, nobody: NOBODY }.freeze
      UNWRITTEN = "host %<host>s could not be granted (%<error>s)"
      JUDGED = "the judge admitted host %s on its first contact"
      HUMAN_GRANTED_EARLIER = "host %s was granted by the human earlier in this session"
      UNREADABLE = "host %<host>s is refused: %<error>s"
      GRANTED = "the human granted host %s: the command that needed it may be run again"
      DENIED = "the human refused host %s: do not retry it"
      POSTPONED = "the human postponed host %s: do not retry it until told"
      ADMIT_NOTES = { judge: JUDGED, human: HUMAN_GRANTED_EARLIER }.freeze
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
        # @param journal [#<<] where a refused leave is recorded, so the refusal is not written into nothing
        def initialize(grants, journal)
          @sandbox_policy = Policy.new(grants:, human: CLI::Human.new(kind: :none), journal:)
        end

        # @return [nil] there is no queue
        def approvals = nil

        # @return [Level]
        def mode_switch = ASK
      end

      # @param grants [Grants]
      # @param journal [#<<]
      # @return [FirstContact] that settles a host by its grant alone
      def self.unattended(grants:, journal:)
        board = Unattended.new(grants, journal)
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
        @parking = Parking.new
        @admits_lock = Monitor.new
        @judge_grant_ids_by_host = {}
        @human_grant_ids_by_host = {}
      end

      # @param host [String]
      # @param call [CallContext]
      # @return [Symbol, Proxy::Server::Declined] `:admit`, or a refusal naming whether a human was asked
      def call(host, call:)
        host = SeenHosts.normalize(host)
        return admit(host, call, :lockfile, source: @lockfile_hosts.fetch(host)) if @lockfile_hosts.key?(host)

        settle(@board.call, host, call, human_granted: admitted_this_session?(@human_grant_ids_by_host, host))
      rescue Grants::Unreadable => e
        Proxy::Server::Declined.new(reason: format(UNREADABLE, host:, error: e.message), parked: false)
      rescue StandardError => e
        Proxy::Server::Declined.new(reason: format(UNWRITTEN, host:, error: "#{e.class}: #{e.message}"),
                                    parked: false)
      end

      private

      # A human's yes to the host covers the whole session, except where a human's no to this requester stands, where
      # the policy refuses the lineage, or where the tripwire would hold the contact: those park as they would without
      # the yes, and the park is what marks a foreign target.
      def settle(board, host, call, human_granted:)
        policy = board.sandbox_policy
        foreign = foreign?(host, call)
        case route = policy.route_leave(hosted(host), foreign:, level: level(board), call:)
        when :grant_for_call then admit(host, call, :bypass)
        when :refuse then refuse(policy, host, call)
        else ask_or_admit(board, host, call, route, session_yes_holds: human_granted && session_free?(call, foreign),
                                                    foreign:)
        end
      end

      def ask_or_admit(board, host, call, route, session_yes_holds:, foreign:)
        return park(board, host, call) if refused_before?(host, call)
        return told_admit(host, call, :human, foreign:) if session_yes_holds

        route == :judge ? judged(board, host, call) : park(board, host, call)
      end

      def refused_before?(host, call)
        @parking.refused?(requester: call.origin.requester, subject: hosted(host).to_s)
      end

      def session_free?(call, foreign)
        Tripwire::Response.of(foreign ? call.marks | [:foreign_target] : call.marks) == :free
      end

      def tell(text) = @tell.call(from: NOTE_FROM, text:)

      def hosted(host) = Grants::Subject.new(kind: :host, name: host)

      def level(board) = board.mode_switch.current.approval.name

      def foreign?(host, call)
        LITERALS.any? { _1.match?(host) } || @seen.call.foreign?(host, lineage: call.spawn || SeenHosts::MAIN)
      end

      def admit(host, call, reason, source: nil, foreign: false)
        @journal << Telemetry::ProxyAdmitted.new(host:, reason:, call: call.call_id, source:, spawn: call.spawn,
                                                 foreign:)
        :admit
      end

      def refuse(policy, host, call)
        policy.refuse(hosted(host), call:)
        Proxy::Server::Declined.new(reason: format(NOBODY, host), parked: false)
      end

      def judged(board, host, call)
        return told_admit(host, call, :judge) if admitted_this_session?(@judge_grant_ids_by_host, host)

        case ruling(board.judge, host, call)
        when :approve then granted(host, call)
        when :deny then Proxy::Server::Declined.new(reason: format(REFUSED_BY_JUDGE, host), parked: false,
                                                    klass: :judge_denied)
        else park(board, host, call)
        end
      end

      # The sets live in this process only: a grant to the chat's agent would cover every child and the next session.
      # The judge set sits behind the foreign check route_leave makes, and the human set behind its marks and refusals.
      def granted(host, call)
        entry = @grants.grant(kind: :host, subject: host, requester: call.origin.requester, by: JUDGE)
        remember(@judge_grant_ids_by_host, host, entry)
        told_admit(host, call, :judge)
      end

      def remember(hosts, host, entry) = entry && @admits_lock.synchronize { hosts[host] = entry.id }

      # Keyed by the grant's id, so a revoke of that grant ends the admit and a later grant of the host starts it again.
      def admitted_this_session?(hosts, host)
        id = @admits_lock.synchronize { hosts[host] }
        !id.nil? && !@grants.revoked_id?(id)
      end

      def told_admit(host, call, reason, foreign: false)
        tell(format(ADMIT_NOTES.fetch(reason), host))
        admit(host, call, reason, foreign:)
      end

      def ruling(judge, host, call) = JudgeCall.call(judge, tool: TOOL, input: { "host" => host }, call:, wait: @wait)

      def park(board, host, call)
        requester = call.origin.requester
        held = @parking.hold(board.approvals, requester:, kind: GRANT, subject: hosted(host).to_s, spawn: call.spawn,
                                              foreign: foreign?(host, call)) do |pending|
          answered(pending, host, call)
        end
        Proxy::Server::Declined.new(reason: format(REASONS.fetch(held), host), parked: held == :held)
      end

      # The grant store and the approval decision hold a yes; the no is held by the Parking it parks through.
      def answered(pending, host, call)
        if pending.approved? && pending.human?
          remember(@human_grant_ids_by_host, host,
                   @grants.grant(kind: :host, subject: host, requester: call.origin.requester, by: HUMAN))
          tell(format(GRANTED, host))
        else
          tell(format(pending.postponed? ? POSTPONED : DENIED, host))
        end
      rescue StandardError => e
        tell(format(UNWRITTEN, host:, error: "#{e.class}: #{e.message}"))
      end
    end
  end
end
