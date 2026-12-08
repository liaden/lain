# frozen_string_literal: true

require "digest"
require "fileutils"
require "open3"
require "tmpdir"
require "pathname"

module Lain
  module Isolation
    # A bwrap box for agent code lain runs on the host with nobody watching: the verifier's command, the grader's
    # tests, a worker's checks. The home is hidden under a tmpfs and so is each other mount of its files, the network
    # is unshared, and the env starts empty and gets back only the toolchain names. The toolchains, the checkout, its
    # git dir and the caller's writable dirs are bound back at their real paths, and every other linked worktree of
    # the checkout's repo that lies inside it is bound read-only. Nested user namespaces stay open,
    # because lain's own suite starts bwrap inside the box.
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

      UNEMPTIED = "files of your home are mounted at %<path>s, which the box for the checkout %<cwd>s cannot " \
                  "empty: %<reason>s. Unmount it"
      UNCOMPARED = "no box can be made for the checkout %<cwd>s, since it cannot be compared with the home %<home>s"

      PROBED = Concurrent::Map.new

      # What a bounded capture answers where {Process::Status} is not to be had.
      Ran = Data.define(:ok) do
        # @return [Boolean]
        def success? = ok
      end

      # bwrap and `true` need no secret, so the probe child loses every secret-shaped name. A child that outlives the
      # bound is killed and read as a failed run, so {.detect} falls back to the env scrub instead of hanging a launch.
      #
      # @param argv [Array<String>]
      # @param bound [Numeric] seconds
      # @return [Array(String, Ran)]
      def self.captured(argv, bound: Confine::Probe::BOUND)
        out, ok = Confine::Probe.capture(argv, bound:)
        [out, Ran.new(ok:)]
      end

      CAPTURE = ->(*argv) { captured(argv) }

      # @param env [#fetch, #to_h] the process env, where bwrap is looked for and the toolchain names are read
      # @param runner [#call] takes an argv, returns [output, Process::Status]
      # @return [HostBox, EnvOnly] probes once per bwrap and runner: one start costs about 14 ms
      # @raise [Error] when bwrap works and where each directory is mounted cannot be read
      def self.detect(env: ENV, runner: CAPTURE)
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
      # @param mounts [Sandbox::Mountinfo, Sandbox::Mountinfo::Identity] read once, so a later mount is not known
      def initialize(bwrap:, env:, overlay:, mounts: Sandbox::Mountinfo.read)
        @bwrap = bwrap
        @env = env.to_h.freeze
        @home = @env.fetch("HOME") { Dir.home }
        @toolchains = Toolchains.new(home: @home, env: @env, overlay:)
        @mounts = mounts
        freeze
      end

      # @param argv [Array<String>] the command
      # @param cwd [String] the checkout, absolute; bound read-write and run in
      # @param env [Hash] already scrubbed by {Exec.child_env}; {PASS_ENV} names are kept by name
      # @param writable [Array<String>] extra rw binds (a tmp dir, a result dir)
      # @param git [GitDir] what to seal and bind, the one {#audited} yielded when an audit runs around this box
      # @return [Wrapped]
      # @raise [Error] when another mount of the home's files cannot be emptied, or the cwd cannot be compared
      # @raise [Sandbox::Pinning::Refused] when a command could have moved what a mount is beneath, and has,
      #   or a mount cannot be read
      # @raise [ArgumentError] when a writable bind would cover the checkout's git locks, or lie at or under a
      #   sealed entry, since it is bound after them and would reopen what they close
      def wrap(argv, cwd:, env:, writable: [], git: GitDir.new(root: cwd))
        parts = [@toolchains, Runtime.new(@env), Sandbox::Home.new(root: cwd), git,
                 Writable.new(writable), Inside.new(cwd:, env: inside(env, cwd))]
        Wrapped.new(argv: checked(Sandbox::Argv.for(parts, CALL, term: argv, home: @home, masks: masks(cwd),
                                                                 nested_userns: true, bwrap: @bwrap),
                                  writable, git.sealed_paths), env:)
      end

      # @param cwd [String] the checkout the box will run in
      # @param git [GitDir] what is sealed, read now
      # @return [Audit] taken now; call {Audit#verify!} once the boxed command has exited
      def audit(cwd, git: GitDir.new(root: cwd))
        Audit.launch(cwd, quarantine: File.join(Paths.new(env: @env).state_home, "quarantine"), git:)
      end

      # Audits around the block, including when it raises, so a crashed run is still checked. The block gets the
      # {GitDir} the audit sealed, for {#wrap}: the two are read once, so a host `git worktree prune` between them
      # cannot leave an entry sealed in one and open in the other.
      # @param cwd [String] the checkout the block runs the box in
      # @yieldparam git [GitDir]
      # @return [Object] what the block returned
      def audited(cwd)
        git = GitDir.new(root: cwd)
        audit = audit(cwd, git:)
        yield git
      ensure
        audit&.verify!
      end

      # @return [Boolean] always true
      def confined? = true

      private

      def checked(argv, writable, sealed)
        refuse_wide(Sandbox::Pinning.of(argv), writable, sealed)
        Sandbox::Pinning.check(argv)
        argv
      end

      # A git dir kept in the checkout is bound over its own read-only bind on purpose, so only the caller's count.
      def refuse_wide(pinning, writable, sealed)
        covering = pinning.breaches.filter_map(&:buried_by)
        wide = writable.find { |path| [path, Confine::Profile.landing(path)].intersect?(covering) }
        raise ArgumentError, "the writable #{wide.inspect} would cover the checkout's git locks" if wide

        inside = writable.find { |path| sealed.any? { Landing.under?(Confine::Profile.landing(path), _1) } }
        raise ArgumentError, "the writable #{inside.inspect} lies in a sealed entry of the checkout's git dir" if inside
      end

      # {Sandbox::Unit}'s own text offers the human a --boundary, which nothing here takes.
      def masks(cwd)
        Sandbox::Unit::Bindable.new(cwd, @home, mounts: @mounts).masks
      rescue Sandbox::Unit::Bindable::Unemptied => e
        raise Error, format(UNEMPTIED, path: e.path, cwd: Utf8.escaped(cwd), reason: e.reason)
      rescue Sandbox::Unit::Bindable::Uncompared
        raise Error, format(UNCOMPARED, cwd: cwd.inspect, home: @home.inspect)
      end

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

        # @param home [String]
        # @param env [Hash]
        # @param overlay [Boolean] lay a throwaway overlay over the cargo caches, so a crate cargo unpacks is
        #   written there rather than refused
        # @raise [Sandbox::Toolchains::Refused] when the host env moves a toolchain home to a relative path
        def initialize(home:, env:, overlay:)
          @home = home
          host = Sandbox::Toolchains::Host.new(env, home).checked
          @mise = seat(named(host, File.dirname(host.installs)))
          @uv = seat(named(host, host.uv_tools))
          @rustup = seat(named(host, host.rustup))
          @cargo = seat(named(host, host.cargo))
          @overlay = overlay
          @default = read_default
          freeze
        end

        # rustup's settings.toml is never bound, because its override table names the human's projects; its
        # default comes in as RUSTUP_TOOLCHAIN instead. That name outranks a toolchain file, so it is left
        # out wherever the checkout or a dir above it has one.
        # @param cwd [String]
        # @return [Hash{String => String}]
        def default_for(cwd)
          @default && !::Lain::Sandbox::Toolchains::Rust.toolchain_file?(cwd) ? { "RUSTUP_TOOLCHAIN" => @default } : {}
        end

        # @return [Array<String>]
        def binds(_call) = [*ro(File.join(@mise, "installs")), *ro(@uv), *rustup, *cargo]

        private

        # {Sandbox::Toolchains::Host} lands its home, so a default under a linked home comes back under the link's name.
        def named(host, path) = Landing.under?(path, host.home) ? path.sub(host.home, @home) : path

        # bwrap makes no directory through a link. A linked home outside the emptied roots is still a link in the
        # box, so a toolchain under it is bound where it lands and the link leads there; inside one the link is gone.
        def seat(path)
          kept = !Landing.under?(path, @home) || Sandbox::Argv.roots(@home).any? { Landing.under?(@home, _1) }
          kept ? path : File.join(Confine::Profile.landing(@home), path.delete_prefix(@home))
        end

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
          settings = Sandbox::Toolchains::PinFile.new(File.join(@rustup, "settings.toml"))
          settings.there? ? settings.toml["default_toolchain"].then { _1 if _1.is_a?(String) } : nil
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

      # The git dir a checkout's commands read, and the other linked worktrees of its repo that lie inside the
      # checkout, which are read-only whole. A linked worktree's shared dir is read-only whole and its own
      # dir read-write, so `git add` and `git commit` fail there. The `.git` entry itself is made a mount point
      # (a gitfile read-only, a directory read-write) and so is the `.git` of every submodule the launch-time
      # index or `.gitmodules` names, so a boxed command can neither repoint them nor rename `.git` away and put
      # a repo of its own there. Inside, hooks, config, config.worktree, commondir and modules are read-only
      # where they exist at launch, since each can name a command (a hook, `core.fsmonitor`) the human's next
      # git run executes. A git dir that is its own common dir (a directory `.git`, or a gitfile with no commondir)
      # also holds `worktrees` read-only, since it is every sibling worktree's admin dir; the price is that a full
      # `git gc` inside logs "cannot lock ref worktrees/<wt>/HEAD" for the siblings and still exits 0. A
      # directory `.git` stays writable, because git swaps index and ref files in by rename and a read-only mount
      # refuses that.
      #
      # The boundary: nothing is created on the host to cover a missing entry, because a file the box did not
      # make is one lain's own clone guard reads as tampering. So a commondir, config.worktree or modules the
      # box creates, and an entry it rewrites that git never rewrites, are writable, and a gitlink or nested
      # repo the box adds (`git update-index --cacheinfo 160000` over a repo with its own config) is too.
      # {Audit} refuses on each at box exit, except `worktrees` where it is held read-only and so changed only by
      # the host: config, config.worktree, commondir, hooks, modules, gitdir, info,
      # worktrees, rebase-merge, sequencer and objects/info/alternates, by content digest, plus the objects dir
      # and HEAD being replaced. packed-refs and refs are left out, since they name objects and no command.
      class GitDir
        include Sandbox::Part
        include Binds

        LOCKED = %w[config config.worktree commondir hooks modules].freeze
        SUBMODULE_PATH = /^\s*path\s*=\s*(\S.*?)\s*$/
        GITLINK = /\A160000 \h+ \d\t(.+)\z/
        UNBOUND = "the linked worktree %<tree>s lies inside the checkout %<root>s and cannot be bound read-only: " \
                  "it is gone, so run `git worktree unlock` on it if it is locked, then `git worktree prune`"
        LS_FILES = ["git", "-c", "core.fsmonitor=false", "ls-files", "-z"].freeze

        # @param root [String] the checkout
        # @raise [Error] when a linked worktree of the repo lies inside the root and its tree cannot be bound
        def initialize(root:)
          @root = root
          @marker = File.join(root, ".git")
          @git = File.directory?(@marker) ? @marker : GitPointer.target(@marker)
          @sealed = @git ? sealed_in(@git) : []
          @siblings = @git ? siblings_in(common_of(@git)) : []
          freeze
        end

        # @return [Array<String>] the gitlink paths in the index, relative to the root
        def gitlinks = listing("-s").filter_map { _1[GITLINK, 1] }

        # Git does not descend into a nested repo, so each one is a single directory entry, and an ignored tree
        # is not walked at all.
        # @return [Array<String>] every tracked path and every untracked, unignored one, relative to the root
        def files = listing("-c", "-o", "--exclude-standard")

        # @return [Array<String>] the names inside the git dir {Audit} watches that only the host can change
        attr_reader :sealed

        # @return [Array<String>] {#sealed} as absolute paths
        def sealed_paths = @sealed.map { File.join(@git, _1) }

        # @return [Array<String>] the working trees of the repo's other linked worktrees that lie inside the root,
        #   bound read-only whole: writable there, the box could repoint a tree's `.git` at a git dir it made, or
        #   delete the tree
        attr_reader :siblings

        # @return [Array<String>]
        def binds(_call)
          return ["--bind", @marker, @marker, *locked(@marker), *submodules, *closed] if File.directory?(@marker)

          own = GitPointer.target(@marker)
          own ? ro(@marker) + linked(own) + submodules + closed : []
        end

        private

        def linked(own) = [*ro(common_of(own)), "--bind", own, own, *locked(own)]

        def common_of(dir)
          pointer = File.join(dir, "commondir")
          File.file?(pointer) ? File.expand_path(File.read(pointer).strip, dir) : dir
        end

        # Bound without a check that it exists: a tree gone since launch makes bwrap refuse, not the box run open.
        def closed = @siblings.flat_map { ["--ro-bind", _1, _1] }

        # Found from the common dir's own list, which names each tree wherever it lies.
        def siblings_in(common)
          admin = File.join(common, "worktrees")
          return [] unless File.directory?(admin)

          Dir.children(admin).sort.filter_map { |name| tree_inside(File.join(admin, name, "gitdir")) }
        end

        def tree_inside(gitdir_file)
          return unless File.file?(gitdir_file)

          tree = File.dirname(File.expand_path(File.read(gitdir_file).strip, File.dirname(gitdir_file)))
          return unless inside_root?(tree)
          raise Error, format(UNBOUND, tree:, root: @root) unless File.directory?(tree)

          tree
        end

        # By device and inode up the tree's ancestors, since a bind mount of the checkout has another path and
        # the same identity, and a tree gone since listing has no real path to compare.
        def inside_root?(tree)
          root = identity(@root)
          Pathname(tree).parent.ascend.any? { |dir| File.exist?(dir) && identity(dir) == root }
        end

        def identity(path) = File.stat(path).then { [_1.dev, _1.ino] }

        def submodules = (listed + gitlinks).uniq.flat_map { ro(File.join(@root, _1, ".git")) }

        def listed
          list = File.join(@root, ".gitmodules")
          File.file?(list) ? File.read(list).scan(SUBMODULE_PATH).flatten : []
        end

        def listing(*flags)
          refusal = Clone::Guard.refusal(@root)
          raise Error, "git ls-files refused in #{@root}: #{refusal}" unless refusal.empty?

          out, status = Open3.capture2(GitEnv::SPAWN, *LS_FILES, *flags, chdir: @root, err: File::NULL)
          raise Error, "git ls-files failed in #{@root} (exit #{status.exitstatus})" unless status.success?

          out.split("\0")
        end

        # Only `worktrees`, and only a real directory: a read-only bind follows a link to its target and leaves
        # the link itself replaceable, and the other locked names are digested by content because a hardlink
        # to one is writable through its other name. A git dir that is its own common dir holds every sibling's
        # admin dir, which a command boxed here has no business writing.
        def sealed_in(dir)
          path = File.join(dir, "worktrees")
          File.directory?(path) && !File.symlink?(path) ? %w[worktrees] : []
        end

        # The sealed names are bound without a check that they exist now: one a host prune has since removed makes
        # bwrap refuse, where the audit still holds it sealed.
        def locked(dir)
          held = @sealed.map { File.join(dir, _1) }
          LOCKED.flat_map { ro(File.join(dir, _1)) } + held.flat_map { ["--ro-bind", _1, _1] }
        end
      end

      # The check at box exit for what the binds cannot stop: the index must stay writable, so a box can still
      # add a gitlink, and it can create or rewrite any `.git` entry git itself never rewrites. Each of those
      # makes the human's next git run read a config or a command the box chose. So the audit compares a digest
      # of those entries against launch without running git until the changed ones are out of the repo, moves
      # them and any added nested `.git` into a quarantine dir, and then refuses, naming both. A gitlink the box
      # staged stays in the index, since undoing a staged change is not the audit's call, and only its `.git`
      # is moved. An ignore file the box changed is refused and left, because it is how a nested repo hides.
      class Audit
        Structure = Data.define(:git, :digests, :pinned)
        Listing = Data.define(:gitlinks, :nested, :ignores)

        # packed-refs and refs stay out: they name objects, never a command git runs. rebase-merge and sequencer
        # hold a todo list whose `exec` line git runs on the human's next `rebase --continue`.
        WATCHED = (GitDir::LOCKED + %w[gitdir info worktrees rebase-merge sequencer]).freeze
        WALKED = %w[info worktrees rebase-merge sequencer].freeze
        ALTERNATES = File.join("objects", "info", "alternates")

        # Stands in for a box that was never started, whose verify! has nothing to compare.
        module Null
          # @return [nil]
          def self.verify! = nil
        end

        # @param root [String] the checkout
        # @param quarantine [String] where moved entries go, one dir per refusal
        # @param git [GitDir] what the box holds read-only, read once for the binds too
        # @return [Audit]
        def self.launch(root, quarantine:, git: GitDir.new(root:))
          observer = Observer.new(root, git:)
          structure = observer.structure
          new(root, observer:, launched: [structure, observer.listing(structure)], quarantine:)
        end

        # @param root [String]
        # @param observer [Observer]
        # @param launched [Array(Structure, Listing)]
        # @param quarantine [String]
        def initialize(root, observer:, launched:, quarantine:)
          @root = root
          @observer = observer
          @launched, @listed = launched
          @quarantine = Quarantine.new(quarantine)
        end

        # @return [nil]
        # @raise [Error] naming what the box added, rewrote or moved, and where the entries were put
        def verify!
          now = @observer.structure
          lost = moved(now)
          problems = changed(now) + lost
          problems += listed_changes(now) if lost.empty?
          return if problems.empty?

          raise Error, "the boxed command changed git state in #{@root}: #{problems.join("; ")}#{@quarantine.summary}"
        end

        private

        def changed(now)
          return appeared if @launched.git.nil? && now.git

          fresh, rewritten, removed = differences(now.digests)
          quarantine_entries(now.git, top(fresh) + rewritten)
          [[fresh, "created"], [rewritten, "rewritten"], [removed, "removed"]]
            .flat_map { |names, verb| names.map { ".git/#{_1} was #{verb}" } }
        end

        def differences(after)
          before = @launched.digests
          both = after.keys & before.keys
          [after.keys - before.keys, both.reject { |name| after[name] == before[name] }, before.keys - after.keys]
        end

        def appeared
          @quarantine.take(File.join(@root, ".git"), ".git")
          [".git appeared"]
        end

        def top(names) = names.reject { |name| names.any? { |other| name.start_with?("#{other}/") } }

        def quarantine_entries(git, names) = names.each { @quarantine.take(File.join(git, _1), File.join(".git", _1)) }

        def moved(now)
          @launched.pinned.reject { |name, id| now.pinned[name] == id }.keys.map { ".git/#{_1} was moved" }
        end

        def listed_changes(now)
          return [] unless now.git && @launched.git

          after = @observer.listing(now)
          nested = after.nested - @listed.nested
          gitlinks = after.gitlinks - @listed.gitlinks
          (nested + gitlinks).each { @quarantine.take(File.join(@root, _1, ".git"), File.join(_1, ".git")) }
          nested.map { "nested repo #{_1} was added" } +
            gitlinks.map { "gitlink #{_1} was added to the index and is left in the index" } +
            ignores_changed(after)
        rescue Error => e
          ["could not list the repo (#{e.message}), so nested repos and gitlinks were not checked"]
        end

        def ignores_changed(after)
          before = @listed.ignores
          (after.ignores.keys | before.keys).reject { after.ignores[_1] == before[_1] }
                                            .map { "ignore file #{_1} was changed and is left as it is" }
        end

        # Moves what the box added out of the repo, so the next git run there reads none of it.
        class Quarantine
          # @param root [String]
          def initialize(root)
            @root = root
            @moved = []
            @stuck = []
          end

          # @param path [String] an entry the box added
          # @param label [String] its name in the message, with no separator a path would take for a dir
          def take(path, label)
            return unless File.symlink?(path) || File.exist?(path)

            @dir ||= FileUtils.mkdir_p(@root) && Dir.mktmpdir("quarantine-", @root)
            FileUtils.mv(path, File.join(@dir, label.delete_prefix(".").tr("/", "_")))
            @moved << path
          rescue SystemCallError => e
            @stuck << "#{path} (#{Error.reason_of(e)})"
          end

          # @return [String] empty when nothing was moved or stuck
          def summary
            moved = @moved.empty? ? "" : "; quarantined into #{@dir}: #{@moved.join(", ")}"
            moved + (@stuck.empty? ? "" : "; could not be moved: #{@stuck.join(", ")}")
          end
        end

        # Only the listing runs git, which is why verify! asks for it after the quarantine and not before.
        class Observer
          IGNORE_FILE = ".gitignore"

          # @param root [String]
          # @param git [GitDir] its sealed entries are what the box holds read-only: only the host can change them
          #   (another worktree's index is rewritten by any git run there), so blaming the box for one would
          #   quarantine a live file it never touched
          def initialize(root, git:)
            @root = root
            @marker = File.join(root, ".git")
            @git = git
            @sealed = git.sealed
          end

          # @return [Structure]
          def structure
            git = File.directory?(@marker) ? @marker : GitPointer.target(@marker)
            Structure.new(git:, digests: git ? digest_all(git) : {}, pinned: git ? pinned(git) : {})
          end

          # @param seen [Structure]
          # @return [Listing] empty where there is no repo to ask
          def listing(seen)
            return Listing.new(gitlinks: [], nested: [], ignores: {}) unless seen.git

            files = @git.files
            ignores = files.select { |path| File.basename(path) == IGNORE_FILE }
            Listing.new(gitlinks: @git.gitlinks, nested: files.select { |path| path.end_with?("/") },
                        ignores: ignores.to_h { |path| [path, digest(File.join(@root, path))] })
          end

          private

          def digest_all(git)
            (WATCHED + [ALTERNATES]).each_with_object({}) { |name, found| walk(git, name, found) }
          end

          def walk(git, name, found)
            path = File.join(git, name)
            return if @sealed.include?(name.split("/").first)
            return unless File.symlink?(path) || File.exist?(path)

            found[name] = digest(path)
            return unless WALKED.include?(name.split("/").first) && File.directory?(path) && !File.symlink?(path)

            Dir.children(path).each { walk(git, File.join(name, _1), found) }
          end

          def digest(path)
            return "link:#{File.readlink(path)}" if File.symlink?(path)
            return "dir" if File.directory?(path)

            File.file?(path) ? Digest::SHA256.file(path).hexdigest : "other"
          rescue SystemCallError
            "unreadable"
          end

          # HEAD is rewritten by every checkout, so only its presence is pinned; objects is never renamed.
          def pinned(git)
            objects = File.join(git, "objects")
            { "HEAD" => File.file?(File.join(git, "HEAD")),
              "objects" => (File.stat(objects).ino if File.directory?(objects)) }
          end
        end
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

        # @return [Audit::Null] nothing is bound, so there is nothing to audit
        def self.audit(_cwd) = Audit::Null

        # @return [Object] what the block returned
        def self.audited(_cwd)
          yield
        end

        # @return [Boolean] always false
        def self.confined? = false

        # @return [Telemetry::CapabilityDegraded] what to journal once, naming what is not blocked
        def self.notice = NOTICE
      end
    end
  end
end
