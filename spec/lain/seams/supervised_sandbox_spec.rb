# frozen_string_literal: true

require "fileutils"
require "tmpdir"

# An actor a Supervisor adopts into a real worktree lease, the Units that lease starts a unit through, and the one
# Sandbox::Exec every call shares: the actor's bash runs in a unit of its own, as a leased child's does.
RSpec.describe "A supervisor-adopted actor's bash runs in a sandbox unit of its own", :seam do
  let(:journal) { RecordingChannel.new }
  let(:sensitivity) { -> { Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: @home, cwd: @home)) } }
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
  let(:supervisor) { Lain::Supervisor.new(isolation: backend, units:) }
  let(:timeline) do
    CoreGraph.timeline.commit(role: :user, content: [{ "type" => "text", "text" => "hi" }])
             .commit(role: :assistant, content: [{ "type" => "text", "text" => "yo" }])
  end

  before do
    SandboxGate.require!(:userns)
    raise "HOME is #{Dir.home}, not #{@home}" unless Dir.home == @home
  end

  around do |example|
    Dir.mktmpdir("sandbox-supervised", "/tmp") do |dir|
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

  def unit_dirs = Dir.glob(File.join(paths.runtime_dir, "sandbox", "*"))

  def adopt(fleet, seen)
    fleet.adopt(role: "issue_orchestrator", worker_id: "issue.demo.a") do |worker_env|
      seen << worker_env
      CoreGraph.subagent(provider: CoreGraph.provider(text_response("ok")), parent: timeline,
                         journal: CoreGraph.journal, mode: :actor, log: Lain::Tools::Subagent::Log.new)
               .launch_actor("go", worker_env:)
    end
  end

  it "names a live unit rooted at the lease, and runs bash there instead of refusing the directory" do
    chat.start
    seen = []
    shown = supervised(supervisor) do |fleet, _task|
      adopt(fleet, seen).settle
      [units.for(seen.first.env).root, run_bash(seen.first, "pwd"), seen.first.checkout, unit_dirs.size]
    end

    expect(shown[0]).to eq(shown[2])
    expect(shown[1]).to include("--- stdout ---\n#{shown[2]}\n").and(satisfy { !_1.include?("REFUSED") })
    expect(shown[3]).to eq(2)
  end

  it "stops the actor's unit with the supervisor, leaving the chat's" do
    chat.start
    supervised(supervisor) { |fleet, _task| adopt(fleet, []).settle }

    expect(unit_dirs).to eq([chat.runtime_dir])
  end

  # The chat's own supervisor, which a model-dispatched actor and a restart adopt through, is built before the units.
  describe "the supervisor the chat's own wiring builds" do
    let(:provider) { Lain::Provider::Mock.new(responses: []) }
    let(:chronicle) { Lain::CLI::Chronicle.new(journal: RecordingChannel.new, journal_path: "supervised-sandbox.ndjson") }
    let(:options) { { grace: 5, approval: "bypass", exec: "local", isolation: "worktree", boundary: "sandbox" } }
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

    def wired
      recorder, session = wiring.run_state(nil)
      wiring.wire_agent(channel: Lain::Channel.new, recorder:, session:, backend:)
      wiring.supervisor
    end

    it "gives an adopted lease a live unit, stopped when the lease is released" do
      fleet = wired
      seen = Sync do |task|
        fleet.run(task)
        adopt(fleet, []).settle
        [unit_dirs.size, fleet.first.lease.worker_env.env.key?(Lain::Sandbox::Units::KEY)].tap do
          fleet.first.release
          @after = unit_dirs.size
        end
      ensure
        fleet.stop
      end

      expect([seen, @after]).to eq([[2, true], 1])
    end
  end
end
