# frozen_string_literal: true

module Lain
  module Sandbox
    # What a unit's sandbox is made of, in the one order its parts are folded: a later part's bind shadows an
    # earlier one's at the same path. The run-later binds come after {Home}, which binds the checkout read-write, and
    # after {Granted}, which binds the chat's related directories read-only and then the grants, so no write grant over
    # a run-later path makes it writable. The checkout's decoys come last, so no bind after them shows a secret again.
    module Parts
      # The board of a unit built with none: its first contact has no one to ask, so no host is let in.
      NO_BOARD = -> { raise Error, "this sandbox was built with no switchboard to ask about a host" }
      private_constant :NO_BOARD

      # @param unit [Unit] whose paths, journal and runtime directory the parts use
      # @param root [String] the checkout, absolute
      # @param home [String] the user's home, which the sandbox hides
      # @param sensitivity [#call] answers the chat's own {Sensitivity}, asked once the board exists
      # @param overlaid [#call] whether a lease's overlay is on, which makes the run-later binds hold `.git` read-only
      # @param env_pass [Array<String>] the project's `env pass:` names, the host variables a command is given beside
      #   the toolchain and cache locations the parts derive from the host
      # @param env [#to_h] the host env the toolchains are looked for in and the passed names are read from
      # @param board [#call] answers the switchboard, which is built after the parts
      # @param seen [#call] answers the chat's {SeenHosts}
      # @param tell [#call] `(from:, text:)`, posts a note to the chat's live mailbox
      # @param first_contact [#call, nil] answers the chat unit's {FirstContact}, which a lease's proxy asks too, so a
      #   no to a host is a no to every tool; asked when the proxy is built, and built here when none is given
      # @param gh_runner [Forge::Gh::Runner, nil] runs a sandboxed gh on the host; a unit given none has no gh
      # @param gh_account [String, nil] the account that runner acts as, as the questions about it name it
      # @param sources [CallContext::Sources] where a call's grants are read from as its binds are made
      # @param limits [#wrap] how a command is scoped; by default what the host's user bus offers, probed through the
      #   process's default child env, not the project's `env pass:`: a bus only a passed name reaches is not found,
      #   and commands then run unscoped
      # @param layout [GitLayout::Reader] how the checkout's git dirs and config are read; by default as the process
      #   sees them
      # @param taint [#call] answers the session's {Sensitivity::Taint}, whose files are decoyed beside the listed ones
      # @return [Fold]
      def self.standard(unit:, root:, home:, sensitivity:, env_pass: [], env: ENV, board: NO_BOARD,
                        seen: -> { SeenHosts.unknown }, tell: ->(**) {}, first_contact: nil, overlaid: -> { false },
                        gh_runner: nil, gh_account: nil, sources: CallContext::Sources::NULL,
                        limits: Limits.detect(env: ::Lain::Exec.child_env(ENV.to_h).compact),
                        layout: GitLayout::Reader.new(root:), taint: -> { Sensitivity::Taint::NONE })
        tools = Toolchains.discover(env:, root:, home:)
        parts = [Scope.for(limits:, journal: unit.journal), Home.new(root:),
                 GitIdentity.for(root:, paths: unit.paths, journal: unit.journal),
                 caches(unit, root:, home:, tools:, env:), tools,
                 gh(unit, tools:, runner: gh_runner, account: gh_account, root:, board:, tell:),
                 Environment.from(env, pass: env_pass, paths: unit.paths),
                 *network(unit, root:, board:, seen:, tell:, first_contact:),
                 *granted_and_held(unit, root:, home:, sensitivity:, tell:, sources:, layout:)]
        later = run_later(unit, root, overlaid, parts, layout)
        Fold.new([*parts, later,
                  secrets(unit, root:, home:, sensitivity:, taint:, overlaid:, earlier: [*parts, later])])
      end

      # @param unit [Unit] whose journal, paths and emptied directories the part uses
      # @param root [String]
      # @param home [String]
      # @param sensitivity [#call]
      # @param taint [#call]
      # @param overlaid [#call]
      # @param earlier [Array<Part>] every part before it, whose binds its parent binds must not bury
      # @return [CheckoutSecrets]
      def self.secrets(unit, root:, home:, sensitivity:, taint:, overlaid:, earlier:)
        list = Confine::MaskList.new(root:, policy: sensitivity, taint:, journal: unit.journal)
        CheckoutSecrets.new(root:, list:, hidden_roots: [*Argv.roots(home), *unit.masks], overlaid:,
                            earlier: ->(call) { earlier.flat_map { _1.binds(call) } }, journal: unit.journal,
                            decoy_files: DecoyFiles.new(dir: unit.paths.container("decoys", key: "masks")))
      end

      # {GitDir} comes after {Granted}, so no write grant over the git dir makes its hooks or config writable.
      #
      # @return [Array<Part>]
      def self.granted_and_held(unit, root:, home:, sensitivity:, tell:, sources:, layout:)
        [Granted.new(root:, home:, journal: unit.journal, paths: unit.paths, sensitivity:, mounts: unit.mounts,
                     sources:),
         GitDir.for(root:, layout:, journal: unit.journal, tell:)]
      end

      # @param unit [Unit] whose paths hold its census of calls
      # @param root [String]
      # @param overlaid [#call]
      # @param parts [Array<Part>] the ones before it, whose binds it must not hide
      # @param layout [GitLayout::Reader] the one {GitDir} reads, which this part forgets a call from
      # @return [RunLaterBinds]
      def self.run_later(unit, root, overlaid, parts, layout)
        RunLaterBinds.new(root:, overlaid:, earlier: ->(call) { parts.flat_map { _1.binds(call) } },
                          paths: unit.paths, layout:)
      end

      def self.caches(unit, root:, home:, tools:, env:)
        shown = [unit.runtime_dir, *targets(tools.binds(CallContext::NONE))]
        Caches.for(root:, home:, paths: unit.paths, env:, journal: unit.journal, shown:)
      end

      # The stub is put in front of the toolchains' PATH, which nothing after it may set again.
      #
      # @return [GhShim, GhShim::None] none for a unit with no runner to reach gh by
      def self.gh(unit, tools:, runner:, account:, root:, board:, tell:)
        return GhShim::None.new unless runner

        policy = GhShim::Park.new(board:, grants: unit.grants, tell:)
        GhShim.new(runner:, grants: unit.grants, policy:, dir: -> { unit.runtime_dir }, root:, account:,
                   path: tools.env(CallContext::NONE)["PATH"])
      end

      # The runtime dir is a slot: {Unit#start} makes it after the parts are built.
      #
      # @param unit [Unit] whose grants the proxy answers by, and whose runtime dir holds its socket
      # @param first_contact [#call] what the proxy asks of a host no grant covers
      # @return [ProxyPart] holding the floor and first contact the server asks, which the unit answers to a fetch
      def self.proxy(unit, first_contact: Proxy::Server::REFUSE)
        floor = Proxy::Floor.new
        server = Proxy::Server.new(grants: unit.grants, floor:, journal: unit.journal,
                                   dir: -> { unit.runtime_dir }, first_contact:)
        ProxyPart.new(server:, floor:, first_contact:, journal: unit.journal, remake: unit.method(:remake_runtime_dir))
      end

      # The lockfiles are read once, here, since a commit made in the chat would change what they name.
      #
      # @param unit [Unit]
      # @param root [String]
      # @param board [#call]
      # @param seen [#call]
      # @param tell [#call]
      # @param given [#call, nil] answers the chat unit's, which is used as it is instead of building one
      # @return [FirstContact]
      def self.contact(unit, root:, board:, seen:, tell:, given: nil)
        return given.call if given

        asked = Config.grants(root:, paths: unit.paths).always_ask
        hosts = LockfileHosts.under(root, always_ask: asked)
        FirstContact.new(board:, grants: unit.grants, seen:, lockfile_hosts: hosts, journal: unit.journal, tell:)
      end

      # @return [Array<Part>] the proxy and the part that judges what the call left in the lockfiles
      def self.network(unit, root:, board:, seen:, tell:, first_contact: nil)
        [proxy(unit, first_contact: contact(unit, root:, board:, seen:, tell:, given: first_contact)),
         packages(unit, root:, board:, tell:)]
      end

      # The lookup is lain's own, from this process, so it needs nothing of the unit's proxy or grants.
      #
      # @return [Packages]
      def self.packages(unit, root:, board:, tell:)
        Packages.new(root:, get: Packages::Lookup.new, ruling: Packages::Ruling.new(board:), board:,
                     journal: unit.journal, tell:, approved: unit.approved)
      end

      # @param words [Array<String>] a part's
      # @return [Array<String>] what they mount at
      def self.targets(words) = words.select { _1.start_with?(File::SEPARATOR) }.uniq

      # A lease's parts, which add an {Overlay} of the lease after the {Home} that binds its checkout, since the
      # overlay is mounted over that bind. The overlay lays the checkout's decoys over the lease as a layer of its own.
      #
      # @param lease [Isolation::Lease]
      # @param probe [#supports?] answers whether bwrap mounts an overlay here
      # @param parts [Fold] what the lease's unit builds before the overlay is added
      # @return [Fold]
      def self.for_lease(lease:, probe:, parts:)
        overlay = Overlay.new(lease:, probe:, layer: parts.secrets.method(:layer_for))
        Fold.new([*parts.first(2), overlay, *parts.drop(2)])
      end
    end
  end
end
