# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"

RSpec.describe Lain::Isolation::HostBox do
  def status(success) = instance_double(Process::Status, success?: success)

  # Answers each probe by whether its argv asks for the overlay, and keeps every argv it was handed.
  def runner(userns:, overlay: userns)
    calls = []
    answer = lambda do |*argv|
      calls << argv
      ["", status(argv.include?("--tmp-overlay") ? overlay : userns)]
    end
    [answer, calls]
  end

  def bin_dir_with_bwrap(dir)
    FileUtils.mkdir_p(File.join(dir, "bin"))
    File.write(File.join(dir, "bin", "bwrap"), "#!/bin/sh\n")
    File.chmod(0o755, File.join(dir, "bin", "bwrap"))
    File.join(dir, "bin")
  end

  around { |example| Dir.mktmpdir("host-box") { |dir| (@dir = File.realpath(dir)) && example.run } }

  describe ".detect" do
    it "answers EnvOnly, which scrubs the env, leaves the argv alone and says what is not blocked" do
      answer, = runner(userns: false)
      box = described_class.detect(env: { "PATH" => bin_dir_with_bwrap(@dir) }, runner: answer)
      env = { "FOO" => "lent" }
      wrapped = box.wrap(%w[sh -c true], cwd: @dir, env:)

      expect([box, box.confined?, wrapped.argv, wrapped.env, box.notice.class, box.notice.provider])
        .to match([described_class::EnvOnly, false, %w[sh -c true], Lain::Exec.child_env(env),
                   Lain::Telemetry::CapabilityDegraded, /absolute-path reads and network are not blocked/])
    end

    it "probes the real bwrap without a secret-shaped name, and with HOME and PATH" do
      names = stub_printing_names("bwrap", File.join(@dir, "bin"))

      with_env("LAIN_PLANTED_API_KEY" => "x") { described_class.detect(env: { "PATH" => File.join(@dir, "bin") }) }

      expect(File.read(names).split).to include("HOME", "PATH")
      expect(File.read(names).split).not_to include("LAIN_PLANTED_API_KEY")
    end

    it "answers EnvOnly without starting anything when no bwrap is on PATH" do
      answer, calls = runner(userns: true)

      expect([described_class.detect(env: { "PATH" => @dir }, runner: answer), calls])
        .to eq([described_class::EnvOnly, []])
    end

    it "answers a confined box when bwrap can create a user namespace" do
      answer, = runner(userns: true)

      expect(described_class.detect(env: { "PATH" => bin_dir_with_bwrap(@dir) }, runner: answer).confined?).to be(true)
    end

    it "starts bwrap once per process for the same bwrap and runner" do
      answer, calls = runner(userns: true)
      env = { "PATH" => bin_dir_with_bwrap(@dir) }
      2.times { described_class.detect(env:, runner: answer) }

      expect(calls.size).to eq(1)
    end

    it "probes the overlay flag itself, then the bare user namespace when the flag fails" do
      answer, calls = runner(userns: true, overlay: false)
      described_class.detect(env: { "PATH" => bin_dir_with_bwrap(@dir) }, runner: answer)

      expect(calls.map { _1.include?("--tmp-overlay") }).to eq([true, false])
    end
  end

  describe "#wrap" do
    let(:home) { File.join(@dir, "home") }
    let(:cargo) { File.join(home, ".cargo") }

    def box(overlay: true, **env)
      described_class.new(bwrap: "/usr/bin/bwrap", overlay:,
                          env: { "HOME" => home, "PATH" => "/usr/bin", **env.transform_keys(&:to_s) })
    end

    def words(box) = box.wrap(%w[true], cwd: @dir, env: {}).argv

    before do
      FileUtils.mkdir_p(%w[registry git bin].map { File.join(cargo, _1) })
      FileUtils.mkdir_p(File.join(home, ".config", "gh"))
      File.write(File.join(cargo, "credentials.toml"), "token")
    end

    it "lays a throwaway overlay over the cargo registry when bwrap offers one, else binds it read-only" do
      registry = File.join(cargo, "registry")

      expect([words(box).each_cons(2).include?(["--tmp-overlay", registry]),
              words(box(overlay: false)).each_cons(3).include?(["--ro-bind", registry, registry])])
        .to eq([true, true])
    end

    it "binds nothing from the cargo root back, only bin and its caches" do
      sources = words(box).each_cons(2).select { %w[--bind --ro-bind --overlay-src].include?(_1.first) }.map(&:last)

      expect(sources.select { _1 == cargo || _1.start_with?("#{cargo}/") }.map { _1.delete_prefix("#{cargo}/") })
        .to contain_exactly("bin", "registry", "git")
    end

    it "lays a tmpfs over the cargo and rustup homes before their binds, so a home outside the hidden roots " \
       "shows none of its own files" do
      cargo_home = File.join(@dir, "opt-cargo").tap { FileUtils.mkdir_p(File.join(_1, "bin")) }
      rustup_home = File.join(@dir, "opt-rustup").tap { FileUtils.mkdir_p(File.join(_1, "toolchains")) }
      words = words(box(CARGO_HOME: cargo_home, RUSTUP_HOME: rustup_home))

      hidden = { cargo_home => "bin", rustup_home => "toolchains" }.map do |root, child|
        tmpfs = words.each_cons(2).find_index(["--tmpfs", root])
        !tmpfs.nil? && tmpfs < words.index(File.join(root, child))
      end

      expect(hidden).to eq([true, true])
    end

    describe "a home that is a link" do
      let(:real) { File.join(@dir, "real") }
      let(:home) do
        FileUtils.mkdir_p(real)
        File.join(@dir, "link").tap { File.symlink(real, _1) }
      end

      before do
        FileUtils.mkdir_p([File.join(real, ".rustup", "toolchains", "t"), File.join(real, ".local/share/mise/installs"),
                           File.join(real, ".local/share/mise2/installs")])
        File.write(File.join(real, ".rustup", "settings.toml"), "default_toolchain = \"t\"\n")
      end

      def toolchain_paths(words)
        words.take_while { _1 != "--setenv" }.grep(/mise|rustup|cargo/).select { _1.start_with?(@dir) }
      end

      it "has its toolchains bound where it lands, when nothing the box empties holds the link" do
        stub_const("Lain::Sandbox::Argv::TMPFS_ROOTS", %w[/nowhere])
        words = words(box(MISE_DATA_DIR: File.join(home, ".local/share/mise2")))

        expect(toolchain_paths(words)).not_to be_empty
        expect(toolchain_paths(words)).to all(start_with("#{real}/"))
        expect(words).to include(File.join(real, ".local/share/mise2/installs"))
        expect(words.each_cons(3)).to include(%w[--setenv RUSTUP_TOOLCHAIN t])
      end

      it "has them bound at its name, when the box empties the directory the link is in" do
        stub_const("Lain::Sandbox::Argv::TMPFS_ROOTS", [@dir])

        expect(toolchain_paths(words(box))).not_to be_empty
        expect(toolchain_paths(words(box))).to all(start_with("#{home}/"))
      end

      it "leaves a toolchain home outside it at its own name" do
        stub_const("Lain::Sandbox::Argv::TMPFS_ROOTS", %w[/nowhere])
        outside = FileUtils.mkdir_p("#{home}2/toolchains").first

        expect(words(box(RUSTUP_HOME: File.dirname(outside)))).to include(outside)
      end

      it "runs a command that reads them through the link", :seam do
        SandboxGate.require!(:userns)
        stub_const("Lain::Sandbox::Argv::TMPFS_ROOTS", %w[/home /run /mnt /root])
        Dir.mktmpdir("host-box-link", "/tmp") do |dir|
          made = File.realpath(dir)
          installs = FileUtils.mkdir_p(File.join(made, "real", ".local/share/mise/installs/tool")).first
          File.write(File.join(made, "real", "key"), "planted")
          File.symlink(File.join(made, "real"), File.join(made, "link"))
          app = FileUtils.mkdir_p(File.join(made, "app")).first
          link = File.join(made, "link")
          linked = described_class.new(bwrap: "/usr/bin/bwrap", overlay: false,
                                       env: { "HOME" => link, "PATH" => "/usr/bin" })
          script = "ls -A #{File.dirname(installs.sub("/real/", "/link/"))}; ls -A #{link}/"
          wrapped = linked.wrap(["/bin/sh", "-c", script], cwd: app, env: {})
          out, status = Open3.capture2e(wrapped.env, *wrapped.argv, chdir: app, unsetenv_others: true)

          expect([out, status.success?]).to eq(["tool\n.local\n", true])
        end
      end
    end

    describe "where the toolchains are found" do
      it "binds the mise installs under XDG_DATA_HOME and the uv tools dir, read-only" do
        installs = FileUtils.mkdir_p(File.join(@dir, "data", "mise", "installs")).first
        uv = FileUtils.mkdir_p(File.join(@dir, "uv")).first
        words = words(box(XDG_DATA_HOME: File.join(@dir, "data"), UV_TOOL_DIR: uv))

        expect([installs, uv].map { words.each_cons(3).include?(["--ro-bind", _1, _1]) }).to eq([true, true])
      end

      it "refuses a relative toolchain home, as the sandbox does" do
        expect { box(CARGO_HOME: "rel/cargo") }
          .to raise_error(Lain::Sandbox::Toolchains::Refused, /CARGO_HOME.*not an absolute path/)
      end

      it "reads rustup's default as TOML, whatever its quoting and trailing comment" do
        rustup = File.join(home, ".rustup")
        FileUtils.mkdir_p(File.join(rustup, "toolchains", "stable-x"))
        File.write(File.join(rustup, "settings.toml"), "version = \"12\"\ndefault_toolchain = 'stable-x' # pinned\n")
        words = words(box)

        expect(words.each_cons(3)).to include(%w[--setenv RUSTUP_TOOLCHAIN stable-x])
      end

      it "keeps one copy of the toolchain homes, the sandbox's" do
        source = File.readlines(File.expand_path("../../../lib/lain/isolation/host_box.rb", __dir__))
        code = source.grep_v(/\A\s*#/)

        expect(code.grep(/DEFAULT_LINE|MISE_DATA_DIR|RUSTUP_HOME|CARGO_HOME/)).to be_empty
      end
    end

    it "does not name the host's working directory in the env it sets" do
      setenvs = box(PWD: "/home/user/secret-app").wrap(%w[true], cwd: @dir, env: {}).argv
                                                 .each_cons(2).select { _1.first == "--setenv" }.map(&:last)

      expect(setenvs).not_to include("PWD")
    end

    describe "the rust toolchain" do
      let(:rustup) { File.join(home, ".rustup") }

      def setenv(words) = words.each_cons(3).select { _1.first == "--setenv" }.to_h { _1.drop(1) }

      before do
        FileUtils.mkdir_p(File.join(rustup, "toolchains", "stable-x"))
        File.write(File.join(rustup, "settings.toml"), <<~TOML)
          version = "12"
          default_toolchain = "stable-x"

          [overrides]
          "/home/user/secret-app" = "b"
        TOML
      end

      it "names the host's default toolchain inside, never the settings file and its project paths" do
        words = words(box)

        expect([words.grep(/settings\.toml|secret-app/), setenv(words)["RUSTUP_TOOLCHAIN"]]).to eq([[], "stable-x"])
      end

      it "leaves the choice to a checkout's own rust-toolchain file" do
        File.write(File.join(@dir, "rust-toolchain.toml"), "[toolchain]\nchannel = \"beta\"\n")

        expect(setenv(words(box))).not_to have_key("RUSTUP_TOOLCHAIN")
      end

      it "keeps a toolchain the caller pinned" do
        expect(setenv(words(box(RUSTUP_TOOLCHAIN: "pinned")))["RUSTUP_TOOLCHAIN"]).to eq("pinned")
      end
    end

    it "binds a linked worktree's shared git dir read-only ahead of its own dir read-write" do
      common = File.join(@dir, "repo", ".git")
      own = File.join(common, "worktrees", "wt")
      checkout = File.join(@dir, "wt")
      FileUtils.mkdir_p([own, checkout, File.join(common, "objects"), File.join(common, "refs")])
      File.write(File.join(common, "HEAD"), "ref: refs/heads/main\n")
      File.write(File.join(own, "HEAD"), "ref: refs/heads/main\n")
      File.write(File.join(own, "commondir"), "../..\n")
      File.write(File.join(own, "gitdir"), "#{checkout}/.git\n")
      File.write(File.join(checkout, ".git"), "gitdir: #{own}\n")
      words = box.wrap(%w[true], cwd: checkout, env: {}).argv
      shared = words.each_cons(3).find_index(["--ro-bind", common, common])

      expect(!shared.nil? && shared < words.each_cons(3).find_index(["--bind", own, own])).to be(true)
    end

    describe "a linked worktree's git dir" do
      let(:git_env) do
        { "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1", "GIT_AUTHOR_NAME" => "a",
          "GIT_AUTHOR_EMAIL" => "a@b.invalid", "GIT_COMMITTER_NAME" => "a", "GIT_COMMITTER_EMAIL" => "a@b.invalid",
          "GIT_INDEX_FILE" => nil, "GIT_DIR" => nil, "GIT_WORK_TREE" => nil }
      end
      let(:plain) do
        File.join(@dir, "plain").tap do |dir|
          git("git init -q #{dir} && cd #{dir} && echo x > f && git add f && git commit -qm s")
        end
      end
      let(:wt) { File.join(@dir, "wt").tap { git("git worktree add -q #{_1}", plain) } }
      let(:own) { File.read(File.join(wt, ".git")).delete_prefix("gitdir: ").strip }

      def git(script, dir = @dir)
        out, status = Open3.capture2e(git_env, "sh", "-c", script, chdir: dir)
        raise "#{script}: #{out}" unless status.success?
      end

      def triples(cwd) = box.wrap(%w[true], cwd:, env: {}).argv.each_cons(3).to_a

      it "binds no common dir that its commondir names without naming it back" do
        other = File.join(@dir, "other").tap { git("git init -q #{_1}") }
        File.write(File.join(own, "commondir"), "#{other}/.git\n")
        planted = File.join(other, ".git")

        expect(triples(wt)).not_to include(["--ro-bind", planted, planted], ["--ro-bind", own, own])
      end

      it "binds the same through a `.git` that is a link to the gitfile, as git follows it" do
        common = File.join(plain, ".git")
        File.rename(File.join(wt, ".git"), File.join(wt, ".git-file"))
        File.symlink(".git-file", File.join(wt, ".git"))
        words = triples(wt)

        expect(words).to include(["--ro-bind", File.join(wt, ".git"), File.join(wt, ".git")],
                                 ["--ro-bind", common, common], ["--bind", own, own],
                                 ["--ro-bind", File.join(own, "commondir"), File.join(own, "commondir")])
      end
    end

    describe "a writable dir that reaches a sealed worktrees" do
      let(:checkout) { File.join(@dir, "main").tap { system(SeedRepo::SCRUB, "git", "init", "-q", _1, exception: true) } }
      let(:sealed) { File.join(checkout, ".git", "worktrees") }

      before { FileUtils.mkdir_p(File.join(sealed, "sibling")) }

      it "is refused when it is the sibling's admin dir or a dir under it, which a later bind would reopen" do
        inside = File.join(sealed, "sibling")

        results = [sealed, inside, File.join(inside, "logs")].map do |writable|
          box.wrap(%w[true], cwd: checkout, env: {}, writable: [writable])
        rescue ArgumentError => e
          e.message
        end

        expect(results).to all(match(/git locks|sealed entry/))
      end

      it "is accepted when it lies elsewhere in the checkout" do
        expect { box.wrap(%w[true], cwd: checkout, env: {}, writable: [File.join(checkout, "out")]) }
          .not_to raise_error
      end
    end

    it "refuses loudly when the checkout's git cannot list its index" do
      checkout = File.join(@dir, "broken").tap { FileUtils.mkdir_p(File.join(_1, ".git")) }

      expect { box.wrap(%w[true], cwd: checkout, env: {}) }.to raise_error(Lain::Error, /git ls-files failed/)
    end

    it "refuses a clone lain cut whose git dir holds a name that redirects git", :seam do
      main = File.join(@dir, "main")
      FileUtils.cp_r("#{SeedRepo.at(SeedRepo::SEED)}/.", main.tap { FileUtils.mkdir_p(_1) })
      lease = Lain::CLI::IsolationBackend.resolve("worktree", root: main).acquire("lease")
      clone = lease.origin.path
      File.write(File.join(clone, ".git", "commondir"), "#{@dir}/elsewhere\n")

      expect { box.wrap(%w[true], cwd: clone, env: {}) }.to raise_error(Lain::Error, /commondir/)
    ensure
      lease&.release(discard: true)
    end

    describe "another mount of the home's files" do
      let(:out) { FileUtils.mkdir_p(File.join(@dir, "out")).first }
      let(:app) { FileUtils.mkdir_p(File.join(@dir, "app")).first }

      before { stub_const("Lain::Sandbox::Argv::TMPFS_ROOTS", %w[/nowhere]) }

      def mountinfo(*rows)
        lines = [[31, 2, "8:2", "/", "/"], [210, 31, "259:1", "/me", home], *rows]
        Lain::Sandbox::Mountinfo.new(lines.map { |row| "#{row.join(" ")} rw - ext4 /dev/disk rw\n" }.join)
      end

      def reading(mounts) = allow(Lain::Sandbox::Mountinfo).to receive(:read).and_return(mounts)

      def detected
        answer, = runner(userns: true)
        described_class.detect(env: { "HOME" => home, "PATH" => bin_dir_with_bwrap(@dir) }, runner: answer)
      end

      def emptied?(argv, path) = argv.each_cons(2).include?(["--tmpfs", path])

      it "is emptied, whole or in part, before anything is bound" do
        part = FileUtils.mkdir_p(File.join(@dir, "part")).first
        reading(mountinfo([61, 31, "259:1", "/me", out], [62, 31, "259:1", "/me/dev", part]))
        argv = detected.wrap(%w[true], cwd: app, env: {}).argv

        expect([out, part].map { emptied?(argv, _1) }).to eq([true, true])
        expect(argv.index(out)).to be < argv.index("--bind")
      end

      it "leaves the checkout bound over it" do
        inner = FileUtils.mkdir_p(File.join(out, "app")).first
        reading(mountinfo([61, 31, "259:1", "/me", out]))
        argv = detected.wrap(%w[true], cwd: inner, env: {}).argv

        expect(argv.index(out)).to be < argv.each_cons(3).find_index(["--bind", inner, inner])
      end

      it "is read once for a box, however many commands it wraps, and not for a run with no box" do
        reading(mountinfo)
        described_class.detect(env: { "PATH" => @dir })
        made = detected
        2.times { made.wrap(%w[true], cwd: app, env: {}) }

        expect(Lain::Sandbox::Mountinfo).to have_received(:read).once
      end

      it "refuses a box when the mounts cannot be read" do
        allow(Lain::Sandbox::Mountinfo).to receive(:read).and_raise(Lain::Error, "cannot read /proc/self/mountinfo")

        expect { detected }.to raise_error(Lain::Error, /mountinfo/)
      end

      it "refuses to wrap where it is a file, which no directory can be mounted over, naming it" do
        key = File.join(@dir, "key").tap { File.write(_1, "planted") }
        reading(mountinfo([61, 31, "259:1", "/me/key", key]))

        wrapped = -> { detected.wrap(%w[true], cwd: app, env: {}) }

        expect(&wrapped).to raise_error(Lain::Error, /#{key}.*#{app}.*Unmount it/) do |error|
          expect([error.message.lines.size, error.message.include?("--boundary")]).to eq([1, false])
        end
      end

      it "refuses to wrap a checkout it cannot compare with the home" do
        reading(mountinfo)

        expect { detected.wrap(%w[true], cwd: "app", env: {}) }.to raise_error(Lain::Error, /"app".*#{home}/) do |error|
          expect([error.message.lines.size, error.message.include?("--boundary")]).to eq([1, false])
        end
      end

      it "reads as empty to a command", :seam do
        SandboxGate.require!(:userns)
        stub_const("Lain::Sandbox::Argv::TMPFS_ROOTS", %w[/home /run /mnt /root])
        Dir.mktmpdir("host-box-masks", "/tmp") do |dir|
          made_home, other, cwd = %w[home other app].map { FileUtils.mkdir_p(File.join(File.realpath(dir), _1)).first }
          File.write(File.join(other, "key"), "planted")
          mounts = mountinfo([211, 31, "259:2", "/me", made_home], [61, 31, "259:2", "/me", other])
          made = described_class.new(bwrap: "/usr/bin/bwrap", overlay: false, mounts:,
                                     env: { "HOME" => made_home, "PATH" => "/usr/bin" })
          wrapped = made.wrap(["/bin/sh", "-c", "ls -A #{other}; echo listed=$?"], cwd:, env: {})
          printed, status = Open3.capture2e(wrapped.env, *wrapped.argv, chdir: cwd, unsetenv_others: true)

          expect([printed, status.success?]).to eq(["listed=0\n", true])
        end
      end
    end

    it "keeps nested user namespaces, since the suite it runs starts bwrap itself" do
      expect(words(box)).not_to include("--disable-userns")
    end
  end

  describe "#audit" do
    let(:git_env) do
      { "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1", "GIT_AUTHOR_NAME" => "a",
        "GIT_AUTHOR_EMAIL" => "a@b.invalid", "GIT_COMMITTER_NAME" => "a", "GIT_COMMITTER_EMAIL" => "a@b.invalid",
        "GIT_INDEX_FILE" => nil, "GIT_DIR" => nil, "GIT_WORK_TREE" => nil }
    end
    let(:box) do
      described_class.new(bwrap: "/usr/bin/bwrap", overlay: false, env: { "HOME" => @dir, "PATH" => "/usr/bin" })
    end
    let(:plain) do
      File.join(@dir, "plain").tap do |dir|
        git("git init -q #{dir} && cd #{dir} && echo x > f && git add f && git commit -qm s")
      end
    end

    def git(script, dir = @dir)
      out, status = Open3.capture2e(git_env, "sh", "-c", script, chdir: dir)
      raise "#{script}: #{out}" unless status.success?
    end

    # @return [Array<Boolean, String>] whether the audit refused, and what it said
    def refusal(dir)
      audit = box.audit(dir)
      yield
      audit.verify!
      [false, ""]
    rescue Lain::Error => e
      [true, e.message]
    end

    it "accepts a run that only used git" do
      expect(refusal(plain) { git("echo y > g && git add g && git commit -qm g", plain) }).to eq([false, ""])
    end

    %w[commondir config.worktree modules hooks].each do |name|
      it "refuses a #{name} the box created in a plain checkout" do
        FileUtils.rm_rf(File.join(plain, ".git", name))

        expect(refusal(plain) { FileUtils.touch(File.join(plain, ".git", name)) }).to match([true, /#{name}/])
      end
    end

    it "refuses a worktrees entry the box created" do
      FileUtils.rm_rf(File.join(plain, ".git", "worktrees"))

      expect(refusal(plain) do
        FileUtils.mkdir_p(File.join(plain, ".git", "worktrees", "x"))
      end).to match([true, /worktrees/])
    end

    it "refuses an alternates file the box created" do
      expect(refusal(plain) { File.write(File.join(plain, ".git", "objects", "info", "alternates"), "/x\n") })
        .to match([true, /alternates/])
    end

    it "refuses a new file in info" do
      expect(refusal(plain) { File.write(File.join(plain, ".git", "info", "attributes"), "* filter=x\n") })
        .to match([true, /info/])
    end

    it "refuses a moved HEAD" do
      expect(refusal(plain) { File.rename(File.join(plain, ".git", "HEAD"), File.join(plain, ".git", "HEAD.old")) })
        .to match([true, /HEAD/])
    end

    it "refuses a replaced objects dir" do
      expect(refusal(plain) do
        File.rename(File.join(plain, ".git", "objects"), File.join(plain, ".git", "objects.old"))
      end)
        .to match([true, /objects/])
    end

    it "refuses a gitlink the box added to the index" do
      git("git init -q sub && cd sub && echo x > f && git add f && git commit -qm s", plain)

      expect(refusal(plain) { git("git add sub", plain) }).to match([true, /sub/])
    end

    it "refuses a nested repo the box added without staging it" do
      expect(refusal(plain) { git("git init -q nested", plain) }).to match([true, /nested/])
    end

    it "refuses before running git when the box planted a commondir, so a planted fsmonitor never runs" do
      marker = File.join(@dir, "ran")
      other = File.join(@dir, "other").tap { git("git init -q #{_1}") }
      git("git config core.fsmonitor 'touch #{marker}; echo'", other)

      expect(refusal(plain) { File.write(File.join(plain, ".git", "commondir"), "#{other}/.git\n") })
        .to match([true, /commondir/])
      expect(File.exist?(marker)).to be(false)
    end

    it "refuses a rebase todo rewritten in place, which git runs on the next continue" do
      todo = File.join(plain, ".git", "rebase-merge", "git-rebase-todo")
      FileUtils.mkdir_p(File.dirname(todo))
      File.write(todo, "pick abc\n")

      expect(refusal(plain) { File.write(todo, "exec touch planted\n") })
        .to match([true, %r{rebase-merge/git-rebase-todo was rewritten}])
    end

    it "refuses a commondir created in a linked worktree's own dir" do
      git("git worktree add -q #{File.join(@dir, "wt")}", plain)
      wt = File.join(@dir, "wt")
      own = File.read(File.join(wt, ".git")).delete_prefix("gitdir: ").strip
      FileUtils.rm_f(File.join(own, "config.worktree"))

      expect(refusal(wt) { FileUtils.touch(File.join(own, "config.worktree")) }).to match([true, /config.worktree/])
    end

    describe "an entry that already existed" do
      let(:wt) { File.join(@dir, "wt") }
      let(:wt_dir) { File.join(plain, ".git", "worktrees", "wt") }

      before { git("git worktree add -q #{wt}", plain) }

      # The box has `.git/worktrees` read-only, so a change there was the host's, and is neither blamed nor moved.
      it "leaves a sibling worktree's index rewritten by the host, and passes" do
        index = File.join(wt_dir, "index")

        expect(refusal(plain) { File.write(index, "rewritten by a git run on the host") }).to eq([false, ""])
        expect(File.read(index)).to eq("rewritten by a git run on the host")
      end

      it "leaves a sibling worktree's commondir and new config.worktree where the host put them" do
        commondir = File.join(wt_dir, "commondir")
        planted = File.join(wt_dir, "config.worktree")

        expect(refusal(plain) do
          File.write(commondir, "#{@dir}/elsewhere\n")
          File.write(planted, "[core]\n")
        end).to eq([false, ""])
        expect([File.exist?(commondir), File.exist?(planted)]).to eq([true, true])
      end

      it "refuses a symlinked hooks dir the box replaced with one holding a hook, and moves it out" do
        FileUtils.mkdir_p(File.join(@dir, "myhooks"))
        FileUtils.rm_rf(File.join(plain, ".git", "hooks"))
        File.symlink(File.join(@dir, "myhooks"), File.join(plain, ".git", "hooks"))
        hook = File.join(plain, ".git", "hooks", "pre-commit")

        expect(refusal(plain) do
          FileUtils.rm(File.join(plain, ".git", "hooks"))
          FileUtils.mkdir_p(File.dirname(hook))
          File.write(hook, "touch planted\n")
        end).to match([true, /hooks was rewritten/])
        expect(File.exist?(hook)).to be(false)
      end

      it "refuses a symlinked worktrees dir the box replaced with a real one, and moves it out", :aggregate_failures do
        store = File.join(@dir, "wtstore")
        FileUtils.mkdir_p(File.join(store, "wt"))
        FileUtils.rm_rf(File.join(plain, ".git", "worktrees"))
        File.symlink(store, File.join(plain, ".git", "worktrees"))
        planted = File.join(plain, ".git", "worktrees", "wt", "config.worktree")

        expect(refusal(plain) do
          FileUtils.rm(File.join(plain, ".git", "worktrees"))
          FileUtils.mkdir_p(File.dirname(planted))
          File.write(planted, "[core]\n\tfsmonitor = touch planted\n")
        end).to match([true, /worktrees was rewritten/])
        expect(File.exist?(planted)).to be(false)
      end

      it "refuses a config edited through a hardlink, which the read-only bind of its own name does not cover" do
        config = File.join(plain, ".git", "config")
        copy = File.join(plain, "config-copy")
        File.link(config, copy)

        expect(refusal(plain) { File.write(copy, "[core]\n\tfsmonitor = touch planted\n") })
          .to match([true, /config was rewritten/])
      end

      describe "a separate git dir, where the gitfile has no commondir" do
        let(:store) { File.join(@dir, "store") }
        let(:separate) { File.join(@dir, "separate") }
        let(:sibling) { File.join(@dir, "sibling") }
        let(:sibling_dir) { File.join(store, "worktrees", "sibling") }

        before do
          git("git init -q --separate-git-dir #{store} #{separate} && cd #{separate} && echo x > f && " \
              "git add f && git commit -qm s && git worktree add -q #{sibling}")
        end

        it "leaves a sibling's index the host rewrote, and passes" do
          index = File.join(sibling_dir, "index")

          expect(refusal(separate) { File.write(index, "rewritten by a git run on the host") }).to eq([false, ""])
          expect(File.read(index)).to eq("rewritten by a git run on the host")
        end

        it "still refuses an info file the box wrote there" do
          expect(refusal(separate) { File.write(File.join(store, "info", "attributes"), "* filter=x\n") })
            .to match([true, /info/])
        end
      end

      it "refuses an alternates file the box rewrote" do
        File.write(File.join(plain, ".git", "objects", "info", "alternates"), "/dev/null\n")

        expect(refusal(plain) { File.write(File.join(plain, ".git", "objects", "info", "alternates"), "/evil\n") })
          .to match([true, /alternates was rewritten/])
      end

      it "refuses an info/exclude the box rewrote" do
        expect(refusal(plain) { File.write(File.join(plain, ".git", "info", "exclude"), "hid/\n") })
          .to match([true, %r{info/exclude was rewritten}])
      end

      it "leaves a new worktrees entry the host added while worktrees exists" do
        other = File.join(plain, ".git", "worktrees", "other")

        expect(refusal(plain) { FileUtils.mkdir_p(other) }).to eq([false, ""])
        expect(File.directory?(other)).to be(true)
      end

      it "refuses a dangling symlink planted as config.worktree, and moves the link itself out" do
        link = File.join(plain, ".git", "config.worktree")

        expect(refusal(plain) do
          File.symlink("/nonexistent/cfg", link)
        end).to match([true, /config.worktree was created/])
        expect(File.symlink?(link)).to be(false)
      end

      it "refuses a symlink that was there at launch and now points elsewhere" do
        link = File.join(plain, ".git", "config.worktree")
        File.symlink("/nonexistent/a", link)

        expect(refusal(plain) do
          FileUtils.ln_sf("/nonexistent/b", link)
        end).to match([true, /config.worktree was rewritten/])
      end

      it "refuses a config the box created where there was none" do
        FileUtils.rm_f(File.join(plain, ".git", "config"))

        expect(refusal(plain) { File.write(File.join(plain, ".git", "config"), "[core]\n") })
          .to match([true, %r{\.git/config was created}])
      end

      it "refuses a rebase-merge dir the box made, whose todo could carry an exec line" do
        expect(refusal(plain) do
          FileUtils.mkdir_p(File.join(plain, ".git", "rebase-merge"))
          File.write(File.join(plain, ".git", "rebase-merge", "git-rebase-todo"), "exec touch pwned\n")
        end).to match([true, /rebase-merge was created/])
      end

      it "refuses a sequencer dir the box made" do
        expect(refusal(plain) { FileUtils.mkdir_p(File.join(plain, ".git", "sequencer")) })
          .to match([true, /sequencer was created/])
      end

      it "still names what it saw when the index is too broken to list" do
        _, message = refusal(plain) do
          File.write(File.join(plain, ".git", "commondir"), "#{@dir}/elsewhere\n")
          File.write(File.join(plain, ".git", "index"), "junk")
        end

        expect(message).to match(/commondir was created.*could not list/m)
      end

      it "says so when it cannot move a nested repo's .git out of a dir the box made read-only" do
        _, message = refusal(plain) { git("git init -q hid && touch hid/x && chmod -R 555 hid", plain) }

        expect(message).to match(%r{nested repo hid/ was added.*could not be moved}m)
      ensure
        FileUtils.chmod_R("u+w", File.join(plain, "hid"))
      end
    end

    it "refuses a gitdir file the box created" do
      expect(refusal(plain) do
        File.write(File.join(plain, ".git", "gitdir"), "/x\n")
      end).to match([true, /gitdir was created/])
    end

    it "refuses an objects dir swapped for a new one" do
      git_dir = File.join(plain, ".git")

      expect(refusal(plain) do
        File.rename(File.join(git_dir, "objects"), File.join(git_dir, "objects.old"))
        FileUtils.mkdir(File.join(git_dir, "objects"))
      end).to match([true, /objects was moved/])
    end

    it "refuses a nested repo hidden by a .gitignore the box edited" do
      expect(refusal(plain) { git("echo hid/ >> .gitignore && mkdir hid && git init -q hid", plain) })
        .to match([true, /\.gitignore/])
    end

    it "refuses a nested repo hidden by an info/exclude the box edited" do
      expect(refusal(plain) { git("echo hid/ >> .git/info/exclude && mkdir hid && git init -q hid", plain) })
        .to match([true, %r{info/exclude was rewritten}])
    end

    it "quarantines a repo the box made where there was none" do
      bare = File.join(@dir, "bare").tap { FileUtils.mkdir_p(_1) }

      expect([refusal(bare) { git("git init -q", bare) }, File.exist?(File.join(bare, ".git"))])
        .to match([[true, /\.git appeared.*quarantined/m], false])
    end

    describe "leaving the repo safe" do
      let(:marker) { File.join(@dir, "ran") }
      let(:other) do
        File.join(@dir, "other").tap do |dir|
          git("git init -q #{dir}")
          git("git config core.fsmonitor 'touch #{marker}; echo'", dir)
        end
      end

      it "moves a planted commondir out, names it and its quarantine, and no planted fsmonitor starts" do
        planted = File.join(plain, ".git", "commondir")
        _, message = refusal(plain) { File.write(planted, "#{other}/.git\n") }
        git("git status", plain)

        expect([File.exist?(planted), File.exist?(marker), message]).to match([false, false, /commondir.*quarantine/m])
        expect(Dir.glob(File.join(@dir, ".local", "state", "lain", "quarantine", "*", "*commondir*"))).not_to be_empty
      end

      it "moves the .git of a nested repo the box added out of the tree" do
        refusal(plain) { git("git init -q nested", plain) }

        expect([File.exist?(File.join(plain, "nested", ".git")), File.directory?(File.join(plain, "nested"))])
          .to eq([false, true])
      end

      it "leaves an added gitlink in the index and says so" do
        git("git init -q sub && cd sub && echo x > f && git add f && git commit -qm s", plain)
        _, message = refusal(plain) { git("git add sub", plain) }
        listed, = Open3.capture2e(git_env, "sh", "-c", "git ls-files -s", chdir: plain)

        expect([listed, message]).to match([/^160000 .*\tsub$/, /gitlink sub.*left in the index/])
      end

      it "audits a run that raised" do
        expect do
          box.audited(plain) do
            File.write(File.join(plain, ".git", "commondir"), "#{other}/.git\n")
            raise "the command crashed"
          end
        end.to raise_error(Lain::Error, /commondir/)
      end

      it "hands back what the block returns when the run was clean" do
        expect(box.audited(plain) { :ran }).to eq(:ran)
      end
    end

    it "does not look inside an ignored tree for nested repos" do
      File.write(File.join(plain, ".gitignore"), "target/\n")
      git("git add .gitignore && git commit -qm i", plain)

      expect(refusal(plain) { git("mkdir target && git init -q target/deep", plain) }).to eq([false, ""])
    end

    it "runs a block unaudited when there is no confined box" do
      expect(described_class::EnvOnly.audited(plain) { :ran }).to eq(:ran)
    end

    it "does nothing when there is no confined box" do
      expect(described_class::EnvOnly.audit(plain).verify!).to be_nil
    end
  end

  describe "a real box", :seam do
    subject(:box) { described_class.detect }

    let(:checkout) { File.join(@dir, "checkout").tap { FileUtils.mkdir_p(_1) } }

    before { skip "bwrap cannot start a user namespace on this box" unless box.confined? }

    def run(script, cwd: checkout, env: {}, writable: [], host: box)
      wrapped = host.wrap(["sh", "-c", script], cwd:, env:, writable:)
      Open3.capture2e(wrapped.env, *wrapped.argv, chdir: cwd)
    end

    it "hides the home's secrets, keeps the checkout writable and cannot resolve a name" do
      out, = run("ls ~/.ssh; echo ssh=$?; ls ~/.config/gh; echo gh=$?; cat /etc/hostname > /dev/null; " \
                 "echo hostname=$?; touch written; echo touch=$?; getent hosts example.com; echo dns=$?")

      expect(out.scan(/^(\w+)=(\d+)$/).to_h.transform_values { _1 == "0" })
        .to eq("ssh" => false, "gh" => false, "hostname" => true, "touch" => true, "dns" => false)
    end

    it "passes the toolchain discovery names and the pass list, and nothing else of the env" do
      host_env = ENV.to_h.merge("CARGO_HOME" => "/c", "RUSTUP_HOME" => "/r", "MISE_DATA_DIR" => "/m",
                                "SKIP" => "ruby-checks", "ANTHROPIC_API_KEY" => "sk-x", "FOO" => "bar")
      host = described_class.new(bwrap: Lain::Shell::Path.find("bwrap", path: ENV.fetch("PATH")), env: host_env,
                                 overlay: false)
      out, = run("env", host:, env: Lain::Exec.child_env("FOO" => "bar"))
      names = out.lines.map { _1.split("=", 2).first }

      expect(%w[CARGO_HOME RUSTUP_HOME MISE_DATA_DIR SKIP ANTHROPIC_API_KEY FOO].map { names.include?(_1) })
        .to eq([true, true, true, true, false, false])
    end

    it "runs this checkout's ruby and cargo" do
      source = File.expand_path("../../..", __dir__)
      repo = File.join(@dir, "lain-copy").tap { FileUtils.mkdir_p(_1) }
      %w[lib Gemfile Gemfile.lock lain.gemspec .ruby-version].each { FileUtils.cp_r(File.join(source, _1), repo) }
      results = ["bundle exec ruby -e 'require \"lain\"'", "cargo --version"].map do |command|
        out, status = run(command, cwd: repo, writable: [Dir.tmpdir])
        [command, status.success? || out]
      end

      expect(results.to_h.values).to eq([true, true])
    end

    it "runs cargo metadata offline on a workspace the spec made" do
      File.write(File.join(checkout, "Cargo.toml"),
                 %([package]\nname = "scratch"\nversion = "0.1.0"\nedition = "2021"\n))
      FileUtils.mkdir_p(File.join(checkout, "src"))
      File.write(File.join(checkout, "src", "lib.rs"), "")
      out, status = run("cargo metadata --no-deps --format-version 1 --offline")

      expect([status.success?, out[/"name":"scratch"/]]).to eq([true, '"name":"scratch"'])
    end

    it "shows a write into each writable dir on the host once the command exits" do
      tmp = File.join(@dir, "tmp").tap { FileUtils.mkdir_p(_1) }
      result = File.join(@dir, "result").tap { FileUtils.mkdir_p(_1) }
      run("echo a > #{tmp}/a && echo b > #{result}/b", writable: [tmp, result])

      expect([File.read(File.join(tmp, "a")), File.read(File.join(result, "b"))]).to eq(%W[a\n b\n])
    end

    it "cannot reach the user's systemd, so no scope opened inside escapes the box" do
      skip "no systemd-run on this box" unless Lain::Shell::Path.find("systemd-run", path: ENV.fetch("PATH"))
      skip "no XDG_RUNTIME_DIR in this env" unless ENV["XDG_RUNTIME_DIR"]
      out, = run('echo entries=$(ls -A "$XDG_RUNTIME_DIR" | wc -l); systemd-run --user --scope true; echo rc=$?')

      expect(out.scan(/^(entries|rc)=(\d+)$/).to_h.transform_values { _1 == "0" })
        .to eq("entries" => true, "rc" => false)
    end

    it "runs in the checkout whatever directory it was spawned from" do
      wrapped = box.wrap(%w[pwd], cwd: checkout, env: {})
      out, = Open3.capture2e(wrapped.env, *wrapped.argv, chdir: "/")

      expect(out).to eq("#{checkout}\n")
    end

    it "reads the cargo home's credentials as absent" do
      cargo_home = File.join(@dir, "cargo")
      FileUtils.mkdir_p(%w[bin registry git].map { File.join(cargo_home, _1) })
      File.write(File.join(cargo_home, "credentials.toml"), "token")
      host = described_class.new(bwrap: Lain::Shell::Path.find("bwrap", path: ENV.fetch("PATH")),
                                 env: ENV.to_h.merge("CARGO_HOME" => cargo_home), overlay: false)
      out, = run("ls #{cargo_home}; test -e #{cargo_home}/credentials.toml; echo credentials=$?", host:)

      expect([out.lines.map(&:chomp) - ["credentials=1"], out])
        .to match([contain_exactly("bin", "git", "registry"), /^credentials=1$/])
    end

    describe "a git config the host's next git run reads" do
      let(:git_env) do
        { "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1", "GIT_AUTHOR_NAME" => "a",
          "GIT_AUTHOR_EMAIL" => "a@b.invalid", "GIT_COMMITTER_NAME" => "a", "GIT_COMMITTER_EMAIL" => "a@b.invalid",
          "GIT_INDEX_FILE" => nil, "GIT_DIR" => nil, "GIT_WORK_TREE" => nil }
      end
      let(:superproject) { File.join(@dir, "sup") }

      def git_dir_probe = "git rev-parse --git-dir >/dev/null; echo seen=$?;"

      def git(script, dir = @dir)
        out, status = Open3.capture2e(git_env, "sh", "-c", script, chdir: dir)
        raise "#{script}: #{out}" unless status.success?
      end

      before do
        sub = File.join(@dir, "sub")
        git("git init -q #{sub} && cd #{sub} && echo x > f && git add f && git commit -qm s")
        git("git init -q #{superproject} && cd #{superproject} && " \
            "git -c protocol.file.allow=always submodule -q add #{sub} s && git commit -qm t")
      end

      # @param dir [String] the checkout the box runs in
      # @param repo [String] the repo under dir whose config is written
      # @param scope [Array<String>] `git config` scope flags
      # @return [Array(Boolean, String, Boolean)] whether the write inside succeeded, what the host's git reads
      #   back, and whether git inside could read the repo at all, so a write that failed for want of a git dir
      #   does not pass
      def plant(dir, repo: "s", scope: [])
        out, = run("#{git_dir_probe} git -C #{repo} config #{scope.join(" ")} core.fsmonitor 'touch planted'; " \
                   "echo rc=$?", cwd: dir, env: git_env)
        value, = Open3.capture2e(SeedRepo::SCRUB, "git", "-C", File.join(dir, repo), "config", *scope,
                                 "core.fsmonitor")
        [out[/^rc=(\d+)$/, 1] == "0", value, out.include?("seen=0")]
      end

      def linked_worktree
        File.join(@dir, "wt").tap { git("git worktree add -q #{_1}", superproject) }
      end

      # @param dir [String] the checkout the box runs in
      # @return [Array(Boolean, Boolean, Boolean)] whether the write inside succeeded, whether the hook is on the
      #   host, and whether git inside could read the repo
      def plant_hook(dir)
        out, = run("#{git_dir_probe} h=\"$(git rev-parse --git-path hooks)/post-checkout\"; " \
                   "echo 'touch planted' > \"$h\"; echo rc=$?", cwd: dir, env: git_env)
        [out[/^rc=(\d+)$/, 1] == "0", File.exist?(File.join(superproject, ".git", "hooks", "post-checkout")),
         out.include?("seen=0")]
      end

      it "keeps a plain checkout's config read-only" do
        expect(plant(superproject, repo: ".")).to eq([false, "", true])
      end

      it "keeps a linked worktree's config read-only" do
        expect(plant(linked_worktree, repo: ".")).to eq([false, "", true])
      end

      it "keeps a plain checkout's hooks read-only" do
        expect(plant_hook(superproject)).to eq([false, false, true])
      end

      it "keeps a linked worktree's hooks read-only" do
        expect(plant_hook(linked_worktree)).to eq([false, false, true])
      end

      it "keeps a submodule's config read-only from a plain checkout" do
        expect(plant(superproject)).to eq([false, "", true])
      end

      it "keeps a plain checkout's config.worktree read-only" do
        git("git config extensions.worktreeConfig true && git config --worktree core.editor true", superproject)

        expect(plant(superproject, repo: ".", scope: %w[--worktree])).to eq([false, "", true])
      end

      it "keeps a linked worktree's own config.worktree read-only" do
        worktree = File.join(@dir, "wt")
        git("git config extensions.worktreeConfig true && git worktree add -q #{worktree} && " \
            "cd #{worktree} && git config --worktree core.editor true", superproject)

        expect(plant(worktree, repo: ".", scope: %w[--worktree])).to eq([false, "", true])
      end

      it "keeps a submodule's config read-only from a linked worktree" do
        worktree = File.join(@dir, "wt")
        git("git worktree add -q #{worktree} && cd #{worktree} && " \
            "git -c protocol.file.allow=always submodule -q update --init", superproject)

        expect(plant(worktree)).to eq([false, "", true])
      end

      # @return [Array(Boolean, String)] whether the commands all succeeded inside, and what the entry holds on
      #   the host afterwards
      def repoint(dir, entry, script)
        out, = run("#{script}; echo rc=$?", cwd: dir, env: git_env)
        [out[/^rc=(\d+)$/, 1] == "0", File.file?(entry) ? File.read(entry) : :not_a_file]
      end

      it "keeps a plain checkout's .git where it is, so a repo of the box's own cannot take its place" do
        out, = run("mv .git .git-real; echo rc=$?", cwd: superproject, env: git_env)

        expect([out[/^rc=(\d+)$/, 1] == "0", File.exist?(File.join(superproject, ".git-real"))])
          .to eq([false, false])
      end

      it "keeps a linked worktree's .git file pointing where it did" do
        worktree = linked_worktree
        gitfile = File.join(worktree, ".git")
        original = File.read(gitfile)

        expect(repoint(worktree, gitfile, "git init -q planted && echo \"gitdir: $PWD/planted/.git\" > .git"))
          .to eq([false, original])
      end

      it "keeps a linked worktree's .git file from being renamed away" do
        worktree = linked_worktree

        expect(repoint(worktree, File.join(worktree, ".git"), "mv .git .git-real"))
          .to match([false, /gitdir/])
      end

      it "keeps a submodule's gitfile pointing where it did, from a plain checkout" do
        gitfile = File.join(superproject, "s", ".git")
        original = File.read(gitfile)

        expect(repoint(superproject, gitfile, "git init -q planted && echo \"gitdir: $PWD/planted/.git\" > s/.git"))
          .to eq([false, original])
      end

      it "keeps a submodule's gitfile pointing where it did, from a linked worktree" do
        worktree = File.join(@dir, "wt")
        git("git worktree add -q #{worktree} && cd #{worktree} && " \
            "git -c protocol.file.allow=always submodule -q update --init", superproject)
        gitfile = File.join(worktree, "s", ".git")
        original = File.read(gitfile)

        expect(repoint(worktree, gitfile, "git init -q planted && echo \"gitdir: $PWD/planted/.git\" > s/.git"))
          .to eq([false, original])
      end

      describe "a fresh repo with nothing yet at the locked paths" do
        let(:plain) { File.join(@dir, "plain").tap { git("git init -q #{_1}") } }

        def listing(dir)
          Dir.glob("**/*", File::FNM_DOTMATCH, base: dir).sort.to_h do |path|
            full = File.join(dir, path)
            [path, [File.stat(full).mode, File.file?(full) ? File.binread(full) : nil]]
          end
        end

        it "refuses a write under hooks made after the box started" do
          out, = run("echo '#!/bin/sh' > .git/hooks/post-checkout; echo rc=$?", cwd: plain, env: git_env)

          expect(out[/^rc=(\d+)$/, 1]).not_to eq("0")
        end

        it "leaves the host's .git byte for byte as it was, and lain's own guard still accepts the repo" do
          before = listing(File.join(plain, ".git"))
          run("git status; true", cwd: plain, env: git_env)

          expect([listing(File.join(plain, ".git")), Lain::Isolation::Clone::Guard.tampered(plain)])
            .to eq([before, []])
        end
      end

      it "keeps the gitfile of a gitlink in the index but not in .gitmodules pointing where it did" do
        git("git init -q --separate-git-dir=#{File.join(@dir, "evil-git")} evil && cd evil && echo x > f && " \
            "git add f && git commit -qm e && cd .. && git add evil && git commit -qm l", superproject)
        gitfile = File.join(superproject, "evil", ".git")
        original = File.read(gitfile)

        expect(repoint(superproject, gitfile, "git init -q planted && echo \"gitdir: $PWD/planted/.git\" > evil/.git"))
          .to eq([false, original])
      end

      it "keeps a linked worktree's commondir pointing where it did" do
        worktree = linked_worktree
        own = File.read(File.join(worktree, ".git")).delete_prefix("gitdir: ").strip
        original = File.read(File.join(own, "commondir"))
        out, = run("echo \"$PWD/planted/.git\" > #{own}/commondir; echo rc=$?", cwd: worktree, env: git_env)

        expect([out[/^rc=(\d+)$/, 1] == "0", File.read(File.join(own, "commondir"))]).to eq([false, original])
      end

      it "keeps the gitfile of a path .gitmodules lists but the index does not pointing where it did" do
        git("git init -q --separate-git-dir=#{File.join(@dir, "ghost-git")} ghost && " \
            "printf '[submodule \"ghost\"]\\n\\tpath = ghost\\n\\turl = x\\n' >> .gitmodules", superproject)
        gitfile = File.join(superproject, "ghost", ".git")
        original = File.read(gitfile)

        expect(repoint(superproject, gitfile, "git init -q planted && echo \"gitdir: $PWD/planted/.git\" > ghost/.git"))
          .to eq([false, original])
      end

      it "keeps a plain checkout's worktrees dir read-only, so a sibling's admin files cannot be written" do
        sibling = File.join(superproject, ".git", "worktrees", "wt")
        git("git worktree add -q #{File.join(@dir, "wt")}", superproject)
        head = File.read(File.join(sibling, "HEAD"))
        out, = run("echo x > #{sibling}/HEAD; echo rc=$?; touch #{superproject}/.git/worktrees/new; echo new=$?",
                   cwd: superproject, env: git_env)

        expect([out.scan(/^(?:rc|new)=(\d+)$/).flatten.map { _1 == "0" }, File.read(File.join(sibling, "HEAD"))])
          .to eq([[false, false], head])
      end

      it "keeps a linked worktree's own admin dir writable, though the common dir's worktrees is not" do
        worktree = linked_worktree
        own = File.read(File.join(worktree, ".git")).delete_prefix("gitdir: ").strip
        out, = run("touch #{own}/probe; echo own=$?; touch #{File.dirname(own)}/probe; echo sibling=$?",
                   cwd: worktree, env: git_env)

        results = out.scan(/^(own|sibling)=(\d+)$/).to_h.transform_values { _1 == "0" }
        expect([results, File.exist?(File.join(own, "probe"))]).to eq([{ "own" => true, "sibling" => false }, true])
      end

      it "keeps a separate git dir's worktrees read-only, so a sibling's admin files cannot be written" do
        store = File.join(@dir, "store")
        checkout = File.join(@dir, "separate")
        git("git init -q --separate-git-dir #{store} #{checkout} && cd #{checkout} && echo x > f && git add f && " \
            "git commit -qm s && git worktree add -q #{File.join(@dir, "sibling")}")
        sibling_head = File.join(store, "worktrees", "sibling", "HEAD")
        head = File.read(sibling_head)
        out, = run("echo x > #{sibling_head}; echo rc=$?; touch #{store}/probe; echo own=$?",
                   cwd: checkout, env: git_env)

        expect([out.scan(/^(?:rc|own)=(\d+)$/).flatten.map { _1 == "0" }, File.read(sibling_head)])
          .to eq([[false, true], head])
      end

      # Guards the reason .git is bound read-write: a read-only .git refuses git's lock-and-rename writes.
      it "still lets git add, commit and status work in a plain checkout" do
        out, = run("echo y > g && git add g && git -c user.name=a -c user.email=a@b.invalid commit -qm g && " \
                   "git status --short; echo rc=$?", cwd: superproject, env: git_env)

        expect(out).to match(/rc=0$/)
      end
    end
  end

  describe "a linked worktree that lies inside the checkout" do
    let(:git_env) do
      { "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1", "GIT_AUTHOR_NAME" => "a",
        "GIT_AUTHOR_EMAIL" => "a@b.invalid", "GIT_COMMITTER_NAME" => "a", "GIT_COMMITTER_EMAIL" => "a@b.invalid",
        "GIT_INDEX_FILE" => nil, "GIT_DIR" => nil, "GIT_WORK_TREE" => nil }
    end
    let(:box) do
      described_class.new(bwrap: "/usr/bin/bwrap", overlay: false, env: { "HOME" => @dir, "PATH" => "/usr/bin" })
    end
    let(:main) do
      File.join(@dir, "main").tap do |dir|
        git("git init -q #{dir} && cd #{dir} && echo x > f && git add f && git commit -qm s")
      end
    end
    let(:inner) { File.join(main, "tmp", "wt_in") }
    let(:outer) { File.join(@dir, "wt_out") }

    def git(script, dir = @dir)
      out, status = Open3.capture2e(git_env, "sh", "-c", script, chdir: dir)
      raise "#{script}: #{out}" unless status.success?
    end

    def ro_bound?(wrapped, path) = wrapped.argv.each_cons(3).include?(["--ro-bind", path, path])

    before do
      git("git worktree add -q #{inner} && git worktree add -q #{outer} && echo tmp/ > .git/info/exclude", main)
    end

    it "binds the sibling's whole tree read-only, and leaves one outside the checkout to its own rules" do
      wrapped = box.wrap(%w[true], cwd: main, env: {})

      expect([ro_bound?(wrapped, inner), ro_bound?(wrapped, outer)]).to eq([true, false])
    end

    it "is found from the git dir's own list of worktrees, not from where it is named" do
      renamed = File.join(main, "out", "elsewhere")
      git("mkdir out && mv #{inner} #{renamed} && git worktree repair #{renamed}", main)

      expect(ro_bound?(box.wrap(%w[true], cwd: main, env: {}), renamed)).to be(true)
    end

    it "is bound from a linked worktree too, when it lies inside that worktree" do
      nested = File.join(outer, "deeper")
      git("git worktree add -q #{nested}", main)

      expect(ro_bound?(box.wrap(%w[true], cwd: outer, env: {}), nested)).to be(true)
    end

    it "refuses to start the box when the sibling's tree is gone and cannot be bound" do
      FileUtils.rm_rf(inner)

      expect { box.wrap(%w[true], cwd: main, env: {}) }.to raise_error(Lain::Error, /#{Regexp.escape(inner)}.*bound/)
    end

    it "binds what the audit sealed, though a prune ran between the audit and the wrap" do
      box.audited(main) do |git|
        FileUtils.rm_rf(inner)
        git("git worktree prune", main)

        expect(ro_bound?(box.wrap(%w[true], cwd: main, env: {}, git:), inner)).to be(true)
      end
    end

    it "keeps .git/worktrees read-only in the argv when a prune emptied it after the audit" do
      git("git worktree remove --force #{inner} && git worktree remove --force #{outer}", main)
      git("git worktree add -q #{outer}", main)
      admin = File.join(main, ".git", "worktrees")

      box.audited(main) do |sealed|
        FileUtils.rm_rf(outer)
        git("git worktree prune", main)

        expect(ro_bound?(box.wrap(%w[true], cwd: main, env: {}, git: sealed), admin)).to be(true)
      end
    end

    it "does not bind the tree it runs in when the cwd is itself a linked worktree" do
      expect(ro_bound?(box.wrap(%w[true], cwd: outer, env: {}), outer)).to be(false)
    end

    it "finds a worktree whose admin gitdir is a relative path, from any process cwd" do
      git("git -c worktree.useRelativePaths=true worktree add -q tmp/wt_rel", main)
      relative = File.join(main, "tmp", "wt_rel")
      siblings = Dir.chdir("/") { described_class::GitDir.new(root: main).siblings }

      expect(siblings).to include(relative)
    end

    it "finds a worktree recorded under one name of the checkout when the box is given another" do
      spelling = File.join(@dir, "alias")
      File.symlink(main, spelling)

      expect(described_class::GitDir.new(root: spelling).siblings).to include(inner)
    end

    describe "added through a bind mount of the checkout", :seam do
      before do
        unless system("unshare", "-Urm", "true", %i[out err] => File::NULL)
          skip "unshare cannot make a user and mount namespace here"
        end
      end

      it "is found, since the second spelling names the same directory by another path" do
        first = File.join(@dir, "first")
        second = File.join(@dir, "second")
        FileUtils.mkdir_p([first, second])
        git("git init -q #{first}/repo && cd #{first}/repo && echo x > f && git add f && git commit -qm s")
        lib = File.expand_path("../../../lib", __dir__)
        found = "puts Lain::Isolation::HostBox::GitDir.new(root: ARGV[0]).siblings"
        script = "mount --bind #{first} #{second} && cd #{second}/repo && git worktree add -q tmp/wt_bound && " \
                 "#{RbConfig.ruby} -I#{lib} -rlain -e '#{found}' #{first}/repo"
        out, status = Open3.capture2e(git_env, "unshare", "-Urm", "sh", "-c", script)

        expect([status.success?, out.lines.map(&:strip)]).to eq([true, ["#{second}/repo/tmp/wt_bound"]])
      end
    end

    it "names both ways to clear a worktree it cannot bind" do
      FileUtils.rm_rf(inner)

      expect { box.wrap(%w[true], cwd: main, env: {}) }
        .to raise_error(Lain::Error, /git worktree unlock.*git worktree prune/)
    end

    describe "in a real box", :seam do
      subject(:real) { described_class.detect }

      before { skip "bwrap cannot start a user namespace on this box" unless real.confined? }

      def run(script)
        wrapped = real.wrap(["sh", "-c", script], cwd: main, env: git_env.compact)
        Open3.capture2e(wrapped.env, *wrapped.argv, chdir: main)
      end

      it "cannot repoint the sibling's .git file at a git dir of its own making" do
        original = File.read(File.join(inner, ".git"))
        run("cp -r .git tmp/evilgit && git --git-dir=tmp/evilgit config core.fsmonitor 'touch PWNED'; " \
            "echo 'gitdir: #{main}/tmp/evilgit' > tmp/wt_in/.git")

        expect(File.read(File.join(inner, ".git"))).to eq(original)
      end

      it "cannot remove the sibling's tree or write a file into it" do
        run("echo x > tmp/wt_in/planted; rm -rf tmp/wt_in")

        expect([File.exist?(File.join(inner, "f")), File.exist?(File.join(inner, "planted"))]).to eq([true, false])
      end

      it "leaves the sibling readable to git inside the box" do
        out, = run("cd tmp/wt_in && git status --short; echo rc=$?")

        expect(out).to match(/rc=0$/)
      end
    end
  end

  describe ".captured" do
    it "kills a child that outlives the bound and answers a failed capture" do
      out, status = described_class.captured(%w[sleep 30], bound: 0.2)

      expect([out, status.success?]).to match([/timed out after 0.2 s/, false])
    end

    it "leaves the host unconfined when bwrap hangs" do
      Dir.mktmpdir do |dir|
        FileUtils.cp(Lain::Shell::Path.find("true", path: ENV.fetch("PATH")), File.join(dir, "bwrap"))
        hung = ->(*) { described_class.captured(%w[sleep 30], bound: 0.2) }

        expect(described_class.detect(env: { "PATH" => dir }, runner: hung).confined?).to be(false)
      end
    end
  end

  describe "CAPTURE" do
    it "starts the probe child without a secret-shaped name, and with HOME and PATH" do
      names = with_env("LAIN_PLANTED_API_KEY" => "x") do
        described_class::CAPTURE.call(RbConfig.ruby, "-e", "print ENV.keys.join(' ')").first.split
      end

      expect(names).to include("HOME", "PATH")
      expect(names).not_to include("LAIN_PLANTED_API_KEY")
    end
  end
end
