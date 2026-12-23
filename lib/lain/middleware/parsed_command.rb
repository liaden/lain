# frozen_string_literal: true

require "delegate"

module Lain
  module Middleware
    # Parses a bash call's command once, at the head of a gated stack, so each
    # member and ladder rung below, and the tool itself, reads one
    # {Shell::Parse::Result} instead of parsing the same text again, and the
    # members that read paths share one {Shell::Named} of it, so no two spell
    # the directory differently and name different paths.
    #
    # The ladder is asked a context rather than the env, so the parse also rides
    # on the context, read by respond_to? as {Approval::Escalation::Noted} is,
    # and so does the call's {Approval::Disclosure}: built here rather than in a
    # rung, because a rung that adds a note changes what the rungs below it see.
    class ParsedCommand < Base
      BASH = "bash"

      # @!attribute parsed_command [Shell::Parse::Result, nil] nil when the call names no command
      # @!attribute named_command [Shell::Named] the paths the gate reads off that parse
      # @!attribute disclosure [Approval::Disclosure] what the call's files hold
      class Parsed < SimpleDelegator
        attr_reader :parsed_command, :named_command

        # @param context [Object] the context the call was asked in
        # @param parsed [Shell::Parse::Result, nil]
        # @param named [Shell::Named]
        # @param disclose [#call] `-> Approval::Disclosure`, asked at most once
        def initialize(context, parsed, named, disclose)
          super(context)
          @parsed_command = parsed
          @named_command = named
          @disclose = disclose
        end

        # Computed on first read, so a call no rung asks about, such as any call with confinement off,
        # never reads its files; a memo adds no note, so no rung below sees
        # anything it would not have.
        def disclosure = @disclosure ||= @disclose.call
      end

      # What a call that is not a command names: nothing, so nothing is held against it. A bash call that names no
      # command is {Shell::Named::UNREADABLE} instead, which stays opaque.
      Absent = Shell::Named.new(paths: [].freeze, opaque: false)

      # @param context [Object]
      # @param effect [Lain::Effect]
      # @param home [String, nil]
      # @return [Shell::Named] the paths a {ParsedCommand} left on the context, else a fresh parse's; {Absent}
      #   for a call to any tool but bash
      def self.named_in(effect, context, home:)
        return Absent unless effect.name == BASH

        context.respond_to?(:named_command) ? context.named_command : Shell::Named.for_call(effect, context, home:)
      end

      # @param command [Object] the command a reader is about to judge or run
      # @param context [Object]
      # @return [Shell::Parse::Result, nil] {.carried}, else a fresh parse; nil for a command that is not a String
      def self.parse_of(command, context)
        carried(command, context) || (Shell::Parse.new.call(command) if command.is_a?(String))
      end

      # A member between the gate's parse and its reader may rewrite the command, so a parse is used only for
      # the text it was made of.
      #
      # @param command [Object] the command a reader is about to judge or run
      # @param context [Object]
      # @return [Shell::Parse::Result, nil] the context's parse of exactly that command, else nil
      def self.carried(command, context)
        parsed = context.respond_to?(:parsed_command) ? context.parsed_command : nil
        parsed if parsed && parsed.source == command
      end

      # @param home [String, nil] for a `~` in the command, as the session's path policy reads it
      # @param scan [#call] `path -> Approval::Disclosure::Scanner::Count or nil`, what a file the call
      #   reads holds; required, so no stack reads the live disk by default
      # @param resolver [#for] the run's one resolver, which says whether `ls` is the system's; with the default
      #   none is, so no call counts as only a listing
      def initialize(scan:, home: nil, resolver: Shell::Executable::Resolver::NULL)
        @home = home
        @scan = scan
        @resolver = resolver
        super()
        freeze
      end

      def call(env, &app)
        effect = ::Lain::Sensitivity::Policy.unwrapped(env.fetch(:effect))
        return downstream(env, &app) unless effect.tool_call? && effect.name == BASH

        named, context = carry(effect, env[:context])
        downstream(env.merge(named:, context:), &app)
      end

      # What {#call} hands down for a bash call, so a caller outside the stack can build the context the gate will
      # read: the parse, its paths, and the disclosure, which no rung adds to.
      #
      # @param effect [Effect::ToolCall] a bash call
      # @param context [Object, nil] a caller threading no session has no context to carry it
      # @return [Array(Shell::Named, Object)] the paths, and the context carrying them
      def carry(effect, context)
        parsed = parse(effect)
        named = Shell::Named.for_call(effect, context, home: @home, parsed:)
        [named, context && carrying(context, parsed, named)]
      end

      private

      def carrying(context, parsed, named)
        Parsed.new(context, parsed, named, -> { disclosure(context, parsed, named) })
      end

      # Named from the session's directory, the one the row shows beside the call.
      def disclosure(context, parsed, named)
        Approval::Disclosure.of(named, cwd: ::Lain::Session.cwd_of(context).to_s, scan: @scan,
                                       listing: listing?(context, parsed))
      end

      def listing?(context, parsed)
        trust = Shell::PureListing::Trust.new(resolver: @resolver, worker_env: ::Lain::Session.worker_env_of(context))
        !parsed.nil? && Shell::PureListing.match?(parsed, trust:)
      end

      def parse(effect)
        command = effect.command
        Shell::Parse.new.call(command) if command.is_a?(String)
      end
    end
  end
end
