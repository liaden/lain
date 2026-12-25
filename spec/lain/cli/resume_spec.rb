# frozen_string_literal: true

require "fileutils"
require "json"
require "socket"
require "stringio"
require "thor"
require "tmpdir"

# A chat that SIGKILLs itself as its first turn record is about to land: the
# request_sent for the prompt is on disk and neither turn is.
module ResumeKilledMidStream
  CHILD = <<~RUBY
    require "lain"

    paths = Lain::Paths.new(env: { "XDG_STATE_HOME" => ARGV.fetch(0), "HOME" => ARGV.fetch(0) })
    path = Lain::Journal.default_path(paths:)
    journal = Class.new(Lain::Journal) do
      define_method(:record) do |entry|
        type = (entry.respond_to?(:to_journal) ? entry.to_journal : entry).transform_keys(&:to_s)["type"].to_s
        Process.kill(:KILL, Process.pid) if type == "turn"
        super(entry)
      end
      alias_method :<<, :record
    end.new(io: File.open(path, "ab"), owns_io: true, fsync: true, path:)
    chronicle = Lain::CLI::Chronicle.new(journal:, journal_path: path)
    context = Lain::Context.new(model: "claude-opus-4-8", max_tokens: 1024, system: "be terse")
    toolset = Lain::Toolset.new
    sections = Lain::SessionRecord::Sections.new(
      profile: { "provider" => "anthropic" },
      provenance: Lain::SessionRecord::Provenance.current(toolset:, root: Dir.pwd, cwd: Dir.pwd, home: Dir.pwd,
                                                          effort: nil, policy: "child", harness: "child").to_header
    )
    chronicle.start(context:, toolset:, sections:)
    reply = Lain::Response.new(content: [{ "type" => "text", "text" => "iota" }], stop_reason: :end_turn)
    agent = nil
    agent = Lain::Agent.new(provider: Lain::Provider::Mock.new(responses: [reply]), context:, toolset:,
                            workspace: Lain::Workspace.new(reminders: ["no todos"]),
                            instrumentation: chronicle.instrumentation
                                                      .with(turn_middleware: chronicle.turn_middleware(-> { agent.timeline })))
    agent.ask("say iota")
  RUBY
end

# Resolving `lain chat --resume [SESSION]` into the pieces the exe wires --
# the verified Timeline (injected), the replayed Session run-state and memory
# recorder, the chained-header fields the new journal opens with
# (`resumed_from`), and the notices the frontend renders. The exe stays
# thin; this object owns every choice.
RSpec.describe Lain::CLI::Resume do
  subject(:resume) { described_class.new(paths:) }

  let(:untyped) { SessionSections.untyped }
  let(:paths) { Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => @state_home })) }
  let(:recorded_context) { Lain::Context.new(model: "recorded-model", max_tokens: 512, system: "be terse") }
  let(:toolset) { Lain::Toolset.new([EchoTool.new]) }

  around do |example|
    Dir.mktmpdir { |dir| @state_home = dir and example.run }
  end

  def text(body) = [{ "type" => "text", "text" => body }]

  # Roles alternate user/assistant from the root, the ordinary chat shape.
  def chain(*bodies)
    bodies.each_with_index.inject(Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)) do |timeline, (body, i)|
      timeline.commit(role: i.even? ? :user : :assistant, content: text(body))
    end
  end

  # `provider:` merges in only when given -- absence is no key, never a nil
  # value, the same discipline `resumed_from` already follows here: a header
  # written before `provider` existed genuinely has no "provider" key at all,
  # not a nil-valued one, and the fixture must be able to say that.
  def open_header(resumed_from: nil, provider: nil, compaction: {})
    header = Lain::SessionRecord.header(context: recorded_context, toolset:,
                                        sections: SessionSections.complete(compaction:),
                                        writer: CoreGraph::NO_WRITER)
    header = header.merge("resumed_from" => resumed_from) unless resumed_from.nil?
    header = header.merge("provider" => provider) unless provider.nil?
    header
  end

  def recorded_profile(path) = Lain::CLI::RunProfile.from_header(resume.recorded_header(path))

  def turn_records(timeline) = timeline.to_a.map { |turn| Lain::SessionRecord.turn(turn) }

  # A journal is bytes, and bytes rot. A null INSIDE causal_parents is
  # malformed rather than dangling, and it used to slip through MessageReplay's
  # `compact`ing reachability check to be refused by the Store as a bare
  # Store::MissingObject -- from the sweep, where no translation reached it.
  # MessageReplay shape-checks the field now, so it refuses one layer down; the
  # two examples below pin what a USER gets, which is the same named refusal
  # from either door regardless of which layer catches it.
  def null_parent_message
    event = Lain::Ext::Event.new(kind: :message, body: { "text" => "which dose?" }, from: "agent", to: "human")
    Lain::Telemetry::Message.from_event(event).to_journal.merge("causal_parents" => [nil])
  end

  def closed_record(head) = Lain::Telemetry::SessionClosed.new(head:, reason: :exit).to_journal

  def write_session(name, records)
    path = File.join(paths.sessions_dir, name)
    File.write(path, "#{records.map { |record| JSON.generate(record) }.join("\n")}\n")
    path
  end

  # A spec-owned root, so the launch reads no skills from the developer's tree.
  def through_launch(options)
    root = File.join(@state_home, "project").tap { |dir| FileUtils.mkdir_p(dir) }
    project = throwaway_project(root)
    launch = Lain::CLI::ChatLaunch.new({ journal: false, provider: "ollama", max_tokens: 16, **options },
                                       resume_factory: -> { described_class.new(paths:) },
                                       project_factory: -> { project })
    launch.send(:resumed_run, launch.backend)
  end

  def write_closed(name, timeline, extra: [], provider: nil, compaction: {})
    write_session(name,
                  [open_header(provider:,
                               compaction:)] + turn_records(timeline) + extra + [closed_record(timeline.head_digest)])
  end

  describe "restoring the whole conversation (a closed session of three turns)" do
    let(:three) { chain("first", "ack", "second") }

    before { write_closed("20260101T000000-1.ndjson", three) }

    it "rebuilds the verified Timeline, closed, with the chained-header fields for the new journal" do
      result = resume.call(profile: untyped)

      expect(result.timeline.to_a.map(&:digest)).to eq(three.to_a.map(&:digest))
      expect(result.open?).to be(false)
      expect(result.resumed_from).to eq("file" => "20260101T000000-1.ndjson", "head" => three.head_digest)
      expect(result.written).to eq(three.to_a.map(&:digest))
    end

    # The session ends on a prompt nothing answered, so the chat's next ask
    # folds it: the new file retreats past it before the folded turn lands.
    it "carries all three prior turns into the next request, and the new file's header chains to the old" do
      result = resume.call(profile: untyped)
      journal_io = StringIO.new
      chronicle = Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io: journal_io))
      chronicle.start(context: recorded_context, toolset:, resumed: result, sections: SessionSections.complete)

      provider = Lain::Provider::Mock.new(responses: [text_response("answered")])
      agent = Lain::Agent.new(provider:, toolset:, context: recorded_context, timeline: result.timeline)
      tty = instance_double(Lain::Frontend::TTY, render_warning: nil)
      Lain::CLI::Repl::Ask.new(agent:, tty:, chronicle:).attempt("third")
      chronicle.catch_up(agent.timeline)

      expect(provider.last_request.messages.map { |message| message["content"].map { |block| block["text"] } })
        .to eq([%w[first], %w[ack], %w[second third]])

      new_records = journal_records(journal_io)
      header = new_records.find { |record| record["type"] == "session" }
      expect(header["resumed_from"]).to eq(result.resumed_from)

      # Only the NEW turns land in the new file; the Loader then reads the
      # chain back as ONE verified conversation with no duplicates.
      expect(new_records.count { |record| record["type"] == "turn" }).to eq(2)
      resolver = lambda { |basename|
        basename == result.file ? File.foreach(File.join(paths.sessions_dir, result.file)) : nil
      }
      loaded = Lain::Bench::Session::Loader.new(new_records, resolve: resolver).recording
      expect(loaded.timeline.to_a.map(&:digest)).to eq(agent.timeline.to_a.map(&:digest))
    end
  end

  # A child stopped at its ceiling, or dropped by its connection, is resumable,
  # and a restart must not lose it: the stop is on the record with the task its
  # spawn carried.
  describe "the stopped children a resumed chain holds" do
    let(:three) { chain("first", "ack", "second") }
    let(:spawn) do
      Lain::Ext::Event.new(kind: :spawn, body: { "task" => Lain::Canonical.digest("build the skeleton") },
                           from: "agent", to: "child",
                           causal_parents: [three.head_digest])
    end

    def stop_record(label, role: "dev", parent: Lain::EventLog::ChainWriter.correlation_of(three), kept: false)
      Lain::Telemetry::ChildStopped.new(spawn: spawn.digest, label:, role:, head: three.head_digest, parent:, kept:,
                                        reason: :iterations, ceiling: 20, task: "build the skeleton").to_journal
    end

    before do
      write_closed("20260101T000000-1.ndjson", three,
                   extra: [Lain::Telemetry::Message.from_event(spawn).to_journal, stop_record("skeleton")])
    end

    it "carries each stopped child, with its task, to the resumed run" do
      stops = resume.call(profile: untyped).stops

      expect(stops.map { |stop| [stop.label, stop.task] }).to eq([["skeleton", "build the skeleton"]])
    end
  end

  describe "the allowance a skill granted the run" do
    let(:three) { chain("first", "ack", "second") }

    def grant(iterations) = Lain::Telemetry::RunAllowance.new(iterations:).to_journal

    it "carries the newest grant to the resumed run" do
      write_closed("20260101T000000-1.ndjson", three, extra: [grant(25), grant(103)])

      expect(resume.call(profile: untyped).allowance.iterations).to eq(103)
    end

    it "carries none when the chain was never granted one" do
      write_closed("20260101T000000-1.ndjson", three)

      expect(resume.call(profile: untyped).allowance).to be_nil
    end
  end

  # `qa-lain bench record` writes through the same Scribe a chat does, so its
  # files are sessions a chat can continue.
  describe "a session written by bench record" do
    let(:recorded) do
      Lain::Bench::CLI::RunRecorder.new(
        provider: Lain::Provider::Mock.new(responses: [text_response("325-650 mg q4h")]),
        context: recorded_context, attribution: Lain::Telemetry::SlotFills.new(digests: {}, fills: {}),
        prompts: ["what is the aspirin dosing?"], profile: SessionSections.complete.profile
      ).record(File.join(paths.sessions_dir, "20260101T000000-1.ndjson"))
    end

    it "resumes closed, at the head its session_closed anchors" do
      closed = File.foreach(recorded).map { |line| JSON.parse(line) }.last

      result = resume.call(selector: "20260101T000000-1.ndjson", profile: untyped)

      expect(result.open?).to be(false)
      expect(result.timeline.head_digest).to eq(closed.fetch("head"))
      expect(result.timeline.to_a.map(&:role)).to eq(%w[user assistant])
    end
  end

  describe "the run profile" do
    it "is a required keyword on every door, with no unrecorded default" do
      expect { resume.call }.to raise_error(ArgumentError, /profile/)
      expect { resume.resume_at("x.ndjson") }.to raise_error(ArgumentError, /profile/)
      expect { resume.fork(selector: nil) }.to raise_error(ArgumentError, /profile/)
      expect { resume.fork_at(nil) }.to raise_error(ArgumentError, /profile/)
    end
  end

  describe "selection" do
    let(:first) { chain("one") }
    let(:second) { chain("two") }

    before do
      write_closed("20260101T000000-1.ndjson", first)
      write_closed("20260202T000000-1.ndjson", second)
    end

    it "bare --resume picks the newest session" do
      expect(resume.call(profile: untyped).file).to eq("20260202T000000-1.ndjson")
    end

    it "an exact filename picks that session" do
      expect(resume.call(selector: "20260101T000000-1.ndjson", profile: untyped).file).to eq("20260101T000000-1.ndjson")
    end

    it "a unique prefix picks its session" do
      expect(resume.call(selector: "20260101", profile: untyped).file).to eq("20260101T000000-1.ndjson")
    end

    it "refuses an ambiguous prefix, naming the candidates" do
      expect { resume.call(selector: "2026", profile: untyped) }.to raise_error(described_class::Refusal) do |error|
        expect(error.message).to include("20260101T000000-1.ndjson", "20260202T000000-1.ndjson")
      end
    end

    it "refuses a selector matching nothing, naming it and the directory" do
      expect { resume.call(selector: "nope", profile: untyped) }
        .to raise_error(described_class::Refusal) { |error|
              expect(error.message).to include("nope", paths.sessions_dir)
            }
    end

    # The selector's bare/prefix view must agree with `lain
    # sessions` -- an ephemeral scratch file is not silently the "newest"
    # session, and a fork/resume must not manufacture the accepted-edge
    # resumed_from against a name promotion will later break. The EXACT
    # filename stays selectable: salvaging a crashed --btw session.
    context "with an ephemeral (--btw) scratch session newest in the directory" do
      let(:scratch) { chain("scratchy") }

      before { write_session("20260303T000000-9.btw.ndjson", [open_header] + turn_records(scratch)) }

      it "bare --resume picks the newest DURABLE session, mirroring `lain sessions`" do
        expect(resume.call(profile: untyped).file).to eq("20260202T000000-1.ndjson")
      end

      it "a prefix matches only durable sessions, refusing namedly" do
        expect { resume.call(selector: "20260303", profile: untyped) }
          .to raise_error(described_class::Refusal, /20260303/)
      end

      it "the exact .btw filename still resumes -- a crashed scratch session stays salvageable" do
        result = resume.call(selector: "20260303T000000-9.btw.ndjson", profile: untyped)

        expect(result.file).to eq("20260303T000000-9.btw.ndjson")
        expect(result.timeline.head_digest).to eq(scratch.head_digest)
      end
    end

    # Journal.open creates the session file long before the
    # scribe writes its header, so a chat that died in that window leaves a
    # zero-byte .ndjson -- and it sorts NEWEST, so a bare --resume picked it
    # and the Loader raised Corrupt on a file that is not corrupt, merely
    # empty. The writer now cleans up after itself; these pin the reader's
    # defence for the file a hard kill still leaves.
    context "with a zero-byte session newest in the directory" do
      let(:empty_name) { "20260404T000000-1.ndjson" }

      before { File.write(File.join(paths.sessions_dir, empty_name), "") }

      it "bare --resume skips it for the newest session that has records" do
        expect(resume.call(profile: untyped).file).to eq("20260202T000000-1.ndjson")
      end

      it "naming it exactly refuses saying it is EMPTY, never that it is corrupt" do
        expect { resume.call(selector: empty_name, profile: untyped) }
          .to raise_error(described_class::Refusal) { |error|
                expect(error.message).to include(empty_name, "empty")
                expect(error.message).not_to match(/corrupt/i)
              }
      end

      it "a unique prefix naming it refuses the same way, not with 'no session matching'" do
        expect { resume.call(selector: "20260404", profile: untyped) }
          .to raise_error(described_class::Refusal, /empty/)
      end

      # "No sessions" while `ls` shows three files is a refusal the user stops
      # believing, and they cannot act on it: the fix (delete them, or name one
      # exactly) depends entirely on WHY each was passed over.
      it "refuses a bare --resume when every durable session is empty, counting what it skipped" do
        %w[20260101T000000-1.ndjson 20260202T000000-1.ndjson]
          .each { |name| File.write(File.join(paths.sessions_dir, name), "") }
        write_session("20260505T000000-9.btw.ndjson", [open_header])

        expect { resume.call(profile: untyped) }
          .to raise_error(described_class::Refusal) { |error|
                expect(error.message).to include(paths.sessions_dir, "3 empty", "1 ephemeral")
              }
      end

      # Resume::Selector is shared with ForkPoint, so --fork's "newest" moves
      # with --resume's. The two must not disagree about which file is real.
      it "--fork's newest agrees: the empty file is no fork parent either" do
        point = Lain::CLI::ForkPoint.new(dir: paths.sessions_dir)
                                    .call("@#{second.head_digest.delete_prefix("blake3:")[0, 8]}")

        expect(File.basename(point.path)).to eq("20260202T000000-1.ndjson")
      end
    end

    # The refusal has to come from the selection: a door reads the recorded
    # header to build its backend right after it, and an old header's
    # provider would refuse first, in words that send a reader after a key.
    context "with a session written before the header carried its format" do
      let(:old_name) { "20260303T000000-1.ndjson" }

      before do
        write_session(old_name, [open_header(provider: "anthropic").except("format")] + turn_records(chain("old")))
      end

      it "naming it exactly refuses at the selection, naming the current format and not the provider" do
        expect { resume.locate(old_name) }
          .to raise_error(described_class::Refusal) { |error|
                expect(error.message).to include(old_name, "recording another session format, not #{Lain::SessionRecord::FORMAT}")
                expect(error.message).not_to include("anthropic")
              }
      end

      it "bare --resume resumes the newest stamped session instead" do
        expect(resume.call(profile: untyped).file).to eq("20260202T000000-1.ndjson")
      end
    end

    it "refuses a bare --resume when only ephemerals exist, naming the directory" do
      Dir.children(paths.sessions_dir).each { |name| File.delete(File.join(paths.sessions_dir, name)) }
      write_session("20260303T000000-9.btw.ndjson", [open_header] + turn_records(chain("scratchy")))

      expect { resume.call(profile: untyped) }
        .to raise_error(described_class::Refusal) { |error| expect(error.message).to include(paths.sessions_dir) }
    end
  end

  it "refuses namedly when there is nothing to resume" do
    expect { resume.call(profile: untyped) }
      .to raise_error(described_class::Refusal) { |error| expect(error.message).to include(paths.sessions_dir) }
  end

  describe "idempotence: resuming a resumed session that exited immediately" do
    let(:three) { chain("first", "ack", "second") }

    before do
      write_closed("20260101T000000-1.ndjson", three)
      chained = open_header(resumed_from: { "file" => "20260101T000000-1.ndjson", "head" => three.head_digest })
      write_session("20260101T000100-1.ndjson", [chained, closed_record(three.head_digest)])
    end

    it "resumes the head of the CHAIN: same turns once, chained to the newest file, no fork" do
      result = resume.call(profile: untyped)

      expect(result.file).to eq("20260101T000100-1.ndjson")
      digests = result.timeline.to_a.map(&:digest)
      expect(digests).to eq(three.to_a.map(&:digest))
      expect(digests).to eq(digests.uniq)
      expect(result.resumed_from).to eq("file" => "20260101T000100-1.ndjson", "head" => three.head_digest)
    end
  end

  describe "an open (SIGKILL'd) session" do
    let(:two) { chain("hi", "hello") }

    before { write_session("20260101T000000-1.ndjson", [open_header] + turn_records(two)) }

    it "loads the verified turns, reports the open state, and chat continues" do
      result = resume.call(profile: untyped)

      expect(result.open?).to be(true)
      expect(result.timeline.head_digest).to eq(two.head_digest)
      expect(result.notices.join).to include("20260101T000000-1.ndjson", "not gracefully closed")
    end
  end

  # The writer's pid rides IN the filename ({Journal.open}'s naming), so an
  # open session whose writer is still running can be told apart from one a
  # crash actually left behind -- "not gracefully closed" reads as abandoned,
  # which is false while the process is still writing it.
  describe "an open session whose writer process is still alive" do
    let(:two) { chain("hi", "hello") }
    let(:name) { "20260101T000000-#{Process.pid}.ndjson" }

    before { write_session(name, [open_header.merge(Lain::Liveness::Writer.current.to_header)] + turn_records(two)) }

    it "says the session is still open in that process, not that it wasn't gracefully closed" do
      result = resume.call(profile: untyped)

      expect(result.notices.join).to include(name, "still open in process #{Process.pid}")
      expect(result.notices.join).not_to include("not gracefully closed")
    end
  end

  # A pid is reused once its process exits, so a running process at the
  # recorded pid proves nothing unless it has the start the header recorded.
  describe "an open session whose writer's pid now belongs to a later process" do
    let(:reused) { Lain::Liveness::Writer.current.with(start: "1") }

    before do
      write_session("20260101T000000-1.ndjson", [open_header.merge(reused.to_header)] + turn_records(chain("hi")))
    end

    it "says the session was not gracefully closed" do
      expect(resume.call(profile: untyped).notices.join).to include("not gracefully closed")
    end
  end

  # Signal 0 on another user's process is refused with EPERM, which is still a
  # process that exists; with the start the header recorded, it is the writer.
  describe "an open session whose writer runs as another user" do
    let(:name) { "20260101T000000-4242.ndjson" }
    let(:writer) { Lain::Liveness::Writer.new(pid: 4242, start: "777", host: Socket.gethostname) }
    let(:probe) do
      instance_double(Lain::Liveness::Probe).tap do |probe|
        allow(probe).to receive(:of).with(4242, started_at: "777").and_return(:live)
      end
    end

    before { write_session(name, [open_header.merge(writer.to_header)] + turn_records(chain("hi", "hello"))) }

    it "says the session is still open in that process" do
      result = described_class.new(paths:, probe:).call(profile: untyped)

      expect(result.notices.join).to include(name, "still open in process 4242")
    end
  end

  # An open session whose crash left an unanswered request_sent gets one
  # salvage attempt before anything else about it is decided.
  describe "salvage on resume" do
    let(:committed) { chain("hi", "hello") }

    def in_flight_request
      Lain::Request.new(model: "recorded-model", max_tokens: 512, messages: [{ role: "user", content: "third" }])
    end

    def request_sent_record(request)
      Lain::Telemetry::RequestSent.from(request).to_journal
    end

    def wal_path_for(name) = Lain::Paths.wal_for(File.join(paths.sessions_dir, name))

    def canned_response
      Lain::Response.new(id: "msg_salvaged", model: "recorded-model", stop_reason: :end_turn,
                         content: text("salvaged reply"), usage: Lain::Usage.new(input_tokens: 5, output_tokens: 2))
    end

    def write_crashed_session(name, request)
      dead = Lain::Liveness::Writer.current.with(start: "1")
      write_session(name,
                    [open_header.merge(dead.to_header)] + turn_records(committed) + [request_sent_record(request)])
    end

    def write_complete_frame(name, request, response)
      wal = Lain::Provider::ResponseWal.new(wal_path_for(name))
      frame = wal.open_frame(request_digest: request.digest, wire: "anthropic-sse")
      frame.append(AnthropicSSE.body(response))
      frame.close(complete: true)
    end

    # Salvager REOPENS a file it did not create (salvager.rb:60) and may append
    # nothing to it. Its safety used to be borrowed: the only thing keeping a
    # zero-byte file away from this reopen was Selector refusing it -- a
    # different class, on a different card, that a future caller need not go
    # through. Journal.open now only ever removes a file it created itself, so
    # the invariant is structural; pinned HERE because this is the class that
    # would pay for it being broken.
    describe "the salvage reopen never destroys the file it salvages" do
      it "keeps a crashed session's bytes intact across a reopen that appends nothing" do
        path = write_session("20260101T000000-1.ndjson", [open_header] + turn_records(committed))
        before = File.read(path)

        Lain::CLI::Resume::Salvager.new(path:, timeline: committed).outcome
        Lain::Journal.open(path, fsync: true).close

        expect(File.read(path)).to eq(before)
      end

      it "keeps even a zero-byte file handed to the same reopen" do
        path = File.join(paths.sessions_dir, "20260101T000000-1.ndjson")
        File.write(path, "")

        Lain::Journal.open(path, fsync: true).close

        expect(File).to exist(path)
      end
    end

    describe "a prompt killed mid-stream", :seam do
      let(:reply) { Lain::Response.new(content: text("iota"), stop_reason: :end_turn) }

      def killed_session
        pid = Process.spawn(RbConfig.ruby, "-I", File.expand_path("../../../lib", __dir__),
                            "-e", ResumeKilledMidStream::CHILD, @state_home, out: File::NULL, err: File::NULL)
        Process.wait(pid)
        Dir[File.join(paths.sessions_dir, "*.ndjson")].sole
      end

      def frame_the_reply(path)
        sent = journal_records(path, "request_sent").last.fetch("digest")
        frame = Lain::Provider::ResponseWal.new(Lain::Paths.wal_for(path))
                                           .open_frame(request_digest: sent, wire: "anthropic-sse")
        frame.append(AnthropicSSE.body(reply))
        frame.close(complete: true)
      end

      def uninterrupted
        agent = Lain::Agent.new(provider: Lain::Provider::Mock.new(responses: [reply]), toolset: Lain::Toolset.new,
                                context: Lain::Context.new(model: "claude-opus-4-8", max_tokens: 1024,
                                                           system: "be terse"),
                                workspace: Lain::Workspace.new(reminders: ["no todos"]))
        agent.ask("say iota")
        agent.timeline
      end

      it "comes back with the prompt under its recovered answer, at the digests an uninterrupted run gives" do
        path = killed_session
        expect(journal_records(path).map { |record| record["type"] }).not_to include("turn")
        frame_the_reply(path)

        result = through_launch(resume: "")

        expect(result.timeline.to_a.map { |turn| [turn.role, turn.content] })
          .to eq([["user", text("say iota")], ["assistant", text("iota")]])
        expect(result.timeline.to_a.map(&:digest)).to eq(uninterrupted.to_a.map(&:digest))
      end
    end

    # The chat builds its inbox fresh on every launch and nothing reads a
    # recorded note back into it, so a note the crashed prompt folded is not
    # delivered again.
    describe "a note the crashed prompt folded" do
      def inbox(observer: ->(_event) {})
        Lain::Context::Mailbox::Live.new(recipient: Lain::EventLog::ChainWriter.method(:correlation_of), observer:)
      end

      # The request a chat sends for "third" with a note pending, and the note's record.
      def asked_with_note
        notes = []
        box = inbox(observer: ->(event) { notes << event })
        provider = Lain::Provider::Mock.new(responses: [canned_response])
        agent = Lain::Agent.new(provider:, context: recorded_context, toolset:, timeline: committed, mailbox: box)
        box.post(from: "human", text: "also, be brief")
        agent.ask("third")
        [provider.requests.first, notes]
      end

      def crashed_with_note(name)
        request, notes = asked_with_note
        dead = Lain::Liveness::Writer.current.with(start: "1")
        write_session(name, [open_header.merge(dead.to_header)] + turn_records(committed) +
                            notes.map { |note| Lain::Telemetry::Message.from_event(note).to_journal } +
                            [request_sent_record(request)])
        write_complete_frame(name, request, canned_response)
      end

      it "recovers the prompt without the note, and the next prompt does not carry it again" do
        crashed_with_note("20260101T000000-1.ndjson")

        result = resume.call(profile: untyped)
        provider = Lain::Provider::Mock.new(responses: [text_response("answered")])
        Lain::Agent.new(provider:, context: recorded_context, toolset:, timeline: result.timeline,
                        mailbox: inbox).ask("fourth")

        expect(result.timeline.to_a.last(2).map(&:content)).to eq([text("third"), canned_response.content])
        expect(JSON.generate(provider.requests.first.messages)).not_to include("also, be brief")
      end
    end

    describe "a complete uncommitted response" do
      it "recovers the response as the session's new turn, closing the file, without spending again" do
        request = in_flight_request
        write_crashed_session("20260101T000000-1.ndjson", request)
        write_complete_frame("20260101T000000-1.ndjson", request, canned_response)

        result = resume.call(profile: untyped)

        expect(result.open?).to be(false)
        expect(result.timeline.to_a.map { |turn| [turn.role, turn.content] })
          .to eq([["user", text("hi")], ["assistant", text("hello")], ["user", text("third")],
                  ["assistant", canned_response.content]])
        expect(result.timeline.head.content).to eq(canned_response.content)
        expect(result.notices.join).to include("recovered", request.digest)
        expect(result.resumed_from).to eq("file" => "20260101T000000-1.ndjson", "head" => result.timeline.head_digest)
        expect(result.written).to eq(result.timeline.to_a.map(&:digest))
      end

      it "appends the salvage record, the recovered turn, and a session_closed anchor to the crashed file" do
        request = in_flight_request
        write_crashed_session("20260101T000000-1.ndjson", request)
        write_complete_frame("20260101T000000-1.ndjson", request, canned_response)

        resume.call(profile: untyped)

        path = File.join(paths.sessions_dir, "20260101T000000-1.ndjson")
        records = File.foreach(path).map { |line| JSON.parse(line) }
        expect(records.map { |record| record["type"] }).to include("salvaged", "turn", "session_closed")
        expect(records.last["type"]).to eq("session_closed")
        salvaged = records.find { |record| record["type"] == "salvaged" }
        expect(salvaged["request_digest"]).to eq(request.digest)
        expect(salvaged["head_before"]).to eq(committed.head_digest)
        expect(salvaged["head_after"]).to eq(records.last["head"])
      end

      it "chains cleanly into a further resume: the recovered turn survives a second load" do
        request = in_flight_request
        write_crashed_session("20260101T000000-1.ndjson", request)
        write_complete_frame("20260101T000000-1.ndjson", request, canned_response)
        result = resume.call(profile: untyped)

        journal_io = StringIO.new
        chronicle = Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io: journal_io))
        chronicle.start(context: recorded_context, toolset:, resumed: result, sections: SessionSections.complete)
        provider = Lain::Provider::Mock.new(responses: [text_response("answered")])
        agent = Lain::Agent.new(provider:, toolset:, context: recorded_context, timeline: result.timeline)
        agent.ask("fourth")
        chronicle.catch_up(agent.timeline)

        new_records = journal_records(journal_io)
        resolver = lambda { |basename|
          basename == result.file ? File.foreach(File.join(paths.sessions_dir, result.file)) : nil
        }
        loaded = Lain::Bench::Session::Loader.new(new_records, resolve: resolver).recording
        expect(loaded.timeline.to_a.map(&:digest)).to eq(agent.timeline.to_a.map(&:digest))
      end
    end

    # Panel blocker (Torvalds): a SECOND SIGKILL landing between the `turn`
    # write and the `session_closed` write left a durable state where
    # re-resume salvaged AGAIN -- Salvage decided from request_sent-without-
    # turn_usage (a salvaged turn carries no turn_usage by design), committed
    # a second copy onto the already-recovered head, and the file loaded with
    # two consecutive duplicate assistant turns. Every prefix of the append
    # (`salvaged`, the prompt and answer `turn`s, `session_closed`) must
    # re-resume to exactly one recovery, never a duplicate.
    describe "idempotency across a second crash mid-close" do
      # Rebuilds the SAME records {Salvager#close!} would append --
      # driving {SessionRecord::Salvage} directly against the file exactly as
      # {Salvager} does, so the manually-truncated prefix is byte-for-byte
      # what a real interrupted append would have left, not an approximation.
      def wal_frames(name) = Lain::Provider::ResponseWal.new(wal_path_for(name)).frames

      def recording_for(name)
        Lain::Bench::Session::Loader.new(File.foreach(name_path(name))).recording
      end

      def name_path(name) = File.join(paths.sessions_dir, name)

      def salvage_outcome(name)
        recording = recording_for(name)
        Lain::SessionRecord::Salvage.new(entries: File.foreach(name_path(name)), frames: wal_frames(name),
                                         timeline: recording.timeline).call
      end

      def salvage_append_records(name)
        outcome = salvage_outcome(name)
        head_before = recording_for(name).timeline.head_digest
        [Lain::Telemetry::Salvaged.new(request_digest: outcome.request_digest, head_before:,
                                       head_after: outcome.turn.digest).to_journal,
         *outcome.committed.map { |turn| Lain::SessionRecord.turn(turn) },
         Lain::Telemetry::SessionClosed.new(head: outcome.turn.digest, reason: :salvaged).to_journal]
      end

      def append_prefix(name, count)
        File.open(name_path(name), "a") do |file|
          salvage_append_records(name).first(count).each { |record| file.puts(JSON.generate(record)) }
        end
      end

      # The crashed request's tail is a prompt the file never held, so the
      # recovery rebuilds it; the BUG this guards is a second rebuilt prompt
      # or a duplicate recovery.
      where(:prefix) { [[0], [1], [2], [3], [4]] }
      with_them do
        it "recovers exactly once when that many of the 4 closing records already landed before the crash" do
          name = "20260101T000000-1.ndjson"
          request = in_flight_request
          write_crashed_session(name, request)
          write_complete_frame(name, request, canned_response)
          append_prefix(name, prefix) if prefix.positive?

          result = resume.call(profile: untyped)

          expect(result.timeline.to_a.map(&:role)).to eq(%w[user assistant user assistant])
          expect(result.timeline.head.content).to eq(canned_response.content)
          expect(result.open?).to be(false)

          # A further resume is now a clean no-op: the file is closed.
          again = resume.call(profile: untyped)
          expect(again.timeline.to_a.map(&:digest)).to eq(result.timeline.to_a.map(&:digest))
        end
      end

      def stranded
        chain("hi").commit(role: :assistant,
                           content: [{ "type" => "tool_use", "id" => "tu_1", "name" => "echo", "input" => {} }])
      end

      # What a chat sends, and goes on to commit, for "third" over a head a
      # resume answered as cancelled in memory only.
      def asked_over_stranded
        provider = Lain::Provider::Mock.new(responses: [canned_response])
        agent = Lain::Agent.new(provider:, context: recorded_context, toolset:, timeline: stranded)
        agent.ask("third")
        [provider.requests.first, agent.timeline]
      end

      def write_crashed_mid_tool(name, request)
        dead = Lain::Liveness::Writer.current.with(start: "1")
        write_session(name, [open_header.merge(dead.to_header)] + turn_records(stranded) +
                            [request_sent_record(request)])
        write_complete_frame(name, request, canned_response)
      end

      # The cancellation and the prompt are two turns the file never held, so
      # a crash between their two records must not lose the second.
      where(:prefix) { [[0], [1], [2], [3], [4], [5]] }
      with_them do
        it "rebuilds the cancellation and the prompt once when that many of the 5 closing records landed" do
          name = "20260101T000000-1.ndjson"
          request, original = asked_over_stranded
          write_crashed_mid_tool(name, request)
          append_prefix(name, prefix) if prefix.positive?

          result = resume.call(profile: untyped)

          expect(result.timeline.to_a.map(&:digest)).to eq(original.to_a.map(&:digest))
          expect(resume.call(profile: untyped).timeline.to_a.map(&:digest)).to eq(original.to_a.map(&:digest))
        end
      end
    end

    # A legacy interleaved WAL leaves a mis-slotted region the strict Reader
    # refuses. Resume must salvage a CLEAN frame written after it, report the
    # skip as a notice, and proceed -- never let a raw CorruptFrame escape and
    # block resume of a session whose paid-for response is still recoverable.
    describe "a corrupt region in the response log before a clean frame" do
      def write_corrupt_then_complete_frame(name, request, response)
        wal = Lain::Provider::ResponseWal
        clean_sse = AnthropicSSE.body(response)
        corrupt = "#{wal.header_record("corrupt-old", "anthropic-sse")}body#{wal.terminator_record(4, true)}TRAILING"
        header = wal.header_record(request.digest, "anthropic-sse")
        clean = header + clean_sse + wal.terminator_record(clean_sse.bytesize, true)
        File.binwrite(wal_path_for(name), corrupt + clean)
      end

      it "recovers the clean frame, reports the skipped region, and resumes closed" do
        request = in_flight_request
        write_crashed_session("20260101T000000-1.ndjson", request)
        write_corrupt_then_complete_frame("20260101T000000-1.ndjson", request, canned_response)

        result = resume.call(profile: untyped)

        expect(result.open?).to be(false)
        expect(result.timeline.head.content).to eq(canned_response.content)
        expect(result.notices.join).to include("recovered", "corrupt region")
      end
    end

    # A crash BETWEEN promotion's two renames leaves
    # {x.btw.ndjson, x.wal} -- the derived x.btw.wal no longer exists, so a
    # naive salvage would find NOTHING and the paid-for frames would sit
    # unreachable with nothing ever triggering the healing retry. Salvage
    # falls back to the promoted sibling basename.
    describe "salvage of a half-promoted ephemeral (crash between the renames)" do
      it "finds the frames through the promoted wal name and recovers the response" do
        name = "20260101T000000-1.btw.ndjson"
        request = in_flight_request
        write_crashed_session(name, request)
        write_complete_frame(name, request, canned_response)
        # The pinned crash window: the wal leg of promote! completed, the
        # journal leg did not.
        File.rename(wal_path_for(name),
                    Lain::Paths.wal_for(File.join(paths.sessions_dir, "20260101T000000-1.ndjson")))

        result = resume.call(selector: name, profile: untyped)

        expect(result.open?).to be(false)
        expect(result.timeline.head.content).to eq(canned_response.content)
        expect(result.notices.join).to include("recovered", request.digest)
      end

      it "still reads the marked wal when no promotion ever started" do
        name = "20260101T000000-1.btw.ndjson"
        request = in_flight_request
        write_crashed_session(name, request)
        write_complete_frame(name, request, canned_response)

        result = resume.call(selector: name, profile: untyped)

        expect(result.open?).to be(false)
        expect(result.timeline.head.content).to eq(canned_response.content)
      end
    end

    describe "an incomplete frame" do
      let(:name) { "20260101T000000-1.ndjson" }
      let(:request) { in_flight_request }
      let(:path) { File.join(paths.sessions_dir, name) }

      def write_torn_frame
        raw = "event: message_start\ndata: {\"type\":\"message_start\""
        Lain::Provider::ResponseWal.new(wal_path_for(name))
                                   .open_frame(request_digest: request.digest, wire: "anthropic-sse").append(raw)
        # crash: never closed -- the terminator never lands
      end

      def written_records = File.foreach(path).map { |line| JSON.parse(line) }

      it "reports the loss once and closes the file at the head it had" do
        write_crashed_session(name, request)
        write_torn_frame

        first = resume.call(profile: untyped)
        second = resume.call(profile: untyped)

        expect(first.notices.join).to include("did not finish", request.digest)
        expect(first.open?).to be(false)
        expect(first.timeline.head_digest).to eq(committed.head_digest)
        expect(written_records.last).to include("type" => "session_closed", "reason" => "salvaged",
                                                "head" => committed.head_digest)
        expect(second.notices.join).not_to include("did not finish", "not gracefully closed", "still open")
      end

      it "closes a file whose complete frame held no answer, naming the loss once" do
        write_crashed_session(name, request)
        frame = Lain::Provider::ResponseWal.new(wal_path_for(name))
                                           .open_frame(request_digest: request.digest, wire: "anthropic-sse")
        frame.append("event: ping\ndata: {\"type\":\"ping\"}\n\n")
        frame.close(complete: true)

        first = resume.call(profile: untyped)
        second = resume.call(profile: untyped)

        expect(first.notices.join).to include("held no answer")
        expect(written_records.last).to include("type" => "session_closed", "reason" => "salvaged")
        expect(second.notices.join).not_to include("held no answer")
      end

      it "appends nothing while the file's writer cannot be told from a live one" do
        write_session(name, [open_header] + turn_records(committed) + [request_sent_record(request)])
        write_torn_frame
        before = File.read(path)

        result = resume.call(profile: untyped)

        expect(result.open?).to be(true)
        expect(File.read(path)).to eq(before)
      end

      it "appends nothing while the file's writer is alive" do
        live = Lain::Liveness::Writer.current
        write_session(name, [open_header.merge(live.to_header)] + turn_records(committed) +
                            [request_sent_record(request)])
        write_torn_frame
        before = File.read(path)

        result = resume.call(profile: untyped)

        expect(result.open?).to be(true)
        expect(File.read(path)).to eq(before)
      end
    end
  end

  describe "run-state and memory replay" do
    let(:memory_chain) do
      Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                        .commit(role: :user, content: text("remember aspirin"))
                        .commit(role: :assistant,
                                content: [{ "type" => "tool_use", "id" => "tu_1", "name" => "memory_write",
                                            "input" => { "id" => "aspirin", "description" => "dosing",
                                                         "body" => "40mg/kg" } }])
                        .commit(role: :user,
                                content: [{ "type" => "tool_result", "tool_use_id" => "tu_1",
                                            "content" => [{ "type" => "text", "text" => "ok" }],
                                            "is_error" => false }])
    end

    let(:run_state_records) do
      [read_record("/tmp/app.rb"),
       { "type" => "todo_snapshot", "head" => memory_chain.head_digest,
         "todos" => [{ "content" => "check dosing", "status" => "pending" }] }]
    end

    before { write_closed("20260101T000000-1.ndjson", memory_chain, extra: run_state_records) }

    def read_record(path)
      Lain::Telemetry::SessionRead.new(path:, lines: [1, nil], tool_use_id: nil, head: nil,
                                       identity: Lain::Session::FileIdentity::ABSENT.to_h.transform_keys(&:to_s))
                                  .to_journal
    end

    it "folds reads and todos back into the Session" do
      result = resume.call(profile: untyped)

      expect(result.session.read?("/tmp/app.rb")).to be(true)
      expect(result.session.reminders.join).to include("check dosing")
    end

    it "rebuilds memory from the recorded writes, and the recorder IS the session's manifest source" do
      result = resume.call(profile: untyped)

      expect(result.session.reminders.join).to include("aspirin")
      result.recorder.write(Lain::Memory::Item.new(id: "ibuprofen", description: "alt", body: "10mg/kg"))
      expect(result.session.reminders.join).to include("ibuprofen")
    end

    # A fork checks out a turn BELOW the recorded head, so the view it opens on
    # is the one that chain carried -- not the one the file ended at. Otherwise
    # the child is shown, on every turn, a memory its own chain never wrote,
    # and its first request disagrees with its own record.
    describe "the memory view a fork opens on" do
      def forked_at(digest)
        resume.fork(selector: "20260101@#{digest.delete_prefix("blake3:")[0, 12]}", profile: untyped)
      end

      it "carries nothing when the fork point is below the write" do
        forked = forked_at(memory_chain.to_a.first.digest)

        expect(forked.recorder.index.to_h.keys).to eq([])
        expect(forked.session.reminders.join).not_to include("aspirin")
      end

      it "carries the write when the fork point is above it" do
        forked = forked_at(memory_chain.head_digest)

        expect(forked.recorder.index.to_h.keys).to eq(["aspirin"])
        expect(forked.session.reminders.join).to include("aspirin")
      end

      # The retreat drops what the forked-past turns wrote, never what the
      # session inherited from the project store before its first turn -- the
      # seed is where the fold starts, not something the fold can take back.
      it "keeps the seed the session opened on while dropping the forked-past write" do
        seeded = Lain::Memory::ProjectStore::Loaded.of(
          [Lain::Memory::Item.new(id: "db-conventions", description: "naming", body: "snake")]
        )
        write_closed("20260102T000000-1.ndjson", memory_chain,
                     extra: [Lain::Telemetry::MemoryLoaded.of(seeded).to_journal])

        forked = resume.fork(selector: "20260102@#{memory_chain.to_a.first.digest.delete_prefix("blake3:")[0, 12]}",
                             profile: untyped)

        expect(forked.recorder.index.to_h.keys).to eq(["db-conventions"])
      end

      # The recorder a fork hands back is still the session's ONE manifest
      # source, exactly as a plain resume's is.
      it "keeps the forked recorder as the session's manifest source" do
        forked = forked_at(memory_chain.to_a.first.digest)
        forked.recorder.write(Lain::Memory::Item.new(id: "ibuprofen", description: "alt", body: "10mg/kg"))

        expect(forked.session.reminders.join).to include("ibuprofen")
      end
    end

    # A clerk's consolidated row carries the files it was drawn from, and those
    # are part of its digest, so a seed rebuilt without them addresses a
    # different version and the resume refuses.
    it "resumes a file whose seed holds a sourced clerk item, at the recorded version" do
      seeded = Lain::Memory::ProjectStore::Loaded.of(
        [Lain::Memory::Item.new(id: "db-conventions", description: "naming", body: "snake",
                                author: Lain::Memory::Author.clerk(spawn: "sha256:abc"),
                                sources: { "lib/a.rb" => "blake3:#{"0" * 64}" })]
      )
      write_closed("20260102T000000-1.ndjson", memory_chain,
                   extra: [Lain::Telemetry::MemoryLoaded.of(seeded).to_journal])

      result = resume.call(profile: untyped)

      expect(result.recorder.loaded.version).to eq(seeded.version)
    end

    it "restores the reads, pins, labels, todos, cut and memory the live session held" do
      io = StringIO.new
      live = Lain::Session.new(journal: Lain::Journal.new(io:))
      head = memory_chain.head_digest
      live.record_read("/tmp/app.rb").record_read("/tmp/lib.rb").record_pin(head).record_label(head, "dosing")
      live.on_chain(memory_chain).write_todos([Struct.new(:content, :status).new("check dosing", "pending")])
      live.record_compaction_cut(
        Lain::Telemetry::CompactionCut.new(digest: head, head:, strategy: "eager", kind: "advance", parent: nil,
                                           supersedes: [], plan_step_completions: 0,
                                           collapses: [{ "span" => [head, head], "content" => [] }])
      )
      write_closed("20260103T000000-1.ndjson", memory_chain, extra: io.string.lines.map { |line| JSON.parse(line) })

      restored = resume.call(selector: "20260103", profile: untyped).session
      todo_list = ->(session) { session.reminders.grep(/\ACurrent todo list/) }

      expect(%w[/tmp/app.rb /tmp/lib.rb].map { |path| restored.read?(path) }).to eq([true, true])
      expect([restored.pins, restored.labels, restored.compaction_cuts])
        .to eq([live.pins, live.labels, live.compaction_cuts])
      expect(todo_list.call(restored))
        .to eq(todo_list.call(live)).and(contain_exactly(a_string_including("check dosing")))
      live.watch_memory(Lain::Memory::Recorder.new.tap do |recorder|
        recorder.write(Lain::Memory::Item.new(id: "aspirin", description: "dosing", body: "40mg/kg"))
      end)
      expect(restored.reminders).to eq(live.reminders).and(include(a_string_including("aspirin")))
    end

    it "folds run-state from EVERY file of a resume chain, not just the resumed head" do
      chained = open_header(resumed_from: { "file" => "20260101T000000-1.ndjson",
                                            "head" => memory_chain.head_digest })
      write_session("20260101T000100-1.ndjson",
                    [chained, read_record("/tmp/later.rb"),
                     closed_record(memory_chain.head_digest)])

      result = resume.call(profile: untyped)

      expect(result.file).to eq("20260101T000100-1.ndjson")
      expect(result.session.read?("/tmp/app.rb")).to be(true)
      expect(result.session.read?("/tmp/later.rb")).to be(true)
      expect(result.session.reminders.join).to include("aspirin")
    end

    # A read record with no span cannot say what the model saw, so it does not
    # resume -- and it is refused at the door in words, never as a raw backtrace out of the exe.
    it "refuses a file holding a read record with no line span, at both doors, in words" do
      old = [{ "type" => "session_read", "path" => "/tmp/app.rb", "complete" => true }]
      write_closed("20260101T000000-1.ndjson", memory_chain, extra: old)
      prefix = memory_chain.head_digest.delete_prefix("blake3:")[0, 12]

      refusal = ->(verb) { /\Acannot #{verb} 20260101T000000-1.ndjson: .*cannot be rebuilt: session_read .*lines/ }

      expect { resume.call(profile: untyped) }.to raise_error(described_class::Refusal,
                                                              refusal.call("resume"))
      expect { resume.fork(selector: "20260101@#{prefix}", profile: untyped) }
        .to raise_error(described_class::Refusal, refusal.call("fork"))
    end
  end

  # A todo list is written at a head, and a rewind or a fork leaves some of
  # those heads off the chain the next run stands on. Either door restores the
  # newest list its own chain still carries, never the newest one written.
  describe "the todo list a resumed chain restores" do
    let(:planned) do
      chain("plan the garden", "writing IRIS", "IRIS written", "writing TULIP", "TULIP written")
    end
    let(:turns) { planned.to_a }
    let(:kept) { turns[2].digest }

    def todos(*contents) = contents.map { |content| Struct.new(:content, :status).new(content, "pending") }

    def snapshot(content, head) = Lain::Telemetry::TodoSnapshot.from(todos(content), head:).to_journal

    def turn_record(index) = Lain::SessionRecord.turn(turns[index])

    def rewound_past_tulip = Lain::SessionRecord.rewound(from: planned.head_digest, to: kept)

    # The record a live chat writes: each list journaled at the head its round
    # opened on, the two turns of a round between.
    def recorded(snapshots)
      [open_header, turn_record(0), turn_record(1), snapshots.first, turn_record(2), turn_record(3),
       snapshots.last, turn_record(4), rewound_past_tulip, closed_record(kept)]
    end

    def todo_reminder(result) = result.session.reminders.grep(/\ACurrent todo list/).join

    it "restores, through the fork door, the list of the chain the fork stands on" do
      write_session("20260101T000000-1.ndjson",
                    recorded([snapshot("IRIS", turns[1].digest), snapshot("TULIP", turns[3].digest)]))

      result = through_launch(fork: "20260101@#{kept.delete_prefix("blake3:")[0, 12]}")

      expect(todo_reminder(result)).to include("IRIS")
      expect(todo_reminder(result)).not_to include("TULIP")
    end

    it "restores the kept chain's list when a kept /btw fork of the rewound head is resumed" do
      write_session("20260101T000000-1.ndjson",
                    recorded([snapshot("IRIS", turns[1].digest), snapshot("TULIP", turns[3].digest)]))
      side = Lain::Dag::Factory.timeline(store: planned.store, head_digest: kept)
                               .commit(role: :assistant, content: text("a side answer"))
      write_session("20260102T000000-1.ndjson",
                    [open_header(resumed_from: { "file" => "20260101T000000-1.ndjson", "head" => kept }),
                     Lain::SessionRecord.turn(side.head), closed_record(side.head_digest)])

      result = through_launch(resume: "20260102")

      expect(todo_reminder(result)).to include("IRIS")
      expect(todo_reminder(result)).not_to include("TULIP")
    end

    it "refuses a snapshot whose head is not a digest, naming the record" do
      write_session("20260101T000000-1.ndjson", recorded([snapshot("IRIS", turns[1].digest),
                                                          snapshot("TULIP", turns[3].digest).merge("head" => 7)]))

      expect { through_launch(resume: "") }
        .to raise_error(described_class::Refusal,
                        /\Acannot resume 20260101T000000-1.ndjson: a todo_snapshot record names head 7,/)
    end

    it "refuses a snapshot whose head this session record never wrote, naming the record" do
      unwritten = "blake3:#{"0" * 64}"
      write_session("20260101T000000-1.ndjson", recorded([snapshot("IRIS", unwritten),
                                                          snapshot("TULIP", turns[3].digest)]))

      expect { through_launch(resume: "") }
        .to raise_error(described_class::Refusal, /a todo_snapshot record names head "#{unwritten}"/)
    end
  end

  # Fork mode. `--fork "<session>@<digest-prefix>"` starts a NEW run at an
  # arbitrary recorded head of the parent. Read-only by construction: the fork
  # path never salvages and never opens a writable handle on the parent, so a
  # LIVE parent's journal stays exactly as its owner is writing it.
  describe "fork mode" do
    let(:three) { chain("first", "ack", "second") }
    let(:ancestor) { three.to_a[1].digest }

    def prefix_for(digest) = digest.delete_prefix("blake3:")[0, 12]

    def parent_path(name = "20260101T000000-1.ndjson") = File.join(paths.sessions_dir, name)

    describe "from a CLOSED session at an ancestor head" do
      before { write_closed("20260101T000000-1.ndjson", three) }

      it "checks out the fork point as the new head and chains resumed_from {file, A}" do
        result = resume.fork(selector: "20260101@#{prefix_for(ancestor)}", profile: untyped)

        expect(result.timeline.head_digest).to eq(ancestor)
        expect(result.timeline.to_a.map(&:digest)).to eq(three.to_a.map(&:digest).first(2))
        expect(result.resumed_from).to eq("file" => "20260101T000000-1.ndjson", "head" => ancestor)
        expect(result.written).to eq(three.to_a.map(&:digest).first(2))
      end

      it "forks from the final head too, when the selector names it" do
        result = resume.fork(selector: "20260101@#{prefix_for(three.head_digest)}", profile: untyped)

        expect(result.timeline.head_digest).to eq(three.head_digest)
      end

      it "leaves the parent journal byte-identical" do
        before_bytes = File.binread(parent_path)

        resume.fork(selector: "20260101@#{prefix_for(ancestor)}", profile: untyped)

        expect(File.binread(parent_path)).to eq(before_bytes)
      end

      it "the forked run writes a new journal the Loader reads back as one verified chain from A" do
        result = resume.fork(selector: "20260101@#{prefix_for(ancestor)}", profile: untyped)
        journal_io = StringIO.new
        chronicle = Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io: journal_io))
        chronicle.start(context: recorded_context, toolset:, resumed: result, sections: SessionSections.complete)
        provider = Lain::Provider::Mock.new(responses: [text_response("forked answer")])
        agent = Lain::Agent.new(provider:, toolset:, context: recorded_context, timeline: result.timeline)
        agent.ask("a different second question")
        chronicle.catch_up(agent.timeline)

        new_records = journal_records(journal_io)
        expect(new_records.find { |record| record["type"] == "session" }["resumed_from"])
          .to eq("file" => "20260101T000000-1.ndjson", "head" => ancestor)

        resolver = ->(basename) { basename == result.file ? File.foreach(parent_path(result.file)) : nil }
        loaded = Lain::Bench::Session::Loader.new(new_records, resolve: resolver).recording
        expect(loaded.timeline.to_a.map(&:digest)).to eq(agent.timeline.to_a.map(&:digest))
        expect(loaded.timeline.to_a.map(&:digest)).not_to include(three.head_digest)
      end
    end

    describe "from a LIVE (open) session whose owner is still appending" do
      let(:two) { chain("hi", "hello") }

      before { write_session("20260101T000000-1.ndjson", [open_header] + turn_records(two)) }

      it "never constructs a Salvager and appends nothing to the parent" do
        expect(described_class::Salvager).not_to receive(:new)
        before_bytes = File.binread(parent_path)

        result = resume.fork(selector: "20260101@#{prefix_for(two.head_digest)}", profile: untyped)

        expect(result.timeline.head_digest).to eq(two.head_digest)
        expect(File.binread(parent_path)).to eq(before_bytes)
        expect(Dir.children(paths.sessions_dir)).to eq(["20260101T000000-1.ndjson"])
      end

      it "keeps the parent loadable through its subsequent appends and close" do
        resume.fork(selector: "20260101@#{prefix_for(two.head_digest)}", profile: untyped)

        extended = two.commit(role: :user, content: text("owner kept going"))
        File.open(parent_path, "a") do |file|
          file.puts(JSON.generate(Lain::SessionRecord.turn(extended.head)))
          file.puts(JSON.generate(closed_record(extended.head_digest)))
        end

        loaded = Lain::Bench::Session::Loader.new(File.foreach(parent_path)).recording
        expect(loaded.open?).to be(false)
        expect(loaded.timeline.head_digest).to eq(extended.head_digest)
      end
    end

    # This door's refusal was replaced with a repair: a fork point that is an
    # assistant tool_use turn still awaiting its results gets the cancellation
    # projected onto it, exactly as a resume of the same head does. What stays
    # fork-specific is the ANCHOR -- the chained header must keep naming the
    # fork point the parent recorded, never the projected turn, or the child's
    # own resume chain would name a digest the parent's fold never verified.
    it "repairs a fork point that is a mid-tool head, still anchored on the recorded fork point" do
      mid_tool = Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                                   .commit(role: :user, content: text("echo hi"))
                                   .commit(role: :assistant,
                                           content: [{ "type" => "tool_use", "id" => "tu_1", "name" => "echo",
                                                       "input" => { "text" => "hi" } }])
      write_closed("20260101T000000-1.ndjson", mid_tool)

      forked = resume.fork(selector: "20260101@#{prefix_for(mid_tool.head_digest)}", profile: untyped)

      expect(forked.timeline.head.content.first)
        .to include("type" => "tool_result", "tool_use_id" => "tu_1")
      expect(forked.resumed_from)
        .to eq("file" => "20260101T000000-1.ndjson", "head" => mid_tool.head_digest)
    end

    # The TOCTOU between ForkPoint's read and this
    # path's own Loader re-open -- a reap or rename can win that race, and a
    # raw Errno::ENOENT must not escape to the exe.
    it "maps the parent vanishing between resolution and load to a named Refusal" do
      write_closed("20260101T000000-1.ndjson", three)
      gone = File.join(paths.sessions_dir, "20260199T000000-1.ndjson")
      point = Lain::CLI::ForkPoint::Point.new(path: gone, digest: three.head_digest)
      allow(Lain::CLI::ForkPoint).to receive(:new).and_return(instance_double(Lain::CLI::ForkPoint, call: point))

      expect { resume.fork(selector: "whatever@abcd", profile: untyped) }
        .to raise_error(described_class::Refusal, /20260199T000000-1\.ndjson/)
    end

    it "maps a corrupt parent to the same named Refusal resume gives" do
      records = [open_header] + turn_records(three)
      tampered = records[1].merge("content" => text("tampered"))
      write_session("20260101T000000-1.ndjson", [records[0], tampered, *records[2..]])

      expect do
        resume.fork(selector: "20260101@#{prefix_for(three.to_a[0].digest)}", profile: untyped)
      end
        .to raise_error(described_class::Refusal, /20260101T000000-1\.ndjson/)
    end

    # Defence in depth alongside the turn-record translation. This case USED to
    # reach the fold as a bare Store::MissingObject, and no longer does: the
    # Loader's fixpoint forces its remainder through MessageReplay#forced_put,
    # which translates the Store's refusal into the same Corrupt a bad turn
    # raises. What is pinned here is unchanged and is the part that matters to a
    # user -- whichever currency the fold picks, the refusal arrives NAMED, with
    # the file attached, never as a raw store message with no provenance.
    it "refuses a fork over a message record citing a digest never journaled" do
      dangling_digest = "blake3:#{"a" * 64}"
      cited = Lain::Ext::Event.new(kind: :message, body: { "text" => "81 mg" }, from: "human", to: "agent",
                                   causal_parents: [dangling_digest])
      write_closed("20260101T000000-1.ndjson", three,
                   extra: [Lain::Telemetry::Message.from_event(cited).to_journal])

      expect { resume.fork(selector: "20260101@#{prefix_for(ancestor)}", profile: untyped) }
        .to raise_error(described_class::Refusal) do |error|
          expect(error.message).to include("20260101T000000-1.ndjson", dangling_digest)
        end
    end

    # End to end over a REAL damaged journal rather than a stub. This shape is
    # refused by MessageReplay's own shape check now, so what it pins here is
    # the door's behaviour, not the rescue arm's: whichever layer catches it,
    # `--fork` names the file. It goes red if the shape check regresses.
    it "refuses a fork over a message record whose causal_parents holds a null" do
      write_closed("20260101T000000-1.ndjson", three, extra: [null_parent_message])

      expect { resume.fork(selector: "20260101@#{prefix_for(ancestor)}", profile: untyped) }
        .to raise_error(described_class::Refusal, /20260101T000000-1\.ndjson/)
    end
  end

  describe "the parked re-entry note" do
    def note(text) = Lain::Telemetry::ReentryNote.new(note: text).to_journal

    it "is the first notice, from the last note the session recorded" do
      write_closed("20260101T000000-1.ndjson", chain("hi", "yo"), extra: [note("old"), note("waiting on CI")])

      notices = resume.call(model: "other-model", profile: untyped).notices

      expect(notices.first).to eq("parked: waiting on CI")
      expect(notices.size).to be > 1
    end

    it "is absent once an empty park cleared it" do
      write_closed("20260101T000000-1.ndjson", chain("hi", "yo"), extra: [note("waiting on CI"), note("")])

      expect(resume.call(profile: untyped).notices).to be_empty
    end

    it "reads back what a live Session wrote" do
      io = StringIO.new
      Lain::Session.new(journal: Lain::Journal.new(io:)).record_reentry_note("review from X")
      write_closed("20260101T000000-1.ndjson", chain("hi", "yo"), extra: io.string.lines.map { JSON.parse(_1) })

      expect(resume.call(profile: untyped).notices).to eq(["parked: review from X"])
    end
  end

  describe "the model-mismatch notice (LOUD, then continue with the flags)" do
    before { write_closed("20260101T000000-1.ndjson", chain("hi", "yo")) }

    it "names both models when the current flags disagree with the recording" do
      notices = resume.call(model: "other-model", profile: untyped).notices
      expect(notices.join).to include("recorded-model", "other-model")
    end

    it "stays silent when they agree" do
      expect(resume.call(model: "recorded-model", profile: untyped).notices).to be_empty
    end
  end

  # The same LOUD-and-continue policy `model` already has, over every field of
  # the run profile the header records. Only a field the human TYPED can
  # disagree: an untyped one resolves to the recording.
  describe "the profile-mismatch notice (LOUD, then continue with the flags)" do
    before { write_closed("20260101T000000-1.ndjson", chain("hi", "yo"), provider: "ollama") }

    def typed(**options) = Lain::CLI::RunProfile.from_options(options)

    it "resolves a typed provider over the recording, and the notice names both" do
      profile = typed(provider: "anthropic").over(recorded_profile(resume.locate("")))

      expect(profile.provider).to eq("anthropic")
      expect(resume.call(profile:).notices.join).to include("recorded with provider ollama", "anthropic")
    end

    it "stays silent when a typed provider agrees with the recording" do
      expect(resume.call(profile: typed(provider: "ollama")).notices).to be_empty
    end

    it "stays silent when nothing was typed, and resolves to the recording" do
      profile = typed.with_defaults(provider: "anthropic").over(recorded_profile(resume.locate("")))

      expect(profile.provider).to eq("ollama")
      expect(resume.call(profile:).notices).to be_empty
    end

    # A field the header left unset is no recorded value, so a typed one
    # overrides nothing and there is nothing to be loud about.
    it "stays silent for a typed field the recording left unset" do
      expect(resume.call(profile: typed(num_batch: 512)).notices).to be_empty
    end
  end

  describe "a typed runner knob against a recorded one" do
    before do
      timeline = chain("hi", "yo")
      write_session("20260101T000000-1.ndjson",
                    [open_header(provider: "ollama").merge("num_batch" => 2048), *turn_records(timeline),
                     closed_record(timeline.head_digest)])
    end

    it "names both when they disagree" do
      notices = resume.call(profile: Lain::CLI::RunProfile.from_options(num_batch: 512)).notices

      expect(notices.join).to include("recorded with num_batch 2048", "512")
    end
  end

  describe "the recorded profile a door reads before anything is resolved" do
    before { write_closed("20260101T000000-1.ndjson", chain("hi", "yo"), provider: "ollama") }

    it "reads the header a --fork selector names, without writing to it" do
      path = File.join(paths.sessions_dir, "20260101T000000-1.ndjson")
      before = File.read(path)

      head = chain("hi", "yo").head_digest.delete_prefix("blake3:")[0, 12]
      recorded = recorded_profile(resume.fork_point("20260101@#{head}").path)

      expect(recorded).to have_attributes(provider: "ollama", model: "recorded-model")
      expect(File.read(path)).to eq(before)
    end
  end

  describe "the compaction-arm notice" do
    before do
      write_closed("20260101T000000-1.ndjson", chain("hi", "yo"), provider: "ollama",
                                                                  compaction: { "compact_keep" => 4,
                                                                                "compact_strategy" => "elide",
                                                                                "compact_schedule" => "turn" })
    end

    def typed(**options) = Lain::CLI::CompactionProfile.typed(options)

    it "reads the arm the header recorded" do
      recorded = Lain::CLI::CompactionProfile.from_header(resume.recorded_header(resume.locate("")))

      expect(recorded).to have_attributes(keep: 4, strategy: "elide")
    end

    it "names the flag a typed value disagrees on" do
      notices = resume.call(compaction: typed(compact_keep: 8), profile: untyped).notices

      expect(notices.join).to include("--compact-keep", "4", "8")
    end

    it "stays silent when the typed flag agrees, or nothing was typed" do
      expect(resume.call(compaction: typed(compact_keep: 4), profile: untyped).notices).to be_empty
      expect(resume.call(compaction: typed, profile: untyped).notices).to be_empty
    end

    it "says a typed schedule disagrees with the recorded one" do
      write_closed("20260101T000000-2.ndjson", chain("hi", "yo"), provider: "ollama",
                                                                  compaction: { "compact_schedule" => "turn" })

      expect(resume.call(compaction: typed(compact_schedule: "idle"), profile: untyped).notices.join)
        .to include("recorded with --compact-schedule turn; continuing with idle")
    end

    it "reads the recorded turn schedule: silent untyped, a notice when idle is typed" do
      expect(resume.call(compaction: typed, profile: untyped).notices).to be_empty
      expect(resume.call(compaction: typed(compact_schedule: "idle"), profile: untyped).notices.join)
        .to include("recorded with --compact-schedule turn")
    end

    context "with a --no-compact recording" do
      before do
        write_closed("20260101T000000-2.ndjson", chain("hi", "yo"), provider: "ollama",
                                                                    compaction: { "compact" => false,
                                                                                  "compact_schedule" => "turn" })
      end

      it "says an untyped resume keeps running without compaction" do
        expect(resume.call(compaction: typed, profile: untyped).notices)
          .to eq(["running without compaction, as recorded (pass --compact to compact)"])
      end

      it "names the change a typed --compact makes" do
        expect(resume.call(compaction: typed(compact: true), profile: untyped).notices)
          .to eq(["recorded with --no-compact; continuing with --compact (the current flags win)"])
      end

      it "stays silent under a typed --no-compact, which agrees" do
        expect(resume.call(compaction: typed(compact: false), profile: untyped).notices).to be_empty
      end
    end

    it "answers an empty header for a session file that is gone" do
      expect(resume.recorded_header("/nope/none.ndjson")).to eq({})
    end
  end

  describe "the arms notice" do
    let(:two) { chain("hi", "yo") }
    let(:off) { Lain::CLI::Arms::OFF }

    before do
      write_session("20260101T000000-1.ndjson",
                    [open_header.merge("arms" => { "confine" => "workspace" }), *turn_records(two),
                     closed_record(two.head_digest)])
    end

    it "names an arm a resume will run differently from the recording" do
      notices = resume.resume_at(resume.locate(""), arms: off, profile: untyped).notices

      expect(notices).to eq(["recorded with --confine workspace; continuing with off (the current flags win)"])
    end

    it "names it for a fork too" do
      point = resume.fork_point("@#{two.head_digest.delete_prefix("blake3:")[0, 12]}")

      expect(resume.fork_at(point, arms: off,
                                   profile: untyped).notices.join).to include("recorded with --confine workspace")
    end
  end

  describe "a header recorded with no provider field" do
    before do
      write_session("20260101T000000-1.ndjson", [open_header.except("provider")] + turn_records(chain("hi", "yo")))
    end

    it "refuses, naming the file and the missing provider" do
      expect { resume.call(profile: Lain::CLI::RunProfile.from_options(provider: "ollama")) }
        .to raise_error(described_class::Refusal, /20260101T000000-1\.ndjson.*provider/)
    end
  end

  describe "refusals name the file and the reason, never a backtrace" do
    it "refuses a corrupt session (a tampered turn)" do
      records = [open_header] + turn_records(chain("hi", "yo"))
      records[1] = records[1].merge("content" => text("tampered"))
      write_session("20260101T000000-1.ndjson", records)

      expect { resume.call(profile: untyped) }.to raise_error(described_class::Refusal) do |error|
        expect(error).to be_a(Lain::Error)
        expect(error.message).to include("20260101T000000-1.ndjson", "content address")
      end
    end

    # The review fix, end to end -- and STILL legitimate after the Loader's
    # fixpoint. This journal writes no `message` record at all, so the cited
    # event is genuinely dangling rather than merely not-landed-yet, and no
    # amount of alternation between the two folds can resolve it. An assistant
    # turn can cite an answered ask_human question (ToolRunner#delivery's causal
    # edge -- ask_human is in the LIVE toolset), so the refusal has to be the
    # named one Resume builds a Refusal from, never a raw MissingObject.
    it "refuses a session whose turn cites a causal parent the fold cannot resolve" do
      store = Lain::Dag::Factory.store
      answered = Lain::Dag::Factory.event(kind: :message, body: { "text" => "81 mg" }, from: "human", to: "agent")
      store.put(answered.carried_payload)
      store.put(answered)
      cited = Lain::Dag::Factory.timeline(store:)
                                .commit(role: :user, content: text("dose?"))
                                .commit(role: :assistant, content: text("81 mg"), causal_parents: [answered.digest])
      write_session("20260101T000000-1.ndjson", [open_header] + turn_records(cited))

      expect { resume.call(profile: untyped) }.to raise_error(described_class::Refusal) do |error|
        expect(error).to be_a(Lain::Error)
        expect(error.message).to include("20260101T000000-1.ndjson", answered.digest)
      end
    end

    # The asymmetry this card deleted: #fork rescued Store::MissingObject beside
    # Corrupt and #rebuild did not, so when this shape still escaped the rebuild
    # the SAME damaged file refused namedly from `--fork` and arrived as a raw
    # store message -- no file, no session, a backtrace -- from `--resume`.
    # Which door a user came through decided whether they were told anything
    # useful. Both doors are pinned now, so neither can drift alone again.
    # Both doors' MissingObject arms are defensive, so these drive them with a
    # miss from the Rust store, whose class the Ruby one subclasses.
    def rust_store_miss
      Lain::Ext::Store.new.fetch("blake3:deadbeef")
    rescue Lain::Ext::Store::MissingObject => e
      e
    end

    it "refuses a Rust store's miss at --resume, naming the file" do
      write_closed("20260101T000000-1.ndjson", chain("hi", "yo"))
      allow(Lain::Bench::Session::Loader).to receive(:new).and_raise(rust_store_miss)

      expect { resume.call(profile: untyped) }.to raise_error(described_class::Refusal,
                                                              /20260101T000000-1\.ndjson/)
    end

    it "refuses a Rust store's miss at --fork, naming the file" do
      line = chain("hi", "yo")
      write_closed("20260101T000000-1.ndjson", line)
      allow(Lain::Bench::Session::Loader).to receive(:new).and_raise(rust_store_miss)

      expect do
        resume.fork(selector: "20260101@#{line.head_digest.delete_prefix("blake3:")[0, 12]}", profile: untyped)
      end
        .to raise_error(described_class::Refusal, /20260101T000000-1\.ndjson/)
    end

    it "refuses a session whose message record holds a null causal parent" do
      write_closed("20260101T000000-1.ndjson", chain("hi", "yo"), extra: [null_parent_message])

      expect { resume.call(profile: untyped) }.to raise_error(described_class::Refusal) do |error|
        expect(error).to be_a(Lain::Error)
        expect(error.message).to include("20260101T000000-1.ndjson")
      end
    end

    # The Loader folds the run's mode trajectory off its own mode_switch records,
    # so the axis's chaining and roster refusals reach EVERY session load rather
    # than only `bench variance`. This door rescues Corrupt by name; anything else
    # makes a chat session unresumable over one bad line, with a backtrace and
    # no file on it -- which is the asymmetry the examples above exist to close.
    # A flip whose live sink failed commits on the durable record, so a retry
    # writes nothing and the session this produced resumes.
    it "resumes a session whose /mode flip hit a live-sink failure and was retried" do
      io = StringIO.new
      sink = Object.new
      def sink.<<(_event) = raise(IOError, "state file write failed")
      switch = Lain::Mode::Switch.new(Lain::Mode.new, journal: Lain::CLI::JournalTee.new(Lain::Journal.new(io:), sink))
      2.times do
        switch.switch(Lain::Mode.new(approval: :bypass), surface: "tty")
      rescue IOError
        nil
      end

      flips = io.string.lines.map { |line| JSON.parse(line) }
      write_closed("20260101T000000-1.ndjson", chain("hi", "yo"), extra: flips)

      expect { resume.call(profile: untyped) }.not_to raise_error
    end

    describe "a damaged mode_switch record" do
      def resume_over(*flips)
        write_closed("20260101T000000-1.ndjson", chain("hi", "yo"), extra: flips)
        resume.call(profile: untyped)
      end

      def flip(from, to)
        { "type" => "mode_switch", "from_scope" => "checkout", "from_approval" => from,
          "to_scope" => "checkout", "to_approval" => to }
      end

      it "refuses an unchainable pair namedly, never a raw Lain::Error" do
        expect { resume_over(flip("ask", "bypass"), flip("ask", "bypass")) }
          .to raise_error(described_class::Refusal, /20260101T000000-1\.ndjson.*mode_switch/m)
      end

      it "refuses an approval off the roster namedly, never a raw ArgumentError" do
        expect { resume_over(flip("ask", "autto")) }
          .to raise_error(described_class::Refusal, /20260101T000000-1\.ndjson.*autto/m)
      end

      it "refuses a flip missing a side namedly, never a raw ArgumentError" do
        expect { resume_over(flip("ask", "bypass").except("from_approval")) }
          .to raise_error(described_class::Refusal, /20260101T000000-1\.ndjson/)
      end
    end

    it "refuses a pre-scribe (headerless, --nvim-era) journal namedly" do
      write_session("20260101T000000-1.ndjson", [{ "type" => "request_sent", "digest" => "blake3:#{"a" * 64}" }])

      expect { resume.call(profile: untyped) }.to raise_error(described_class::Refusal) do |error|
        expect(error.message).to include("20260101T000000-1.ndjson", "header")
      end
    end

    # Panel fix round (finding 2): the run-state walk carries its OWN cycle
    # guard -- driven here at the seam directly (now {Resume::ChainWalk}, its
    # own extracted object), so its safety is proven independent of the Loader
    # having refused the cycle first (an ordering invariant a reorder of
    # rebuild's statements would silently break).
    it "refuses a cyclic chain in the run-state walk itself, never a SystemStackError" do
      a = open_header(resumed_from: { "file" => "20260102T000000-1.ndjson", "head" => "blake3:#{"1" * 64}" })
      b = open_header(resumed_from: { "file" => "20260101T000000-1.ndjson", "head" => "blake3:#{"2" * 64}" })
      write_session("20260101T000000-1.ndjson", [a])
      write_session("20260102T000000-1.ndjson", [b])

      walk = described_class::ChainWalk.new(paths:, dir: paths.sessions_dir)
      expect { walk.paths(File.join(paths.sessions_dir, "20260101T000000-1.ndjson")) }
        .to raise_error(described_class::Refusal) do |error|
          expect(error.message).to include("20260101T000000-1.ndjson", "cycle")
        end
    end

    # Resume repairs a torn head instead of refusing it -- but not a head whose
    # stranded call names no tool_use, which no projection can answer
    # ({Tool::ResultBlock}'s gate 4). That shape must still refuse HERE, with
    # the file on it: deleting the backstop would leave it escaping the exe as
    # a bare ArgumentError with nothing to act on.
    it "refuses an open session whose stranded tool_use names no id, naming the file" do
      anonymous = Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                                    .commit(role: :user, content: text("echo hi"))
                                    .commit(role: :assistant,
                                            content: [{ "type" => "tool_use", "name" => "echo",
                                                        "input" => { "text" => "hi" } }])
      write_session("20260101T000000-1.ndjson", [open_header] + turn_records(anonymous))

      expect { resume.call(profile: untyped) }.to raise_error(described_class::Refusal) do |error|
        expect(error.message).to include("20260101T000000-1.ndjson", "tool")
      end
    end
  end

  # A run stopped between the assistant's `tool_use` commit
  # (agent.rb:433) and the tool_result commit (:516-517) leaves a head no
  # request can be built from: the Messages API rejects an unanswered
  # tool_use. The repair is a PROJECTION onto the rebuilt in-memory
  # timeline -- one user turn answering every stranded call with a
  # cancellation -- and the NDJSON keeps the honest torn record, which is
  # what separates it from the fabrication the backstop refused (that gate
  # collapsed into {Resume::MidTool}; the refusal itself is unchanged).
  describe "a session torn mid-tool (F46)" do
    def tool_use(id) = { "type" => "tool_use", "id" => id, "name" => "echo", "input" => { "text" => "hi" } }

    def rendered(timeline) = recorded_context.render(timeline:, toolset:).messages

    def digest_prefix(digest) = digest.delete_prefix("blake3:")[0, 12]

    let(:torn) do
      Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                        .commit(role: :user, content: text("echo hi"))
                        .commit(role: :assistant, content: [tool_use("tu_1")])
    end

    let(:path) { write_closed("20260101T000000-1.ndjson", torn) }

    before { path }

    it "resumes rather than refusing" do
      expect { resume.call(profile: untyped) }.not_to raise_error
    end

    it "forks at its advertised head rather than refusing" do
      expect do
        resume.fork(selector: "20260101@#{digest_prefix(torn.head_digest)}", profile: untyped)
      end.not_to raise_error
    end

    it "rebuilds a chain the Messages API would accept, with no unanswered tool_use" do
      expect(Lain::Context::Conversation.new(rendered(resume.call(profile: untyped).timeline))).to be_valid
    end

    it "answers every stranded call in ONE user turn committed above the recorded head" do
      timeline = resume.call(profile: untyped).timeline

      expect(timeline.length).to eq(torn.length + 1)
      expect(timeline.head.role).to eq("user")
      expect(timeline.head.parent).to eq(torn.head_digest)
    end

    it "reports the call as cancelled, and reports no output for the tool" do
      block = resume.call(profile: untyped).timeline.head.content.first

      expect(block).to include("type" => "tool_result", "tool_use_id" => "tu_1", "is_error" => true)
      expect(block["content"]).to match(/cancel/i).and match(/no output/i)
    end

    # BLOCKER from review. A fork point can sit BELOW results the journal
    # really recorded: nothing was interrupted, the call returned, and its
    # output is in the very file being forked. The only fact the repair knows
    # is that the conversation IT is continuing carries no result -- so that is
    # the only thing the block may claim.
    it "claims no interruption when forking below results the journal recorded" do
      answered = Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                                   .commit(role: :user, content: text("echo hi"))
                                   .commit(role: :assistant, content: [tool_use("tu_1")])
      settled = answered
                .commit(role: :user,
                        content: [{ "type" => "tool_result", "tool_use_id" => "tu_1",
                                    "content" => "hi\n", "is_error" => false }])
                .commit(role: :assistant, content: text("done"))
      write_closed("20260105T000000-1.ndjson", settled)

      forked = resume.fork(selector: "20260105@#{digest_prefix(answered.head_digest)}", profile: untyped)
      block = forked.timeline.head.content.first

      expect(block).to include("tool_use_id" => "tu_1")
      expect(block["content"]).not_to match(/interrupt/i)
      expect(block["content"]).to match(/no result/i)

      # The SAME standard on the human-facing string: that file did not stop
      # and tu_1 was not unanswered -- it returned, and the session ran on for
      # two more turns. Only the continuation carries no result for it.
      expect(forked.notices).to include(a_string_matching(/no result/i))
      expect(forked.notices).not_to include(a_string_matching(/stopped|unanswered/i))
    end

    # The same falsehood on the other door: an OPEN session is one whose owner
    # may still be appending, so "the run was interrupted" is a guess here too.
    it "claims no interruption when resuming a session that is still open" do
      write_session("20260106T000000-1.ndjson", [open_header] + turn_records(torn))

      block = resume.call(selector: "20260106", profile: untyped).timeline.head.content.first

      expect(block["content"]).not_to match(/interrupt/i)
      expect(block["content"]).to match(/no result/i)
    end

    # The tear's own shape: it leaves the file OPEN, so the resume salvages
    # first and repairs second. Both must land.
    it "repairs a torn head in an OPEN (crashed) session too, after salvage" do
      write_session("20260104T000000-1.ndjson", [open_header] + turn_records(torn))

      result = resume.call(selector: "20260104", profile: untyped)

      expect(result.open?).to be(true)
      expect(result.timeline.head.content.first).to include("tool_use_id" => "tu_1")
      expect(Lain::Context::Conversation.new(rendered(result.timeline))).to be_valid
    end

    it "counts the unanswered tool calls in the notice, in the singular for one" do
      expect(resume.call(selector: "20260101", profile: untyped).notices.join).to include("for 1 tool call;")

      two = Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                              .commit(role: :user, content: text("echo hi"))
                              .commit(role: :assistant, content: [tool_use("tu_1"), tool_use("tu_2")])
      write_closed("20260107T000000-1.ndjson", two)

      expect(resume.call(selector: "20260107", profile: untyped).notices.join).to include("for 2 tool calls;")
    end

    it "leaves the journal file's records byte-identical" do
      before_bytes = File.binread(path)

      resume.call(profile: untyped)

      expect(File.binread(path)).to eq(before_bytes)
    end

    # The chained header is a claim about the PRIOR FILE, so it must name the
    # digest that file recorded -- never the projected turn, which no journal
    # has ever held. Getting this wrong is silent: the new session writes
    # fine and only refuses as Corrupt when IT is later resumed.
    it "chains the new journal to the recorded head, never to the projected turn" do
      result = resume.call(profile: untyped)

      expect(result.resumed_from).to eq("file" => File.basename(path), "head" => torn.head_digest)
      expect(result.written).to eq(torn.to_a.map(&:digest))
    end

    # The projection is the new session's own commit, so the new record is
    # where it lands -- and the whole chain must still reload as one verified
    # conversation across the two files.
    it "journals the projected turn into the NEW record, and the chain reloads" do
      result = resume.call(profile: untyped)
      journal_io = StringIO.new
      chronicle = Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io: journal_io))
      chronicle.start(context: recorded_context, toolset:, resumed: result, sections: SessionSections.complete)
      chronicle.catch_up(result.timeline)

      new_records = journal_records(journal_io)
      expect(new_records.select { |record| record["type"] == "turn" }.map { |record| record["digest"] })
        .to eq([result.timeline.head_digest])

      resolver = ->(basename) { basename == result.file ? File.foreach(path) : nil }
      loaded = Lain::Bench::Session::Loader.new(new_records, resolve: resolver)
      expect(loaded.timeline.to_a.map(&:digest)).to eq(result.timeline.to_a.map(&:digest))
    end

    # The one shape the projection cannot answer: {Tool::ResultBlock}'s gate 4
    # refuses to build a block that names no tool_use, and nothing projected
    # would make that chain valid. So the door still refuses -- this is the
    # backstop, now stated by {Resume::MidTool} from {Resume#cancellation}'s
    # rescue arm rather than by a gate that re-asks what that arm already knows.
    it "still refuses namedly when a stranded tool_use carries no pairable id" do
      anonymous = Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                                    .commit(role: :user, content: text("echo hi"))
                                    .commit(role: :assistant,
                                            content: [{ "type" => "tool_use", "name" => "echo", "input" => {} }])
      write_closed("20260102T000000-1.ndjson", anonymous)

      expect { resume.call(selector: "20260102", profile: untyped) }.to raise_error(described_class::Refusal) do |error|
        expect(error.message).to include("20260102T000000-1.ndjson", "tool")
        # The real reason, not the old one: projecting a result falsifies
        # nothing, so "fabricating results would falsify the record" is now
        # false at the only door that reaches this.
        expect(error.message).to match(/names no tool_use id|nothing can answer/i)
        expect(error.message).not_to match(/falsify|re-ask/i)
      end
    end

    # A journal whose orphan already has user text committed on top of it is
    # damaged history, not a torn head: answering it would mean rewriting a
    # turn the file recorded. The door refuses rather than heals, and says
    # WHERE, so the human can fork at that turn -- where the repair applies.
    context "with user text committed on top of an unanswered tool_use" do
      let(:buried) do
        torn.commit(role: :user, content: text("never mind"))
            .commit(role: :assistant, content: text("ok"))
      end

      before { write_closed("20260104T000000-1.ndjson", buried) }

      it "refuses at both doors, naming the orphan's position and digest" do
        orphan = buried.to_a[1]

        [-> { resume.call(selector: "20260104", profile: untyped) },
         lambda {
           resume.fork(selector: "20260104@#{digest_prefix(buried.head_digest)}", profile: untyped)
         }].each do |door|
          expect(&door).to raise_error(described_class::Refusal) do |error|
            expect(error.message).to include("20260104T000000-1.ndjson", "turn 2 of 4", digest_prefix(orphan.digest))
            expect(error.message).to include("tu_1")
          end
        end
      end

      it "names a fork at the orphan itself, which the repair can answer" do
        refusal = begin
          resume.call(selector: "20260104", profile: untyped)
        rescue described_class::Refusal => e
          e
        end

        expect(refusal.message).to include("--fork 20260104T000000-1.ndjson@#{digest_prefix(buried.to_a[1].digest)}")
      end

      it "says turn in the singular when that fork drops one" do
        one_later = torn.commit(role: :user, content: text("never mind"))
        write_closed("20260105T000000-1.ndjson", one_later)

        expect { resume.call(selector: "20260105", profile: untyped) }
          .to raise_error(described_class::Refusal, /drops the 1 turn recorded after it/)
      end

      it "says how many recorded turns that fork leaves behind" do
        expect { resume.call(selector: "20260104", profile: untyped) }
          .to raise_error(described_class::Refusal, /drops the 2 turns recorded after it/)
      end

      it "forks below the damage without refusing" do
        forked = resume.fork(selector: "20260104@#{digest_prefix(buried.to_a[1].digest)}", profile: untyped)

        expect(Lain::Context::Conversation.new(rendered(forked.timeline))).to be_valid
      end
    end

    # A repair that silently changes what the model sees, with no word to the
    # operator, is the invisible mutation the Journal doctrine exists against.
    # Open decision 5 defers the retry AFFORDANCE; disclosure is not that.
    it "tells the human the session was repaired, not only the model" do
      result = resume.call(profile: untyped)

      expect(result).to be_repaired
      expect(result.notices).to include(a_string_matching(/cancel/i))
    end

    it "projects an untorn session exactly as before: no cancellation result appears" do
      settled = chain("first", "ack", "second")
      write_closed("20260103T000000-1.ndjson", settled)

      result = resume.call(selector: "20260103", profile: untyped)

      expect(result.timeline.to_a.map(&:digest)).to eq(settled.to_a.map(&:digest))
      expect(result.timeline.head.content.map { |block| block["type"] }).to eq(["text"])
      expect(result).not_to be_repaired
      expect(result.notices).to be_empty
    end
  end

  # Once the projection repair landed, this refusal fires for exactly ONE
  # shape -- a stranded tool_use naming no id, which {Tool::ResultBlock}'s
  # gate 4 will not pair a result with -- and what it says is the whole of
  # what a human gets. Two things were wrong with what it said. It hardcoded
  # "cannot resume" at a door the user may well have opened with `--fork`,
  # and it sent them to "re-ask the question in a new session", which throws
  # the chain away.
  #
  # The remedy has to be one reachable FROM HERE, which is what rules
  # `/rewind` out even though it can already decline a torn turn:
  # {Lain::CLI::Command::Rewind#call} reads `env.timeline` and `env.agent` --
  # a live REPL -- and this fires while a session is still being loaded, before
  # one exists. `--fork` is reachable, because {Resume#fork} checks out first
  # and refuses second.
  describe "the torn-head refusal names its own door and a reachable remedy (T5)" do
    def prefix_for(digest) = digest.delete_prefix("blake3:")[0, 12]

    # The one shape the projection cannot answer.
    let(:unpairable) do
      Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                        .commit(role: :user, content: text("echo hi"))
                        .commit(role: :assistant,
                                content: [{ "type" => "tool_use", "name" => "echo", "input" => {} }])
    end

    let(:file) { "20260101T000000-1.ndjson" }

    before { write_closed(file, unpairable) }

    def raised
      yield
      raise "expected a Refusal, none was raised"
    rescue described_class::Refusal => e
      e
    end

    # BOTH doors, driven for real. The card is that they say different things,
    # so nothing here may assert against one of them alone.
    def refusals
      { "resume" => raised { resume.call(profile: untyped) },
        "fork" => raised do
          resume.fork(selector: "20260101@#{prefix_for(unpairable.head_digest)}", profile: untyped)
        end }
    end

    it "says resume at the resume door" do
      expect(refusals["resume"].message).to start_with("cannot resume #{file}:")
    end

    it "says fork at the fork door" do
      expect(refusals["fork"].message).to start_with("cannot fork #{file}:")
    end

    it "gives both doors the same reason, in the same words" do
      resumed, forked = refusals.values_at("resume", "fork").map(&:message)

      expect(forked.delete_prefix("cannot fork")).to eq(resumed.delete_prefix("cannot resume"))
      expect(resumed).to include("awaiting tool results")
    end

    it "names forking at an earlier settled turn, at both doors" do
      refusals.each_value do |refusal|
        expect(refusal.message).to include("lain chat --fork", file).and include("earlier").and include("settled")
      end
    end

    # The defect this card exists to fix: a remedy the human cannot reach.
    # Every command that needs a live REPL is a slash command, so "names no
    # slash command" is the mechanical form of the AC -- and `/rewind`, the
    # tempting one, is named explicitly so a later edit cannot re-add it.
    #
    # The lookbehind covers this codebase's own way of writing one. An earlier
    # spelling anchored on whitespace, which reads a bare `/sessions` but not
    # the BACKTICKED `/sessions` every doc comment here uses -- so the guard
    # would have watched a form nobody writes. It excludes `\w` and `.` so a
    # path (`lib/lain`) and a filename are not slash commands; it must NOT
    # exclude the backtick, or it re-opens the very leak it closes.
    it "names no command that needs a live session" do
      refusals.each_value do |refusal|
        expect(refusal.message).not_to match(/rewind/i)
        expect(refusal.message).not_to match(%r{(?<![\w.])/[a-z]+}i)
      end
    end

    it "is a Lain::Error at both doors, so the exe maps it to a message rather than a backtrace" do
      refusals.each_value { |refusal| expect(refusal).to be_a(Lain::Error) }
    end

    # `Lain::Error` is only half the AC: the PROCESS status and whether a frame
    # is printed are Thor's decisions, downstream of exe/lain's
    # `rescue Lain::Error => e; raise Thor::Error, e.message`. A throwaway Thor
    # carrying exactly that line is the smallest thing that can be asked.
    #
    # NO `debug: true` here, deliberately -- debug re-raises and the exit
    # status IS the assertion -- so the SystemExit is caught by {#catch_exit}
    # rather than left to escape. RSpec does not rescue SystemExit inside an
    # example, and a truncated run reports what had already passed as a pass.
    it "exits non-zero at both doors, printing the message and no backtrace frame" do
      refusals.each do |door, refusal|
        status, printed = exe_exit { raise refusal }

        expect(status).to be_positive, "the #{door} door exited #{status.inspect}"
        expect(printed).to include(refusal.message)
        expect(printed).not_to match(/\.rb:\d+:in|^\s+from /)
      end
    end

    def exe_exit(&door)
      captured = StringIO.new
      status = with_stderr(captured) { catch_exit { thor_door(door).start(["door"]) } }
      [status, captured.string]
    end

    def with_stderr(io)
      original = $stderr
      $stderr = io
      yield
    ensure
      $stderr = original
    end

    def catch_exit
      yield
      nil
    rescue SystemExit => e
      e.status
    end

    def thor_door(door)
      Class.new(Thor) do
        def self.exit_on_failure? = true

        desc "door", "the door under test"
        define_method(:door) do
          door.call
        rescue Lain::Error => e
          raise Thor::Error, e.message
        end
      end
    end
  end

  # The spawn-boundary defect, at the door a user actually walks through. A
  # session that spawned writes its child's turns as `child_turn` records and
  # the lineage message that cites them as a `message` record -- and the
  # parent's OWN next turn cites that message back, so the flat records and the
  # render chain cite each other across the spawn boundary. Neither pass can run
  # first, which stranded every spawned session from both `--fork` and
  # `--resume`; the Loader's fixpoint is what re-opens them.
  describe "a session that spawned a subagent" do
    let(:spawn_store) { Lain::Dag::Factory.store }
    let(:parent) { Lain::Dag::Factory.timeline(store: spawn_store).commit(role: :user, content: text("spawn a helper")) }
    let(:child) { Lain::Dag::Factory.timeline(store: spawn_store).commit(role: :user, content: text("helper brief")) }

    let(:lineage) do
      Lain::EventLog::ChainWriter.new.put(parent, kind: :message, from: "child", to: "agent",
                                                  causal_parents: [child.head_digest, parent.head_digest],
                                                  body: { "summary" => "helper finished" })
    end

    let(:continued) do
      parent.commit(role: :assistant, content: text("helper finished"), causal_parents: [lineage.digest])
    end

    before do
      write_session("20260101T000000-1.ndjson",
                    [open_header, Lain::SessionRecord.turn(parent.head),
                     Lain::Telemetry::ChildTurn.from_event(child.head).to_journal,
                     Lain::Telemetry::Message.from_event(lineage).to_journal,
                     Lain::SessionRecord.turn(continued.head),
                     closed_record(continued.head_digest)])
    end

    it "resumes onto the parent's own recorded head" do
      result = resume.call(profile: untyped)

      expect(result.timeline.to_a.map(&:digest)).to eq(continued.to_a.map(&:digest))
      expect(result.open?).to be(false)
    end

    it "forks at that same head" do
      forked = resume.fork(selector: "20260101@#{continued.head_digest.delete_prefix("blake3:")[0, 12]}",
                           profile: untyped)

      expect(forked.timeline.head_digest).to eq(continued.head_digest)
      expect(forked.resumed_from).to eq("file" => "20260101T000000-1.ndjson", "head" => continued.head_digest)
    end
  end

  describe "sessions filed under the project root or under the working directory" do
    around do |example|
      @root = File.join(File.realpath(@state_home), "project")
      @sub = File.join(@root, "sub")
      FileUtils.mkdir_p([File.join(@root, ".lain"), @sub])
      with_env("HOME" => File.realpath(@state_home)) { example.run }
    end

    def file_under(dir, name, timeline)
      write_session_file(File.join(paths.sessions_dir(project: paths.project_hash(dir)), name),
                         header: open_header, timeline:)
    end

    it "finds the root's newest session from a subdirectory" do
      path = file_under(@root, "20260101T000000-1.ndjson", chain("one", "two"))

      expect(Dir.chdir(@sub) { resume.locate("") }).to eq(path)
    end

    def split_chain(parent_dir:, child_dir:)
      parent = chain("one", "two")
      file_under(parent_dir, "20260101T000000-1.ndjson", parent)
      chained = open_header(resumed_from: { "file" => "20260101T000000-1.ndjson", "head" => parent.head_digest })
      closed = Lain::Telemetry::SessionClosed.new(head: parent.head_digest, reason: :exit).to_journal
      child = File.join(paths.sessions_dir(project: paths.project_hash(child_dir)), "20260102T000000-1.ndjson")
      File.write(child, "#{[chained, closed].map { |record| JSON.generate(record) }.join("\n")}\n")
      parent
    end

    it "resumes a chain whose parent is filed in the other directory" do
      parent = split_chain(parent_dir: @sub, child_dir: @root)

      result = Dir.chdir(@sub) { resume.call(selector: "20260102", profile: untyped) }

      expect(result.timeline.head_digest).to eq(parent.head_digest)
    end

    it "resumes that chain from the root, where the parent's directory is not among the two" do
      parent = split_chain(parent_dir: @sub, child_dir: @root)

      result = Dir.chdir(@root) { resume.call(selector: "20260102", profile: untyped) }

      expect(result.timeline.head_digest).to eq(parent.head_digest)
    end

    it "resumes a root-filed chat whose parent is filed under the directory it was started from" do
      elsewhere = File.join(File.realpath(@state_home), "elsewhere").tap { |dir| FileUtils.mkdir_p(dir) }
      parent = split_chain(parent_dir: elsewhere, child_dir: @root)
      project = instance_double(Lain::Project, root: @root)

      result = Dir.chdir(elsewhere) do
        described_class.new(paths:, project:).call(selector: "20260102", profile: untyped)
      end

      expect(result.timeline.head_digest).to eq(parent.head_digest)
    end
  end
end
