# frozen_string_literal: true

require "fileutils"
require "tmpdir"

# A release judges a lease with a git that reads the child's own index and config, so each of these hides a changed
# byte from it.
RSpec.describe Lain::Isolation::Registered, :seam do
  around do |example|
    Dir.mktmpdir("lain-registered") do |dir|
      @base = File.realpath(dir)
      @repo = File.join(@base, "repo").tap { FileUtils.mkdir_p(_1) }
      FileUtils.cp_r("#{SeedRepo.at(SeedRepo::SEED)}/.", @repo)
      git(@repo, "branch", "-M", "main")
      @root = Lain::CLI::IsolationBackend.worktree_root(@repo, paths: Lain::Paths.new)
      example.run
    ensure
      FileUtils.rm_rf(@root) if @root
    end
  end

  def git(dir, *) = SeedRepo.git(dir, "-c", "user.name=a", "-c", "user.email=a@b", *)

  def base = Lain::Isolation::WorkingBranch.checked_out(repo_root: @repo)

  def commit(message = "c")
    git(@repo, "add", "--all")
    git(@repo, "commit", "-q", "-m", message)
  end

  def cut(kind) = kind.new(repo_root: @repo, root: @root, base:)

  def forge_stat(path)
    file = File.join(path, "README")
    past = Time.now - 3600
    File.utime(past, past, file)
    git(path, "update-index", "--refresh")
    File.write(file, "SEED\n")
    File.utime(past, past, file)
  end

  def exclude_file(path) = File.expand_path(git(path, "rev-parse", "--git-path", "info/exclude").stdout.strip, path)

  def exclude(path, line)
    FileUtils.mkdir_p(File.dirname(exclude_file(path)))
    File.write(exclude_file(path), "#{line}\n", mode: "a")
  end

  def nest(path)
    git(File.join(path, "d"), "init", "-q", ".")
    File.write(File.join(path, "d", "x"), "changed\n")
    git(File.join(path, "d"), "add", "x")
    git(File.join(path, "d"), "commit", "-q", "-m", "nested")
  end

  hidden = {
    "a skip-worktree flag" => lambda { |path|
      git(path, "update-index", "--skip-worktree", "README")
      File.write(File.join(path, "README"), "other\n")
    },
    "an assume-unchanged flag" => lambda { |path|
      git(path, "update-index", "--assume-unchanged", "README")
      File.write(File.join(path, "README"), "other\n")
    },
    "an index entry whose stat is forged" => lambda { |path|
      git(path, "config", "core.checkStat", "minimal")
      git(path, "config", "core.trustctime", "false")
      forge_stat(path)
    },
    "core.fileMode=false" => lambda { |path|
      git(path, "config", "core.fileMode", "false")
      File.chmod(0o755, File.join(path, "README"))
    },
    "core.ignoreCase=true" => lambda { |path|
      git(path, "config", "core.ignoreCase", "true")
      File.write(File.join(path, "Readme"), "twin\n")
    },
    "info/exclude" => lambda { |path|
      exclude(path, "secret.txt")
      File.write(File.join(path, "secret.txt"), "work\n")
    },
    "core.excludesFile" => lambda { |path|
      listing = File.join(@base, "excludes").tap { File.write(_1, "secret.txt\n") }
      git(path, "config", "core.excludesFile", listing)
      File.write(File.join(path, "secret.txt"), "work\n")
    },
    "a nested .gitignore holding *" => lambda { |path|
      FileUtils.mkdir_p(File.join(path, "sub"))
      File.write(File.join(path, "sub", ".gitignore"), "*\n")
      File.write(File.join(path, "sub", "secret.txt"), "work\n")
    },
    "a nested repository's commit" => ->(path) { nest(path) }
  }

  [Lain::Isolation::Worktree, Lain::Isolation::Clone].each do |kind|
    describe "in a #{kind.name.split("::").last.downcase} lease" do
      before do
        FileUtils.mkdir_p(File.join(@repo, "d"))
        File.write(File.join(@repo, "d", "x"), "one\n")
        File.write(File.join(@repo, ".gitignore"), "build/\n")
        commit
      end

      let(:backend) { cut(kind) }

      it "reads a tree nobody touched as clean" do
        expect(uncommitted_after? { |_| nil }).to be(false)
      end

      it "reads an edit as work" do
        expect(uncommitted_after? { File.write(File.join(_1, "README"), "edited\n") }).to be(true)
      end

      it "reads a file a committed .gitignore names as regenerable" do
        expect(uncommitted_after? { |path| write_build(path) }).to be(false)
      end

      hidden.each do |what, hide|
        it "keeps a tree whose changed byte hides behind #{what}" do
          expect(uncommitted_after?(&hide)).to be(true)
        end
      end

      def uncommitted_after?(&hide)
        path = backend.acquire("worker-1").origin.path
        instance_exec(path, &hide)
        backend.instance_variable_get(:@registry).uncommitted?(path)
      end

      def write_build(path)
        FileUtils.mkdir_p(File.join(path, "build"))
        File.write(File.join(path, "build", "out"), "regenerable\n")
      end
    end
  end
end
