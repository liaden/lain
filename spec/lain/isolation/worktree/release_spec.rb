# frozen_string_literal: true

require "tmpdir"
require "fileutils"

RSpec.describe Lain::Isolation::Worktree::Release, :seam do
  around do |example|
    Dir.mktmpdir("lain-repo") do |repo|
      Dir.mktmpdir("lain-outside") do |outside|
        @repo_root = File.realpath(repo)
        @outside = File.realpath(outside)
        # Under lain's lease container, the one tree whose records lain trusts.
        @root = Lain::CLI::IsolationBackend.worktree_root(@repo_root, paths: Lain::Paths.new)
        FileUtils.cp_r("#{SeedRepo.at({ "README" => "seed\n" })}/.", @repo_root)
        example.run
      ensure
        FileUtils.rm_rf(@root) if @root
      end
    end
  end

  let(:base) { Lain::Isolation::WorkingBranch.checked_out(repo_root: @repo_root) }
  let(:backend) { Lain::Isolation::Worktree.new(repo_root: @repo_root, root: @root, base:) }
  let(:registry) { Lain::Isolation::Worktree::Registry.new(repo_root: @repo_root, shell_out_factory: Lain::Shell::Out.public_method(:new)) }
  let(:release) { described_class.new(registry:, clock: -> { Time.utc(2026, 9, 1) }) }

  def checkout_with_uncommitted_work
    lease = backend.acquire("worker-1")
    path = lease.origin.path
    File.write(File.join(path, "README"), "modified\n")
    File.write(File.join(path, "new.txt"), "written\n")
    path
  end

  describe "#call" do
    it "retains a checkout with uncommitted work by default" do
      path = checkout_with_uncommitted_work

      expect([release.call(path), File.exist?(File.join(path, "new.txt"))]).to eq([:retained, true])
    end

    it "removes a checkout with uncommitted work when told to discard it" do
      path = checkout_with_uncommitted_work

      expect([release.call(path, discard: true), File.exist?(path)]).to eq([:removed, false])
    end

    it "deregisters a discarded checkout from git" do
      path = checkout_with_uncommitted_work
      release.call(path, discard: true)

      listed = SeedRepo.git(@repo_root, "worktree", "list", "--porcelain").stdout

      expect(listed).not_to include(path)
    end
  end

  describe "in a tree a child wrote" do
    let(:lease) { backend.acquire("worker-1") }
    let(:path) { lease.origin.path }
    let(:admin) { File.read(File.join(path, ".git")).delete_prefix("gitdir: ").chomp }
    let(:marker) { File.join(@outside, "marker-ran") }
    let(:program) do
      File.join(@outside, "program.sh").tap do |file|
        File.write(file, "#!/bin/sh\ntouch '#{marker}'\ncat\n")
        File.chmod(0o755, file)
      end
    end

    def git(dir, *) = SeedRepo.git(dir, *)

    def configure(dir)
      { "core.fsmonitor" => program, "filter.planted.clean" => program, "filter.planted.process" => program,
        "core.hooksPath" => hooks }.each { |key, value| git(dir, "config", key, value) }
    end

    def hooks
      File.join(@outside, "planted-hooks").tap do |dir|
        FileUtils.mkdir_p(dir)
        %w[reference-transaction post-index-change post-checkout].each do |name|
          FileUtils.cp(program, File.join(dir, name))
        end
      end
    end

    def planted_repository
      dir = File.join(@outside, "planted").tap { FileUtils.mkdir_p(_1) }
      git(dir, "init", "-q")
      FileUtils.mkdir_p(File.join(dir, ".git", "info"))
      File.write(File.join(dir, ".git", "info", "attributes"), "* filter=planted\n")
      File.write(File.join(dir, "README"), "planted\n")
      git(dir, "add", "README")
      configure(dir)
      File.join(dir, ".git")
    end

    def point_at(target)
      File.delete(File.join(path, ".git"))
      File.write(File.join(path, ".git"), "gitdir: #{target}\n")
    end

    def tree_of_its_own
      git_dir = planted_repository
      File.delete(File.join(path, ".git"))
      FileUtils.cp_r(git_dir, File.join(path, ".git"))
    end

    def linked_pointer
      FileUtils.mv(File.join(path, ".git"), File.join(@outside, "pointer"))
      File.symlink(File.join(@outside, "pointer"), File.join(path, ".git"))
    end

    tampering = {
      "a pointer to another repository" => -> { point_at(planted_repository) },
      "a pointer that is a git dir of its own" => -> { tree_of_its_own },
      "a pointer that is a link" => -> { linked_pointer },
      "a pointer that is gone" => -> { File.delete(File.join(path, ".git")) },
      "an admin dir that names another common dir" =>
        -> { admin.then { File.write(File.join(_1, "commondir"), "#{planted_repository}\n") } },
      "an admin dir that names another tree" =>
        -> { admin.then { File.write(File.join(_1, "gitdir"), File.join(@outside, "other", ".git\n")) } },
      "an admin dir holding a config of its own" =>
        -> { admin.then { File.write(File.join(_1, "config.worktree"), "[core]\n\tfsmonitor = #{program}\n") } }
    }

    tampering.each do |what, act|
      it "keeps the tree and runs nothing for #{what}" do
        instance_exec(&act)
        File.write(File.join(path, "README"), "worked\n")

        expect([release.call(path), File.read(File.join(path, "README")), File.exist?(marker)])
          .to eq([:retained, "worked\n", false])
      end

      it "keeps the tree even when told to discard it for #{what}" do
        instance_exec(&act)

        expect([release.call(path, discard: true), File.exist?(path), File.exist?(marker)])
          .to eq([:retained, true, false])
      end
    end

    it "lists a tampered tree as held, for a human to look at" do
      point_at(planted_repository)
      listed = registry.entries.find { _1.path == path }

      expect([listed.lock.held?(nil), listed.lock.why(nil)])
        .to match([true, /\.git is not the pointer lain registered.*a human must look/])
    end

    it "keeps holding a moved tree to the repository it was cut from" do
      moved = File.join(@root, "moved")
      registry.unlock(path)
      registry.move(path, moved)
      File.write(File.join(moved, ".git"), "gitdir: #{planted_repository}\n")

      expect([release.call(moved), File.exist?(marker)]).to eq([:retained, false])
    end

    it "does not fetch from a tampered tree to anchor a commit the repository lacks" do
      File.write(File.join(admin, "HEAD"), "#{"1" * 40}\n")
      point_at(planted_repository)
      git_dir = File.join(@outside, "planted", ".git")
      git(git_dir, "config", "uploadpack.allowAnySHA1InWant", "true")
      checkout = Lain::Isolation::WalkedCheckout.of(@repo_root)

      expect(checkout.fold_in(path, "1" * 40).stderr).to include("a human must look")
    end

    it "runs no filter, hook or fsmonitor the repository's config names over a changed file" do
      path
      configure(@repo_root)
      File.write(File.join(path, ".gitattributes"), "* filter=planted\n")
      File.write(File.join(path, "README"), "SEED\n")

      expect([release.call(path), File.exist?(marker)]).to eq([:retained, false])
    end

    it "runs no filter that info/attributes selects" do
      path
      configure(@repo_root)
      File.write(File.join(@repo_root, ".git", "info", "attributes").tap { FileUtils.mkdir_p(File.dirname(_1)) },
                 "* filter=planted\n")
      FileUtils.touch(File.join(path, "README"), mtime: Time.utc(2020))

      expect([release.call(path), File.exist?(marker)]).to eq([:removed, false])
    end

    it "keeps a populated submodule and runs nothing its git dir names" do
      sub = File.join(path, "sub").tap { FileUtils.mkdir_p(_1) }
      git(sub, "init", "-q")
      git(sub, "-c", "user.name=a", "-c", "user.email=a@b", "commit", "-q", "--allow-empty", "-m", "a")
      File.write(File.join(sub, "inner"), "inner\n")
      git(sub, "add", "inner")
      commit = git(sub, "rev-parse", "HEAD").stdout.strip
      git(path, "update-index", "--add", "--cacheinfo", "160000,#{commit},sub")
      File.write(File.join(path, ".gitmodules"), "[submodule \"sub\"]\n\tpath = sub\n\turl = x\n\tignore = none\n")
      git(path, "add", ".gitmodules")
      git(path, "-c", "user.name=a", "-c", "user.email=a@b", "commit", "-q", "-m", "gitlink")
      configure(sub)
      File.write(File.join(sub, ".git", "info", "attributes"), "* filter=inner\n")
      git(sub, "config", "filter.inner.clean", program)
      File.write(File.join(sub, "inner"), "INNER\n")
      git(@repo_root, "config", "status.submoduleSummary", "true")

      expect([release.call(path), File.exist?(marker)]).to eq([:retained, false])
    end

    it "keeps a staged gitlink" do
      git(path, "update-index", "--add", "--cacheinfo", "160000,#{"2" * 40},sub")
      FileUtils.mkdir_p(File.join(path, "sub"))

      expect(release.call(path)).to eq(:retained)
    end

    it "releases a clean tree" do
      expect([release.call(path), File.exist?(path), Dir.children(@root)]).to eq([:removed, false, []])
    end

    it "releases a clean tree that holds an unpopulated submodule" do
      git(@repo_root, "update-index", "--add", "--cacheinfo", "160000,#{"2" * 40},sub")
      git(@repo_root, "-c", "user.name=a", "-c", "user.email=a@b", "commit", "-q", "-m", "gitlink")

      expect(release.call(path)).to eq(:removed)
    end

    it "releases a clean tree whose repository keeps a config.worktree" do
      git(@repo_root, "config", "extensions.worktreeConfig", "true")
      git(@repo_root, "config", "--worktree", "core.sparseCheckout", "false")

      expect(release.call(path)).to eq(:removed)
    end

    it "keeps a tree whose one change is line endings the project's attributes ignore" do
      git(@repo_root, "config", "core.autocrlf", "true")
      File.write(File.join(@repo_root, ".gitattributes"), "* -text\n")
      git(@repo_root, "add", ".gitattributes")
      git(@repo_root, "-c", "user.name=a", "-c", "user.email=a@b", "commit", "-q", "-m", "a")
      File.binwrite(File.join(path, "README"), "seed\r\n")

      expect(release.call(path)).to eq(:retained)
    end

    it "keeps the commits of an ahead tree on an anchor" do
      File.write(File.join(path, "README"), "ahead\n")
      git(path, "-c", "user.name=a", "-c", "user.email=a@b", "commit", "-q", "-am", "ahead")
      commit = git(path, "rev-parse", "HEAD").stdout.strip

      released = release.call(path)
      anchors = git(@repo_root, "for-each-ref", "--format=%(objectname)", "refs/lain/worker/").stdout

      expect([released, anchors]).to eq([:removed, "#{commit}\n"])
    end

    it "names a dirty tree as retained" do
      File.write(File.join(path, "new.txt"), "written\n")
      lease.release

      expect([backend.retained?(path), registry.entries.find { _1.path == path }.lock])
        .to match([true, an_instance_of(Lain::Isolation::LeaseLock::Retained)])
    end

    describe "for every other git lain runs there" do
      before { point_at(planted_repository) }

      it "hands nothing back" do
        handback = Lain::Isolation::Worktree::Handback.new(repo_root: @repo_root, base:)

        expect([handback.call(lease, worker_id: "worker-1").kind, File.exist?(marker)]).to eq([:failed, false])
      end

      it "syncs nothing" do
        synced = Lain::Isolation::SelfSync.new(base:).unasked(lease, worker_id: "worker-1")

        expect([synced.outcome, File.exist?(marker)]).to eq([:failed, false])
      end

      it "checks nothing" do
        tree = Lain::Isolation::WorkerChecks::Tree.new(path, base:, box: Lain::Isolation::HostBox::EnvOnly,
                                                             shell_out_factory: Lain::Shell::Out.public_method(:new))

        expect { tree.dirty? }.to raise_error(Lain::Error, /a human must look/)
        expect(File.exist?(marker)).to be(false)
      end

      it "snapshots nothing" do
        snapshot = Lain::Isolation::Gc::Snapshot.new(path, git: Lain::Isolation::WalkedCheckout.of(path))

        expect { snapshot.commit }.to raise_error(Lain::Isolation::Gc::Unanchored, /a human must look/)
        expect(File.exist?(marker)).to be(false)
      end

      it "is kept by the reaper, which says why" do
        registry.unlock(path)
        kept = Lain::Isolation::Gc.new(repo_root: @repo_root, root: @root, retain_days: 0,
                                       clock: -> { Time.now + (86_400 * 400) }).call

        expect([kept.find { _1.name == path }&.reason, File.exist?(marker)]).to match([/a human must look/, false])
      end
    end

    it "leaves a repository lain did not cut in its lease root alone" do
      FileUtils.mkdir_p(@root)
      FileUtils.mv(File.dirname(planted_repository), File.join(@root, "planted"))
      Lain::Isolation::Gc.new(repo_root: @repo_root, root: @root, retain_days: 0,
                              clock: -> { Time.now + (86_400 * 400) }).call

      expect([File.exist?(File.join(@root, "planted", "README")), File.exist?(marker)]).to eq([true, false])
    end

    it "does not take a tree whose pointer became a git dir for a clone lease to reap" do
      tree_of_its_own
      registry.unlock(path)
      reaped = Lain::Isolation::Gc.new(repo_root: @repo_root, root: @root, retain_days: 0,
                                       clock: -> { Time.now + (86_400 * 400) }).call

      expect([reaped.select { _1.name == path }.map(&:reason), File.exist?(marker)])
        .to match([[/a human must look/], false])
    end

    it "puts a snapshot's raw bytes back over an attribute that would convert them" do
      File.write(File.join(path, ".gitattributes"), "*.txt working-tree-encoding=UTF-16LE\n")
      bytes = "caf\u00e9\n".encode("UTF-16LE").b
      File.binwrite(File.join(path, "wide.txt"), bytes)
      tree = Lain::Isolation::WalkedCheckout.of(path)
      commit = Lain::Isolation::Gc::Snapshot.new(path, git: tree).commit
      File.delete(File.join(path, "wide.txt"))
      tree.run!("read-tree", "-u", "--reset", commit, error: Lain::Error, **tree.raw)

      expect(File.binread(File.join(path, "wide.txt"))).to eq(bytes)
    end

    it "lands in the tree through the repository's own hooks, never one the tree holds" do
      identity = Lain::Isolation::GitIdentity.new(name: "a", email: "a@b")
      FileUtils.cp_r(hooks, File.join(path, ".hooks"))
      ran = [".hooks", File.join(path, ".hooks"), hooks].map do |configured|
        git(@repo_root, "config", "core.hooksPath", configured)
        Lain::Isolation::WalkedCheckout.landing(path, identity:).run("checkout", "--quiet", "--detach", "HEAD")
        File.exist?(marker)
      end

      expect(ran).to eq([false, false, true])
    end

    it "runs no filter configured after lain listed the ones to blank" do
      File.write(File.join(path, ".gitattributes"), "* filter=planted\n")
      File.write(File.join(path, "README"), "SEED\n")
      racing = lambda do |*argv, **options|
        configure(@repo_root) if argv.include?("status")
        Lain::Shell::Out.new(*argv, **options)
      end
      Lain::Isolation::WalkedCheckout.of(path, shell_out_factory: racing).run("status", "--porcelain")

      expect(File.exist?(marker)).to be(false)
    end

    # `write-tree` filters a file whose stat is too new to trust, which no fixture can time.
    it "reads no attribute for a command that may compare a file with the index" do
      spawned = []
      recording = lambda do |*argv, **options|
        spawned << [argv, options.fetch(:environment)]
        Lain::Shell::Out.new(*argv, **options)
      end
      tree = Lain::Isolation::WalkedCheckout.of(path, shell_out_factory: recording)
      unread = %w[write-tree ls-files].map { |command| tree.run(command) && spawned.last.last["GIT_ATTR_SOURCE"] }

      expect(unread).to eq(["4b825dc642cb6eb9a060e54bf8d69288fbee4904"] * 2)
    end

    it "snapshots raw bytes through no filter" do
      path
      configure(@repo_root)
      File.write(File.join(path, ".gitattributes"), "* filter=planted\n")
      git(@repo_root, "config", "core.autocrlf", "input")
      File.binwrite(File.join(path, "README"), "raw\r\n")
      snapshot = Lain::Isolation::Gc::Snapshot.new(path, git: Lain::Isolation::WalkedCheckout.of(path))
      commit = snapshot.commit

      expect([File.exist?(marker), Lain::Shell::Out.new("git", "-C", @repo_root, "-c", "core.fsmonitor=false", "show",
                                                        "#{commit}:README", environment: SeedRepo::SCRUB)
                                                   .tap(&:run_command).stdout]).to eq([false, "raw\r\n"])
    end
  end
end
