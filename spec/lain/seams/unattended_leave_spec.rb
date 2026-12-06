# frozen_string_literal: true

require "async"
require "fileutils"
require "socket"
require "stringio"
require "tmpdir"

# A sandboxed command's first CONNECT to an ungranted host in a chat nobody sits at, on the path a real chat takes:
# {Lain::CLI::Wiring} builds the toolset, the unit with its proxy, the board and the agent. Only the provider is
# canned, and no command is spawned: where the sandbox would run one, a stand-in connects to the call's own proxy
# socket as the sandbox's forwarder would.
RSpec.describe "a leave in a run nobody attends", :seam do
  around do |example|
    Dir.mktmpdir("unattended-leave", "/tmp") do |dir|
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

  let(:kind) { :none }
  let(:options) { { grace: 5, approval: "auto", boundary: "sandbox", exec: "local" } }
  let(:journal_io) { StringIO.new }
  let(:chronicle) do
    Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io: journal_io), journal_path: "unattended-leave.ndjson")
  end
  let(:host) { "huggingface.co" }
  let(:fetch) { ["tu_1", "bash", { "command" => "curl -s https://#{host}/" }] }
  let(:provider) { Lain::Provider::Mock.new(responses: [tool_response(fetch), text_response("settled")]) }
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
    Lain::CLI::Wiring.new(human: Lain::CLI::Human.new(kind:), options:, chronicle:, paths:,
                          status_feed: instance_double(Lain::StatusFeed, bind_store: nil),
                          project: Lain::Project.new(root: @root, cwd: @root, kind: :project, detected_by: :flag))
  end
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
    recorder, session = wiring.run_state(nil)
    wiring.wire_agent(channel: Lain::Channel.new, recorder:, session:, backend:)
  end

  def proxy
    wiring.instance_variable_get(:@toolset_build).instance_variable_get(:@unit).parts.grep(Lain::Sandbox::ProxyPart).sole
  end

  def connect_as_the_sandbox(command)
    call = Lain::CallContext.current
    proxy.arm(call)
    socket = UNIXSocket.new(proxy.binds(call).each_cons(2).find { _1.first == "--bind" }.last)
    socket.write("CONNECT #{host}:443 HTTP/1.1\r\nHost: #{host}:443\r\n\r\n")
    connected << socket.gets
    socket.close
    Lain::Exec::Capture.new(stdout: "#{command}\n", stderr: proxy.after(call).join("\n"), exit_status: 0)
  end

  def grants = Lain::Sandbox::Grants.for(root: @root, paths:)

  def judge_requests = provider.requests.select { _1.tools.empty? }

  def ask(prompt = "fetch it", chatting: agent)
    Sync { |task| task.with_timeout(10) { chatting.ask(prompt) } }
    chatting
  end

  context "when no human is attached, as in a chore" do
    it "refuses the host, records the leave naming the grant and asks the judge nothing" do
      ask("fetch the model from #{host}")

      expect(connected.sole).to start_with("HTTP/1.1 403")
      expect(journal_records(journal_io, "leave_requested"))
        .to contain_exactly(a_hash_including("kind" => "host", "subject" => host, "refused" => true))
      expect([judge_requests, grants.to_a]).to eq([[], []])
    end
  end

  context "when the phone answers, as for an epic driver" do
    let(:kind) { :remote }

    def parked = wiring.approvals.to_a.sole

    it "parks the named grant, asks the judge nothing, and takes the grant on the phone's approve" do
      chatting = ask("fetch the model from #{host}")

      expect(connected.sole).to start_with("HTTP/1.1 403")
      expect(parked.call_face).to include("host:#{host}")
      expect([parked.tool, parked.input]).to eq(["grant", "host:#{host}"])
      expect([judge_requests, journal_records(journal_io, "leave_requested")]).to eq([[], []])

      parked.decide(Lain::Approval::Verdict::Approve.new, surface: "phone", authority: :human)
      ask("go on", chatting:)

      expect(grants.sole).to have_attributes(kind: :host, subject: host, by: "human")
    end
  end
end
