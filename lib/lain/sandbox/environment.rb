# frozen_string_literal: true

module Lain
  module Sandbox
    # The host variables a command inside is given: only the ones the project's `env pass:` and `LAIN_ENV_PASS` name,
    # since `--clearenv` leaves every other host name out, and lain's own pycache prefix, which a passed name never
    # replaces. Written inside {Sandbox}, where `Exec` is this namespace's, so the process-wide rule is named from the
    # root.
    class Environment
      include Part

      # Every name another part sets. A passed name never replaces one, so precedence does not depend on fold order.
      OWNED = [*Toolchains::ENV_NAMES, *Caches::ENV_NAMES, *ProxyPart::ENV_NAMES,
               ::Lain::Exec::Pycache::NAME].uniq.freeze

      # @param env [#to_h] the host environment
      # @param pass [Array<String>] the project's `env pass:` names
      # @param paths [::Lain::Paths] the unit's, whose state home keeps the pycache directory
      # @return [Environment]
      # @raise [::Lain::Exec::ChildEnv::Refused] when a passed name is secret-shaped
      def self.from(env, pass:, paths:)
        rule = ::Lain::Exec::ChildEnv.from(env, pass:)
        new(env.to_h.select { |name, _| rule.passes?(name) && !withheld?(name) }.freeze, paths)
      end

      def self.withheld?(name) = OWNED.include?(name) || ::Lain::Exec::ChildEnv::SCRUB.match?(name)

      # @param passed [Hash{String => String}] each passed name the host exports
      # @param paths [::Lain::Paths]
      def initialize(passed, paths)
        @passed = passed
        @paths = paths
        freeze
      end

      # @param _call [#checkout]
      # @return [Hash{String => String}]
      def env(_call) = @passed.merge(::Lain::Exec::Pycache.env(@paths))

      private_class_method :withheld?
    end
  end
end
