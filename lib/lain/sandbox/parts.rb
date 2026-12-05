# frozen_string_literal: true

module Lain
  module Sandbox
    # What a unit's sandbox is made of, in the one order its parts are folded: a later part's bind shadows an
    # earlier one's at the same path.
    module Parts
      # @param unit [Unit] whose paths, journal and runtime directory the parts use
      # @param root [String] the checkout, absolute
      # @param home [String] the user's home, which the sandbox hides
      # @param sensitivity [#call] answers the chat's own {Sensitivity}, asked once the board exists
      # @param env_pass [Array<String>] the project's `env pass:` names, the host variables a command is given beside
      #   the toolchain and cache locations the parts derive from the host
      # @param env [#to_h] the host env the toolchains are looked for in and the passed names are read from
      # @return [Array<Part>]
      def self.standard(unit:, root:, home:, sensitivity:, env_pass: [], env: ENV, **)
        # The probe's env is the process's through the default child env, not the project's `env pass:`: a bus only
        # a passed name reaches is not found, and commands then run unscoped.
        limits = Limits.detect(env: ::Lain::Exec.child_env(ENV.to_h).compact)
        tools = Toolchains.discover(env:, root:, home:)
        shown = [unit.runtime_dir, *targets(tools.binds(CallContext::NONE))]
        [Scope.for(limits:, journal: unit.journal), Home.new(root:),
         Caches.for(root:, home:, paths: unit.paths, journal: unit.journal, shown:), tools,
         Environment.from(env, pass: env_pass), proxy(unit),
         Granted.new(root:, home:, journal: unit.journal, paths: unit.paths, sensitivity:, mounts: unit.mounts)]
      end

      # The runtime dir is a slot: {Unit#start} makes it after the parts are built.
      #
      # @param unit [Unit] whose grants the proxy answers by, and whose runtime dir holds its socket
      # @return [ProxyPart]
      def self.proxy(unit)
        server = Proxy::Server.new(grants: unit.grants, floor: Proxy::Floor.new, journal: unit.journal,
                                   dir: -> { unit.runtime_dir })
        ProxyPart.new(server:, journal: unit.journal, remake: unit.method(:remake_runtime_dir))
      end

      # @param words [Array<String>] a part's
      # @return [Array<String>] what they mount at
      def self.targets(words) = words.select { _1.start_with?(File::SEPARATOR) }.uniq

      # A lease's parts, which add an {Overlay} of the lease after the {Home} that binds its checkout, since the
      # overlay is mounted over that bind.
      #
      # @param lease [Isolation::Lease]
      # @param probe [#supports?] answers whether bwrap mounts an overlay here
      # @param rest [Hash] what {.standard} takes
      # @return [Array<Part>]
      def self.for_lease(lease:, probe:, **rest)
        parts = standard(**rest)
        [*parts.first(2), Overlay.new(lease:, probe:), *parts.drop(2)]
      end
    end
  end
end
