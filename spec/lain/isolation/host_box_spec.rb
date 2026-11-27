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
      File.write(File.join(checkout, ".git"), "gitdir: #{own}\n")
      words = box.wrap(%w[true], cwd: checkout, env: {}).argv
      shared = words.each_cons(3).find_index(["--ro-bind", common, common])

      expect(!shared.nil? && shared < words.each_cons(3).find_index(["--bind", own, own])).to be(true)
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

    it "keeps nested user namespaces, since the suite it runs starts bwrap itself" do
      expect(words(box)).not_to include("--disable-userns")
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
      repo = File.expand_path("../../..", __dir__)
      results = ["bundle exec ruby -e 'require \"lain\"'", "cargo --version"].map do |command|
        out, status = run(command, cwd: repo, writable: [Dir.tmpdir])
        [command, status.success? || out]
      end

      expect(results.to_h.values).to eq([true, true])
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

      # Guards the reason .git is bound read-write: a read-only .git refuses git's lock-and-rename writes.
      it "still lets git add, commit and status work in a plain checkout" do
        out, = run("echo y > g && git add g && git -c user.name=a -c user.email=a@b.invalid commit -qm g && " \
                   "git status --short; echo rc=$?", cwd: superproject, env: git_env)

        expect(out).to match(/rc=0$/)
      end
    end
  end
end
