# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Isolation::Clone::Guard, :seam do
  around do |example|
    Dir.mktmpdir("lain-clone-guard") do |base|
      @base = File.realpath(base)
      example.run
    end
  end

  after { Array(@leases).each { _1.release(discard: true) } }

  def seeded(main)
    FileUtils.cp_r("#{SeedRepo.at(SeedRepo::SEED)}/.", main.tap { FileUtils.mkdir_p(_1) })
    SeedRepo.git(main, "branch", "-M", "main")
    main
  end

  def cut(main)
    lease = Lain::CLI::IsolationBackend.resolve("worktree", root: main).acquire("lease")
    @leases = [*@leases, lease]
    lease.origin.path
  end

  describe ".enclosing" do
    it "answers the clone for a directory reached through a link into it" do
      clone = cut(seeded(File.join(@base, "main")))
      link = File.join(@base, "into-clone")
      File.symlink(clone, link)

      expect(described_class.enclosing(link)).to eq(clone)
    end

    it "answers nothing for a path that does not exist" do
      expect(described_class.enclosing(File.join(@base, "missing"))).to be_nil
    end
  end

  describe ".upstream" do
    it "answers the worktree a clone was cut from" do
      main = seeded(File.join(@base, "main"))

      expect(described_class.upstream(cut(main))).to eq(main)
    end

    # git itself names the git dir as the main worktree of such a repository, so lain answers what git does.
    it "answers the git dir for an upstream whose git dir is kept apart from its worktree" do
      main = File.join(@base, "apart")
      git_dir = File.join(@base, "apart.git")
      SeedRepo.git(@base, "init", "-q", "-b", "main", "--separate-git-dir", git_dir, main)
      SeedRepo.git(main, "-c", "user.name=a", "-c", "user.email=a@b", "commit", "-q", "--allow-empty", "-m", "seed")

      expect(described_class.upstream(cut(main))).to eq(git_dir)
    end

    it "answers nil for a clone lain did not cut" do
      main = seeded(File.join(@base, "main"))
      plain = File.join(@base, "plain")
      SeedRepo.git(@base, "clone", "-q", "--shared", main, plain)

      expect(described_class.upstream(plain)).to be_nil
    end

    it "answers nil for a cut clone whose record names no object store" do
      clone = cut(seeded(File.join(@base, "main")))
      record = described_class.record(clone)
      File.write(record, "\n#{File.readlines(record, chomp: true)[1]}\n")

      expect(described_class.upstream(clone)).to be_nil
    end
  end

  describe ".upstream_checkout" do
    # Upstream's own config is read too, so the pins are what keep its fsmonitor and a planted commondir out.
    it "runs git in upstream's git dir, pinned by environment, with fsmonitor off" do
      main = seeded(File.join(@base, "main"))
      calls = []
      spy = lambda do |*argv, environment: {}, **options|
        calls << [argv, environment]
        Lain::Shell::Out.new(*argv, environment:, **options)
      end
      git = File.join(main, ".git")

      described_class.upstream_checkout(cut(main), shell_out_factory: spy).run("rev-parse", "HEAD")

      argv, environment = calls.first
      expect(argv.each_cons(2)).to include(["-c", "core.fsmonitor=false"])
      expect(environment).to include("GIT_DIR" => git, "GIT_COMMON_DIR" => git)
    end
  end

  describe ".cut_commit" do
    let(:main) { seeded(File.join(@base, "main")) }
    let(:root) { File.join(Lain::Paths.new.state_home, "worktrees", Lain::Paths.new.project_hash(main)) }
    let(:registry) do
      Lain::Isolation::Clone::Registry.new(repo_root: main, root:, shell_out_factory: Lain::Shell::Out.public_method(:new))
    end
    let(:tip) { SeedRepo.git(main, "rev-parse", "HEAD").stdout.strip }

    before do
      FileUtils.mkdir_p(File.join(root, "retained"))
      raise "not cut" unless Lain::Shell::Out.ok?(registry.add(File.join(root, "a"), tip, reason: "spec"))
    end

    after { FileUtils.rm_rf(root) }

    it "answers the commit a clone was cut at" do
      expect(described_class.cut_commit(File.join(root, "a"))).to eq(tip)
    end

    # A retained clone sits one directory deeper, and its pin is still keyed by the lease root.
    it "answers it for a clone kept aside in retained/" do
      aside = File.join(root, "retained", "a-1")
      raise "not moved" unless Lain::Shell::Out.ok?(registry.move(File.join(root, "a"), aside))

      expect(described_class.cut_commit(aside)).to eq(tip)
    end
  end

  describe "a tampered clone's refusal" do
    it "is one sentence whether a guarded checkout, the registry or the guard is asked" do
      main = seeded(File.join(@base, "main"))
      clone = cut(main)
      FileUtils.mkdir_p(File.join(clone, ".git", "worktrees"))
      registry = Lain::Isolation::Clone::Registry.new(repo_root: main, root: File.dirname(clone),
                                                      shell_out_factory: Lain::Shell::Out.public_method(:new))

      registry.unlock(clone)

      sentences = [described_class.checkout(clone, shell_out_factory: Lain::Shell::Out.public_method(:new))
                                  .run("status").stderr,
                   registry.remove(clone).stderr,
                   described_class.refusal(clone)]

      expect(sentences.uniq).to eq(["git dir holds worktrees; lain runs no git here, so a human must look: keep what " \
                                    "you want from it, then run `rm -rf #{clone}`"])
    end
  end
end
