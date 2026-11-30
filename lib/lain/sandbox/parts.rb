# frozen_string_literal: true

module Lain
  module Sandbox
    # What a unit's sandbox is made of, in the one order its parts are folded: a later part's bind shadows an
    # earlier one's at the same path.
    module Parts
      # @param root [String] the checkout, absolute
      # @param unit [Unit] whose journal says what a part cannot
      # @param home [String] the user's home, which the sandbox hides
      # @return [Array<Part>]
      def self.standard(unit:, root:, home:, **)
        # The probe's env is the process's through the default child env, not the project's `env pass:`: a bus only
        # a passed name reaches is not found, and commands then run unscoped.
        limits = Limits.detect(env: ::Lain::Exec.child_env(ENV.to_h).compact)
        [Scope.for(limits:, journal: unit.journal), Home.new(root:), Toolchains.discover(env: ENV, root:, home:)]
      end
    end
  end
end
