# frozen_string_literal: true

module Lain
  module Sandbox
    # What a unit's sandbox is made of, in the one order its parts are folded: a later part's bind shadows an
    # earlier one's at the same path.
    module Parts
      # @param unit [Unit] whose paths, journal and runtime directory the parts use
      # @param root [String] the checkout, absolute
      # @param home [String] the user's home, which the sandbox hides
      # @return [Array<Part>]
      def self.standard(unit:, root:, home:, **)
        # The probe's env is the process's through the default child env, not the project's `env pass:`: a bus only
        # a passed name reaches is not found, and commands then run unscoped.
        limits = Limits.detect(env: ::Lain::Exec.child_env(ENV.to_h).compact)
        tools = Toolchains.discover(env: ENV, root:, home:)
        shown = [unit.runtime_dir, *targets(tools.binds(CallContext::NONE))]
        [Scope.for(limits:, journal: unit.journal), Home.new(root:),
         Caches.for(root:, home:, paths: unit.paths, journal: unit.journal, shown:), tools]
      end

      # @param words [Array<String>] a part's
      # @return [Array<String>] what they mount at
      def self.targets(words) = words.select { _1.start_with?(File::SEPARATOR) }.uniq
    end
  end
end
