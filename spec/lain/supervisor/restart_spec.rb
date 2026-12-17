# frozen_string_literal: true

require "async"
require "json"
require "open3"
require "stringio"
require "tmpdir"

# The chunk's flagship: supervision-as-replay. A killed actor's session
# record -- the SAME NDJSON file resume loads -- replays through
# Bench::Session::Loader's verified re-commit (never a second replay
# implementation), its file bytes come back from the journal's own
# workspace_blob sidecar records, the last :snapshot restores through
# Workspace::Restore, and the revived actor is adopted under the Supervisor.
RSpec.describe Lain::Supervisor::Restart do
  around do |example|
    Dir.mktmpdir("restart-spec") do |dir|
      @dir = dir
      example.run
    end
  end

  attr_reader :dir

  # A structured mutating tool (edit_file's posture without its read-first
  # contract): writes `content` under the workspace root and records the
  # write, so the Agent's snapshot_writer has a write-set to capture.
  before do
    stub_const("ScribbleTool", Class.new(Lain::Tool) do
      def initialize(root:)
        super()
        @root = root
      end

      def name = "scribble"
      def description = "Writes content to a file under the workspace."

      def input_schema
        { type: :object, properties: { name: { type: :string }, content: { type: :string } },
          required: %i[name content] }
      end

      def perform(input, invocation)
        path = File.join(@root, input.fetch("name"))
        File.write(path, input.fetch("content"))
        session_of(invocation).record_write(path)
        Lain::Tool::Result.ok("wrote #{input.fetch("name")}")
      end
    end)
    # The Isolation duck: real {Isolation::Lease}s over a fixed WorkerEnv,
    # recording every acquire/release by worker key. Used by the lease scenario
    # below, where a restart re-acquires a lease the dead worker's process took
    # with it.
    stub_const("RecordingIsolation", Class.new do
      attr_reader :acquired, :released

      def initialize(env)
        @env = env
        @acquired = []
        @released = []
      end

      def acquire(worker_id)
        @acquired << worker_id
        recorder = self
        Lain::Isolation::Lease.new(worker_env: @env, on_release: -> { recorder.released << worker_id })
      end
    end)
  end

  let(:store) { Lain::Dag::Factory.store }
  let(:parent_timeline) do
    Lain::Dag::Factory.timeline(store:).commit(role: :user, content: [{ "type" => "text", "text" => "keep notes" }])
  end
  let(:context) { Lain::Context.new(model: "actor", max_tokens: 128) }
  let(:toolset) { Lain::Toolset.new([ScribbleTool.new(root: dir)]) }
  let(:record_io) { StringIO.new }
  let(:record_journal) { Lain::Journal.new(io: record_io) }
  let(:restart_journal) { Lain::Channel.new }
  let(:revive_provider) { Lain::Provider::Mock.new(responses: []) }

  # Three assistant turns, two of them mutating: notes.md lands as v1, then v2
  # beside log.md -- so the record carries two :snapshot events, three blobs.
  let(:life_responses) do
    [
      tool_response(["t1", "scribble", { "name" => "notes.md", "content" => "v1" }]),
      tool_response(["t2", "scribble", { "name" => "notes.md", "content" => "v2" }],
                    ["t3", "scribble", { "name" => "log.md", "content" => "one restart survived" }]),
      text_response("notes kept")
    ]
  end
  # ---- Scenario: crash and resume --------------------------------------------

  # The var is arbitrary -- the example proves a leased WorkerEnv's vars survive
  # a crash, not what any one of them means.
  let(:leased_env) do
    Lain::WorkerEnv.new(cwd: File.join(dir, "worker-checkout"), env: { "CACHE_URL" => "tcp://localhost:6379" })
  end

  def spawn_policy = Lain::Tool::SpawnPolicy.new(prefix: :fresh, posture: :schema, only: [])

  # The recording wiring under test: the snapshot writer's observer chain runs
  # JournalBlobs (the sidecar) into the session scribe, exactly the seam a
  # production exe would wrap.
  def scribed_agent(provider, observer)
    Lain::Agent.new(provider:, toolset:, context:, timeline: Lain::Dag::Factory.timeline(store:),
                    snapshot_slot: Lain::Agent::SnapshotSlot.new(root: dir,
                                                                 log: Lain::Workspace::SnapshotLog.new(observer:)))
  end

  def scribed_actor(provider)
    scribe = Lain::SessionRecord::Scribe.new(journal: record_journal, context:, toolset:,
                                             sections: SessionSections.complete)
    observer = described_class::JournalBlobs.new(journal: record_journal, store:, observer: scribe)
    lineage = Lain::Tools::Subagent::Lineage.new(policy: spawn_policy)
    actor = Lain::Tools::Subagent::Actor.new(agent: scribed_agent(provider, observer), parent: parent_timeline,
                                             lineage:)
    [actor, scribe, lineage]
  end

  # Life 1: a real Actor over a scribed Agent, launched under a host task we
  # hold so the kill is abrupt -- host.stop cancels the parked fiber the way a
  # dying process would, landing no farewell and no session_closed record.
  def record_killed_actor(task, provider:)
    actor, scribe, lineage = scribed_actor(provider)
    prompt = "keep the notes current"
    spawn = lineage.spawn(parent_timeline, prompt:, lifecycle: Lain::StatusFeed::SpawnLifecycle::LAUNCHED)
    host = task.async { actor.launch(prompt, spawn:) }
    # The initial turn does real file IO, so the launch's synchronous prefix
    # suspends before @task is assigned and a bare settle races NotLaunched --
    # await the launch block itself first, {Supervisor#adopt}'s own `.wait`
    # discipline.
    host.wait
    actor.settle
    scribe.catch_up(actor.timeline)
    host.stop
    host.wait
    actor
  end

  def restart_over(entries, supervisor:, force: false)
    described_class.new(entries:, supervisor:, journal: restart_journal, root: dir, force:)
                   .call(role: "researcher") do |recording|
      Lain::Agent.new(provider: revive_provider, toolset:, context:, timeline: recording.timeline)
    end
  end

  def workspace_file(name) = File.join(dir, name)

  # ---- Scenario: restart re-acquires an equivalent lease ---------------------
  #
  # The killed worker's lease died with its process; the restart RE-ACQUIRES a
  # fresh one via the supervisor's isolation backend and hands its WorkerEnv to
  # the revive block, so the revived worker runs under an equivalent isolated
  # environment. Released on the supervisor's #stop, like any adoption.
  # RecordingIsolation, the Isolation duck this uses, is stubbed in the before hook.

  it "resumes a killed actor: head equals the last committed turn, workspace matches " \
     "the last snapshot, and the restart journals both digests" do
    killed_head = nil
    result = nil
    provider = Lain::Provider::Mock.new(responses: life_responses)

    supervised do |supervisor, task|
      actor = record_killed_actor(task, provider:)
      expect(actor).to be_stopped # the kill landed: the fiber is gone
      killed_head = actor.timeline.head_digest
      # The crash took the process; the workspace died with the machine -- the
      # restored files must come from the RECORD, not the ruins.
      File.delete(workspace_file("notes.md"), workspace_file("log.md"))

      result = restart_over(record_io.string.each_line, supervisor:)

      expect(result.actor.timeline.head_digest).to eq(killed_head)
      expect(supervisor.map(&:role)).to eq(["researcher"])
      expect(supervisor.map(&:state)).to eq([:running])
      expect(supervisor.map(&:head_digest)).to eq([killed_head])
    end

    expect(File.read(workspace_file("notes.md"))).to eq("v2")
    expect(File.read(workspace_file("log.md"))).to eq("one restart survived")
    expect(result.notices.join).to include("not gracefully closed")

    restarted = restart_journal.drain.map(&:to_journal).find { |r| r["type"] == "restarted" }
    expect(restarted).not_to be_nil
    expect(restarted["head"]).to eq(killed_head)
    expect(restarted["snapshot"]).to eq(result.snapshot)
    expect(result.snapshot).to be_a(String)
  end

  # ---- Scenario: restart is replay, not re-spend -----------------------------

  it "makes zero provider calls during replay -- the same no-respend property as resume" do
    provider = Lain::Provider::Mock.new(responses: life_responses)

    supervised do |supervisor, task|
      record_killed_actor(task, provider:)
      restart_over(record_io.string.each_line, supervisor:)
    end

    expect(provider.requests.size).to eq(3) # life 1's spend, unchanged
    expect(revive_provider.requests).to be_empty
  end

  # ---- Scenario: the demo driver runs it end-to-end --------------------------

  # The limit sits under the spec watchdog's 30s, which cannot interrupt a read
  # blocked on the child.
  def bounded_capture(*argv, limit: 20)
    Open3.popen3(*argv) do |stdin, out, err, wait|
      stdin.close
      readers = [out, err].map { |io| Thread.new { io.read } }
      unless wait.join(limit)
        Process.kill(:KILL, wait.pid)
        raise "#{argv.last} ran past #{limit}s"
      end
      [*readers.map(&:value), wait.value]
    end
  end

  it "bin/demo-supervision prints the kill, the restart, and matching head digests, exit 0" do
    root = File.expand_path("../../..", __dir__)
    stdout, stderr, status = bounded_capture(
      RbConfig.ruby, "-I", File.join(root, "lib"),
      "-r", File.join(root, "spec", "bootsnap_setup"),
      File.join(root, "bin", "demo-supervision")
    )

    expect(status).to be_success, "demo failed (status #{status.exitstatus}): #{stderr}\n#{stdout}"
    expect(stdout).to match(/kill/i)
    expect(stdout).to match(/restart/i)
    expect(stdout).to include("[arms]    confine=workspace boundary=ladder")
    heads = stdout.scan(/blake3:\h+/)
    expect(heads.size).to be >= 2
    expect(heads.last(2).uniq.size).to eq(1) # the printed head digests match
  end

  # ---- The workspace-blob sidecar (closing a stated persistence gap) ---------

  describe "the workspace_blob sidecar records" do
    it "journals the bytes and digest the store answers for a blob" do
      store = Lain::Dag::Factory.store
      blob = Lain::Workspace::Snapshot::Blob.new(bytes: "alpha\xFF".b)
      store.put(blob)

      journaled = Lain::Supervisor::Restart::WorkspaceBlob.from(store.fetch(blob.digest))

      expect([journaled.digest, journaled.bytes]).to eq([blob.digest, "alpha\xFF".b])
    end

    it "journals each blob once, content-addressed: an unchanged file's bytes are never re-journaled" do
      # a.txt is unchanged at snapshot 2, so its digest rides BOTH snapshot
      # maps while its bytes land exactly once.
      provider = Lain::Provider::Mock.new(responses: [
                                            tool_response(["t1", "scribble",
                                                           { "name" => "a.txt", "content" => "alpha" }]),
                                            tool_response(["t2", "scribble",
                                                           { "name" => "b.txt", "content" => "beta" }]),
                                            text_response("done")
                                          ])
      Sync { |task| record_killed_actor(task, provider:) }

      snapshots = journal_records(record_io, "message").select { |r| r["kind"] == "snapshot" }
      expect(snapshots.size).to eq(2)
      expect(snapshots.last["payload"].fetch("files").keys).to contain_exactly("a.txt", "b.txt")

      blobs = journal_records(record_io, "workspace_blob")
      expect(blobs.size).to eq(2)
      expect(blobs.map { |r| r["digest"] }).to match_array(snapshots.last["payload"].fetch("files").values)
    end

    it "still replays a journal WITHOUT blob records: the head restores, " \
       "the files honestly do not, and the gap is a loud notice" do
      killed_head = nil
      result = nil
      provider = Lain::Provider::Mock.new(responses: life_responses)

      supervised do |supervisor, task|
        killed_head = record_killed_actor(task, provider:).timeline.head_digest
        File.delete(workspace_file("notes.md"), workspace_file("log.md"))
        stripped = record_io.string.each_line.reject { |line| JSON.parse(line)["type"] == "workspace_blob" }

        result = restart_over(stripped, supervisor:)
      end

      expect(result.actor.timeline.head_digest).to eq(killed_head)
      expect(result.notices.join).to match(/blob/i)
      expect(result.restored.written).to be_empty
      expect(File.exist?(workspace_file("notes.md"))).to be(false)
    end

    it "refuses a blob whose bytes no longer match their content address" do
      provider = Lain::Provider::Mock.new(responses: life_responses)
      Sync { |task| record_killed_actor(task, provider:) }

      tampered_yet = false
      evil_blob = ["evil"].pack("m0")
      tampered = record_io.string.each_line.map do |line|
        record = JSON.parse(line)
        if record["type"] == "workspace_blob" && !tampered_yet
          tampered_yet = true
          JSON.generate(record.merge("bytes_b64" => evil_blob))
        else
          line
        end
      end

      expect { restart_over(tampered, supervisor: Lain::Supervisor.new) }
        .to raise_error(Lain::Bench::Session::Corrupt, /content address/)
    end
  end

  # ---- Reuse of Workspace::Restore's semantics -------------------------------

  it "refuses to clobber post-crash out-of-band bytes (Restore::Dirty), waived by force:" do
    provider = Lain::Provider::Mock.new(responses: life_responses)

    supervised do |supervisor, task|
      record_killed_actor(task, provider:)
      File.write(workspace_file("notes.md"), "post-crash meddling")

      expect { restart_over(record_io.string.each_line, supervisor:) }
        .to raise_error(Lain::Workspace::Restore::Dirty)
      expect(supervisor.to_a).to be_empty # a refused restore registers nothing

      restart_over(record_io.string.each_line, supervisor:, force: true)
    end

    expect(File.read(workspace_file("notes.md"))).to eq("v2")
  end

  # ---- Edges -----------------------------------------------------------------

  it "restarts a read-only life: no snapshot in the record, nothing restored, snapshot rides nil" do
    provider = Lain::Provider::Mock.new(responses: [text_response("pondered, wrote nothing")])
    result = nil

    supervised do |supervisor, task|
      record_killed_actor(task, provider:)
      result = restart_over(record_io.string.each_line, supervisor:)
    end

    expect(result.snapshot).to be_nil
    expect(result.restored.written).to be_empty
    restarted = restart_journal.drain.map(&:to_journal).find { |r| r["type"] == "restarted" }
    expect(restarted["snapshot"]).to be_nil
  end

  # ---- A damaged record refuses by NAME, and the supervisor survives it -------
  #
  # THE RESUME code path had no rescue at all, so a journal that lost bytes
  # took a supervised restart down with whatever the Loader happened to raise,
  # carrying no role, no record and no supervision context -- and for one real
  # damage shape that was a bare Store::MissingObject, a store's private
  # complaint. The other two doors onto the same rebuild (CLI::Resume,
  # Bench::CLI) had long since learned to attribute it; this one had not.
  #
  # It stays a RAISE. Nothing here decides retry-versus-abandon -- Restore::Dirty
  # above already establishes that a refused restart raises, registers nothing,
  # and leaves the supervisor able to take the next one. Swallowing this into a
  # Result would be a supervision policy change, and is deliberately not made.
  describe "a session record too damaged to replay" do
    # Rewrites the causal edge of the FIRST record the predicate picks and
    # leaves every other line byte-identical, so the refusal has exactly one
    # cause to name.
    def edge_cut(pick, parents)
      cut = false
      record_io.string.each_line.map do |line|
        record = JSON.parse(line)
        hit = !cut && pick.call(record)
        cut ||= hit
        hit ? "#{JSON.generate(record.merge("causal_parents" => parents))}\n" : line
      end
    end

    # Dangling: the assistant turn cites a digest no record in the file carries
    # (a torn write, the failure the whole sidecar exists for), so the fold's
    # own translation reaches it and it is already Corrupt.
    def dangling_parent_record
      edge_cut(->(record) { record["type"] == "turn" && record["role"] == "assistant" },
               ["blake3:#{"a" * 64}"])
    end

    # Malformed rather than dangling: a null inside a message record's
    # causal_parents used to survive MessageReplay's compacting pre-check and
    # reach this path as a bare Store::MissingObject -- the shape that made a
    # rescue-less restart die with a store's private complaint on it. Refused a
    # layer down now, so this pins the door rather than the rescue arm.
    def null_parent_record
      edge_cut(->(record) { record["type"] == "message" }, [nil])
    end

    it "refuses a dangling causal parent as a Corrupt naming the role being restarted" do
      provider = Lain::Provider::Mock.new(responses: life_responses)

      supervised do |supervisor, task|
        record_killed_actor(task, provider:)

        expect { restart_over(dangling_parent_record, supervisor:) }
          .to raise_error(Lain::Bench::Session::Corrupt, /researcher/)

        expect(supervisor.to_a).to be_empty
      end
    end

    # #call's own raise contract (@raise Bench::Session::Corrupt) names ONE
    # currency, but #replay's rescue wraps the fold's own Corrupt in a second,
    # role-attributed one -- so the fold's refusal must survive as the CAUSE,
    # never silently dropped, or an operator chasing the digest this names
    # loses the fold's own reasoning about which record and edge it was.
    it "raises with the fold's own refusal preserved as the cause, not a bare re-raise" do
      provider = Lain::Provider::Mock.new(responses: life_responses)

      supervised do |supervisor, task|
        record_killed_actor(task, provider:)
        error = nil

        begin
          restart_over(dangling_parent_record, supervisor:)
        rescue Lain::Bench::Session::Corrupt => e
          error = e
        end

        expect(error.cause).to be_a(Lain::Bench::Session::Corrupt)
        expect(error.cause.message).to include("cites a causal parent this fold never landed")
      end
    end

    it "refuses a malformed causal parent in the SAME currency, never a raw store complaint" do
      provider = Lain::Provider::Mock.new(responses: life_responses)

      supervised do |supervisor, task|
        record_killed_actor(task, provider:)

        expect { restart_over(null_parent_record, supervisor:) }
          .to raise_error(Lain::Bench::Session::Corrupt, /researcher/)
      end
    end

    it "leaves the supervisor running: it adopts the NEXT restart of a sound record" do
      provider = Lain::Provider::Mock.new(responses: life_responses)
      killed_head = nil

      supervised do |supervisor, task|
        actor = record_killed_actor(task, provider:)
        killed_head = actor.timeline.head_digest

        expect { restart_over(null_parent_record, supervisor:) }.to raise_error(Lain::Bench::Session::Corrupt)
        expect(supervisor.to_a).to be_empty
        expect(restart_journal.drain).to be_empty # nothing recorded for a restart that never happened

        result = restart_over(record_io.string.each_line, supervisor:)
        expect(result.actor.timeline.head_digest).to eq(killed_head)
        expect(supervisor.map(&:role)).to eq(["researcher"])
      end
    end
  end

  # ---- The MissingObject arm, pinned synthetically -----------------------
  #
  # #replay's rescue also names Store::MissingObject beside Corrupt
  # (restart.rb:148), and the investigation behind this card (see the
  # hand-back) found it is NOT reachable through any journal this suite can
  # construct: both ChainFold and MessageReplay now shape-check the causal
  # edge before it ever reaches the Store, closing the one gap that used to
  # let it through. The arm is kept anyway -- restart.rb's own comment says
  # so, pointing at CLI::Resume#fork's reasoning -- because "provably
  # unreachable" was believed here once before and was wrong: 6e86c1a1
  # (2026-08-19) is the commit that closed the gap AND is the commit that
  # deliberately kept this exact arm, the same author, the same diff, citing
  # a real prior incident (resume_spec.rb's own account) where the identical
  # belief left `--resume` leaking a raw Store::MissingObject backtrace while
  # `--fork`'s sibling arm refused the SAME damaged file namedly -- which
  # door a user came through decided whether they were told anything useful.
  #
  # So this is driven SYNTHETICALLY, on purpose, and says so: the Loader is
  # stubbed to raise the bare Store error directly, because nothing organic
  # does. What this pins is the NORMALIZATION contract the defensive arm
  # exists to guarantee -- if the Store's own refusal ever reaches #replay,
  # it lands as Corrupt, naming the role, with the original message intact --
  # so a future pass that re-runs this card's reachability analysis, reaches
  # the same "unreachable" conclusion, and deletes the arm on that basis
  # alone gets a red example here instead of silently repeating the
  # `--resume`/`--fork` asymmetry a third time.
  it "normalizes a bare store miss into Corrupt naming the role (the defensive arm, pinned)" do
    miss = begin
      Lain::Dag::Factory.store.fetch("blake3:deadbeef")
    rescue StandardError => e
      e
    end
    loader = instance_double(Lain::Bench::Session::Loader)
    allow(Lain::Bench::Session::Loader).to receive(:new).and_return(loader)
    allow(loader).to receive(:recording).and_raise(miss)

    supervised do |supervisor|
      expect { restart_over([], supervisor:) }.to raise_error(Lain::Bench::Session::Corrupt) do |error|
        expect(error.message).to include("researcher", "no object \"blake3:deadbeef\" in store")
      end
    end
  end

  it "refuses a revival that does not stand at the replayed head, registering nothing" do
    provider = Lain::Provider::Mock.new(responses: life_responses)

    supervised do |supervisor, task|
      record_killed_actor(task, provider:)

      expect do
        described_class.new(entries: record_io.string.each_line, supervisor:,
                            journal: restart_journal, root: dir)
                       .call(role: "researcher") do |_recording|
          Lain::Agent.new(provider: revive_provider, toolset:, context:,
                          timeline: Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store))
        end
      end.to raise_error(Lain::Error, /replayed head/)

      expect(supervisor.to_a).to be_empty
    end
  end

  it "re-acquires a fresh equivalent lease and the revived worker runs under it" do
    backend = RecordingIsolation.new(leased_env)
    seen = nil
    provider = Lain::Provider::Mock.new(responses: life_responses)

    supervised(Lain::Supervisor.new(isolation: backend)) do |supervisor, task|
      record_killed_actor(task, provider:)

      described_class.new(entries: record_io.string.each_line, supervisor:,
                          journal: restart_journal, root: dir)
                     .call(role: "researcher") do |recording, worker_env|
        seen = worker_env
        Lain::Agent.new(provider: revive_provider, toolset:, context:,
                        timeline: recording.timeline, session: Lain::Session.new(worker_env:))
      end

      expect(backend.acquired.size).to eq(1)   # re-acquired on Restart#call
      expect(seen).to eq(leased_env)           # the revived worker's Session runs under it
      expect(supervisor.map(&:role)).to eq(["researcher"])
    end

    expect(backend.released.size).to eq(1)     # released on teardown, like any adoption
  end

  it "gives the revived worker a sandbox unit of its own, stopped with its lease" do
    unit_log = []
    unit = Struct.new(:id, :root) do
      define_method(:parts) { [] }
      define_method(:start) { unit_log << [:start, id] }
      define_method(:stop) { |_crash = nil| unit_log << [:stop, id] }
    end
    chat = Object.new
    chat.define_singleton_method(:for_lease) { |lease| unit.new("unit-1", lease.origin.path) }
    units = Lain::Sandbox::Units.new(chat: -> { chat })
    backend = Class.new do
      def acquire(_worker_id)
        Lain::Isolation::Lease.new(worker_env: Lain::WorkerEnv.new(cwd: "/leased", env: {}),
                                   origin: Lain::Isolation::Lease::Origin.new(path: "/leased"))
      end
    end.new
    seen = nil
    provider = Lain::Provider::Mock.new(responses: life_responses)

    supervised(Lain::Supervisor.new(isolation: backend, units:)) do |supervisor, task|
      record_killed_actor(task, provider:)

      described_class.new(entries: record_io.string.each_line, supervisor:, journal: restart_journal, root: dir)
                     .call(role: "researcher") do |recording, worker_env|
        seen = worker_env
        Lain::Agent.new(provider: revive_provider, toolset:, context:, timeline: recording.timeline,
                        session: Lain::Session.new(worker_env:))
      end

      expect([seen.env.fetch(Lain::Sandbox::Units::KEY), unit_log]).to eq(["unit-1", [[:start, "unit-1"]]])
    end

    expect(unit_log).to eq([[:start, "unit-1"], [:stop, "unit-1"]])
  end

  # The escalation trigger: adding a side effect (re-acquire) to the pure-replay
  # restart path must fail the restart LOUDLY, never revive a worker with a
  # shared/leaked environment.
  it "fails the restart loudly when the lease cannot be re-acquired, reviving nothing" do
    failing = Class.new do
      def acquire(_worker_id) = raise(Lain::Error, "no isolation available")
    end.new
    provider = Lain::Provider::Mock.new(responses: life_responses)

    supervised(Lain::Supervisor.new(isolation: failing)) do |supervisor, task|
      record_killed_actor(task, provider:)

      expect { restart_over(record_io.string.each_line, supervisor:) }
        .to raise_error(Lain::Error, /no isolation/)
      expect(supervisor.to_a).to be_empty # no worker revived on a failed acquire
    end
  end

  describe Lain::Supervisor::Restart::Revived do
    subject(:revived) { described_class.new(agent:, address: parent_timeline.head_digest) }

    let(:agent) do
      Lain::Agent.new(provider: revive_provider, toolset:, context:, timeline: parent_timeline)
    end

    it "answers the registration duck: settled at the checkpoint, stoppable, addressed by its head" do
      expect(revived.address).to eq(parent_timeline.head_digest)
      expect(revived.timeline).to eq(agent.timeline)
      expect(revived.settle).to eq(revived)
      expect(revived).not_to be_stopped
      expect(revived).not_to be_dead
      revived.stop
      expect(revived).to be_stopped
      expect(revived).to be_dead
    end

    it "refuses tell loudly: it holds no lineage to attribute a message through" do
      expect { revived.tell("hi") }.to raise_error(Lain::Error, /revived actor holds no lineage to attribute a message/)
    end
  end
end
