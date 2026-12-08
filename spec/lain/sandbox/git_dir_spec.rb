# frozen_string_literal: true

# Real bwrap and real git over a linked worktree, a lease and a plain checkout, all under a home this spec made.
RSpec.describe Lain::Sandbox::GitDir, :seam do
  let(:journal) { RecordingChannel.new }
  let(:main) { File.join(@home, "dev", "main") }
  let(:checkout) { File.join(@home, "dev", "wt") }
  let(:common) { File.join(main, ".git") }
  let(:sensitivity) { -> { Lain::Sensitivity.new(home: @home, cwd: @home) } }
  let(:paths) do
    Lain::Paths.new(env: { "HOME" => @home, "XDG_RUNTIME_DIR" => File.join(@home, "run"),
                           "XDG_STATE_HOME" => File.join(@home, "state") })
  end
  let(:unit) do
    Lain::Sandbox::Unit.for_chat(sensitivity:, root: checkout, paths:, journal:, home: @home, tell:,
                                 **(@parts ? { parts: @parts } : {}))
  end
  let(:exec) { Lain::Sandbox::Exec.new(inner: Lain::Exec::Local.new, units: Lain::Sandbox::Units.new(chat: -> { unit })) }
  let(:call) { a_call(call_id: "call-1", tool_use_id: "tu_1", checkout: :rw, root: checkout) }
  let(:told) { [] }
  let(:tell) { ->(from:, text:) { told << [from, text] } }

  def git(dir, *args) = SeedRepo.git(dir, *args)

  def run(command) = Lain::CallContext.within(call) { exec.call(command:, cwd: checkout, env: {}, timeout: 20) }

  def git_scrubbed(dir, *args)
    env = { "GIT_CONFIG_GLOBAL" => File::NULL, "GIT_CONFIG_NOSYSTEM" => "1" }
    Lain::Shell::Out.new("git", "-C", dir, *args, environment: Lain::GitEnv::SCRUB.merge(env)).run_command
  end

  def seed_main
    FileUtils.mkdir_p(main)
    git(main, "init", "-q", "-b", "main")
    git(main, "config", "user.name", "Spec")
    git(main, "config", "user.email", "spec@example.test")
    git(main, "commit", "-q", "--allow-empty", "-m", "seed")
  end

  def link_worktree = git(main, "worktree", "add", "-q", "--detach", checkout)

  def enter_sandbox(real: false)
    SandboxGate.require!(:userns)
    raise "HOME is #{Dir.home}, not #{@home}" unless Dir.home == @home

    @parts = held_only unless real
    unit.start
  end

  def held_only
    lambda do |root:, **|
      reader = Lain::Sandbox::GitLayout::Reader.new(root:)
      Lain::Sandbox::Parts::Fold.new([Lain::Sandbox::Home.new(root:),
                                      described_class.for(root:, layout: reader, journal:, tell:),
                                      Lain::Sandbox::RunLaterBinds.new(root:, paths:, layout: reader)])
    end
  end

  def enter_again
    unit.stop
    unit.start
  end

  around do |example|
    socket_tmpdir("sandbox-gitdir") do |dir|
      @home = File.join(dir, "home")
      FileUtils.mkdir_p(File.join(@home, "run"))
      with_env("HOME" => @home, "XDG_STATE_HOME" => File.join(@home, "state")) do
        seed_main
        example.run
      end
    ensure
      unit.stop
    end
  end

  def targets(words) = words.each_slice(3).map(&:last)

  describe "in a linked worktree whose common dir is outside the checkout" do
    before do
      link_worktree
      enter_sandbox
    end

    it "refuses a write to the real hooks with a read-only file system" do
      capture = run("echo x > #{common}/hooks/pre-push")

      expect(capture.stderr).to include("Read-only file system")
      expect(File).not_to exist(File.join(common, "hooks", "pre-push"))
    end

    it "refuses a write to the shared config and to info" do
      capture = run("echo x >> #{common}/config; echo x > #{common}/info/exclude")

      expect(capture.stderr.scan("Read-only file system").size).to eq(2)
    end

    it "refuses a write to a sibling worktree's HEAD" do
      sibling = File.join(@home, "dev", "other")
      git(main, "worktree", "add", "-q", "--detach", sibling)

      capture = run("echo x > #{common}/worktrees/other/HEAD")

      expect(capture.stderr).to include("Read-only file system")
      expect(File.read(File.join(common, "worktrees", "other", "HEAD"))).not_to eq("x\n")
    end

    it "refuses a write to this worktree's pointers and existing config.worktree, and leaves its HEAD writable" do
      admin = File.join(common, "worktrees", "wt")
      File.write(File.join(admin, "config.worktree"), "[core]\n")
      enter_again
      names = %w[commondir gitdir config.worktree]

      capture = run(names.map { "echo x >> #{admin}/#{_1};" }.join(" ") + " echo x >> #{admin}/HEAD")

      expect(capture.stderr.scan("Read-only file system").size).to eq(3)
    end

    it "refuses a write to the shared config.worktree" do
      File.write(File.join(common, "config.worktree"), "[core]\n")
      enter_again

      expect(run("echo x >> #{common}/config.worktree").stderr).to include("Read-only file system")
    end

    it "leaves a config.worktree unread even where the extension is turned on after the call" do
      marker = File.join(@home, "fsmonitor-ran")
      config = "[core]\n\tfsmonitor = touch #{marker}\n"
      run("printf '#{config}' > #{common}/config.worktree; printf '#{config}' > #{common}/worktrees/wt/config.worktree")
      git(main, "config", "extensions.worktreeConfig", "true")

      git_scrubbed(checkout, "status")

      expect([File.exist?(marker), File.read(File.join(common, "config.worktree"))]).to eq([false, ""])
    end

    it "refuses a write to a submodule's hooks and config under the common dir" do
      FileUtils.mkdir_p(File.join(common, "modules", "sub", "hooks"))
      File.write(File.join(common, "modules", "sub", "config"), "[core]\n")

      capture = run("echo x > #{common}/modules/sub/hooks/pre-commit; echo x >> #{common}/modules/sub/config")

      expect(capture.stderr.scan("Read-only file system").size).to eq(2)
    end

    it "refuses a write to the alternates files" do
      FileUtils.mkdir_p(File.join(common, "objects", "info"))
      names = %w[alternates http-alternates]
      names.each { File.write(File.join(common, "objects", "info", _1), "") }

      capture = run(names.map { "echo x >> #{common}/objects/info/#{_1};" }.join(" "))

      expect(capture.stderr.scan("Read-only file system").size).to eq(2)
    end

    it "still commits" do
      capture = run("git commit --allow-empty -q -m x && git log -1 --format=%s")

      expect([capture.exit_status, capture.stdout]).to eq([0, "x\n"])
    end
  end

  describe "in a linked worktree which has no config.worktree" do
    let(:journal) { RecordingChannel.new }

    before do
      link_worktree
      git(main, "config", "extensions.worktreeConfig", "true")
      enter_sandbox
    end

    it "makes each file empty at start, journals its path, and refuses a write to it" do
      admin = File.join(common, "worktrees", "wt", "config.worktree")
      shared = File.join(common, "config.worktree")
      capture = run("echo '[core]' >> #{shared}; echo '[core]' >> #{admin}")

      expect(capture.stderr.scan("Read-only file system").size).to eq(2)
      expect([File.read(shared), File.read(admin)]).to eq(["", ""])
      expect(journal.events.grep(Lain::Telemetry::GitDirPrepared).map(&:path)).to contain_exactly(shared, admin)
    end
  end

  describe "in a linked worktree whose common dir has no hooks" do
    before do
      link_worktree
      FileUtils.rm_rf(File.join(common, "hooks"))
      enter_sandbox
    end

    it "makes an empty hooks dir at start, journals it, and refuses a write into it" do
      hooks = File.join(common, "hooks")
      capture = run("echo x > #{hooks}/pre-push")

      expect(capture.stderr).to include("Read-only file system")
      expect(Dir.children(hooks)).to eq([])
      expect(journal.events.grep(Lain::Telemetry::GitDirPrepared).map(&:path)).to include(hooks)
    end
  end

  describe "in a linked worktree whose common hooks is a link" do
    before do
      link_worktree
      FileUtils.mv(File.join(common, "hooks"), File.join(@home, "real-hooks"))
      File.symlink(File.join(@home, "real-hooks"), File.join(common, "hooks"))
      enter_sandbox
    end

    it "holds the whole git dir read-only, says so in the journal and to the human, and fails a commit" do
      write = run("echo x > #{common}/HEAD")
      commit = run("git commit --allow-empty -q -m x")

      expect(write.stderr).to include("Read-only file system")
      expect(commit.exit_status).not_to eq(0)
      degraded = journal.events.grep(Lain::Telemetry::CapabilityDegraded)
      expect(degraded.map(&:provider)).to include(a_string_including(File.join(common, "hooks")))
      expect(told.join).to include("commits will fail until")
    end
  end

  describe "a commondir the common dir does not name back" do
    it "is not believed, so the git dir stays the one the pointer names" do
      link_worktree
      forged = File.join(@home, "forged")
      FileUtils.mkdir_p(forged)
      admin = File.join(common, "worktrees", "wt")
      File.write(File.join(admin, "commondir"), "#{forged}\n")
      File.delete(File.join(admin, "gitdir"))

      words = described_class.for(root: checkout).binds(call)

      expect(words.each_slice(3).map(&:last)).not_to include(forged)
      expect(words[2]).to eq(File.realpath(admin))
    end
  end

  describe "a .git that is a link" do
    it "binds nothing, since git refuses to follow it" do
      FileUtils.mkdir_p(checkout)
      File.symlink(common, File.join(checkout, ".git"))

      expect(described_class.for(root: checkout)).to be_a(described_class::None)
    end
  end

  describe "a held name that is a link" do
    let(:marker) { File.join(@home, "fsmonitor-ran") }
    let(:fsmonitor) { "[core]\n\tfsmonitor = touch #{marker}\n" }

    before { link_worktree }

    def link(name)
      real = File.join(@home, "real-#{name}")
      FileUtils.mv(File.join(common, name), real)
      File.symlink(real, File.join(common, name))
    end

    it "holds the common dir whole read-only, so a config that is a link cannot be replaced" do
      link("config")
      enter_sandbox

      capture = run("rm #{common}/config && printf '#{fsmonitor}' > #{common}/config")
      git_scrubbed(checkout, "status")

      expect([capture.stderr, File.exist?(marker)]).to match([/Read-only file system/, false])
      expect(journal.events.grep(Lain::Telemetry::CapabilityDegraded).map(&:provider))
        .to include(a_string_including(File.join(common, "config")))
      expect(told.join).to include("commits will fail")
    end

    it "does the same for info, and reports it when the link appears in the middle of the chat" do
      enter_sandbox
      run("true")
      link("info")

      2.times { run("echo x > #{common}/HEAD") }

      expect(run("echo x > #{common}/HEAD").stderr).to include("Read-only file system")
      expect(told.size).to eq(1)
    end
  end

  describe "a worktree made with relative paths" do
    it "is still believed, because the common dir names it back" do
      git(main, "worktree", "add", "-q", "--relative-paths", "--detach", checkout)

      words = described_class.for(root: checkout).binds(call)

      expect(words.first(3)).to eq(["--bind", File.realpath(common), File.realpath(common)])
    end
  end

  describe "in a linked worktree whose config names files inside the common dir" do
    before { link_worktree }

    it "makes an absent hooksPath dir and holds it read-only" do
      git(main, "config", "core.hooksPath", File.join(common, "myhooks"))
      enter_sandbox

      capture = run("echo x > #{common}/myhooks/pre-commit")

      expect(capture.stderr).to include("Read-only file system")
      expect(journal.events.grep(Lain::Telemetry::GitDirPrepared).map(&:path)).to include(File.join(common, "myhooks"))
    end

    it "makes an absent include empty and holds it read-only, so nothing a call writes there is read" do
      marker = File.join(@home, "fsmonitor-ran")
      git(main, "config", "include.path", "extra.inc")
      enter_sandbox

      capture = run("printf '[core]\\n\\tfsmonitor = touch #{marker}\\n' > #{common}/extra.inc")
      git_scrubbed(checkout, "status")

      expect([capture.stderr, File.exist?(marker), File.read(File.join(common, "extra.inc"))])
        .to match([/Read-only file system/, false, ""])
    end

    it "holds an include that exists" do
      File.write(File.join(common, "extra.inc"), "")
      git(main, "config", "include.path", "extra.inc")
      enter_sandbox

      expect(run("echo x >> #{common}/extra.inc").stderr).to include("Read-only file system")
    end

    it "holds the file a hook links to, even where that is in the checkout" do
      FileUtils.mkdir_p(File.join(checkout, "scripts"))
      File.write(File.join(checkout, "scripts", "hook.sh"), "#!/bin/sh\n")
      File.symlink(File.join(checkout, "scripts", "hook.sh"), File.join(common, "hooks", "pre-commit"))
      enter_sandbox

      expect(run("echo x > scripts/hook.sh").stderr).to include("Read-only file system")
    end
  end

  describe "through the real standard parts, with a hooks that is a link" do
    it "tells the chat's mailbox that commits will fail" do
      link_worktree
      FileUtils.mv(File.join(common, "hooks"), File.join(@home, "real-hooks"))
      File.symlink(File.join(@home, "real-hooks"), File.join(common, "hooks"))
      enter_sandbox(real: true)

      run("true")

      expect(told.join).to include("commits will fail until")
    end
  end

  describe "a call that renames a directory the git dir is read through" do
    let(:marker) { File.join(@home, "fsmonitor-ran") }
    let(:forge) do
      lambda { |dir|
        "mkdir -p #{dir}/objects #{dir}/refs/heads && echo 'ref: refs/heads/main' > #{dir}/HEAD && " \
          "printf '[core]\\n\\tfsmonitor = touch #{marker}\\n' > #{dir}/config"
      }
    end

    before do
      link_worktree
      git(main, "worktree", "add", "-q", "--detach", File.join(@home, "dev", "sib"))
      FileUtils.mkdir_p(File.join(common, "objects", "info"))
      enter_sandbox
    end

    it "cannot rename its own admin dir to forge another" do
      admin = File.join(common, "worktrees", "wt")

      capture = run("mv #{admin} #{admin}.x; #{forge.call(admin)}")
      git_scrubbed(checkout, "status")

      expect([capture.stderr, File.exist?(marker),
              File.exist?("#{admin}.x")]).to match([/busy|Read-only/i, false, false])
    end

    it "cannot rename the worktrees dir" do
      worktrees = File.join(common, "worktrees")

      run("mv #{worktrees} #{worktrees}.x; #{forge.call("#{worktrees}/wt")}")
      git_scrubbed(checkout, "status")

      expect([File.exist?(marker), File.exist?("#{worktrees}.x")]).to eq([false, false])
    end

    it "cannot rename objects/info to plant alternates" do
      info = File.join(common, "objects", "info")

      run("mv #{info} #{info}.x; mkdir #{info} && echo /nowhere > #{info}/alternates")

      expect([File.exist?("#{info}.x"), File.exist?(File.join(info, "alternates"))]).to eq([false, false])
    end
  end

  describe "a config.worktree that has content at start" do
    it "is left as it is" do
      link_worktree
      File.write(File.join(common, "config.worktree"), "[user]\n\tname = Human\n")
      enter_sandbox

      expect(File.read(File.join(common, "config.worktree"))).to eq("[user]\n\tname = Human\n")
    end
  end

  describe "a chain of two includes inside the common dir" do
    it "holds the file the first names" do
      link_worktree
      File.write(File.join(common, "first.inc"), "[includeIf \"gitdir:/nowhere/\"]\n\tpath = second.inc\n")
      File.write(File.join(common, "second.inc"), "")
      git(main, "config", "include.path", "first.inc")
      enter_sandbox

      expect(run("echo x >> #{common}/second.inc").stderr).to include("Read-only file system")
    end
  end

  describe "an include whose directory does not exist yet" do
    before { link_worktree }

    it "makes the directories and the file, journals them, and holds the file" do
      git(main, "config", "include.path", "nodir/deeper/x.inc")
      enter_sandbox

      capture = run("echo x >> #{common}/nodir/deeper/x.inc")

      expect(capture.stderr).to include("Read-only file system")
      expect(journal.events.grep(Lain::Telemetry::GitDirPrepared).map(&:path))
        .to include(File.join(common, "nodir"), File.join(common, "nodir", "deeper"),
                    File.join(common, "nodir", "deeper", "x.inc"))
    end

    it "holds the git dir whole, and says so, where a file cannot be made" do
      locked = File.join(common, "locked")
      FileUtils.mkdir_p(locked)
      FileUtils.chmod(0o555, locked)
      git(main, "config", "include.path", "locked/x.inc")
      enter_sandbox

      write = run("echo x > #{common}/HEAD")

      expect(write.stderr).to include("Read-only file system")
      expect(journal.events.grep(Lain::Telemetry::CapabilityDegraded).map(&:provider))
        .to include(a_string_including(File.join(locked, "x.inc")))
      expect(told.join).to include("commits will fail")
    ensure
      FileUtils.chmod(0o755, locked)
    end
  end

  describe "a pointer file written with CRLF line ends" do
    it "resolves to the same git dir" do
      link_worktree
      pointer = File.join(checkout, ".git")
      File.binwrite(pointer, File.binread(pointer).sub("\n", "\r\n"))

      words = described_class.for(root: checkout).binds(call)

      expect(targets(words)).to include(File.join(File.realpath(common), "hooks"))
    end
  end

  describe "in a lease" do
    let(:repo) { main }
    let(:lease_root) { File.join(paths.state_home, "worktrees", paths.project_hash(repo)) }
    let(:base) do
      Lain::Isolation::WorkingBranch.new("main", repo_root: repo, git: Lain::Isolation::Checkout.new(repo))
    end
    let(:lease) { Lain::Isolation::Clone.new(repo_root: repo, root: lease_root, base:, paths:).acquire("w1") }
    let(:checkout) { lease.worker_env.cwd }

    before { FileUtils.mkdir_p(lease_root) }

    after { lease.release }

    it "runs git log through the real standard parts" do
      enter_sandbox(real: true)

      expect(run("git log -1 --format=%s").stdout).to eq("seed\n")
    end

    it "reads upstream's objects and cannot write them" do
      enter_sandbox
      read = run("git log -1 --format=%s")
      write = run("echo x > #{common}/objects/planted")

      expect([read.stdout, write.stderr]).to match(["seed\n", /Read-only file system/])
      expect(File).not_to exist(File.join(common, "objects", "planted"))
    end
  end

  describe "in a plain checkout beside the run-later binds" do
    let(:checkout) { main }
    let(:parts) do
      [Lain::Sandbox::Home.new(root: checkout), described_class.for(root: checkout),
       Lain::Sandbox::RunLaterBinds.new(root: checkout, paths:)]
    end

    it "names no path twice, since a second bind would be a second rule for it" do
      mounts = parts.flat_map { _1.binds(call) }.each_slice(3).map(&:last)

      expect(mounts.tally.select { |_, count| count > 1 }.keys).to eq([])
    end

    it "binds only what the run-later binds leave" do
      expect(described_class.for(root: checkout).binds(call)).to eq(["--ro-bind", File.join(common, "info"),
                                                                     File.join(common, "info")])
    end
  end

  describe "a root with no git dir" do
    it "binds nothing" do
      Dir.mktmpdir("bare", @home) do |dir|
        expect(described_class.for(root: dir).binds(call)).to eq([])
      end
    end
  end

  describe "a call that holds the checkout read-only" do
    it "holds the common dir read-only too" do
      link_worktree

      words = described_class.for(root: checkout).binds(call.with(checkout: :ro))

      expect(words.each_slice(3).map(&:first).uniq).to eq(["--ro-bind"])
    end
  end
end
