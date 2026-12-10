# frozen_string_literal: true

require "async"
require "async/variable"
require "fileutils"
require "stringio"
require "tmpdir"

# A turn's gated calls under `auto` on the path a real chat takes: {Lain::CLI::Wiring} builds the board, the
# board builds the judge-first ladder and the prefetch, and only the provider is a stand-in. Its judge requests
# wait to be released, which is how a spec sees what had started before any answer came.
module JudgePrefetchSeamSupport
  class HoldingProvider < Lain::Provider::Mock
    attr_reader :started, :cancelled

    def initialize(**)
      super
      @started = []
      @cancelled = []
      @released = Async::Variable.new
      @hung = false
    end

    def release = @released.resolve(true)

    # Every judge request from now on never answers.
    def hang! = @hung = true

    def judge_requests = requests.select { _1.tools.empty? }

    def complete(request, **)
      request.tools.empty? ? held(request) { super } : super
    end

    private

    def held(request)
      @started << request
      @hung ? Async::Variable.new.wait : @released.wait
      yield
    rescue Async::Stop
      @cancelled << request
      raise
    end
  end
end

RSpec.describe "a turn's gated calls are judged at once under auto", :seam do
  around do |example|
    Dir.mktmpdir("lain-judge-prefetch") do |dir|
      @state = File.realpath(dir)
      @cwd = File.join(@state, "services")
      FileUtils.mkdir_p(@cwd)
      example.run
    end
  end

  let(:approval) { "auto" }
  let(:journal_io) { StringIO.new }
  let(:chronicle) do
    Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io: journal_io), journal_path: "judge-prefetch.ndjson")
  end
  let(:first) { ["tu_1", "bash", { "command" => "git log --oneline -5" }] }
  let(:second) { ["tu_2", "bash", { "command" => "git log --oneline -3" }] }
  let(:provider) do
    JudgePrefetchSeamSupport::HoldingProvider.new(
      responses: [tool_response(first, second), text_response("APPROVE"), text_response("APPROVE"),
                  text_response("settled")]
    )
  end
  let(:backend) do
    Class.new(Lain::CLI::Backend) do
      def initialize(options, mock:, **)
        super(options, **)
        @mock = mock
      end

      def provider(**) = @mock
    end.new({ provider: "ollama", model: nil, max_tokens: 64 }, mock: provider, root: @state)
  end
  let(:wiring) do
    Lain::CLI::Wiring.new(human: Lain::CLI::Human.new(kind: :terminal),
                          options: { grace: 5, approval:, boundary: "ladder" },
                          chronicle:, status_feed: instance_double(Lain::StatusFeed, bind_store: nil),
                          paths: Lain::Paths.new(env: { "XDG_STATE_HOME" => @state, "HOME" => @state }),
                          project: Lain::Project.new(root: @state, cwd: @cwd, kind: :project, detected_by: :flag))
  end

  def prefetches = journal_records(journal_io, "judge_prefetch").map { _1.except("ts") }

  def agent
    recorder, session = wiring.run_state(nil)
    wiring.wire_agent(channel: Lain::Channel.new, recorder:, session:, backend:)
  end

  # Yields once both judge requests are in flight; the 5 seconds only bounds a spec that never gets there.
  def with_both_requests_started(chatting)
    Sync do |task|
      asked = task.async { chatting.ask("show the log") }
      task.with_timeout(5) { sleep 0.01 until provider.started.size == 2 }
      yield task, asked
    end
  end

  def result_ids
    provider.requests.last.messages.last.fetch("content").map { _1.fetch("tool_use_id") }
  end

  it "starts both judge requests before the first answers, then runs the calls in order on their verdicts" do
    with_both_requests_started(agent) do |task, asked|
      expect(provider.started.size).to eq(2)
      provider.release
      task.with_timeout(5) { asked.wait }
    end

    expect(result_ids).to eq(%w[tu_1 tu_2])
    expect(provider.judge_requests.size).to eq(2)
    expect(prefetches).to eq([{ "type" => "judge_prefetch", "call" => "bash(#{first.last.inspect})", "used" => true },
                              { "type" => "judge_prefetch", "call" => "bash(#{second.last.inspect})",
                                "used" => true }])
  end

  context "when the approval level is ask" do
    let(:approval) { "ask" }

    it "starts no judge request, since the judge is not asked at this level" do
      chatting = agent
      Sync do |task|
        asked = task.async { chatting.ask("show the log") }
        first_parked = task.with_timeout(5) { wiring.approvals.dequeue }

        expect(provider.started).to be_empty
        first_parked.deny(surface: "tty", authority: :human)
        task.with_timeout(5) { wiring.approvals.dequeue }.deny(surface: "tty", authority: :human)
        task.with_timeout(5) { asked.wait }
      end

      expect(prefetches).to be_empty
    end
  end

  context "when a call's disclosure carries notes the gate's context holds" do
    let(:first) { ["tu_1", "bash", { "command" => "curl -s http://127.0.0.1:9/x" }] }

    it "still takes the fetched verdict, with one judge request per call" do
      with_both_requests_started(agent) do |task, asked|
        provider.release
        task.with_timeout(5) { asked.wait }
      end

      expect(provider.judge_requests.size).to eq(2)
      expect(prefetches.map { _1.fetch("used") }).to eq([true, true])
    end
  end

  context "when a rule settles one of the calls before the judge is reached" do
    before do
      allowed = Lain::Approval::Remembered.new(allow: [{ "tool" => "bash", "input" => first.last }])
      allow(Lain::Approval::Remembered).to receive(:from).and_return(allowed)
    end

    it "leaves that call's fetched verdict unused, and the other's used" do
      with_both_requests_started(agent) do |task, asked|
        provider.release
        task.with_timeout(5) { asked.wait }
      end

      expect(prefetches.map { _1.values_at("call", "used") })
        .to contain_exactly(["bash(#{first.last.inspect})", false], ["bash(#{second.last.inspect})", true])
    end
  end

  it "cancels both judge requests when the turn is stopped, and journals no prefetch after it" do
    provider.hang!
    with_both_requests_started(agent) do |task, asked|
      asked.stop
      task.yield
    end

    expect(provider.cancelled.size).to eq(2)
    expect(prefetches).to be_empty
  end
end

# The real judged rung and the real prefetch over a tree a call changes: what the judge is told about the
# second call moves once the first has run, so its fetched verdict answers a request nobody makes any more.
RSpec.describe "a fetched verdict for a call whose facts moved", :seam do
  around do |example|
    Dir.mktmpdir("lain-judge-prefetch-facts") do |dir|
      @root = File.realpath(dir)
      example.run
    end
  end

  let(:journal_io) { StringIO.new }
  let(:journal) { Lain::Journal.new(io: journal_io) }
  let(:prompts) { [] }
  let(:provider) do
    asked = prompts
    Class.new do
      define_method(:complete) do |request, **|
        asked << request.messages.sole.fetch("content")
        Lain::Response.new(content: [{ "type" => "text", "text" => "approve" }], stop_reason: :end_turn)
      end
    end.new
  end
  let(:policy) do
    Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: @root, cwd: @root, root: @root),
                                  home: @root, root: @root)
  end
  let(:session) { Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: @root, env: {})) }
  let(:made) { File.join(@root, "d") }

  # What lain tells the judge of a call's command moves when the directory it names appears.
  let(:facts) do
    lambda do |_command, _cwd, **|
      Lain::Approval::Judge::Facts.new([], masked: File.directory?(made) ? [made] : [])
    end
  end

  def bash(id, command) = Lain::Effect::ToolCall.new(tool_use_id: id, name: "bash", input: { "command" => command })

  def prefetches = journal_records(journal_io, "judge_prefetch").map { _1.values_at("call", "used") }

  it "asks the judge again for that call, and journals its fetched verdict unused" do
    judged = nil
    prefetch = Lain::Approval::JudgePrefetch.new(inquire: ->(effect, within) { judged.inquiry(effect, within) },
                                                 auto: -> { true }, journal:)
    judge = Lain::Approval::Judge.new(provider:, model: "judge-model", slots: Lain::Prompt::Slots.new(fills: {}))
    judged = Lain::Approval::Judged.new(judge:, policy:, asking: ->(*) { raise "parked" }, journal:, facts:, prefetch:)
    making = bash("tu_1", "mkdir d")
    listing = bash("tu_2", "ls d")

    rulings = Sync do
      turn = prefetch.start([making, listing], context: session)
      [judged.call(making, session), FileUtils.mkdir_p(made), judged.call(listing, session)].tap { turn.finish }
    end

    expect([rulings.first.verdict, rulings.last.verdict, prompts.size]).to eq([:allow, :allow, 3])
    expect(prefetches).to contain_exactly(['bash({"command" => "mkdir d"})', true],
                                          ['bash({"command" => "ls d"})', false])
  end
end
