# frozen_string_literal: true

require "fileutils"
require "ripper"
require "tmpdir"

RSpec.describe Lain::Isolation::WalkedCheckout, :seam do
  around do |example|
    Dir.mktmpdir("lain-walked-checkout") { |base| (@base = File.realpath(base)) and example.run }
  end

  let(:root) { File.join(@base, "repo") }
  let(:elsewhere) { File.join(@base, "elsewhere") }
  # Every lib file that opens `Checkout` without the pin, and why:
  # - walked_checkout.rb and clone/guard.rb are the pin itself and the clone's own pin;
  # - spool.rb opens a git dir with no tree, chores/runner.rb a lease's own clone, tools/subagent.rb the repository
  #   an `extends` dir names;
  # - clone/registry.rb runs `git clone` beside the clone, because a pinned git dir would become the clone's own so
  #   that none is cut; every other call it makes over the project is pinned;
  # - review/source/{local_branch,github_pr}.rb mean `LocalBranch::Checkout`, a different class.
  let(:opens_unpinned) do
    %w[isolation/walked_checkout.rb isolation/clone/guard.rb isolation/merge_coordinator/spool.rb
       isolation/clone/registry.rb chores/runner.rb tools/subagent.rb review/source/local_branch.rb
       review/source/github_pr.rb].sort
  end
  # One place builds the pin, so a site cannot drift from it. These 2 files name git's options to read a
  # command's words, never to build one.
  let(:parses_git_words) { %w[shell/named.rb approval/disclosure.rb] }

  before do
    FileUtils.mkdir_p([File.join(root, "pkg"), elsewhere])
    File.write(File.join(root, "tracked.txt"), "x\n")
    File.write(File.join(root, "pkg", "inner.txt"), "x\n")
    File.write(File.join(elsewhere, "other.txt"), "x\n")
    SeedRepo.git(root, "init", "-q")
    SeedRepo.git(root, "add", "tracked.txt")
  end

  def checkout(dir = root) = described_class.of(dir)

  def listed(dir = root) = checkout(dir).run("ls-files", "-co").stdout.split("\n")

  def toplevel(dir = root) = checkout(dir).run("rev-parse", "--show-toplevel").stdout.chomp

  it "answers as a plain checkout does when the config names nothing" do
    expect(listed).to contain_exactly("tracked.txt", "pkg/inner.txt")
  end

  it "reads the project's own tree when the config names another work tree" do
    SeedRepo.git(root, "config", "core.worktree", elsewhere)

    expect([listed, toplevel]).to eq([["pkg/inner.txt", "tracked.txt"], root])
  end

  it "reads the project's own tree when the config marks the repository bare" do
    SeedRepo.git(root, "config", "core.bare", "true")

    expect([listed, toplevel]).to eq([["pkg/inner.txt", "tracked.txt"], root])
  end

  it "answers for the top's own tree from a directory below it" do
    SeedRepo.git(root, "config", "core.worktree", elsewhere)
    pkg = File.join(root, "pkg")

    expect([listed(pkg), toplevel(pkg)]).to eq([["inner.txt"], root])
  end

  it "finds the top through a link to the root" do
    SeedRepo.git(root, "config", "core.worktree", elsewhere)
    link = File.join(@base, "link")
    File.symlink(root, link)

    expect(toplevel(link)).to eq(root)
  end

  it "runs unpinned where no .git stands at or above the directory" do
    plain = File.join(@base, "plain").tap { FileUtils.mkdir_p(_1) }

    expect(Lain::Shell::Out.ok?(checkout(plain).run("rev-parse", "--show-toplevel"))).to be(false)
  end

  it "does not let an empty .git below the top stand in for the repository" do
    FileUtils.mkdir_p(File.join(root, "pkg", ".git"))

    expect(Lain::Shell::Out.ok?(checkout(File.join(root, "pkg")).run("rev-parse", "--show-toplevel"))).to be(false)
  end

  it "questions a linked worktree through its own git file" do
    SeedRepo.git(root, "-c", "user.name=a", "-c", "user.email=a@b", "commit", "-q", "-m", "a")
    linked = File.join(@base, "linked")
    SeedRepo.git(root, "worktree", "add", "-q", linked)
    File.write(File.join(linked, "new.txt"), "x\n")
    SeedRepo.git(root, "config", "core.worktree", elsewhere)

    expect(listed(linked)).to contain_exactly("tracked.txt", "new.txt")
  end

  describe "inside a clone lain cut" do
    after { Array(@leases).each { _1.release(discard: true) } }

    it "is the clone's own checkout, which pins its own repository" do
      main = File.join(@base, "main").tap { FileUtils.mkdir_p(_1) }
      FileUtils.cp_r("#{SeedRepo.at(SeedRepo::SEED)}/.", main)
      SeedRepo.git(main, "branch", "-M", "main")
      lease = Lain::CLI::IsolationBackend.resolve("worktree", root: main).acquire("lease")
      @leases = [lease]

      expect(described_class.of(lease.origin.path)).to be_a(Lain::Isolation::Clone::Guarded)
    end
  end

  it "is the only file in lib that spells a --git-dir or --work-tree option, bar the 2 that parse git's words" do
    lib = File.expand_path("../../../lib/lain", __dir__)
    spelled = Dir.glob(File.join(lib, "**", "*.rb")).select { File.read(_1).match?(/--(?:git-dir|work-tree)\b/) }
                 .map { _1.delete_prefix("#{lib}/") }

    expect(spelled - parses_git_words).to eq(["isolation/walked_checkout.rb"])
  end

  it "is how every lib site opens a checkout, bar the ones named above" do
    lib = File.expand_path("../../../lib/lain", __dir__)
    opened = Dir.glob(File.join(lib, "**", "*.rb")).select { opens_checkout?(File.read(_1)) }
                .map { _1.delete_prefix("#{lib}/") }.sort

    expect(opened).to eq(opens_unpinned)
  end

  # Lexed, so a comment that mentions `Checkout.of` is not a site.
  def opens_checkout?(source)
    Ripper.lex(source).map { _1[1..2] }.each_cons(3).any? do |(const, name), (dot, _), (_, call)|
      const == :on_const && name == "Checkout" && dot == :on_period && call.match?(/\A(?:of|new)\z/)
    end
  end
end
