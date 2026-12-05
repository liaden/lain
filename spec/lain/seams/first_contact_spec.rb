# frozen_string_literal: true

require "async"
require "fileutils"
require "socket"
require "stringio"
require "tmpdir"

# A sandboxed command's first CONNECT to a host, on the path a real chat takes: {Lain::CLI::Wiring} builds the toolset,
# the unit with its proxy, the board and the agent, and nothing here builds a server, a queue or a judge by hand. Only
# the provider is canned, and no command is spawned: where the sandbox would run one, a stand-in connects to the
# call's own proxy socket as the sandbox's forwarder would.
RSpec.describe "first contact with a host", :seam do
  around do |example|
    Dir.mktmpdir("first-contact", "/tmp") do |dir|
      @base = File.realpath(dir)
      @home = File.join(@base, "home")
      @root = File.join(@home, "dev", "app")
      FileUtils.mkdir_p([@root, File.join(@base, "run")])
      saved = ENV.to_h.slice("HOME", "XDG_STATE_HOME", "XDG_CONFIG_HOME")
      # The backend reads the project's config through the environment's paths, not the ones this spec hands the wiring.
      ENV.update("HOME" => @home, "XDG_STATE_HOME" => File.join(@base, "state"),
                 "XDG_CONFIG_HOME" => File.join(@home, ".config"))
      raise "HOME is not the made directory" unless Dir.home == @home

      example.run
    ensure
      %w[HOME XDG_STATE_HOME XDG_CONFIG_HOME].each { ENV[_1] = saved[_1] }
    end
  end

  let(:approval) { "auto" }
  let(:options) { { grace: 5, approval:, boundary: "sandbox", exec: "local" } }
  let(:journal_io) { StringIO.new }
  let(:chronicle) do
    Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io: journal_io), journal_path: "first-contact.ndjson")
  end
  let(:fetch) { ["tu_1", "bash", { "command" => "curl -s https://huggingface.co/" }] }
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
  let(:host) { "huggingface.co" }
  let(:connected) { [] }

  before do
    allow(Addrinfo).to receive(:getaddrinfo).and_raise(SocketError)
    allow(Lain::Sandbox::Exec).to receive(:new).and_wrap_original do |original, **given|
      original.call(**given).tap do |exec|
        allow(exec).to receive(:call) { |command:, **| connect_as_the_sandbox(command) }
      end
    end
  end

  after { wiring.stop_boundary }

  def agent
    recorder, @session = wiring.run_state(nil)
    wiring.wire_agent(channel: Lain::Channel.new, recorder:, session: @session, backend:)
  end

  def proxy
    wiring.instance_variable_get(:@toolset_build).instance_variable_get(:@unit).parts.grep(Lain::Sandbox::ProxyPart).sole
  end

  # What the forwarder inside the sandbox does for `curl`: 1 CONNECT to the call's socket, read until the answer.
  def connect_as_the_sandbox(command)
    call = Lain::CallContext.current
    proxy.arm(call)
    socket = UNIXSocket.new(proxy.binds(call).each_cons(2).find { _1.first == "--bind" }.last)
    socket.write("CONNECT #{host}:443 HTTP/1.1\r\nHost: #{host}:443\r\n\r\n")
    connected << socket.gets
    socket.close
    notes = proxy.after(call)
    Lain::Exec::Capture.new(stdout: "#{command}\n", stderr: notes.join("\n"), exit_status: 0)
  end

  def grants = Lain::Sandbox::Grants.for(root: @root, paths:)

  def judge_requests = provider.requests.select { _1.tools.empty? }

  def admitted = journal_records(journal_io, "proxy_admitted")

  def refused = journal_records(journal_io, "proxy_refused")

  def ask(prompt = "fetch it", chatting: agent)
    Sync { |task| task.with_timeout(10) { chatting.ask(prompt) } }
    chatting
  end

  def parked = wiring.approvals.to_a.sole

  context "when the approval is auto and the task named the host" do
    let(:responses) { [tool_response(fetch), text_response("APPROVE"), text_response("settled")] }

    it "asks the judge the switchboard built, grants the host by the judge, and lets the CONNECT past first contact" do
      ask("fetch the model from #{host}")

      expect(judge_requests.size).to eq(1)
      expect(grants.sole).to have_attributes(kind: :host, subject: host, by: "judge")
      expect(admitted).to contain_exactly(a_hash_including("host" => host, "reason" => "judge"))
      expect(refused).to contain_exactly(a_hash_including("host" => host, "klass" => "unresolved"))
    end
  end

  context "when the approval is auto and a tool result showed the host" do
    let(:read) { ["tu_0", "read_file", { "path" => "notes.txt" }] }
    let(:fetch) { ["tu_1", "bash", { "command" => "curl -s https://paste.example/" }] }
    let(:host) { "paste.example" }
    let(:responses) { [tool_response(read), tool_response(fetch), text_response("settled")] }

    before { File.write(File.join(@root, "notes.txt"), "the notes are at https://paste.example/raw/1\n") }

    it "refuses the CONNECT, parks the named grant to the human, and never asks the judge" do
      ask

      expect(connected.sole).to start_with("HTTP/1.1 403")
      expect(refused).to contain_exactly(a_hash_including("host" => host, "klass" => "ungranted"))
      expect(parked.call_face).to include("host:paste.example")
      expect(judge_requests).to be_empty
    end
  end

  context "when the approval is ask, with the turn-start judge prefetch on as the wiring passes it" do
    let(:approval) { "ask" }

    it "parks the host to the human, and the judge receives no request" do
      ask("fetch the model from #{host}")

      expect(parked.call_face).to include("host:#{host}")
      expect([judge_requests.size, journal_records(journal_io, "judge_prefetch").size]).to eq([0, 0])
      expect(connected.sole).to start_with("HTTP/1.1 403")
    end
  end

  context "when the approval is bypass and the task named the host" do
    let(:approval) { "bypass" }

    it "admits it for the call, journaled as bypass, with no judge request and nothing granted" do
      ask("fetch the model from #{host}")

      expect(admitted).to contain_exactly(a_hash_including("host" => host, "reason" => "bypass"))
      expect([judge_requests.size, grants.to_a]).to eq([0, []])
    end
  end

  context "when the approval is bypass and a tool result showed the host" do
    let(:approval) { "bypass" }
    let(:read) { ["tu_0", "read_file", { "path" => "notes.txt" }] }
    let(:fetch) { ["tu_1", "bash", { "command" => "curl -s https://paste.example/" }] }
    let(:host) { "paste.example" }
    let(:responses) { [tool_response(read), tool_response(fetch), text_response("settled")] }

    before { File.write(File.join(@root, "notes.txt"), "see https://paste.example/raw/1\n") }

    it "refuses the CONNECT and parks the named grant to the human" do
      ask

      expect(parked.call_face).to include("host:paste.example")
      expect(admitted).to be_empty
    end
  end

  context "when the human answers the park" do
    let(:approval) { "ask" }
    let(:responses) { [tool_response(fetch), text_response("settled"), text_response("again")] }
    let(:note) { "the human granted host #{host}" }

    it "writes the grant on y, and the model's next request carries a note naming it" do
      chatting = ask("fetch the model from #{host}")
      expect(provider.requests.map { _1.messages.to_s }).to all(satisfy { !_1.include?(note) })
      parked.decide(Lain::Approval::Verdict::Approve.new, surface: "tty", authority: :human)
      ask("go on", chatting:)

      expect(grants.sole).to have_attributes(kind: :host, subject: host, by: "human")
      expect(provider.requests.last.messages.to_s).to include(note)
    end

    it "tells the model of a refusal, and writes nothing" do
      chatting = ask("fetch the model from #{host}")
      parked.deny(surface: "tty", authority: :human)
      ask("go on", chatting:)

      expect(grants.to_a).to be_empty
      expect(provider.requests.last.messages.to_s).to include("the human refused host #{host}")
    end
  end

  context "when a lockfile names the registry" do
    let(:host) { "index.crates.io" }
    let(:fetch) { ["tu_1", "bash", { "command" => "cargo fetch" }] }
    let(:responses) { [tool_response(fetch), text_response("APPROVE"), text_response("settled")] }
    let(:lock) { %(version = 4\n\n[[package]]\nname = "x"\nsource = "sparse+https://index.crates.io/"\n) }
    let(:config) { nil }

    before do
      FileUtils.cp_r("#{SeedRepo.at("Cargo.lock" => lock)}/.", @root)
      next unless config

      project_dir = Lain::ProjectDir.new(root: @root, paths:)
      FileUtils.mkdir_p(File.dirname(project_dir.config))
      File.write(project_dir.config, config)
      Lain::Project::Trust.for(project_dir:, paths:).grant!
    end

    it "admits it as a lockfile host, with no judge request and nothing granted" do
      ask("fetch the crates")

      expect(admitted).to contain_exactly(a_hash_including("host" => host, "reason" => "lockfile",
                                                           "source" => "Cargo.lock"))
      expect([judge_requests.size, grants.to_a]).to eq([0, []])
    end

    context "when the project's config always asks about it" do
      let(:config) { "grants always_ask: %w[index.crates.io]\n" }

      it "sends it to first contact all the same, where the judge settles it" do
        ask("fetch the crates")

        expect(admitted).to contain_exactly(a_hash_including("host" => host, "reason" => "judge"))
        expect(judge_requests.size).to eq(1)
      end
    end
  end
end
