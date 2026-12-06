# frozen_string_literal: true

require "async"
require "fileutils"
require "stringio"
require "tmpdir"

# A real chat on the sandbox arm, built the way the CLI builds it: {Lain::CLI::Wiring} makes the toolset, the unit and
# the board, and only the provider is canned. HOME and the state directories are ones the example made, so nothing
# here touches the real home.
RSpec.shared_context "with a sandbox chat" do
  around do |example|
    Dir.mktmpdir("sandbox-chat", "/tmp") do |dir|
      @base = File.realpath(dir)
      @home = File.join(@base, "home")
      @root = File.join(@home, "dev", "app")
      saved = ENV.to_h.slice("HOME", "XDG_STATE_HOME", "XDG_CONFIG_HOME")
      FileUtils.mkdir_p([@root, File.join(@base, "run")])
      ENV.update("HOME" => @home, "XDG_STATE_HOME" => File.join(@base, "state"),
                 "XDG_CONFIG_HOME" => File.join(@home, ".config"))
      raise "HOME is not the made directory" unless Dir.home == @home

      example.run
    ensure
      %w[HOME XDG_STATE_HOME XDG_CONFIG_HOME].each { ENV[_1] = saved[_1] }
    end
  end

  let(:journal_io) { StringIO.new }
  let(:paths) do
    Lain::Paths.new(env: { "HOME" => @home, "XDG_STATE_HOME" => File.join(@base, "state"),
                           "XDG_RUNTIME_DIR" => File.join(@base, "run") })
  end

  before { SandboxGate.require!(:userns) }

  after { @wiring&.stop_boundary }

  def provider_for(calls, responses)
    Lain::Provider::Mock.new(responses: [tool_response(*calls), *responses])
  end

  def backend_over(provider)
    Class.new(Lain::CLI::Backend) do
      def initialize(options, mock:, **)
        super(options, **)
        @mock = mock
      end

      def provider(**) = @mock
    end.new({ provider: "ollama", model: nil, max_tokens: 64 }, mock: provider, root: @root)
  end

  def wiring_for(approval)
    chronicle = Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io: journal_io),
                                         journal_path: "sandbox-chat.ndjson")
    Lain::CLI::Wiring.new(human: Lain::CLI::Human.new(kind: :terminal), paths:, chronicle:,
                          options: { grace: 5, approval:, boundary: "sandbox", exec: "local" },
                          status_feed: instance_double(Lain::StatusFeed, bind_store: nil),
                          project: Lain::Project.new(root: @root, cwd: @root, kind: :project, detected_by: :flag))
  end

  def ask_through(wiring)
    recorder, @session = wiring.run_state(nil)
    chatting = wiring.wire_agent(channel: Lain::Channel.new, recorder:, session: @session,
                                 backend: backend_over(@provider))
    Sync do |task|
      answering = task.async { yield task } if block_given?
      task.with_timeout(20) { chatting.ask("go") }
    ensure
      answering&.stop
    end
  end

  def chat(*calls, approval: "ask", verdicts: ["settled"], &)
    @provider = provider_for(calls, verdicts.map { text_response(_1) })
    @wiring = wiring_for(approval)
    ask_through(@wiring, &)
    @provider.requests.last.messages.last.fetch("content").map { _1["content"] }
  end

  def bash(command, **, &) = chat(["tu_1", "bash", { "command" => command }], **, &).first

  def next_park(task) = task.with_timeout(10) { @wiring.approvals.dequeue }

  def grants = Lain::Sandbox::Grants.for(root: @root, paths:)
end
