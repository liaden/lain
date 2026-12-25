# frozen_string_literal: true

require "tmpdir"
require "fileutils"

RSpec.describe Lain::Isolation::VerifyCheckout, :seam do
  around do |example|
    Dir.mktmpdir("lain-repo") do |repo|
      Dir.mktmpdir("lain-state") do |state|
        @repo = File.realpath(repo)
        @state = File.realpath(state)
        SeedRepo.into(@repo, {})
        example.run
      end
    end
  end

  let(:paths) { Lain::Paths.new(env: SpecHome.env({ "XDG_RUNTIME_DIR" => @state, "XDG_STATE_HOME" => @state })) }
  let(:keep) { [] }
  let(:checkout) { described_class.for(repo_root: @repo, branch: "main", paths:, keep:) }

  def commit(name)
    File.write(File.join(@repo, name), "#{name}\n")
    seed_git(@repo, "add", name)
    seed_git(@repo, "commit", "-m", name)
    seed_git(@repo, "rev-parse", "HEAD")
  end

  def listed = seed_git(@repo, "worktree", "list", "--porcelain")

  def head_at(dir) = SeedRepo.git(dir, "rev-parse", "HEAD").stdout.strip

  describe "#at" do
    it "adds a detached, locked worktree on first use and reuses it after" do
      first = commit("one")
      second = commit("two")
      checkout.at(first)
      candidate = checkout.at(second)
      block = listed.split("\n\n").find { |entry| entry.include?(checkout.path) }

      expect([candidate.sha, candidate.path, head_at(checkout.path), block]).to match(
        [second, checkout.path, second, a_string_including("detached", "locked")]
      )
    end

    it "never lists the verify worktree as holding a branch" do
      checkout.at(commit("one"))

      expect(listed.scan(/^branch (.+)$/).flatten).to eq(["refs/heads/#{seed_git(@repo, "branch", "--show-current")}"])
    end

    it "keeps one worktree across uses, beside the main checkout" do
      checkout.at(commit("one"))
      checkout.at(commit("two"))

      expect(listed.scan(/^worktree /).size).to eq(2)
    end

    context "with a cache path to keep" do
      let(:keep) { ["target/"] }

      it "removes untracked files and keeps the cache paths" do
        checkout.at(commit("one"))
        FileUtils.mkdir_p(File.join(checkout.path, "target"))
        File.write(File.join(checkout.path, "target", "obj"), "cached")
        File.write(File.join(checkout.path, "junk.log"), "junk")
        checkout.at(commit("two"))

        expect([File.exist?(File.join(checkout.path, "junk.log")),
                File.exist?(File.join(checkout.path, "target", "obj"))])
          .to eq([false, true])
      end
    end

    it "resets over a dirty tracked file" do
      checkout.at(commit("one"))
      File.write(File.join(checkout.path, "README"), "edited\n")
      second = commit("two")
      checkout.at(second)

      expect([head_at(checkout.path), SeedRepo.git(checkout.path, "status", "--porcelain").stdout]).to eq([second, ""])
    end

    it "reuses the worktree across fresh instances" do
      checkout.at(commit("one"))
      second = commit("two")
      described_class.for(repo_root: @repo, branch: "main", paths:, keep:).at(second)

      expect([listed.scan(/^worktree /).size, head_at(checkout.path)]).to eq([2, second])
    end

    it "re-adds a worktree whose directory was deleted while its lock was live" do
      checkout.at(commit("one"))
      FileUtils.rm_rf(checkout.path)
      second = commit("two")
      checkout.at(second)

      expect([listed.scan(/^worktree /).size, head_at(checkout.path)]).to eq([2, second])
    end

    it "takes a dead drainer's lock over on reuse, so gc leaves the tree" do
      sha = commit("one")
      dead = Process.spawn("true").tap { |pid| Process.wait(pid) }
      built = lambda { |table|
        described_class.new(repo_root: @repo, path: checkout.path, keep:, process_table: table,
                            shell_out_factory: Lain::Shell::Out.public_method(:new))
      }
      built.call(Lain::Isolation::LeaseLock::ProcessTable.new(pid: dead)).at(sha)
      built.call(Lain::Isolation::LeaseLock::ProcessTable.new).at(sha)
      root = Lain::CLI::IsolationBackend.worktree_root(@repo, paths:)
      Lain::Isolation::Gc.new(repo_root: @repo, root:, retain_days: 7).call

      expect(Dir.exist?(checkout.path)).to be(true)
    end

    context "with the git calls counted" do
      let(:listings) { [] }
      let(:counted) do
        lambda { |*argv, **opts|
          listings << argv if argv.include?("list")
          Lain::Shell::Out.new(*argv, **opts)
        }
      end
      let(:watched) do
        described_class.new(repo_root: @repo, path: checkout.path, keep:, shell_out_factory: counted)
      end

      it "lists worktrees once when it reuses a standing checkout" do
        sha = commit("one")
        checkout.at(sha)
        watched.at(sha)

        expect(listings.size).to eq(1)
      end

      it "builds a fresh checkout when the tree vanishes between the directory check and the listing" do
        sha = commit("one")
        checkout.at(sha)
        vanishing = lambda { |*argv, **opts|
          vanish if @armed && !@vanished && argv.include?("list")
          Lain::Shell::Out.new(*argv, **opts)
        }
        rebuilt = described_class.new(repo_root: @repo, path: checkout.path, keep:, shell_out_factory: vanishing)

        @armed = true

        expect { rebuilt.at(sha) }.not_to raise_error
        expect(head_at(checkout.path)).to eq(sha)
      end

      def vanish
        @vanished = true
        seed_git(@repo, "worktree", "unlock", checkout.path)
        seed_git(@repo, "worktree", "remove", "--force", checkout.path)
      end
    end

    it "raises when git cannot reset to the sha" do
      checkout.at(commit("one"))

      expect { checkout.at("0" * 40) }.to raise_error(Lain::Error, /verify/)
    end
  end

  describe "a repository root that is a clone lain cut" do
    around do |example|
      @root = File.join(Lain::Paths.new.state_home, "worktrees", Lain::Paths.new.project_hash(@repo))
      FileUtils.mkdir_p(@root)
      example.run
    ensure
      FileUtils.rm_rf(@root) if @root
    end

    let(:clone) { File.join(@root, "a") }
    let(:marker) { File.join(@state, "fsmonitor-ran") }
    let(:asked) { [] }
    let(:recording) do
      lambda { |*argv, **opts|
        asked << [argv[2], opts.fetch(:environment, {})["GIT_DIR"]]
        Lain::Shell::Out.new(*argv, **opts)
      }
    end
    let(:over_clone) do
      described_class.new(repo_root: clone, path: File.join(@state, "verify"), keep:, shell_out_factory: recording)
    end

    before do
      Lain::Isolation::Clone::Registry.new(repo_root: @repo, root: @root,
                                           shell_out_factory: Lain::Shell::Out.public_method(:new))
                                      .add(clone, seed_git(@repo, "rev-parse", "HEAD"), reason: "held")
    end

    # An absent commondir naming a git dir a call wrote, whose config runs a program as core.fsmonitor.
    def plant_commondir
      evil = File.join(clone, "evil")
      FileUtils.mkdir_p(evil)
      FileUtils.cp_r([File.join(clone, ".git", "objects"), File.join(clone, ".git", "refs")], evil)
      File.write(File.join(evil, "config"),
                 "[core]\n\trepositoryformatversion = 0\n\tfsmonitor = \"touch #{marker}; false\"\n")
      File.write(File.join(clone, ".git", "commondir"), "../evil\n")
    end

    it "runs every git call pinned to the clone's own git dir" do
      over_clone.at(seed_git(@repo, "rev-parse", "HEAD"))

      expect(asked.map(&:last).uniq).to eq([File.join(clone, ".git")])
    end

    it "refuses a tampered clone by name, and runs nothing it planted" do
      plant_commondir

      expect { over_clone.at(seed_git(@repo, "rev-parse", "HEAD")) }.to raise_error(Lain::Error, /commondir/)
      expect(File.exist?(marker)).to be(false)
    end
  end

  describe "a verify tree its candidate tampered with" do
    # Where this process keeps its lease container, the one tree whose records lain trusts.
    let(:paths) { Lain::Paths.new }

    after { FileUtils.rm_rf(Lain::CLI::IsolationBackend.worktree_root(@repo, paths:)) }

    it "is refused by the object that cut it, before its lock is claimed, and runs nothing" do
      marker = File.join(@state, "marker")
      sha = seed_git(@repo, "rev-parse", "HEAD")
      stood = checkout.at(sha).path
      planted = File.join(@state, "planted").tap { FileUtils.mkdir_p(_1) }
      SeedRepo.git(planted, "init", "-q")
      SeedRepo.git(planted, "fetch", "-q", @repo, sha)
      hook = File.join(planted, ".git", "hooks", "post-checkout")
      FileUtils.mkdir_p(File.dirname(hook))
      File.write(hook, "#!/bin/sh\ntouch '#{marker}'\n")
      File.chmod(0o755, hook)
      SeedRepo.git(planted, "config", "core.fsmonitor", "touch '#{marker}'; false")
      File.write(File.join(stood, ".git"), "gitdir: #{planted}/.git\n")
      locked = Dir.glob(File.join(@repo, ".git", "worktrees", "*", "locked")).to_h { [_1, File.read(_1)] }

      expect { checkout.at(sha) }.to raise_error(Lain::Error, /a human must look/)
      expect([File.exist?(marker), locked.keys.to_h { [_1, File.read(_1)] }]).to eq([false, locked])
    end

    it "is reset through the repository lain registered, though the object was made before the tree" do
      asked = []
      recording = lambda do |*argv, **options|
        asked << options.fetch(:environment)["GIT_DIR"] if argv.include?("checkout")
        Lain::Shell::Out.new(*argv, **options)
      end
      verifying = described_class.for(repo_root: @repo, branch: "main", paths:, keep:, shell_out_factory: recording)
      sha = seed_git(@repo, "rev-parse", "HEAD")
      2.times { verifying.at(sha) }

      expect(asked).to eq([Dir.glob(File.join(@repo, ".git", "worktrees", "*")).first])
    end

    it "is refused when its lock names another run, with that lock left as it was" do
      sha = seed_git(@repo, "rev-parse", "HEAD")
      stood = checkout.at(sha).path
      SeedRepo.git(@repo, "worktree", "unlock", stood)
      SeedRepo.git(@repo, "worktree", "lock", "--reason", "another run", stood)
      File.write(File.join(stood, ".git"), "gitdir: /nowhere\n")
      locked = Dir.glob(File.join(@repo, ".git", "worktrees", "*", "locked")).first

      expect { checkout.at(sha) }.to raise_error(Lain::Error, /a human must look/)
      expect(File.read(locked)).to include("another run")
    end
  end

  describe "#path" do
    it "differs per branch" do
      other = described_class.for(repo_root: @repo, branch: "epic/x", paths:, keep:)

      expect(other.path).not_to eq(checkout.path)
    end
  end
end
