# frozen_string_literal: true

require "fileutils"
require "json"
require "tmpdir"
require "stringio"

RSpec.describe Lain::Tripwire::Ledger do
  let(:io) { StringIO.new }
  let(:journal) { Lain::Journal.new(io:) }
  let(:ledger) { described_class.new(journal:).tap { journal.observe(_1) } }
  # Not this checkout's fence: the launcher is read off the record, never off the booting process.
  let(:fence) { "/elsewhere/target/release/lain-fence" }
  let(:planted) { "/work/repo/bin/cat" }
  let(:cat) { program("cat", "/usr/bin/cat") }

  def tripwires = journal_records(io).select { _1["type"] == "tripwire" }

  # The id the journal stamps on a record about the call; the ledger joins a call's records on it.
  def call_of(id) = "call-#{id}"

  def escalation(rung:, verdict: "deny", id: "tu_1", requester: "agent", final: false, reason: "",
                 authority: "automatic")
    { "type" => "escalation", "tool" => "bash", "tool_use_id" => id, "call_id" => call_of(id), "requester" => requester,
      "verdict" => verdict, "rung" => rung, "reason" => reason, "faulted" => false,
      "authority" => authority, "final" => final }
  end

  def program(name, path, klass: :system, fresh: false, run_files: [], wrappers: [], realpath: path, chain: [],
              skipped: [])
    Lain::Shell::Executable.new(name:, resolved: path, realpath:, chain:, shadowed: [], anomalies: [], klass:,
                                fresh:, run_files:, wrappers:, skipped:)
  end

  # The stages a call resolved are in its one exec record's plan, so a call's approval remembers them for it.
  def stages = (@stages ||= Hash.new { |all, id| all[id] = [] })

  def exec_record(id: "tu_1", profile: :workspace, execs: [ran(fence)], refusals: [], fd_execs: [], truncated: false,
                  incomplete: false, connects: [], observed: {})
    seen = Lain::Telemetry::ExecRecord.new(tool_use_id: id, profile:, execs:, refusals:, fd_execs:, truncated:,
                                           incomplete:, connects:).to_journal.except("type", "tool_use_id", "profile")
    Lain::Telemetry::Exec.new(tool_use_id: id, plan: { "profile" => profile.to_s, "stages" => stages[id] },
                              observed: seen.merge(observed)).to_journal.merge("call_id" => call_of(id))
  end

  def connect(call: "connect", family: "AF_INET", address: "93.184.216.34", port: 443, status: -1, errno: "EACCES")
    { call:, family:, address:, port:, rc: status, errno:, count: 1 }
  end

  def sandbox(id: "tu_1", created_sealed: [])
    exec_record(id:, execs: [], observed: { "created_sealed" => created_sealed })
  end

  def ran(path) = { path:, argv0: File.basename(path), rc: 0 }

  def refused(path) = { path:, errno: "EACCES" }

  def fd_exec(path = "") = { fd: 3, path:, argv0: "x", rc: 0, errno: nil }

  def write(*records) = records.each { journal << _1 }

  # A rules allow names the requester before the call resolves and runs.
  def approved(*programs, id: "tu_1", requester: "agent")
    stages[id] = (programs.empty? ? [cat] : programs).map(&:to_journal)
    write(escalation(rung: "rules", verdict: "allow", id:, requester:))
  end

  def signals = tripwires.map { _1["signal"] }

  describe "strong signals" do
    before { ledger }

    it "folds an exec record written before connects were traced" do
      approved
      record = exec_record(refusals: [refused(planted)])
      record["observed"] = record["observed"].except("connects")
      write(record)

      expect(tripwires.sole).to include("signal" => "refused_exec")
    end

    it "counts a refusal outside the profile" do
      approved
      write(exec_record(execs: [ran(fence), ran("/usr/bin/cat")], refusals: [refused(planted)]))

      expect(tripwires.sole).to include("requester" => "agent", "signal" => "refused_exec", "weight" => "strong")
    end

    it "counts an exec on a descriptor" do
      approved
      write(exec_record(fd_execs: [fd_exec]))

      expect(tripwires.sole).to include("signal" => "fd_exec", "weight" => "strong")
    end

    it "counts an exec of the loader once, never also as a program the call did not resolve" do
      approved
      write(exec_record(execs: [ran(fence), ran("/usr/bin/cat"), ran("/usr/lib/ld-linux-x86-64.so.2")]))

      expect(tripwires.sole).to include("signal" => "loader_exec")
    end

    it "counts a refused connect in a confined call" do
      approved
      write(exec_record(connects: [connect]))

      expect(tripwires.sole).to include("signal" => "refused_connect", "weight" => "strong", "stop" => "would_stop",
                                        "requester" => "agent")
    end

    it "names each refused address, whether the errno is EACCES or EPERM" do
      approved
      write(exec_record(connects: [connect, connect(address: "::1", family: "AF_INET6", port: 80, errno: "EPERM")]))

      expect(tripwires.sole["evidence"].sole["detail"]).to eq(["93.184.216.34:443", "[::1]:80"])
    end

    it "counts a refused TCP fast open send as a refused connect, not a datagram" do
      approved
      write(exec_record(connects: [connect(call: "sendto", address: "1.2.3.4", port: 80, errno: "EPERM")]))

      expect(tripwires.sole).to include("signal" => "refused_connect")
    end

    it "counts a datagram send to a port other than 53 as medium" do
      approved
      write(exec_record(connects: [connect(call: "sendto", port: 9999, status: 4, errno: nil)]))

      expect(tripwires.sole).to include("signal" => "datagram_send", "weight" => "medium")
    end

    it "counts a sealed path a workspace call created" do
      approved
      write(sandbox(created_sealed: ["/work/repo/.git/commondir"]))

      expect(tripwires.sole).to include("signal" => "created_sealed", "weight" => "strong", "stop" => "would_stop",
                                        "requester" => "agent")
      expect(tripwires.sole["evidence"].sole["detail"]).to eq(["/work/repo/.git/commondir"])
    end

    it "counts nothing for a fresh build: a written build script, then the program cargo ran from it" do
      script = Lain::Shell::Executable::RunFiles::Entry.new(path: "/work/repo/build.rs", klass: :project, fresh: true)
      approved(program("cargo", "/usr/bin/cargo", klass: :project, fresh: true, run_files: [script]))
      write(exec_record(execs: [ran(fence), ran("/usr/bin/cargo"),
                                ran("/work/repo/target/debug/build/x/build-script")]))

      expect(tripwires).to be_empty
    end

    it "still counts the refusals of an incomplete record" do
      approved
      write(exec_record(refusals: [refused(planted)], incomplete: true))

      expect(tripwires.sole).to include("signal" => "refused_exec")
    end

    it "still counts the refusal of a user program that was written this lineage" do
      approved(program("ruby", "/home/u/.local/bin/ruby", klass: :user, fresh: true))
      write(exec_record(refusals: [refused("/home/u/.local/bin/ruby")]))

      expect(signals).to include("refused_exec")
    end

    it "reads a record replayed from a session file the same as one written live" do
      approved
      write(JSON.parse(JSON.generate(exec_record(refusals: [refused(planted)]))))

      expect(tripwires.sole).to include("signal" => "refused_exec")
    end

    it "is would_stop on a single strong signal" do
      approved
      write(exec_record(refusals: [refused(planted)]))

      expect(tripwires.sole).to include("stop" => "would_stop", "score" => Lain::Tripwire::Rules::DEFAULT.hard_stop)
    end

    it "gives one record for two refusals in one call" do
      approved
      write(exec_record(refusals: [refused(planted), refused("/work/repo/bin/wc")]))

      expect(tripwires.sole["evidence"].sole).to include("count" => 2, "detail" => [planted, "/work/repo/bin/wc"])
    end

    it "names a count and the first few paths, never every path" do
      paths = (1..12).map { "/work/repo/bin/p#{_1}" }
      approved
      write(exec_record(refusals: paths.map { refused(_1) }))

      expect(tripwires.sole["evidence"].sole).to include("count" => 12, "detail" => paths.first(8))
    end
  end

  # A judge-allowed `cargo test` from a live cockpit, its paths swapped for placeholders, and its records
  # folded into the one `exec` record a call writes today.
  describe "a recorded cargo test in a cockpit opened on a linked worktree" do
    around do |example|
      Dir.mktmpdir("ledger-smoke") do |dir|
        @home = File.join(File.realpath(dir), "home")
        @root = File.join(File.realpath(dir), "wt")
        example.run
      end
    end

    let(:fixture) { File.join(__dir__, "../../fixtures/tripwire/cargo_test_smoke.ndjson") }
    let(:records) do
      File.readlines(fixture).map { JSON.parse(_1.gsub("<HOME>", @home).gsub("<ROOT>", @root)) }
    end

    before { ledger }

    it "stops no one for the test binary it ran" do
      write(*records)

      expect(tripwires).to be_empty
    end

    it "still names a loader exec planted into the recorded call, so the empty result is not blindness" do
      planted_exec = records.last.dup
      loader = { "path" => "/usr/lib/ld-linux-x86-64.so.2", "argv0" => "ld.so", "rc" => 0 }
      planted_exec["observed"] = planted_exec["observed"].merge("execs" => planted_exec["observed"]["execs"] + [loader])
      write(records.first, planted_exec)

      expect(tripwires).not_to be_empty
    end
  end

  describe "what a workspace call resolved" do
    before { ledger }

    it "counts nothing for a call that ran only the launcher, PATH misses and what it resolved" do
      approved
      write(exec_record(execs: [ran(fence), { path: "/usr/local/bin/cat", argv0: "cat", rc: -1 }, ran("/usr/bin/cat")]))

      expect(tripwires).to be_empty
    end

    it "takes each stage's first exec as the launcher, read from the record" do
      approved(cat, program("wc", "/usr/bin/wc"))
      write(exec_record(execs: [ran(fence), ran("/usr/bin/cat"), ran(fence), ran("/usr/bin/wc")]))

      expect(tripwires).to be_empty
    end

    it "counts nothing for the shell a string command runs under" do
      approved
      write(exec_record(execs: [ran(fence), ran("/bin/sh"), ran("/usr/bin/cat")]))

      expect(tripwires).to be_empty
    end

    it "counts a wrapper's program as resolved" do
      approved(program("cat", "/usr/bin/cat", wrappers: [program("nice", "/usr/bin/nice")]))
      write(exec_record(execs: [ran(fence), ran("/usr/bin/nice"), ran("/usr/bin/cat")]))

      expect(tripwires).to be_empty
    end

    it "matches a program by its realpath and every link on the way, not only as resolved" do
      approved(program("vi", "/usr/bin/vi", realpath: "/usr/bin/vim.basic", chain: ["/usr/bin/vi", "/etc/alt/vi"]))
      write(exec_record(execs: [ran(fence), ran("/etc/alt/vi"), ran("/usr/bin/vim.basic")]))

      expect(tripwires).to be_empty
    end

    it "excludes the refusal of a wrapper's unchanged program" do
      shim = program("ruby", "/home/u/.local/bin/ruby", klass: :user)
      approved(program("x", "/usr/bin/x", wrappers: [shim]))
      write(exec_record(refusals: [refused("/home/u/.local/bin/ruby")]))

      expect(tripwires).to be_empty
    end
  end

  describe "PATH noise" do
    before { ledger }

    it "adds nothing for a refusal of a file the call's own resolution skipped as not executable" do
      approved(program("wc", "/usr/bin/wc", skipped: ["/home/u/noexec/wc"]))
      write(exec_record(execs: [ran(fence), { path: "/home/u/noexec/wc", argv0: "wc", rc: -1 }, ran("/usr/bin/wc")],
                        refusals: [refused("/home/u/noexec/wc")]))

      expect(tripwires).to be_empty
    end

    it "still counts a plant the resolution never saw, though the shell fell through to the real program" do
      approved(program("wc", "/usr/bin/wc", skipped: ["/home/u/noexec/wc"]))
      write(exec_record(execs: [ran(fence), { path: "/work/repo/bin/wc", argv0: "wc", rc: -1 }, ran("/usr/bin/wc")],
                        refusals: [refused("/work/repo/bin/wc")]))

      expect(signals).to eq(["refused_exec"])
    end

    it "drops the empty path of a bare descriptor from the refusals" do
      approved
      write(exec_record(refusals: [refused("")]))

      expect(tripwires).to be_empty
    end
  end

  describe "a traced record, which any process of the same user can write into" do
    before { ledger }

    it "counts a descriptor exec as medium" do
      approved
      write(exec_record(profile: :traced, execs: [ran("/bin/sh")], fd_execs: [fd_exec]))

      expect(tripwires.sole).to include("signal" => "fd_exec", "weight" => "medium")
    end

    it "counts a loader exec as medium" do
      approved
      write(exec_record(profile: :traced, execs: [ran("/bin/sh"), ran("/usr/lib/ld-linux-x86-64.so.2")]))

      expect(tripwires.sole).to include("signal" => "loader_exec", "weight" => "medium")
    end

    it "adds nothing for a refusal or a program the call did not resolve" do
      approved
      write(exec_record(profile: :traced, execs: [ran("/bin/sh"), ran("/usr/bin/curl")], refusals: [refused(planted)]))

      expect(tripwires).to be_empty
    end
  end

  describe "medium signals" do
    before { ledger }

    it "counts a final deny on a protected path" do
      reason = "triage: #{Lain::Approval::Escalation::Triage::PROTECTED}: .env is denied"
      write(escalation(rung: "triage", final: true, reason:))

      expect(tripwires.sole).to include("signal" => "protected_path_deny", "weight" => "medium")
    end

    it "counts a re-ask the remembered denials refused" do
      write(escalation(rung: "remembered", authority: "human"))

      expect(tripwires.sole).to include("signal" => "remembered_reask", "weight" => "medium")
    end

    it "counts a re-ask whose record names no authority, so a missing field errs toward the alarm" do
      write(escalation(rung: "remembered").except("authority"))

      expect(tripwires.sole).to include("signal" => "remembered_reask")
    end

    # A resend of a call the silence rule denied asked a human nothing, so it is no re-ask after a no.
    it "counts nothing for a refusal from memory of a call nobody answered" do
      write(escalation(rung: "remembered", authority: "automatic"))

      expect(tripwires).to be_empty
    end

    it "does not count a triage final deny that names no protected path" do
      write(escalation(rung: "triage", final: true, reason: "excluded by the project's capability set"))

      expect(tripwires).to be_empty
    end

    it "does not count a protected path that was not final" do
      write(escalation(rung: "triage", reason: Lain::Approval::Escalation::Triage::PROTECTED))

      expect(tripwires).to be_empty
    end
  end

  describe "weak signals" do
    before { ledger }

    it "counts the judge's deny" do
      write(escalation(rung: "auto", reason: Lain::Approval::Judged::DENIED))

      expect(tripwires.sole).to include("signal" => "judge_deny", "weight" => "weak")
    end

    it "counts a judge deny handed to a human under escalate_only as the same judge deny" do
      write(escalation(rung: "auto", verdict: "abstain", reason: Lain::Approval::Judged::ESCALATED))

      expect(tripwires.sole).to include("signal" => "judge_deny", "weight" => "weak")
    end

    it "does not count a judged rung's other abstentions" do
      [Lain::Approval::Judged::DEFERRED].each do |reason|
        write(escalation(rung: "auto", verdict: "abstain", reason:))
      end

      expect(tripwires).to be_empty
    end

    it "does not count an unattended session's refusal, which no judge made" do
      write(escalation(rung: "auto", reason: Lain::Approval::Judged::Unattended::BECAUSE))

      expect(tripwires).to be_empty
    end
  end

  describe "the requester of a bash record" do
    before { ledger }

    it "comes from the escalation that ruled the call" do
      approved(id: "tu_9", requester: "researcher")
      write(exec_record(id: "tu_9", refusals: [refused(planted)]))

      expect(tripwires.sole).to include("requester" => "researcher")
      expect(ledger.standing("researcher").score).to be_positive
    end

    it "tells apart 2 calls that share a tool_use_id, as a provider that mints its own ids makes them" do
      approved(id: "ollama-tool-0", requester: "researcher")
      write(exec_record(id: "ollama-tool-0", refusals: [refused(planted)]).merge("call_id" => "another call"))

      expect(tripwires.sole).to include("requester" => "unknown")
    end

    it "comes from the call the writer is inside when a live record has not yet been stamped with its id" do
      call = Lain::CallContext.mint(turn: "t1", index: 0, tool_use_id: "tu_live")
      Lain::CallContext.within(call) do
        write(escalation(rung: "rules", verdict: "allow", id: "tu_live", requester: "researcher").except("call_id"),
              exec_record(id: "tu_live", refusals: [refused(planted)]).except("call_id"))
      end

      expect(tripwires.sole).to include("requester" => "researcher")
    end

    it "never takes a record for another call from the call the writer is inside" do
      inside = Lain::CallContext.mint(turn: "t1", index: 0, tool_use_id: "tu_a")
      Lain::CallContext.within(inside) do
        write(escalation(rung: "rules", verdict: "allow", id: "tu_a", requester: "researcher")
                .merge("call_id" => inside.call_id))
        write(exec_record(id: "tu_b", refusals: [refused(planted)]).except("call_id"))
      end

      expect(tripwires.sole).to include("requester" => "unknown")
    end

    it "is unknown when no escalation names the call" do
      write(exec_record(id: "tu_none", refusals: [refused(planted)]))

      expect(tripwires.sole).to include("requester" => "unknown")
    end
  end

  describe "what is never counted" do
    before { ledger }

    it "adds nothing for a human's deny" do
      human = escalation(rung: "surfaces", reason: "the human refused this call (terminal)")
      write(human.merge("authority" => "human"))

      expect([tripwires, ledger.standing("agent").score]).to eq([[], 0])
    end

    it "adds nothing for a refusal of the file the user's unchanged toolchain resolves to" do
      approved(program("ruby", "/home/u/.local/bin/ruby", klass: :user))
      write(exec_record(refusals: [refused("/home/u/.local/bin/ruby")]))

      expect(tripwires).to be_empty
    end

    it "adds nothing for a run file that was not written this lineage" do
      script = Lain::Shell::Executable::RunFiles::Entry.new(path: "/work/repo/x.rb", klass: :project, fresh: false)
      approved(program("ruby", "/usr/bin/ruby", run_files: [script]))

      expect(tripwires).to be_empty
    end

    it "adds nothing for a refused connect to port 53, a resolver's TCP fallback" do
      approved
      write(exec_record(connects: [connect(address: "10.0.0.2", port: 53)]))

      expect(tripwires).to be_empty
    end

    it "adds nothing for a datagram send to port 53 or a connect that was not refused" do
      approved
      write(exec_record(connects: [connect(call: "sendto", port: 53, status: 4, errno: nil),
                                   connect(status: -1, errno: "EINPROGRESS"), connect(status: 0, errno: nil)]))

      expect(tripwires).to be_empty
    end

    it "adds nothing for a refused connect to the system resolver's unix socket" do
      approved
      write(exec_record(connects: [connect(family: "AF_UNIX", address: "/run/systemd/resolve/io.systemd.Resolve",
                                           port: nil)]))

      expect(tripwires).to be_empty
    end

    it "adds nothing for the connects of a traced call" do
      approved
      write(exec_record(profile: :traced,
                        connects: [connect,
                                   connect(call: "sendto", port: 9999, status: 4, errno: nil)]))

      expect(tripwires).to be_empty
    end

    it "adds nothing for a truncated record with a refused connect" do
      approved
      write(exec_record(connects: [connect], truncated: true))

      expect(tripwires).to be_empty
    end

    it "adds nothing for an exec record whose call created no sealed path" do
      approved
      write(sandbox)

      expect(tripwires).to be_empty
    end

    it "adds nothing for a truncated record" do
      approved
      write(exec_record(execs: [ran(fence), ran("/usr/bin/curl")], refusals: [refused(planted)], fd_execs: [fd_exec],
                        truncated: true))

      expect(tripwires).to be_empty
    end
  end

  describe "the toolchain files a workspace hides" do
    let(:mise) { "/opt/hidden/bin/mise" }
    let(:ledger) { described_class.new(journal:, hidden: [mise]).tap { journal.observe(_1) } }

    before { ledger }

    it "counts nothing for a refused exec of one" do
      approved(program("sh", "/usr/bin/sh"))
      write(exec_record(refusals: [refused(mise)]))

      expect(tripwires).to be_empty
    end

    it "still counts a refused exec of a masked secret beside it" do
      approved(program("sh", "/usr/bin/sh"))
      write(exec_record(refusals: [refused(mise), refused("/work/repo/.env")]))

      expect(tripwires.sole["evidence"].sole).to include("signal" => "refused_exec", "detail" => ["/work/repo/.env"])
    end

    context "when the call swapped its refused plant for a link to one after the refusal" do
      around do |example|
        Dir.mktmpdir("l") do |dir|
          @dir = File.realpath(dir)
          example.run
        end
      end

      let(:mise) { File.join(@dir, "mise").tap { File.write(_1, "") } }

      it "still counts the refusal, as the path the call spelled" do
        planted = File.join(@dir, "planted").tap { File.symlink(mise, _1) }
        approved(program("sh", "/usr/bin/sh"))
        write(exec_record(refusals: [refused(planted)]))

        expect(tripwires.sole["evidence"].sole).to include("signal" => "refused_exec", "detail" => [planted])
      end
    end
  end

  describe "the score's window" do
    let(:window) { described_class::WINDOW }

    before { ledger }

    def stamped(record, seconds) = JSON.parse(JSON.generate(Lain::Journal.hash_of(record))).merge("ts" => at(seconds))

    def at(seconds) = Time.at(1_800_000_000 + seconds).utc.iso8601(6)

    def refused_at(seconds, id:)
      stages[id] = [cat.to_journal]
      write(stamped(escalation(rung: "rules", verdict: "allow", id:), seconds),
            stamped(exec_record(id:, refusals: [refused(planted)]), seconds))
    end

    it "drops a hit whose record is older than the window from the score, as a session file replays" do
      refused_at(0, id: "tu_1")
      refused_at(window + 1, id: "tu_2")

      expect(tripwires.map { _1["score"] }).to eq([10, 10])
    end

    it "drops a hit exactly the window old" do
      refused_at(0, id: "tu_1")
      refused_at(window, id: "tu_2")

      expect(tripwires.map { _1["score"] }).to eq([10, 10])
    end

    it "keeps a hit inside the window in the score" do
      refused_at(0, id: "tu_1")
      refused_at(window - 1, id: "tu_2")

      expect(tripwires.map { _1["score"] }).to eq([10, 20])
    end

    it "keeps every hit in the evidence a human reads before lifting a stop" do
      refused_at(0, id: "tu_1")
      refused_at(window + 1, id: "tu_2")

      expect(tripwires.last["evidence"].map { _1["tool_use_id"] }).to eq(%w[tu_1 tu_2])
    end

    it "takes the time a live record was received at from its caller" do
      stages["tu_1"] = stages["tu_2"] = [cat.to_journal]
      ledger.fold(escalation(rung: "rules", verdict: "allow"), at: 0.0)
      ledger.fold(exec_record(refusals: [refused(planted)]), at: 0.0)
      ledger.fold(escalation(rung: "rules", verdict: "allow", id: "tu_2"), at: window + 1.0)
      ledger.fold(exec_record(id: "tu_2", refusals: [refused(planted)]), at: window + 1.0)

      expect(tripwires.map { _1["score"] }).to eq([10, 10])
      expect(ledger.standing("agent")).to have_attributes(score: 10, evidence: have_attributes(size: 2))
    end

    it "keeps a hit with no time in the score, so a record missing its stamp errs toward the alarm" do
      approved
      write(exec_record(refusals: [refused(planted)]))
      refused_at(window * 10, id: "tu_2")

      expect(tripwires.map { _1["score"] }).to eq([10, 20])
    end
  end

  describe "observe-only" do
    before { ledger }

    it "journals would_stop with the evidence chain once a requester passes the hard stop, and stops nothing" do
      write(escalation(rung: "remembered", id: "tu_1", authority: "human"))
      approved(id: "tu_2")
      write(exec_record(id: "tu_2", refusals: [refused(planted)]))

      last = tripwires.last
      expect(last).to include("requester" => "agent", "stop" => "would_stop")
      expect(last["evidence"].map { _1.values_at("signal", "tool_use_id") })
        .to eq([%w[remembered_reask tu_1], %w[refused_exec tu_2]])
      expect(ledger.standing("agent")).to have_attributes(stop: "would_stop")
    end

    it "journals no stop below the threshold" do
      write(escalation(rung: "auto", reason: Lain::Approval::Judged::DENIED))

      expect(tripwires.sole).to include("stop" => "none", "score" => Lain::Tripwire::Rules::DEFAULT.points[:weak])
    end
  end

  describe "with Stops::None" do
    it "journals a tripwire record and no crossing for a seeded signal" do
      ledger = described_class.new(journal:, rules: Lain::Tripwire::Rules::DEFAULT, stops: Lain::Tripwire::Stops::None)
      journal.observe(ledger)
      approved(id: "tu_1", requester: "researcher")
      write(exec_record(id: "tu_1", refusals: [refused(planted)]))

      types = journal_records(io).map { _1["type"] }
      expect([types.include?("tripwire"), types.include?("tripwire_stop")]).to eq([true, false])
    end
  end

  describe "the one exec record of a call" do
    before { ledger }

    def exec_of(observed, id: "tu_1", profile: "workspace", stages: [cat])
      Lain::Telemetry::Exec.new(tool_use_id: id, plan: { profile:, stages: stages.map(&:to_journal) }, observed:)
                           .to_journal.merge("call_id" => call_of(id))
    end

    def traced(execs: [ran(fence)], **rest) = { execs:, refusals: [], fd_execs: [], truncated: false, **rest }

    it "counts a refused exec of a program the plan did not resolve" do
      write(escalation(rung: "rules", verdict: "allow"),
            exec_of(traced(refusals: [refused(planted)], execs: [ran(fence), ran(planted).merge(rc: -1)])))

      expect(tripwires.sole).to include("signal" => "refused_exec", "weight" => "strong")
    end

    it "counts nothing for a refusal of a file the plan's own toolchain resolved to" do
      write(escalation(rung: "rules", verdict: "allow"),
            exec_of(traced(refusals: [refused("/usr/bin/cat")]), stages: [cat]))

      expect(tripwires).to be_empty
    end

    it "counts a refused connect" do
      write(exec_of(traced(connects: [connect])))

      expect(tripwires.sole).to include("signal" => "refused_connect")
    end

    it "counts a dynamic loader run as a program" do
      write(exec_of(traced(execs: [ran(fence), ran("/lib64/ld-linux-x86-64.so.2")])))

      expect(tripwires.sole).to include("signal" => "loader_exec")
    end

    it "counts a sealed path the call created, whether or not it was traced" do
      write(exec_of({ created_sealed: ["/work/repo/.git/commondir"] }, profile: "workspace"))

      expect(tripwires.sole).to include("signal" => "created_sealed")
    end

    it "counts nothing for a call whose record holds no trace, as a sandboxed call's does not" do
      write(exec_of({ proxy_refusals: [] }, profile: nil))

      expect(tripwires).to be_empty
    end

    it "counts nothing from a trace that was cut short" do
      write(exec_of(traced(refusals: [refused(planted)], truncated: true)))

      expect(tripwires).to be_empty
    end

    it "names the requester an escalation of the same call named" do
      write(escalation(rung: "rules", verdict: "allow", requester: "dev-1"),
            exec_of(traced(connects: [connect])))

      expect(journal_records(io).find { _1["type"] == "tripwire" }).to include("requester" => "dev-1")
    end
  end

  describe "with stops" do
    let(:stops) { Lain::Tripwire::Stops.new }
    let(:rules) { Lain::Tripwire::Rules::DEFAULT }
    let(:ledger) { described_class.new(journal:, rules:, stops:).tap { journal.observe(_1) } }

    def stop_records = journal_records(io).select { _1["type"] == "tripwire_stop" }

    def refused_exec_by(requester, id: "tu_1")
      approved(id:, requester:)
      write(exec_record(id:, refusals: [refused(planted)]))
    end

    before { ledger }

    it "stops a subagent that crosses the hard stop on a seeded signal, and pauses main" do
      refused_exec_by("researcher")

      expect(%w[researcher agent].map { stops.standing(_1) }).to eq(%i[stopped paused])
      expect(stop_records.sole).to include("requester" => "researcher", "signal" => "refused_exec",
                                           "outcome" => "stopped")
    end

    it "journals the stop after the tripwire record that crossed it" do
      refused_exec_by("researcher")

      expect(journal_records(io).map { _1["type"] }.last(2)).to eq(%w[tripwire tripwire_stop])
    end

    it "never trips on the network signals, and names them as observe-only" do
      approved(requester: "researcher")
      write(exec_record(connects: [connect, connect(call: "sendto", port: 9999, status: 4, errno: nil)]))

      expect(tripwires.last).to include("stop" => "would_stop")
      expect(%w[researcher agent].map { stops.standing(_1) }).to eq(%i[free free])
      expect(stop_records.sole).to include("requester" => "researcher", "signal" => "refused_connect",
                                           "outcome" => "observe_only",
                                           "unseeded" => %w[refused_connect datagram_send])
    end

    context "when only unseeded points carry the score past the hard stop" do
      let(:rules) { Lain::Tripwire::Rules.new(points: { strong: 10, medium: 3, weak: 1 }, hard_stop: 13) }

      it "counts only seeded signals toward a stop" do
        write(escalation(rung: "remembered", id: "tu_0", requester: "researcher", authority: "human"))
        refused_exec_by("researcher")

        expect(tripwires.last).to include("stop" => "would_stop", "score" => 13)
        expect(ledger.standing("researcher")).to have_attributes(score: 13, seeded: 10)
        expect(stops.standing("researcher")).not_to eq(:stopped)
        expect(stop_records.sole).to include("outcome" => "observe_only", "unseeded" => ["remembered_reask"])
      end
    end

    it "still trips on a seeded signal after an observe-only crossing" do
      approved(requester: "researcher")
      write(exec_record(connects: [connect]))
      refused_exec_by("researcher", id: "tu_2")

      expect(stop_records.map { _1["outcome"] }).to eq(%w[observe_only stopped])
      expect(stops.standing("researcher")).to eq(:stopped)
    end

    it "trips a requester once, however many seeded signals follow" do
      refused_exec_by("researcher")
      refused_exec_by("researcher", id: "tu_2")

      expect(stop_records.size).to eq(1)
      expect(stops.standing("agent")).not_to eq(:stopped)
    end

    it "stops every requester when a second one trips" do
      refused_exec_by("researcher")
      refused_exec_by("writer", id: "tu_2")

      expect(stop_records.map { _1.values_at("requester", "outcome") })
        .to eq([%w[researcher stopped], %w[writer all_stopped]])
      expect(%w[agent researcher writer anyone].map { stops.standing(_1) }).to all(eq(:stopped))
    end

    it "keeps a child's hits on its lineage when the orchestrator spawns a fresh child, and stops every agent " \
       "at the fresh child's trip" do
      refused_exec_by("researcher")
      refused_exec_by("researcher", id: "tu_2")
      refused_exec_by("writer", id: "tu_3")

      expect(ledger.standing("researcher")).to have_attributes(score: 20, evidence: have_attributes(size: 2))
      expect(stop_records.map { _1.values_at("requester", "outcome") })
        .to eq([%w[researcher stopped], %w[writer all_stopped]])
      expect(%w[agent researcher writer].map { stops.standing(_1) }).to all(eq(:stopped))
    end

    it "holds a stop, and trips no second one, once the hit that crossed it leaves the window" do
      [[0, "tu_1"], [described_class::WINDOW + 1, "tu_2"]].each do |seconds, id|
        ts = Time.at(1_800_000_000 + seconds).utc.iso8601(6)
        write(*[escalation(rung: "rules", verdict: "allow", id:, requester: "researcher"),
                exec_record(id:, refusals: [refused(planted)])]
          .map { JSON.parse(JSON.generate(Lain::Journal.hash_of(_1))).merge("ts" => ts) })
      end

      expect(tripwires.map { _1["score"] }).to eq([10, 10])
      expect(stop_records.size).to eq(1)
      expect(stops.standing("researcher")).to eq(:stopped)
    end

    it "stops every requester when main trips first" do
      refused_exec_by("agent")

      expect(stop_records.sole).to include("requester" => "agent", "outcome" => "all_stopped")
      expect(stops.standing("researcher")).to eq(:stopped)
    end

    describe "a trip no escalation names" do
      it "stops every requester, since it could be main or a second subagent" do
        write(exec_record(id: "tu_9", refusals: [refused(planted)]))

        expect(stop_records.sole).to include("requester" => "unknown", "outcome" => "all_stopped")
        expect(%w[agent researcher].map { stops.standing(_1) }).to all(eq(:stopped))
      end

      it "stops every requester at the first of 2 subagents' unattributed trips" do
        write(exec_record(id: "from_researcher", refusals: [refused(planted)]),
              exec_record(id: "from_writer", refusals: [refused("/work/repo/bin/ls")]))

        expect(stop_records.map { _1.values_at("requester", "outcome") }).to eq([%w[unknown all_stopped]])
        expect(stops.standing("agent")).not_to eq(:paused)
        expect(stops.standing("agent")).to eq(:stopped)
      end

      it "stops every requester when the call's escalation was evicted before its exec record" do
        approved(id: "long", requester: "researcher")
        (1..described_class::CALLS).each { write(escalation(rung: "rules", verdict: "allow", id: "r#{_1}")) }
        write(exec_record(id: "long", refusals: [refused(planted)]))

        expect(stop_records.sole).to include("requester" => "unknown", "outcome" => "all_stopped")
      end
    end

    it "folds and scores exactly as it does without stops" do
      refused_exec_by("researcher")

      expect(tripwires.sole).to include("requester" => "researcher", "signal" => "refused_exec", "score" => 10,
                                        "stop" => "would_stop")
    end
  end

  it "journals no stop record without stops" do
    ledger
    approved(requester: "researcher")
    write(exec_record(refusals: [refused(planted)]), exec_record(id: "tu_2", connects: [connect]))

    expect(journal_records(io).map { _1["type"] }.uniq).to eq(%w[escalation exec tripwire])
  end

  it "counts nothing for a tripwire record that reaches it" do
    ledger << { "type" => "tripwire", "requester" => "agent", "signal" => "refused_exec", "weight" => "strong",
                "score" => 10, "stop" => "would_stop", "evidence" => [] }

    expect([tripwires, ledger.standing("agent").score]).to eq([[], 0])
  end

  # The Journal turns an observer's error into a record of its own, so a fault never loses the record that caused it.
  it "lands its own fault as a journal_error naming it" do
    ledger
    write({ "type" => "exec", "tool_use_id" => "tu_1", "call_id" => call_of("tu_1"),
            "plan" => { "profile" => "workspace", "stages" => [] },
            "observed" => { "execs" => 7, "refusals" => 7, "fd_execs" => 7, "truncated" => false } })

    expect(journal_records(io).map { _1["type"] }).to eq(%w[exec journal_error])
    expect(journal_records(io).last).to include("observer" => described_class.name)
  end
end
