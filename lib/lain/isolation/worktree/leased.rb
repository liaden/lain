# frozen_string_literal: true

module Lain
  module Isolation
    class Worktree
      # A checkout inside a worktree lain cut: every git call runs pinned to the repository lain registered, sealed
      # ({SealedGit}), and only after the tree is checked again against its registration, since a call may have
      # changed it after this checkout was taken.
      class Leased < Checkout
        prepend SealedGit

        # @param dir [String] where each command runs, the worktree or a directory inside it
        # @param registration [Registration]
        # @param shell_out_factory [#call]
        # @param env [Hash] merged beneath the worktree's own pin
        def initialize(dir, registration:, shell_out_factory:, env: {})
          super(dir, shell_out_factory:, env: env.merge(registration.env))
          @registration = registration
        end

        def run(*, **)
          refusal = @registration.refusal
          refusal.empty? ? super : Checkout::Done.refused(refusal)
        end
      end
    end
  end
end
