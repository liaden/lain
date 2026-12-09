# frozen_string_literal: true

module Lain
  module Approval
    # A human's plain allow of an exact call, replayed for its repeat under
    # `auto` so the judge does not send one call to the human twice.
    #
    # {Judged} asks it for a call the judge weighs, and for one it could not
    # weigh only for its size or kind (the object store, a write below the
    # checkout's top, too many matches), whose exact text is still the exact
    # call. Either way it asks only once the resolved-program bar has passed,
    # so a program rewritten since the human's answer goes back to them, and
    # only when no path the call names is a protected target, which is never
    # automatic. A walk or glob that reaches a protected file without naming it
    # still replays, since the human's yes covered that exact secret-bearing
    # walk, which ran contained when confinement is on, and the replay runs the
    # same way under the session's masks. An opaque command can mean another
    # call on each run, so it never replays. A once answer was for that run alone,
    # so it is not kept for replay, and a call whose contained run failed is asked about again, naming a grant.
    #
    # The context bar is checked here rather than left to {Escalation}, which
    # lets a human's allow through it, and a call that now reads a secret the
    # human's yes was not shown is asked again. The replay is the human's,
    # contained as their answer ran, so the sandbox treats it as the first.
    #
    # A human's release of files by the unmask grant is replayed for another call of the same
    # requester too, but only a pure read: every stage a known reader with
    # flags that keep it to its own operands, so nothing is written, deleted,
    # run or sent, and every file read whole and released with the same
    # bytes. It runs as a plain allow, so the ladder
    # contains it with the project's masks standing. Any other call over the
    # same files goes down the ladder as it would have.
    class RememberedAllow
      REMEMBERED = "a human approved this exact call earlier this session"
      RELEASED = "a human released these files' secrets earlier this session, and they are unchanged"
      # Each reads only what it is named and writes nothing, with the flags the composed reader rule admits.
      READERS = %w[cat head tail wc nl grep sort cut tr rev sed].freeze

      # A session with no queue has no human whose answer could be replayed.
      module None
        def self.call(_effect, _context) = nil

        def self.retried?(_effect, _context) = false
      end

      # @param command [String] a bash command
      # @param cwd [String] absolute, where it starts
      # @param parse [Shell::Parse::Result, nil] the command's parse when the caller holds it
      # @return [Boolean] whether every stage is a known reader with flags that keep it to its operands, and
      #   no redirect writes
      def self.reads_only?(command, cwd, parse: nil)
        term, = ::Lain::Shell::Reading.from(parse || ::Lain::Shell::Parse.new.call(command), cwd)
        !term.nil? && term.stages.all? { reader?(_1.argv) }
      end

      def self.reader?(argv)
        program, *arguments = argv
        READERS.include?(program) && ComposedTerm::PROGRAMS.fetch(program).admits?(arguments)
      end
      private_class_method :reader?

      # @param context [Object, nil] as {#call} is handed it
      # @return [Boolean] whether the context bars a human's earlier answer from being replayed
      def self.barred?(context) = context.respond_to?(:replay_barred?) && context.replay_barred?

      # @param queue [Parked::Queue] the session's one queue, which holds the human's answers
      # @param ledger [Sensitivity::Ledger] the run's one ledger, which the asking rung writes a human's file
      #   releases into when the human answers
      def initialize(queue:, ledger:)
        @queue = queue
        @ledger = ledger
        freeze
      end

      # @param effect [Effect::ToolCall]
      # @param context [Object, nil] as {Middleware::Gate} threads it through
      # @return [Escalation::Ruling, nil] the human's allow, or nil when none stands for this call
      def call(effect, context)
        return if Escalation.barred?(context) || RememberedAllow.barred?(context)

        exact(effect, context) || released(effect, context)
      end

      # @param effect [Effect::ToolCall]
      # @param context [Object, nil]
      # @return [Boolean] whether a contained run of this exact call failed, so a judge may refuse its retry but
      #   never let it out of the sandbox
      def retried?(effect, context)
        @queue.contained_failed?(requester: Parked::Queue.identity_for.name, tool: effect.name, input: effect.input,
                                 cwd: ::Lain::Session.cwd_of(context))
      end

      private

      def exact(effect, context)
        remembered = @queue.allowed_call(requester: Parked::Queue.identity_for.name, tool: effect.name,
                                         input: effect.input, cwd: ::Lain::Session.cwd_of(context))
        return unless remembered && shown?(remembered, context)

        noted_run(remembered, effect, context)
        Escalation::Ruling.allow(rung: Judged::NAME, because: REMEMBERED, authority: :human,
                                 contained: remembered.contained)
      end

      # A replayed contained run can fail as the first did, and the retry is then asked about again.
      def noted_run(remembered, effect, context)
        return unless remembered.contained

        @queue.ran_contained(effect.tool_use_id, requester: Parked::Queue.identity_for.name, tool: effect.name,
                                                 input: effect.input, cwd: ::Lain::Session.cwd_of(context))
      end

      def released(effect, context)
        return unless pure_read?(effect, context)

        Escalation::Ruling.allow(rung: Judged::NAME, because: RELEASED, authority: :human) \
          if @ledger.released_files?(Disclosure.in(context).whole_files,
                                     requester: Parked::Queue.identity_for.name)
      end

      # Read as a shell would only where {Shell::Reading} is certain, which refuses every redirect that writes.
      def pure_read?(effect, context)
        command = ::Lain::Shell::Named.field_of(effect.input, ::Lain::Shell::Named::COMMAND)
        return false unless effect.name == Parked::Queue::BASH && command.is_a?(String)

        parse = ::Lain::Middleware::ParsedCommand.carried(command, context)
        self.class.reads_only?(command, ::Lain::Session.cwd_of(context), parse:)
      end

      def shown?(remembered, context) = (Parked::Queue.secrets_of(Disclosure.in(context)) - remembered.secrets).empty?
    end
  end
end
