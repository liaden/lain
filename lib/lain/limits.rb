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

    # The bus names ride in the parent env, so it passes whole; a secret-shaped name in it or in `env` does not.
    CAPTURE = ->(env, *argv) { Open3.capture2e(env.merge(Exec::SecretNames.unset(ENV.to_h.merge(env))), *argv) }

    # Probes the user bus once; an unset runtime dir fails loudly in systemd-run, so it is not run.
    #
    # @return [Scope, None]
    def self.detect(env: ENV, runner: CAPTURE)
      return None if env["XDG_RUNTIME_DIR"].to_s.empty?

      _out, status = runner.call(env.to_h, "systemd-run", "--user", "--scope", "true")
      status.success? ? Scope.new : None
    rescue SystemCallError
      None
    end
  end
end
