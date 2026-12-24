# frozen_string_literal: true

# Every bwrap argv lain builds, judged as data: nothing here starts bwrap.
RSpec.describe Lain::Sandbox::Pinning, :seam do
  # What a call that only reads the project is given: the system and the home's toolchain read-only, /tmp written.
  def box_profile(root:, home:, masks: [], exec_files: [], trace: true, related: [], unread: {})
    profile = Lain::Confine::Profile
    profile.new(name: :workspace, trace:, exec_files:, masks:, write_dirs: profile::SYSTEM_WRITE, unread:,
                exec_dirs: [*profile::SYSTEM_EXEC, *profile::HOME_EXEC.map { File.join(home, _1) }],
                read_dirs: [Lain::Landing.real(root), *related.map { Lain::Landing.real(_1) }, *profile::SYSTEM_READ,
                            *profile::HOME_READ.map { File.join(home, _1) }])
  end
  around do |example|
    Dir.mktmpdir("bwrap-pinning") do |dir|
      @dir = File.realpath(dir)
      FileUtils.mkdir_p([home, root])
      example.run
    end
  end

  before { allow(Lain::Limits).to receive(:detect).and_return(Lain::Limits::None) }

  def home = File.join(@dir, "home")
  def root = File.join(home, "dev", "app")
  def in_root(*names) = names.map { File.join(root, _1) }

  def made(*dirs) = dirs.each { FileUtils.mkdir_p(_1) }

  def written(*files)
    files.each do |file|
      FileUtils.mkdir_p(File.dirname(file))
      File.write(file, "x\n")
    end
  end

  def breaches(*argvs) = argvs.flat_map { |argv| Lain::Sandbox::Pinning.of(argv).breaches.map(&:to_s) }

  def worktree
    FileUtils.cp_r("#{SeedRepo.at(SeedRepo::SEED)}/.", root)
    File.join(home, "dev", "linked").tap { SeedRepo.git(root, "worktree", "add", "-q", _1) }
  end

  describe Lain::Sandbox::Argv do
    def chat_unit
      paths = Lain::Paths.new(env: { "HOME" => home, "XDG_RUNTIME_DIR" => File.join(@dir, "run") })
      instance_double(Lain::Sandbox::Unit, journal: [], paths:, runtime_dir: File.join(@dir, "run", "unit"),
                                           grants: Lain::Sandbox::Grants.new(File.join(@dir, "grants")),
                                           remake_runtime_dir: nil, mounts: Lain::Sandbox::Mountinfo::IDENTITY,
                                           approved: Lain::Sandbox::Packages::Approved.new, masks: [])
    end

    def breaches_of(checkout:, masks: [])
      unit = chat_unit
      sensitivity = -> { Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home:, cwd: root)) }
      parts = Lain::Sandbox::Parts.standard(unit:, root:, home:, sensitivity:)
      call = Lain::CallContext.mint(turn: "d1", index: 0, tool_use_id: "tu_1").with(checkout:)
      breaches(described_class.for(parts, call, term: %w[true], home:, masks:, chdir: root))
    end

    it "keeps the rule for the chat's parts, the checkout read-write or read-only" do
      expect(%i[rw ro].flat_map { breaches_of(checkout: _1) }).to eq([])
    end

    it "keeps it with another mount of the home emptied" do
      expect(breaches_of(checkout: :rw, masks: [File.join(@dir, "data", "me", "deep")])).to eq([])
    end
  end

  describe Lain::Isolation::HostBox do
    before do
      made(*%w[.cargo/bin .cargo/registry .cargo/git .rustup/toolchains/x .local/share/mise/installs/y]
        .map { File.join(home, _1) })
    end

    def words(cwd: root, overlay: true, **)
      box = described_class.new(bwrap: "/usr/bin/bwrap", overlay:,
                                env: { "HOME" => home, "PATH" => "/usr/bin", "XDG_RUNTIME_DIR" => "/run/user/1000" })
      box.wrap(%w[true], cwd:, env: {}, **).argv
    end

    def breaches_of(**) = breaches(words(**))

    def submodule(path)
      SeedRepo.git(root, "init", "-q")
      File.write(File.join(root, ".gitmodules"), "[submodule \"s\"]\n\tpath = #{path}\n")
      made(File.join(root, path, ".git"))
    end

    it "keeps the rule for a checkout with no git dir, with an overlay and without" do
      expect([true, false].flat_map { breaches_of(overlay: _1) }).to eq([])
    end

    it "keeps it for a checkout with its own git dir, whose hooks and config are locked" do
      SeedRepo.git(root, "init", "-q")
      made(*in_root(".git/hooks", ".git/modules"))

      expect(breaches_of).to eq([])
    end

    it "keeps it for a linked worktree" do
      expect(breaches_of(cwd: worktree)).to eq([])
    end

    it "keeps it for a writable dir beside the checkout" do
      expect(breaches_of(writable: made(File.join(home, "tmp", "results")))).to eq([])
    end

    # What the check refuses when the first directory of the destination is a link, and not before.
    def expect_checked(dir, **)
      made = words(**)
      expect(breaches(made)).not_to be_empty
      FileUtils.mv(dir, "#{dir}-moved")
      File.symlink("#{dir}-moved", dir)

      expect { words(**) }.to raise_error(Lain::Sandbox::Pinning::Moved, /#{dir} is a link/)
      FileUtils.rm(dir)
      FileUtils.mv("#{dir}-moved", dir)
      expect(words(**)).to eq(made)
    end

    it "checks a submodule's way down, at the top of the checkout and deeper" do
      submodule("lib")
      expect_checked(*in_root("lib"))
      submodule("vendor/lib")
      expect_checked(*in_root("vendor"))
    end

    it "wraps a checkout whose submodule was never initialised" do
      SeedRepo.git(root, "init", "-q")
      File.write(File.join(root, ".gitmodules"), "[submodule \"s\"]\n\tpath = vendor/lib\n")

      expect(breaches_of).to eq([])
    end

    it "checks a writable dir deeper in the checkout" do
      results = File.join(root, "tmp", "results")
      made(results)

      expect_checked(*in_root("tmp"), writable: [results])
    end

    it "refuses a writable dir that holds the checkout, spelled or through a link, which would cover the git locks" do
      SeedRepo.git(root, "init", "-q")
      File.symlink(File.dirname(root), link = File.join(@dir, "link"))

      [File.dirname(root), root, link].each do |wide|
        expect { words(writable: [wide]) }.to raise_error(ArgumentError, /#{wide}.*git/)
      end
    end

    it "wraps a checkout whose git dir is a directory inside it, bound over its own read-only bind" do
      SeedRepo.git(root, "init", "-q")
      FileUtils.mv(File.join(root, ".git"), File.join(root, ".bare"))
      File.write(File.join(root, ".git"), "gitdir: ./.bare\n")

      expect(words).to include(File.join(root, ".bare", "config"))
    end

    it "changes no word of the argv" do
      submodule("vendor/lib")
      built = []
      allow(Lain::Sandbox::Argv).to receive(:for).and_wrap_original do |build, *args, **given|
        build.call(*args, **given).tap { built << _1.dup }
      end

      expect([words]).to eq(built)
    end

    it "keeps it for what it probes bwrap with" do
      probed = []
      failed = instance_double(Process::Status, success?: false)
      bwrap = File.join(@dir, "bin", "bwrap").tap { written(_1) && File.chmod(0o755, _1) }
      described_class.detect(env: { "PATH" => File.dirname(bwrap) }, runner: lambda do |*argv|
        probed << argv
        ["", failed]
      end)

      expect(probed.size).to eq(2)
      expect(breaches(*probed)).to eq([])
    end
  end

  describe Lain::Confine::Bwrap do
    let(:bounds) { [] }

    after { bounds.each(&:close) }

    def tmpdir = File.join(home, "tmp")

    def launcher
      described_class.new(fence: "/f/lain-fence", home:, runtime_dir: File.join("/run/user/1000", "lain"))
    end

    def breaches_of(profile) = breaches(*words(profile))

    # As a call gets it: a dir of its own beneath the TMPDIR, with the private homes made in it.
    def for_call(profile, granted: tmpdir)
      dir = File.join(granted, "lain-call")
      made(dir)
      profile.for_call(dir, granted:)
    end

    def workspace(root: self.root, granted: tmpdir, **)
      made(granted)
      Lain::Confine::Profile.workspace(root:, home:, tmpdir: granted, trace: false, **)
    end

    before { made(*%w[.cargo/bin .cargo/registry .cargo/git].map { File.join(home, _1) }) }

    it "keeps the rule for the namespace a probe starts" do
      expect(breaches(*[true, false].map { launcher.namespace_argv(private_net: _1) })).to eq([])
    end

    it "keeps it for a reader, whatever it masks" do
      masks = in_root(".env", "config/deep/master.key", "keys")
      written(*masks.first(2))
      made(masks.last, File.join(home, ".rustup"))

      expect(breaches_of(box_profile(root:, home:, masks:, trace: false))).to eq([])
    end

    it "keeps it for a workspace, whose seals are pinned" do
      SeedRepo.git(root, "init", "-q")
      written(*in_root(".cargo/config.toml", ".config/mise/config.toml", ".envrc", ".env"))

      expect(breaches_of(for_call(workspace(masks: in_root(".env"))))).to eq([])
    end

    it "keeps it for a workspace in a linked worktree" do
      expect(breaches_of(for_call(workspace(root: worktree)))).to eq([])
    end

    it "keeps it for a repository that holds worktrees and submodules, whose git dirs are sealed deep" do
      worktree
      written(*in_root(".git/modules/a/config", ".git/modules/a/hooks/pre-commit"))

      expect(breaches_of(for_call(workspace))).to eq([])
    end

    def words(profile, using: launcher)
      term = Lain::Shell::Term.of(%w[true], %w[true])
      bound = using.masked(profile).bind(stages: 2, first_fd: 5, also: { "/tmp/.extra" => "x" }).tap { bounds << _1 }
      using.wrap(term, profile, trace_fd: 3, bound:).stages.map(&:argv)
    end

    def expect_checked(dir, profile, **)
      made = words(profile, **)
      expect(breaches(*made)).not_to be_empty
      FileUtils.mv(dir, "#{dir}-moved")
      File.symlink("#{dir}-moved", dir)

      expect { words(profile, **) }.to raise_error(Lain::Sandbox::Pinning::Moved, /#{dir} is a link/)
      FileUtils.rm(dir)
      FileUtils.mv("#{dir}-moved", dir)
      expect(words(profile, **)).to eq(made)
    end

    it "checks the way down to a masked file deeper in what a workspace writes" do
      written(*in_root("config/master.key"))

      expect_checked(*in_root("config"), for_call(workspace(masks: in_root("config/master.key"))))
    end

    it "refuses a masked file that is gone, which bwrap would make on the host" do
      written(*in_root("config/master.key"))
      profile = for_call(workspace(masks: in_root("config/master.key")))
      FileUtils.rm(*in_root("config/master.key"))

      expect { words(profile) }.to raise_error(Lain::Sandbox::Pinning::Moved, /master\.key is not there/)
    end

    it "wraps a Rails app whose credentials are a link beside a real key" do
      written(*in_root("config/master.key", "shared/credentials.yml.enc"))
      File.symlink("../shared/credentials.yml.enc", *in_root("config/credentials.yml.enc"))
      profile = for_call(workspace(masks: in_root("config/master.key")))

      expect(words(profile).first).to include(*in_root("config/credentials.yml.enc"))
    end

    it "wraps a project that holds a link a scan holds for its name" do
      written(*in_root("docs/target"))
      File.symlink("target", *in_root("docs/h\u00E9ld"))
      profile = for_call(workspace(masks: in_root("docs/h\u00E9ld")))

      expect(words(profile).first).to include(*in_root("docs/h\u00E9ld"))
    end

    it "checks the way down to the call's own dir where the TMPDIR is inside the project" do
      granted = File.join(root, "tmp")

      expect_checked(granted, for_call(workspace(granted:), granted:))
    end

    it "checks the way down to a runtime directory inside a write" do
      runtime = made(File.join(root, "var", "run")).first

      expect_checked(*in_root("var"), for_call(workspace), using: running_in(runtime))
    end

    it "makes a missing runtime directory inside a write itself, and through no link" do
      profile = for_call(workspace)
      runtime = File.join(root, "var", "run")
      expect(words(profile, using: running_in(runtime)).first).to include(runtime)
      expect(File.stat(runtime).mode & 0o777).to eq(0o700)

      FileUtils.rm_r(File.join(root, "var"))
      File.symlink(made(File.join(home, "elsewhere")).first, File.join(root, "var"))
      expect do
        words(profile, using: running_in(runtime))
      end.to raise_error(Lain::Sandbox::Pinning::Moved, /var is a link/)
      expect(Dir.children(File.join(home, "elsewhere"))).to eq([])
    end

    it "wraps a write deeper in another that is not there yet, which bwrap leaves out" do
      profile = for_call(workspace)
      profile = profile.with(write_dirs: [*profile.write_dirs, *in_root("a/b")])

      expect(words(profile).first).to include(*in_root("a/b"))
    end

    it "changes no word of the argv, a pipeline's 2 stages and a probe's alike" do
      written(*in_root("config/master.key"))
      profile = for_call(workspace(masks: in_root("config/master.key")))
      all = -> { [*words(profile), launcher.namespace_argv(private_net: true)] }
      allow(Lain::Sandbox::Pinning).to receive(:check)
      unchecked = all.call

      allow(Lain::Sandbox::Pinning).to receive(:check).and_call_original
      expect(all.call).to eq(unchecked)
    end

    it "is checked for the namespace a probe starts" do
      allow(Lain::Sandbox::Pinning).to receive(:check).and_call_original
      launcher.namespace_argv(private_net: true)

      expect(Lain::Sandbox::Pinning).to have_received(:check).once
    end

    it "is checked once for a term, however many stages it has" do
      allow(Lain::Sandbox::Pinning).to receive(:check).and_call_original
      words(for_call(workspace))

      expect(Lain::Sandbox::Pinning).to have_received(:check).once
    end

    def running_in(runtime)
      described_class.new(fence: "/f/lain-fence", home:, runtime_dir: File.join(runtime, "lain"))
    end
  end
end
