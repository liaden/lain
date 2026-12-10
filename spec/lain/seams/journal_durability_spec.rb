# frozen_string_literal: true

require "stringio"
require "tmpdir"

# A chat built by the production Wiring over a session journal whose IO notes
# each record and each fsync, beside the moment each model call and each tool
# handler starts.
RSpec.describe "when the session record reaches the disk", :seam do
  around { |example| with_short_runtime_dir { example.run } }

  around do |example|
    Dir.mktmpdir("lain-durability-project") do |project|
      Dir.mktmpdir("lain-durability-state") do |state|
        @project = File.realpath(project)
        @state = state
        example.run
      end
    end
  end

  let(:events) { [] }
  let(:wal_sizes) { [] }
  let(:failing) { nil }

  # Each written line becomes [:record, type], a turn as "turn:<role>", and each fsync [:fsync].
  let(:io) do
    log = events
    failure = failing
    Class.new(StringIO) do
      define_method(:write) do |bytes|
        bytes.each_line { |line| log << [:record, self.class.named(JSON.parse(line))] }
        super(bytes)
      end

      define_method(:fsync) do
        raise failure if failure

        log << [:fsync]
        0
      end

      def self.named(record) = record["type"] == "turn" ? "turn:#{record["role"]}" : record["type"]
    end.new
  end

  let(:chronicle) do
    Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io:, fsync: :on_sync, chain: Lain::Journal::Line::ORIGIN),
                             journal_path: File.join(@state, "session.ndjson"))
  end

  let(:backend_class) do
    Class.new(Lain::CLI::Backend) do
      def initialize(options, mock:, root:)
        super(options, root:)
        @mock = mock
      end

      def provider(**) = @mock
    end
  end

  before do
    log = events
    sizes = wal_sizes
    allow(Lain::Effect::Handler::Live).to receive(:new).and_wrap_original do |original, **options|
      original.call(**options).tap do |handler|
        allow(handler).to receive(:call).and_wrap_original do |call, env|
          log << [:handler, env.fetch(:effect).name]
          sizes << [:handler, env.fetch(:effect).name, wal_size]
          call.call(env)
        end
      end
    end
  end

  def call(name, input) = ["tu_#{SecureRandom.hex(4)}", name, input]

  def text(words = "done")
    Lain::Response.new(content: [{ "type" => "text", "text" => words }], stop_reason: :end_turn)
  end

  def responses(rounds) = [*rounds.map { |calls| calls.is_a?(Lain::Response) ? calls : tool_response(*calls) }, text]

  def wiring
    Lain::CLI::Wiring.new(
      options: { grace: 5, confine: "off" }, chronicle:, status_feed: instance_double(Lain::StatusFeed),
      human: Lain::CLI::Human.new(kind: :terminal),
      project: Lain::Project.new(root: @project, cwd: @project, kind: :project, detected_by: :flag),
      paths: Lain::Paths.new(env: { "XDG_STATE_HOME" => @state, "HOME" => @state,
                                    **short_runtime_env })
    )
  end

  def chat(*rounds)
    wiring = self.wiring
    recorder, session = wiring.run_state(nil)
    backend = backend_class.new({ provider: "ollama", model: nil, max_tokens: 64 },
                                mock: Lain::Provider::Mock.new(responses: responses(rounds)), root: @project)
    spy_on(backend.provider)
    agent = wiring.wire_agent(channel: Lain::Channel.new, recorder:, session:, backend:)
    board = wiring.role_spawn.seam.tool_middleware.board.call
    board.mode_switch.switch(Lain::Mode.new(approval: :bypass), surface: "spec")
    agent.ask("go")
  end

  # Each model call leaves its response frame in the chronicle's spool, as a real provider's transport does.
  def spy_on(provider)
    log = events
    allow(provider).to receive(:complete).and_wrap_original do |complete, *args, **options|
      log << [:provider]
      wal_sizes << [:provider, nil, wal_size]
      @main_fiber ||= Fiber.current
      complete.call(*args, **options).tap do
        spool_a_frame
        @between_frame_and_commit&.call
      end
    end
  end

  def spool_a_frame
    frame = chronicle.spool.open_frame(request_digest: "blake3:#{SecureRandom.hex(4)}", wire: "ollama-json")
    frame.append("{}")
    frame.close(complete: true)
  end

  def wal_size
    path = Lain::Paths.wal_for(chronicle.journal_path)
    File.exist?(path) ? File.size(path) : 0
  end

  def wal_when(kind, name = nil) = wal_sizes.select { _1.first(2) == [kind, name] }.map(&:last)

  # The records and fsyncs written before the named handler first started.
  def before_handler(name)
    events.take_while { _1 != [:handler, name] }.tap do |taken|
      raise "the #{name} handler never ran: #{events.inspect}" if taken.size == events.size
    end
  end

  # Each model turn, from its request_sent to the next one's, the last running to the end of the ask.
  def turns
    starts = events.each_index.select { events[_1] == [:record, "request_sent"] }
    starts.zip(starts.drop(1)).map { |from, to| events[from...(to || events.size)] }
  end

  def written = events.reject { %i[handler provider].include?(_1.first) }

  it "fsyncs at most twice in a model turn that writes many records and runs 1 read_file call" do
    File.write(File.join(@project, "a.txt"), "kept\n")
    chat([call("read_file", { "path" => File.join(@project, "a.txt") })])

    expect(turns.first).to include([:handler, "read_file"])
    expect(turns.map { _1.count([:fsync]) }).to all(be_between(1, 2))
    expect(turns.first.count { _1.first == :record }).to be > 2
  end

  it "fsyncs each request_sent before the provider is called" do
    chat([call("bash", { "command" => "true" })])

    called = events.each_index.select { events[_1] == [:provider] }
    expect(called.size).to eq(2)
    called.each do |at|
      before = events.take(at).reject { _1.first == :handler }
      expect(before.last(2)).to eq([[:record, "request_sent"], [:fsync]])
    end
  end

  it "fsyncs at most twice in each of 3 model turns with tools" do
    chat([call("bash", { "command" => "true" })], [call("bash", { "command" => "true" })])

    expect(turns.size).to eq(3)
    expect(turns.map { _1.count([:fsync]) }).to all(be_between(1, 2))
  end

  # A tool whose writes no sandbox profile decides is primed by the before-effect hook, which syncs after it.
  it "fsyncs a degraded prime's record before the write_file it primed for runs" do
    allow(Lain::Workspace::Snapshot).to receive(:new).and_wrap_original do |original, **options|
      raise Lain::Workspace::Snapshot::Scope::ShadowGit::Failed, "no shadow store" unless options[:scope] == :write_set

      original.call(**options)
    end
    chat([call("write_file", { "path" => File.join(@project, "b.txt"), "content" => "made\n" })])

    seen = before_handler("write_file").reject { _1.first == :handler }
    expect(seen.last(2)).to eq([[:record, "snapshot_degraded"], [:fsync]])
  end

  it "fsyncs after the last record and before the handler of an approved bash call" do
    chat([call("bash", { "command" => "true" })])

    written = before_handler("bash").reject { _1.first == :handler }
    expect(written.last).to eq([:fsync])
    expect(written).to include([:record, "turn:assistant"])
  end

  it "fsyncs after the child's last record and before the handler of a subagent's bash call" do
    chat([call("subagent", { "prompt" => "run it", "role" => "researcher" })],
         [call("bash", { "command" => "true" })], text("child done"))

    seen = before_handler("bash")
    expect(seen.reject { _1.first == :handler }.last).to eq([:fsync])
    expect(seen.rindex([:record, "child_turn"])).to be > seen.index([:handler, "subagent"])
  end

  # The response log empties only after the sync that makes the main turn durable.
  describe "the response log" do
    it "still holds a read_file turn's frame while the tool runs, and drops it at the next request's sync" do
      File.write(File.join(@project, "a.txt"), "kept\n")
      chat([call("read_file", { "path" => File.join(@project, "a.txt") })])

      expect(wal_when(:handler, "read_file").first).to be > 0
      expect(wal_when(:provider)).to eq([0, 0])
    end

    it "drops a bash turn's frame at the before-effect sync, before the handler runs" do
      chat([call("bash", { "command" => "true" })])

      expect(wal_when(:handler, "bash")).to eq([0])
    end

    # The main agent's landing and a sync both happen while a child's frame is closed and its turn is not.
    it "keeps a live child's closed frame when the main turn lands and a sync follows" do
      kept = []
      @between_frame_and_commit = lambda do
        if Fiber.current != @main_fiber && kept.empty?
          chronicle.turn_landed(by: @main_fiber)
          chronicle.sync
          kept << wal_size
        end
      end
      chat([call("subagent", { "prompt" => "run a", "role" => "researcher" }),
            call("subagent", { "prompt" => "run b", "role" => "researcher" })], text("a done"), text("b done"))

      expect(kept).to all(be > 0)
      expect(kept).not_to be_empty
    end

    # An actor parked between asks has its turn recorded; it must not pin the log for as long as it lives.
    it "is not pinned by an idle live fiber whose turn was recorded and synced" do
      parked = nil
      @between_frame_and_commit = lambda do
        parked ||= Fiber.new do
          spool_a_frame
          turn = Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                                   .commit(role: :assistant, content: [{ "type" => "text", "text" => "x" }])
          chronicle.observer.call(turn.head)
          Fiber.yield
        end.tap(&:resume)
      end
      chat([call("bash", { "command" => "true" })])

      expect(wal_when(:handler, "bash")).to eq([0])
      expect(parked).to be_alive
    end

    it "never drops a frame because a child's turn landed" do
      chat([call("subagent", { "prompt" => "run it", "role" => "researcher" })],
           [call("bash", { "command" => "true" })], text("child done"))

      expect(wal_when(:handler, "bash")).to all(be > 0)
    end
  end

  # A record that cannot be made durable stops the run: a side effect never runs
  # past a record the disk refused.
  context "when the fsync fails" do
    let(:failing) { Errno::EIO }

    it "stops the run before the request is sent, so no model call and no tool runs" do
      expect { chat([call("bash", { "command" => "true" })]) }
        .to raise_error(Lain::Journal::Unsynced, /could not be made durable/)

      expect(events).to include([:record, "request_sent"])
      expect(events).not_to include([:provider])
      expect(events).not_to include([:handler, "bash"])
    end
  end
end
