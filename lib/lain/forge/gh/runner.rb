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

        ROLES = %i[write read gist open model].freeze

        # The one spawn that runs before an account has a token, so it carries no account's environment.
        #
        # @param shell_out_factory [#call] builds the not-yet-run {Shell::Out}
        # @return [#call] given an account name, runs `gh auth token` for it and answers the {Shell::Out}
        def self.token_reader(shell_out_factory:)
          ->(name) { shell_out_factory.call("gh", "auth", "token", "--user", name).run_command }
        end

        BINARY = "gh"
        SETPRIV = "setpriv"
        PDEATHSIG = %w[--pdeathsig KILL].freeze

        # What goes before gh so the kernel kills it when the thread that started it ends, by setpriv's own path. None
        # on a box with no setpriv outside the root, where gh runs as it always did.
        #
        # @param path [String] the PATH setpriv is looked for on
        # @param root [String, nil] a directory nothing is taken from, since what lives there is written by a sandbox
        # @return [Array<String>]
        def self.parent_guard(path: ENV.fetch("PATH", ""), root: nil)
          found = locate(SETPRIV, path:, root:)
          found ? [found, *PDEATHSIG] : []
        end

        # The real path of the first executable of that name on a PATH, taken from no directory that is relative,
        # missing or inside the root: a file in the root is one the sandbox may have written.
        #
        # @param name [String]
        # @param path [String]
        # @param root [String, nil]
        # @return [String, nil]
        def self.locate(name, path:, root: nil)
          safe_entries(path, root).filter_map { File.join(_1, name) }.find { File.file?(_1) && File.executable?(_1) }
                                  &.then { File.realpath(_1) }
        end

        def self.safe_entries(path, root)
          fenced = root && real_or_given(root)
          path.to_s.split(File::PATH_SEPARATOR).filter_map { real_entry(_1, fenced) }.uniq
        end

        # A root that is not there yet fences by the path it was given.
        def self.real_or_given(root)
          File.realpath(root)
        rescue SystemCallError
          File.expand_path(root)
        end

        def self.real_entry(entry, fenced)
          return unless entry.start_with?(File::SEPARATOR)

          real = File.realpath(entry)
          real unless fenced && (real == fenced || real.start_with?("#{fenced}#{File::SEPARATOR}"))
        rescue SystemCallError
          nil
        end
        private_class_method :safe_entries, :real_entry, :real_or_given

        SYSTEM_PATH = "/usr/bin:/bin"

        # @return [String] where gh runs unless a call says otherwise
        attr_reader :cwd

        # @param account [Account, Account::None] lends the child's environment
        # @param shell_out_factory [#call] builds the not-yet-run {Shell::Out}
        # @param cwd [String] where gh runs
        # @param timeout [Numeric, nil] seconds before the child is killed; nil takes Shell::Out's default
        # @param guard [Array<String>] the words a model's gh is started behind, so it dies with its parent
        # @param binary [String] the program that is gh; a caller that lends a token gives its real path
        def initialize(account:, cwd:, shell_out_factory: Shell::Out.public_method(:new), timeout: nil,
                       guard: self.class.parent_guard(root: cwd), binary: BINARY)
          @account = account
          @shell_out_factory = shell_out_factory
          @cwd = cwd
          @timeout = timeout
          @guard = guard
          @binary = binary
        end

        # @param argv [Array<String>] the words after "gh"
        # @param role [Symbol] one of {ROLES}; `:read` refuses a write verb, and `:model` refuses the verbs a model
        #   may never run, which is all it refuses: the caller of a model's write parks it before it asks
        # @param cwd [String] where this call's gh runs, over the runner's own
        # @param timeout [Numeric, nil] seconds before this call's child is killed, over the runner's own
        # @param env [Hash{String=>String}] added to the child's environment after the account's
        # @param on_spawn [#call, nil] given the child's pid as it starts, for a caller that must end it
        # @param input [String, nil] written to the child's stdin; nil opens no pipe
        # @return [Shell::Out] already run
        # @raise [ArgumentError] for a role not in {ROLES}
        # @raise [Refused] when the role may not run the verb
        # @raise [Missing] when gh is not installed or the cwd is missing
        # @raise [Account::Refused] when the account has no token to lend
        # @raise [Shell::Out::Timeout]
        def run(argv, role:, cwd: @cwd, timeout: @timeout, env: {}, on_spawn: nil, input: nil)
          vet(argv, role)
          environment = @account.environment.merge(env)
          shell = @shell_out_factory.call(*guard_for(role), @binary, *argv, cwd:, environment:,
                                                                            **extras(timeout, input))
          on_spawn ? shell.run_command(on_spawn:) : shell.run_command
          shell
        rescue Errno::ENOENT => e
          raise Missing, "gh could not be started: #{e.message}"
        end

        # What the child may find by name: the directory its gh was found in, and the system's, and nothing else.
        #
        # @return [String] a PATH
        def search_path
          home = File.dirname(@binary) if @binary.start_with?(File::SEPARATOR)
          [home, *SYSTEM_PATH.split(File::PATH_SEPARATOR)].compact.uniq.join(File::PATH_SEPARATOR)
        end

        # @return [Array<String>] what the account lends the child, for a caller that masks what the child printed;
        #   none when it has no token to lend
        def secrets
          @account.environment.values
        rescue Account::Refused
          []
        end

        private

        # Only a model's gh is the sandbox's to leave running.
        def guard_for(role) = role == :model ? @guard : []

        def vet(argv, role)
          raise ArgumentError, "unknown gh role #{role.inspect}" unless ROLES.include?(role)

          why = refusal(argv, role)
          raise Refused, "gh #{argv.join(" ")} #{why}" if why
        end

        def refusal(argv, role)
          case role
          when :read then "changes GitHub, which the read role may not run" if Verbs.write?(argv)
          when :model then "is refused to a model" if Verbs.forbidden_to_a_model?(argv)
          end
        end

        # Shell::Out cannot take a nil timeout; leaving the key out keeps its own default.
        def limit(seconds) = { timeout: seconds }.compact

        def extras(timeout, input) = { **limit(timeout), **(input.nil? ? {} : { input: }) }
      end
    end
  end
end
