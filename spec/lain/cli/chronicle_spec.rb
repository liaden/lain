# frozen_string_literal: true

require "json"
require "stringio"
require "tmpdir"

# Integration round: the journal+scribe lifecycle, lifted out of the thin
# Thor executable the way CLI::Backend lifted provider resolution. The exe
# wires; the Chronicle owns WHEN the journal opens, what the scribe's header
# pins (the finished toolset -- hence the two-phase start), which journal
# telemetry lands in (tee || session journal), per-iteration turn durability,
# and how the record closes. Chronicle::Null is the --no-journal duck, so the
# exe carries no scribe nil-checks.
RSpec.describe Lain::CLI::Chronicle do
  def sections(**given) = SessionSections.complete(**given)

  subject(:chronicle) { described_class.new(journal:) }

  let(:context) { Lain::Context.new(model: "claude-opus-4-8", max_tokens: 1024, system: "be terse") }
  let(:toolset) { Lain::Toolset.new([EchoTool.new]) }
  let(:store) { Lain::Dag::Factory.store }
  let(:journal_io) { StringIO.new }
  let(:journal) { Lain::Journal.new(io: journal_io) }
  let(:timeline) { Lain::Dag::Factory.timeline(store:).commit(role: :user, content: text("hi")) }

  # Notes how many lines the IO held at each fsync.
  let(:fsyncs) do
    Class.new(StringIO) do
      def synced_at = @synced_at ||= []

      def fsync
        synced_at << string.lines.size
        0
      end
    end
  end

  def text(body) = [{ "type" => "text", "text" => body }]

  def records = journal_records(journal_io)
  def of_type(type) = journal_records(journal_io, type)

  describe ".for" do
    it "opens a recording Chronicle on a Paths-based journal that fsyncs only when synced" do
      in_tmpdir do |dir|
        paths = Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => dir }))
        allow(Lain::Journal).to receive(:open).and_call_original
        opened = described_class.for(enabled: true, paths:, root: Dir.pwd)

        expect(Lain::Journal).to have_received(:open).with(anything, hash_including(fsync: :on_sync))

        expect(opened).to be_a(described_class)
        opened.start(context:, toolset:, sections: SessionSections.complete)
        session_files = Dir.glob(File.join(dir, "lain", "sessions", "**", "*.ndjson"))
        expect(session_files.size).to eq(1)
        expect(JSON.parse(File.read(session_files.first).lines.first)).to include("type" => "session")
        opened.close
      end
    end

    it "chains every line of the session file to the line before it" do
      in_tmpdir do |dir|
        opened = described_class.for(enabled: true,
                                     paths: Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => dir })),
                                     root: Dir.pwd)
        opened.start(context:, toolset:, sections: SessionSections.complete)
        opened.durable_journal << { "type" => "note" }
        opened.close

        lines = File.read(opened.journal_path).lines
        links = [Lain::Journal::Line::ORIGIN, *lines[0...-1].map { |line| Lain::Journal::Line.link(line) }]
        expect(lines.size).to eq(3)
        expect(lines.map { |line| JSON.parse(line)["prev"] }).to eq(links)
        expect(lines).to all(start_with('{"ts":')).and(all(match(/\A\{"ts":"[^"]*","type":/)))
      end
    end

    it "files the journal under the given project root rather than the working directory" do
      in_tmpdir do |dir|
        paths = Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => dir }))
        opened = described_class.for(enabled: true, paths:, root: "/")

        expect(File.dirname(opened.journal_path)).to eq(paths.sessions_dir(project: paths.project_hash("/")))
        opened.close
      end
    end

    it "records the resolved project root in the session header, and the Loader still loads the file" do
      in_tmpdir do |dir|
        root = File.join(dir, "repo")
        FileUtils.mkdir_p(root)
        link = File.join(dir, "link")
        File.symlink(root, link)
        paths = Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => dir }))
        opened = described_class.for(enabled: true, paths:, root: link)
        opened.start(context:, toolset:, sections: SessionSections.complete)
        opened.close

        lines = File.readlines(opened.journal_path)
        expect(JSON.parse(lines.first)).to include("type" => "session", "root" => File.realpath(root))
        expect { Lain::Bench::Session::Loader.new(lines).recording }.not_to raise_error
      end
    end

    it "still starts when the project root is deleted after the chronicle opened" do
      in_tmpdir do |dir|
        root = File.join(dir, "gone")
        FileUtils.mkdir_p(root)
        paths = Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => dir }))
        opened = described_class.for(enabled: true, paths:, root:)
        FileUtils.rm_rf(root)

        expect { opened.start(context:, toolset:, sections: SessionSections.complete) }.not_to raise_error
        opened.close
      end
    end

    it "carries a listener handed to the Null duck in its instrumentation" do
      listener = Object.new
      null = described_class.for(enabled: false, root: Dir.pwd).listen(listener)

      expect(null.instrumentation.transition_listener).to be(listener)
    end

    it "answers the Null duck when journaling is off (--no-journal)" do
      expect(described_class.for(enabled: false, root: Dir.pwd)).to be_a(described_class::Null)
      expect(described_class.for(enabled: nil, root: Dir.pwd)).to be_a(described_class::Null)
    end

    it "files the --no-journal tee journal under the root's directory, from a subdirectory" do
      Dir.mktmpdir do |dir|
        base = File.realpath(dir)
        root = File.join(base, "repo")
        sub = File.join(root, "sub")
        FileUtils.mkdir_p(sub)
        env = { "XDG_STATE_HOME" => File.join(base, "state"), "HOME" => base }
        paths = Lain::Paths.new(env: SpecHome.env(env))

        with_env(env) do
          Dir.chdir(sub) { described_class.for(enabled: false, root:, paths:).wrap_tee(Lain::Channel::Null.instance) }
        end

        expect(Dir.children(paths.container("sessions", key: paths.project_hash(root)))).not_to be_empty
        expect(Dir.exist?(paths.container("sessions", key: paths.project_hash(sub)))).to be(false)
      end
    end

    # /fork composes `<session>@<head>` from this reader, so the opened
    # chronicle must name the very file `.for` put on disk.
    it "exposes the opened journal's path -- the session identity /fork forks" do
      in_tmpdir do |dir|
        paths = Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => dir }))
        opened = described_class.for(enabled: true, paths:, root: Dir.pwd)

        expect(Dir.glob(File.join(dir, "lain", "sessions", "**", "*.ndjson"))).to eq([opened.journal_path])
        opened.close
      end
    end
  end

  it "answers no journal_path for an injected-io chronicle -- there is no file to fork" do
    expect(chronicle.journal_path).to be_nil
  end

  # The last obligation: chat must actually write a `.wal` when journaling
  # is on. #spool derives the sibling path from the SAME Journal.default_path
  # `.for` opened -- proven here by writing one frame and checking it landed
  # beside the NDJSON, not by trusting a stubbed path.
  describe "#spool" do
    it "opens no file until the spool is actually used" do
      in_tmpdir do |dir|
        paths = Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => dir }))
        opened = described_class.for(enabled: true, paths:, root: Dir.pwd)

        expect(Dir.glob(File.join(dir, "lain", "sessions", "**", "*.wal"))).to be_empty
        opened.close
      end
    end

    it "passes the wire through to the frame it opens" do
      in_tmpdir do |dir|
        paths = Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => dir }))
        opened = described_class.for(enabled: true, paths:, root: Dir.pwd)

        opened.spool.open_frame(request_digest: "blake3:abc", wire: "ollama-ndjson").close(complete: true)

        wal_path = Dir.glob(File.join(dir, "lain", "sessions", "**", "*.wal")).first
        expect(Lain::Provider::ResponseWal.new(wal_path).frames.to_a.fetch(0).wire).to eq("ollama-ndjson")
        opened.close
      end
    end

    it "spools a frame into <session-stem>.wal, beside the NDJSON" do
      in_tmpdir do |dir|
        paths = Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => dir }))
        opened = described_class.for(enabled: true, paths:, root: Dir.pwd)

        frame = opened.spool.open_frame(request_digest: "blake3:abc", wire: "anthropic-sse")
        frame.append("hello")
        frame.close(complete: true)

        session_path = Dir.glob(File.join(dir, "lain", "sessions", "**", "*.ndjson")).first
        wal_path = Dir.glob(File.join(dir, "lain", "sessions", "**", "*.wal")).first
        expect(wal_path).to eq(session_path.sub(/\.ndjson\z/, ".wal"))
        opened.close
      end
    end

    it "memoizes the spool -- every provider this run builds tees into the SAME file" do
      in_tmpdir do |dir|
        paths = Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => dir }))
        opened = described_class.for(enabled: true, paths:, root: Dir.pwd)

        expect(opened.spool).to be(opened.spool)
        opened.close
      end
    end

    # The WAL fd otherwise outlives the process's own close bracket: #close
    # closed the scribe and the journal, but the memoized spool -- a
    # long-lived append handle spanning every frame of the session -- had no
    # production caller of its own #close at all.
    it "#close closes the spool it opened, once the spool has actually been used" do
      in_tmpdir do |dir|
        paths = Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => dir }))
        opened = described_class.for(enabled: true, paths:, root: Dir.pwd)

        spool = opened.spool
        expect(spool).to receive(:close).and_call_original
        opened.close
      end
    end

    # Never force the lazy open just to close it: a run that never spooled a
    # frame must still create no `.wal` file, even at teardown.
    it "#close does not open the spool merely to close it" do
      in_tmpdir do |dir|
        paths = Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => dir }))
        opened = described_class.for(enabled: true, paths:, root: Dir.pwd)

        expect(Lain::Provider::ResponseWal).not_to receive(:new)
        opened.close

        expect(Dir.glob(File.join(dir, "lain", "sessions", "**", "*.wal"))).to be_empty
      end
    end
  end

  describe "a chat whose spool holds nothing" do
    def chat(opened)
      opened.start(context:, toolset:, sections: SessionSections.complete)
      opened.catch_up(timeline)
      opened.turn_landed
      opened.sync
    end

    it "closes a chronicle with no journal path over a null spool" do
      expect(chronicle.spool).to be_a(Lain::Provider::Spool::Null)
      chat(chronicle)

      expect { chronicle.close }.not_to raise_error
    end

    it "creates no response log across a sync, a promotion and a close" do
      in_tmpdir do |dir|
        paths = Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => dir }))
        opened = described_class.for(enabled: true, btw: true, paths:, root: Dir.pwd)
        chat(opened)
        opened.promote!
        opened.turn_landed
        opened.close

        expect(Dir.glob(File.join(dir, "lain", "sessions", "**", "*.wal*"))).to be_empty
      end
    end
  end

  describe "#close retiring the response log" do
    let(:paths_for) { ->(dir) { Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => dir })) } }

    def spooled_chronicle(dir)
      opened = described_class.for(enabled: true, paths: paths_for.call(dir), root: Dir.pwd)
      opened.start(context:, toolset:, sections: SessionSections.complete)
      opened
    end

    def wal_files(dir, pattern) = Dir.glob(File.join(dir, "lain", "sessions", "**", pattern))

    it "leaves no .wal beside the session when every turn landed" do
      in_tmpdir do |dir|
        opened = spooled_chronicle(dir)
        frame = opened.spool.open_frame(request_digest: "blake3:abc", wire: "anthropic-sse")
        frame.append("hello")
        frame.close(complete: true)
        opened.turn_landed
        opened.sync
        opened.close(reason: :exit)

        expect(wal_files(dir, "*.wal")).to be_empty
        expect(wal_files(dir, "*.wal.gz")).to be_empty
      end
    end

    it "keeps a frame nobody recorded as a smaller .wal.gz with the same frames" do
      in_tmpdir do |dir|
        opened = spooled_chronicle(dir)
        frame = opened.spool.open_frame(request_digest: "blake3:abc", wire: "anthropic-sse")
        frame.append("hello" * 1000)
        frame.close(complete: true)
        raw_size = File.size(Lain::Paths.wal_for(opened.journal_path))
        opened.close(reason: :exit)

        gz = Lain::Paths.wal_gz_for(opened.journal_path)
        expect(wal_files(dir, "*.wal")).to be_empty
        expect(File.size(gz)).to be < raw_size
        expect(Zlib::GzipReader.open(gz, &:read).bytesize).to eq(raw_size)
      end
    end

    it "keeps the raw .wal when the session ends for any other reason" do
      in_tmpdir do |dir|
        opened = spooled_chronicle(dir)
        opened.spool.open_frame(request_digest: "blake3:abc", wire: "anthropic-sse").close(complete: true)
        opened.close(reason: :interrupted)

        expect(wal_files(dir, "*.wal").size).to eq(1)
        expect(wal_files(dir, "*.wal.gz")).to be_empty
      end
    end
  end

  # The ephemeral (--btw) lifecycle end-to-end through the
  # Chronicle. `.for(btw: true)` journals to the marked filename; a clean
  # `:exit` close reaps an UNPROMOTED ephemeral (journal + wal); every other
  # close reason leaves both for salvage, as does a hard kill (no code runs).
  # Promotion is exposed ON the chronicle because the chronicle owns the live
  # paths: it renames via {Lain::Paths::Ephemeral} AND retargets its own wal
  # derivation, so a lazily-opened first frame after promotion cannot
  # re-create the stale marked `.btw.wal`.
  describe "an ephemeral (--btw) chronicle" do
    around do |example|
      Dir.mktmpdir { |dir| @state_home = dir and example.run }
    end

    let(:paths) { Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => @state_home })) }

    def globbed(pattern) = Dir.glob(File.join(@state_home, "lain", "sessions", "**", pattern))

    def spool_frame(spool, digest: "blake3:abc")
      frame = spool.open_frame(request_digest: digest, wire: "anthropic-sse")
      frame.append("raw response bytes")
      frame.close(complete: true)
    end

    it ".for(btw: true) journals to <ts>-<pid>.btw.ndjson" do
      opened = described_class.for(enabled: true, btw: true, paths:, root: Dir.pwd)
      opened.start(context:, toolset:, sections: SessionSections.complete)

      names = globbed("*.btw.ndjson").map { |path| File.basename(path) }
      expect(names.size).to eq(1)
      expect(names.first).to match(/\A\d{8}T\d{6}-\d+\.btw\.ndjson\z/)
      opened.close(reason: :interrupted)
    end

    it "reaps journal and wal on a clean :exit close while unpromoted" do
      opened = described_class.for(enabled: true, btw: true, paths:, root: Dir.pwd)
      opened.start(context:, toolset:, sections: SessionSections.complete)
      spool_frame(opened.spool)
      expect(globbed("*.btw.wal").size).to eq(1)

      opened.close(reason: :exit)

      expect(globbed("*").select { |entry| File.file?(entry) }).to be_empty
    end

    it "leaves both files on any non-:exit close -- the crash-adjacent paths keep their salvage pair" do
      opened = described_class.for(enabled: true, btw: true, paths:, root: Dir.pwd)
      opened.start(context:, toolset:, sections: SessionSections.complete)
      spool_frame(opened.spool)

      opened.close(reason: :interrupted)

      expect(globbed("*.btw.ndjson").size).to eq(1)
      expect(globbed("*.btw.wal").size).to eq(1)
    end

    it "#promote! renames the pair, and the :exit close then keeps it" do
      opened = described_class.for(enabled: true, btw: true, paths:, root: Dir.pwd)
      opened.start(context:, toolset:, sections: SessionSections.complete)
      spool_frame(opened.spool)

      promoted = opened.promote!
      opened.close(reason: :exit)

      expect(File.exist?(promoted)).to be(true)
      expect(globbed("*.btw.*")).to be_empty
      expect(globbed("*.wal").map { |path| File.basename(path) })
        .to eq([File.basename(Lain::Paths.wal_for(promoted))])
    end

    it "keeps recording through the same journal fd after #promote! -- turns land in the promoted file" do
      opened = described_class.for(enabled: true, btw: true, paths:, root: Dir.pwd)
      opened.start(context:, toolset:, sections: SessionSections.complete)

      promoted = opened.promote!
      opened.catch_up(timeline)
      opened.close(reason: :exit)

      types = File.foreach(promoted).map { |line| JSON.parse(line)["type"] }
      expect(types.first).to eq("session")
      expect(types).to include("turn", "session_closed")
    end

    # The reviewer's trap: the spool memoizes BEFORE promotion, and the wal
    # opens lazily on the first frame -- a naive path capture would re-create
    # the stale marked `.btw.wal` after the rename.
    it "a first wal frame spooled AFTER #promote! lands at the promoted path" do
      opened = described_class.for(enabled: true, btw: true, paths:, root: Dir.pwd)
      opened.start(context:, toolset:, sections: SessionSections.complete)
      spool = opened.spool
      expect(globbed("*.wal")).to be_empty

      opened.promote!
      spool_frame(spool)

      expect(globbed("*.btw.wal")).to be_empty
      expect(globbed("*.wal").size).to eq(1)
      opened.close(reason: :interrupted)
    end

    it "frames spooled BEFORE promotion survive it, and later frames append to the same renamed wal" do
      opened = described_class.for(enabled: true, btw: true, paths:, root: Dir.pwd)
      opened.start(context:, toolset:, sections: SessionSections.complete)
      spool = opened.spool
      spool_frame(spool, digest: "blake3:before")

      opened.promote!
      spool_frame(spool, digest: "blake3:after")
      opened.close(reason: :interrupted)

      wals = globbed("*.wal")
      expect(wals.size).to eq(1)
      digests = Lain::Provider::ResponseWal.new(wals.first).frames.map(&:request_digest)
      expect(digests).to eq(%w[blake3:before blake3:after])
    end
  end

  describe "two-phase start" do
    it "refuses a start that names no sections" do
      expect { chronicle.start(context:, toolset:) }.to raise_error(ArgumentError, /sections/)
      expect(records).to be_empty
    end

    it "writes no header at construction; #start writes the OPEN header pinning the toolset" do
      chronicle
      expect(records).to be_empty

      chronicle.start(context:, toolset:, sections: SessionSections.complete)

      expect(of_type("session").first).to include("model" => "claude-opus-4-8")
      expect(of_type("session").first).not_to have_key("head")
    end

    it "pins the run profile it is handed into that header" do
      profile = Lain::CLI::RunProfile.from_options(provider: "ollama", num_batch: 2048)

      chronicle.start(context:, toolset:, sections: sections(profile: profile.to_header))

      expect(of_type("session").first).to include("provider" => "ollama", "num_batch" => 2048)
    end

    it "pins the bench arms it is handed into that header" do
      arms = Lain::CLI::Arms.new(confine: :workspace, judge_facts: :off, tripwire: :observe, judge_denials: :off,
                                 boundary: :ladder,
                                 judge_history: :off)
      chronicle.start(context:, toolset:, sections: sections(arms: arms.to_header))

      expect(of_type("session").first).to include("arms" => { "confine" => "workspace", "tripwire" => "observe",
                                                              "boundary" => "ladder" })
    end

    it "pins whose trust admitted the configured middleware into that header" do
      chronicle.start(context:, toolset:, sections: sections(middleware: { "project" => "d1" }))

      expect(of_type("session").first).to include("middleware" => { "project" => "d1" })
    end

    it "pins the run's provenance into that header" do
      provenance = Lain::SessionRecord::Provenance.new(harness: "unrecorded", tool_surface: toolset.digest,
                                                       effort: "unrecorded", policy: "p", cwd: "/w", root: "/w",
                                                       home: "/h")
      chronicle.start(context:, toolset:, sections: sections(provenance: provenance.to_header))

      expect(of_type("session").first).to include(provenance.to_header)
    end

    it "writes no middleware key when none is handed" do
      chronicle.start(context:, toolset:, sections: SessionSections.complete)

      expect(of_type("session").first).not_to have_key("middleware")
    end

    it "writes no arms key when none is handed" do
      chronicle.start(context:, toolset:, sections: sections(arms: {}))

      expect(of_type("session").first).not_to have_key("arms")
    end

    it "refuses a 2nd #start, and writes no 2nd header" do
      chronicle.start(context:, toolset:, sections: SessionSections.complete)

      expect { chronicle.start(context:, toolset:, sections: SessionSections.complete) }
        .to raise_error(described_class::AlreadyStarted)
      expect(of_type("session").size).to eq(1)
    end

    # Loud, not lossy: an event arriving before the scribe exists must raise,
    # never silently vanish -- pre-start is wiring time, when no event can flow.
    it "raises NotStarted from the observer (and catch_up) before #start" do
      event = Lain::EventLog::ChainWriter.new.put(timeline, kind: :message, from: "a", to: "b",
                                                            causal_parents: [], body: {})

      expect { chronicle.observer.call(event) }.to raise_error(described_class::NotStarted)
      expect { chronicle.catch_up(timeline) }.to raise_error(described_class::NotStarted)
    end
  end

  # A resumed chat opens a NEW chained journal -- the header names the
  # prior file (the resumed_from shape), and the scribe treats the resumed
  # chain's turns as already written, so catch_up records only what is new
  # and anchors its extends-check on the resumed head.
  describe "a resumed #start" do
    it "writes resumed_from into the open header and catch_up skips the already-written turns" do
      resumed_from = { "file" => "a.ndjson", "head" => timeline.head_digest }
      resumed = instance_double(Lain::CLI::Resume::Result, resumed_from:, written: timeline.to_a.map(&:digest))
      chronicle.start(context:, toolset:, resumed:, sections: SessionSections.complete)

      expect(of_type("session").first).to include("resumed_from" => resumed_from)
      expect(of_type("session").first).not_to have_key("head")

      extended = timeline.commit(role: :assistant, content: text("hello again"))
      chronicle.catch_up(extended)

      expect(of_type("turn").map { |record| record.fetch("digest") }).to eq([extended.head_digest])
    end

    it "keeps a fresh session's header byte-shape: no resumed_from key when not resuming" do
      chronicle.start(context:, toolset:, sections: SessionSections.complete)

      expect(of_type("session").first).not_to have_key("resumed_from")
    end
  end

  describe "#observer" do
    it "routes tool events to the scribe: a ChainWriter put lands as a message record" do
      chronicle.start(context:, toolset:, sections: SessionSections.complete)
      writer = Lain::EventLog::ChainWriter.new(observer: chronicle.observer)

      event = writer.put(timeline, kind: :message, from: "a", to: "human",
                                   causal_parents: [], body: { "question" => "q?" })

      expect(of_type("message").first).to include("digest" => event.digest)
    end

    # With --nvim's tee wrapped, Q/A message records ride it to the live
    # views (lain://inbox, StatusFeed) -- routed, never duplicated: the tee's
    # journal leg is this session's own journal, so the file still gets each
    # record exactly once.
    it "routes message records through the tee once #wrap_tee has run: file once, live sink too" do
      channel = []
      chronicle.wrap_tee(channel)
      chronicle.start(context:, toolset:, sections: SessionSections.complete)
      writer = Lain::EventLog::ChainWriter.new(observer: chronicle.observer)

      event = writer.put(timeline, kind: :message, from: "a", to: "human",
                                   causal_parents: [], body: { "question" => "q?" })

      expect(of_type("message").size).to eq(1)
      expect(of_type("message").first).to include("digest" => event.digest)
      expect(channel.map(&:class)).to eq([Lain::Telemetry::Message])
    end
  end

  describe "#turn_middleware" do
    it "wires JournalTurns so each iteration's committed turns are journaled through the live-head thunk" do
      chronicle.start(context:, toolset:, sections: SessionSections.complete)
      live = timeline
      stack = chronicle.turn_middleware(-> { live })

      stack.call({ iteration: 0, timeline: }) do |env|
        live = live.commit(role: :assistant, content: text("yo"))
        env.merge(settled: true)
      end

      expect(of_type("turn").map { |record| record.fetch("digest") }).to eq(live.to_a.map(&:digest))
    end

    # The next request's sync, a side effect's, or the repl's once the line is done covers an iteration.
    it "writes an iteration's turns without fsyncing them" do
      io = fsyncs.new
      synced = described_class.new(journal: Lain::Journal.new(io:, fsync: :on_sync))
      synced.start(context:, toolset:, sections: SessionSections.complete)
      live = timeline

      synced.turn_middleware(-> { live }).call({ iteration: 0, timeline: }) do |env|
        live = live.commit(role: :assistant, content: text("yo"))
        env.merge(settled: true)
      end

      expect(io.string).to include('"type":"turn"')
      expect(io.synced_at).to eq([])
    end
  end

  describe "#sync" do
    it "fsyncs what the session journal wrote since its last sync, once" do
      io = fsyncs.new
      synced = described_class.new(journal: Lain::Journal.new(io:, fsync: :on_sync))
      synced.durable_journal << { "type" => "note" }

      expect(synced.sync.sync).to be(synced)
      expect(io.synced_at).to eq([1])
    end

    it "is answered by the Null duck with nothing to sync" do
      null = described_class::Null.new

      expect(null.sync).to be(null)
    end
  end

  # A turn the main agent committed is on the record once the next fsync
  # returns, and only then may the response frame that made it be dropped.
  describe "#turn_landed" do
    around { |example| Dir.mktmpdir("lain-landed") { |dir| @dir = dir and example.run } }

    let(:paths) { Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => @dir })) }
    let(:opened) { described_class.for(enabled: true, paths:, root: Dir.pwd).tap { |made| @made = made } }
    let(:wal) { Lain::Paths.wal_for(opened.journal_path) }

    def spool_a_frame(chronicle)
      frame = chronicle.spool.open_frame(request_digest: "blake3:abc", wire: "anthropic-sse")
      frame.append("bytes")
      frame.close(complete: true)
    end

    def landed_then_synced(chronicle)
      chronicle.start(context:, toolset:, sections: SessionSections.complete)
      spool_a_frame(chronicle)
      chronicle.turn_landed
    end

    after { @made&.close }

    it "empties the response log at the next sync, and not at the mark" do
      landed_then_synced(opened)
      expect(File.size(wal)).to be > 0

      opened.sync

      expect(File.size(wal)).to eq(0)
    end

    it "empties the response log once, so a later sync leaves the next frame alone" do
      landed_then_synced(opened)
      opened.sync
      spool_a_frame(opened)

      opened.sync

      expect(Lain::Provider::ResponseWal.new(wal).frames.count).to eq(1)
    end

    it "empties the response log at the sync before the next request is sent" do
      landed_then_synced(opened)

      opened.instrumentation.model_middleware.to_a.last.call({}) { :sent }

      expect(File.size(wal)).to eq(0)
    end

    it "leaves a turn that landed while the sync was in flight for the next sync" do
      marking = Class.new(StringIO) do
        attr_accessor :during

        def fsync
          during&.call
          0
        end
      end.new
      racing = described_class.new(journal: Lain::Journal.new(io: marking, fsync: :on_sync),
                                   journal_path: File.join(@dir, "r.ndjson"))
      racing.start(context:, toolset:, sections: SessionSections.complete)
      spool_a_frame(racing)
      marking.during = -> { racing.turn_landed }

      racing.sync
      expect(File.size(Lain::Paths.wal_for(racing.journal_path))).to be > 0

      marking.during = nil
      racing.durable_journal << { "type" => "note" }
      racing.sync
      expect(File.size(Lain::Paths.wal_for(racing.journal_path))).to eq(0)
      racing.close
    end

    # A parked actor with a recorded turn must not pin the log for as long as it lives.
    it "empties the response log past an idle live fiber whose turn was recorded and synced" do
      opened.start(context:, toolset:, sections: SessionSections.complete)
      actor = Fiber.new do
        spool_a_frame(opened)
        opened.observer.call(timeline.head)
        Fiber.yield
      end
      actor.resume
      opened.sync

      3.times do
        spool_a_frame(opened)
        opened.turn_landed
        opened.sync
        expect(File.size(wal)).to eq(0)
      end
      expect(actor).to be_alive
    end

    it "keeps the response log past a live fiber whose turn was recorded only after the sync began" do
      opened.start(context:, toolset:, sections: SessionSections.complete)
      actor = Fiber.new do
        spool_a_frame(opened)
        Fiber.yield
        opened.observer.call(timeline.head)
        Fiber.yield
      end
      actor.resume
      opened.turn_landed
      opened.sync
      expect(File.size(wal)).to be > 0

      actor.resume
      opened.turn_landed
      opened.sync
      expect(File.size(wal)).to eq(0)
    end

    it "keeps the response log past a child turn recorded while the sync's fsync was in flight" do
      marking = Class.new(StringIO) do
        attr_accessor :during

        def fsync
          during&.call
          0
        end
      end.new
      racing = described_class.new(journal: Lain::Journal.new(io: marking, fsync: :on_sync),
                                   journal_path: File.join(@dir, "r.ndjson"))
      racing.start(context:, toolset:, sections: SessionSections.complete)
      child = Fiber.new do
        spool_a_frame(racing)
        Fiber.yield
      end
      child.resume
      # Not through the observer: its write would wait on the journal's monitor, which the fsync holds.
      marking.during = -> { racing.spool.recorded(child) }
      racing.turn_landed

      racing.sync

      expect(File.size(Lain::Paths.wal_for(racing.journal_path))).to be > 0
      racing.close
    end

    it "keeps the response log past a fiber whose turn the scribe refused to write" do
      child = Fiber.new do
        spool_a_frame(opened)
        begin
          opened.observer.call(timeline.head)
        rescue described_class::NotStarted
          nil
        end
        Fiber.yield
      end
      child.resume
      opened.turn_landed

      opened.sync

      expect(File.size(wal)).to be > 0
    end

    it "keeps the response log while another live fiber holds a frame whose turn is not recorded" do
      opened.start(context:, toolset:, sections: SessionSections.complete)
      parked = Fiber.new do
        spool_a_frame(opened)
        Fiber.yield
      end
      parked.resume
      opened.turn_landed

      opened.sync

      expect(File.size(wal)).to be > 0
    end

    it "keeps the response log at a sync when no turn landed since" do
      opened.start(context:, toolset:, sections: SessionSections.complete)
      spool_a_frame(opened)

      opened.sync

      expect(File.size(wal)).to be > 0
    end

    it "keeps the response log when the sync that follows cannot make the record durable" do
      io = Class.new(StringIO) { def fsync = raise(Errno::EIO) }.new
      failed = described_class.new(journal: Lain::Journal.new(io:, fsync: :on_sync, owns_io: true),
                                   journal_path: File.join(@dir, "s.ndjson"))
      landed_then_synced(failed)

      expect { failed.sync }.to raise_error(Lain::Journal::Unsynced)
      expect { failed.sync }.to raise_error(Lain::Journal::Unsynced)

      expect(File.size(Lain::Paths.wal_for(failed.journal_path))).to be > 0
      failed.close
    end

    it "opens no response log merely to empty it" do
      opened.start(context:, toolset:, sections: SessionSections.complete)
      opened.turn_landed
      opened.sync

      expect(File).not_to exist(wal)
    end

    it "is answered by the Null duck with nothing to empty" do
      null = described_class::Null.new

      expect(null.turn_landed).to be(null)
      expect(null.spool.landed).to be_nil
    end
  end

  describe "#close" do
    it "closes the spool and the journal, raising nothing more, once the record could not be made durable" do
      in_tmpdir do |dir|
        io = Class.new(StringIO) { def fsync = raise(Errno::EIO) }.new
        failed = described_class.new(journal: Lain::Journal.new(io:, fsync: :on_sync, owns_io: true),
                                     journal_path: File.join(dir, "s.ndjson"))
        failed.start(context:, toolset:, sections: SessionSections.complete)
        spool = failed.spool
        allow(spool).to receive(:close).and_call_original
        expect { failed.sync }.to raise_error(Lain::Journal::Unsynced)

        expect(failed.close).to be(failed)
        expect(spool).to have_received(:close)
        expect(io).to be_closed
      end
    end

    it "leaves nothing unsynced" do
      io = fsyncs.new
      synced = described_class.new(journal: Lain::Journal.new(io:, fsync: :on_sync))
      synced.durable_journal << { "type" => "note" }

      synced.close

      expect(io.synced_at).to eq([1])
    end
  end

  # One {Lain::Agent::Instrumentation} value, not a keyword Hash three
  # callers poked at with `.fetch`/`.slice`/`.merge`.
  describe "#instrumentation" do
    it "lands telemetry in the session journal, JournalRequests included" do
      instrumentation = chronicle.instrumentation

      expect(instrumentation).to be_a(Lain::Agent::Instrumentation)
      expect(instrumentation.journal).to be(journal)
      expect(instrumentation.model_middleware.to_a.first).to be_a(Lain::Middleware::JournalRequests)
    end

    it "prefers the tee once #wrap_tee has run, so --nvim fans telemetry to live views too" do
      chronicle.wrap_tee([])
      expect(chronicle.instrumentation.journal).to be_a(Lain::CLI::JournalTee)
    end

    # The four members this object has nothing to say about stay at their Nulls,
    # so a caller folding compaction in (CompactionMount) starts from a value
    # that changes nothing rather than from an absent key it has to `fetch`.
    it "leaves the members it does not own at their Nulls" do
      instrumentation = chronicle.instrumentation

      expect(instrumentation.pipeline_source).to be(Lain::Agent::PipelineSource::Null)
      expect(instrumentation.transition_listener).to be(Lain::Agent::TransitionListener::Null)
      expect(instrumentation.turn_middleware.to_a).to be_empty
    end
  end

  # The Switchboard's flips and the GoalDriver's standing goals need a Journal
  # duck (`#record`), which Channel::Null is NOT -- so "there is no record" and
  # "the record discards" are different answers, and this reader is the one that
  # tells them apart. Both call sites resolved it as a duplicated
  # `telemetry_kwargs.fetch(:journal) { Journal.new(io: /dev/null) }`.
  describe "#record_journal" do
    it "is the same destination the instrumentation carries" do
      expect(chronicle.record_journal).to be(chronicle.instrumentation.journal)
    end

    it "answers something that records, so a flip cannot crash on it" do
      chronicle.record_journal.record({ "type" => "probe" })

      expect(of_type("probe").size).to eq(1)
    end
  end

  # The reader for records nothing live folds: a shell arm, a lease, a reap. The
  # tee would hand them to the status feed and the fleet windows, which count
  # what reaches them, so this reader must bypass the tee under every setting.
  describe "#durable_journal" do
    it "is the session journal itself, before and after --nvim wraps a tee" do
      before = chronicle.durable_journal
      chronicle.wrap_tee([])

      expect([before, chronicle.durable_journal]).to all(be(journal))
    end

    it "lands a record in the file and in no live view" do
      live = []
      chronicle.wrap_tee(live)

      chronicle.durable_journal << { "type" => "probe" }

      expect(of_type("probe").size).to eq(1)
      expect(live).to be_empty
    end
  end

  describe "#observe" do
    it "tells an observer each record the session journal writes, durable or teed" do
      seen = []
      chronicle.observe(seen)
      tee = chronicle.wrap_tee([])

      chronicle.durable_journal << { "type" => "durable" }
      chronicle.record_journal << { "type" => "teed" }

      expect(seen.map { |record| record["type"] }).to eq(%w[durable teed])
      expect(tee).to be(journal)
    end
  end

  # The live views follow what the session file says, so the records that move
  # the head reach them too: once in the file, and told to the views after it.
  describe "the head moves, once #wrap_tee has run" do
    let(:line) { timeline.commit(role: :assistant, content: text("yo")).commit(role: :user, content: text("next")) }

    def started(views)
      chronicle.wrap_tee(views)
      chronicle.start(context:, toolset:, sections: SessionSections.complete)
      chronicle.catch_up(line)
    end

    it "delivers a rewind, a fold's retreat and a stopped run to the views, each written to the file once" do
      views = []
      started(views)
      folded = line.rewind(1).commit(role: :user, content: text("next, and more"))

      chronicle.rewound(to: line.rewind(1).head_digest)
      chronicle.catch_up(line)
      chronicle.replaced(to: line.rewind(1).head_digest, with: folded)
      chronicle.interrupted(head: folded.head_digest, reason: :stopped)

      expect(of_type("rewound").size).to eq(2)
      expect(of_type("run_interrupted").size).to eq(1)
      expect(views.map { |record| record.is_a?(Hash) ? record["type"] : record.journal_type })
        .to eq(%w[rewound rewound run_interrupted])
    end

    it "writes a quota stop with the provider's words and tells the views the same record" do
      views = []
      started(views)

      chronicle.interrupted(head: line.head_digest, reason: :quota, detail: "usage limit",
                            reset_at: "2026-11-01T10:00:00Z")

      expect(of_type("run_interrupted").last).to include("reason" => "quota", "detail" => "usage limit",
                                                         "reset_at" => "2026-11-01T10:00:00Z")
      expect(views.last.detail).to eq("usage limit")
    end

    it "writes a settled ask to the file once and tells the views" do
      views = []
      started(views)
      settled = Lain::Telemetry::AskSettled.new(head: line.head_digest, stop_reason: :end_turn, turns: 1, seconds: 0.5)

      expect(chronicle.settled(settled)).to be(chronicle)

      expect(of_type("ask_settled").size).to eq(1)
      expect(views).to eq([settled])
    end

    # The move the record announces is already on disk and still has to happen
    # in the caller: a `/rewind` that raised here would leave the Agent at a
    # head the record has retreated from, and every later catch_up refusing.
    it "does not fail a rewind over a live view that raises, and writes it once" do
      views = Class.new { define_method(:<<) { |_record| raise IOError, "tmux went away" } }.new
      started(views)

      expect { chronicle.rewound(to: line.rewind(1).head_digest) }.not_to raise_error
      expect(of_type("rewound").size).to eq(1)
      expect { chronicle.catch_up(line.rewind(1)) }.not_to raise_error
    end

    it "records the view's fault in the session file rather than dropping it in silence" do
      views = Class.new { define_method(:<<) { |_record| raise IOError, "tmux went away" } }.new
      started(views)

      chronicle.interrupted(head: line.head_digest, reason: :stopped)

      expect(of_type("run_interrupted").size).to eq(1)
      expect(of_type("journal_error"))
        .to contain_exactly(include("error" => "IOError: tmux went away",
                                    "entry_class" => Lain::Telemetry::RunInterrupted.name))
    end

    it "names a Hash record's fault by its record type, not by Hash" do
      views = Class.new { define_method(:<<) { |_record| raise IOError, "tmux went away" } }.new
      started(views)

      chronicle.rewound(to: line.rewind(1).head_digest)

      expect(of_type("journal_error")).to contain_exactly(include("entry_class" => "rewound"))
    end

    it "still fails loudly when the file itself refuses the rewind" do
      started([])

      expect { chronicle.rewound(to: "blake3:never") }.to raise_error(Lain::SessionRecord::Scribe::Diverged)
    end
  end

  describe "#wrap_tee" do
    it "returns the SAME journal the scribe writes turns into -- not a second one" do
      expect(chronicle.wrap_tee([])).to be(journal)
    end

    it "fans telemetry onto both the underlying journal and the given channel" do
      channel = []
      chronicle.wrap_tee(channel)

      chronicle.instrumentation.journal << Lain::Telemetry::TurnUsage.new(
        digest: "blake3:t1", model: nil, stop_reason: :end_turn, usage: {}
      )

      expect(of_type("turn_usage").first).to include("digest" => "blake3:t1")
      expect(channel.size).to eq(1)
    end
  end

  # The write-side wiring for Session run-state. The chronicle owns the attach,
  # so the exe stays a one-line wire and a resumed Session -- folded out of the
  # record by SessionRecord::Replay with no journal, or the replay would
  # re-journal everything it read -- gets the run's journal afterwards.
  describe "#wrap_session" do
    it "attaches the run's journal, which then carries a session_read on the first read only" do
      wrapped = chronicle.wrap_session(Lain::Session.new)

      wrapped.record_read("/tmp/app.rb")
      wrapped.record_read("/tmp/app.rb")

      reads = of_type("session_read")
      expect(reads.size).to eq(1)
      expect(reads.first).to include("path" => "/tmp/app.rb")
      expect(wrapped.read?("/tmp/app.rb")).to be(true)
    end

    it "journals todo snapshots into the session record" do
      wrapped = chronicle.wrap_session(Lain::Session.new)

      wrapped.write_todos([Struct.new(:content, :status).new("a", "pending")])

      expect(of_type("todo_snapshot").first)
        .to include("todos" => [{ "content" => "a", "status" => "pending" }])
    end

    # Cuts are the one session record a live view folds: a handoff moves the
    # HUD's compaction count, and the tee is the only path that reaches it.
    it "sends a compaction cut through the tee, so the file holds it once and the views see it" do
      seen = []
      chronicle.wrap_tee(seen)
      wrapped = chronicle.wrap_session(Lain::Session.new)

      wrapped.record_compaction_cut(
        Lain::Telemetry::CompactionCut.new(digest: "blake3:a", head: "blake3:h", strategy: "spans", kind: "advance",
                                           parent: nil, supersedes: [], plan_step_completions: 0,
                                           collapses: [{ "span" => %w[blake3:a blake3:b], "content" => [] }])
      )

      expect([of_type("compaction_cut").size, seen.size]).to eq([1, 1])
    end

    # The SAME object comes back, which is what lets a resumed Session keep the
    # read-set, pin-set and todo list the replay already folded into it.
    it "hands back the session it was given, state intact" do
      resumed = Lain::Session.new
      resumed.record_read("/tmp/before.rb")

      wrapped = chronicle.wrap_session(resumed)

      expect(wrapped).to be(resumed)
      expect(wrapped.read?("/tmp/before.rb")).to be(true)
      expect(of_type("session_read")).to be_empty
    end
  end

  # Without this, real chat journals carry NO memory_root records and a
  # replay would silently rebuild empty memory: JournalMemoryRoot was wired
  # only on the bench paths (run_recorder, live_replay) until now.
  describe "#wrap_memory" do
    let(:recorder) { Lain::Memory::Recorder.new }

    it "returns the recorder itself, so Session and the memory tools keep their duck" do
      expect(chronicle.wrap_memory(recorder)).to be(recorder)
    end

    it "pairs each turn_usage through the instrumentation's journal with the recorder's live root" do
      chronicle.wrap_memory(recorder)
      recorder.write(Lain::Memory::Item.new(id: "aspirin", description: "dosing", body: "40mg/kg"))

      chronicle.instrumentation.journal << Lain::Telemetry::TurnUsage.new(
        digest: "blake3:t1", model: nil, stop_reason: :end_turn, usage: {}
      )

      expect(of_type("memory_root").first).to include("turn_digest" => "blake3:t1", "root" => recorder.root)
    end

    it "leaves the instrumentation's journal undecorated with no recorder (run_recorder's raw-journal rule)" do
      expect(chronicle.instrumentation.journal).to be(journal)
    end
  end

  describe "lifecycle delegation" do
    before { chronicle.start(context:, toolset:, sections: SessionSections.complete) }

    # The fluent return the three scribe forwards keep, and the reason they are
    # not written as `delegate ... to: :scribe`: that would answer the SCRIBE.
    # {Lain::CLI::Command::Env#checkpoint} is documented as answering
    # the Chronicle so a caller can chain off it, and its own spec cannot defend
    # that -- `env_spec` builds the chronicle as an `instance_double` with
    # `catch_up` stubbed, so it stays green either way. This is where the promise
    # lives, on the real object, for both the recording Chronicle and the Null.
    it "answers itself from catch_up, rewound and interrupted, so a caller can chain off them" do
      expect(chronicle.catch_up(timeline)).to be(chronicle)
      expect(chronicle.rewound(to: nil)).to be(chronicle)
      expect(chronicle.interrupted(head: timeline.head_digest, reason: :torn)).to be(chronicle)
      # Non-vacuous: the forwards really reached the scribe, so the identity
      # above is a fluent return and not three no-ops agreeing.
      expect(records.map { |record| record["type"] })
        .to eq(%w[session turn rewound run_interrupted])
    end

    it "journals the status a rejected request earned beside its reason" do
      chronicle.interrupted(head: timeline.head_digest, reason: :rejected, status: 404)

      expect(of_type("run_interrupted").first).to include("reason" => "rejected", "status" => 404)
    end

    it "catch_up journals the render chain; interrupted and close record the stop and the anchor" do
      chronicle.catch_up(timeline)
      chronicle.interrupted(head: timeline.head_digest, reason: :grace_expired)
      chronicle.close(reason: :exit)

      expect(of_type("turn").size).to eq(1)
      expect(of_type("run_interrupted").first)
        .to include("head" => timeline.head_digest, "reason" => "grace_expired")
      expect(of_type("session_closed").first).to include("head" => timeline.head_digest, "reason" => "exit")
      expect(journal).to be_closed
    end
  end

  # The proof of "one journal, and nothing downstream breaks": a REAL
  # Chronicle (through .for, exactly as the exe builds it), --nvim wired
  # through #wrap_tee, produces one session file carrying real turns, real
  # telemetry (request_sent/turn_usage/memory_root), AND an actual
  # nvim-shaped request_resent appended through the shared journal. The file
  # then round-trips through the SAME machinery a live resume/salvage would
  # use: Loader#recording must not raise, RequestReplay's baseline must
  # exclude the resend, and a salvage-style request_sent join must land on
  # the real dispatched request's digest, never the resend's.
  describe "end-to-end: a chronicle-produced file with an nvim resend round-trips clean" do
    it "loads through Loader, excludes the resend from RequestReplay, and salvage finds the real digest" do
      in_tmpdir do |dir|
        real_paths = Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => dir }))
        chronicle = described_class.for(enabled: true, paths: real_paths, root: Dir.pwd)
        recorder = Lain::Memory::Recorder.new
        chronicle.wrap_memory(recorder)
        nvim_journal = chronicle.wrap_tee([])

        run_context = Lain::Context.new(model: "claude-opus-4-8", max_tokens: 16)
        chronicle.start(context: run_context, toolset: Lain::Toolset.new, sections: SessionSections.complete)

        store = Lain::Dag::Factory.store
        write_input = { "id" => "aspirin", "description" => "dosing", "body" => "40mg/kg" }
        tool_use = { "type" => "tool_use", "id" => "tu_1", "name" => "memory_write", "input" => write_input }
        tool_result = { "type" => "tool_result", "tool_use_id" => "tu_1", "is_error" => false,
                        "content" => [{ "type" => "text", "text" => "ok" }] }

        after_ask = Lain::Dag::Factory.timeline(store:).commit(role: :user, content: text("remember aspirin"))
        after_tool_use = after_ask.commit(role: :assistant, content: [tool_use])
        conversation = after_tool_use.commit(role: :user, content: [tool_result])
        chronicle.catch_up(conversation)

        # TurnUsage journals BEFORE the tool executes (Agent::Accounting's real
        # order), so the paired memory_root's root is the PRE-write snapshot --
        # matching what MemoryReplay itself reconstructs from the turn content.
        chronicle.instrumentation.journal << Lain::Telemetry::TurnUsage.new(
          digest: after_tool_use.head_digest, model: "claude-opus-4-8", stop_reason: :tool_use, usage: {}
        )
        recorder.write(Lain::Memory::Item.new(id: "aspirin", description: "dosing", body: "40mg/kg"))

        # A THIRD ask, dispatched but never answered -- the crash this file
        # is a stand-in for.
        request = Lain::Request.new(model: "claude-opus-4-8", max_tokens: 16,
                                    messages: [{ role: "user", content: "and ibuprofen?" }])
        chronicle.instrumentation.journal << Lain::Telemetry::RequestSent.from(request)

        # The nvim-shaped hand-edit: a human resent the same in-flight request
        # from the editor, over the SAME journal the scribe writes into (the
        # split-second fix) -- never dispatched, must never read as a second
        # real request downstream.
        nvim_journal << Lain::Telemetry::RequestResent.new(
          digest: "blake3:hand-edited", payload: request.cache_payload, stream: request.stream,
          extra: request.extra
        )

        chronicle.close(reason: :exit)

        session_files = Dir.glob(File.join(dir, "lain", "sessions", "**", "*.ndjson"))
        expect(session_files.size).to eq(1)
        session_path = session_files.first

        recording = Lain::Bench::Session::Loader.new(File.foreach(session_path)).recording

        expect(recording.timeline.to_a.map(&:digest)).to eq(conversation.to_a.map(&:digest))
        expect(recording.baseline.map(&:digest)).to eq([request.digest])
        # The paired memory_root agreed with MemoryReplay's own pre-write
        # snapshot (nil -- the index was still empty when TurnUsage journaled),
        # which is exactly what proves the record didn't raise Corrupt above.
        expect(recording.memory.roots.fetch(after_tool_use.head_digest)).to be_nil
        expect(recorder.root).not_to be_nil

        outcome = Lain::SessionRecord::Salvage.new(entries: File.foreach(session_path), frames: [],
                                                   timeline: recording.timeline)
                                              .call
        expect(outcome).to be_a(Lain::SessionRecord::Salvage::Incomplete)
        expect(outcome.request_digest).to eq(request.digest)
      end
    end
  end

  describe "#close before #start" do
    # chat's ensure runs even when wiring raised before the header was written:
    # close must not mask the original error, and a session_closed with no
    # header would be an orphan record.
    it "closes the journal, writes no session_closed, and does not raise" do
      expect { chronicle.close }.not_to raise_error
      expect(records).to be_empty
      expect(journal).to be_closed
    end
  end

  describe Lain::CLI::Chronicle::Null do
    subject(:null) { described_class.new }

    it "satisfies the whole duck and records nothing" do
      expect(null.journal_path).to be_nil
      expect(null.observer).to be_a(Lain::EventLog::ChainWriter::Null)
      expect(null.start(context: nil, toolset: nil, sections: SessionSections.complete)).to be(null)
      expect(null.turn_middleware(-> {}).to_a).to be_empty
      expect(null.instrumentation.journal).to be(Lain::Channel::Null.instance)
      expect(null.instrumentation.model_middleware.to_a).to be_empty
      expect(null.catch_up(nil)).to be(null)
      expect(null.interrupted(head: "x", reason: :torn)).to be(null)
      expect(null.close(reason: :exit)).to be(null)
    end

    # --no-journal + --nvim: there is no session record, but the live views
    # still fold what a record would have said, or after `/rewind` the Agent
    # reads no occupancy while the HUD keeps a figure about a chain that is gone.
    describe "the head moves, once #wrap_tee has run" do
      let(:tee_journal_io) { StringIO.new }
      let(:line) { timeline.commit(role: :assistant, content: text("yo")) }

      before { allow(Lain::Journal).to receive(:open).with(paths: kind_of(Lain::Paths), root: nil).and_return(Lain::Journal.new(io: tee_journal_io)) }

      def tee_records = tee_journal_io.string.each_line.map { |record| JSON.parse(record) }

      it "clears a feed's reading on a rewind past it, through the views LiveViews joins" do
        in_tmpdir do |dir|
          feed = Lain::StatusFeed.new(path: File.join(dir, "state.json"),
                                      context_window: Lain::ContextWindow.new(windows: { "qwen3" => 8192 }), store:)
          Lain::CLI::LiveViews.new(options: { nvim: "/nonexistent.sock" }, chronicle: null, status_feed: feed,
                                   agent_states: Lain::AgentStates::Tracker.new(clock: Lain::RunClock.new))
          null.instrumentation.journal << Lain::Telemetry::TurnUsage.new(
            digest: line.head_digest, model: "qwen3:4b", stop_reason: :end_turn,
            usage: { "input_tokens" => 4096, "output_tokens" => 5 }
          )
          expect(feed.state["occupancy"]).to eq(0.5)

          null.rewound(to: timeline.head_digest)

          expect(feed.state["occupancy"]).to be_nil
        end
      end

      it "tells the views a rewind, a fold's retreat and a stopped run, and writes none of them anywhere" do
        views = []
        null.wrap_tee(views)
        folded = timeline.commit(role: :user, content: text("and more"))

        null.rewound(to: timeline.head_digest)
        null.replaced(to: timeline.head_digest, with: folded)
        null.interrupted(head: timeline.head_digest, reason: :stopped)

        expect(views).to eq([Lain::SessionRecord.rewound(from: nil, to: timeline.head_digest),
                             Lain::SessionRecord.retreat(from: nil, to: timeline.head_digest,
                                                         landing: folded.head_digest),
                             Lain::Telemetry::RunInterrupted.new(head: timeline.head_digest, reason: :stopped)])
        expect(tee_records).to be_empty
      end

      it "tells the views a settled ask, and writes it nowhere" do
        views = []
        null.wrap_tee(views)
        settled = Lain::Telemetry::AskSettled.new(head: "x", stop_reason: :end_turn, turns: 1, seconds: 0.5)

        expect(null.settled(settled)).to be(null)

        expect(views).to eq([settled])
        expect(tee_records).to be_empty
      end

      it "tells the views the status a rejected request earned" do
        views = []
        null.wrap_tee(views)

        null.interrupted(head: timeline.head_digest, reason: :rejected, status: 404)

        expect(views).to eq([Lain::Telemetry::RunInterrupted.new(head: timeline.head_digest, reason: :rejected,
                                                                 status: 404)])
      end
    end

    it "wraps session and memory as identity -- --no-journal decorates nothing" do
      session = Lain::Session.new
      recorder = Lain::Memory::Recorder.new

      expect(null.wrap_session(session)).to be(session)
      expect(null.wrap_memory(recorder)).to be(recorder)
    end

    # --no-journal + --nvim: no session record exists to share, so #wrap_tee
    # opens a REAL journal of its own -- the telemetry leg still exists
    # independent of the (absent) record.
    it "wrap_tee opens its OWN real journal and still carries the --nvim tee's telemetry leg" do
      fresh_journal = instance_double(Lain::Journal, :<< => nil)
      allow(Lain::Journal).to receive(:open).with(paths: kind_of(Lain::Paths), root: nil).and_return(fresh_journal)

      returned = null.wrap_tee([])
      instrumentation = null.instrumentation

      expect(returned).to be(fresh_journal)
      expect(instrumentation.journal).to be_a(Lain::CLI::JournalTee)
      expect(instrumentation.model_middleware.to_a.first).to be_a(Lain::Middleware::JournalRequests)
    end

    # Every journal-role collaborator of a run asks for this, and the null device
    # is a File: one per call would be one leaked descriptor per collaborator.
    it "answers one memoised journal that records into nothing, and never the --nvim tee" do
      allow(Lain::Journal).to receive(:open).with(paths: kind_of(Lain::Paths),
                                                  root: nil).and_return(instance_double(
                                                                          Lain::Journal, :<< => nil
                                                                        ))
      first = null.durable_journal
      null.wrap_tee([])

      expect(null.durable_journal).to be(first)
      expect(first).to be_a(Lain::Journal)
      expect { first << { "type" => "probe" } }.not_to raise_error
    end

    # --no-journal + --nvim: the durable records and the teed ones go to two
    # different journals, and an observer must see both.
    it "tells an observer what the durable journal and the --nvim tee's own journal write" do
      allow(Lain::Journal).to receive(:open).with(paths: kind_of(Lain::Paths),
                                                  root: nil).and_return(Lain::Journal.new(io: StringIO.new))
      before_tee = []
      after_tee = []
      null.observe(before_tee)
      null.wrap_tee([])
      null.observe(after_tee)

      null.durable_journal << { "type" => "durable" }
      null.record_journal << { "type" => "teed" }

      expect([before_tee, after_tee].map { |seen| seen.map { |record| record["type"] } })
        .to eq([%w[durable teed], %w[durable teed]])
    end

    it "shares that journal with the record reader while no tee is wrapped" do
      expect(null.record_journal).to be(null.durable_journal)
    end

    # --no-journal's half of the same obligation: no chronicle, no spool, no
    # `.wal` file -- ever. Provider::Spool::Null never touches a filesystem by
    # construction.
    it "answers Spool::Null so --no-journal creates no file" do
      expect(null.spool).to be_a(Lain::Provider::Spool::Null)
    end
  end
end
