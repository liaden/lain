# frozen_string_literal: true

require "fileutils"
require "open3"
require "pathname"

module Lain
  module Confine
    Profile = Data.define(:name, :exec_dirs, :exec_files, :read_dirs, :write_dirs, :masks, :tmpfs_bytes, :trace,
                          :connect_ports, :unix_dirs, :sealed, :call_tmpdir, :homes, :hidden, :private_net, :unmasked,
                          :ignored_configs, :mise_data, :unread, :toolchain)

    # What one call may do: run beneath `exec_dirs` and exactly `exec_files`,
    # read beneath `read_dirs`, write beneath `write_dirs`, and never see
    # `masks`. `trace` records every exec. `connect_ports` are the TCP ports it may
    # connect to and `unix_dirs` the directories whose Unix sockets it may
    # reach; the reader has neither. `:none` runs as before, `:traced`
    # only watches, `:reader` confines, and `:workspace` confines while
    # writing the project, which `sealed` keeps from planting what runs
    # later, and `:grant` is a workspace with one build tool's ports, from
    # {.grant}. A workspace's `call_tmpdir`, once {#for_call} names one, is the
    # dir made for a single call and removed after it. `homes` are the
    # {PrivateHome}s mounted over a home dir, `hidden` the toolchain files a
    # workspace shows empty and never runs, and `private_net` says each stage
    # of the call has a network namespace of its own, holding only loopback,
    # so the stages of one pipeline cannot reach each other over it. `unmasked` says a human let the call
    # read the project's secrets, so what it wrote is scanned for them after. `ignored_configs` are the roots
    # whose mise config a granted mise install reads none of, and `mise_data` the dir it installs to. `unread` names
    # each related directory the call cannot read, with why, which its result's last line says. `toolchain` is the
    # rustup default the call is told by name, since a box withholds the settings file. Both unconfined
    # profiles still run under lain-fence as a reaper, so a stopped call
    # leaves no descendant behind; that covers a call made through a sandbox,
    # and `--confine off` or a box lacking bwrap or Landlock builds none.
    #
    # A value: a {Launcher} turns it into argv. Every path is absolute and,
    # for a mask, already resolved, because bwrap aborts on a mask that is a
    # symlink. The project is the first read dir, which is how {Bwrap} finds
    # it to bind back over the private /tmp.
    class Profile
      # The call's /tmp is a tmpfs of its own, discarded when it exits, so it
      # is granted whole; tmpfs would otherwise take up to half of RAM.
      TMPFS_BYTES = 1024 * 1024 * 1024

      UNCONFINED = %i[none traced].freeze
      # The classes a reader profile may grant a program outside /usr: one the project could have put there is
      # the plant it exists to stop.
      GRANTED_CLASSES = %i[system user].freeze

      SYSTEM_EXEC = %w[/usr].freeze
      # bwrap's /proc belongs to the call's own pid namespace, so it shows
      # only the call's processes; /proc/self alone would cover only the fence.
      SYSTEM_READ = %w[/usr /etc /proc /dev/null /dev/urandom /tmp].freeze
      SYSTEM_WRITE = %w[/dev/null /tmp].freeze

      # rustup's proxies in .cargo/bin exec the real tools out of its
      # toolchains, so those run; the rest are read. git dies without its user
      # config, and a mise ruby reads its own install tree. A path that does
      # not exist grants nothing.
      HOME_EXEC = %w[.rustup/toolchains].freeze
      INSTALLS = ".local/share/mise/installs"
      HOME_READ = [".rustup", ".cargo/bin", ".config/git", ".gitconfig", INSTALLS].freeze

      # Run by name wherever a call or its hooks name them. Static binaries only: an interpreter-run linter
      # (yamllint, markdownlint) needs its interpreter chain granted, and a dynamic one its loader and libraries.
      LINTERS = %w[shellcheck shfmt actionlint].freeze

      # A shim is a link to mise, which reads the project's config and goes online, so a workspace never runs it.
      MISE_SHIMS = ".local/share/mise/shims"
      MISE = %w[/usr/bin/mise /usr/local/bin/mise].freeze
      HOME_MISE = ".local/bin/mise"
      # It can hold gem server credentials; shown empty, bundler reads no config at all.
      BUNDLE_CONFIG = ".bundle/config"

      # `require "resolv"` opens it at load time. Its landing is read, never the dir that also holds the upstream
      # servers and the resolver's sockets.
      RESOLV_CONF = "/etc/resolv.conf"
      # A test suite that asks whether Landlock is active reads this, and skips itself in silence when it cannot.
      LSM_LIST = "/sys/kernel/security/lsm"

      # The files rustup reads for a project's toolchain, which outrank the default.
      TOOLCHAIN_FILES = %w[rust-toolchain.toml rust-toolchain].freeze

      # @param cwd [String] absolute
      # @return [Boolean] whether it or a directory above it holds one, which outranks rustup's default
      def self.toolchain_file?(cwd)
        Pathname(cwd).ascend.any? { |dir| TOOLCHAIN_FILES.any? { (dir + _1).file? } }
      end

      # Relative to the root: files a later shell, hook or toolchain run reads
      # and acts on. The lain dir a later session reads is sealed too, at the
      # path `ProjectDir` owns.
      PROJECT_SEALED = %w[.envrc .pre-commit-config.yaml rust-toolchain.toml rust-toolchain .cargo/config.toml
                          .cargo/config .tool-versions mise.toml .mise.toml mise.local.toml .mise.local.toml
                          .mise/config.toml .config/mise.toml .config/mise/config.toml mise/config.toml].freeze

      # The TCP ports each build tool fetches on. Landlock bounds a port, never
      # a host, so a granted port is open to whatever code the build runs, and
      # `Profiles` grants one only while nothing the build could load is fresh.
      GRANTS = { "bundle" => [443, 80], "cargo" => [443], "git" => [443], "mise" => [443] }.freeze

      # The backends that build from source or run a plugin's scripts, none of which a granted mise install may use.
      MISE_REFUSED_BACKENDS = %w[asdf vfox cargo go npm pipx gem spm dotnet].freeze

      # nss-resolve's socket dir: a name resolves through it, so no grant needs a
      # datagram socket, which the fence refuses whatever the profile says.
      RESOLVER = "/run/systemd/resolve"

      # Relative to cargo's home: what it fetches into. The rest holds its bin
      # and its credentials.
      CARGO_WRITES = %w[registry git .package-cache].freeze

      # What a commit in a linked worktree writes in the main checkout's git dir. git rewrites packed-refs by
      # renaming a lock beside it in that dir, which is not granted, so whatever rewrites it fails here.
      COMMIT_WRITES = %w[objects refs logs].freeze

      # A workspace seal the call could replace, through a link it can repoint.
      class Unsealable < Error
        attr_reader :path, :link, :root

        # @param path [String] the sealed path as written
        # @param link [String] the link inside the writes on its way
        # @param root [String, nil] the project being sealed
        def initialize(path:, link:, root: nil)
          @path = path
          @link = link
          @root = root
          super("cannot seal #{path}: #{link} is a link inside the writable project")
        end

        # @return [Symbol] the profile the call would have run under
        def profile = :workspace
      end

      # A clone lain cut whose git dir holds a name that redirects git, which a call may have planted.
      class Tampered < Error
        # @return [String] the clone
        attr_reader :path

        # @return [Symbol] the profile the call would have run under
        attr_reader :profile

        # @param path [String] the clone
        # @param why [String] what was found there
        # @param profile [Symbol] the profile the call would have run under
        def initialize(path:, why:, profile:)
          @path = path
          @profile = profile
          super("#{path}: #{why}")
        end
      end

      # A root that holds lain's state home would let a call write the lease records lain trusts.
      class HoldsState < Error
        attr_reader :path

        # @param path [String] the root
        # @param state [String] lain's state home beneath it
        def initialize(path:, state:)
          @path = path
          super("a workspace root must not hold lain's state home #{state}, whose lease records lain trusts, " \
                "got #{path.inspect}")
        end

        # @return [Symbol] the profile the call would have run under
        def profile = :workspace
      end

      # A TMPDIR at or above home would make home writable.
      class HomeTmpdir < Error
        attr_reader :path

        # @param path [String] the TMPDIR
        def initialize(path:)
          @path = path
          super("a workspace TMPDIR must not be home or hold it, got #{path.inspect}")
        end

        # @return [Symbol] the profile the call would have run under
        def profile = :workspace
      end

      def initialize(name:, trace:, exec_dirs: [], exec_files: [], read_dirs: [], write_dirs: [], masks: [],
                     connect_ports: [], unix_dirs: [], sealed: [], tmpfs_bytes: TMPFS_BYTES, call_tmpdir: nil,
                     homes: [], hidden: [], private_net: false, unmasked: false, ignored_configs: [],
                     mise_data: nil, unread: {}, toolchain: nil)
        grants = { exec_dirs:, exec_files:, read_dirs:, write_dirs:, masks:, unix_dirs:, hidden:, ignored_configs: }
        absolute([*grants.values.flatten, *sealed.map(&:path), *homes.map(&:path), *mise_data])
        raise ArgumentError, "a private network has no host port to connect to" if private_net && connect_ports.any?

        super(name:, trace:, tmpfs_bytes:, connect_ports: valid_ports(connect_ports).freeze, sealed: sealed.dup.freeze,
              call_tmpdir: call_tmpdir&.-@, homes: homes.dup.freeze, private_net: private_net == true,
              unmasked: unmasked == true, mise_data: mise_data&.-@,
              unread: Profile.settled_unread(unread), toolchain:,
              **grants.transform_values { |paths| paths.map(&:-@).freeze })
      end

      # @param unread [Hash{String => String}]
      # @return [Hash{String => String}] frozen, its strings interned
      def self.settled_unread(unread) = unread.to_h { |dir, why| [-dir, -why] }.freeze

      # The fence and bwrap resolve a relative path against wherever they
      # happen to run, which is not a grant anyone wrote.
      def absolute(paths)
        relative = paths.reject { _1.start_with?(File::SEPARATOR) }
        raise ArgumentError, "a profile path must be absolute, got #{relative.first.inspect}" if relative.any?
      end
      private :absolute

      def valid_ports(ports)
        bad = ports.find { !(_1.is_a?(Integer) && _1.between?(1, 65_535)) }
        raise ArgumentError, "a connect port must be an integer from 1 to 65535, got #{bad.inspect}" if bad

        ports.dup
      end
      private :valid_ports

      def network_phrase(network)
        return "with network" if network == true

        network ? "network only on ports #{network.join(", ")}" : "no network"
      end
      private :network_phrase

      def unread_phrase = unread.map { |dir, why| "; not read: #{Utf8.escaped(dir)} (#{Utf8.escaped(why)})" }.join

      private :unread_phrase

      def home_phrase
        mounted = homes.map { "private ~/#{File.basename(_1.path)}" }
        ["home masked", *mounted].join(", ")
      end
      private :home_phrase

      # @return [Boolean] whether the kernel bounds what the call may reach
      def confined? = Profile.confines?(name)

      # An unconfined profile covers every confined one, whatever that one masks: it grants nothing by list because
      # it limits nothing, and it cannot mask.
      #
      # @param other [Profile]
      # @return [Boolean] whether this profile lets a call do everything the other does and masks nothing the other
      #   shows. Compared: exec_dirs, exec_files, read_dirs, write_dirs, connect_ports, unix_dirs (superset), masks
      #   (subset), private_net (a profile without it covers one with it), trace (true covers false), and
      #   call_tmpdir as a slot: one with a dir of its own is covered only by one with a dir of its own, whichever
      #   dir it is. Not compared:
      #   name, homes, hidden, sealed, tmpfs_bytes, mise_data, ignored_configs, unread, unmasked.
      def covers?(other)
        return false if other.trace && !trace

        !confined? || (other.confined? && slot_filled?(other) && grants_at_least?(other))
      end

      CALL_DIR_SLOT = "<call dir>"

      def slot_filled?(other) = call_tmpdir || !other.call_tmpdir

      def slotted(list) = public_send(list).map { _1 == call_tmpdir ? CALL_DIR_SLOT : _1 }
      private :slot_filled?
      protected :slotted

      GRANT_LISTS = %i[exec_dirs exec_files read_dirs write_dirs connect_ports unix_dirs].freeze

      def grants_at_least?(other)
        (other.private_net || !private_net) && masks.difference(other.masks).empty? &&
          GRANT_LISTS.all? { |list| other.slotted(list).difference(slotted(list)).empty? }
      end
      private :grants_at_least?

      # A granted mise keeps its state, its cache and sigstore's in the call's own dir, and reads its own config
      # there, so it trusts nothing a human trusted and writes nothing that lasts beyond its data dir.
      #
      # @param session [Array<String>] the names the child would otherwise inherit or be lent
      # @return [Hash{String => String, nil}] what the call's env must say for the profile to hold, nil unsetting a
      #   name; none but for a granted mise install
      def env(session = [])
        ignored_configs.empty? ? rustup_env : rustup_env.merge(mise_env_for(session))
      end

      def rustup_env = toolchain ? { "RUSTUP_TOOLCHAIN" => toolchain } : {}

      def mise_env_for(session)
        own = File.join(call_tmpdir || "/tmp", "mise")
        Profile.mise_env(ignored_configs, session).merge("MISE_STATE_DIR" => File.join(own, "state"),
                                                         "MISE_CONFIG_DIR" => File.join(own, "config"),
                                                         "MISE_CACHE_DIR" => File.join(own, "cache"),
                                                         "XDG_CACHE_HOME" => File.join(own, "xdg-cache"),
                                                         "MISE_DATA_DIR" => mise_data)
      end
      private :rustup_env, :mise_env_for

      # Read by mise wherever it starts, so no hook, `[env]` script or template in a config under `roots` runs,
      # and no backend that builds or runs a plugin is used. Every other MISE_ name is unset, since one can trust
      # a config, name another, or turn a download into a build.
      #
      # @param roots [Array<String>] absolute, none holding a path separator
      # @param session [Array<String>] the names the child would otherwise see
      # @return [Hash{String => String, nil}]
      def self.mise_env(roots, session = [])
        joined = roots.join(File::PATH_SEPARATOR)
        session.grep(/\AMISE_/).to_h { [_1, nil] }.merge(
          "MISE_IGNORED_CONFIG_PATHS" => joined, "MISE_CEILING_PATHS" => joined,
          "MISE_DISABLE_BACKENDS" => MISE_REFUSED_BACKENDS.join(",")
        )
      end

      # @return [Boolean] whether the call could read the project's secret files
      def unmasked? = unmasked

      # @param net_enforced [Boolean] whether the kernel bounds TCP ports at all; below Landlock ABI 4 a confined
      #   profile with no private network still reaches the host's
      # @return [Boolean, Array<String>] true when the call could reach the network, the granted ports when only
      #   they could be, false when none
      def network(net_enforced: true)
        return true unless confined? && (net_enforced || private_net)

        connect_ports.map(&:to_s).presence || false
      end

      # @param net_enforced [Boolean] as for {#network}
      # @return [String] the line a bash result ends with, so the model reads what its run lacked
      def tier_line(net_enforced: true)
        return "[ran: unconfined, with network]" unless confined?

        "[ran: #{name}; #{network_phrase(network(net_enforced:))}; no /dev/dri; #{home_phrase}#{unread_phrase}]"
      end

      # A TMPDIR other processes share holds their scratch too, so a call
      # writes a dir of its own beneath it instead, and may run what it writes
      # there, as a test suite runs the scripts it makes. Only a profile that
      # names one has a dir its call may remove.
      #
      # @param dir [String] absolute; made for the call, beneath `granted`
      # @param granted [String] the TMPDIR this profile writes
      # @return [Profile] this one, writing `dir` where it wrote `granted`
      # @raise [ArgumentError] when `granted` is not written, is the private /tmp, or `dir` is not beneath it
      def for_call(dir, granted:)
        raise ArgumentError, "this profile writes no #{granted.inspect}" unless write_dirs.include?(granted)
        raise ArgumentError, "#{granted.inspect} is already private to the call" if SYSTEM_WRITE.include?(granted)
        unless dir != granted && Landing.under?(dir, granted)
          raise ArgumentError, "a call's TMPDIR must be beneath #{granted.inspect}, got #{dir.inspect}"
        end

        with(write_dirs: write_dirs.map { _1 == granted ? dir : _1 }, exec_dirs: [*exec_dirs, dir], call_tmpdir: dir)
      end

      # @param name [Symbol, String] a profile's name, as a record journals it
      # @return [Boolean] whether a profile of that name bounds what the call may reach
      def self.confines?(name) = !UNCONFINED.include?(name.to_sym)

      # @param path [String] a resolved program
      # @return [Boolean] whether the fence lets the call exec it, and nothing hides it
      def runs?(path)
        return false if hidden.any? { Landing.under?(path, _1) }

        exec_files.include?(path) || exec_dirs.any? { path.start_with?("#{_1}/") }
      end

      # A mise install's own bin holds the interpreter its scripts name by
      # `env`, by their binstub's own dir, or through `bundle exec`, and the
      # install is read already, so running it reaches nothing new.
      #
      # @param realpath [String] a resolved program
      # @param home [String] absolute
      # @return [String, nil] the bin dir of the one install `realpath` sits directly in
      def self.install_bin(realpath, home:)
        installs = File.join(landing(home), INSTALLS)
        return unless realpath.start_with?("#{installs}/")

        tool, version, bin, name, *rest = realpath.delete_prefix("#{installs}/").split(File::SEPARATOR)
        File.join(installs, tool, version, bin) if bin == "bin" && name && rest.empty?
      end

      # @return [String, nil] the project, which every builder grants as the first read dir
      def project = read_dirs.first

      # @return [String, nil] the first mask that is or holds a grant, which masking would empty
      def overmask
        grants = [*exec_dirs, *exec_files, *read_dirs, *write_dirs]
        masks.find { |mask| grants.any? { Landing.under?(_1, mask) } }
      end

      NONE = new(name: :none, trace: false)
      TRACED = new(name: :traced, trace: true)

      # @param root [String] absolute; the project, read whole
      # @param home [String] absolute; where the toolchain grants are looked for
      # @param masks [Array<String>] resolved paths hidden from the call
      # @param exec_files [Array<String>] programs outside /usr the call may run
      # @param trace [Boolean] false where this kernel cannot trace
      # @param related [Array<String>] absolute; directories outside the project read whole, their masks among `masks`
      # @param unread [Hash{String => String}] each related directory left unread, with why
      # @param tmpdir [String] where a call writes its own dir, from which no git dir is read
      # @return [Profile]
      # @raise [Tampered] when the root is a clone lain cut whose git dir was tampered with
      def self.reader(root:, home:, masks: [], exec_files: [], trace: true, related: [], unread: {},
                      tmpdir: Dir.tmpdir)
        refuse_tampered(landing(root), :reader)
        new(name: :reader, trace:, exec_files:, masks:, write_dirs: SYSTEM_WRITE, unread:,
            exec_dirs: [*SYSTEM_EXEC, *HOME_EXEC.map { File.join(home, _1) }],
            read_dirs: [landing(root), *git_reads(root, tmpdir), *related.map { landing(_1) }, *SYSTEM_READ,
                        *HOME_READ.map { File.join(home, _1) }])
      end

      # git cannot run without the git dir a linked worktree points at, nor without the objects a clone lain cut
      # reads through alternates; the latter comes from lain's own record, never from the alternates file.
      def self.git_reads(root, tmpdir)
        [*linked_git_dir(root, tmpdir), *Isolation::Clone::Guard.upstream_objects(landing(root))]
      end
      private_class_method :git_reads

      # The reader's reach, plus writes to the project and the caller's TMPDIR,
      # which Ruby and this repo need on the project's filesystem. So a call
      # cannot plant what runs later, each persistence path that exists is
      # bound read-only, each directory above one is bound over itself so it
      # cannot be renamed away, and a seal reached through a link inside the
      # writes is refused. An absent one is not enforced: it is listed for a
      # check after the call. Where git cannot answer, `.git` is sealed whole,
      # and with no `.git` the list is the lain dir and {PROJECT_SEALED}. A background
      # child ends with the call, in bwrap's pid namespace. What
      # fails: in a linked worktree, ref deletion, gc, pack-refs and worktree
      # add; in an ordinary checkout, any .git/config write (branch -D leaves
      # its section, branch -m exits 128 with the ref renamed), git inside a
      # submodule, and worktree add, prune and remove.
      #
      # {PROJECT_SEALED} is a fixed list at the root, so it cannot seal what
      # rustup, cargo and mise also read from every dir between the cwd and
      # the root (`crates/x/.cargo/config.toml`, `sub/.tool-versions`), nor
      # mise's globs, `.config/mise/conf.d/*.toml` and `mise.<env>.toml`. Its
      # nested names pin `.cargo`, `.config`, `.mise` and `mise` in place,
      # so a project where one of them is a link is refused whole. For a name
      # that is absent, sealing is only a report after the call, and the pairs
      # matter: cargo reads `.cargo/config` over `.cargo/config.toml`, and
      # rustup `rust-toolchain` over `rust-toolchain.toml`, so a call that
      # creates the absent one of a pair overrides the present, sealed one.
      #
      # A project's own build output runs as {#running} says. The exact file
      # {RESOLV_CONF} lands on and {LSM_LIST} are read; cargo's home is a
      # {PrivateHome}; bundler's user config and every mise binary are
      # hidden. `Profiles` gives a plain workspace call a private loopback,
      # one per stage, since bwrap wraps each stage on its own.
      #
      # @param root [String] absolute; the project, read and written whole
      # @param home [String] absolute; where the toolchain grants are looked for
      # @param tmpdir [String] absolute; the caller's TMPDIR, never home or above it
      # @param masks [Array<String>] resolved paths hidden from the call
      # @param exec_files [Array<String>] programs outside /usr the call may run
      # @param trace [Boolean] false where this kernel cannot trace
      # @param configs [Array<String>] git config files git reads for the root; each one the call could
      #   rewrite is sealed, as `.git/config` is, so no include, hook path or fsmonitor can be planted there
      # @param execs [ExecRules] the build output the call runs
      # @return [Profile]
      # @raise [Unsealable] when a seal is reached through a link inside the writes
      # @raise [HomeTmpdir] when the TMPDIR is home or holds it
      # @raise [Tampered] when the root is a clone lain cut whose git dir was tampered with
      # @raise [HoldsState] when the root is lain's state home or holds it
      def self.workspace(root:, home:, tmpdir:, masks: [], exec_files: [], trace: true, configs: [],
                         execs: ExecRules.project(root))
        refuse_workspace(root, home, tmpdir)
        refuse_tampered(landing(root), :workspace)
        reader = reader(root:, home:, masks:, exec_files:, trace:, tmpdir:)
        project = reader.read_dirs.first
        git = Seal.git_dirs(project, tmpdir:)
        writes = [project, tmpdir, *commit_writes(project, git)]
        homes = PrivateHome.of(home)
        hooks = hooks_outside(project, git)
        new(**reader.to_h, name: :workspace, sealed: sealing(project, git, tmpdir, configs), homes:,
                           write_dirs: [*writes, *homes.map(&:path), *SYSTEM_WRITE],
                           exec_dirs: [*reader.exec_dirs, *hooks],
                           read_dirs: [*reader.read_dirs, *parent_git_dir(project, git), *system_files, *hooks],
                           hidden: hidden(home)).running(execs)
      end

      # So a project's own tests run, each rule's directory runs where it is a
      # real directory now, reached through no link from the project, so no
      # call can point one elsewhere for the next. A `CARGO_TARGET_DIR`
      # outside the project runs nothing. lain-fence grants only what exists
      # when it starts, so a dir the call makes runs from the next call on;
      # `Profiles` makes a cargo checkout's `target/` before the call for that reason.
      #
      # @param execs [ExecRules] the build output the call's bounds run
      # @return [Profile] this one, running each such directory under its project
      def running(execs)
        project = read_dirs.first
        with(exec_dirs: [*exec_dirs, *execs.dirs.select { Profile.real_beneath?(_1, project) }].uniq)
      end

      # @param dir [String] absolute
      # @param project [String] absolute, landed
      # @return [Boolean] whether `dir` and every directory between it and the project is a real directory
      def self.real_beneath?(dir, project)
        return false unless dir != project && Landing.under?(dir, project)

        names = dir.delete_prefix(project).split(File::SEPARATOR).reject(&:empty?)
        names.each_index.all? { File.lstat(File.join(project, *names.take(_1 + 1))).directory? }
      rescue SystemCallError
        false
      end

      # The seals a workspace call in `root` would hold, refused as {.workspace} refuses them.
      #
      # @param root [String] absolute
      # @param tmpdir [String] absolute; the caller's TMPDIR
      # @return [Array<Seal>]
      # @raise [Unsealable] when a seal is reached through a link inside the writes
      def self.seals(root:, tmpdir:)
        project = landing(root)
        sealing(project, Seal.git_dirs(project, tmpdir:), tmpdir, [])
      end

      # A config file the call could rewrite is sealed; one in the TMPDIR is not, since a call writes only its
      # own dir beneath it.
      def self.sealing(project, git, tmpdir, configs)
        lasting = [project, *commit_writes(project, git)]
        rewritable = configs.select { |file| lasting.any? { Landing.under?(file, _1) } }
        Seal.of(project, git, writable: [*lasting, tmpdir], also: rewritable)
      end
      private_class_method :sealing

      # What a workspace build depends on beyond its seals: a path that comes or goes changes the profile.
      #
      # @param root [String]
      # @param home [String]
      # @return [Array<String>]
      def self.watched(root, home)
        [File.join(root, "target"), File.join(home, PrivateHome::CARGO),
         File.join(home, BUNDLE_CONFIG), File.join(home, MISE_SHIMS), RESOLV_CONF]
      end

      # cargo runs its build scripts out of `target/`, so a link or a file
      # there gets cargo no grant; {#running} grants the real one.
      #
      # @param project [String]
      # @return [Array<String>, nil] the target dir, none when absent, nil when it is not a real directory
      def self.target(project)
        path = File.join(project, "target")
        File.lstat(path).directory? ? [path] : nil
      rescue Errno::ENOENT
        []
      rescue SystemCallError
        nil
      end

      def self.system_files
        [*landing_file(RESOLV_CONF), LSM_LIST]
      end
      private_class_method :system_files

      def self.landing_file(path)
        landed = File.realpath(path)
        File.file?(landed) ? [landed] : []
      rescue SystemCallError
        []
      end
      private_class_method :landing_file

      # @param home [String] absolute; the home whose toolchain files are looked for
      # @return [Array<String>] the landing of each toolchain file a workspace mounts empty
      def self.hidden(home) = [*landing_file(File.join(home, BUNDLE_CONFIG)), *mise_binaries(home)].uniq

      # @param home [String] absolute
      # @return [Array<String>] where each mise binary, and the one mise's shims link to, lands
      def self.mise_binaries(home)
        binaries = [*MISE, File.join(home, HOME_MISE), *shim_target(File.join(home, MISE_SHIMS))]
        binaries.flat_map { landing_file(_1) }.uniq
      end

      def self.shim_target(shims)
        Dir.each_child(shims).lazy.map { File.join(shims, _1) }.select { File.symlink?(_1) }.first(1)
      rescue SystemCallError
        []
      end
      private_class_method :shim_target

      # The workspace profile with a build tool's ports, the resolver's socket
      # dir, and what the tool writes outside the project: bundle its gem home
      # and its user cache, cargo its fetched sources; the workspace's exec
      # rules already run `target/`. Every seal the workspace holds is kept. Where a
      # write cannot be bounded, the workspace profile comes back unchanged,
      # with no ports.
      #
      # A granted bundle install writes the gem home, which holds the gems lain
      # itself loads, so the install can change code lain runs later. That was
      # accepted. The dir RubyGems installs executables to is never granted:
      # where it sits inside the gem home it is sealed, and where it would sit
      # there but is absent, bundle gets no grant, since an absent seal is only
      # checked after the call.
      #
      # @param program [String] a key of {GRANTS}
      # @param root [String] absolute; the project, read and written whole
      # @param home [String] absolute; where the toolchain grants are looked for
      # @param tmpdir [String] absolute; the caller's TMPDIR, never home or above it
      # @param masks [Array<String>] resolved paths hidden from the call
      # @param exec_files [Array<String>] programs outside /usr the call may run
      # @param trace [Boolean] false where this kernel cannot trace
      # @param env [#[]] where bundler's GEM_HOME and BUNDLE_USER_* are read from
      # @return [Profile] named :grant, or the workspace profile when a write cannot be bounded
      # @raise [ArgumentError] for a program with no grant
      # @raise [Unsealable] when a seal is reached through a link inside the writes
      def self.grant(program:, root:, home:, tmpdir:, masks: [], exec_files: [], trace: true, env: ENV)
        workspace(root:, home:, tmpdir:, masks:, exec_files:, trace:).granting(program, home:, env:)
      end

      # @param program [String] a key of {GRANTS}
      # @param home [String] absolute
      # @param env [#[]]
      # @return [Profile] this workspace profile granted `program`'s ports, named :grant; itself when a
      #   write cannot be bounded
      # @raise [ArgumentError] for a program with no grant
      def granting(program, home:, env: ENV)
        ports = GRANTS.fetch(program) { raise ArgumentError, "no build tool is granted as #{program.inspect}" }
        tool = BuildTool.of(program, project: read_dirs.first, home:, env:)
        return self unless tool

        with(name: :grant, connect_ports: ports, unix_dirs: [RESOLVER], read_dirs: [*read_dirs, RESOLVER],
             write_dirs: [*write_dirs, *tool.writes], sealed: [*sealed, *tool.seals],
             homes: homes.map { _1.opening(tool.writes) }, private_net: false, hidden: hidden - tool.shown,
             ignored_configs: tool.ignored_configs, mise_data: tool.mise_data)
      end

      # git's answer is read a line per path, and a TMPDIR at or above home grants home.
      def self.refuse_workspace(root, home, tmpdir)
        raise ArgumentError, "a workspace root must not contain a newline, got #{root.inspect}" if root.include?("\n")

        refuse_state_root(root)
        return unless tmpdir.start_with?(File::SEPARATOR) && Landing.under?(landing(home), landing(tmpdir))

        raise HomeTmpdir.new(path: tmpdir)
      end
      private_class_method :refuse_workspace

      # A clone sits two levels into the container, or three under a lease root's aside dir; anything shallower
      # holds the records beside the clones.
      def self.refuse_state_root(root)
        container = landed_ancestry(Isolation::Clone::Guard.container)
        project = landing(root)
        raise HoldsState.new(path: root, state: File.dirname(container)) if holds_records?(project, container)
      end
      private_class_method :refuse_state_root

      # The container is made at the first lease, so before it exists its nearest existing ancestor is resolved
      # and the rest appended: a linked state home must be compared where it really is. Nothing is made here.
      def self.landed_ancestry(path)
        missing = []
        until File.exist?(path) || path == File::SEPARATOR
          missing.unshift(File.basename(path))
          path = File.dirname(path)
        end
        File.join(landing(path), *missing)
      end
      private_class_method :landed_ancestry

      def self.holds_records?(project, container)
        return Landing.under?(File.dirname(container), project) unless Landing.under?(project, container)

        parts = Pathname(project).relative_path_from(container).each_filename.to_a
        parts.size < 2 || parts[1..] == [Isolation::Worktree::RETAINED]
      end
      private_class_method :holds_records?

      def self.refuse_tampered(project, profile)
        why = Isolation::Clone::Guard.refusal(project)
        raise Tampered.new(path: project, why:, profile:) unless why.empty?
      end
      private_class_method :refuse_tampered

      # @param root [String]
      # @param git [Array<String>] common dir and git dir, or none
      # @return [Array<String>] what a commit writes in a git dir outside the project
      def self.commit_writes(root, git)
        common, gitdir = git
        return [] if common.nil? || Landing.under?(common, root)

        [*COMMIT_WRITES.map { File.join(common, _1) }, *(gitdir == common ? [] : [gitdir])]
      end
      private_class_method :commit_writes

      # git cannot run in a project inside a repository without reading that repository's git dir, which a commit
      # would write whole; it is read, and only what {.commit_writes} names is written.
      def self.parent_git_dir(root, git)
        common, = git
        common && !Landing.under?(common, root) ? [common] : []
      end
      private_class_method :parent_git_dir

      # bwrap binds a project back over the private /tmp where it lands, so a
      # root reached through a link must be named by its landing, and so must
      # anything keyed on a root.
      #
      # @param root [String]
      # @return [String] the resolved root, or `root` as written when it cannot be resolved
      def self.landing(root)
        root.start_with?(File::SEPARATOR) ? File.realpath(root) : root
      rescue SystemCallError
        root
      end

      # git runs a hook beneath a hooks dir outside the project, a shared clone's upstream's among them, only
      # when the call may read and exec it; it is sealed, so what runs there is what the human put there.
      #
      # @param project [String]
      # @param git [Array<String>] {Seal.git_dirs} of `project`
      # @return [Array<String>] the hooks dir where it lands, or none
      def self.hooks_outside(project, git)
        hooks = git[2]
        return [] unless hooks && File.directory?(hooks)

        landed = landing(hooks)
        return [] if Landing.under?(landed, project)

        Seal.hooks_vouched?(project, git.first, landed) ? [landed] : []
      end
      private_class_method :hooks_outside

      # A linked worktree's or a submodule's `.git` is a file naming a git dir
      # outside the project, and git cannot run without reading it. A worktree's
      # names the main checkout's git dir in turn, through `commondir`.
      #
      # @param root [String]
      # @param tmpdir [String] where the call writes its own dir
      # @return [Array<String>] the git dir outside the project, or none
      def self.linked_git_dir(root, tmpdir)
        admin = GitPointer.linked_admin(root, tmpdir:)
        admin ? [GitPointer.common_of(admin)] : []
      end
      private_class_method :linked_git_dir

      # The git dir a `.git` file names, taken only where nothing the call can write vouches for it.
      module GitPointer
        # A call can write the project's `.git` file, so its word is taken only when the git dir it names, which the
        # call cannot write, names this checkout back.
        #
        # @param root [String]
        # @param tmpdir [String] the caller's TMPDIR, where a call writes its own dir
        # @return [String, nil] where the git dir lands, nil when `.git` is no pointer or the git dir disowns it
        def self.linked_admin(root, tmpdir: Dir.tmpdir)
          pointer = ::Lain::Isolation::GitPointer.target(File.join(root, ".git"))
          admin = pointer && File.realpath(pointer)
          admin if admin && !swappable?(admin, root, tmpdir) && owned_by?(admin, root) && common_of(admin)
        rescue SystemCallError
          nil
        end

        # A call can write the project and its own dir under the TMPDIR, so a git dir there passes the checks and is
        # then swapped for a link before the next call binds it. A project kept under the TMPDIR keeps its git dirs.
        def self.swappable?(admin, root, tmpdir)
          project = File.realpath(root)
          tmp = Profile.landing(tmpdir)
          Landing.under?(admin, project) || (Landing.under?(admin, tmp) && !Landing.under?(project, tmp))
        end
        private_class_method :swappable?

        # A worktree's admin dir, which names its common dir, names its `.git` file; a submodule's config names its
        # checkout. A linked worktree can write its own admin `config`, so that arm counts only for a submodule's
        # git dir.
        def self.owned_by?(admin, root)
          back = read_or_empty(File.join(admin, "gitdir")).strip
          checkout = read_or_empty(File.join(admin, "config"))[/^\s*worktree\s*=\s*(.+)$/, 1]
          (!back.empty? && File.exist?(File.join(admin, "commondir")) &&
            File.realpath(back, admin) == File.realpath(File.join(root, ".git"))) ||
            (submodule_admin?(admin) && !checkout.nil? && File.realpath(checkout.strip, admin) == File.realpath(root))
        rescue SystemCallError
          false
        end
        private_class_method :owned_by?

        def self.submodule_admin?(admin)
          admin.include?("/.git/modules/") && !File.exist?(File.join(admin, "commondir"))
        end
        private_class_method :submodule_admin?

        def self.read_or_empty(path)
          File.read(path)
        rescue SystemCallError
          ""
        end
        private_class_method :read_or_empty

        # git lays a worktree's admin dir out at `<common>/worktrees/<name>`, under a common dir that names no other,
        # so a `commondir` naming anywhere else is a plant.
        #
        # @param admin [String] a git dir, landed
        # @return [String, nil] its common dir, nil when its `commondir` does not hold up
        def self.common_of(admin)
          named = read_or_empty(File.join(admin, "commondir")).strip
          return admin if named.empty?

          common = File.realpath(named, admin)
          laid_out = File.basename(File.dirname(admin)) == "worktrees" && File.dirname(admin, 2) == common
          common if laid_out && !File.exist?(File.join(common, "commondir"))
        rescue SystemCallError
          nil
        end
      end

      BuildTool = Data.define(:writes, :seals, :shown, :ignored_configs, :mise_data)

      # What one build tool needs beyond the workspace, or nil where a write
      # cannot be bounded. GEM_HOME and CARGO_HOME are read from the host env,
      # names {Exec::ChildEnv} keeps; a GEM_HOME the worker env lends to one
      # call is not seen here, so that call's install is denied its writes and
      # fails closed. No BUNDLE_USER_ name reaches the child, so bundler's cache
      # is the one beneath ~/.bundle. `shown` are the hidden files the tool runs
      # as, `ignored_configs` the roots whose config it must not read, and `mise_data` where mise installs.
      class BuildTool
        # @param writes [Array<String>]
        # @param seals [Array<Seal>]
        # @param shown [Array<String>]
        # @param ignored_configs [Array<String>]
        # @param mise_data [String, nil]
        def initialize(writes:, seals:, shown: [], ignored_configs: [], mise_data: nil) = super

        # @param program [String]
        # @param project [String]
        # @param home [String]
        # @param env [#[]]
        # @return [BuildTool, nil]
        def self.of(program, project:, home:, env:)
          case program
          when "bundle" then bundle(project, home, env)
          when "cargo" then cargo(project, home, env)
          when "mise" then mise(project, home, env)
          else new(writes: [], seals: [])
          end
        end

        # With no GEM_HOME, a child's bundler installs to RubyGems' default dir,
        # which is this ruby's: a bundle on another ruby is not granted its own,
        # so its install fails rather than writing somewhere unbounded. A gem
        # home must look like one, with a specifications dir.
        def self.bundle(project, home, env)
          gem_home = named(env, "GEM_HOME") || Gem.default_dir
          writes = [gem_home, File.join(home, ".bundle", "cache")]
          return unless writes.all? { bounded?(_1, home) } && File.directory?(File.join(gem_home, "specifications")) &&
                        holds_nothing?(gem_home, project, home)

          seals = installs_in(Gem.bindir(gem_home), writes)
          seals && new(writes:, seals:)
        end

        # cargo's own bin is where its home is meant to hold a reader's grant.
        def self.cargo(project, home, env)
          cargo_home = named(env, "CARGO_HOME") || File.join(home, PrivateHome::CARGO)
          return unless Profile.target(project) && bounded?(cargo_home, home) &&
                        holds_nothing?(cargo_home, project, home, own: File.join(cargo_home, "bin"))

          new(writes: CARGO_WRITES.map { File.join(cargo_home, _1) }, seals: [])
        end

        # mise's data dir, which holds what it fetches and installs; `Profile#env` puts the rest of what it
        # writes in the call's own dir. It must be there already, as lain-fence grants only what exists.
        def self.mise(project, home, env)
          data = named(env, "MISE_DATA_DIR") ||
                 File.join(named(env, "XDG_DATA_HOME") || File.join(home, ".local/share"), "mise")
          return unless bounded?(data, home) && File.directory?(data) && holds_nothing?(data, project, home, own: data)

          new(writes: [data], seals: [], shown: Profile.mise_binaries(home), ignored_configs: [project],
              mise_data: data)
        end

        def self.named(env, key) = env[key].to_s.empty? ? nil : env[key]

        # TMPDIR's rule: never /, home or a dir above it, and only where it says
        # it is, so a link on the way grants nothing. An absent dir is read
        # through its longest existing prefix.
        def self.bounded?(path, home)
          landed = Landing.eventual(path, cwd: File::SEPARATOR).first
          landed == File.expand_path(path) && !Landing.under?(Profile.landing(home), landed)
        rescue Landing::Dangling, SystemCallError
          false
        end

        # A write over the project or a home dir the reader grants would let the call rewrite what it reads as trusted.
        def self.holds_nothing?(dir, project, home, own: nil)
          read = HOME_READ.map { File.join(home, _1) }.reject { own && Landing.under?(_1, own) }
          [project, *read].none? { Landing.under?(_1, dir) }
        end

        # @return [Array<Seal>, nil] nil when the dir would sit in a write and is absent
        def self.installs_in(bindir, writes)
          return [] unless writes.any? { Landing.under?(bindir, _1) }
          return unless File.directory?(bindir)

          [Seal.new(path: -Profile.landing(bindir), absent: false)]
        end
        private_class_method :bundle, :cargo, :mise, :named, :bounded?, :holds_nothing?, :installs_in
      end

      PrivateHome = Data.define(:path, :reads, :writes, :files)

      # A home dir the call sees as its own: a dir made for the call mounted
      # at `path`, the user's `reads` bound back read-only and `writes`
      # writable over it, and `files` lain writes. Nothing else of the user's
      # dir shows, so a secret put there later, under any name, stays out,
      # and every other write lands in the call's dir and goes with it.
      class PrivateHome
        CARGO = ".cargo"
        # git checkouts are public sources, like the registry, and a lock naming one may change between calls.
        CARGO_READS = %w[registry bin git].freeze
        # The last-use database starts empty in a private home, and a gc reading it would delete crates from a
        # registry the call cannot write.
        CARGO_FILES = { "config.toml" => %([cache]\nauto-clean-frequency = "never"\n) }.freeze
        HOMES = ".lain-homes"

        # @param path [String] absolute; the home dir the call sees
        # @param reads [Array<String>] names beneath it bound back read-only
        # @param writes [Array<String>] names beneath it bound back writable
        # @param files [Hash{String => String}] what lain writes at the top, by name
        def initialize(path:, reads:, writes: [], files: {})
          super(path: -path, reads: reads.map(&:-@).freeze, writes: writes.map(&:-@).freeze,
                files: files.to_h { |name, body| [-name, -body] }.freeze)
        end

        # @param path [String]
        # @param reads [Array<String>]
        # @param writes [Array<String>]
        # @return [PrivateHome] cargo's, with a config that never cleans
        def self.cargo(path, reads:, writes: []) = new(path:, reads:, writes:, files: CARGO_FILES)

        # Only a real directory is mounted over: bwrap cannot mount at a path that is not there, and would mount
        # through a link to wherever it lands.
        #
        # @param home [String]
        # @return [Array<PrivateHome>] cargo's, or none where home has no real ~/.cargo
        def self.of(home)
          path = File.join(Profile.landing(home), CARGO)
          File.lstat(path).directory? ? [cargo(path, reads: CARGO_READS)] : []
        rescue SystemCallError
          []
        end

        # @param paths [Array<String>] what a grant writes
        # @return [PrivateHome] with each of `paths` beneath it bound back writable
        def opening(paths)
          opened = paths.select { Landing.under?(_1, path) && _1 != path }
                        .map { Pathname(_1).relative_path_from(path).to_s }
          opened.empty? ? self : with(reads: reads - opened, writes: [*writes, *opened].uniq)
        end

        # @param call_dir [String] the call's own TMPDIR, removed after it
        # @return [String] where this home's writes land
        def source(call_dir) = File.join(call_dir, HOMES, File.basename(path))

        # @param call_dir [String]
        # @return [void]
        def make(call_dir)
          dir = FileUtils.mkdir_p(source(call_dir)).first
          files.each { |name, body| File.write(File.join(dir, name), body) }
        end
      end

      Seal = Data.define(:path, :absent, :hops)

      # A persistence path a workspace call must not change. An absent one is
      # not enforced; it is listed for a check after the call. A dangling link
      # cannot be mounted, so it is sealed where it lands, absent there.
      # `hops` names each link on the way, so a repointed one is noticed.
      class Seal
        # Where git reads further object stores from: a call that repoints one makes an unsandboxed fetch out
        # of the checkout read objects from wherever it names.
        ALTERNATES = %w[alternates http-alternates].freeze

        # @param path [String] where the seal lands
        # @param absent [Boolean]
        # @param hops [Array<String>] each link met on the way to `path`, at its real place
        def initialize(path:, absent:, hops: [])
          super(path:, absent:, hops: hops.map(&:-@).freeze)
        end

        # The hooks dir is asked first, before the absolute format, which would resolve a link on its way.
        GIT_ASKS = %w[rev-parse --git-path hooks --path-format=absolute --git-common-dir --absolute-git-dir].freeze
        HOOKS_SCOPES = %w[system global].freeze

        # @param root [String] absolute
        # @param git [Array<String>] {.git_dirs} of `root`
        # @param writable [Array<String>] what the call may write, where a link on a seal's way is refused
        # @param also [Array<String>] further absolute paths to seal, such as a config file git includes
        # @return [Array<Seal>] the hooks, the git configs, what redirects git, the lain dir and
        #   {Profile::PROJECT_SEALED}
        # @raise [Unsealable]
        def self.of(root, git = git_dirs(root), writable: [root], also: [])
          writes = writable.map { Profile.landing(_1) }
          landed = named(root, git, also).map { [_1, landings(_1)] }
          landed.each { |name, seals| seals.each { refuse_link(name, _1, writes, root) } }
          landed.reject { device?(_1.first, writable) }.flat_map(&:last).group_by(&:path).map do |path, seals|
            new(path:, absent: seals.first.absent, hops: seals.flat_map(&:hops).uniq)
          end
        end

        def self.named(root, git, also)
          [*in_git(root, *git), ProjectDir.new(root:).dir, *Profile::PROJECT_SEALED.map { File.join(root, _1) }, *also]
        end

        # The git paths a later run reads and a call could plant under, for an already resolved pair.
        # @param root [String] absolute
        # @param common [String] the common git dir
        # @param gitdir [String] this checkout's git dir; the same as `common` in a main checkout
        # @return [Array<String>] absolute paths, whether or not they exist
        def self.git_names(root, common, gitdir) = in_git(root, common, gitdir).compact

        def self.in_git(root, common = nil, gitdir = nil, hooks = nil)
          dot_git = File.join(root, ".git")
          return File.exist?(dot_git) || File.symlink?(dot_git) ? [dot_git] : [] unless common

          [File.join(common, "hooks"), File.join(common, "config"), File.join(gitdir, "config.worktree"), hooks,
           File.join(gitdir, "commondir"), *pointer(dot_git), File.join(common, "modules"),
           *worktrees(common, gitdir), *ALTERNATES.map { File.join(common, "objects", "info", _1) }]
        end

        # The main checkout seals every worktree's admin dir whole, as one mount however many there are; a
        # linked one writes its own, so there only the pointers back are sealed.
        def self.worktrees(common, gitdir)
          return [File.join(common, "worktrees")] if gitdir == common

          Dir.glob(%w[commondir gitdir].map { File.join(common, "worktrees", "*", _1) })
        end

        # A `.git` file redirects git, and a `.git` link is refused on the way to the seals under it.
        def self.pointer(dot_git) = File.file?(dot_git) || File.symlink?(dot_git) ? [dot_git] : []

        # The call could repoint a link inside the writes after the seal is mounted, so one anywhere on the way
        # is refused rather than sealed past.
        def self.refuse_link(path, seal, writes, root)
          link = seal.hops.find { |place| writes.any? { place != _1 && Landing.under?(place, _1) } }
          raise Unsealable.new(path:, link:, root:) if link
        end

        # A read-only bind leaves a device unopenable, and git opens /dev/null on every call; one landing
        # outside the writes cannot be swapped for a hooks dir, so it needs no seal. A link to one is still
        # sealed, since its hops are what notice a repoint.
        def self.device?(path, writable)
          return false unless File.lstat(path).chardev?

          landing = File.realpath(path)
          writable.none? { Landing.under?(landing, _1) }
        rescue SystemCallError
          false
        end

        # A `..` after a missing component is sealed at that component, yet the call could plant beneath what
        # the text spells today and remove the component again, so that is sealed too.
        def self.landings(path)
          seal = at(path)
          climbs = seal.absent && Landing::Walk.parts(path).include?("..")
          spelled = climbs ? [at(File.expand_path(path))].reject(&:absent) : []
          [seal, *spelled]
        end

        def self.at(path) = from(Landing.walk(path))

        # A loop is sealed at the link the kernel refused, and a missing component as {.missing} folds the rest.
        def self.from(walk)
          return new(path: walk.hops.last, absent: true, hops: walk.hops.take(Landing::HOPS)) if walk.looped?
          return new(path: walk.path, absent: false, hops: walk.hops) unless walk.absent?

          name, *rest = walk.tail
          new(path: -missing(File.join(walk.path, name), rest), absent: true, hops: walk.hops)
        end

        # A `..` after a missing component climbs from wherever the call makes it lead, so it is sealed itself.
        def self.missing(place, rest) = rest.include?("..") ? place : File.join(place, *rest)

        private_class_method :named, :in_git, :worktrees, :pointer, :refuse_link, :device?, :landings, :at, :from,
                             :missing

        # git answers core.hooksPath and a worktree's pointer itself, includes
        # and all, so this asks it once rather than parsing its config.
        #
        # @param root [String]
        # @param tmpdir [String] where the call writes its own dir
        # @return [Array<String>] common dir, git dir and hooks dir, the hooks dir as git spells it under `root`;
        #   none where git cannot answer
        def self.git_dirs(root, tmpdir: Dir.tmpdir)
          laid_out = Isolation::Clone::Guard.git_dirs(root)
          return laid_out if laid_out
          return [] if forged_layout?(root, tmpdir)

          out, status = Open3.capture2(GitEnv::SPAWN, "git", "-C", root, *GIT_ASKS,
                                       err: File::NULL)
          hooks, *dirs = out.lines(chomp: true)
          status.success? && dirs.size == 2 && one_repository?(*dirs) ? [*dirs, spelled_under(root, hooks)] : []
        rescue SystemCallError
          []
        end

        # Not expanded: a `..` after a link climbs from where the link lands, which only {.at} can see.
        def self.spelled_under(root, path) = path.start_with?(File::SEPARATOR) ? path : File.join(root, path)
        private_class_method :spelled_under

        # A call can write a `.git` file in a plain project, so git is asked only through a pointer its git dir owns.
        def self.forged_layout?(root, tmpdir)
          dot_git = File.join(root, ".git")
          File.file?(dot_git) && !GitPointer.linked_admin(root, tmpdir:)
        end
        private_class_method :forged_layout?

        # git follows a `commondir` in any git dir, a parent's included, so its answer stands only where that file
        # is absent or the git dir is laid out as that common dir's worktree.
        def self.one_repository?(common, gitdir)
          GitPointer.common_of(Profile.landing(gitdir)) == Profile.landing(common)
        end
        private_class_method :one_repository?

        # A repository's own config may be one the call wrote, so a hooks dir outside the project earns read and
        # exec only as git's default, as lain's record of a clone, or from a config file outside the call's reach.
        # Its seal does not depend on this: git still runs what that config names once the call has ended.
        #
        # @param root [String]
        # @param common [String] the common git dir
        # @param landed [String] where the hooks dir lands
        # @return [Boolean]
        def self.hooks_vouched?(root, common, landed)
          landed == Profile.landing(File.join(common, "hooks")) || Isolation::Clone::Guard.cut?(root) ||
            HOOKS_SCOPES.include?(hooks_scope(root))
        end

        def self.hooks_scope(root)
          out, status = Open3.capture2(GitEnv::SPAWN, "git", "-C", root, "config", "--show-scope",
                                       "--get", "core.hooksPath", err: File::NULL)
          out.split("\t").first if status.success?
        rescue SystemCallError
          nil
        end
        private_class_method :hooks_scope
      end
    end
  end
end
