# frozen_string_literal: true

require "open3"
require "pathname"

module Lain
  module Isolation
    # A bwrap box for agent code lain runs on the host with nobody watching: the verifier's command, the grader's
    # tests, a worker's checks. The home is hidden under a tmpfs, the network is unshared, and the env starts empty
    # and gets back only the toolchain names. The toolchains, the checkout, its git dir and the caller's writable
    # dirs are bound back at their real paths. Nested user namespaces stay open, because lain's own suite starts
    # bwrap inside the box.
    class HostBox
      Wrapped = Data.define(:argv, :env)

      # Names set inside beyond {Exec::ChildEnv::KEEP}: pre-commit's skip list, and the toolchain and target dir
      # a caller pins. `--clearenv` drops a name nobody listed without a word, and a SKIP that never arrived once
      # let a whole suite start inside a hook run.
      PASS_ENV = %w[SKIP RUSTUP_TOOLCHAIN CARGO_TARGET_DIR].freeze

      # Kept by {Exec::ChildEnv::KEEP} for a host child, but the host's working directory is a project path, and
      # `--chdir` sets the box's own.
      WITHHELD = %w[PWD].freeze

      CALL = Data.define(:checkout).new(checkout: :rw)

      PROBED = Concurrent::Map.new

      # @param env [#fetch, #to_h] the process env, where bwrap is looked for and the toolchain names are read
      # @param runner [#call] takes an argv, returns [output, Process::Status]
      # @return [HostBox, EnvOnly] probes once per bwrap and runner: one start costs about 14 ms
      def self.detect(env: ENV, runner: Open3.method(:capture2e))
        path = env.fetch("PATH", "")
        bwrap = Shell::Path.find("bwrap", path:)
        return EnvOnly unless bwrap

        overlay, userns = probe(bwrap, Shell::Path.find("true", path:) || "true", runner)
        userns ? new(bwrap:, env:, overlay:) : EnvOnly
      end

      # @return [Array(Boolean, Boolean)] whether `--tmp-overlay` works, and whether a user namespace does
      def self.probe(bwrap, truth, runner)
        PROBED.compute_if_absent([bwrap, runner]) do
          base = [bwrap, "--unshare-user", "--ro-bind", "/", "/"]
          overlay = runner.call(*base, "--overlay-src", "/usr", "--tmp-overlay", "/usr", truth).last.success?
          [overlay, overlay || runner.call(*base, truth).last.success?].freeze
        end
      end
      private_class_method :probe

      # @param bwrap [String] the bwrap binary
      # @param env [#fetch, #to_h] the process env
      # @param overlay [Boolean] whether bwrap offers `--tmp-overlay`
      def initialize(bwrap:, env:, overlay:)
        @bwrap = bwrap
        @env = env.to_h.freeze
        @home = @env.fetch("HOME") { Dir.home }
        @toolchains = Toolchains.new(home: @home, env: @env, overlay:)
        freeze
      end

      # @param argv [Array<String>] the command
      # @param cwd [String] the checkout, absolute; bound read-write and run in
      # @param env [Hash] already scrubbed by {Exec.child_env}; {PASS_ENV} names are kept by name
      # @param writable [Array<String>] extra rw binds (a tmp dir, a result dir)
      # @return [Wrapped]
      def wrap(argv, cwd:, env:, writable: [])
        parts = [@toolchains, Runtime.new(@env), Sandbox::Home.new(root: cwd), GitDir.new(root: cwd),
                 Writable.new(writable), Inside.new(cwd:, env: inside(env, cwd))]
        Wrapped.new(argv: Sandbox::Argv.for(parts, CALL, term: argv, home: @home, nested_userns: true, bwrap: @bwrap),
                    env:)
      end

      # @return [Boolean] always true
      def confined? = true

      private

      def inside(env, cwd) = @toolchains.default_for(cwd).merge(@env.merge(env).compact.select { passed?(_1) })

      def passed?(name)
        return false if WITHHELD.include?(name)

        PASS_ENV.include?(name) ||
          (Exec::ChildEnv::KEEP.match?(name) && !Exec::ChildEnv::SECRET.match?(name) &&
           !Exec::ChildEnv::COCKPIT.include?(name))
      end

      # Words for paths that exist, so a box without a toolchain gets no mount bwrap would refuse.
      module Binds
        def ro(path) = File.exist?(path) ? ["--ro-bind", path, path] : []
      end

      # Read-only binds for every installed toolchain, not only the default, so a project's own
      # rust-toolchain.toml or `.tool-versions` finds its version offline. Cargo's home is never bound whole:
      # its credentials and config sit at its root, so only bin, registry and git come back. Each home gets its
      # own tmpfs first, because one outside the hidden roots would otherwise show through the read-only root;
      # cargo's lock files are written there and vanish.
      class Toolchains
        include Sandbox::Part
        include Binds

        CARGO_SHARED = %w[registry git].freeze
        DEFAULT_LINE = /^default_toolchain\s*=\s*"([^"]+)"/
        TOOLCHAIN_FILES = %w[rust-toolchain.toml rust-toolchain].freeze

        # @param home [String]
        # @param env [Hash]
        # @param overlay [Boolean] lay a throwaway overlay over the cargo caches, so a crate cargo unpacks is
        #   written there rather than refused
        def initialize(home:, env:, overlay:)
          @mise = env.fetch("MISE_DATA_DIR") { File.join(home, ".local", "share", "mise") }
          @rustup = env.fetch("RUSTUP_HOME") { File.join(home, ".rustup") }
          @cargo = env.fetch("CARGO_HOME") { File.join(home, ".cargo") }
          @overlay = overlay
          @default = read_default
          freeze
        end

        # rustup's settings.toml is never bound, because its override table names the human's projects; its
        # default comes in as RUSTUP_TOOLCHAIN instead. That name outranks a toolchain file, so it is left
        # out wherever the checkout or a dir above it has one.
        # @param cwd [String]
        # @return [Hash{String => String}]
        def default_for(cwd) = @default && !toolchain_file?(cwd) ? { "RUSTUP_TOOLCHAIN" => @default } : {}

        # @return [Array<String>]
        def binds(_call) = [*ro(File.join(@mise, "installs")), *rustup, *cargo]

        private

        # The nested workspace profile mounts this home read-only, and rustup then fails to make update-hashes.
        def rustup
          toolchains = File.join(@rustup, "toolchains")
          return [] unless File.directory?(toolchains)

          ["--tmpfs", @rustup, *ro(toolchains), "--dir", File.join(@rustup, "update-hashes")]
        end

        def cargo
          return [] unless File.directory?(@cargo)

          ["--tmpfs", @cargo, *ro(File.join(@cargo, "bin")), *cargo_caches]
        end

        def read_default
          settings = File.join(@rustup, "settings.toml")
          File.file?(settings) ? File.read(settings)[DEFAULT_LINE, 1] : nil
        end

        def toolchain_file?(cwd)
          Pathname(cwd).ascend.any? { |dir| TOOLCHAIN_FILES.any? { (dir + _1).file? } }
        end

        def cargo_caches
          CARGO_SHARED.map { File.join(@cargo, _1) }.select { File.directory?(_1) }.flat_map do |dir|
            @overlay ? ["--overlay-src", dir, "--tmp-overlay", dir] : ro(dir)
          end
        end
      end

      # What the tmpfs over /run and the read-only root take away that a build or a suite needs.
      class Runtime
        include Sandbox::Part
        include Binds

        RESOLV_CONF = "/etc/resolv.conf"

        # @param env [Hash]
        def initialize(env)
          @runtime_dir = env["XDG_RUNTIME_DIR"]
          freeze
        end

        # The runtime dir is made empty, so the user's systemd bus is absent and `systemd-run --user` cannot
        # open a scope outside the box.
        # @return [Array<String>]
        def binds(_call) = [*resolv_conf, "--tmpfs", "/var/tmp", *(["--dir", @runtime_dir] if @runtime_dir)]

        private

        # /etc/resolv.conf links into /run, which the tmpfs hides, so HostBox resolves that link and binds back
        # only its target: the resolver's dir also holds its varlink socket, which answers a lookup from outside
        # the unshared network.
        def resolv_conf
          target = File.realpath(RESOLV_CONF)
          target.start_with?("/run/") ? ro(target) : []
        rescue SystemCallError
          []
        end
      end

      # The git dir a checkout's commands read. A linked worktree's shared dir is read-only whole and its own
      # dir read-write, so `git add` and `git commit` fail there. The `.git` entry itself is made a mount point
      # (a gitfile read-only, a directory read-write) and so is the `.git` of every submodule the launch-time
      # index or `.gitmodules` names, so a boxed command can neither repoint them nor rename `.git` away and put
      # a repo of its own there. Inside, hooks, config, config.worktree, commondir and modules are read-only
      # where they exist at launch, since each can name a command (a hook, `core.fsmonitor`) the human's next
      # git run executes. A directory `.git` stays writable, because git swaps index and ref files in by rename
      # and a read-only mount refuses that.
      #
      # The boundary: nothing is created on the host to cover a missing entry, because a file the box did not
      # make is one lain's own clone guard reads as tampering. So a commondir (the main one), config.worktree
      # or modules the box creates, every other entry of a directory `.git` (info/, gitdir, worktrees/*, HEAD,
      # objects), and a gitlink or nested repo the box adds (`git update-index --cacheinfo 160000` over a repo
      # with its own config) are writable, and are left to an audit at box exit that refuses on any `.git`
      # entry the box created.
      class GitDir
        include Sandbox::Part
        include Binds

        LOCKED = %w[config config.worktree commondir hooks modules].freeze
        SUBMODULE_PATH = /^\s*path\s*=\s*(\S.*?)\s*$/
        GITLINK = /\A160000 \h+ \d\t(.+)\z/
        LS_FILES = ["git", "-c", "core.fsmonitor=false", "ls-files", "-s", "-z"].freeze

        # @param root [String] the checkout
        def initialize(root:)
          @root = root
          @marker = File.join(root, ".git")
          freeze
        end

        # @return [Array<String>]
        def binds(_call)
          return ["--bind", @marker, @marker, *locked(@marker), *submodules] if File.directory?(@marker)

          own = GitPointer.target(@marker)
          own ? ro(@marker) + linked(own) + submodules : []
        end

        private

        def linked(own)
          pointer = File.join(own, "commondir")
          common = File.file?(pointer) ? File.expand_path(File.read(pointer).strip, own) : own
          [*ro(common), "--bind", own, own, *locked(own)]
        end

        def submodules = (listed + gitlinks).uniq.flat_map { ro(File.join(@root, _1, ".git")) }

        def listed
          list = File.join(@root, ".gitmodules")
          File.file?(list) ? File.read(list).scan(SUBMODULE_PATH).flatten : []
        end

        def gitlinks
          refusal = Clone::Guard.refusal(@root)
          raise Error, "git ls-files refused in #{@root}: #{refusal}" unless refusal.empty?

          out, status = Open3.capture2(GitEnv::SPAWN, *LS_FILES, chdir: @root, err: File::NULL)
          raise Error, "git ls-files failed in #{@root} (exit #{status.exitstatus})" unless status.success?

          out.split("\0").filter_map { _1[GITLINK, 1] }
        end

        def locked(dir) = LOCKED.flat_map { ro(File.join(dir, _1)) }
      end

      # The caller's read-write binds, each shown on the host once the command exits.
      class Writable
        include Sandbox::Part

        # @param paths [Array<String>]
        def initialize(paths)
          @paths = paths.dup.freeze
          freeze
        end

        # @return [Array<String>]
        def binds(_call) = @paths.flat_map { ["--bind", _1, _1] }
      end

      # Where the command runs and the env it gets.
      class Inside
        include Sandbox::Part

        # @param cwd [String]
        # @param env [Hash{String => String}]
        def initialize(cwd:, env:)
          @cwd = cwd
          @env = env.freeze
          freeze
        end

        # @return [Array<String>]
        def binds(_call) = ["--chdir", @cwd]

        # @return [Hash{String => String}]
        def env(_call) = @env
      end

      # The fallback where bwrap is absent or cannot make a user namespace: the env scrub alone.
      module EnvOnly
        NOTICE = Telemetry::CapabilityDegraded.new(
          capability: :host_box, requirer: "Lain::Isolation::HostBox",
          provider: "bwrap cannot create a user namespace (check kernel.unprivileged_userns_clone and " \
                    "user.max_user_namespaces), so host-run commands get the env scrub only: " \
                    "absolute-path reads and network are not blocked"
        )

        # Takes {HostBox#wrap}'s cwd and writable too, and needs neither: nothing is bound.
        # @param argv [Array<String>]
        # @param env [Hash]
        # @return [Wrapped] the argv unchanged, the env scrubbed
        def self.wrap(argv, env:, **) = Wrapped.new(argv:, env: Exec.child_env(env))

        # @return [Boolean] always false
        def self.confined? = false

        # @return [Telemetry::CapabilityDegraded] what to journal once, naming what is not blocked
        def self.notice = NOTICE
      end
    end
  end
end
