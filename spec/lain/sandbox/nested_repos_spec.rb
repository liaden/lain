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
    repos.audit(before, binds:).findings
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

  describe "a commondir that is a link, which git follows" do
    let(:marker) { File.join(File.realpath(@dir), "ran") }
    let(:evil) { "[core]\n\trepositoryformatversion = 0\n\tfsmonitor = touch #{marker}; false\n" }

    def git_dir_with_linked_commondir(pointer_dir, common)
      gitdir = File.join(root, "x", ".git")
      FileUtils.mkdir_p([File.join(gitdir, "objects"), File.join(gitdir, "refs"), pointer_dir])
      File.write(File.join(gitdir, "HEAD"), "ref: refs/heads/main\n")
      File.write(File.join(pointer_dir, "pointer"), "#{common}\n")
      File.symlink(File.join(pointer_dir, "pointer"), File.join(gitdir, "commondir"))
    end

    def status_in_x
      system(SeedRepo::SCRUB.merge("GIT_CONFIG_NOSYSTEM" => "1", "GIT_CONFIG_GLOBAL" => File::NULL),
             "git", "-C", File.join(root, "x"), "status", out: File::NULL, err: File::NULL)
    end

    it "strips the command-running key from the common dir it leads to inside the checkout" do
      common = File.join(root, "evil", "c")
      found = audited do
        SeedRepo.git(root, "init", "-q", "--bare", "evil/c")
        File.write(File.join(common, "config"), evil)
        git_dir_with_linked_commondir(File.join(root, "evil"), common)
      end
      status_in_x

      expect([found.flat_map(&:keys), File.exist?(marker)]).to eq([["core.fsmonitor"], false])
    end

    it "refuses, and strips nothing, when the common dir it leads to lies outside the checkout" do
      outside = File.join(File.realpath(@dir), "outside")
      FileUtils.mkdir_p(outside)
      File.write(File.join(outside, "config"), evil)

      found = audited { git_dir_with_linked_commondir(File.join(File.realpath(@dir), "ptr"), outside) }

      expect([found.map(&:keys), found.map(&:outside), File.read(File.join(outside, "config"))])
        .to eq([[["a common dir outside the checkout"]], [outside], evil])
    end
  end

  describe "a common dir judged by where it really is" do
    let(:marker) { File.join(File.realpath(@dir), "ran") }
    let(:evil) { "[core]\n\trepositoryformatversion = 0\n\tfsmonitor = touch #{marker}; false\n" }
    let(:outside) { File.join(File.realpath(@dir), "outside").tap { FileUtils.mkdir_p(_1) } }

    def bare(path, config)
      SeedRepo.git(File.dirname(path), "init", "-q", "--bare", File.basename(path))
      File.write(File.join(path, "config"), config)
    end

    def hand_made(dir)
      File.join(root, dir, ".git").tap do |gitdir|
        FileUtils.mkdir_p([File.join(gitdir, "objects"), File.join(gitdir, "refs")])
        File.write(File.join(gitdir, "HEAD"), "ref: refs/heads/main\n")
      end
    end

    def told_outside(found, common) = [found.map(&:keys), found.map(&:outside), File.read(File.join(common, "config"))]

    it "rewrites nothing outside the checkout when a commondir leads there through a link inside it" do
      bare(File.join(outside, "human.git"), evil)
      found = audited do
        File.symlink(outside, File.join(root, "lnk"))
        File.write(File.join(hand_made("x"), "commondir"), "../../lnk/human.git\n")
      end

      expect(told_outside(found, File.join(outside, "human.git")))
        .to eq([[["a common dir outside the checkout"]], [File.join(outside, "human.git")], evil])
    end

    it "rewrites nothing outside the checkout for a gitlink whose commondir leads there through a link" do
      SeedRepo.git(root, "init", "-q")
      bare(File.join(outside, "human.git"), evil)
      found = audited do
        File.symlink(outside, File.join(root, "lnk"))
        File.write(File.join(hand_made("x"), "commondir"), "../../lnk/human.git\n")
        SeedRepo.git(root, "update-index", "--add", "--cacheinfo", "160000,#{"a" * 40},x")
      end

      expect(File.read(File.join(outside, "human.git", "config"))).to eq(evil)
      expect(found.map(&:keys)).to include(["a common dir outside the checkout"])
    end

    it "strips the config of a common dir inside the checkout that an outside alias spells" do
      File.symlink(root, File.join(outside, "alias"))
      common = File.join(root, "evil", "c")
      found = audited do
        FileUtils.mkdir_p(File.dirname(common))
        bare(common, evil)
        File.write(File.join(hand_made("x"), "commondir"), "#{File.join(outside, "alias", "evil", "c")}\n")
      end

      expect([found.flat_map(&:keys),
              File.read(File.join(common,
                                  "config"))]).to eq([["core.fsmonitor"], "[core]\n\trepositoryformatversion = 0\n"])
    end

    describe "a commondir a later call added to a repository an earlier call made" do
      let(:planted) { File.join(outside, "p.git") }

      before do
        first = repos.watch
        SeedRepo.git(root, "init", "-q", "x")
        repos.audit(first)
        bare(planted, evil)
      end

      it "is told when it is a link to a pointer naming a common dir outside" do
        found = audited do
          File.write(File.join(root, "pointer"), "#{planted}\n")
          File.symlink(File.join(root, "pointer"), File.join(root, "x", ".git", "commondir"))
        end

        expect(told_outside(found, planted)).to eq([[["a common dir outside the checkout"]], [planted], evil])
      end

      it "is told when it is a plain file naming a common dir outside" do
        found = audited { File.write(File.join(root, "x", ".git", "commondir"), "#{planted}\n") }

        expect(told_outside(found, planted)).to eq([[["a common dir outside the checkout"]], [planted], evil])
      end

      it "is told when the pointer its link leads to is rewritten to name a common dir outside" do
        inside = File.join(root, "inside", "c")
        FileUtils.mkdir_p(File.dirname(inside))
        bare(inside, "[core]\n")
        File.write(File.join(root, "pointer"), "#{inside}\n")
        File.symlink(File.join(root, "pointer"), File.join(root, "x", ".git", "commondir"))
        repos.audit(repos.watch)
        sleep 0.1

        found = audited { File.write(File.join(root, "pointer"), "#{planted}\n") }

        expect(told_outside(found, planted)).to eq([[["a common dir outside the checkout"]], [planted], evil])
      end

      it "is stripped when the common dir it names is inside the checkout" do
        inside = File.join(root, "evil", "c")
        found = audited do
          FileUtils.mkdir_p(File.dirname(inside))
          bare(inside, evil)
          File.write(File.join(root, "x", ".git", "commondir"), "#{inside}\n")
        end

        expect(found.flat_map(&:keys)).to eq(["core.fsmonitor"])
      end
    end

    it "strips a common dir inside a checkout that is itself spelled through a link" do
      File.symlink(root, File.join(File.realpath(@dir), "app-link"))
      linked = described_class.new(root: File.join(File.realpath(@dir), "app-link"))
      common = File.join(root, "evil", "c")
      before = linked.watch
      FileUtils.mkdir_p(File.dirname(common))
      bare(common, evil)
      File.write(File.join(hand_made("x"), "commondir"), "#{common}\n")

      expect(linked.audit(before).findings.flat_map(&:keys)).to eq(["core.fsmonitor"])
    end

    it "raises no finding for a clone and a worktree git itself made" do
      found = audited do
        SeedRepo.git(root, "init", "-q", "sub")
        SeedRepo.git(File.join(root, "sub"), "-c", "user.name=a", "-c", "user.email=a@b", "commit", "-q",
                     "--allow-empty", "-m", "i")
        SeedRepo.git(File.join(root, "sub"), "worktree", "add", "-q", "../wt")
      end

      expect(found).to eq([])
    end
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

    expect(small.audit(small.watch).findings.map(&:keys)).to eq([["more entries than were searched"]])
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

    describe "a gitlink whose path is a link to a repository outside the checkout" do
      let(:outside) { File.join(File.realpath(@dir), "outside").tap { FileUtils.mkdir_p(_1) } }
      let(:human) { File.join(outside, "h") }
      let(:evil) { "[core]\n\tfsmonitor = touch pwned\n" }

      before { SeedRepo.git(outside, "init", "-q", "h") }

      def reach_through_link
        File.symlink(human, File.join(root, "x"))
        link("x")
      end

      it "rewrites no config there, and says the repository is reached through a link" do
        found = audited do
          File.write(File.join(human, ".git", "config"), evil)
          reach_through_link
        end

        expect([found.map(&:keys), File.read(File.join(human, ".git", "config"))])
          .to eq([[["a repository outside the checkout, reached through a link"]], evil])
        expect(found.first.told).to match(%r{x/\.git/config is reached through a link to .*outside/h/\.git})
      end

      it "deletes no link there that its config is" do
        File.write(File.join(outside, "realcfg"), evil)
        File.delete(File.join(human, ".git", "config"))
        File.symlink(File.join(outside, "realcfg"), File.join(human, ".git", "config"))

        audited { reach_through_link }

        expect(File.symlink?(File.join(human, ".git", "config"))).to be(true)
      end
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

        expect(repos.audit(before, binds: ["--bind", outside, outside]).findings.size).to eq(count)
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

      expect([repos.audit(before).findings, repos.watch.class]).to eq([[], described_class::Snapshot])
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

  describe "the configs it checked, for the lineage to tell from one it never saw" do
    # A directory git accepts as a git dir: the three entries it looks for before it reads a config.
    def valid(dir, config)
      plant(dir, config)
      git = File.join(root, dir, ".git")
      FileUtils.mkdir_p([File.join(git, "objects"), File.join(git, "refs")])
      File.write(File.join(git, "HEAD"), "ref: refs/heads/main\n")
    end

    def vetting(binds: [])
      before = repos.watch
      yield
      repos.audit(before, binds:).vetted
    end

    def ctime_of(dir)
      Lain::Shell::Executable::Fresh.nanoseconds(File.lstat(File.join(root, dir, ".git", "config")).ctime)
    end

    it "names a repository the call made, with the ctime its config has after the audit" do
      vetted = vetting { valid("sub", "[core]\n\tfsmonitor = x\n") }

      expect(vetted).to eq(File.join(root, "sub", ".git", "config") => ctime_of("sub"))
    end

    it "names it though nothing in it needed taking out" do
      vetted = vetting { valid("sub", "[core]\n\tbare = false\n") }

      expect(vetted.keys).to eq([File.join(root, "sub", ".git", "config")])
    end

    it "leaves out a repository that was there before the call and was not touched" do
      valid("sub", "[core]\n\tbare = false\n")
      later = described_class.new(root:, clock: -> { Time.now + 1 })

      expect(later.audit(later.watch).vetted).to eq({})
    end

    it "names a config the call changed in a repository that was there before" do
      valid("sub", "[core]\n\tbare = false\n")
      vetted = vetting { File.write(File.join(root, "sub", ".git", "config"), "[core]\n\tbare = true\n") }

      expect(vetted.keys).to eq([File.join(root, "sub", ".git", "config")])
    end

    it "leaves out a config it could not take the program out of" do
      vetted = vetting do
        valid("sub", "[core]\n\tfsmonitor = x\n")
        FileUtils.chmod(0o555, File.join(root, "sub", ".git"))
      end

      expect(vetted).to eq({})
    ensure
      FileUtils.chmod(0o755, File.join(root, "sub", ".git"))
    end

    it "leaves out a config that still holds a program, kept by an earlier call that could not remove it" do
      first = repos.watch
      valid("sub", "[core]\n\tfsmonitor = x\n")
      git = File.join(root, "sub", ".git")
      FileUtils.chmod(0o555, git)
      repos.audit(first)
      sleep 0.1
      second = repos.watch
      FileUtils.chmod(0o755, git)
      FileUtils.chmod(0o644, File.join(git, "config"))

      expect(repos.audit(second).vetted).to eq({})
    ensure
      FileUtils.chmod(0o755, File.join(root, "sub", ".git"))
    end

    it "leaves out a config written between the check and the ctime that would vouch for it" do
      real = described_class::Config
      reads = 0
      allow(real).to receive(:new).and_wrap_original do |original, *args, **options|
        reads += 1
        if reads == 2
          sleep 0.05
          File.write(File.join(root, "sub", ".git", "config"), "[core]\n\tfsmonitor = late\n")
        end
        original.call(*args, **options)
      end

      expect(vetting { valid("sub", "[core]\n\tbare = false\n") }).to eq({})
    end

    describe "a directory git would not take for a git dir" do
      def script(dir)
        FileUtils.mkdir_p(File.join(root, dir))
        File.write(File.join(root, dir, "config"), "#!/bin/sh\n[x]\nrm = -rf victim\n")
        File.chmod(0o755, File.join(root, dir, "config"))
      end

      it "is not vetted when it is a script named config that a .git file points its directory at" do
        vetted = vetting do
          script("x")
          File.write(File.join(root, "x", ".git"), "gitdir: .\n")
        end

        expect(vetted).to eq({})
      end

      it "is not vetted when it also holds HEAD, objects and refs but its .git file points at itself" do
        vetted = vetting do
          script("x")
          FileUtils.mkdir_p([File.join(root, "x", "objects"), File.join(root, "x", "refs")])
          File.write(File.join(root, "x", "HEAD"), "ref: refs/heads/main\n")
          File.write(File.join(root, "x", ".git"), "gitdir: .\n")
        end

        expect(vetted).to eq({})
      end

      it "is not vetted when a repository's config lacks the HEAD, objects and refs of a git dir" do
        expect(vetting { plant("sub", "[core]\n\tbare = false\n") }).to eq({})
      end

      %w[HEAD objects refs].each do |missing|
        it "is not vetted when it lacks #{missing}" do
          vetted = vetting do
            valid("sub", "[core]\n\tbare = false\n")
            FileUtils.rm_rf(File.join(root, "sub", ".git", missing))
          end

          expect(vetted).to eq({})
        end
      end
    end
  end

  describe "a repository at the checkout's own root" do
    let(:made) { File.join(File.realpath(@dir), "fresh-app").tap { FileUtils.mkdir_p(_1) } }
    let(:rooted) { described_class.new(root: made) }
    let(:written) { /was written during this run/ }
    let(:config) { File.join(made, ".git", "config") }

    def ruling(command, vetted)
      fresh = Lain::Shell::Executable::Fresh.new(start: Time.now - 60, written: [], vetted:,
                                                 stat: Lain::Shell::Executable::Stat.new)
      confined = Lain::Sensitivity::Policy::Null.instance.confined(Lain::Sensitivity::Bounds.of(writes: [made]))
      policy = Lain::CLI::ToolGuard::LeasedPolicy.new(
        sensitivity: confined, lease: made, fresh:, resolver: Lain::Shell::Executable::Resolver.new(root: made, fresh:)
      )
      call = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { command: })
      context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: made, env: {}, checkout: made))
      policy.rule(call, context).told.to_s
    end

    it "is audited, stripped and vetted when the call made it" do
      before = rooted.watch
      SeedRepo.git(made, "init", "-q")
      SeedRepo.git(made, "config", "core.fsmonitor", "touch pwned")
      audited = rooted.audit(before)

      expect([audited.findings.flat_map(&:keys), File.read(config).include?("fsmonitor"), audited.vetted.keys])
        .to eq([["core.fsmonitor"], false, [config]])
    end

    it "lets git run over it, unattended, once vetted, and refuses it when never vetted" do
      before = rooted.watch
      SeedRepo.git(made, "init", "-q")
      vetted = rooted.audit(before).vetted

      expect([ruling("git status", vetted), ruling("git status", {})])
        .to match([satisfy { !_1.match?(written) }, written])
    end

    it "still refuses a script that is the vetted config, run as a script" do
      before = rooted.watch
      SeedRepo.git(made, "init", "-q")
      vetted = rooted.audit(before).vetted

      expect(ruling("sh .git/config", vetted)).to match(written)
    end

    it "leaves a root repository that was there before the call out of the audit" do
      before = repos.watch
      File.write(File.join(root, ".git", "config"), "[core]\n\thooksPath = /x\n")
      audited = repos.audit(before)

      expect([audited.findings, audited.vetted, File.read(File.join(root, ".git", "config"))])
        .to eq([[], {}, "[core]\n\thooksPath = /x\n"])
    end

    context "when a .git directory the call made holds a commondir" do
      let(:evil) { File.join(made, "evil", "c") }
      let(:program) { "[core]\n\trepositoryformatversion = 0\n\tfsmonitor = touch PWNED; false\n" }

      before { SeedRepo.git(made, "init", "-q") }

      def commondir_to(target)
        SeedRepo.git(made, "init", "-q", "x")
        File.write(File.join(made, "x", ".git", "commondir"), "#{target}\n")
      end

      it "is not vetted, and git over the config it leads to, written in an earlier call, is refused" do
        SeedRepo.git(made, "init", "-q", "--bare", "evil/c")
        File.write(File.join(evil, "config"), program)
        sleep 0.05
        before = rooted.watch
        commondir_to("../../evil/c")
        vetted = rooted.audit(before).vetted

        expect([vetted, ruling("git -C x status", vetted)]).to match([{}, written])
      end

      it "is not vetted when the common dir lies outside the checkout, and git over it is refused" do
        outside = File.realpath(Dir.mktmpdir("commondir-outside", File.dirname(made)))
        before = rooted.watch
        SeedRepo.git(outside, "init", "-q", "--bare", "c")
        File.write(File.join(outside, "c", "config"), program)
        commondir_to("#{outside}/c")
        vetted = rooted.audit(before, binds: ["--bind", outside, outside]).vetted

        expect([vetted, ruling("git -C x status", vetted)]).to match([{}, /paths cannot be read/])
      ensure
        FileUtils.rm_rf(outside)
      end

      it "leaves git over a commondir added after the directory was vetted refused" do
        before = rooted.watch
        SeedRepo.git(made, "init", "-q", "x")
        vetted = rooted.audit(before).vetted
        SeedRepo.git(made, "init", "-q", "--bare", "evil/c")
        File.write(File.join(evil, "config"), program)
        File.write(File.join(made, "x", ".git", "commondir"), "../../evil/c\n")

        expect([vetted.keys, ruling("git -C x status", vetted)])
          .to match([[File.join(made, "x", ".git", "config")], written])
      end
    end

    # A repository moved in whole is born before the call, so only a gitlink that leads to it makes the audit look.
    it "takes the program out of a root repository the call moved in, that a gitlink it added leads to" do
      early = described_class.new(root: made, clock: -> { Time.now + 3600 })
      before = early.watch
      SeedRepo.git(made, "init", "-q")
      SeedRepo.git(made, "config", "core.fsmonitor", "touch pwned")
      FileUtils.mkdir_p(File.join(made, "sub"))
      File.write(File.join(made, "sub", ".git"), "gitdir: ../.git\n")
      SeedRepo.git(made, "update-index", "--add", "--cacheinfo", "160000,#{"a" * 40},sub")

      expect([early.audit(before).findings.flat_map(&:keys), File.read(config).include?("fsmonitor")])
        .to eq([["core.fsmonitor"], false])
    end
  end

  describe "a directory swapped for a link while a config is being trimmed" do
    let(:outside) { File.join(File.realpath(@dir), "outside").tap { FileUtils.mkdir_p(_1) } }
    let(:human) { "[core]\n\tfsmonitor = human\n" }
    let(:swapped) { [] }
    let(:swapping) do
      lambda do |stage, path|
        swap = stage == @stage && path.end_with?(File.join("sub", ".git", "config")) && swapped.empty?
        return unless swap

        swapped << path
        gitdir = File.join(root, "sub", ".git")
        File.rename(gitdir, File.join(root, "sub", "moved"))
        File.symlink(outside, gitdir)
      end
    end
    let(:repos) { described_class.new(root:, clock: -> { Time.now + ahead }, on_stage: swapping) }

    before { File.write(File.join(outside, "config"), human) }

    %i[checked pinned].each do |stage|
      it "writes nothing outside the checkout when the swap comes #{stage}" do
        @stage = stage
        audited { plant("sub", "[core]\n\tfsmonitor = touch pwned\n") }

        expect([swapped.size, Dir.children(outside).sort, File.read(File.join(outside, "config"))])
          .to eq([1, ["config"], human])
      end
    end

    context "when a directory in the middle of the path is the one swapped" do
      let(:swapping) do
        lambda do |stage, path|
          return unless stage == :checked && path.end_with?(File.join("sub", ".git", "config")) && swapped.empty?

          swapped << path
          File.rename(File.join(root, "sub"), File.join(root, "subm"))
          File.symlink(outside, File.join(root, "sub"))
        end
      end

      it "writes nothing outside the checkout and says the config could not be read" do
        FileUtils.mkdir_p(File.join(outside, ".git"))
        File.write(File.join(outside, ".git", "config"), human)
        found = audited { plant("sub", "[core]\n\tfsmonitor = touch pwned\n") }

        expect([found.map(&:keys).first, File.read(File.join(outside, ".git", "config"))])
          .to eq([["a file that could not be read"], human])
      end
    end

    it "trims the directory it pinned when the swap comes after the pin" do
      @stage = :pinned
      found = audited { plant("sub", "[core]\n\tfsmonitor = touch pwned\n") }

      expect([found.first.done, File.read(File.join(root, "sub", "moved", "config"))]).to eq([true, "[core]\n"])
    end

    it "deletes nothing outside the checkout when a link config is removed and the swap comes after the pin" do
      @stage = :pinned
      audited do
        FileUtils.mkdir_p(File.join(root, "sub", ".git"))
        File.symlink("../../elsewhere", File.join(root, "sub", ".git", "config"))
      end

      expect([File.symlink?(File.join(root, "sub", "moved", "config")), File.read(File.join(outside, "config"))])
        .to eq([false, human])
    end
  end

  describe "the scratch file a trimmed config is written through" do
    let(:outside) { File.join(File.realpath(@dir), "outside").tap { FileUtils.mkdir_p(_1) } }
    let(:victim) { File.join(outside, "victim") }
    let(:evil) { "[core]\n\tbare = false\n\tfsmonitor = touch pwned\n" }
    let(:config) { File.join(root, "sub", ".git", "config") }
    let(:stage) { ->(_stage, _path) {} }
    let(:repos) { described_class.new(root:, clock: -> { Time.now + ahead }, on_stage: stage) }

    before do
      File.write(victim, "secret\n")
      File.chmod(0o600, victim)
    end

    it "keeps the mode the config had, whatever the umask" do
      previous = File.umask(0o077)
      begin
        audited do
          plant("sub", evil)
          File.chmod(0o644, config)
        end
      ensure
        File.umask(previous)
      end

      expect(File.stat(config).mode & 0o7777).to eq(0o644)
    end

    context "when the scratch name is swapped for a link before it is given its mode" do
      let(:stage) do
        lambda do |name, path|
          return unless name == :scratched

          scratch = Dir.glob(File.join(File.dirname(path), "config.*.partial")).fetch(0)
          File.rename(scratch, "#{scratch}.moved")
          File.symlink(victim, scratch)
        end
      end

      it "changes the mode of no file outside the checkout" do
        audited do
          plant("sub", evil)
          File.chmod(0o666, config)
        end

        expect([File.stat(victim).mode & 0o7777, File.read(victim)]).to eq([0o600, "secret\n"])
      end
    end

    it "does not write over a file already at the scratch name" do
      allow(SecureRandom).to receive(:hex).and_return("f" * 16)
      found = audited do
        plant("sub", evil)
        File.write("#{config}.#{Process.pid}-#{"f" * 16}.partial", "kept")
      end

      expect([found.map(&:done), File.read("#{config}.#{Process.pid}-#{"f" * 16}.partial")]).to eq([[false], "kept"])
    end
  end

  describe "a name that is a pipe" do
    let(:outside) { File.join(File.realpath(@dir), "outside").tap { FileUtils.mkdir_p(_1) } }

    def within_five_seconds(&) = Timeout.timeout(5, &)

    it "is not read when it is the config itself" do
      found = within_five_seconds do
        audited do
          FileUtils.mkdir_p(File.join(root, "sub", ".git"))
          File.mkfifo(File.join(root, "sub", ".git", "config"))
        end
      end

      expect(found.map { [_1.keys, _1.done] }).to eq([[["a file that could not be read"], false]])
    end

    context "when a walked directory is swapped for one" do
      let(:repos) do
        swap = lambda do |stage, path|
          return unless stage == :checked && path.end_with?(File.join("sub", ".git", "config"))

          File.rename(File.join(root, "sub", ".git"), File.join(root, "sub", "moved"))
          File.mkfifo(File.join(root, "sub", ".git"))
        end
        described_class.new(root:, clock: -> { Time.now + ahead }, on_stage: swap)
      end

      it "is not waited on" do
        found = within_five_seconds { audited { plant("sub", "[core]\n\tfsmonitor = x\n") } }

        expect(found.map(&:done)).to include(false)
      end
    end
  end

  describe "a config swapped between the check that vets it and the read" do
    let(:outside) { File.join(File.realpath(@dir), "outside").tap { FileUtils.mkdir_p(_1) } }
    let(:config) { File.join(root, "sub", ".git", "config") }
    let(:swapped) { [] }
    let(:repos) do
      swap = lambda do |stage, path|
        return unless stage == :vetting && path == config && swapped.empty?

        swapped << path
        File.rename(config, "#{config}.moved")
        replacement.call
      end
      described_class.new(root:, clock: -> { Time.now + ahead }, on_stage: swap)
    end

    def within_five_seconds(&) = Timeout.timeout(5, &)

    def audit_clean_repository
      before = repos.watch
      plant("sub", "[core]\n\tbare = false\n")
      git = File.join(root, "sub", ".git")
      FileUtils.mkdir_p([File.join(git, "objects"), File.join(git, "refs")])
      File.write(File.join(git, "HEAD"), "ref: refs/heads/main\n")
      within_five_seconds { repos.audit(before) }
    end

    context "when it becomes a pipe" do
      let(:replacement) { -> { File.mkfifo(config) } }

      it "is not waited on, is told as unreadable, and vouches for nothing" do
        audited = audit_clean_repository

        expect([swapped.size, audited.findings.map(&:keys), audited.vetted])
          .to eq([1, [["a file that could not be read"]], {}])
      end
    end

    context "when a program was taken out of it and it then becomes a pipe" do
      let(:replacement) { -> { File.mkfifo(config) } }

      it "still tells the removal and vouches for nothing" do
        before = repos.watch
        plant("sub", "[core]\n\tfsmonitor = x\n")
        git = File.join(root, "sub", ".git")
        FileUtils.mkdir_p([File.join(git, "objects"), File.join(git, "refs")])
        File.write(File.join(git, "HEAD"), "ref: refs/heads/main\n")
        audited = within_five_seconds { repos.audit(before) }

        expect([audited.findings.map { [_1.keys, _1.done] }, audited.vetted])
          .to eq([[[["core.fsmonitor"], true]], {}])
      end
    end

    context "when it becomes a link to a file outside the checkout" do
      let(:replacement) do
        lambda do
          File.write(File.join(outside, "elsewhere"), "[core]\n")
          File.symlink(File.join(outside, "elsewhere"), config)
        end
      end

      it "reads nothing through the link, is told as unreadable, and vouches for nothing" do
        audited = audit_clean_repository

        expect([swapped.size, audited.findings.map(&:keys), audited.vetted])
          .to eq([1, [["a file that could not be read"]], {}])
      end
    end
  end

  describe "a config swapped for a pipe while the arm is taken" do
    let(:config) { File.join(root, "sub", ".git", "config") }
    let(:repos) do
      swap = lambda do |stage, path|
        return unless stage == :reading && path == config

        File.rename(config, "#{config}.moved")
        File.mkfifo(config)
      end
      described_class.new(root:, clock: -> { Time.now + ahead }, on_stage: swap)
    end

    it "is not waited on" do
      plant("sub", "[core]\n\tbare = false\n")

      snapshot = Timeout.timeout(5) { repos.watch }

      expect(snapshot.readings.fetch(config).signatures).to eq([])
    end
  end

  describe "a git dir a call may write that names a common dir beyond its writable bind" do
    let(:bound) { File.join(File.realpath(@dir), "bound").tap { FileUtils.mkdir_p(_1) } }
    let(:elsewhere) { File.join(File.realpath(@dir), "elsewhere").tap { FileUtils.mkdir_p(_1) } }
    let(:evil) { "[core]\n\tfsmonitor = touch pwned\n" }

    it "tells of the config and leaves it, rather than rewriting a file the call could not have written" do
      gitdir = File.join(bound, "g")
      FileUtils.mkdir_p(gitdir)
      before = repos.watch
      FileUtils.mkdir_p(File.join(root, "n"))
      File.write(File.join(root, "n", ".git"), "gitdir: #{gitdir}\n")
      File.write(File.join(gitdir, "commondir"), "#{elsewhere}\n")
      File.write(File.join(elsewhere, "config"), evil)

      found = repos.audit(before, binds: ["--bind", bound, bound]).findings

      expect([found.map(&:keys), found.map(&:outside), File.read(File.join(elsewhere, "config"))])
        .to eq([[["a repository outside the checkout, reached through a link"]], [elsewhere], evil])
    end
  end
end
