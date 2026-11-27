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
    end
  end
end
