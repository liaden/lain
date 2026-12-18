# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"

module Lain
  module Confine
    # Chooses the `Confine::Profile` a call runs under. The ruling decides, never the
    # resolution: an approval by {Approval::ComposedTerm} rested on the call
    # only reading, so it runs under the reader profile. One that builds writes
    # its target dir, so with the workspace switch on it runs under the workspace
    # profile, and with the switch off it stays on the reader. With the workspace
    # switch on, an automatic allow by the judge, a rule or bypass runs under the
    # workspace profile, since no person saw the command. A plain allow of a
    # call that reads secrets, a surface's or an automatic rung's, runs
    # contained, under the workspace profile with the switch on and the
    # reader's with it off, and in a private network either way; a human's
    # may run the call's own project scripts, and a human's y on the unmask grant row
    # lifts the project's own masks. Any other
    # allow is traced and not confined: a human's that chose network, and a
    # surface's of a call that read no secret, whose machine answers stand
    # beside a person's in the same queue.
    #
    # Freshness gates only the reader's exec, and never a project script a
    # human's plain approval vouches for: a workspace program whose ctime
    # moved mid-run still runs, and the tripwire records it.
    #
    # What this kernel lacks narrows the profile: no trace leaves a reader
    # confined and untraced, and every other call unwatched.
    class Profiles
      # A listed link lands on a program or directory the call runs on, so its
      # mask would leave an empty view or an exec that fails for no visible reason.
      class Overmasked < Error
        attr_reader :path, :names, :profile

        # @param path [String] the program or directory the mask would hide
        # @param names [Array<String>] the listed names that landed on it
        # @param profile [Symbol] the profile the call would have run under
        def initialize(path:, names:, profile: :reader)
          @path = path
          @names = names
          @profile = profile
          super("#{names.join(", ")} lands on #{path}, which the call needs")
        end
      end

      # The TMPDIR a workspace call gets its own dir beneath cannot hold one, most often because it has gone.
      class NoTmpdir < Error
        attr_reader :path, :profile

        # @param path [String] the TMPDIR
        # @param profile [Symbol] the profile the call would have run under
        def initialize(path:, profile: :workspace)
          @path = path
          @profile = profile
          super("cannot make the call's own dir beneath #{path}")
        end
      end

      # A contained call needs a private network, and this box cannot make one.
      class Uncontainable < Error
        attr_reader :profile

        # @param profile [Symbol] the profile the call would have run under
        def initialize(profile:)
          @profile = profile
          super("cannot give a contained #{profile} call a private network")
        end
      end

      # The rungs whose automatic allow earns the workspace profile, named so a new rung earns nothing by default.
      WORKSPACE_RUNGS = [Approval::Judged::NAME, Approval::Escalation::Rules::NAME,
                         Approval::Escalation::Bypass::NAME].freeze

      CALL_DIR = "lain-call-"

      # What a caller with no policy hands over: every path is ordinary.
      module Unclassified
        # @param _path [String]
        # @return [Sensitivity::Verdict]
        def self.classify(_path) = Sensitivity::ORDINARY.verdict

        # @return [MaskList::Related] none: with no policy, no directory outside the project is read
        def self.related = MaskList::Related::NONE

        UNLISTED = "no listing masks it"

        # @param paths [Array<String>] absolute
        # @return [MaskList::Related] each refused, since no listing masks what it holds
        def self.lent(paths) = MaskList::Related.new(roots: [], masks: [], refused: paths.to_h { [_1, UNLISTED] })

        # @return [Sensitivity::Bounds::Lending] the rule, journaling nowhere, since no session stands behind it
        def self.lending = Sensitivity::Bounds::Lending.new
      end

      # The freshness a caller that read no lineage hands over: every file counts
      # as fresh, so no linter is granted by name.
      module Unread
        # @param _path [String]
        # @return [true]
        def self.fresh?(_path) = true

        # @param _path [String]
        # @return [false]
        def self.vetted?(_path) = false
      end

      # The unmask grant lifts only the masks the project's own listing put on files under it: a mask landing
      # outside the project, and one a scan put on a file an unmasked run wrote, stay.
      #
      # @param masks [Array<Sensitivity::Policy::Mask>] as {MaskList#masks} answers them
      # @param root [String] absolute; the project
      # @return [Array<String>] the resolved paths the unmask grant lets the call read
      def self.lifted(masks, root)
        project = Landing.real(root)
        masks.reject { _1.reason == Sensitivity::Taint::REASON }.map(&:path)
             .select { _1 != project && Landing.under?(_1, project) }
      end

      # @param masks [Array<Sensitivity::Policy::Mask>] as {MaskList#masks} answers them
      # @param root [String] absolute; the call's own root
      # @return [Array<String>] what {.lifted} lifts, named from the root and sorted, as a row and a note list them
      def self.readable(masks, root)
        project = "#{Landing.real(root).chomp(File::SEPARATOR)}#{File::SEPARATOR}"
        lifted(masks, root).map { _1.delete_prefix(project) }.sort
      end

      # @param masks [#masks] the session's {MaskList}, asked on every call so a
      #   mask whose file has gone never reaches bwrap, which fails on one
      # @param probe [#supports?] which sandbox layers this kernel offers
      # @param home [String] absolute; where the toolchain grants are looked for
      # @param root [String] absolute; the session's project, for a request that names no root of its own
      # @param workspace [Boolean] whether an automatic allow runs under the workspace profile
      # @param tmpdir [String] absolute; where each workspace call gets a dir of its own to write
      # @param fresh [#fresh?] the lineage's freshness, which a linter's file must pass
      # @param env [#[]] the host env a linter is found on and the rustup toolchain is read from
      # @param classifier [#classify, #related, #lent, #lending] the session's policy on a path, asked before a git
      #   config file outside the project is granted, the related directories a reader may read, each with its
      #   masks, the listing of a file or directory a request's bounds lend, and the rule that refuses a lend; by
      #   default every path is ordinary, none is related and no lend is listed
      def initialize(masks:, probe:, home:, root:, workspace: false, tmpdir: Dir.tmpdir, fresh: Unread, env: ENV,
                     classifier: Unclassified)
        @masks = masks
        @probe = probe
        @home = home
        @root = root
        @workspace = workspace
        @tmpdir = tmpdir
        @fresh = fresh
        @env = env
        @classifier = classifier
        @sealed = Sealed.new(home:, tmpdir:)
      end

      # @param request [Request]
      # @return [Profile]
      # @raise [Overmasked] when a mask would empty a directory the reader or workspace profile grants
      # @raise [Profile::Unsealable] when a workspace seal is reached through a link inside the writes
      # @raise [NoTmpdir] when the TMPDIR cannot hold the workspace call's own dir
      # @raise [Profile::HomeTmpdir] when the TMPDIR a workspace call would write is home or holds it
      # @raise [Uncontainable] when a contained call needs a private network this box cannot make
      def for(request)
        chosen(request, making: true)&.then { toolchained(_1, request) } || (traceable? ? Profile::TRACED : Profile::NONE)
      end

      # @param ruling [Approval::Escalation::Ruling]
      # @return [Boolean] whether {#for} would choose a confined profile for it, so a caller asks {#unrunnable} only
      #   of a request worth resolving
      def confines?(ruling) = (ruling.allow? && ruling.contained?) || workspace?(ruling) || composed?(ruling)

      # The same choice {#for} makes, without building the sandbox: no call dir is made, nor a build's target dir.
      #
      # @param request [Request] the request the run will carry, its grants included
      # @param executables [Enumerable<Shell::Executable>] every program the call is read to exec; the request's own
      #   by default
      # @return [Array<String>] the resolved programs that profile would not run; none for a ruling it does not confine
      # @raise [Overmasked, Uncontainable, Profile::Unsealable, Profile::HomeTmpdir, Profile::HoldsState,
      #   Profile::Tampered] as {#for} does
      def unrunnable(request, executables = request.executables)
        profile = chosen(request, making: false)
        return [] unless profile

        executables.flat_map(&:programs).filter_map(&:realpath).uniq.reject { profile.runs?(_1) }
      end

      private

      def chosen(request, making:)
        ruling = request.ruling
        return contained(request, making:) if ruling.allow? && ruling.contained?
        return workspace(request, making:) if workspace?(ruling)

        reader(request) if composed?(ruling)
      end

      def composed?(ruling) = ruling.allow? && ruling.rule == Approval::ComposedTerm.rule_name

      def workspace?(ruling)
        @workspace && ruling.allow? && !ruling.human? && WORKSPACE_RUNGS.include?(ruling.rung) &&
          (ruling.builds? || !composed?(ruling))
      end

      # Refused before a workspace call's dir is made.
      def contained(request, making:)
        raise Uncontainable.new(profile: @workspace ? :workspace : :reader) unless @probe.supports?(:private_net)

        profile = @workspace ? workspace(request, making:) : reader(request).with(private_net: true)
        request.ruling.unmasked? ? profile.with(unmasked: true) : profile
      end

      def traceable? = @probe.supports?(:trace)

      # A box shows rustup no settings file, so the default it holds is named in the env instead; a toolchain file
      # at or above the call's cwd outranks that name, as it does in the box's own launch.
      def toolchained(profile, request)
        name = @env["RUSTUP_TOOLCHAIN"]
        rust = ::Lain::Sandbox::Toolchains::Rust
        name && !rust.toolchain_file?(request.cwd || root_of(request)) ? profile.with(toolchain: -name) : profile
      end

      def reader(request)
        root = root_of(request)
        masks = mask_paths(root, request)
        related = related_for(request)
        profile = Profile.reader(root:, home: @home, masks: [*masks, *related.masks.map(&:path)].uniq,
                                 related: [*related.roots, *related.reads], unread: related.refused,
                                 exec_files: [*exec_files(programs(request, masks, fresh_gates: true)),
                                              *linters(root, [*masks, *related.masks.map(&:path)])].uniq,
                                 trace: traceable?)
        granted(profile.with(read_dirs: [*profile.read_dirs, *git_configs(root)]))
      end

      # The call's dirs are made last, so a call refused on the way leaves none
      # behind, and never beneath the private /tmp, which is the call's own already.
      def workspace(request, making:)
        root = root_of(request)
        programmed = programmed(networked(@sealed.for(root, trace: traceable?)), request, root)
        related = related_for(request)
        lent = granted(lent(programmed, related))
        built_by_cargo(lent.read_dirs.first) if making
        profile = granted(lent.running(related.execs | ExecRules.project(root)))
        return profile if !making || Profile::SYSTEM_WRITE.include?(@tmpdir)

        housed(profile.for_call(call_dir, granted: @tmpdir))
      end

      # lain-fence grants only a dir that exists when it starts, so a first `cargo test` could not run what it
      # builds. cargo would make this same dir anyway; no other build output is made, since an empty
      # node_modules or .venv changes how npm and venv tools behave. A link there is left alone, and runs nothing.
      def built_by_cargo(project)
        target = File.join(project, "target")
        return if !File.file?(File.join(project, "Cargo.toml")) || File.symlink?(target) || File.exist?(target)

        Dir.mkdir(target)
      rescue SystemCallError
        nil
      end

      def programmed(networked, request, root)
        masks = mask_paths(root, request)
        programs = programs(request, masks, fresh_gates: false)
        linted = linters(root, [*masks, *@classifier.related.masks.map(&:path)])
        networked.with(masks:, exec_files: [*exec_files(programs), *linted].uniq,
                       exec_dirs: [*networked.exec_dirs, *install_bins(programs)].uniq,
                       read_dirs: [*networked.read_dirs, *git_configs(root)].uniq)
      end

      def lent(profile, related)
        reads = [*related.roots, *related.reads].map { Landing.real(_1) }
        profile.with(masks: [*profile.masks, *related.masks.map(&:path)].uniq,
                     read_dirs: [*profile.read_dirs, *reads].uniq, unread: related.refused)
      end

      # A lend is listed apart from the session's related directories, so only the call of the agent whose bounds
      # lend it binds it. One the classifier's {Sensitivity::Bounds::Lending} refuses is refused before any listing.
      def related_for(request)
        related = @classifier.related
        paths = lent_paths(request, related)
        return related if paths.empty?

        refusals = @classifier.lending.refused(paths, home: @home, roots: [root_of(request), @root],
                                                      classifier: @classifier)
        listed = refusals.size == paths.size ? MaskList::Related::NONE : @classifier.lent(paths - refusals.keys)
        related.with(roots: [*related.roots, *listed.roots], masks: [*related.masks, *listed.masks],
                     refused: related.refused.merge(listed.refused, refusals))
      end

      # A read root that does not exist holds nothing to bind, and is left out rather than named on every call.
      def lent_paths(request, related)
        bounds = request.bounds
        covered = [root_of(request), @root, *related.roots, *related.reads].map { Landing.real(_1) }
        bounds.readable.select { bounds.reads.held?(_1) && File.exist?(_1) }.map { Landing.real(_1) }.uniq
              .reject { |path| covered.any? { Landing.under?(path, _1) } }
      end

      # A workspace call gets a loopback of its own, where the box can make one. bwrap wraps each
      # stage, so the loopback is per stage: stages of one pipeline cannot
      # reach each other over it.
      def networked(profile)
        @probe.supports?(:private_net) ? profile.with(private_net: true) : profile
      end

      def housed(profile)
        profile.homes.each { _1.make(profile.call_tmpdir) }
        profile
      rescue SystemCallError
        FileUtils.rm_rf(profile.call_tmpdir)
        raise NoTmpdir.new(path: @tmpdir)
      end

      # A bin dir is granted whole, its subdirs with it, so never one that holds a dir.
      def install_bins(programs)
        programs.filter_map { Profile.install_bin(_1.realpath, home: @home) }.uniq.select { flat?(_1) }
      end

      # A dir that is not there holds nothing to run; one that cannot be listed may hold anything.
      def flat?(dir)
        Dir.children(dir).none? { File.directory?(File.join(dir, _1)) }
      rescue Errno::ENOENT
        true
      rescue SystemCallError
        false
      end

      def call_dir
        Dir.mktmpdir(CALL_DIR, @tmpdir)
      rescue SystemCallError
        raise NoTmpdir.new(path: @tmpdir)
      end

      def root_of(request) = request.root || @root

      # A project config file git reads is shown to the call, sealed in a workspace call, since git cannot run
      # without it; every other mask stands, but those the unmask grant lifts.
      def mask_paths(root, request)
        masks = @masks.masks
        lifted = request.ruling.unmasked? ? self.class.lifted(masks, root) : []
        masks.map(&:path) - lifted - project_configs(root)
      end

      def project_configs(root)
        project = Landing.real(root)
        @sealed.configs(root).origins.filter_map { landed_file(_1) }.select { Landing.under?(_1, project) }
      end

      # git exits 128 on a config file it cannot read, wherever the user keeps it, so each file it read config
      # from is granted on its own, at its landing. Never what the policy denies, and never a credential-shaped
      # file reached by an include chain that starts in the project, whose config a repository ships. The
      # project is read whole already.
      def git_configs(root)
        project = Landing.real(root)
        configs = @sealed.configs(root)
        origins = configs.origins.reject { configs.reached_from?(_1, project) && level(_1) == :gated }
        [*configs.globals, *origins].filter_map { landed_file(_1) }
                                    .reject { level(_1) == :denied || Landing.under?(_1, project) }.uniq
      end

      def level(path) = @classifier.classify(path).level

      def landed_file(path)
        landed = File.realpath(path)
        landed if File.file?(landed)
      rescue SystemCallError
        nil
      end

      def granted(profile)
        overmask = profile.overmask
        raise Overmasked.new(path: overmask, names: @masks.landed_on(overmask), profile: profile.name) if overmask

        profile
      end

      # A parsed guess under a mask is dropped where a resolved stage there
      # refuses the call, since the guess may name a program the shell never runs.
      # On the string arm the one executable is the unresolved command, so a
      # reader runs what the grants name: Bash's own parse, which agrees with the
      # stages ComposedTerm read because its reading admits only literal commands.
      # A term-arm call carries no grants. A project script a human vouched for
      # is dropped under a mask as a guess is.
      def programs(request, masks, fresh_gates:)
        unmasked = [*placed(request.grants, fresh_gates:), *vouched(request)].reject { masked?(_1.realpath, masks) }
        [*placed(request.executables, fresh_gates:), *unmasked]
      end

      # Granted by file rather than by stage, since a hook or a compound command runs one no stage names, and as
      # the file alone, never its dir, so nothing beside a linter in a mise install runs with it. Read off the
      # host's PATH; a call whose own PATH finds another copy runs that one ungranted. Freshness gates every
      # profile here. A link that lands on a file of another name is refused, but a copy or hard link of any
      # static program under a linter's name is granted: it is the user's own file, old and shadowing nothing,
      # and it could run by its own name as a stage anyway. Every mask the profile will carry drops one, the
      # related dirs' included, since a mask over a granted file refuses the whole call.
      #
      # @return [Array<String>] the resolved linters the call may exec
      def linters(root, masks)
        resolver = Shell::Executable::Resolver.new(root:, fresh: @fresh, host_env: @env)
        found = resolver.for(WorkerEnv.new(cwd: root, env: {})).call(Shell::Term.of(*Profile::LINTERS.each_slice(1)))
        found.select { linter?(_1) }.map(&:realpath).reject { masked?(_1, masks) }
      end

      def linter?(found)
        Placement.placed?(found, home: @home) && File.basename(found.realpath) == found.name &&
          Elf.static?(found.realpath)
      end

      # A human's approval reaches a profile only contained, so it vouches for the call's own project scripts,
      # one this lineage wrote included: the call has no network to send what they read.
      def vouched(request)
        return [] unless request.ruling.human?

        [*request.executables, *request.grants].flat_map(&:programs).select { _1.klass == :project && _1.realpath }
      end

      # A program the call resolved to outside /usr may run, unless the project
      # could have put it there: that is the plant the reader profile exists to
      # stop. Both arms ask the one placement test.
      def placed(executables, fresh_gates: true)
        executables.flat_map(&:programs).select do |program|
          grantable?(program) && Placement.placed?(program, home: @home, fresh_gates:)
        end
      end

      def exec_files(programs) = programs.map(&:realpath).uniq

      def masked?(path, masks) = masks.any? { Landing.under?(path, _1) }

      def grantable?(executable)
        Profile::GRANTED_CLASSES.include?(executable.klass) && !executable.realpath.nil? &&
          Profile::SYSTEM_EXEC.none? { executable.realpath.start_with?("#{_1}/") }
      end

      # A workspace profile with no masks and no programs, kept per landed root
      # and trace: building one asks git where its dirs are and which config
      # files it read, about 4 ms. It is rebuilt once any seal's path or config
      # file has appeared, gone, or changed, so a path made absent or present
      # between calls is never served stale, and nor is a hooks dir an
      # included file names; so is each path `Confine::Profile.watched` names, such as
      # a `target/` the last call made. At most {KEPT} roots are kept.
      class Sealed
        KEPT = 64
        Kept = Data.define(:profile, :configs, :stamp)
        Read = Data.define(:configs, :watched, :stamp)

        # @param home [String]
        # @param tmpdir [String]
        def initialize(home:, tmpdir:)
          @home = home
          @tmpdir = tmpdir
          @kept = {}
          @configs = {}
          @lock = Mutex.new
        end

        # The config files git reads for `root`, kept until one it reads or an include names changes, or the
        # env that names the global ones does.
        #
        # @param root [String]
        # @return [::Lain::Sandbox::GitConfig::Configs]
        def configs(root)
          key = [Landing.real(root), ::Lain::Sandbox::GitConfig.globals]
          @lock.synchronize do
            kept = @configs[key]
            return kept.configs if kept && kept.stamp == kept.watched.map { identity(_1) }

            @configs.clear if @configs.size >= KEPT
            (@configs[key] = read(*key)).configs
          end
        end

        # @param root [String]
        # @param trace [Boolean]
        # @return [Profile]
        # @raise [Profile::Unsealable]
        def for(root, trace:)
          key = [Landing.real(root), trace]
          @lock.synchronize do
            kept = @kept[key]
            return kept.profile if kept && kept.stamp == stamp(kept.profile, kept.configs)

            built = build(*key)
            keep(key, built) if consistent?(built)
            built.profile
          end
        end

        private

        def build(root, trace)
          files = ::Lain::Sandbox::GitConfig.read(root).all
          # A kept rule dir could have become a link since, so {Profiles} adds them per call.
          profile = Profile.workspace(root:, home: @home, tmpdir: @tmpdir, trace:, configs: files,
                                      execs: ExecRules::NONE)
          configs = [*files, *Profile.watched(root, @home)]
          Kept.new(profile:, configs:, stamp: stamp(profile, configs))
        end

        def read(root, globals)
          configs = ::Lain::Sandbox::GitConfig.files(root, globals)
          watched = configs.all
          Read.new(configs:, watched:, stamp: watched.map { identity(_1) })
        end

        def keep(key, built)
          @kept.clear if @kept.size >= KEPT
          @kept[key] = built
        end

        # A set whose seals changed while it was built lists one absent that is there, or the reverse.
        def consistent?(built) = built.profile.sealed.zip(built.stamp).all? { |seal, id| seal.absent == id.nil? }

        # The seals come first, in order, which is what {#consistent?} reads.
        def stamp(profile, configs)
          watched = [*profile.sealed.flat_map(&:hops), *configs]
          [*profile.sealed.map { identity(_1.path) }, *watched.map { identity(_1) }]
        end

        def identity(path)
          stat = File.lstat(path)
          [stat.dev, stat.ino, stat.mtime]
        rescue SystemCallError
          nil
        end
      end
      private_constant :Sealed
    end
  end
end
