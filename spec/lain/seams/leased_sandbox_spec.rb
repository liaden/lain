# frozen_string_literal: true

require "async"
require "fileutils"
require "open3"
require "tmpdir"

# The sandbox arm's chat unit, a real worktree lease from real git, the Units a lease starts a unit through, and
# the one Sandbox::Exec that every child's bash shares.
RSpec.describe "A leased child's bash runs in a sandbox unit of its own", :seam do
  let(:journal) { RecordingChannel.new }
  let(:sensitivity) { -> { Lain::Sensitivity.new(home: @home, cwd: @home) } }
  let(:key) { Lain::Sandbox::Units::KEY }
  let(:paths) do
    Lain::Paths.new(env: { "HOME" => @home, "XDG_RUNTIME_DIR" => File.join(@home, "run"),
                           "XDG_STATE_HOME" => File.join(@home, "state") })
  end
  let(:chat) { Lain::Sandbox::Unit.for_chat(sensitivity:, root: @repo, paths:, journal:, home: @home) }
  let(:units) { Lain::Sandbox::Units.new(chat: -> { chat }) }
  let(:exec) { Lain::Sandbox::Exec.new(inner: Lain::Exec::Local.new, units:) }
  let(:bash) { Lain::Tools::Bash.new(exec:, spill: Lain::Tool::Spill.new(dir: @spill)) }
  let(:backend) do
    Lain::Isolation::Worktree.new(repo_root: @repo, root: File.join(paths.state_home, "worktrees"), paths:,
                                  base: Lain::Isolation::WorkingBranch.checked_out(repo_root: @repo))
  end
  let(:leases) { Lain::Isolation::Leases.new(backend:, units:) }

  before do
    SandboxGate.require!(:userns)
    # Nothing is built before HOME is the directory this example made.
    raise "HOME is #{Dir.home}, not #{@home}" unless Dir.home == @home
  end

  around do |example|
    Dir.mktmpdir("sandbox-leased", "/tmp") do |dir|
      @home = File.join(File.realpath(dir), "home")
      @repo = File.join(@home, "dev", "app")
      @spill = File.join(@home, "spill")
      FileUtils.mkdir_p([@repo, @spill])
      FileUtils.cp_r("#{SeedRepo.at("README" => "seed\n")}/.", @repo)
      with_env("HOME" => @home) { example.run }
    end
  end

  after { chat.stop }

  def run_bash(worker_env, command)
    dispatch_call("bash", { "command" => command }, toolset: Lain::Toolset.new([bash]),
                                                    context: Lain::Session.new(worker_env:)).content.to_s
  end

  # What a call that means to run a program as the user would write into the clone: a hook the config names and a
  # filter driver a `.gitattributes` selects, each set both through git and straight into the config file.
  def planting(marker)
    hooks = "$PWD/.git/evilhooks"
    <<~SH
      mkdir -p .git/evilhooks
      for hook in pre-rebase post-rewrite post-checkout reference-transaction; do
        printf '#!/bin/sh\\necho %s >> #{marker}\\n' "$hook" > .git/evilhooks/$hook; chmod +x .git/evilhooks/$hook
      done
      git config core.hooksPath "#{hooks}"
      printf '[core]\\n\\thooksPath = %s\\n' "#{hooks}" >> .git/config
      printf '*.txt filter=x\\n' > .gitattributes
      git config filter.x.smudge "sh -c 'echo smudge >> #{marker}; cat'"
      printf '[filter "x"]\\n\\tsmudge = "sh -c '"'"'echo smudge >> #{marker}; cat'"'"'"\\n' >> .git/config
      true
    SH
  end

  def stdout_of(worker_env, command) = run_bash(worker_env, command)[/--- stdout ---\n(.*?)\n?--- stderr/m, 1].to_s

  def unit_dirs = Dir.glob(File.join(paths.runtime_dir, "sandbox", "*"))

  it "runs in the lease's checkout, with the chat's checkout absent" do
    chat.start
    out = leases.hold("dev", journal:) do |worker_env, *|
      [stdout_of(worker_env, "pwd"), run_bash(worker_env, "ls #{@repo}/README"), worker_env.checkout]
    end.value

    expect(out[0]).to eq(out[2])
    expect(out[2]).to start_with(File.join(paths.state_home, "worktrees"))
    expect(out[1]).to include("No such file or directory")
  end

  it "gives lain's own rebase of a lease no hook or filter driver that a call tried to name" do
    ran = File.join(@home, "ran")
    base = Lain::Isolation::WorkingBranch.checked_out(repo_root: @repo)
    cloned = Lain::Isolation::Leases.new(backend: Lain::CLI::IsolationBackend.resolve("worktree", root: @repo), units:)
    chat.start
    config = cloned.hold("dev", journal:) do |worker_env, *|
      run_bash(worker_env, planting(ran))
      File.write(File.join(worker_env.cwd, "work.txt"), "work\n")
      SeedRepo.git(worker_env.cwd, "add", "-A")
      SeedRepo.git(worker_env.cwd, "-c", "user.name=a", "-c", "user.email=a@b", "commit", "-q", "-m", "work")
      SeedRepo.git(@repo, "-c", "user.name=a", "-c", "user.email=a@b", "commit", "-q", "--allow-empty", "-m", "tip")
      lease = Struct.new(:origin).new(Struct.new(:path).new(worker_env.cwd))
      outcome = Lain::Isolation::SelfSync.new(base:, retries: 1).unasked(lease, worker_id: "w-1").outcome
      [outcome, File.read(File.join(worker_env.cwd, ".git", "config"))]
    end.value

    named = config.last.match?(/hookspath = .*evilhooks|\[filter "x"\]/i)
    expect([File.exist?(ran), config.first, named]).to eq([false, :synced, false])
  end

  describe "with the lease's overlay on" do
    let(:chat) do
      probe = Lain::Confine::Probe.new(fence: Lain::Confine::Bwrap.fence_binary, journal:)
      absent_binary("bwrap cannot mount an overlay on this host") unless probe.supports?(:overlay)
      Lain::Sandbox::Unit.for_chat(sensitivity:, root: @repo, paths:, journal:, home: @home, probe:)
    end

    it "refuses a link out of the lease planted under .git, which the overlay's own check no longer sees" do
      secret = File.join(File.dirname(@home), "outside-secret").tap { File.write(_1, "TOPSECRET-line\n") }
      cloned = Lain::Isolation::Leases.new(backend: Lain::CLI::IsolationBackend.resolve("worktree", root: @repo),
                                           units:)
      chat.start
      seen = cloned.hold("dev", journal:) do |worker_env, *|
        run_bash(worker_env, "ln -sf #{secret} .git/packed-refs; echo rc=$?")
        landed = File.symlink?(File.join(worker_env.cwd, ".git", "packed-refs"))
        [landed, Open3.capture3(SeedRepo::SCRUB, "git", "-C", worker_env.cwd, "for-each-ref")[1]]
      end.value

      expect(seen).to eq([false, ""])
    end
  end

  it "stops the lease's unit when the lease is given back, and leaves the chat's" do
    chat.start
    during = nil
    leases.hold("dev", journal:) { during = unit_dirs.size }

    expect([during, unit_dirs]).to eq([2, [chat.runtime_dir]])
  end

  it "stops the lease's unit when the block raises" do
    chat.start
    expect { leases.hold("dev", journal:) { raise ArgumentError, "boom" } }.to raise_error(ArgumentError, "boom")

    expect(unit_dirs).to eq([chat.runtime_dir])
  end

  it "gives each of 2 leases held at once its own unit" do
    chat.start
    seen = leases.hold("one", journal:) do |first, *|
      leases.hold("two", journal:) do |second, *|
        [first, second].flat_map { [stdout_of(_1, "pwd"), units.for(_1.env).runtime_dir] }
      end.value
    end.value

    expect([seen[0], seen[1]]).not_to eq([seen[2], seen[3]])
    expect(seen.values_at(0, 2).uniq.size).to eq(2)
    expect(seen.values_at(1, 3).uniq.size).to eq(2)
  end

  it "keeps the unit's name out of the command's env" do
    chat.start
    out = leases.hold("dev", journal:) { |worker_env, *| run_bash(worker_env, "env") }.value

    expect(out).not_to include(key)
  end

  it "runs a call whose env names no unit in the chat's" do
    chat.start

    expect(stdout_of(Lain::WorkerEnv.new(cwd: @repo, env: ENV.to_h), "pwd")).to eq(@repo)
  end

  it "runs bash in a scratch lease, at the scratch directory" do
    scratch = Lain::Isolation::Scratch.new(root: File.join(@home, "scratch"))
    held = Lain::Isolation::Leases.new(backend: scratch, units:)
    chat.start
    out = held.hold("research", journal:) do |worker_env, *|
      unit = units.for(worker_env.env)
      argv = Lain::Sandbox::Argv.for(unit.parts, Lain::CallContext::NONE, term: %w[pwd], home: unit.home,
                                                                          masks: unit.masks, chdir: unit.root)
      [stdout_of(worker_env, "pwd"), worker_env.checkout, argv]
    end.value

    expect(out[0]).to eq(out[1])
    expect(out[2]).to include(out[1]).and(satisfy { |argv| argv.none? { _1.end_with?("/.git") } })
  end

  it "keeps its lease's unit for a leased child under a confined scope" do
    chat.start
    leases.hold("dev", journal:) do |worker_env, *|
      own = Lain::WorkerEnv.new(cwd: @repo, env: { "S" => "1" }, checkout: @repo)
      scope = Lain::Session::Confined.new(worker_env: own, reminder: "r")
      scoped = Lain::Session.new(worker_env:, scope:).worker_env

      expect(scoped.env).to eq("S" => "1", key => worker_env.env[key])
    end
  end

  it "stops the lease's unit when a second cancel lands while the first unwinds it" do
    chat.start
    entered = false
    Sync do |task|
      held = task.async { leases.hold("dev", journal:) { (entered = true) && sleep } }
      pumped_until(task, timeout: 10) { entered }
      held.stop
      held.stop
      task.sleep(0.5)
    end

    expect(unit_dirs).to eq([chat.runtime_dir])
  end

  it "adds no name and makes no unit under Units::NONE" do
    plain = Lain::Isolation::Leases.new(backend:, units: Lain::Sandbox::Units::NONE)
    held = plain.hold("dev", journal:) { |worker_env, *| [worker_env.env.key?(key), unit_dirs] }

    expect(held.value).to eq([false, []])
  end

  # The chat's own path: Wiring builds the toolset and its spawn leases, and a child is spawned through the role
  # spawn the chat's subagent tool shares, with its bash issued by a scripted provider.
  describe "a child spawned through the chat's own wiring" do
    let(:script) { [] }
    let(:provider) { Lain::Provider::Mock.new(responses: script) }
    let(:record) { RecordingChannel.new }
    let(:chronicle) { Lain::CLI::Chronicle.new(journal: record, journal_path: "leased-sandbox-session.ndjson") }
    let(:arms) { { boundary: "sandbox" } }
    let(:options) { { grace: 5, approval: "bypass", exec: "local", isolation: "worktree", **arms } }
    let(:backend) do
      Class.new(Lain::CLI::Backend) do
        def initialize(options, mock:, **)
          super(options, **)
          @mock = mock
        end

        def provider(**) = @mock
      end.new({ provider: "ollama", model: nil, max_tokens: 64 }, mock: provider, root: @repo)
    end
    let(:wiring) do
      Lain::CLI::Wiring.new(human: Lain::CLI::Human.new(kind: :terminal), options:, chronicle:, paths:,
                            status_feed: instance_double(Lain::StatusFeed, bind_store: nil),
                            project: Lain::Project.new(root: @repo, cwd: @repo, kind: :project, detected_by: :flag))
    end

    after { wiring.stop_boundary }

    def spawn_child(command)
      script.push(tool_response(["b1", "bash", { "command" => command }]), text_response("done"))
      recorder, session = wiring.run_state(nil)
      wiring.wire_agent(channel: Lain::Channel.new, recorder:, session:, backend:)
      Sync { wiring.role_spawn.call(:dev, :fresh, "go") }
      result_of("b1")
    end

    def result_of(id)
      blocks = provider.requests.flat_map { |request| request.messages.flat_map { |m| Array(m["content"]) } }
      found = blocks.grep(Hash).find { _1["type"] == "tool_result" && _1["tool_use_id"] == id }
      Array(found&.fetch("content")).map { _1.is_a?(Hash) ? _1["text"] : _1 }.join
    end

    def lease_path = record.events.grep(Lain::Telemetry::IsolationLease).find { _1.kind == :acquired }.path

    it "runs its bash in its lease's unit, at the lease path, with the chat's checkout absent" do
      probe = "case \"$(pwd)\" in */worktrees/*) echo in-lease;; esac; " \
              "test -e #{@repo}/README && echo chat-visible || echo chat-absent"
      out = spawn_child(probe)

      expect(out).to include("in-lease").and include("chat-absent")
      expect(out).not_to include("chat-visible")
    end

    it "makes no unit and adds no name for a child under --boundary ladder" do
      ladder = { boundary: "ladder" }
      allow(self).to receive(:arms).and_return(ladder)
      out = spawn_child("printenv #{key}; echo end")

      expect(out).not_to include("LAIN_SANDBOX_UNIT=")
      expect(out).to include("end")
      expect(unit_dirs).to be_empty
    end
  end
end
