# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Isolation::WalkedCheckout::Landing, :seam do
  around do |example|
    Dir.mktmpdir("lain-landing-checkout") do |base|
      @base = File.realpath(base)
      example.run
    end
  end

  let(:root) { File.join(@base, "repo") }
  let(:global_marker) { File.join(@base, "global-hook-ran") }
  let(:project_marker) { File.join(@base, "project-hook-ran") }
  let(:pinned) { Lain::Isolation::GitIdentity.new(name: "Landing Pin", email: "pin@example.test") }
  let(:landing) { described_class.new(root, identity: pinned) }
  let(:log_format) { "%an|%ae|%cn|%ce|%G?" }

  before do
    FileUtils.mkdir_p(root)
    SeedRepo.git(root, "init", "-q", "-b", "main")
    hook = File.join(root, ".git", "hooks", "pre-commit")
    File.write(hook, "#!/bin/sh\ntouch #{project_marker}\n")
    FileUtils.chmod(0o755, hook)
  end

  def write(name, body) = File.write(File.join(root, name), body)

  def run!(*args)
    shell = landing.run(*args)
    raise "git #{args.join(" ")} failed: #{shell.stderr}" unless Lain::Shell::Out.ok?(shell)

    shell.stdout.chomp
  end

  def commit_all(message)
    run!("add", "-A")
    run!("commit", "--no-edit", "-m", message)
  end

  def last_commit = run!("log", "-1", "--format=#{log_format}")

  def pinned_line = "Landing Pin|pin@example.test|Landing Pin|pin@example.test|N"

  describe "under a hostile global config" do
    it "ignores the global hooks, signing and merge settings through commit-tree, commit, merge and rebase" do
      IsolatedGitConfig.hostile(path_for_marker: global_marker) do
        write("a.txt", "a\n")
        run!("add", "a.txt")
        base = run!("commit-tree", run!("write-tree"), "-m", "base")
        run!("update-ref", "refs/heads/main", base)
        tree_commit = run!("log", "-1", "--format=#{log_format}", base)
        run!("checkout", "-q", "-b", "ahead")
        write("b.txt", "b\n")
        commit_all("ahead")
        run!("checkout", "-q", "main")
        run!("merge", "ahead")
        fast_forwarded = run!("rev-parse", "HEAD") == run!("rev-parse", "ahead")
        run!("checkout", "-q", "-b", "side", "main~1")
        write("c.txt", "c\n")
        commit_all("side")
        write("a.txt", "uncommitted\n")
        refused = !Lain::Shell::Out.ok?(landing.run("rebase", "main"))
        run!("checkout", "--", "a.txt")
        run!("rebase", "main")
        rebased = last_commit

        expect([tree_commit, fast_forwarded, refused, rebased, File.exist?(global_marker), File.exist?(project_marker)])
          .to eq([pinned_line, true, true, pinned_line, false, true])
      end
    end
  end

  describe "under a repository config that names another identity and signs" do
    before do
      SeedRepo.git(root, "config", "user.name", "Local Name")
      SeedRepo.git(root, "config", "user.email", "local@example.test")
      gpg = File.join(@base, "gpg")
      File.write(gpg, "#!/bin/sh\nexit 1\n")
      FileUtils.chmod(0o755, gpg)
      SeedRepo.git(root, "config", "commit.gpgsign", "true")
      SeedRepo.git(root, "config", "gpg.program", gpg)
    end

    it "commits unsigned as the pinned identity" do
      write("a.txt", "a\n")
      commit_all("local")

      expect(last_commit).to eq(pinned_line)
    end
  end

  describe "under an environment that names another author" do
    around do |example|
      names = %w[GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_AUTHOR_DATE GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
                 GIT_COMMITTER_DATE EMAIL]
      saved = names.to_h { [_1, ENV.fetch(_1, nil)] }
      names.each { ENV[_1] = _1.end_with?("DATE") ? "2001-01-01T00:00:00Z" : "env-#{_1.downcase}@example.test" }
      example.run
    ensure
      saved.each { |name, value| ENV[name] = value }
    end

    it "commits as the pinned identity at the time of the commit" do
      write("a.txt", "a\n")
      commit_all("env")

      expect([last_commit, run!("log", "-1", "--format=%aI%cI").include?("2001")])
        .to eq([pinned_line, false])
    end
  end

  describe "with an identity that is missing" do
    it "raises before git is spawned" do
      spawned = []
      factory = ->(*args, **) { spawned << args and raise "spawned" }
      missing = Lain::Isolation::GitIdentity::Lazy.new { raise Lain::Isolation::GitIdentity::Missing, "user.name" }
      checkout = described_class.new(root, identity: missing, shell_out_factory: factory)

      expect { checkout.run("status") }.to raise_error(Lain::Isolation::GitIdentity::Missing)
      expect(spawned).to be_empty
    end
  end

  describe ".landing" do
    it "is a landing checkout of the directory" do
      expect(Lain::Isolation::WalkedCheckout.landing(root, identity: pinned)).to be_a(described_class)
    end
  end

  describe "IsolatedGitConfig.hostile" do
    it "runs a global hook whose marker path holds a space" do
      marker = File.join(@base, "with space", "marker")
      FileUtils.mkdir_p(File.dirname(marker))
      plain = Lain::Isolation::WalkedCheckout.new(root)
      File.write(File.join(root, "a.txt"), "a")
      plain.run("add", "-A")
      IsolatedGitConfig.hostile(path_for_marker: marker) do
        plain.run("-c", "commit.gpgsign=false", "commit", "-q", "-m", "m")
      end

      expect(File.exist?(marker)).to be(true)
    end

    it "restores the caller's own value rather than the default file" do
      ENV["GIT_CONFIG_GLOBAL"] = own = File.join(@base, "own")
      IsolatedGitConfig.hostile(path_for_marker: global_marker) { nil }

      expect(ENV.fetch("GIT_CONFIG_GLOBAL")).to eq(own)
    ensure
      ENV["GIT_CONFIG_GLOBAL"] = IsolatedGitConfig::FILE
    end

    it "restores the default file after the block returns" do
      IsolatedGitConfig.hostile(path_for_marker: global_marker) { nil }

      expect(ENV.fetch("GIT_CONFIG_GLOBAL")).to eq(IsolatedGitConfig::FILE)
    end

    it "restores the default file after the block raises" do
      expect { IsolatedGitConfig.hostile(path_for_marker: global_marker) { raise "boom" } }.to raise_error("boom")

      expect(ENV.fetch("GIT_CONFIG_GLOBAL")).to eq(IsolatedGitConfig::FILE)
    end
  end
end
