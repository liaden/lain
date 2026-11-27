# frozen_string_literal: true

require "fileutils"
require "tmpdir"

# Drives a throwaway repository and a linked worktree of it; never the lain
# repository it runs in.
RSpec.describe Lain::Isolation::MergeCoordinator::Home, :seam do
  around do |example|
    Dir.mktmpdir("lain-coordinator-home") do |base|
      @repo = File.join(File.realpath(base), "repo")
      @linked = File.join(File.realpath(base), "linked")
      FileUtils.cp_r("#{SeedRepo.at("README" => "seed\n")}/.", FileUtils.mkdir_p(@repo).first)
      example.run
    end
  end

  def add_linked_worktree
    Lain::Isolation::Checkout.new(@repo).run("worktree", "add", "--detach", @linked)
  end

  def home(root, branch) = described_class.for(repo_root: root, branch:)

  it "names the same directory and the same lock from every worktree of a repository" do
    add_linked_worktree

    from_main = home(@repo, "main")
    from_linked = home(@linked, "main")
    result = nil
    from_main.drain_lock.hold { result = from_linked.drain_lock.try { raise "must not run" } }

    expect(from_linked.dir).to eq(from_main.dir)
    expect(result).to be(false)
  end

  it "resolves the same home from a directory deep inside the repository" do
    FileUtils.mkdir_p(File.join(@repo, "sub", "deep"))

    expect(home(File.join(@repo, "sub", "deep"), "main").dir).to eq(home(@repo, "main").dir)
  end

  it "keeps its directory under the repository's common git dir" do
    expect(home(@repo, "main").dir).to start_with(File.join(@repo, ".git", "lain-coordinator") + File::SEPARATOR)
  end

  it "lets the lock be taken again once it is released" do
    entered = home(@repo, "main").drain_lock.try { :ran }

    expect(entered).to be(true)
  end

  it "is the repository's common git dir and the branch's key, its directory derived from both" do
    resolved = home(@repo, "epic/demo")

    expect([resolved.git_dir, resolved.key])
      .to eq([File.join(@repo, ".git"), File.basename(Lain::Isolation::Worktree::Handback::Naming.new("epic/demo").ref)])
    expect(resolved.dir).to eq(File.join(@repo, ".git", Lain::Isolation::MergeCoordinator::DIRECTORY, resolved.key))
  end

  it "names entries and results beside the lock inside the home" do
    resolved = home(@repo, "main")

    expect([resolved.entries,
            resolved.results]).to eq([File.join(resolved.dir, "entries"), File.join(resolved.dir, "results")])
  end

  it "gives two branches two homes, none named with a slash from the branch" do
    plain = home(@repo, "main")
    nested = home(@repo, "epic/demo")

    expect(nested.dir).not_to eq(plain.dir)
    expect(File.basename(nested.dir)).not_to include("/")
    expect(File.dirname(nested.dir)).to eq(File.dirname(plain.dir))
  end

  it "keeps branches that slug alike apart" do
    expect(home(@repo, "a/b").dir).not_to eq(home(@repo, "a-b").dir)
  end

  it "keys a branch the way a handback's ref names it" do
    key = File.basename(Lain::Isolation::Worktree::Handback::Naming.new("epic/demo").ref)

    expect(File.basename(home(@repo, "epic/demo").dir)).to eq(key)
  end

  describe "the drainer last started" do
    let(:started) { home(@repo, "main") }

    def booting?(now: Time.now, alive: ->(pid) { pid == 4242 })
      started.booting_drainer?(now:, window: 60, alive:)
    end

    it "is not booting when none was started" do
      expect(booting?(alive: ->(_) { true })).to be(false)
    end

    it "is booting while its pid is alive and it was started within the window" do
      started.drainer_started(4242)

      expect(booting?).to be(true)
    end

    it "is not booting once its pid is dead" do
      started.drainer_started(4242)

      expect(booting?(alive: ->(_) { false })).to be(false)
    end

    it "is not booting once the window has passed, though a reused pid answers alive" do
      started.drainer_started(4242)

      expect(booting?(now: Time.now + 61)).to be(false)
    end

    it "is forgotten once it holds the lock, and only when the record names it" do
      started.drainer_started(4242)

      started.drainer_holds(99)
      kept = booting?
      started.drainer_holds(4242)

      expect([kept, booting?]).to eq([true, false])
    end

    it "is replaced by the next start, leaving no temp file beside it" do
      started.drainer_started(4242)
      started.drainer_started(17)

      expect(booting?(alive: ->(pid) { pid == 17 })).to be(true)
      expect(Dir.children(started.dir)).to eq(["drain.started"])
    end

    it "is only a hint, so a full disk records nothing and leaves no temp file" do
      FileUtils.mkdir_p(started.dir)
      allow(File).to receive(:rename).and_raise(Errno::ENOSPC)

      expect(started.drainer_started(4242)).to be_nil
      expect(booting?).to be(false)
      expect(Dir.children(started.dir)).to be_empty
    end

    it "is only a hint, so a read-only directory records nothing and returns nil" do
      FileUtils.mkdir_p(started.dir)
      allow(Lain::AtomicFile).to receive(:write).and_raise(Errno::EACCES)

      expect(started.drainer_started(4242)).to be_nil
    end

    it "keeps one whole pid when two drainers record at once" do
      threads = [4242, 17].map { |pid| Thread.new { started.drainer_started(pid) } }
      threads.each(&:join)

      recorded = File.read(File.join(started.dir, "drain.started")).to_i
      expect(recorded).to eq(4242).or eq(17)
      expect(Dir.children(started.dir)).to eq(["drain.started"])
    end
  end

  it "refuses a directory in no repository, naming it" do
    Dir.mktmpdir("lain-coordinator-bare") do |bare|
      expect { home(bare, "main") }.to raise_error(Lain::Error, /#{Regexp.escape(bare)}/)
    end
  end
end

RSpec.describe Lain::Isolation::MergeCoordinator, ".main_root", :seam do
  around do |example|
    Dir.mktmpdir("lain-coordinator-root") do |base|
      @repo = File.join(File.realpath(base), "repo")
      @linked = File.join(File.realpath(base), "linked")
      FileUtils.cp_r("#{SeedRepo.at("README" => "seed\n")}/.", FileUtils.mkdir_p(@repo).first)
      example.run
    end
  end

  def main_root(dir) = described_class.main_root(dir, shell_out_factory: Lain::Shell::Out.public_method(:new))

  it "answers the main worktree from a linked worktree and from deep inside the main one" do
    Lain::Isolation::Checkout.new(@repo).run("worktree", "add", "--detach", @linked)
    FileUtils.mkdir_p(File.join(@repo, "sub", "deep"))

    expect([main_root(@linked), main_root(File.join(@repo, "sub", "deep")), main_root(@repo)]).to eq([@repo] * 3)
  end

  it "refuses a bare repository, which has no main worktree to verify in, naming it" do
    bare = File.join(File.dirname(@repo), "bare.git")
    Lain::Shell::Out.new("git", "clone", "-q", "--bare", @repo, bare,
                         environment: Lain::GitEnv::SCRUB).run_command

    expect { main_root(bare) }.to raise_error(Lain::Error, /#{Regexp.escape(bare)}.*bare/)
  end

  it "refuses a directory in no repository, naming it" do
    Dir.mktmpdir("lain-coordinator-nowhere") do |nowhere|
      expect { main_root(nowhere) }.to raise_error(Lain::Error, /#{Regexp.escape(nowhere)}/)
    end
  end
end

RSpec.describe Lain::Isolation::MergeCoordinator::Home, ".for outside a repository", :seam do
  it "refuses in its own words" do
    Dir.mktmpdir("lain-coordinator-nowhere") do |dir|
      nowhere = File.realpath(dir)

      expect { described_class.for(repo_root: nowhere, branch: "main") }
        .to raise_error(Lain::Error, "#{nowhere} is in no git repository, so it has no merge coordinator home")
    end
  end
end
