# frozen_string_literal: true

module Lain
  module Exec
    # Names a spawn must not inherit, for a child that runs outside {ChildEnv}'s
    # allowlist and still has to lose the credentials the process holds.
    module SecretNames
      # @param env [#keys] the environment the child would inherit
      # @param keep [Array<String>] secret-shaped names the caller leaves inherited on purpose
      # @return [Hash{String => nil}] Process.spawn semantics: nil deletes the name in the child
      def self.unset(env = ENV, keep: [])
        (env.keys.grep(ChildEnv::SECRET) - keep).to_h { |name| [name, nil] }
      end

      # What a git step that talks to an ssh remote merges back over {.unset}, since the agent socket is
      # secret-shaped and would otherwise be unset with the tokens.
      # @return [Hash{String => String}] empty when the process holds no agent
      def self.ssh_agent_env = ENV.slice("SSH_AUTH_SOCK")
    end
  end
end
