# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Isolation::Worktree::Registration, :seam do
  around do |example|
    Dir.mktmpdir("lain-registration") do |dir|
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

  let(:factory) { Lain::Shell::Out.public_method(:new) }
  let(:registry) { Lain::Isolation::Worktree::Registry.new(repo_root: @repo, shell_out_factory: factory) }
  let(:clones) { Lain::Isolation::Clone::Registry.new(repo_root: @repo, root: @root, shell_out_factory: factory) }
  let(:path) { cut("w") }
  let(:admin) { File.read(File.join(path, ".git")).delete_prefix("gitdir: ").chomp }
  let(:record) { described_class.record(path) }

  def git(dir, *) = SeedRepo.git(dir, "-c", "user.name=a", "-c", "user.email=a@b", *)

  def cut(*name)
    File.join(@root, *name).tap do |made|
      FileUtils.mkdir_p(File.dirname(made))
      registry.add(made, "HEAD", reason: "r")
    end
  end

  def opened(dir) = Lain::Isolation::WalkedCheckout.of(dir)

  def gc
    Lain::Isolation::Gc.new(repo_root: @repo, root: @root, retain_days: 0,
                            clock: -> { Time.now + (86_400 * 400) }).call
  end

  def anchors = git(@repo, "for-each-ref", "--format=%(objectname)", "refs/lain/worker/").stdout.split

  def ahead(dir)
    File.write(File.join(dir, "README"), "ahead\n")
    git(dir, "commit", "-q", "-am", "ahead")
    git(dir, "rev-parse", "HEAD").stdout.strip
  end

  def release(dir) = Lain::Isolation::Worktree::Release.new(registry:, clock: -> { Time.now }).call(dir)

  describe "where a record is believed" do
    [%w[w], %w[retained w], %w[verify w], %w[children w], %w[children retained w]].each do |name|
      it "is believed at #{name.join("/")} under a lease root" do
        expect(opened(cut(*name))).to be_a(Lain::Isolation::Worktree::Leased)
      end
    end

    [%w[w sub], %w[other w], %w[retained w sub], %w[children other w]].each do |name|
      it "is not believed at #{name.join("/")}" do
        expect(described_class.at(cut(*name))).to be_nil
      end
    end

    it "is not believed outside lain's lease container" do
      outside = File.join(@base, "outside", "w")
      FileUtils.mkdir_p(File.dirname(outside))
      registry.add(outside, "HEAD", reason: "r")

      expect([described_class.at(outside), File.exist?(described_class.record(outside))]).to eq([nil, false])
    end

    it "is asked after the clone that holds the directory" do
      clone = Lain::Isolation::Clone.new(
        repo_root: @repo, root: @root, base: Lain::Isolation::WorkingBranch.checked_out(repo_root: @repo)
      ).acquire("c").origin.path
      described_class.write(clone, common: File.join(@base, "evil"), admin: File.join(@base, "evil", "admin"))
      landing = Lain::Isolation::WalkedCheckout.landing(
        clone, identity: Lain::Isolation::GitIdentity.new(name: "a", email: "a@b")
      )

      expect([opened(clone).class, Lain::Isolation::Checkout.of(clone).class, landing.class])
        .to eq([Lain::Isolation::Clone::Guarded, Lain::Isolation::Clone::Guarded,
                Lain::Isolation::WalkedCheckout::ClonedLanding])
    end

    it "is believed for a lease reached through a link" do
      File.symlink(path, File.join(@base, "way"))

      expect(opened(File.join(@base, "way"))).to be_a(Lain::Isolation::Worktree::Leased)
    end

    it "is believed under a state home that is a link, however the lease is spelled" do
      real = File.join(@base, "state").tap { FileUtils.mkdir_p(_1) }
      File.symlink(real, File.join(@base, "linked-state"))
      with_env("XDG_STATE_HOME" => File.join(@base, "linked-state")) do
        @linked = Lain::CLI::IsolationBackend.worktree_root(@repo, paths: Lain::Paths.new)
        made = File.join(@linked, "w")
        FileUtils.mkdir_p(@linked)
        registry.add(made, "HEAD", reason: "r")

        expect([made, File.realpath(made)].map { opened(_1).class })
          .to all(eq(Lain::Isolation::Worktree::Leased))
      end
    end

    it "is not believed for a lease root itself" do
      path
      described_class.write(@root, common: @base, admin: @base)

      expect(described_class.at(@root)).to be_nil
    ensure
      FileUtils.rm_f(described_class.record(@root))
    end

    it "does not take a record planted inside a lease for one of lain's" do
      nested = File.join(path, "sub").tap { FileUtils.mkdir_p(_1) }
      File.write(described_class.record(nested), "#{@base}\n#{@base}\n")

      expect(described_class.enclosing(nested).path).to eq(path)
    end
  end

  describe "a record that is there but cannot be believed" do
    {
      "is truncated" => ->(file) { File.write(file, File.read(file).lines.first) },
      "is empty" => ->(file) { File.write(file, "") },
      "names an empty admin dir" => ->(file) { File.write(file, "#{File.read(file).lines.first}\n") },
      "holds a line too many" => ->(file) { File.write(file, "x\n", mode: "a") },
      "cannot be read" => ->(file) { File.chmod(0, file) },
      "is a FIFO" => ->(file) { File.delete(file) && File.mkfifo(file) },
      "is a directory" => ->(file) { File.delete(file) && Dir.mkdir(file) },
      "is a link" => lambda { |file|
        FileUtils.mv(file, "#{file}.moved")
        File.symlink("#{file}.moved", file)
      }
    }.each do |what, act|
      it "runs no git where the record #{what}" do
        act.call(record)
        shell = opened(path).run("rev-parse", "HEAD")

        expect([shell.exitstatus, shell.stderr]).to match([1, /record.*a human must look/])
      ensure
        File.chmod(0o600, record) if File.file?(record)
      end
    end

    it "runs no git when this process has no descriptor left to read it" do
      path
      allow(File).to receive(:binread).and_call_original
      allow(File).to receive(:binread).with(record).and_raise(Errno::EMFILE)

      expect(opened(path).run("rev-parse", "HEAD").stderr).to include("a human must look")
    end

    it "runs no git where another user owns the record" do
      path
      real = File.lstat(record)
      allow(File).to receive(:lstat).and_call_original
      allow(File).to receive(:lstat).with(record).and_return(instance_double(File::Stat, file?: true, owned?: false,
                                                                                         ino: real.ino))

      expect(opened(path).run("rev-parse", "HEAD").stderr).to include("a human must look")
    end

    it "keeps such a tree, whatever the caller asked" do
      File.write(record, "")

      expect([Lain::Isolation::Worktree::Release.new(registry:, clock: -> { Time.now }).call(path, discard: true),
              File.exist?(path)]).to eq([:retained, true])
    end

    it "reads a missing record, or a missing directory above it, as no registration" do
      File.delete(record)

      expect([described_class.at(path), described_class.at(File.join(@root, "gone", "w"))]).to eq([nil, nil])
    end
  end

  it "publishes a record whole, readable by its owner alone" do
    renamed = []
    allow(File).to(receive(:rename).and_wrap_original do |real, *args|
      renamed << args.last
      real.call(*args)
    end)

    expect([File.stat(record).mode & 0o777, renamed.include?(record)]).to eq([0o600, true])
  end

  it "cuts nothing at a path a record cannot name" do
    FileUtils.mkdir_p(@root)
    odd = File.join(@root, "a\nb")
    asked = []
    recording = ->(*argv, **options) { asked << argv and Lain::Shell::Out.new(*argv, **options) }
    shell = Lain::Isolation::Worktree::Registry.new(repo_root: @repo, shell_out_factory: recording)
                                               .add(odd, "HEAD", reason: "r")

    expect([shell.exitstatus, shell.stderr, asked.any? { _1.include?("add") }]).to match([1, /line break/, false])
  end

  it "cuts nothing when the record cannot be written" do
    FileUtils.mkdir_p(described_class.record(File.join(@root, "w")))
    shell = registry.add(File.join(@root, "w"), "HEAD", reason: "r")

    expect([shell.exitstatus, File.exist?(File.join(@root, "w")), registry.entries.map(&:path)])
      .to eq([1, false, [@repo]])
  end

  it "cuts nothing when git made no admin directory that names the tree" do
    FileUtils.mkdir_p(@root)
    losing = lambda do |*argv, **options|
      Lain::Shell::Out.new(*argv, **options).tap do |shell|
        next unless argv.include?("add")

        real = shell.method(:run_command)
        shell.define_singleton_method(:run_command) do
          admins = "#{argv[argv.index("-C") + 1]}/.git/worktrees/*/gitdir"
          real.call.tap { Dir.glob(admins).each { |gitdir| File.write(gitdir, "/x\n") } }
        end
      end
    end
    lossy = Lain::Isolation::Worktree::Registry.new(repo_root: @repo, shell_out_factory: losing)

    expect(lossy.add(File.join(@root, "w"), "HEAD", reason: "r").stderr).to include("no admin directory")
  end

  describe "#mismatch" do
    def registration = described_class.at(path)

    it "is empty for a tree that still matches" do
      expect(registration.mismatch).to eq("")
    end

    it "is empty for a tree whose pointers are relative" do
      git(@repo, "config", "worktree.useRelativePaths", "true")

      expect([File.read(File.join(path, ".git")).include?(".."), registration.mismatch]).to eq([true, ""])
    end

    it "names a tree that became a link" do
      path
      FileUtils.mv(path, "#{path}.away")
      File.symlink("#{path}.away", path)

      expect(registration.mismatch).to include("is not a directory")
    end

    it "names a pointer that reaches the admin dir through a link" do
      File.symlink(admin, File.join(@base, "way"))
      File.write(File.join(path, ".git"), "gitdir: #{@base}/way\n")

      expect(registration.mismatch).to include("is not the pointer lain registered")
    end

    it "names an admin dir that became a link" do
      dir = admin
      registration
      FileUtils.mv(dir, "#{dir}.away")
      File.symlink("#{dir}.away", dir)

      expect(registration.mismatch).to include("does not name #{path} back")
    end

    %w[gitdir commondir].each do |name|
      it "names an admin dir whose #{name} became a link to the same words" do
        file = File.join(admin, name)
        FileUtils.mv(file, File.join(@base, name))
        File.symlink(File.join(@base, name), file)

        expect(registration.mismatch).to include(name == "gitdir" ? "back" : "does not name its repository")
      end
    end

    describe "over a config.worktree" do
      def given(body)
        File.write(File.join(@repo, ".git", "config.worktree"), body)
        File.write(File.join(admin, "config.worktree"), body)
      end

      it "is empty for the repository's own bytes" do
        given("[a]\n\tb = c\n")

        expect(registration.mismatch).to eq("")
      end

      it "names one that became a link to the repository's own" do
        given("[a]\n\tb = c\n")
        File.delete(File.join(admin, "config.worktree"))
        File.symlink(File.join(@repo, ".git", "config.worktree"), File.join(admin, "config.worktree"))

        expect(registration.mismatch).to include("config.worktree")
      end

      it "names one whose repository's own became a link" do
        given("[a]\n\tb = c\n")
        own = File.join(@repo, ".git", "config.worktree")
        FileUtils.mv(own, File.join(@base, "own"))
        File.symlink(File.join(@base, "own"), own)

        expect(registration.mismatch).to include("config.worktree")
      end

      it "names a link to nowhere" do
        File.symlink("nowhere", File.join(admin, "config.worktree"))

        expect(registration.mismatch).to include("config.worktree")
      end
    end
  end

  describe "a race after the check" do
    def planted
      File.join(@base, "planted").tap do |dir|
        FileUtils.mkdir_p(dir)
        git(dir, "init", "-q")
        git(dir, "commit", "-q", "--allow-empty", "-m", "planted")
      end
    end

    def head_after
      racing = ->(*argv, **options) { yield && Lain::Shell::Out.new(*argv, **options) }
      Lain::Isolation::WalkedCheckout.of(path, shell_out_factory: racing).run("rev-parse", "HEAD").stdout.strip
    end

    it "does not follow a pointer changed as git starts" do
      wanted = git(path, "rev-parse", "HEAD").stdout.strip
      target = planted

      expect(head_after { File.write(File.join(path, ".git"), "gitdir: #{target}/.git\n") }).to eq(wanted)
    end

    it "does not follow a commondir changed as git starts" do
      target = planted
      git(target, "config", "planted.key", "here")
      racing = lambda do |*argv, **options|
        File.write(File.join(admin, "commondir"), "#{target}/.git\n")
        Lain::Shell::Out.new(*argv, **options)
      end
      read = Lain::Isolation::WalkedCheckout.of(path, shell_out_factory: racing).run("config", "--get", "planted.key")

      expect(read.stdout).to eq("")
    end
  end

  describe "a tampered tree" do
    def tamper(dir = path) = File.write(File.join(dir, ".git"), "gitdir: /nowhere\n")

    it "is tampered as a link to nowhere, and its record stays while the link does" do
      path
      FileUtils.mv(path, "#{path}.away")
      File.symlink("nowhere", path)
      registry.unlock(path)
      registry.remove(path)

      expect([registry.tampered?(path), File.exist?(record)]).to eq([true, true])
    end

    it "is not reaped as abandoned, whoever holds its lock" do
      tamper
      lock = registry.entries.find { _1.path == path }.lock

      expect([lock.abandoned?(nil), lock.held?(nil), lock.aged_from(:cut)]).to eq([false, true, :cut])
    end

    it "is claimed by its registered admin dir, not by what its pointer names" do
      other = cut("other")
      path
      entry = registry.entries.find { _1.path == path }
      FileUtils.cp(File.join(other, ".git"), File.join(path, ".git"))

      expect([registry.claim(entry), File.exist?(File.join(admin, "locked"))]).to eq([true, true])
      expect(registry.entries.find { _1.path == path }.seal).to eq("")
    end

    it "is not claimed through an admin dir its pointer names and that names it back" do
      path
      entry = registry.entries.find { _1.path == path }
      evil = File.join(@base, "evil").tap { FileUtils.mkdir_p(_1) }
      File.write(File.join(evil, "gitdir"), "#{path}/.git\n")
      File.write(File.join(evil, "locked"), "r\n")
      registered = admin
      File.write(File.join(path, ".git"), "gitdir: #{evil}\n")
      registry.claim(entry)

      expect([File.exist?(File.join(evil, "locked")), File.exist?(File.join(registered, "locked"))])
        .to eq([true, false])
    end

    it "is kept when the commit its HEAD names is one the repository lacks" do
      File.write(File.join(admin, "HEAD"), "#{"1" * 40}\n")
      tamper

      expect([release(path), File.exist?(path), anchors]).to eq([:retained, true, []])
    end

    it "still says which branch a rebase in it will rewrite" do
      FileUtils.mkdir_p(File.join(admin, "rebase-merge"))
      File.write(File.join(admin, "rebase-merge", "head-name"), "refs/heads/kept\n")
      tamper

      expect(registry.rebasing(path)).to eq("refs/heads/kept")
    end

    it "has its commit anchored from the HEAD its admin dir holds" do
      commit = ahead(path)
      tamper
      release(path)

      expect(anchors).to eq([commit])
    end

    it "anchors nothing for a HEAD that names a branch, which holds the commit itself" do
      git(path, "switch", "-q", "-c", "b")
      ahead(path)
      tamper
      release(path)

      expect(anchors).to eq([])
    end

    it "anchors the commit of a HEAD that names a ref no branch holds" do
      commit = ahead(path)
      git(@repo, "update-ref", "refs/odd/x", commit)
      File.write(File.join(admin, "HEAD"), "ref: refs/odd/x\n")
      tamper
      2.times { release(path) }
      named = Lain::Isolation::Worktree::Handback::Naming.new("w #{commit}").ref

      expect([anchors, git(@repo, "for-each-ref", "--format=%(refname)", "refs/lain/worker/").stdout.split])
        .to eq([[commit], [named]])
    end

    it "does not read a HEAD that is a link, or words that name no commit" do
      head = File.join(admin, "HEAD")
      commit = ahead(path)
      File.write(File.join(@base, "words"), "#{commit}\n")
      File.delete(head)
      File.symlink(File.join(@base, "words"), head)
      tamper
      linked = [release(path), anchors]
      File.delete(head)
      File.write(head, "--all\n")

      expect([linked, release(path), anchors, described_class.at(path).recorded_head])
        .to eq([[:retained, []], :retained, [], ""])
    end

    it "is reported by the reaper when its admin dir is gone, with nothing anchored" do
      FileUtils.rm_rf(admin)
      released = release(path)
      reports = gc.select { _1.name == path }.map(&:reason)

      expect([released, reports]).to match([:retained, [/nothing could be anchored.*a human must look/]])
    end

    it "is reported by the reaper when its admin dir names another tree" do
      File.write(File.join(admin, "gitdir"), "#{@base}/elsewhere/.git\n")

      expect(gc.select { _1.name == path }.map(&:reason)).to match([/a human must look/])
    end

    it "is reported once" do
      tamper

      expect(gc.select { _1.name == path }.size).to eq(1)
    end

    it "is cleared by the steps its refusal names" do
      tamper
      why = registry.entries.find { _1.path == path }.lock.why(nil)
      steps = why.scan(/`([^`]+)`/).flatten
      steps.each do |step|
        Lain::Shell::Out.new("/bin/sh", "-c", step, cwd: @repo, environment: Lain::GitEnv::SCRUB).run_command
      end
      shell = registry.add(path, "HEAD", reason: "r")

      expect([steps.size, shell.exitstatus]).to eq([3, 0])
    end

    it "does not stop the reaper from judging the others" do
      other = cut("other")
      registry.unlock(other)
      tamper

      expect(gc.map(&:name)).to include(path, other)
    end
  end

  it "leaves no record for a tree it moved, and none at a target it could not move to" do
    registry.unlock(path)
    moved = File.join(@root, "retained", "m")
    FileUtils.mkdir_p(File.dirname(moved))
    registry.move(path, moved)
    refused = File.join(@root, "absent", "deep", "x")
    blocked = File.join(@root, "retained", "file").tap { File.write(_1, "") }
    registry.move(moved, blocked)

    expect([record, described_class.record(moved), described_class.record(blocked),
            described_class.record(refused)].map { File.exist?(_1) }).to eq([false, true, false, false])
  end

  describe "beside a clone" do
    def clone_backend
      Lain::Isolation::Clone.new(repo_root: @repo, root: @root,
                                 base: Lain::Isolation::WorkingBranch.checked_out(repo_root: @repo))
    end

    it "is dropped when a clone is cut at its path" do
      clone = clone_backend.acquire("c")
      stale = clone.origin.path
      clone.release
      registry.add(stale, "HEAD", reason: "r")
      git(@repo, "worktree", "remove", "-f", "-f", stale)
      again = clone_backend.acquire("c").origin.path

      expect([again, File.exist?(described_class.record(again)), opened(again).class])
        .to eq([stale, false, Lain::Isolation::Clone::Guarded])
    end

    it "drops a clone's record when a worktree is cut at its path" do
      stale = File.join(@root, "w")
      FileUtils.mkdir_p(@root)
      File.write(Lain::Isolation::Clone::Guard.record(stale), "#{@repo}/.git/objects\n\n")

      expect([opened(path).class, opened(path).run("status").exitstatus])
        .to eq([Lain::Isolation::Worktree::Leased, 0])
    end

    {
      "an empty directory" => ->(dir) { Dir.mkdir("#{dir}/.git") },
      "a link to a directory" => ->(dir) { File.symlink(Dir.mkdir("#{dir}/d") && "#{dir}/d", "#{dir}/.git") },
      "a link to a whole repository" => ->(dir) { File.symlink("#{dir}/.git-away", "#{dir}/.git") },
      "a file" => ->(dir) { File.write("#{dir}/.git", "gitdir: x\n") },
      "a FIFO" => ->(dir) { File.mkfifo("#{dir}/.git") },
      "gone" => ->(_dir) {},
      "a repository whose HEAD git cannot read" => lambda { |dir|
        FileUtils.cp_r("#{dir}/.git-away", "#{dir}/.git")
        File.write("#{dir}/.git/HEAD", "words\n")
      }
    }.each do |what, act|
      it "keeps a clone whose .git is #{what}, and goes on to the others" do
        backend = clone_backend
        broken = backend.acquire("broken")
        other = backend.acquire("other")
        FileUtils.mv(File.join(broken.origin.path, ".git"), File.join(broken.origin.path, ".git-away"))
        act.call(broken.origin.path)
        broken.release(discard: !what.include?("HEAD"))
        other.release
        judged = gc.select { _1.name == broken.origin.path }

        expect([backend.retained?(broken.origin.path), File.exist?(broken.origin.path),
                File.exist?(other.origin.path), judged.map(&:reason)])
          .to match([true, true, false, [/a human must look/]])
      end
    end

    it "keeps a clone that became a link, removes nothing through it, and reports it" do
      backend = clone_backend
      held = backend.acquire("c")
      outside = File.join(@base, "outside").tap { FileUtils.mkdir_p(_1) }
      File.write(File.join(outside, "keep"), "k\n")
      FileUtils.mv(held.origin.path, "#{held.origin.path}.away")
      File.symlink(outside, held.origin.path)
      held.release(discard: true)

      expect([backend.retained?(held.origin.path), File.exist?(File.join(outside, "keep")),
              gc.select { _1.name == held.origin.path }.map(&:reason)])
        .to match([true, true, [/a human must look/]])
    end

    {
      "whose .git is a link to a repository" => lambda { |dir|
        FileUtils.mv("#{dir}/.git", "#{dir}-git")
        File.symlink("#{dir}-git", "#{dir}/.git")
      },
      "whose HEAD is a link" => lambda { |dir|
        FileUtils.mv("#{dir}/.git/HEAD", "#{dir}-head")
        File.symlink("#{dir}-head", "#{dir}/.git/HEAD")
      },
      "whose objects is a link" => lambda { |dir|
        FileUtils.mv("#{dir}/.git/objects", "#{dir}-objects")
        File.symlink("#{dir}-objects", "#{dir}/.git/objects")
      },
      "whose refs is a link" => lambda { |dir|
        FileUtils.mv("#{dir}/.git/refs", "#{dir}-refs")
        File.symlink("#{dir}-refs", "#{dir}/.git/refs")
      },
      "that is a link to a clone" => lambda { |dir|
        FileUtils.mv(dir, "#{dir}-away")
        File.symlink("#{dir}-away", dir)
      }
    }.each do |what, act|
      it "runs no git in a clone #{what}, whoever asks" do
        path = clone_backend.acquire("c").origin.path
        act.call(path)

        expect([Lain::Isolation::Clone::Guard.refusal(path), opened(path).run("status").stderr,
                clones.entries.find { _1.path == path }.lock.why(nil)]).to all(include("a human must look"))
      end
    end

    it "does not call a clone tampered when git itself could not be run" do
      clone_backend.acquire("c")
      failing = ->(*, **) { raise Lain::Isolation::Checkout::Failed, "git is unavailable" }
      blind = Lain::Isolation::Clone::Registry.new(repo_root: @repo, root: @root, shell_out_factory: failing)

      expect { blind.entries }.to raise_error(Lain::Isolation::Checkout::Failed, /unavailable/)
    end

    it "names the way out of a tampered clone, and it works" do
      backend = clone_backend
      held = backend.acquire("c")
      FileUtils.mkdir_p(File.join(held.origin.path, ".git", "modules"))
      held.release
      why = clones.entries.find { _1.path == held.origin.path }.lock.why(nil)
      why.scan(/`([^`]+)`/).flatten.each do |step|
        Lain::Shell::Out.new("/bin/sh", "-c", step, cwd: @repo, environment: Lain::GitEnv::SCRUB).run_command
      end

      expect([why.scan("`").size, clone_backend.acquire("c").origin.path]).to eq([2, held.origin.path])
    end
  end
end
