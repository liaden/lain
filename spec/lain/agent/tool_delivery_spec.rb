# frozen_string_literal: true

require "async"
require "fileutils"
require "json"
require "tmpdir"

# The snapshot duck, plus a hook so a stop can be made to land ON the settled
# path -- the case the `rescue`/`else` split exists to keep out of the
# cancellation arm. In a module body for the reason every other spec fixture
# here is (Lint/ConstantDefinitionInBlock).
module ToolDeliverySpecSupport
  class Snapshots
    attr_reader :written

    def initialize(trail: [], &hook)
      @written = []
      @trail = trail
      @hook = hook
    end

    def arm
      @trail << :arm
      self
    end

    def write(timeline:, paths:, pre_images:)
      @trail << :write
      @written << [timeline, paths, pre_images]
      @hook&.call
    end
  end
end

# Where ONE tool-calling turn's results land on the Timeline: settled, or torn
# by an interrupt mid-dispatch. The REAL tear -- a live `Async` cancel
# arriving while a tool is genuinely parked -- is
# spec/lain/seams/tool_cancellation_spec.rb; what is pinned here is this
# object's own contract, driven with a handler that raises the stop directly so
# each arm is reachable without a clock.
RSpec.describe Lain::Agent::ToolDelivery do
  let(:journal) { [] }
  let(:raised) { [] }
  let(:snapshots) { ToolDeliverySpecSupport::Snapshots.new }
  let(:session) { Lain::Session.new }
  let(:response) { tool_response(["tu_1", "echo", { "text" => "a" }], ["tu_2", "echo", { "text" => "b" }]) }

  # The tear window's own shape: a user turn, then the assistant turn carrying
  # the calls, committed and unanswered.
  let(:timeline) do
    Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                      .commit(role: :user, content: [{ "type" => "text", "text" => "hi" }])
                      .commit(role: :assistant, content: response.content)
  end
  let(:display) { [] }

  # Every `let` these examples drive is forced BEFORE any reactor opens. RSpec
  # memoizes a `let` under a Mutex, and a Mutex taken inside an `Async` task is
  # owned by the FIBER rather than by the thread -- so a FIRST read from inside
  # `Sync` parks the reactor's fiber on a lock the example's own fiber is
  # holding, and the reactor sits in `select` until the watchdog fires. A read
  # of an already-memoized `let` never takes the lock, which is why forcing them
  # here is the whole fix. (watchdog.rb's header records the same class of trap,
  # found the expensive way.)
  before do
    [response, timeline, session, snapshots, journal, raised]
    display
  end

  def delivery_over(handler, slot: snapshots)
    described_class.new(runner: Lain::Agent::ToolRunner.new(handler:), snapshots: slot, journal:, display:)
  end

  def writing(*paths)
    Lain::Effect::Handler::Mock.new do |effect, _|
      paths.each { |path| session.record_pre_image(path) { nil }.record_write(path) } if effect.tool_use_id == "tu_1"
      Lain::Tool::Result.ok("ran #{effect.tool_use_id}")
    end
  end

  def echoing = Lain::Effect::Handler::Mock.new { |effect, _| Lain::Tool::Result.ok("ran #{effect.tool_use_id}") }

  # A chain asking for `answering`'s calls, over a timeline that refuses to
  # commit any result carrying `marker`.
  def refusing(marker, answering)
    TappedTimeline.refusing(Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store), marker)
                  .commit(role: :user, content: [{ "type" => "text", "text" => "hi" }])
                  .commit(role: :assistant, content: answering.content)
  end

  # `Async::Stop` is not a StandardError, so it travels straight through the
  # handler's gate-3 conversion -- which is exactly how a real interrupt reaches
  # this object.
  def stopping_after(id)
    Lain::Effect::Handler::Mock.new do |effect, _|
      raise Async::Stop if effect.tool_use_id == id

      Lain::Tool::Result.ok("ran #{effect.tool_use_id}")
    end
  end

  def perform(handler, **rest)
    committed = nil
    Sync { delivery_over(handler, **rest).perform(response, timeline:, session:) { |turn| committed = turn } }
    committed
  end

  describe "a turn that settles" do
    it "commits every result as one user turn and snapshots the workspace after it" do
      committed = perform(echoing)

      expect(committed.head.role).to eq("user")
      expect(committed.head.content.map { |block| block["content"] }).to eq(["ran tu_1", "ran tu_2"])
      expect(snapshots.written.map(&:first)).to eq([committed])
    end

    it "journals no cancellation" do
      perform(echoing)

      expect(journal.grep(Lain::Telemetry::ToolCancelled)).to be_empty
    end
  end

  describe "the files a round wrote" do
    let(:dir) { Dir.mktmpdir }
    let(:session) { Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: dir, env: { "HOME" => "/home/me" })) }

    after { FileUtils.remove_entry(dir) }

    it "sends 1 record to the journal and the display channel, in write order" do
      perform(writing("lib/a.rb", "lib/b.rb"))

      expect(journal.grep(Lain::Telemetry::FilesWritten))
        .to eq([Lain::Telemetry::FilesWritten.new(role: "lain", paths: ["lib/a.rb", "lib/b.rb"])])
      expect(display).to eq(journal.grep(Lain::Telemetry::FilesWritten))
    end

    it "carries the role the delivery was built to report as" do
      Sync do
        described_class.new(runner: Lain::Agent::ToolRunner.new(handler: writing("lib/a.rb")), snapshots:, journal:,
                            display:, display_as: "sage").perform(response, timeline:, session:) { nil }
      end

      expect(display.map(&:role)).to eq(["sage"])
    end

    it "sends the record before the snapshot write, so a snapshot that raises still reports" do
      failing = ToolDeliverySpecSupport::Snapshots.new { raise Lain::Error, "snapshot failed" }
      expect { perform(writing("lib/a.rb"), slot: failing) }.to raise_error(Lain::Error, "snapshot failed")

      expect(display.map(&:paths)).to eq([["lib/a.rb"]])
    end

    it "names an epic document by its slug" do
      handler = Lain::Effect::Handler::Mock.new do |_effect, _|
        session.record_document("frugirl/research.md")
        Lain::Tool::Result.ok("ran")
      end
      perform(handler)

      expect(display.first.paths).to include("frugirl/research.md")
    end

    it "sends nothing for a write that failed after its pre-image was taken" do
      handler = Lain::Effect::Handler::Mock.new do |_effect, _|
        session.record_pre_image("newdir/x.txt") { nil }
        Lain::Tool::Result.error("write failed")
      end
      perform(handler)

      expect(display).to be_empty
    end

    it "sends nothing when the real write_file cannot create the file's directory" do
      tool = Lain::Tools::WriteFile.new
      File.write(File.join(dir, "newdir"), "a file, not a directory")
      handler = Lain::Effect::Handler::Mock.new do |_effect, _|
        invocation = Lain::Tool::Invocation.new(tool_use_id: "tu_1", context: session)
        tool.call({ path: File.join(dir, "newdir", "x.txt"), content: "x" }, invocation)
      end
      committed = perform(handler)

      expect(committed.head.content.first["is_error"]).to be(true)
      expect(display).to be_empty
    end

    it "sends nothing for a round that only read" do
      perform(echoing)

      expect(display).to be_empty
      expect(journal.grep(Lain::Telemetry::FilesWritten)).to be_empty
    end

    it "sends nothing for a cancelled round" do
      handler = Lain::Effect::Handler::Mock.new do |effect, _|
        session.record_pre_image("lib/a.rb") { nil }.record_write("lib/a.rb")
        raise Async::Stop if effect.tool_use_id == "tu_2"

        Lain::Tool::Result.ok("ran")
      end
      Sync do
        delivery_over(handler).perform(response, timeline:, session:) { nil }
      rescue Async::Stop => e
        raised << e
      end

      expect(raised).not_to be_empty
      expect(display).to be_empty
    end
  end

  describe "a turn torn mid-dispatch" do
    let(:torn) do
      committed = nil
      Sync do
        delivery_over(stopping_after("tu_2")).perform(response, timeline:, session:) { |t| committed = t }
      rescue Async::Stop => e
        raised << e
      end
      committed
    end

    it "commits the finished tool's own output beside a cancellation for the rest" do
      expect(torn.head.content.map { |block| block["tool_use_id"] }).to eq(%w[tu_1 tu_2])
      expect(torn.head.content.first["content"]).to eq("ran tu_1")
      expect(torn.head.content.last["is_error"]).to be(true)
    end

    it "re-raises the interrupt, so a stop still ends the run it was asked to end" do
      torn

      expect(raised.first).to be_a(Async::Stop)
    end

    it "journals what was cancelled against the assistant turn that made the calls" do
      torn

      expect(journal.grep(Lain::Telemetry::ToolCancelled).first)
        .to have_attributes(head: timeline.head_digest, cancelled: ["tu_2"],
                            running: ["tu_2"], completed: ["tu_1"])
    end

    # The uninterruptible region is kept free of file IO, and a lost snapshot is
    # re-derived from disk on the next mutating turn.
    it "writes no workspace snapshot" do
      torn

      expect(snapshots.written).to be_empty
    end
  end

  # A settle whose commit raises -- a result the Timeline refuses to store --
  # used to leave the assistant turn's calls unanswered, and the next ask
  # committed user text over them, so every later derivation refused the chain.
  # The repair answers with a sentence of its own and none of the refused
  # blocks: re-committing those would raise again.
  describe "a turn the provider's usage limit stops" do
    let(:limited_handler) do
      Lain::Effect::Handler::Mock.new do |effect, _|
        raise Lain::Provider::HTTP::QuotaError, "session usage limit" if effect.tool_use_id == "tu_2"

        Lain::Tool::Result.ok("ran #{effect.tool_use_id}")
      end
    end

    def limited
      committed = nil
      expect do
        Sync { delivery_over(limited_handler).perform(response, timeline:, session:) { |turn| committed = turn } }
      end.to raise_error(Lain::Provider::HTTP::QuotaError)
      committed
    end

    it "commits what was earned and says the stopped call did not finish, then raises the limit" do
      contents = limited.head.content.map { |block| block["content"] }

      expect(contents.first).to eq("ran tu_1")
      expect(contents.last).to include("usage limit")
    end

    it "journals the cancellation" do
      limited

      expect(journal.grep(Lain::Telemetry::ToolCancelled).map(&:cancelled)).to eq([["tu_2"]])
    end

    it "names the limit as the reason, which an interrupt's record does not" do
      limited

      expect(journal.grep(Lain::Telemetry::ToolCancelled).map(&:reason)).to eq(["usage_limit"])
    end

    it "tells a call that was running its effects may be partial, not that it was not run" do
      content = limited.head.content.last["content"]

      expect(content).to include("while it ran").and(include("partial"))
      expect(content).not_to include("Not run")
    end

    context "with a call the limit stopped before it was dispatched" do
      let(:response) do
        tool_response(["tu_1", "echo", { "text" => "a" }], ["tu_2", "echo", { "text" => "b" }],
                      ["tu_3", "echo", { "text" => "c" }])
      end

      it "says that call was not run" do
        contents = limited.head.content.map { |block| block["content"] }

        expect(contents.last).to start_with("Not run")
        expect(contents[1]).to include("while it ran")
      end
    end
  end

  describe "a turn whose results cannot be committed" do
    let(:timeline) { refusing("ran tu_2", response) }
    let(:outcome) do
      committed = nil
      Sync do
        delivery_over(echoing).perform(response, timeline:, session:) { |turn| committed = turn }
      rescue Lain::Error => e
        raised << e
      end
      committed
    end

    it "commits a user turn answering every call with the errored notice" do
      expect(outcome.head.role).to eq("user")
      expect(outcome.head.parent).to eq(timeline.head_digest)
      expect(outcome.head.content).to eq(Lain::Tool::Cancellation.new(timeline.head, kind: :errored).blocks)
    end

    it "carries none of the refused results" do
      expect(outcome.head.content.map { |block| block["content"] }).not_to include("ran tu_1", "ran tu_2")
    end

    it "lets the commit's own failure through" do
      outcome

      expect(raised.map(&:message)).to eq([TappedTimeline::REFUSAL])
    end

    it "writes no snapshot and journals no cancellation" do
      outcome

      expect(snapshots.written).to be_empty
      expect(journal.grep(Lain::Telemetry::ToolCancelled)).to be_empty
    end

    # The ordering the tear path already keeps: a repair that cannot be built
    # never replaces the failure it was repairing.
    it "lets the original failure through when the calls cannot be paired" do
      unpairable = tool_response(["tu_1", "echo", { "text" => "a" }], ["", "echo", {}])
      chain = refusing("ran tu_1", unpairable)
      committed = nil

      Sync do
        described_class.new(runner: unpaired_runner, snapshots:, journal:)
                       .perform(unpairable, timeline: chain, session:) { |turn| committed = turn }
      rescue Lain::Error => e
        raised << e
      end

      expect(raised.map(&:message)).to eq([TappedTimeline::REFUSAL])
      expect(committed).to be_nil
    end

    # A runner whose delivery answers the id-less call with a block, so the
    # refused commit -- not gate 4 -- is what the settle meets.
    def unpaired_runner
      runner = Lain::Agent::ToolRunner.new(handler: echoing)
      runner.define_singleton_method(:delivery) do |_response, **|
        { content: [Lain::Tool::ResultBlock.of(Lain::Tool::Result.ok("ran tu_1"), tool_use_id: "tu_1").to_h],
          causal_parents: [] }
      end
      runner
    end
  end

  # The repair keeps the delivery's citations, but a citation is also what can
  # refuse a commit: the Store checks every causal edge. A settle refused over a
  # missing edge must still get its calls answered.
  it "answers the calls when the settle was refused over a causal edge the store does not hold" do
    missing = "blake3:#{"0" * 64}"
    citing = Lain::Agent::ToolRunner.new(handler: echoing)
    citing.define_singleton_method(:delivery) do |response, context:, answers:|
      { content: run(response, context:, answers:), causal_parents: [missing] }
    end
    committed = nil

    Sync do
      described_class.new(runner: citing, snapshots:, journal:)
                     .perform(response, timeline:, session:) { |turn| committed = turn }
    rescue Lain::Ext::Store::MissingObject => e
      raised << e
    end

    expect(raised).to match([a_kind_of(Lain::Ext::Store::MissingObject)])
    expect(committed.head.content).to eq(Lain::Tool::Cancellation.new(timeline.head, kind: :errored).blocks)
    expect(committed.head.causal_parents).to be_empty
  end

  # A stop landing on the repair itself must not re-enter the cancellation arm:
  # the errored commit sits in the settled branch, outside that rescue.
  it "does not answer the calls a second time when a stop follows the errored commit" do
    chain = refusing("ran tu_2", response)
    commits = []

    Sync do
      delivery_over(echoing).perform(response, timeline: chain, session:) do |turn|
        commits << turn
        raise Async::Stop
      end
    rescue Async::Stop, Lain::Error => e
      raised << e
    end

    expect(commits.size).to eq(1)
    expect(raised.map(&:class)).to eq([Async::Stop])
  end

  # The interrupt OUTRANKS a repair that cannot be built. A stranded call whose
  # id no tool_result can name (gate 4) makes the whole turn unanswerable, and
  # before this fix the builder's bare ArgumentError escaped ahead of the
  # `raise e` and REPLACED the stop -- so a Ctrl-C on a turn carrying a
  # malformed tool_use id surfaced as an ArgumentError with no cancellation
  # commit and no record. Now the refusal is named and swallowed, and the stop
  # still lands; the honest torn head it leaves is what the load-side repair
  # refuses namedly.
  it "lets the interrupt through when a stranded call names an id no result can pair to" do
    unpairable = tool_response(["tu_1", "echo", { "text" => "a" }], ["", "echo", {}])
    chain = Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                              .commit(role: :user, content: [{ "type" => "text", "text" => "hi" }])
                              .commit(role: :assistant, content: unpairable.content)
    committed = nil

    Sync do
      delivery_over(stopping_after("tu_1")).perform(unpairable, timeline: chain, session:) { |t| committed = t }
    rescue Async::Stop => e
      raised << e
    end

    expect(raised.first).to be_a(Async::Stop)
    expect(committed).to be_nil
    expect(journal.grep(Lain::Telemetry::ToolCancelled)).to be_empty
  end

  # A stop landing on the SETTLED path -- here, on the snapshot write that
  # follows the commit -- must not re-enter the cancellation arm and answer, a
  # second time, calls the first commit already answered. `rescue`/`else` is
  # what makes that structural: an `else` body is not covered by the rescue.
  it "does not commit twice when the stop lands after the settled commit" do
    stopping_snapshots = ToolDeliverySpecSupport::Snapshots.new { raise Async::Stop }
    committed = nil

    Sync do
      expect do
        delivery_over(echoing, slot: stopping_snapshots)
          .perform(response, timeline:, session:) { |turn| committed = turn }
      end.to raise_error(Async::Stop)
    end

    expect(committed.to_a.map(&:role)).to eq(%w[user assistant user])
    expect(committed.head.content.map { |block| block["is_error"] }).to eq([false, false])
    expect(journal.grep(Lain::Telemetry::ToolCancelled)).to be_empty
  end

  # git missing from PATH once left the turn's tool calls unanswered: the
  # prime raised before any tool ran. A failed shadow store now costs the turn
  # its shadow record, never its answers.
  it "answers every call when the shadow store cannot run git", :seam do
    Dir.mktmpdir do |root|
      Dir.mktmpdir do |state|
        paths = Lain::Paths.new(env: { "XDG_STATE_HOME" => state, "HOME" => state })
        no_git = ->(*, **) { raise Errno::ENOENT, "git" }
        scope = Lain::Workspace::Snapshot::Scope::ShadowGit.new(paths:, shell_out_factory: no_git)
        slot = Lain::Agent::SnapshotSlot.new(root:, scope:, paths:)

        committed = perform(echoing, slot:)

        expect(committed.head.content.map { |block| block["content"] }).to eq(["ran tu_1", "ran tu_2"])
      end
    end
  end

  # A read counts only while the turn that delivered it is on the chain. This
  # object makes every turn that answers calls, so it is what tells the session
  # which turn that is -- on every arm, not only the settled one.
  describe "binding the round's reads to the turn that delivered them" do
    def reading(fail_on: nil, stop_on: nil)
      Lain::Effect::Handler::Mock.new do |effect, context|
        context.record_read("/tmp/#{effect.tool_use_id}.rb", tool_use_id: effect.tool_use_id)
        raise Async::Stop if effect.tool_use_id == stop_on

        ran = "ran #{effect.tool_use_id}"
        effect.tool_use_id == fail_on ? Lain::Tool::Result.error("refused") : Lain::Tool::Result.ok(ran)
      end
    end

    def read_on?(committed, id)
      session.on_chain(committed.commit(role: :assistant, content: [{ "type" => "text", "text" => "next" }]))
      session.read?("/tmp/#{id}.rb")
    end

    it "opens the round on the chain it was handed, withholding a read an earlier round never delivered" do
      session.record_read("/tmp/stranded.rb", tool_use_id: "tu_old")

      perform(echoing)

      expect(session.read?("/tmp/stranded.rb")).to be(false)
    end

    it "binds a settled round's reads to the turn it commits, and not to a chain without it" do
      committed = perform(reading)

      expect(read_on?(committed, "tu_1")).to be(true)
      session.on_chain(timeline)
      expect(session.read?("/tmp/tu_1.rb")).to be(false)
    end

    it "withholds a read whose result reached the model as an error" do
      committed = perform(reading(fail_on: "tu_2"))

      expect([read_on?(committed, "tu_1"), session.read?("/tmp/tu_2.rb")]).to eq([true, false])
    end

    it "binds a torn round's earned reads to the cancellation turn, and withholds the cancelled one" do
      committed = nil
      Sync do
        delivery_over(reading(stop_on: "tu_2")).perform(response, timeline:, session:) { |turn| committed = turn }
      rescue Async::Stop => e
        raised << e
      end

      expect([read_on?(committed, "tu_1"), session.read?("/tmp/tu_2.rb")]).to eq([true, false])
    end

    it "withholds every read of a round whose results could not be committed" do
      chain = refusing("ran tu_2", response)
      committed = nil
      Sync do
        delivery_over(reading).perform(response, timeline: chain, session:) { |turn| committed = turn }
      rescue Lain::Error => e
        raised << e
      end

      expect([read_on?(committed, "tu_1"), session.read?("/tmp/tu_2.rb")]).to eq([false, false])
    end
  end

  describe "the snapshot slot it is handed" do
    # A call that can write primes the round, as the before-effect hook does.
    def priming(slot)
      Lain::Effect::Handler::Mock.new do |_effect, _|
        slot.prime
        Lain::Tool::Result.ok("ran")
      end
    end

    # Arming stages nothing: the first call that can write primes the round.
    it "is armed for the round before any tool runs" do
      trail = []
      recording = Lain::Effect::Handler::Mock.new do |effect, _|
        trail << effect.tool_use_id
        Lain::Tool::Result.ok("ran")
      end

      perform(recording, slot: ToolDeliverySpecSupport::Snapshots.new(trail:))

      expect(trail).to eq([:arm, "tu_1", "tu_2", :write])
    end

    # Read at each settle rather than captured at construction: a posture flip
    # between two turns has to reach the very next snapshot.
    it "writes each settle through whichever writer the slot holds by then", :seam do
      Dir.mktmpdir do |root|
        Dir.mktmpdir do |state|
          notes = []
          log = Lain::Workspace::SnapshotLog.new(observer: ->(event) { notes << event.body.fetch("snapshot_scope") })
          slot = Lain::Agent::SnapshotSlot.new(root:, scope: :write_set, log:,
                                               paths: Lain::Paths.new(env: { "XDG_STATE_HOME" => state,
                                                                             "HOME" => state }))
          File.write(File.join(root, "a.rb"), "one")
          session.record_write(File.join(root, "a.rb"))

          perform(echoing, slot:)
          slot.rebind(:shadow_git)
          perform(priming(slot), slot:)

          expect(notes).to eq([Lain::Workspace::Snapshot::Scope::WriteSet::NOTE,
                               Lain::Workspace::Snapshot::Scope::ShadowGit::NOTE])
        end
      end
    end
  end
end
