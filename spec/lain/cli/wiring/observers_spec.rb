# frozen_string_literal: true

require "fileutils"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe Lain::CLI::Wiring::Observers do
  around do |example|
    Dir.mktmpdir("wiring-observers") do |state|
      @real = File.realpath(state)
      @state = File.join(@real, "linked").tap { File.symlink(File.join(@real, "state"), _1) }
      FileUtils.mkdir_p(File.join(@real, "state"))
      example.run
    end
  end

  let(:paths) { Lain::Paths.new(env: { "XDG_STATE_HOME" => @state, "HOME" => @real }) }
  let(:project) { instance_double(Lain::Project, root: Dir.pwd) }
  let(:journal) { Lain::Journal.new(io: StringIO.new) }
  let(:chronicle) { Lain::CLI::Chronicle.new(journal:) }
  let(:file) { File.join(@real, "cat").tap { |path| File.write(path, "") } }
  let(:arms) { Lain::CLI::Arms::OFF }

  def resumed(name)
    Lain::CLI::Resume::Result.new(file: name, timeline: Lain::Dag::Factory.timeline(head_digest: nil, store: Lain::Dag::Factory.store),
                                  session: Lain::Session.new, open: false, notices: [],
                                  recorder: Lain::Memory::Recorder.new(index: Lain::Memory::Index.empty))
  end

  # A lineage that starts after every file here, so only a write record can
  # make one fresh.
  def lineage(name)
    header = { "ts" => "2099-01-01T00:00:00.000000Z", "type" => "session" }
    File.write(File.join(paths.sessions_dir, name), "#{JSON.generate(header)}\n")
    resumed(name)
  end

  it "folds the write records the session's journal writes into the lineage's Fresh" do
    observers = described_class.register(chronicle:, paths:, project:, resumed: lineage("first.ndjson"), arms:)

    expect(observers.fresh.fresh?(file)).to be(false)
    journal << Lain::Telemetry::FileWritten.from_stat(File.stat(file), path: file, tool_use_id: "tu_1")
    expect(observers.fresh.fresh?(file)).to be(true)
  end

  describe "the marks of each lineage" do
    def masked(id) = Lain::Telemetry::SourceMasked.new(tool_use_id: id, kind: :file, key: "/repo/.env", regions: 1)

    it "holds none before a record is written" do
      observers = described_class.register(chronicle:, paths:, project:, resumed: nil, arms:)

      expect(observers.marks.for(Lain::Tripwire::Marks::MAIN)).to be_empty
    end

    it "marks the main lineage by the moment a masked read is written" do
      observers = described_class.register(chronicle:, paths:, project:, resumed: nil, arms:)

      chronicle.durable_journal << masked("tu_1")

      expect(observers.marks.for(Lain::Tripwire::Marks::MAIN).keys).to eq([:touched_secret])
    end

    it "does not mark a read of what lain keeps in the state home its paths name" do
      observers = described_class.register(chronicle:, paths:, project:, resumed: nil, arms:)
      kept = Lain::Telemetry::SourceMasked.new(tool_use_id: "tu_1", kind: :file, regions: 1,
                                               key: File.join(paths.state_home, "sessions", "p", "s.ndjson"))

      chronicle.durable_journal << kept

      expect(observers.marks.for(Lain::Tripwire::Marks::MAIN)).to be_empty
    end

    describe "a record that names a path, as the writers journal it" do
      let(:real_state) { File.join(@real, "state", "lain") }
      let(:outside) { File.join(@real, "outside", ".env") }

      def record_of(kind, path)
        Lain::Telemetry.const_get(kind).then do |type|
          case kind
          when "SourceMasked" then type.new(tool_use_id: "t", kind: :file, key: path, regions: 1)
          when "SearchRedacted" then type.new(tool_use_id: "t", path:, regions: 1, released: 0)
          when "ReadReleased" then type.new(tool_use_id: "t", path:, regions: 1, requester: "agent", surface: "spec")
          else type.new(tool_use_id: "t", tool: "read_file", path:, reason: "protected")
          end
        end
      end

      def live(record)
        observers = described_class.register(chronicle:, paths:, project:, resumed: nil, arms:)
        chronicle.durable_journal << record
        observers.marks.for(Lain::Tripwire::Marks::MAIN).keys
      end

      def resumed_from(record)
        stamp = { "ts" => "2099-01-01T00:00:00.000000Z" }
        lines = [{ "type" => "session" }, record.to_journal].map { JSON.generate(stamp.merge(_1)) }
        File.write(File.join(paths.filing_dir(root: project.root), "a.ndjson"), "#{lines.join("\n")}\n")
        described_class.register(chronicle:, paths:, project:, resumed: resumed("a.ndjson"), arms:)
                       .marks.for(Lain::Tripwire::Marks::MAIN).keys
      end

      %w[SourceMasked SearchRedacted ReadReleased ReadRefused].each do |kind|
        it "marks a #{kind} for a path outside the exempt directories, live and resumed alike" do
          record = record_of(kind, outside)

          expect([live(record), resumed_from(record)]).to eq([[:touched_secret], [:touched_secret]])
        end

        it "leaves a #{kind} in lain's own directory unmarked in either spelling of its home, live and resumed" do
          [File.join(paths.state_home, "epics", "p.md"), File.join(real_state, "epics", "p.md")].each do |path|
            record = record_of(kind, path)

            expect([live(record), resumed_from(record)]).to eq([[], []])
          end
        end
      end
    end

    it "hands each call what set its marks: the record's kind, its subject and when it was written" do
      observers = described_class.register(chronicle:, paths:, project:, resumed: nil, arms:,
                                           clock: -> { 1_800_000_000.0 })
      chronicle.durable_journal << masked("tu_1")

      expect(observers.call_sources.marks_for(Lain::CallContext::Origin::MAIN))
        .to eq(touched_secret: Lain::Tripwire::Marks::Held.new(kind: "source_masked", subject: "/repo/.env",
                                                               at: "2027-01-15T08:00:00.000000Z"))
    end

    it "hands a later call the marks written since an earlier one asked" do
      observers = described_class.register(chronicle:, paths:, project:, resumed: nil, arms:)
      origin = Lain::CallContext::Origin::MAIN
      before = observers.call_sources.marks_for(origin)
      chronicle.durable_journal << masked("tu_1")

      expect([before, observers.call_sources.marks_for(origin).keys]).to eq([{}, [:touched_secret]])
    end
  end

  describe "the marks a resumed chain held" do
    let(:main) { Lain::Tripwire::Marks::MAIN }
    let(:io) { StringIO.new }
    let(:chronicle) { Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io:)) }
    let(:masked) do
      { "type" => "source_masked", "tool_use_id" => "tu_1", "kind" => "file", "key" => "/repo/.env", "regions" => 1,
        "released" => 0, "arms" => [] }
    end

    def filed(name, *records, from: nil, torn: false)
      stamp = { "ts" => "2099-01-01T00:00:00.000000Z" }
      header = { "type" => "session" }
      header["resumed_from"] = { "file" => from, "head" => "blake3:#{"0" * 64}" } if from
      lines = [header, *records].map { |record| JSON.generate(stamp.merge(record)) }
      lines.insert(1, '{"type":"tool_called","tool_use') if torn
      File.write(File.join(paths.filing_dir(root: project.root), name), "#{lines.join("\n")}\n")
    end

    def register(name) = described_class.register(chronicle:, paths:, project:, resumed: resumed(name), arms:)

    def degraded = journal_records(io, "capability_degraded").select { _1["capability"] == "marks" }

    it "are held again with the time their record was written, and leave lain's own state unmarked" do
      kept = masked.merge("key" => File.join(paths.state_home, "epics", "e", "plan.md"))
      filed("a.ndjson", masked, kept)

      expect(register("a.ndjson").call_sources.marks_for(Lain::CallContext::Origin::MAIN))
        .to eq(touched_secret: Lain::Tripwire::Marks::Held.new(kind: "source_masked", subject: "/repo/.env",
                                                               at: "2099-01-01T00:00:00.000000Z"))
    end

    it "are held again, so a resumed chat still knows a secret was read" do
      filed("a.ndjson", masked)

      expect(register("a.ndjson").marks.for(main).keys).to eq([:touched_secret])
    end

    it "are held from an older file of the chain, not only the newest" do
      filed("a.ndjson", masked)
      filed("b.ndjson", from: "a.ndjson")

      expect(register("b.ndjson").marks.for(main).keys).to eq([:touched_secret])
    end

    it "are read past a torn line, which the journal's own reading skips, with no fault" do
      filed("a.ndjson", masked, torn: true)

      expect([register("a.ndjson").marks.for(main).keys, degraded]).to eq([[:touched_secret], []])
    end

    it "keep the record that set a mark in the chain before one written since" do
      filed("a.ndjson", masked)
      observers = register("a.ndjson")
      chronicle.durable_journal << Lain::Telemetry::SourceMasked.new(tool_use_id: "tu_2", kind: :file,
                                                                     key: "/repo/.key", regions: 1)

      expect(observers.marks.for(main).fetch(:touched_secret).key).to eq("/repo/.env")
    end

    it "are all held when the chain cannot be read, and the fault is journaled" do
      observers = register("missing.ndjson")

      expect([observers.marks.for(main).keys, journal_records(io, "capability_degraded").map { _1["capability"] }])
        .to eq([[:touched_secret], %w[seen_hosts marks]])
    end
  end

  describe Lain::CLI::Wiring::Observers::Marked do
    let(:main) { Lain::Tripwire::Marks::MAIN }
    let(:told) { [] }
    let(:read) do
      { "type" => "source_masked", "tool_use_id" => "tu_1", "kind" => "file", "key" => "/repo/.env", "regions" => 1 }
    end

    it "folds a record told as a hash" do
      marked = described_class.new

      marked << read

      expect(marked.held(main).keys).to eq([:touched_secret])
    end

    it "names the file and line of a chain it cannot read, and says every lineage is marked and leaves will park" do
      marked = described_class.new(history: described_class::History.new(["/no/such/a.ndjson"]), journal: told)

      expect([marked.held(main).keys, told.sole.provider]).to match([[:touched_secret], %r{/no/such/a\.ndjson.*park}])
    end

    it "takes a journal write while the chain is still being read" do
      entered = Queue.new
      release = Queue.new
      marked = described_class.new(history: -> { (entered << :in) && release.pop && Lain::Tripwire::Marks.unit })
      reader = Thread.new { marked.held(main) }
      entered.pop
      writer = Thread.new { marked << read }

      expect(writer.join(10)).to be_truthy
      release << :go
      reader.join(10)
      expect(marked.held(main).keys).to eq([:touched_secret])
    end
  end

  describe "the grants and marks a call is read with" do
    let(:main) { Lain::CallContext::Origin::MAIN }
    let(:researcher) { Lain::Requester.new(name: "researcher") }
    let(:child) { Lain::CallContext::Origin.child(requester: researcher, task: "t", spawn: "kid") }
    let(:sibling) { Lain::CallContext::Origin.child(requester: Lain::Requester.new(name: "writer"), task: "t", spawn: "sib") }
    let(:declared) { [] }
    let(:store) { Lain::Sandbox::Grants.for(root: project.root, paths:, declared:) }
    let(:observers) do
      build = Struct.new(:sandbox_grants).new(store)
      described_class.register(chronicle:, paths:, project:, resumed: nil, arms:, build: -> { build })
    end

    def started(id, spawn)
      Lain::Telemetry::ToolCalled.new(tool_use_id: id, tool: "read_file", summary: "x", phase: "start", outcome: nil,
                                      seconds: nil, who: "kid", spawn:)
    end

    def masked(id) = Lain::Telemetry::SourceMasked.new(tool_use_id: id, kind: :file, key: "/repo/.env", regions: 1)

    def marks(origin) = observers.call_sources.marks_for(origin).keys.to_set

    def grants(origin) = observers.call_sources.grants_for(origin)

    it "are the marks of the lineage the origin names, so a child reads its own and not its parent's or a sibling's" do
      observers
      [started("c1", "kid"), masked("c1")].each { chronicle.durable_journal << _1 }

      expect([marks(child), marks(main), marks(sibling)]).to eq([Set[:touched_secret], Set[], Set[]])
    end

    it "are the grants the origin's requester holds, so a child's grant shows for no one else" do
      store.grant(kind: :device, subject: "/dev/dri", requester: researcher, by: "human")

      expect([grants(child), grants(main), grants(sibling)]).to eq([["device:/dev/dri"], [], []])
    end

    it "are none from an observer that was given no toolset build" do
      fresh = Lain::Shell::Executable::Fresh.unknown(Lain::Error.new("none"), journal: Lain::Channel::Null.instance)

      expect(described_class.new(fresh:).call_sources.grants_for(main)).to eq([])
    end

    it "include the grants the config declares, for every requester" do
      declared << Lain::Config::Grants::Row.new(kind: :host, subject: "crates.io", source: "config")

      expect([grants(main), grants(child)]).to eq([["host:crates.io"]] * 2)
    end

    it "are none for a grants store that cannot be read, rather than a raise" do
      dir = store.dirs.last
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, Lain::Sandbox::Grants::FILE), "not a record\n")

      expect(grants(main)).to eq([])
    end
  end

  describe "a command that touched a file that runs later as the human" do
    def leave(told)
      Lain::Telemetry::LeaveRequested.new(tool_use_id: "tu_1", kind: :host_run_write, subject: ".envrc", refused: true,
                                          told:)
    end

    it "says what the model was told, the moment its record is written" do
      said = []
      described_class.register(chronicle:, paths:, project:, resumed: nil, arms:, say: said.method(:<<))

      chronicle.durable_journal << leave("a write to .envrc was refused")
      chronicle.durable_journal << leave("")

      expect(said).to eq(["a write to .envrc was refused"])
    end
  end

  # A resume folds what the sandbox made only if the record reached the session's own journal.
  describe "a config the sandbox vetted" do
    it "reaches the lease that holds it, through the observers the chat registers" do
      lease = File.join(@real, "lease").tap { FileUtils.mkdir_p(File.join(_1, ".git")) }
      config = File.join(lease, ".git", "config").tap { File.write(_1, "[core]\n") }
      worker_env = Lain::WorkerEnv.new(cwd: lease, env: {}, checkout: lease)
      fresh = Lain::CLI::ToolGuard::LEASES.for(worker_env)
      described_class.register(chronicle:, paths:, project:, resumed: nil, arms:)
      journal << Lain::Telemetry::ConfigVetted.new(path: config,
                                                   ctime: Lain::Shell::Executable::Fresh.nanoseconds(File.lstat(config).ctime))

      expect(fresh.vetted?(config)).to be(true)
    end
  end

  describe "an entry the sandbox makes" do
    # The crate is made a coarse tick before the lineage starts, so making its target/ is quiet.
    def made_records(resumed)
      crate = File.join(@real, "crate").tap { FileUtils.mkdir_p(_1) }
      sleep 0.05
      io = StringIO.new
      durable = Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io:))
      observers = described_class.register(chronicle: durable, paths:, project:, resumed:, arms:)
      observers.fresh.making(File.join(crate, "target")) { Dir.mkdir(_1) }
      entries_made(io.string)
    end

    def entries_made(journaled) = journaled.lines.map { JSON.parse(_1) }.select { _1["type"] == "entry_made" }

    it "lands in the chronicle's journal for a resumed chat" do
      expect(made_records(lineage("first.ndjson")).map { _1["entry"] }).to eq(["target"])
    end

    it "lands in the chronicle's journal for a fresh chat" do
      expect(made_records(nil).map { _1["entry"] }).to eq(["target"])
    end
  end

  describe "a chat started from another directory with --root" do
    let(:root) { File.realpath(FileUtils.mkdir_p(File.join(@real, "project")).first) }
    let(:elsewhere) { File.realpath(FileUtils.mkdir_p(File.join(@real, "elsewhere")).first) }
    let(:chat) { instance_double(Lain::Project, root:) }

    def file_session(dir, name, resumed_from: nil)
      header = { "ts" => "2099-01-01T00:00:00.000000Z", "type" => "session" }
      header["resumed_from"] = { "file" => resumed_from, "head" => "blake3:#{"0" * 64}" } if resumed_from
      File.write(File.join(dir, name), "#{JSON.generate(header)}\n")
    end

    it "walks a resumed session filed under the root, with no journal_error" do
      file_session(paths.filing_dir(root:), "first.ndjson")
      file_session(paths.sessions_dir(project: paths.project_hash(elsewhere)), "first.ndjson",
                   resumed_from: "gone.ndjson")
      io = StringIO.new
      chronicle = Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io:))

      Dir.chdir(elsewhere) do
        described_class.register(chronicle:, paths:, project: chat, resumed: resumed("first.ndjson"), arms:)
      end

      expect(journal_records(io)).to be_empty
    end

    it "walks a chain whose parent is filed under the directory it was started in" do
      file_session(paths.sessions_dir(project: paths.project_hash(elsewhere)), "first.ndjson")
      file_session(paths.filing_dir(root:), "second.ndjson", resumed_from: "first.ndjson")
      io = StringIO.new
      chronicle = Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io:))

      Dir.chdir(elsewhere) do
        described_class.register(chronicle:, paths:, project: chat, resumed: resumed("second.ndjson"), arms:)
      end

      expect(journal_records(io)).to be_empty
    end
  end

  it "answers every path fresh when the resumed chain cannot be walked, and records why" do
    io = StringIO.new
    chronicle = Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io:))
    observers = described_class.register(chronicle:, paths:, project:, resumed: resumed("missing.ndjson"), arms:)

    expect(observers.fresh.fresh?(file)).to be(true)
    expect(journal_records(io))
      .to contain_exactly(include("type" => "journal_error", "observer" => Lain::Shell::Executable::Fresh.name),
                          include("type" => "capability_degraded", "capability" => "seen_hosts"))
  end

  describe "the tripwire ledger" do
    let(:io) { StringIO.new }
    let(:chronicle) { Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io:)) }

    def tripwires_after_a_remembered_deny(arms)
      described_class.register(chronicle:, paths:, project:, resumed: nil, arms:)
      chronicle.durable_journal << { "type" => "escalation", "tool" => "bash", "tool_use_id" => "tu_1",
                                     "requester" => "agent", "verdict" => "deny", "rung" => "remembered",
                                     "reason" => "", "final" => false }
      journal_records(io).select { _1["type"] == "tripwire" }
    end

    it "folds the session's journal into a ledger under --tripwire observe" do
      expect(tripwires_after_a_remembered_deny(Lain::CLI::Arms::OFF.with(tripwire: :observe)).sole)
        .to include("requester" => "agent", "signal" => "remembered_reask")
    end

    it "windows the score over the times it receives the records at, read from its clock" do
      times = [0.0, 0.0, Lain::Tripwire::Ledger::WINDOW + 1.0, Lain::Tripwire::Ledger::WINDOW + 1.0].each
      described_class.register(chronicle:, paths:, project:, resumed: nil, clock: -> { times.next },
                               arms: Lain::CLI::Arms::OFF.with(tripwire: :observe))
      %w[tu_1 tu_2].each do |id|
        chronicle.durable_journal << { "type" => "escalation", "tool" => "bash", "tool_use_id" => id,
                                       "requester" => "agent", "verdict" => "allow", "rung" => "rules",
                                       "reason" => "", "final" => false }
        chronicle.durable_journal << {
          "type" => "exec_record", "tool_use_id" => id, "profile" => "reader",
          "execs" => [{ "path" => "/elsewhere/lain-fence", "argv0" => "lain-fence", "rc" => 0 }],
          "refusals" => [{ "path" => "/work/planted", "errno" => "EACCES" }], "fd_execs" => [],
          "truncated" => false, "incomplete" => false, "connects" => []
        }
      end

      expect(journal_records(io).select { _1["type"] == "tripwire" }.map { _1["score"] }).to eq([10, 10])
    end

    it "counts nothing for a refused exec of the mise a workspace hides, and still counts a planted one" do
      mise = File.join(@real, Lain::Confine::Profile::HOME_MISE).tap { FileUtils.mkdir_p(File.dirname(_1)) }
      File.write(mise, "")
      described_class.register(chronicle:, paths:, project:, resumed: nil,
                               arms: Lain::CLI::Arms::OFF.with(tripwire: :observe))
      [[mise, "tu_1"], ["/work/planted", "tu_2"]].each do |path, id|
        chronicle.durable_journal << { "type" => "escalation", "tool" => "bash", "tool_use_id" => id,
                                       "requester" => "agent", "verdict" => "allow", "rung" => "rules",
                                       "reason" => "", "final" => false }
        chronicle.durable_journal << {
          "type" => "exec_record", "tool_use_id" => id, "profile" => "workspace",
          "execs" => [{ "path" => "/elsewhere/lain-fence", "argv0" => "lain-fence", "rc" => 0 }],
          "refusals" => [{ "path" => path, "errno" => "EACCES" }], "fd_execs" => [],
          "truncated" => false, "incomplete" => false, "connects" => []
        }
      end

      expect(journal_records(io).select { _1["type"] == "tripwire" }.map { _1["evidence"].last["detail"] })
        .to eq([["/work/planted"]])
    end

    { "no tripwire flag" => Lain::CLI::Arms::DEFAULT, "the weakest arm set" => Lain::CLI::Arms::OFF,
      "--tripwire stop" => Lain::CLI::Arms::OFF.with(tripwire: :stop) }.each do |label, arms|
      it "attaches the ledger under #{label}" do
        expect(tripwires_after_a_remembered_deny(arms).map { _1["signal"] }).to eq(["remembered_reask"])
      end
    end

    describe "under --tripwire stop" do
      def refused_exec_by(requester)
        chronicle.durable_journal << { "type" => "escalation", "tool" => "bash", "tool_use_id" => "tu_1",
                                       "requester" => requester, "verdict" => "allow", "rung" => "rules",
                                       "reason" => "", "final" => false }
        chronicle.durable_journal << {
          "type" => "exec_record", "tool_use_id" => "tu_1", "profile" => "reader",
          "execs" => [{ "path" => "/elsewhere/lain-fence", "argv0" => "lain-fence", "rc" => 0 }],
          "refusals" => [{ "path" => "/work/planted", "errno" => "EACCES" }], "fd_execs" => [],
          "truncated" => false, "incomplete" => false, "connects" => []
        }
      end

      it "stops a subagent that crosses the hard stop on a seeded signal, and pauses main" do
        observers = described_class.register(chronicle:, paths:, project:, resumed: nil,
                                             arms: Lain::CLI::Arms::OFF.with(tripwire: :stop))
        refused_exec_by("researcher")

        expect(%w[researcher agent].map { observers.stops.standing(_1) }).to eq(%i[stopped paused])
        expect(journal_records(io).select { _1["type"] == "tripwire_stop" }.sole)
          .to include("requester" => "researcher", "signal" => "refused_exec", "outcome" => "stopped")
      end

      it "holds stops that stop no one under --tripwire observe, and journals no stop" do
        observers = described_class.register(chronicle:, paths:, project:, resumed: nil,
                                             arms: Lain::CLI::Arms::OFF.with(tripwire: :observe))
        refused_exec_by("researcher")

        expect(observers.stops).to equal(Lain::Tripwire::Stops::None)
        types = journal_records(io).map { _1["type"] }
        expect([types.include?("tripwire"), types.include?("tripwire_stop")]).to eq([true, false])
      end
    end

    # Under --no-journal --nvim the teed records land in a journal the tee opens, not in the durable one.
    it "folds the teed journal as well as the durable one" do
      tee = Lain::Journal.new(io: StringIO.new)
      allow(Lain::Journal).to receive(:open).and_return(tee)
      ledgers = []
      allow(Lain::Tripwire::Ledger).to receive(:new).and_wrap_original do |new, **kwargs|
        new.call(**kwargs).tap { |ledger| ledgers << ledger }
      end
      null = Lain::CLI::Chronicle::Null.new
      described_class.register(chronicle: null, paths:, project:, resumed: nil,
                               arms: Lain::CLI::Arms::OFF.with(tripwire: :observe))
      null.wrap_tee(Lain::Channel.new)

      tee << { "type" => "escalation", "tool" => "bash", "tool_use_id" => "tu_1", "requester" => "agent",
               "verdict" => "deny", "rung" => "remembered", "reason" => "", "final" => false }

      expect(ledgers.sole.standing("agent").score).to be_positive
    end
  end

  describe "#notices" do
    it "says once that write records could not be read when a resumed line is torn" do
      name = "torn.ndjson"
      lineage(name)
      File.write(File.join(paths.sessions_dir, name), %({"type":"file_written"\n), mode: "a")
      observers = described_class.register(chronicle:, paths:, project:, resumed: resumed(name), arms:)

      expect(observers.notices)
        .to contain_exactly(match(/could not be read.*changed this session.*resume from an intact session/))
    end

    it "says the same when the resumed chain cannot be walked" do
      observers = described_class.register(chronicle:, paths:, project:, resumed: resumed("missing.ndjson"), arms:)

      expect(observers.notices).to contain_exactly(/write records could not be read/)
    end

    it "says nothing for a clean lineage" do
      observers = described_class.register(chronicle:, paths:, project:, resumed: lineage("first.ndjson"), arms:)

      expect(observers.notices).to be_empty
    end

    it "says nothing for a fresh chat" do
      expect(described_class.register(chronicle:, paths:, project:, resumed: nil, arms:).notices).to be_empty
    end

    describe "when the bash sandbox is built" do
      def sandbox_on(runner)
        fence = File.join(@real, "lain-fence")
        FileUtils.touch(fence)
        File.chmod(0o755, fence)
        probe = Lain::Confine::Probe.new(fence:, journal: chronicle.durable_journal, runner:,
                                         ptrace_scope: -> { "0" })
        Lain::Confine::Sandbox.new(root: @real, home: @real, masks: Lain::Confine::MaskList.new(root: @real,
                                                                                                policy: -> {}),
                                   probe:, fence:, journal: chronicle.durable_journal)
                              .wrap(Lain::Exec::Local.new, requirer: "spec")
      end

      it "says once that bash runs unconfined, naming what the box lacks" do
        observers = described_class.register(chronicle:, paths:, project:, resumed: nil, arms:)
        sandbox_on(->(_argv) { ["", false] })

        expect(observers.notices).to contain_exactly(match(/lacks bwrap and landlock.*bash runs unconfined/))
      end

      it "says bash runs in the docker container, never unconfined, under --exec docker" do
        observers = described_class.register(chronicle:, paths:, project:, resumed: nil, arms:)
        chronicle.durable_journal << Lain::Telemetry::CapabilityDegraded.new(capability: :container,
                                                                             requirer: "spec", provider: "docker")

        expect(observers.notices).to eq(["bash runs in the docker container, not in the bash sandbox"])
      end

      describe "a project the workspace profile cannot seal" do
        let(:linked) do
          File.join(@real, "repo").tap do |root|
            FileUtils.mkdir_p(root)
            File.write(File.join(root, "shared-envrc"), "export X=1\n")
            File.symlink("shared-envrc", File.join(root, ".envrc"))
          end
        end
        let(:place) { instance_double(Lain::Project, root: linked) }

        def notices_under(confine)
          described_class.register(chronicle:, paths:, project: place, resumed: nil,
                                   arms: Lain::CLI::Arms::OFF.with(confine:)).notices
        end

        it "says once, under workspace, which link refuses every automatically approved call", :seam do
          expect(notices_under(:workspace)).to contain_exactly(
            include(File.join(linked, ".envrc"), "--confine reader")
          )
        end

        it "says only that bash runs unconfined when the sandbox could not be built" do
          observers = described_class.register(chronicle:, paths:, project: place, resumed: nil,
                                               arms: Lain::CLI::Arms::OFF.with(confine: :workspace))
          sandbox_on(->(_argv) { ["", false] })

          expect(observers.notices).to contain_exactly(include("bash runs unconfined"))
        end

        it "says nothing under reader, which writes nothing there" do
          expect(notices_under(:reader)).to be_empty
        end

        it "says nothing under workspace once the link is a file", :seam do
          File.unlink(File.join(linked, ".envrc"))
          File.write(File.join(linked, ".envrc"), "export X=1\n")

          expect(notices_under(:workspace)).to be_empty
        end
      end

      it "says nothing when the box offers every layer" do
        observers = described_class.register(chronicle:, paths:, project:, resumed: nil, arms:)
        sandbox_on(->(argv) { [argv.include?("--status") ? '{"abi":3,"reap":true}' : "", true] })

        expect(observers.notices).to be_empty
      end
    end
  end

  describe "the phone surface" do
    let(:said) { [] }

    def registered = described_class.register(chronicle:, paths:, project:, resumed: nil, arms:, say: said.method(:<<))

    def degraded(capability, provider)
      chronicle.durable_journal << Lain::Telemetry::CapabilityDegraded.new(capability:, requirer: "spec", provider:)
    end

    it "tells the chat when the phone surface goes off, and why, as it happens" do
      registered
      degraded(:remote_surface, "the daemon's phone relay is unavailable")

      expect(said).to eq(["phone surface off: the daemon's phone relay is unavailable"])
    end

    it "says a relay that degrades right after launch once, and not again on a second degrade" do
      registered
      degraded(:remote_surface, "no relay is configured")
      degraded(:remote_surface, "the relay hung up")

      expect(said).to eq(["phone surface off: no relay is configured"])
    end

    it "says nothing of another capability going off" do
      registered
      degraded(:sandbox, "lacks bwrap")

      expect(said).to be_empty
    end
  end

  describe "the hosts first shown in tool output" do
    let(:chronicle) { Lain::CLI::Chronicle.new(journal:) }

    def registered = described_class.register(chronicle:, paths:, project:, resumed: nil, arms:)

    def output(bytes) = Lain::Telemetry::ToolOutput.new(tool_use_id: "tu_1", stream: :stdout, bytes:)

    it "calls a host a tool_output record names foreign for the main lineage" do
      observers = registered
      chronicle.durable_journal << output("see https://paste.example/x")

      expect(observers.seen_hosts.foreign?("paste.example", lineage: Lain::Sandbox::SeenHosts::MAIN)).to be(true)
    end

    it "answers the host the human typed as not foreign" do
      observers = registered
      chronicle.durable_journal << { "type" => "turn", "role" => "user",
                                     "content" => [{ "type" => "text", "text" => "fetch from paste.example" }] }
      chronicle.durable_journal << output("see https://paste.example/x")

      expect(observers.seen_hosts.foreign?("paste.example", lineage: Lain::Sandbox::SeenHosts::MAIN)).to be(false)
    end

    it "answers an empty fold from observers built before the chat registers them" do
      expect(described_class.new(fresh: Lain::Shell::Executable::Fresh.for_lineage([], journal:)).seen_hosts)
        .to eq(Lain::Sandbox::SeenHosts.new)
    end
  end

  describe "the hosts a resumed chain showed" do
    let(:main) { Lain::Sandbox::SeenHosts::MAIN }
    let(:store) { Lain::Dag::Factory.store }
    let(:io) { StringIO.new }
    let(:chronicle) { Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io:)) }

    def committed(*contents, onto: Lain::Dag::Factory.timeline(store:))
      contents.inject(onto) { |timeline, content| timeline.commit(role: :user, content:) }
    end

    def text(body) = [{ "type" => "text", "text" => body }]

    def shows(host) = [{ "type" => "tool_result", "tool_use_id" => "tu_1", "content" => "https://#{host}/x" }]

    def turns(timeline)
      timeline.to_a.map { { "type" => "turn", "digest" => _1.digest, "role" => "user", "content" => _1.content } }
    end

    def filed(name, *records, from: nil)
      header = { "type" => "session" }
      header["resumed_from"] = { "file" => from, "head" => "blake3:#{"0" * 64}" } if from
      lines = [header, *records].map { JSON.generate({ "ts" => "2099-01-01T00:00:00.000000Z" }.merge(_1)) }
      File.write(File.join(paths.filing_dir(root: project.root), name), "#{lines.join("\n")}\n")
    end

    def continuing(name, timeline = committed) = resumed(name).with(timeline:, recorded: timeline)

    def register(resumed) = described_class.register(chronicle:, paths:, project:, resumed:, arms:)

    # Thread.start, which the examples that watch Thread.new do not see.
    def seen(observers)
      reader = Thread.start { observers.seen_hosts }.tap { _1.report_on_exception = false }
      reader.join(20) ? reader.value : raise("no answer within the bound")
    ensure
      reader&.kill
    end

    def foreign(observers, *hosts, lineage: main)
      seen(observers).then { |fold| hosts.map { fold.foreign?(_1, lineage:) } }
    end

    it "are foreign on a resume, but one the human typed in it is not" do
      timeline = committed(text("use typed.example"), shows("typed.example"), shows("shown.example"))
      filed("a.ndjson", *turns(timeline))

      expect(foreign(register(continuing("a.ndjson", timeline)), "shown.example", "typed.example")).to eq([true, false])
    end

    it "are foreign through a resume of a resume, oldest file included" do
      filed("a.ndjson", *turns(committed(shows("first.example"))))
      filed("b.ndjson", *turns(committed(shows("second.example"))), from: "a.ndjson")
      filed("c.ndjson", *turns(committed(shows("third.example"))), from: "b.ndjson")

      expect(foreign(register(continuing("c.ndjson")), "first.example", "second.example", "third.example"))
        .to all(be(true))
    end

    it "are foreign on a fork though shown after its point, and typed after it they name nothing" do
      point = committed(text("use typed.example"))
      whole = committed(shows("typed.example"), text("use late.example"), shows("late.example"), onto: point)
      filed("a.ndjson", *turns(whole))

      expect(foreign(register(continuing("a.ndjson", point)), "late.example", "typed.example")).to eq([true, false])
    end

    it "reach a child stopped before the restart and resumed after it, and not its sibling" do
      spawn = { "type" => "message", "kind" => "spawn", "from" => "root", "to" => nil, "causal_parents" => [],
                "correlation" => "root" }
      called = lambda do |id, by|
        { "type" => "tool_called", "tool_use_id" => id, "tool" => "read_file", "summary" => "x", "phase" => "start",
          "outcome" => nil, "seconds" => nil, "who" => "kid", "spawn" => by }
      end
      turn = lambda do |id, host|
        { "type" => "child_turn", "digest" => "d-#{id}", "kind" => "turn", "from" => nil, "to" => nil,
          "render_parent" => nil, "causal_parents" => [], "correlation" => "c",
          "payload" => { "role" => "user", "content" => [shows(host).first.merge("tool_use_id" => id)] } }
      end
      body = { "spawned_from" => "root", "only" => ["read_file"] }
      filed("a.ndjson", { "type" => "turn", "digest" => "root", "role" => "assistant", "content" => [] },
            spawn.merge("digest" => "sp1", "payload" => body), called.call("c1", "sp1"), turn.call("c1", "kid.example"),
            spawn.merge("digest" => "sp2", "payload" => body), called.call("c2", "sp2"),
            turn.call("c2", "sibling.example"))
      observers = register(continuing("a.ndjson"))
      chronicle.durable_journal << Lain::Telemetry::Message.new(
        digest: "sp3", kind: :spawn, from: "root", to: nil, causal_parents: [], correlation: "root",
        payload: body.merge("resumed_from" => "sp1")
      )

      expect(foreign(observers, "kid.example", "sibling.example", lineage: "sp3")).to eq([true, false])
    end

    it "cost the launch no thread" do
      filed("a.ndjson", *turns(committed(shows("x.example"))))
      allow(Thread).to receive(:new).and_call_original
      register(continuing("a.ndjson"))

      expect(Thread).not_to have_received(:new)
    end

    it "are read once a request is sent, so what the files hold after that is not" do
      filed("a.ndjson", *turns(committed(shows("x.example"))))
      observers = register(continuing("a.ndjson"))
      before = Thread.list
      chronicle.durable_journal << Lain::Telemetry::RequestSent.new(digest: "blake3:r", payload: {}, stream: true,
                                                                    extra: {})
      (Thread.list - before).each { _1.join(60) }
      File.write(File.join(paths.filing_dir(root: project.root), "a.ndjson"), "")

      expect(foreign(observers, "x.example", "nobody.example")).to eq([true, false])
    end

    it "count before what the chat itself is shown" do
      filed("a.ndjson", *turns(committed(shows("x.example"))))
      observers = register(continuing("a.ndjson"))
      chronicle.durable_journal << Lain::Telemetry::ToolOutput.new(tool_use_id: "tu_9", stream: :stdout,
                                                                   bytes: "https://x.example")

      expect(seen(observers).shown_by("x.example", lineage: main)).to eq("tu_1")
    end

    it "are every host when a line is torn, which the journal is told once" do
      filed("a.ndjson", { "type" => "x" })
      torn = File.join(paths.filing_dir(root: project.root), "a.ndjson")
      File.write(torn, %({"ts":"x","type":"tool_out\n), mode: "a")
      observers = register(continuing("a.ndjson"))
      told = Thread::Queue.new.tap { chronicle.observe(_1) }

      expect(foreign(observers, "nobody.example")).to eq([true])
      told.pop(timeout: 20)
      expect(journal_records(io).count { _1["capability"] == "seen_hosts" }).to eq(1)
    end

    { "a chain with a file gone" => "gone.ndjson", "a header whose parent is no file name" => ["x"] }
      .each do |label, from|
        it "are every host, and the launch goes on, for #{label}" do
          filed("a.ndjson", from:)

          expect(foreign(register(continuing("a.ndjson")), "nobody.example")).to eq([true])
        end
      end

    it "are every host, and the launch goes on, for a header whose parent is no object" do
      File.write(File.join(paths.filing_dir(root: project.root), "a.ndjson"), %({"type":"session","resumed_from":7}\n))

      expect(foreign(register(continuing("a.ndjson")), "nobody.example")).to eq([true])
    end

    it "are none, and start no thread, for a fresh chat" do
      allow(Thread).to receive(:new).and_call_original

      expect(seen(register(nil))).to eq(Lain::Sandbox::SeenHosts.unit)
      expect(Thread).not_to have_received(:new)
    end
  end
end
