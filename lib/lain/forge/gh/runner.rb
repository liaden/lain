# frozen_string_literal: true

module Lain
  module Forge
    class Gh
      # The one place a `gh` child is spawned, with the environment {Account} lends and nothing
      # added, so no caller can start gh as an account the config did not name.
      #
      # A refusal to run, a missing gh and a timeout are the caller's to word: each caller keeps
      # its own reading of them. The one translation is a gh that cannot be started, raised as
      # {Missing} so no caller has to know it arrives as an `Errno::ENOENT`.
      class Runner
        # The role asked for a verb it may not run. Raised before any process exists.
        class Refused < Error; end

        class Missing < Error; end

        ROLES = %i[write read gist open].freeze

        # The one spawn that runs before an account has a token, so it carries no account's environment.
        #
        # @param shell_out_factory [#call] builds the not-yet-run {Shell::Out}
        # @return [#call] given an account name, runs `gh auth token` for it and answers the {Shell::Out}
        def self.token_reader(shell_out_factory:)
          ->(name) { shell_out_factory.call("gh", "auth", "token", "--user", name).run_command }
        end

        # @param account [Account, Account::None] lends the child's environment
        # @param shell_out_factory [#call] builds the not-yet-run {Shell::Out}
        # @param cwd [String] where gh runs
        # @param timeout [Numeric, nil] seconds before the child is killed; nil takes Shell::Out's default
        def initialize(account:, cwd:, shell_out_factory: Shell::Out.public_method(:new), timeout: nil)
          @account = account
          @shell_out_factory = shell_out_factory
          @cwd = cwd
          @timeout = timeout
        end

        # @param argv [Array<String>] the words after "gh"
        # @param role [Symbol] one of {ROLES}; only `:read` narrows the argv today, by refusing a write verb
        # @param input [String, nil] written to the child's stdin; nil opens no pipe
        # @return [Shell::Out] already run
        # @raise [ArgumentError] for a role not in {ROLES}
        # @raise [Refused] when the role may not run the verb
        # @raise [Missing] when gh is not installed or the cwd is missing
        # @raise [Account::Refused] when the account has no token to lend
        # @raise [Shell::Out::Timeout]
        def run(argv, role:, input: nil)
          vet(argv, role)
          shell = @shell_out_factory.call("gh", *argv, cwd: @cwd, environment: @account.environment,
                                                       **timeout, **stdin(input))
          shell.run_command
          shell
        rescue Errno::ENOENT => e
          raise Missing, "gh could not be started: #{e.message}"
        end

        private

        def vet(argv, role)
          raise ArgumentError, "unknown gh role #{role.inspect}" unless ROLES.include?(role)
          return unless role == :read && Verbs.write?(argv)

          raise Refused, "gh #{argv.join(" ")} changes GitHub, which the read role may not run"
        end

        # Shell::Out cannot take a nil timeout; leaving the key out keeps its own default.
        def timeout = { timeout: @timeout }.compact

        def stdin(input) = input.nil? ? {} : { input: }
      end
    end
  end
end
