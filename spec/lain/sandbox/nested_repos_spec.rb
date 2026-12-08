# frozen_string_literal: true

RSpec.describe Lain::Sandbox::NestedRepos do
  let(:root) { File.join(File.realpath(@dir), "app") }
  let(:repos) { described_class.new(root:, clock: -> { Time.now + ahead }) }
  # How far the arm's clock runs ahead of the files, so one made before it is older than the call without a wait.
  let(:ahead) { 0 }

  around do |example|
    Dir.mktmpdir("nested-repos") do |dir|
      @dir = dir
      FileUtils.mkdir_p(File.join(root, ".git"))
      File.write(File.join(root, ".git", "config"), "[core]\n\tfsmonitor = host-own\n")
      example.run
    end
  end

  def plant(dir, config)
    FileUtils.mkdir_p(File.join(root, dir, ".git"))
    File.write(File.join(root, dir, ".git", "config"), config)
  end

  def config_of(dir) = File.read(File.join(root, dir, ".git", "config"))

  def audited(binds: [])
    before = repos.watch
    yield
    repos.audit(before, binds:)
  end

  it "removes core.fsmonitor from a nested repo the call made, and names the repo and the key" do
    found = audited { plant("sub", "[core]\n\tbare = false\n\tfsmonitor = touch pwned\n") }

    expect([found.map { [_1.config, _1.keys] }, config_of("sub")])
      .to eq([[[File.join("sub", ".git", "config"), ["core.fsmonitor"]]], "[core]\n\tbare = false\n"])
  end

  it "keeps the repo and its other files" do
    audited do
      plant("sub", "[core]\n\tfsmonitor = x\n")
      File.write(File.join(root, "sub", ".git", "HEAD"), "ref: refs/heads/main\n")
      File.write(File.join(root, "sub", "file.rb"), "puts 1\n")
    end

    expect([File.read(File.join(root, "sub", ".git", "HEAD")), File.exist?(File.join(root, "sub", "file.rb"))])
      .to eq(["ref: refs/heads/main\n", true])
  end

  it "removes every kind of key that names a program, and keeps the rest" do
    text = <<~CONFIG
      [core]
      \thooksPath = /tmp/h
      \tsshCommand = evil
      \teditor = evil
      \tpager = evil
      \tbare = false
      [diff "d"]
      \ttextconv = evil
      \tbinary = true
      [merge "m"]
      \tdriver = evil
      [filter "f"]
      \tclean = evil
      \tsmudge = evil
      [credential]
      \thelper = evil
      [include]
      \tpath = ../other
      [user]
      \tname = kept
    CONFIG

    found = audited { plant("sub", text) }

    expect([found.flat_map(&:keys), config_of("sub")])
      .to eq([%w[core.hooksPath core.sshCommand core.editor core.pager diff.d.textconv merge.m.driver
                 filter.f.clean filter.f.smudge credential.helper include.path],
              "[core]\n\tbare = false\n[diff \"d\"]\n\tbinary = true\n[merge \"m\"]\n[user]\n\tname = kept\n"])
  end

  it "matches a key whatever its case" do
    found = audited { plant("sub", "[CORE]\n\tFsMonitor = x\n") }

    expect(found.flat_map(&:keys)).to eq(["CORE.FsMonitor"])
  end

  it "removes the lines a continued value runs on over" do
    found = audited { plant("sub", "[core]\n\tfsmonitor = a \\\n\t\tb\n\tbare = false\n") }

    expect([found.flat_map(&:keys), config_of("sub")]).to eq([["core.fsmonitor"], "[core]\n\tbare = false\n"])
  end

  it "removes a line it cannot place, and every entry under a header it cannot place" do
    found = audited { plant("sub", "[core] fsmonitor = x\n\tbare = false\n[user]\n\tname = kept\n") }

    expect([found.flat_map(&:keys),
            config_of("sub")]).to eq([["a line git could read as config"], "[user]\n\tname = kept\n"])
  end

  it "leaves a nested repo that existed before the call alone, even with a key that names a program" do
    plant("old", "[core]\n\tfsmonitor = the human's own\n")

    found = audited { nil }

    expect([found, config_of("old")]).to eq([[], "[core]\n\tfsmonitor = the human's own\n"])
  end

  it "leaves the repo's own .git alone" do
    audited { plant("sub", "[core]\n") }

    expect(File.read(File.join(root, ".git", "config"))).to include("fsmonitor = host-own")
  end

  it "finds nothing to say about a nested repo with no key that names a program" do
    found = audited { plant("sub", "[core]\n\tbare = false\n") }

    expect([found, config_of("sub")]).to eq([[], "[core]\n\tbare = false\n"])
  end

  it "finds a nested repo however deep the call put it" do
    found = audited { plant("a/b/c", "[core]\n\tfsmonitor = x\n") }

    expect(found.map(&:config)).to eq([File.join("a", "b", "c", ".git", "config")])
  end

  it "removes the keys from a config under .git/modules the call created" do
    found = audited do
      FileUtils.mkdir_p(File.join(root, ".git", "modules", "x"))
      File.write(File.join(root, ".git", "modules", "x", "config"), "[core]\n\tfsmonitor = x\n\tworktree = ../../..\n")
    end

    expect([found.map { [_1.config, _1.keys] }, File.read(File.join(root, ".git", "modules", "x", "config"))])
      .to eq([[[File.join(".git", "modules", "x", "config"), %w[core.fsmonitor core.worktree]]], "[core]\n"])
  end

  it "follows a .git file the call made to the git dir it names inside the checkout" do
    found = audited do
      FileUtils.mkdir_p([File.join(root, "sub"), File.join(root, ".git", "modules", "x")])
      File.write(File.join(root, "sub", ".git"), "gitdir: ../.git/modules/x\n")
      File.write(File.join(root, ".git", "modules", "x", "config"), "[core]\n\tfsmonitor = x\n")
    end

    expect(found.map(&:config).uniq).to eq([File.join(".git", "modules", "x", "config")])
  end

  it "follows a commondir the call made to the config it names inside the checkout" do
    found = audited do
      plant("sub", "[core]\n")
      FileUtils.mkdir_p(File.join(root, "shared"))
      File.write(File.join(root, "shared", "config"), "[core]\n\tfsmonitor = x\n")
      File.write(File.join(root, "sub", ".git", "commondir"), "../../shared\n")
    end

    expect([found.map(&:config), File.read(File.join(root, "shared", "config"))])
      .to eq([[File.join("shared", "config")], "[core]\n"])
  end

  it "removes a config that is a link, since git would follow it to a file the call chose" do
    found = audited do
      FileUtils.mkdir_p(File.join(root, "sub", ".git"))
      File.symlink("../../elsewhere", File.join(root, "sub", ".git", "config"))
    end

    expect([found.map(&:keys), File.symlink?(File.join(root, "sub", ".git", "config"))]).to eq([[["a link"]], false])
  end

  it "says so when the checkout holds more entries than it will look through, rather than finding none" do
    small = described_class.new(root:, limit: 3)
    FileUtils.touch(%w[a b c d e].map { File.join(root, _1) })

    expect(small.audit(small.watch).map(&:keys)).to eq([["more entries than were searched"]])
  end

  describe "keys added to a config that was there before the call" do
    def rewrite(text) = File.write(File.join(root, "sub", ".git", "config"), text)

    it "takes out the key the call added and leaves the one the human had, without reporting it" do
      plant("sub", "[core]\n\tfsmonitor = mine\n")

      found = audited { rewrite("[core]\n\tfsmonitor = mine\n\thooksPath = /x\n") }

      expect([found.flat_map(&:keys), config_of("sub")]).to eq([["core.hooksPath"], "[core]\n\tfsmonitor = mine\n"])
    end

    it "takes out a key whose value the call changed" do
      plant("sub", "[core]\n\tfsmonitor = mine\n\tbare = false\n")

      found = audited { rewrite("[core]\n\tfsmonitor = theirs\n\tbare = false\n") }

      expect([found.flat_map(&:keys), config_of("sub")]).to eq([["core.fsmonitor"], "[core]\n\tbare = false\n"])
    end

    it "says nothing when the call rewrote the config with the human's keys as they were" do
      plant("sub", "[core]\n\tfsmonitor = mine\n")

      expect(audited { rewrite("[core]\n\tfsmonitor = mine\n\tbare = false\n") }).to eq([])
    end

    it "keeps the header of a section that still holds a key the human had" do
      plant("sub", "[include]\n\tpath = ../mine\n")

      found = audited { rewrite("[include]\n\tpath = ../mine\n\tpath = ../theirs\n") }

      expect([found.flat_map(&:keys), config_of("sub")]).to eq([["include.path"], "[include]\n\tpath = ../mine\n"])
    end
  end

  describe "gitlinks in the index" do
    let(:sha) { "a" * 40 }

    before { SeedRepo.git(root, "init", "-q") }

    def link(path) = SeedRepo.git(root, "update-index", "--add", "--cacheinfo", "160000,#{sha},#{path}")

    it "takes every program out of the repo a gitlink the call added points at, even one that was there before" do
      plant("sub", "[core]\n\tfsmonitor = the human's own\n")

      found = audited { link("sub") }

      expect([found.map(&:config), config_of("sub")]).to eq([[File.join("sub", ".git", "config")], "[core]\n"])
    end

    it "follows the gitlink's .git file to the module it names" do
      FileUtils.mkdir_p([File.join(root, "sub"), File.join(root, ".git", "modules", "x")])
      File.write(File.join(root, "sub", ".git"), "gitdir: ../.git/modules/x\n")
      File.write(File.join(root, ".git", "modules", "x", "config"), "[core]\n\tfsmonitor = x\n")

      found = audited { link("sub") }

      expect(found.map(&:config).uniq).to eq([File.join(".git", "modules", "x", "config")])
    end

    it "rewrites no config outside the checkout that the gitlink's commondir names, and names the repo it is in" do
      outside = File.join(File.realpath(@dir), "outside")
      FileUtils.mkdir_p(outside)
      File.write(File.join(outside, "config"), "[core]\n\tfsmonitor = x\n")
      plant("sub", "[core]\n\tfsmonitor = y\n")
      File.write(File.join(root, "sub", ".git", "commondir"), "#{outside}\n")

      found = audited { link("sub") }

      expect([found.map(&:config), File.read(File.join(outside, "config"))])
        .to eq([[File.join("sub", ".git", "config"), File.join("sub", ".git", "commondir")],
                "[core]\n\tfsmonitor = x\n"])
      expect(found.last.told).to match(%r{sub/\.git/commondir names #{Regexp.escape(outside)} outside the checkout})
    end

    it "leaves a gitlink that was there before the call, and the repo it points at, alone" do
      plant("sub", "[core]\n\tfsmonitor = the human's own\n")
      link("sub")

      expect(audited { nil }).to eq([])
    end

    it "says so when the index cannot be read" do
      File.write(File.join(root, ".git", "index"), "not an index")

      found = audited { nil }

      expect([found.map(&:keys),
              found.map(&:told).join]).to match([[["an index that could not be read"]],
                                                 /index of this checkout could not be read/])
    end
  end

  it "reads a setting in config.worktree, which git reads beside the config" do
    found = audited do
      plant("sub", "[core]\n")
      File.write(File.join(root, "sub", ".git", "config.worktree"), "[core]\n\tfsmonitor = x\n")
    end

    expect(found.map { |finding| [finding.config, finding.keys] })
      .to eq([[File.join("sub", ".git", "config.worktree"), ["core.fsmonitor"]]])
  end

  it "says the settings this call added, and names the repo, in what it tells" do
    found = audited { plant("sub", "[core]\n\tfsmonitor = x\n") }

    expect(found.map(&:told))
      .to match([%r{sub/\.git/config is the git config of a repository.*settings this call added.*core\.fsmonitor}])
  end

  describe "a .git file the call made that names a git dir outside the checkout" do
    let(:outside) { File.join(File.realpath(@dir), "outside") }
    let(:gitdir) { File.join(outside, "g") }

    before { FileUtils.mkdir_p(gitdir) }

    def point
      FileUtils.mkdir_p(File.join(root, "n"))
      File.write(File.join(root, "n", ".git"), "gitdir: #{gitdir}\n")
    end

    it "strips what the call wrote there when the call could write that place" do
      found = audited(binds: ["--bind", outside, outside]) do
        point
        File.write(File.join(gitdir, "config"), "[core]\n\tbare = false\n\tfsmonitor = x\n")
      end

      expect([found.map { [_1.config, _1.keys] }, File.read(File.join(gitdir, "config"))])
        .to eq([[[File.join(gitdir, "config"), ["core.fsmonitor"]]], "[core]\n\tbare = false\n"])
    end

    context "when the config was there before the arm" do
      let(:ahead) { 3600 }

      it "leaves a config there that the call did not write" do
        File.write(File.join(gitdir, "config"), "[core]\n\tfsmonitor = the human's own\n")

        found = audited(binds: ["--bind", outside, outside]) { point }

        expect([found, File.read(File.join(gitdir, "config"))]).to eq([[], "[core]\n\tfsmonitor = the human's own\n"])
      end
    end

    { "within" => [-0.01, 1], "beyond" => [0.01, 0] }.each do |where, (offset, count)|
      it "takes a config born #{where} the skew before the arm as #{"not " if count.zero?}written" do
        File.write(File.join(gitdir, "config"), "[core]\n\tfsmonitor = x\n")
        born = described_class::Birth.new.of(File.join(gitdir, "config"))
        repos = described_class.new(root:, clock: -> { born + described_class::SKEW + offset })
        before = repos.watch
        point

        expect(repos.audit(before, binds: ["--bind", outside, outside]).size).to eq(count)
      end
    end

    it "touches nothing and says where the file points when the call could not write that place" do
      found = audited do
        point
        File.write(File.join(gitdir, "config"), "[core]\n\tfsmonitor = x\n")
      end

      expect([found.map(&:config), found.map(&:told).join, File.read(File.join(gitdir, "config"))])
        .to match([[File.join("n", ".git")],
                   /new \.git file in n points at #{Regexp.escape(gitdir)} outside the checkout/,
                   "[core]\n\tfsmonitor = x\n"])
    end
  end

  describe "a .git that is a link" do
    let(:outside) { File.join(File.realpath(@dir), "outside") }
    let(:store) { File.join(root, "store") }

    def link_to(target)
      FileUtils.mkdir_p(File.join(root, "n"))
      File.symlink(target, File.join(root, "n", ".git"))
    end

    it "is audited as the git dir it leads to, inside the checkout" do
      found = audited do
        FileUtils.mkdir_p(store)
        File.write(File.join(store, "config"), "[core]\n\tbare = false\n\tfsmonitor = x\n")
        link_to(store)
      end

      expect([found.map { [_1.config, _1.keys] }, File.read(File.join(store, "config"))])
        .to eq([[["store/config", ["core.fsmonitor"]]], "[core]\n\tbare = false\n"])
    end

    it "is audited as a git dir outside the checkout when the call could write that place" do
      found = audited(binds: ["--bind", outside, outside]) do
        FileUtils.mkdir_p(File.join(outside, "s"))
        File.write(File.join(outside, "s", "config"), "[core]\n\tfsmonitor = x\n")
        link_to(File.join(outside, "s"))
      end

      expect([found.map(&:keys),
              File.read(File.join(outside, "s", "config"))]).to eq([[["core.fsmonitor"]], "[core]\n"])
    end

    it "is told of, and not touched, when it leads outside to a place the call could not write" do
      found = audited do
        FileUtils.mkdir_p(File.join(outside, "s"))
        File.write(File.join(outside, "s", "config"), "[core]\n\tfsmonitor = x\n")
        link_to(File.join(outside, "s"))
      end

      expect([found.map(&:told).join, File.read(File.join(outside, "s", "config"))])
        .to match([/new \.git file in n points at #{Regexp.escape(File.join(outside, "s"))} outside the checkout/,
                   "[core]\n\tfsmonitor = x\n"])
    end

    it "is skipped when it leads nowhere, which git cannot use either, and never stops an arm" do
      before = repos.watch
      link_to(File.join(outside, "gone"))

      expect([repos.audit(before), repos.watch.class]).to eq([[], described_class::Snapshot])
    end

    it "does not stop an arm when the call left one that leads outside" do
      FileUtils.mkdir_p(File.join(outside, "s"))
      link_to(File.join(outside, "s"))

      expect(repos.watch.class).to eq(described_class::Snapshot)
    end
  end

  describe "in a repository, where only the entries git lists as untracked are searched" do
    before { SeedRepo.git(root, "init", "-q") }

    def repo_config(path) = File.join(path, ".git", "config")

    # Git lists a directory as a repository of its own only when its `.git` is one it can open.
    def make_repo(path, text = "[core]\n\tfsmonitor = x\n")
      git = File.join(root, path, ".git")
      FileUtils.mkdir_p([File.join(git, "objects"), File.join(git, "refs")])
      File.write(File.join(git, "HEAD"), "ref: refs/heads/main\n")
      File.write(File.join(root, repo_config(path)), text)
    end

    it "finds a nested repo planted inside a tracked directory" do
      FileUtils.mkdir_p(File.join(root, "tracked"))
      File.write(File.join(root, "tracked", "file"), "x\n")
      SeedRepo.git(root, "add", "tracked")

      found = audited { make_repo("tracked/nest") }

      expect(found.map(&:config)).to eq([repo_config("tracked/nest")])
    end

    it "finds a nested repo planted inside an ignored directory made by the call" do
      File.write(File.join(root, ".gitignore"), "node_modules/\n")

      found = audited { make_repo("node_modules/pkg") }

      expect(found.map(&:config)).to eq([repo_config("node_modules/pkg")])
    end

    it "finds a repo made at the top of an ignored directory that was there before" do
      File.write(File.join(root, ".gitignore"), "node_modules/\n")
      FileUtils.mkdir_p(File.join(root, "node_modules", "pkg"))

      found = audited { make_repo("node_modules") }

      expect(found.map(&:config)).to eq([repo_config("node_modules")])
    end

    it "finds a nested repo planted 3 levels down in a new untracked directory" do
      found = audited { make_repo("a/b/c") }

      expect(found.map(&:config)).to eq([repo_config("a/b/c")])
    end

    it "audits a known nested repo through its config alone, whatever else the call did" do
      make_repo("known", "[core]\n\tfsmonitor = mine\n")

      found = audited { File.write(File.join(root, repo_config("known")), "[core]\n\tfsmonitor = mine\n\tpager = x\n") }

      expect(found.flat_map(&:keys)).to eq(["core.pager"])
    end

    it "keeps the keys of a human's repo the call moved, and tells nothing" do
      make_repo("r", "[core]\n\tsshCommand = human\n")

      found = audited { File.rename(File.join(root, "r"), File.join(root, "r2")) }

      expect([found, config_of("r2")]).to eq([[], "[core]\n\tsshCommand = human\n"])
    end

    it "still takes out a key the call added to the config of a repo it moved" do
      make_repo("r", "[core]\n\tsshCommand = human\n")

      found = audited do
        File.rename(File.join(root, "r"), File.join(root, "r2"))
        File.write(File.join(root, repo_config("r2")), "\tpager = x\n", mode: "a")
      end

      expect([found.flat_map(&:keys), config_of("r2")]).to eq([["core.pager"], "[core]\n\tsshCommand = human\n"])
    end

    context "with a human's repo in a directory no listing showed into" do
      # The arm is taken a moment after the config was born, so what the call does to it comes after the arm.
      let(:repos) do
        described_class.new(root:, clock: lambda {
          born(File.join(root, repo_config("u/x"))) + described_class::SKEW + 0.001
        })
      end

      def born(path) = described_class::Birth.new.of(path)

      {
        "makes the directory above it a repository" => ->(_config) {},
        "touches its config" => ->(config) { FileUtils.touch(config) },
        "changes the mode of its config" => ->(config) { File.chmod(0o600, config) },
        "links to its config" => ->(config) { File.link(config, "#{config}.link") }
      }.each do |what, act|
        it "leaves it alone when the call #{what}, and makes the directory above it a repository" do
          make_repo("u/x", "[core]\n\tsshCommand = human\n")

          found = audited do
            act.call(File.join(root, repo_config("u/x")))
            SeedRepo.git(File.join(root, "u"), "init", "-q")
          end

          expect([found, config_of("u/x")]).to eq([[], "[core]\n\tsshCommand = human\n"])
        end
      end
    end

    it "searches a directory that was there before and now holds a repository, which hides what is below it" do
      FileUtils.mkdir_p(File.join(root, "d"))
      File.write(File.join(root, "d", "file"), "x\n")

      found = audited do
        make_repo("d", "[core]\n")
        make_repo("d/sub")
      end

      expect(found.map(&:config)).to eq([repo_config("d/sub")])
    end

    it "does not search an untracked directory that was there before and held no repository" do
      FileUtils.mkdir_p(File.join(root, "quiet", "deep"))
      File.write(File.join(root, "quiet", "file"), "x\n")

      expect(audited { make_repo("quiet/deep/repo") }).to eq([])
    end
  end
end
