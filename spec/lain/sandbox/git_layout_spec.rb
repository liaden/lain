# frozen_string_literal: true

require "open3"

# Real git over a linked worktree and a plain checkout, all under a home this spec made.
RSpec.describe Lain::Sandbox::GitLayout do
  let(:main) { File.join(@home, "dev", "main") }
  let(:checkout) { File.join(@home, "dev", "wt") }
  let(:common) { File.join(main, ".git") }
  let(:admin) { File.join(common, "worktrees", "wt") }
  let(:journal) { RecordingChannel.new }
  let(:paths) do
    Lain::Paths.new(env: { "HOME" => @home, "XDG_RUNTIME_DIR" => File.join(@home, "run"),
                           "XDG_STATE_HOME" => File.join(@home, "state") })
  end
  let(:call) { a_call(call_id: "call-1", tool_use_id: "tu_1", checkout: :rw, root: checkout) }

  def git(dir, *args) = SeedRepo.git(dir, *args)

  def seed_main
    FileUtils.mkdir_p(main)
    git(main, "init", "-q", "-b", "main")
    git(main, "config", "user.name", "Spec")
    git(main, "config", "user.email", "spec@example.test")
    git(main, "commit", "-q", "--allow-empty", "-m", "seed")
  end

  def link_worktree = git(main, "worktree", "add", "-q", "--detach", checkout)

  def targets(words, flag) = words.each_slice(3).select { _1.first == flag }.map(&:last)

  around do |example|
    socket_tmpdir("git-layout") do |dir|
      @home = File.join(dir, "home")
      FileUtils.mkdir_p(File.join(@home, "run"))
      with_env("HOME" => @home, "XDG_STATE_HOME" => File.join(@home, "state")) do
        seed_main
        example.run
      end
    end
  end

  describe "one bash call through the standard parts", :seam do
    let(:sensitivity) { -> { Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: @home, cwd: @home)) } }
    let(:units) { [] }

    after { units.each(&:stop) }

    # The asks that say where a checkout's git dirs are and what its config names, counted from the call's start.
    def layout_spawns(root)
      SandboxGate.require!(:userns)
      raise "HOME is #{Dir.home}, not #{@home}" unless Dir.home == @home

      unit = Lain::Sandbox::Unit.for_chat(sensitivity:, root:, paths:, journal:, home: @home).tap { units << _1 }
      exec = Lain::Sandbox::Exec.new(inner: Lain::Exec::Local.new, units: Lain::Sandbox::Units.new(chat: -> { unit }))
      unit.start
      spawned = counted
      at = call.with(root:)
      Lain::CallContext.within(at) { exec.call(command: "true", cwd: root, env: {}, timeout: 20) }
      spawned
    end

    def counted
      spawned = []
      allow(Lain::Shell::Out).to(receive(:new).and_wrap_original do |original, *args, **kw|
        spawned << args if args.include?("--show-origin")
        original.call(*args, **kw)
      end)
      allow(Open3).to(receive(:capture2).and_wrap_original do |original, *args, **kw|
        spawned << args if args.include?("--git-common-dir")
        original.call(*args, **kw)
      end)
      spawned
    end

    it "spawns git once in a linked worktree whose common dir lies outside the checkout" do
      link_worktree

      expect(layout_spawns(checkout).size).to eq(1)
    end

    it "spawns git once in a plain checkout" do
      expect(layout_spawns(main).size).to eq(1)
    end

    it "reads the config again for a call whose sandbox a judge looked at before the config changed" do
      link_worktree
      SandboxGate.require!(:userns)
      raise "HOME is #{Dir.home}, not #{@home}" unless Dir.home == @home

      unit = Lain::Sandbox::Unit.for_chat(sensitivity:, root: checkout, paths:, journal:, home: @home)
      units << unit
      exec = Lain::Sandbox::Exec.new(inner: Lain::Exec::Local.new, units: Lain::Sandbox::Units.new(chat: -> { unit }))
      unit.start
      Lain::CallContext.within(call) { unit.hidden.covers?(File.join(checkout, "README")) }
      FileUtils.mkdir_p(File.join(checkout, "tools", "hooks"))
      git(checkout, "config", "core.hooksPath", "tools/hooks")

      Lain::CallContext.within(call) do
        exec.call(command: "echo x > tools/hooks/pre-commit", cwd: checkout, env: {}, timeout: 20)
      end

      expect(File).not_to exist(File.join(checkout, "tools", "hooks", "pre-commit"))
    end

    it "spawns no git for a look at what the sandbox shows before the call runs" do
      link_worktree
      unit = Lain::Sandbox::Unit.for_chat(sensitivity:, root: checkout, paths:, journal:, home: @home)
      units << unit
      unit.start
      spawned = counted

      Lain::CallContext.within(call) { unit.hidden.covers?(File.join(checkout, "README")) }

      expect(spawned).to eq([])
    end

    it "shows the same before the call reads the config as after, since every word the config adds binds over itself" do
      link_worktree
      FileUtils.mkdir_p([File.join(checkout, "tools", "hooks"), File.join(common, "inc")])
      File.write(File.join(common, "inc", "a.cfg"), "")
      git(checkout, "config", "core.hooksPath", "tools/hooks")
      git(checkout, "config", "include.path", File.join(common, "inc", "a.cfg"))
      unit = Lain::Sandbox::Unit.for_chat(sensitivity:, root: checkout, paths:, journal:, home: @home)
      units << unit
      unit.start
      looked = [File.join(checkout, "tools", "hooks"), File.join(common, "inc", "a.cfg"), File.join(common, "hooks"),
                File.join(common, "config"), File.join(@home, "elsewhere")]
      shown = -> { looked.map { unit.hidden.hides?(_1) } }

      before, armed, words = Lain::CallContext.within(call) do
        ahead = shown.call
        unit.parts.each { _1.arm(call) }
        [ahead, shown.call, unit.parts.flat_map { _1.binds(call) }]
      ensure
        unit.parts.each { _1.after(call, journal:) }
      end

      held = words.each_index.select { words[_1] == "--ro-bind" }.map { words[_1 + 2] }
      expect(held).to include(File.join(checkout, "tools", "hooks"), File.join(common, "inc", "a.cfg"))
      expect(armed).to eq(before)
    end
  end

  describe "a call that waits on another call's audit", :seam do
    let(:asked) { Queue.new }
    let(:mutex) { Mutex.new }
    # Says when the arm asks for the lock, so the spec changes the config while the call waits for it.
    let(:lock) do
      asked = self.asked
      mutex = self.mutex
      Object.new.tap do |gate|
        gate.define_singleton_method(:synchronize) { |&block| (asked << true) && mutex.synchronize(&block) }
      end
    end
    let(:sensitivity) { -> { Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: @home, cwd: @home)) } }

    # The standard parts' git dir and run-later binds, sharing one reader, with the run-later binds' lock given.
    def started(root)
      SandboxGate.require!(:userns)
      raise "HOME is #{Dir.home}, not #{@home}" unless Dir.home == @home

      reader = described_class::Reader.new(root:)
      parts = Lain::Sandbox::Parts::Fold.new(
        [Lain::Sandbox::Home.new(root:), Lain::Sandbox::GitDir.for(root:, layout: reader),
         Lain::Sandbox::RunLaterBinds.new(root:, paths:, layout: reader, audit: lock)]
      )
      Lain::Sandbox::Unit.for_chat(sensitivity:, root:, paths:, journal:, home: @home, parts: lambda { |**|
        parts
      }).tap(&:start)
    end

    # Another call holds the lock while this one asks for it, and the config names a new hooks dir meanwhile.
    def run_while_held(root, dir)
      unit = started(root)
      FileUtils.mkdir_p(File.expand_path(dir, root))
      release = Queue.new
      holder = holding(release)
      runner = Thread.new { planting(unit, root, dir) }
      asked.pop
      yield unit if block_given?
      git(root, "config", "core.hooksPath", dir)
      release << true
      [holder, runner].each(&:join)
    ensure
      unit&.stop
    end

    def planting(unit, root, dir)
      exec = Lain::Sandbox::Exec.new(inner: Lain::Exec::Local.new, units: Lain::Sandbox::Units.new(chat: -> { unit }))
      Lain::CallContext.within(call.with(root:)) do
        exec.call(command: "echo x > #{dir}/pre-commit", cwd: root, env: {}, timeout: 20)
      end
    end

    def holding(release)
      held = Queue.new
      Thread.new { mutex.synchronize { (held << true) && release.pop } }.tap { held.pop }
    end

    it "binds a hooks dir the config named while the call waited, in a linked worktree" do
      link_worktree

      run_while_held(checkout, "tools/hooks")

      expect(File).not_to exist(File.join(checkout, "tools", "hooks", "pre-commit"))
    end

    it "binds a hooks dir in the common dir that the config named while the call waited, after a look at its binds" do
      link_worktree
      hooks = File.join(common, "hooks2")

      run_while_held(checkout, hooks) { |unit| unit.parts.each { _1.binds(call.with(root: checkout)) } }

      expect(File).not_to exist(File.join(hooks, "pre-commit"))
    end

    it "binds a hooks dir the config named while the call waited, in a plain checkout" do
      run_while_held(main, "tools/hooks")

      expect(File).not_to exist(File.join(main, "tools", "hooks", "pre-commit"))
    end
  end

  describe "a commondir only one rule believes" do
    let(:elsewhere) { File.join(@home, "elsewhere", "wt") }

    before do
      link_worktree
      FileUtils.mkdir_p(File.dirname(elsewhere))
      FileUtils.cp_r(admin, elsewhere)
      File.write(File.join(elsewhere, "commondir"), "#{common}\n")
      File.write(File.join(checkout, ".git"), "gitdir: #{elsewhere}\n")
    end

    it "is not vouched for, so the git dir it sits in is held read-only whole" do
      reader = described_class::Reader.new(root: checkout)
      words = Lain::Sandbox::GitDir.for(root: checkout, layout: reader).binds(call)

      expect([reader.read.vouched_common, words.first(3)])
        .to eq([nil, ["--ro-bind", File.realpath(elsewhere), File.realpath(elsewhere)]])
      expect(targets(words, "--bind")).to eq([])
    end

    it "says once, in the journal and to the human, that commits will fail" do
      told = []
      part = Lain::Sandbox::GitDir.for(root: checkout, journal:, tell: ->(from:, text:) { told << [from, text] })

      2.times { part.arm(call) }

      degraded = journal.events.grep(Lain::Telemetry::CapabilityDegraded)
      expect([degraded.map(&:capability), told.size]).to eq([[:git_dir_doubted], 1])
      expect(told.first.last).to include(File.realpath(elsewhere), "commits will fail")
    end

    it "still names the dir git follows, which is where a nested repo's configs are read" do
      expect(described_class.named_common(elsewhere)).to eq(common)
    end

    it "follows a commondir that is a link, as git does" do
      File.write(File.join(@home, "pointer"), "#{common}\n")
      FileUtils.rm_f(File.join(elsewhere, "commondir"))
      File.symlink(File.join(@home, "pointer"), File.join(elsewhere, "commondir"))

      expect(described_class.named_common(elsewhere)).to eq(common)
    end

    it "keeps a trailing space in the name, since git trims only the newline" do
      File.write(File.join(elsewhere, "commondir"), "#{common} \r\n")

      expect(described_class.named_common(elsewhere)).to eq("#{common} ")
    end
  end

  describe "a common dir that lays the git dir out but names another checkout back" do
    it "is not vouched for" do
      link_worktree
      File.write(File.join(admin, "gitdir"), "#{File.join(@home, "elsewhere", ".git")}\n")

      expect(described_class.new(root: checkout).vouched_common).to be_nil
    end
  end

  describe "a separate git dir with no commondir that names the checkout's .git back" do
    it "is not vouched for, since nothing lays it out under a common dir" do
      root = File.join(@home, "dev", "co")
      store = File.join(@home, "stores", "co.git")
      FileUtils.mkdir_p([root, File.dirname(store)])
      git(root, "init", "-q", "--separate-git-dir", store)
      File.write(File.join(store, "gitdir"), "#{File.join(root, ".git")}\n")

      expect(described_class.new(root:).vouched_common).to be_nil
    end
  end

  describe "a separate git dir whose own commondir names itself" do
    it "is not doubted, so the git dir stays writable as it is without that file" do
      root = File.join(@home, "dev", "co")
      store = File.join(@home, "stores", "co.git")
      FileUtils.mkdir_p([root, File.dirname(store)])
      git(root, "init", "-q", "--separate-git-dir", store)
      File.write(File.join(store, "commondir"), ".\n")
      at = call.with(root:)

      expect([described_class.new(root:).doubted?, Lain::Sandbox::GitDir.for(root:).binds(at).first(3)])
        .to eq([false, ["--bind", File.realpath(store), File.realpath(store)]])
    end
  end

  describe "a common dir whose own commondir names itself" do
    before do
      link_worktree
      File.write(File.join(common, "commondir"), ".\n")
      FileUtils.mkdir_p(File.join(checkout, "tools", "hooks"))
      git(checkout, "config", "core.hooksPath", "tools/hooks")
    end

    it "is vouched for, so both parts hold what git runs and reads there read-only" do
      reader = described_class::Reader.new(root: checkout)
      parts = [Lain::Sandbox::GitDir.for(root: checkout, layout: reader),
               Lain::Sandbox::RunLaterBinds.new(root: checkout, paths:, layout: reader)]

      parts.each { _1.arm(call) }
      held = targets(parts.flat_map { _1.binds(call) }, "--ro-bind")
      parts.each { _1.after(call, journal:) }

      expect(reader.read.vouched_common).to eq(File.realpath(common))
      expect(held).to include(File.join(common, "hooks"), File.join(common, "config"),
                              File.join(checkout, "tools", "hooks"))
    end
  end

  describe Lain::Sandbox::GitLayout::Reader do
    let(:none) do
      Lain::Sandbox::GitConfig::Configs.new(globals: [], origins: [], named: [], includes: [], hooks: nil)
    end
    let(:config) { class_double(Lain::Sandbox::GitConfig, read: none) }
    let(:reader) { described_class.new(root: main, config:) }

    it "reads at each arm, keeps that read for the call, and drops it once forgotten" do
      first = reader.arm(call)
      kept = reader.kept(call)
      again = reader.arm(call)
      reader.forget(call)

      expect([kept.equal?(first), reader.kept(call.with(call_id: "call-2")), again.equal?(first), reader.kept(call)])
        .to eq([true, nil, false, nil])
      expect(config).to have_received(:read).with(main).twice
    end

    it "reads no config for where the git dirs are" do
      layout = reader.located

      expect([layout.gitdir, layout.includes]).to eq([File.join(main, ".git"), []])
      expect(config).not_to have_received(:read)
    end

    it "keeps a config git did not answer in time, and raises it to whoever asks what it names" do
      allow(config).to receive(:read).and_raise(Lain::Sandbox::GitConfig::Unreadable, "slow")

      layout = reader.arm(call)

      expect { layout.includes }.to raise_error(Lain::Sandbox::GitConfig::Unreadable, "slow")
      expect([reader.kept(call).equal?(layout), layout.gitdir]).to eq([true, File.join(main, ".git")])
    end
  end

  describe ".tagged" do
    it "names each file under a git dir that git reads or runs later by what it is" do
      tags = %i[shared own config hooks redirect objects admin worktrees modules info todo]

      expect(tags.to_h { [_1, described_class.tagged(_1)] }).to eq(
        shared: %w[hooks config info modules worktrees objects/info/alternates objects/info/http-alternates],
        own: %w[config.worktree commondir gitdir rebase-merge sequencer],
        config: %w[config config.worktree], hooks: %w[hooks], redirect: %w[config.worktree commondir],
        objects: %w[objects/info/alternates objects/info/http-alternates], admin: %w[commondir gitdir],
        worktrees: %w[worktrees], modules: %w[modules], info: %w[info], todo: %w[rebase-merge sequencer]
      )
    end
  end

  describe ".gitlinks" do
    it "lists the paths the index holds as gitlinks, and no tracked file" do
      File.write(File.join(main, "f"), "x")
      git(main, "add", "f")
      git(main, "update-index", "--add", "--cacheinfo", "160000,#{"a" * 40},sub")

      expect(described_class.gitlinks(main)).to eq(%w[sub])
    end

    it "names a gitlink whose path holds a newline whole" do
      git(main, "update-index", "--add", "--cacheinfo", "160000,#{"a" * 40},one\ntwo")

      expect(described_class.gitlinks(main)).to eq(["one\ntwo"])
    end

    it "refuses in a checkout whose index cannot be read" do
      File.write(File.join(main, ".git", "index"), "not an index")

      expect { described_class.gitlinks(main) }.to raise_error(Lain::Error, /git ls-files failed/)
    end
  end

  describe ".files" do
    it "lists every tracked path and every untracked, unignored one, with a nested repo as one directory" do
      File.write(File.join(main, "f"), "x")
      File.write(File.join(main, ".gitignore"), "skip\n")
      File.write(File.join(main, "skip"), "x")
      git(main, "add", "f")
      git(main, "init", "-q", "nested")

      expect(described_class.files(main)).to contain_exactly("f", ".gitignore", "nested/")
    end
  end

  describe ".git_names" do
    it "names the git paths that steer a later run, for a resolved common dir and git dir" do
      names = described_class.git_names("/r", "/c", "/c/worktrees/w")

      expect(names).to include("/c/hooks", "/c/config", "/c/modules", "/c/worktrees/w/config.worktree",
                               "/c/worktrees/w/commondir", "/c/objects/info/alternates",
                               "/c/objects/info/http-alternates")
      expect(names).not_to include(nil, "/c/info", "/c/config.worktree")
    end
  end
end
