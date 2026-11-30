# frozen_string_literal: true

require "open3"

module Lain
  # Resource bounds for a command, as a cgroup scope under one slice.
  #
  # A scope is the only bound that covers detached descendants, and bwrap has no
  # cgroup flags, so the bound wraps the whole argv. {Scope} needs a systemd
  # user bus; {None} is the same shape for a box without one, so no caller asks
  # which it holds.
  module Limits
    Plan = Data.define(:argv, :env) do
      def initialize(argv:, env:)
        super(argv: argv.map(&:-@).freeze, env: env.to_h.to_h { |key, value| [-key, -value] }.freeze)
      end
    end

    # Absolute, since the child's PATH may name a directory the command can write, and these run outside the sandbox.
    SYSTEMD_RUN = "/usr/bin/systemd-run"
    SYSTEMCTL = "/usr/bin/systemctl"
    TRUE_PROGRAM = "/usr/bin/true"

    # The bus names ride in the parent env, so it passes whole; a secret-shaped name in it or in `env` does not.
    CAPTURE = ->(env, *argv) { Open3.capture2e(env.merge(Exec::SecretNames.unset(ENV.to_h.merge(env))), *argv) }

    # Only what it is handed, because a bus that the calls' own env does not name is a bus they cannot reach.
    PROBE = ->(env, *argv) { Open3.capture2e(env.to_h.except(*Exec::SecretNames.unset(env).keys), *argv, unsetenv_others: true) }

    # Probes the user bus once; an unset runtime dir fails loudly in systemd-run, so it is not run.
    #
    # @param env [Hash] what the commands that will be scoped are started with
    # @param runner [#call] takes an env and an argv, answers `[output, status]`
    # @return [Scope, None]
    def self.detect(env: ENV, runner: PROBE)
      return None if env["XDG_RUNTIME_DIR"].to_s.empty?

      plan = Scope.new.wrap([TRUE_PROGRAM], env: env.to_h)
      _out, status = runner.call(plan.env, *plan.argv)
      status.success? ? Scope.new : None
    rescue SystemCallError
      None
    end
  end
end
