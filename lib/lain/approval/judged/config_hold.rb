# frozen_string_literal: true

module Lain
  module Approval
    class Judged
      # The project's config reads as an ordinary file, so a bash call that names it is held as a protected path
      # unless the call only reads. What cannot be shown to only read counts as a write, as the name alone did
      # when the classifier held every read of it too.
      class ConfigHold
        # Each reads only what it is named and writes nothing, with the flags the composed reader rule admits.
        READERS = %w[cat head tail wc nl grep sort cut tr rev sed].freeze
        VERDICT = ::Lain::Sensitivity::Verdict::TABLE.fetch(:gated).fetch(:protected)
        NONE = ::Lain::Sensitivity::Verdict::TABLE.fetch(:ordinary).fetch(:none)

        # @param policy [Sensitivity::Policy] whose root and file facts say where the config is
        # @param effect [Effect::ToolCall] only a bash call is held
        # @param cwd [String] absolute, where the call starts
        # @param within [String] absolute, the checkout the call runs in
        # @param parsed [Shell::Parse::Result, nil] the parse the stack carried for the command, so none is repeated
        def initialize(policy:, effect:, cwd:, within:, parsed: nil)
          @policy = policy
          @effect = effect
          @cwd = cwd
          @within = within
          @parsed = parsed
        end

        # @param path [String] absolute, a path the call names
        # @return [Sensitivity::Verdict] protected for the config a call may write, else ordinary
        def verdict(path) = holds?(path) ? VERDICT : NONE

        private

        def holds?(path)
          @effect.name == "bash" && !@policy.root.nil? && config?(path) && !reads_only?
        end

        def config?(path)
          configs = [@policy.root, @within].uniq.flat_map { ::Lain::Sensitivity::Roots.spellings(_1, @policy.file_facts) }
                                           .map { File.join(_1, ::Lain::ProjectDir.join("config.rb")) }
          [path, *landings(path)].any? { configs.include?(_1) }
        end

        def landings(path)
          ::Lain::Landing.of(path, cwd: File::SEPARATOR, facts: @policy.file_facts)
        rescue ::Lain::Landing::Dangling, SystemCallError, ArgumentError, EncodingError
          []
        end

        def reads_only?
          return @reads_only if defined?(@reads_only)

          command = ::Lain::Shell::Named.field_of(@effect.input, ::Lain::Shell::Named::COMMAND)
          @reads_only = command.is_a?(String) && reads_only_command?(command)
        end

        def reads_only_command?(command)
          term, = ::Lain::Shell::Reading.from(@parsed || ::Lain::Shell::Parse.new.call(command), @cwd)
          !term.nil? && term.stages.all? { reader?(_1.argv) }
        end

        def reader?(argv)
          program, *arguments = argv
          READERS.include?(program) && ComposedTerm::PROGRAMS.fetch(program).admits?(arguments)
        end
      end
    end
  end
end
