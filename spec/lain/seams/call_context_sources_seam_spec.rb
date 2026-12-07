# frozen_string_literal: true

require "async"
require "fileutils"
require "stringio"
require "tmpdir"

# What the sandbox rung decides from reaches the call on the path a real chat takes: {Lain::CLI::Wiring} builds the
# grant store, the chronicle that folds the marks, the agent and the subagent seam. Only the provider is canned, and
# no example spawns anything: where the inner exec would run the command, a spy keeps the call's context and the
# argv the sandbox's own parts made for it.
RSpec.describe "the grants and marks a call is dispatched with", :seam do
  around do |example|
    Dir.mktmpdir("call-sources", "/tmp") do |dir|
      @base = File.realpath(dir)
      @home = File.join(@base, "home")
      @root = File.join(@home, "dev", "app")
      FileUtils.mkdir_p([@root, File.join(@base, "run")])
      saved = ENV.to_h.slice("HOME", "XDG_STATE_HOME", "XDG_CONFIG_HOME")
      ENV.update("HOME" => @home, "XDG_STATE_HOME" => File.join(@base, "state"),
                 "XDG_CONFIG_HOME" => File.join(@home, ".config"))
      raise "HOME is not the made directory" unless Dir.home == @home

      example.run
    ensure
      %w[HOME XDG_STATE_HOME XDG_CONFIG_HOME].each { ENV[_1] = saved[_1] }
    end
  end

  let(:options) { { grace: 5, approval: "auto", boundary: "sandbox", exec: "local" } }
  let(:journal_io) { StringIO.new }
  let(:chronicle) do
    Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io: journal_io), journal_path: "call-sources.ndjson")
  end
  let(:fetch) { ["tu_1", "bash", { "command" => "cargo fetch" }] }
  let(:responses) { [tool_response(fetch), text_response("settled")] }
  let(:provider) { Lain::Provider::Mock.new(responses:) }
  let(:backend) do
    Class.new(Lain::CLI::Backend) do
      def initialize(options, mock:, **)
        super(options, **)
        @mock = mock
      end

      def provider(**) = @mock
    end.new({ provider: "ollama", model: nil, max_tokens: 64 }, mock: provider, root: @root)
  end
  let(:paths) do
    Lain::Paths.new(env: { "HOME" => @home, "XDG_STATE_HOME" => File.join(@base, "state"),
                           "XDG_RUNTIME_DIR" => File.join(@base, "run") })
  end
  let(:wiring) do
    Lain::CLI::Wiring.new(human: Lain::CLI::Human.new(kind: :terminal), options:, chronicle:, paths:,
                          status_feed: instance_double(Lain::StatusFeed, bind_store: nil),
                          project: Lain::Project.new(root: @root, cwd: @root, kind: :project, detected_by: :flag))
  end
  let(:contexts) { [] }

  let(:argvs) { [] }
  let(:unspawned) do
    seen = { contexts:, argvs: }
    Class.new(SimpleDelegator) do
      define_method(:call) do |command:, launch:, **|
        seen[:contexts] << Lain::CallContext.current
        seen[:argvs] << launch.call(command).stages.sole.argv
        Lain::Exec::Capture.new(stdout: "ran\n", stderr: "", exit_status: 0)
      end
    end
  end

  before do
    allow(Lain::Sandbox::Exec).to receive(:new).and_wrap_original do |original, **given|
      original.call(**given, inner: unspawned.new(given.fetch(:inner)))
    end
  end

  after { wiring.stop_boundary }

  def agent
    recorder, @session = wiring.run_state(nil)
    wiring.wire_agent(channel: Lain::Channel.new, recorder:, session: @session, backend:)
  end

  def grants = Lain::Sandbox::Grants.for(root: @root, paths:)

  def judge_requests = provider.requests.select { _1.tools.empty? }

  def rulings(id = "tu_1") = journal_records(journal_io, "escalation").select { _1["tool_use_id"] == id }

  def ask(prompt = "build it", chatting: agent)
    Sync { |task| task.with_timeout(10) { chatting.ask(prompt) } }
    chatting
  end

  def mask_a_read
    chronicle.durable_journal << Lain::Telemetry::SourceMasked.new(tool_use_id: "tu_0", kind: :file,
                                                                   key: "#{@root}/.env", regions: 1)
  end

  context "when a host grant a human recorded is held" do
    before { grants.grant(kind: :host, subject: "crates.io", requester: Lain::Requester.main, by: "human") }

    it "hands the call the grant, and the sandbox rung runs it with no park and no judge request" do
      ask

      expect(contexts.map(&:grants)).to eq([["host:crates.io"]])
      expect(rulings.last).to include("rung" => "sandbox", "verdict" => "allow")
      expect([judge_requests, journal_records(journal_io, "park")]).to eq([[], []])
    end
  end

  context "when a write grant a human recorded is held" do
    around do |example|
      Dir.mktmpdir("call-sources-data", "/var/tmp") do |dir|
        @data = File.realpath(dir)
        example.run
      end
    end

    before do
      grants.grant(kind: :host, subject: "crates.io", requester: Lain::Requester.main, by: "human")
      grants.grant(kind: :write, subject: @data, requester: Lain::Requester.main, by: "human")
    end

    it "binds the directory writable in the argv the sandbox makes for the call" do
      ask

      expect(argvs.sole.each_cons(3)).to include(["--bind-try", @data, @data])
    end
  end

  context "when no grant is held" do
    it "hands the call none" do
      ask

      expect(contexts.map(&:grants)).to eq([[]])
    end
  end

  context "when a masked read was journaled for the main lineage" do
    it "marks the next call touched_secret" do
      chatting = agent
      mask_a_read
      ask(chatting:)

      expect(contexts.map(&:marks)).to eq([Set[:touched_secret]])
    end
  end

  context "when a leave follows a masked read" do
    let(:fetch) { ["tu_1", "bash", { "command" => "touch /opt/lain-elsewhere" }] }

    # The ask stops once its call is parked: nothing here waits for a human, or for a clock.
    def ask_until_parked(chatting)
      parks = Async::Queue.new
      chronicle.durable_journal.observe(Class.new do
        define_method(:<<) { |entry| parks.enqueue(entry) if Lain::Journal.hash_of(entry)["type"] == "park" }
      end.new)
      Sync do |task|
        asking = task.async { chatting.ask("build it") }
        parks.dequeue
        asking.stop
      end
    end

    it "parks the leave to the human, naming the masked read and when it was, and sends the judge no request" do
      chatting = agent
      mask_a_read
      ask_until_parked(chatting)

      row = journal_records(journal_io, "park").sole.to_s
      expect(judge_requests).to be_empty
      expect(row).to include("touched_secret", "source_masked", "#{@root}/.env", "Z)")
    end
  end

  context "when nothing was masked" do
    it "marks the call with nothing" do
      ask

      expect(contexts.map(&:marks)).to eq([Set[]])
    end
  end

  context "when a child is spawned after its parent was marked" do
    let(:spawn) { ["m1", "subagent", { "prompt" => "go", "role" => "researcher" }] }
    let(:responses) { [tool_response(spawn), tool_response(fetch), text_response("child done"), text_response("done")] }

    before { grants.grant(kind: :host, subject: "crates.io", requester: Lain::Requester.main, by: "human") }

    it "dispatches the child's bash with the mark inherited and the project's grants" do
      chatting = agent
      mask_a_read
      ask(chatting:)

      child = contexts.sole
      expect(child.origin).not_to be_main
      expect([child.marks, child.grants]).to eq([Set[:touched_secret], ["host:crates.io"]])
    end
  end
end
