# frozen_string_literal: true

require "json"
require "stringio"
require "tempfile"
require "tmpdir"

# The live session scribe writes a LOADABLE session as a chat runs -- the
# same on-disk format Bench::Session records, so one Loader reads both, but
# written turn-by-turn (fsynced once a turn) rather than in one final pass. The header is
# written OPEN (head: nil); a graceful close anchors the head, and a process
# that just stops leaves the open header behind. :message/:spawn events, which a
# Timeline walk can never see (their edges point backward, the Store has no
# forward enumerator), reach the scribe by observing the ChainWriter and land as
# a distinct `message` record that the turn loader skips.
# A journal that lands `fail_after` records and then dies, the shape ENOSPC and
# EIO arrive in: the writes before it are on disk and stay there. `#recover`
# ends the outage so the same object can serve the retry, which is what makes
# the append point's position observable.
class FlakySessionJournal
  def initialize(fail_after:)
    @fail_after = fail_after
    @records = []
    @failing = true
  end

  def recover = @failing = false

  def <<(record)
    raise IOError, "no space left on device" if @failing && @records.size >= @fail_after

    @records << record
    self
  end

  def turn_digests
    @records.select { |record| record["type"] == "turn" }.map { |record| record["digest"] }
  end
end

RSpec.describe Lain::SessionRecord::Scribe do
  def sections(**given) = SessionSections.complete(**given)

  subject(:scribe) { described_class.new(journal:, context:, toolset:, workspace:, sections: SessionSections.complete) }

  let(:context) { CoreGraph.context(system: "be terse") }
  let(:toolset) { CoreGraph.toolset }
  let(:workspace) { Lain::Workspace.empty }
  let(:store) { CoreGraph.store }
  let(:journal_io) { StringIO.new }
  let(:journal) { Lain::Journal.new(io: journal_io) }
  # A user ask, an assistant tool_use, a user tool_result, an assistant reply --
  # the four render-chain turns one ask completes as. `text` is defined below:
  # a let body resolves it at example time, not here.
  let(:timeline) do
    CoreGraph.timeline(store:)
             .commit(role: :user, content: text("hello"))
             .commit(role: :assistant, content: [{ "type" => "tool_use", "id" => "tu_1",
                                                   "name" => "echo", "input" => { "text" => "hi" } }])
             .commit(role: :user, content: [{ "type" => "tool_result", "tool_use_id" => "tu_1",
                                              "content" => "hi" }])
             .commit(role: :assistant, content: text("done"))
  end

  def text(body) = [{ "type" => "text", "text" => body }]
  def records = journal_records(journal_io)
  def of_type(type) = journal_records(journal_io, type)

  # The Loader's own integrity check, inline: re-commit each turn record in file
  # order and demand it lands on the digest recorded beside it.
  def recommit_verifies?
    of_type("turn").inject(CoreGraph.timeline) do |chain, record|
      rebuilt = chain.commit(role: record.fetch("role"), content: record.fetch("content"),
                             meta: record.fetch("meta"))
      raise "turn #{record.fetch("digest")} re-commits to #{rebuilt.head_digest}" unless
        rebuilt.head_digest == record.fetch("digest")

      rebuilt
    end
    true
  end

  it "writes the open header at construction, before any turn" do
    scribe
    expect(of_type("session").size).to eq(1)
    expect(of_type("session").first).to include("context_class" => "Lain::Context",
                                                "model" => "claude-opus-4-8", "max_tokens" => 1024)
    expect(of_type("session").first).not_to have_key("head")
    expect(of_type("turn")).to be_empty
  end

  it "stamps that header with the session format" do
    scribe

    expect(of_type("session").first).to include("format" => Lain::SessionRecord::FORMAT)
  end

  # An added key does not bump the format: the middleware section is one.
  it "keeps the format when the header carries the middleware section" do
    described_class.new(journal:, context:, toolset:, workspace:,
                        sections: sections(middleware: { "project" => "d1" }))

    expect(of_type("session").first).to include("format" => Lain::SessionRecord::FORMAT,
                                                "middleware" => { "project" => "d1" })
  end

  # A reader in another process can then tell a crashed session from a quiet
  # one by asking after the process that wrote it.
  it "records the process writing the session in that header" do
    scribe

    expect(Lain::Liveness::Writer.from_header(of_type("session").first)).to eq(Lain::Liveness::Writer.current)
  end

  it "writes the recorded profile's fields into that header, and none it was not handed" do
    described_class.new(journal:, context:, toolset:, workspace:,
                        sections: sections(profile: { "provider" => "ollama",
                                                      "api_base" => "http://127.0.0.1:11434" }))

    expect(of_type("session").first).to include("provider" => "ollama", "api_base" => "http://127.0.0.1:11434")
    expect(of_type("session").first).not_to have_key("num_ctx")
  end

  # The compaction section is the run's ARMS, kept apart from the profile
  # because the two are read for different things: a resumed chat defaults its
  # backend to the profile, while nothing resolves a fallback from a recording.
  it "writes the run's compaction section into that header" do
    described_class.new(journal:, context:, toolset:, workspace:,
                        sections: sections(compaction: { "compact_fallback" => "none",
                                                         "compact_schedule" => "turn" }))

    expect(of_type("session").first).to include("compact_fallback" => "none")
  end

  it "writes the arms that are on under one arms key" do
    described_class.new(journal:, context:, toolset:, workspace:,
                        sections: sections(arms: { "confine" => "workspace" }))

    expect(of_type("session").first).to include("arms" => { "confine" => "workspace" })
  end

  it "writes the summarizer tier under one summarizer key" do
    described_class.new(journal:, context:, toolset:, workspace:,
                        sections: sections(summarizer: { "provider" => "ollama", "model" => "qwen3:4b" }))

    expect(of_type("session").first).to include("summarizer" => { "provider" => "ollama", "model" => "qwen3:4b" })
  end

  it "names the confine and tripwire arms in the header of a default launch" do
    arms = Lain::CLI::Arms.from({}).to_header
    described_class.new(journal:, context:, toolset:, workspace:, sections: sections(arms:))

    expect(of_type("session").first.fetch("arms")).to eq("confine" => "workspace", "tripwire" => "observe",
                                                         "boundary" => "sandbox")
  end

  it "writes no arms key when every arm is off" do
    described_class.new(journal:, context:, toolset:, workspace:, sections: sections(arms: {}))

    expect(of_type("session").first).not_to have_key("arms")
  end

  it "writes the project root it was handed into the header" do
    header = Lain::SessionRecord.header(context:, toolset:, workspace:, sections: SessionSections.complete,
                                        writer: CoreGraph::NO_WRITER, root: "/work/project")

    expect(header).to include("root" => "/work/project", "format" => Lain::SessionRecord::FORMAT)
  end

  it "writes no root key when none was handed" do
    expect(Lain::SessionRecord.header(context:, toolset:, workspace:, sections: SessionSections.complete,
                                      writer: CoreGraph::NO_WRITER)).not_to have_key("root")
  end

  it "records the root a scribe was handed, and the Loader still loads the file" do
    described_class.new(journal:, context:, toolset:, workspace:, sections: SessionSections.complete,
                        root: "/work/project").close(reason: :exit)

    expect(of_type("session").first).to include("root" => "/work/project")
    expect { Lain::Bench::Session::Loader.new(journal_io.string.each_line).recording }.not_to raise_error
  end

  it "refuses a header built without sections" do
    expect { Lain::SessionRecord.header(context:, toolset:, workspace:, writer: CoreGraph::NO_WRITER) }
      .to raise_error(ArgumentError, /sections/)
  end

  it "refuses a Scribe built without sections, writing no header" do
    expect { described_class.new(journal:, context:, toolset:, workspace:) }.to raise_error(ArgumentError, /sections/)
    expect(journal_io.string).to be_empty
  end

  it "writes no middleware key when none is registered" do
    expect(Lain::SessionRecord.header(context:, toolset:, workspace:,
                                      sections: SessionSections.complete,
                                      writer: CoreGraph::NO_WRITER)).not_to have_key("middleware")
  end

  it "writes the provenance block it was handed under one provenance key, at the current format" do
    block = { "provenance" => { "harness" => "unrecorded", "tool_surface" => toolset.digest } }
    described_class.new(journal:, context:, toolset:, workspace:, sections: sections(provenance: block))

    expect(of_type("session").first).to include("format" => Lain::SessionRecord::FORMAT, **block)
  end

  it "loads a committed session whose header carries the provenance block" do
    fixture = File.expand_path("fixtures/sessions/variance/one.ndjson", File.join(__dir__, ".."))
    recording = Lain::Bench::Session.load(fixture)

    last_turn = File.foreach(fixture).map { |raw| JSON.parse(raw) }.reverse.find { |record| record["type"] == "turn" }

    expect(File.foreach(fixture).first).to include("provenance")
    expect([recording.context.model, recording.timeline.head_digest])
      .to eq(["claude-sonnet-4-6", last_turn.fetch("digest")])
  end

  it "writes the ceiling and its source when the Context resolved one" do
    resolved = Lain::Context.new(model: "claude-opus-4-6", max_tokens: Lain::OutputCeiling.typed(4_096))

    expect(Lain::SessionRecord.header(context: resolved, toolset:, workspace:, writer: CoreGraph::NO_WRITER,
                                      sections: SessionSections.complete))
      .to include("max_tokens" => 4_096, "max_tokens_source" => "typed")
  end

  it "writes no ceiling source for a Context handed a bare number" do
    scribe

    expect(of_type("session").first).not_to have_key("max_tokens_source")
  end

  it "writes no compaction key when the run recorded no section" do
    scribe

    expect(of_type("session").first).not_to have_key("compact_fallback")
  end

  # The compaction section's OTHER key, from {CLI::Backend#compaction_header}:
  # `compact_strategy` merges the same as `compact_fallback` does, and stays
  # absent the same way, so a resumed chat and `bench variance` read the
  # same word for the same arm regardless of which scribe wrote the header.
  it "writes a named compact_strategy into that same section" do
    described_class.new(journal:, context:, toolset:, workspace:,
                        sections: sections(compaction: { "compact_fallback" => "handoff",
                                                         "compact_strategy" => "elide",
                                                         "compact_schedule" => "turn" }))

    expect(of_type("session").first).to include("compact_fallback" => "handoff", "compact_strategy" => "elide")
  end

  it "writes a compact_schedule into that same section" do
    described_class.new(journal:, context:, toolset:, workspace:,
                        sections: sections(compaction: { "compact_schedule" => "idle" }))

    expect(of_type("session").first).to include("compact_schedule" => "idle")
  end

  it "writes no compact_strategy key when the run recorded no strategy" do
    described_class.new(journal:, context:, toolset:, workspace:,
                        sections: sections(compaction: { "compact_fallback" => "handoff",
                                                         "compact_schedule" => "turn" }))

    expect(of_type("session").first).not_to have_key("compact_strategy")
  end

  describe "a chat turn is on disk before the reply renders" do
    it "holds the header, the user turn, the assistant turn, and the tool_result turns, each re-commit-verifiable" do
      scribe.catch_up(timeline)

      expect(of_type("session").size).to eq(1)
      turns = of_type("turn")
      expect(turns.map { |record| record.fetch("role") }).to eq(%w[user assistant user assistant])
      expect(turns.map { |record| record.fetch("digest") }).to eq(timeline.to_a.map(&:digest))
      expect(recommit_verifies?).to be(true)
      expect(journal_io).to be_valid_ndjson
    end

    # Durability, not just correctness: over a session's own journal, which
    # fsyncs only when synced, the turns are readable from an independent handle
    # BEFORE any sync or close -- which is what "on disk before the reply
    # renders" buys a process that dies with the machine still up.
    it "writes each turn to a real file, readable mid-session before any sync or close" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "session.ndjson")
        durable = Lain::Journal.open(path, fsync: :on_sync)
        scribe = described_class.new(journal: durable, context:, toolset:, workspace:,
                                     sections: SessionSections.complete)

        scribe.catch_up(timeline)

        on_disk = File.read(path).each_line.map { |line| JSON.parse(line) }
        expect(on_disk.count { |record| record["type"] == "turn" }).to eq(4)
        expect(on_disk.last.fetch("digest")).to eq(timeline.head_digest)
      ensure
        durable&.close
      end
    end

    it "appends only the new turns on a second catch_up, in order, never re-writing the old" do
      scribe.catch_up(timeline)
      grown = timeline.commit(role: :user, content: text("more"))
                      .commit(role: :assistant, content: text("sure"))

      scribe.catch_up(grown)

      expect(of_type("turn").map { |record| record.fetch("digest") }).to eq(grown.to_a.map(&:digest))
    end
  end

  # The walk is BOUNDED, not merely correct. catch_up used to read the
  # whole ancestor chain and filter out what it had already written -- O(n) per
  # commit, so O(n^2) over a session, on the durability path every ask waits on.
  # The records are identical either way, so only the events read can tell a
  # bounded walk from a full one (spec/support/dag_cost.rb).
  describe "the catch_up walk is bounded by what is new" do
    it "visits only the new turn on a second catch_up, not the whole chain" do
      scribe.catch_up(timeline)
      grown = timeline.commit(role: :user, content: text("more"))

      reads = count_dag_reads { scribe.catch_up(grown) }

      # The new turn, then the last-written head the walk stops on.
      expect(reads).to eq(2)
    end

    it "costs the same on a chain of forty as on a chain of four -- O(1) in the prefix" do
      expect(fetches_for_one_more_turn(40)).to eq(fetches_for_one_more_turn(4))
    end

    it "still visits the whole chain when there is no written head yet" do
      timeline # built BEFORE the count starts: a commit can read the head it extends

      reads = count_dag_reads { scribe.catch_up(timeline) }

      expect(reads).to eq(4)
    end

    # A caught-up scribe on a chain `length` long, then the cost of catching it
    # up on exactly one more turn. Its own store and journal, so the two calls
    # this compares cannot see each other.
    def fetches_for_one_more_turn(length)
      chain = chain_of(length)
      caught_up = described_class.new(journal: Lain::Journal.new(io: StringIO.new), context:, toolset:, workspace:,
                                      sections: SessionSections.complete)
      caught_up.catch_up(chain)
      grown = chain.commit(role: :assistant, content: text("one more"))

      count_dag_reads { caught_up.catch_up(grown) }
    end

    def chain_of(length)
      (1..length).inject(CoreGraph.timeline) do |built, index|
        built.commit(role: :user, content: text("turn #{index}"))
      end
    end
  end

  # The bounded walk stops at the append point and never looks below it, which
  # is sound only while the written chain really IS the chain ending there --
  # in order, with no holes. Every move this class makes preserves that; the
  # `written:` seed is the one input that can arrive violating it, and a resume
  # is what supplies it (CLI::Resume::Result#written). So the seed is a CLAIM,
  # checked once against the first chain that can adjudicate it, rather than an
  # assumption four methods quietly share.
  describe "the written: seed is a claim, and it is checked" do
    let(:digests) { timeline.to_a.map(&:digest) }

    def seeded(written)
      described_class.new(journal:, context:, toolset:, workspace:, written:, sections: SessionSections.complete)
    end

    it "refuses a head that is not on the chain at all, journaling nothing" do
      scribe = seeded(["blake3:#{"a" * 64}"])
      before = journal_io.string.dup

      expect { scribe.catch_up(timeline) }
        .to raise_error(Lain::SessionRecord::Scribe::Diverged, /does not extend the written chain/)
      expect(journal_io.string).to eq(before)
    end

    # Panel probe (Evans): the reversed seed's LAST entry is the root, which
    # is genuinely on-chain -- so the extends-check alone passes it, and every
    # turn the prior file already holds gets journaled a second time. That is
    # the doubling the `written:` doc warns about, arriving through the door
    # the doc did not guard.
    it "refuses a seed in the wrong order, even though its last entry is on-chain" do
      scribe = seeded(digests.reverse)
      before = journal_io.string.dup

      expect { scribe.catch_up(timeline) }.to raise_error(Lain::SessionRecord::Scribe::Diverged, /prefix/)
      expect(journal_io.string).to eq(before)
    end

    # Panel probe: a holed seed reads as caught-up, and then #rewound prunes
    # it by INSERTION index and keeps a turn above the target -- a later rewind
    # to that turn would be a forward move wearing a rewind's name.
    it "refuses a seed with a hole in it, before a rewind can prune it wrongly" do
      scribe = seeded([digests[1], digests[0], digests[3]])

      expect { scribe.catch_up(timeline) }.to raise_error(Lain::SessionRecord::Scribe::Diverged, /prefix/)
    end

    # Re-review 3: order and holes are not the whole claim. A chain SUFFIX is in
    # order and unholed, and its head really is on the chain -- but the head is
    # then NOT the maximal written ancestor, because unwritten turns sit below
    # it. Costs one extra ancestor to catch: the head must be exactly `length`
    # deep, not merely `length` deep or more.
    it "refuses a seed that is a chain suffix, since the head must be the MAXIMAL written ancestor" do
      scribe = seeded(digests.last(2))
      before = journal_io.string.dup

      expect { scribe.catch_up(timeline) }.to raise_error(Lain::SessionRecord::Scribe::Diverged, /prefix/)
      expect(journal_io.string).to eq(before)
    end

    # Re-review 4: the seed is adjudicated by #catch_up, so every OTHER move has
    # to refuse while it is still a claim. #rewound is the sharp one -- it
    # journals a backward move whose `from:` comes from the unchecked seed, and
    # retreats the chain, both before any catch_up could have turned it down.
    # Today only call order stops that, and call order is a convention; the seed
    # being unvalidated was a convention too, which is how this card found it.
    it "refuses a rewind announced against a seed nothing has adjudicated yet" do
      scribe = seeded(digests.first(2))
      before = journal_io.string.dup

      expect { scribe.rewound(to: digests.first) }
        .to raise_error(Lain::SessionRecord::Scribe::Diverged, /never checked against a timeline/)
      expect(journal_io.string).to eq(before)
    end

    # The other half of that decision, pinned because it is the tempting fix
    # and it is wrong: `lain chat --resume` then quit-without-asking closes on
    # an unadjudicated seed, and it must NOT raise. Chronicle#close runs in
    # chat's `ensure`, so a refusal here turns a clean quit into a crash and
    # masks whatever was already unwinding. Nothing is risked -- no turn record
    # hangs off the anchor, because this record wrote none.
    it "closes on an unadjudicated seed rather than crashing a resumed session that asked nothing" do
      scribe = seeded(digests.first(2))

      scribe.close(reason: :exit)

      expect(of_type("session_closed").first).to include("head" => digests[1], "reason" => "exit")
    end

    it "marks run_interrupted on an unadjudicated seed for the same reason" do
      scribe = seeded(digests.first(2))

      scribe.interrupted(reason: :torn)

      expect(of_type("run_interrupted").first).to include("head" => digests[1], "reason" => "torn")
    end

    # Panel probe: the legitimate resume. A seed naming a mid-chain head is
    # a PREFIX, so it stands, and only the tail is journaled.
    it "accepts a seed that is a genuine prefix, journaling only the turns above it" do
      scribe = seeded(digests.first(2))

      scribe.catch_up(timeline)

      expect(of_type("turn").map { |record| record.fetch("digest") }).to eq(digests.last(2))
    end

    # The check walks the seed, so it has to be worth its cost: it runs against
    # the FIRST chain that can adjudicate it and never again. Per session, not
    # per ask -- which is exactly the budget the old filtered walk blew.
    it "checks the seed once, leaving later catch_ups at the bounded cost" do
      chain = chain_of(40)
      scribe = described_class.new(journal:, context:, toolset:, workspace:,
                                   written: chain.to_a.map(&:digest), sections: SessionSections.complete)
      scribe.catch_up(chain)
      grown = chain.commit(role: :user, content: text("more"))

      expect(count_dag_reads { scribe.catch_up(grown) }).to eq(2)
    end

    def chain_of(length)
      (1..length).inject(CoreGraph.timeline) do |built, index|
        built.commit(role: :user, content: text("turn #{index}"))
      end
    end
  end

  # Panel probe (Evans): the append point must track the last record that
  # LANDED, not the last one the batch intended to write. A journal that dies
  # partway -- ENOSPC, EIO -- is a live path, not a thought experiment: a
  # {Middleware::JournalTurns} failure tears the ask into {CLI::Repl}'s
  # `record_interruption`, which catches the same scribe up again.
  describe "a journal that dies partway through a catch_up" do
    it "leaves the append point on the last landed turn, so the retry re-writes none of them" do
      flaky = FlakySessionJournal.new(fail_after: 3) # the header and two turns land; the third raises
      scribe = described_class.new(journal: flaky, context:, toolset:, workspace:, sections: SessionSections.complete)
      expect { scribe.catch_up(timeline) }.to raise_error(IOError)
      flaky.recover

      scribe.catch_up(timeline)

      expect(flaky.turn_digests).to eq(timeline.to_a.map(&:digest))
    end
  end

  describe "an open session is recognizable (simulated SIGKILL: the process just stops)" do
    it "has a header with no anchor, no session_closed, and every turn still re-commits" do
      scribe.catch_up(timeline)

      expect(of_type("session").first).not_to have_key("head")
      expect(of_type("session_closed")).to be_empty
      expect(of_type("run_interrupted")).to be_empty
      expect(recommit_verifies?).to be(true)
    end
  end

  describe "graceful close anchors the head" do
    it "writes a session_closed carrying the final head digest and the reason" do
      scribe.catch_up(timeline)
      scribe.close(reason: :exit)

      closed = of_type("session_closed")
      expect(closed.size).to eq(1)
      expect(closed.first).to include("head" => timeline.head_digest, "reason" => "exit")
    end

    it "defaults the anchor to the last caught-up head, so a closer need not repeat it" do
      scribe.catch_up(timeline)
      scribe.close(reason: :grace_expired)

      expect(of_type("session_closed").first).to include("head" => timeline.head_digest,
                                                         "reason" => "grace_expired")
    end

    it "rejects a reason outside the enum, loudly, before anything lands" do
      expect { scribe.close(reason: :kaput) }.to raise_error(ArgumentError, /reason must be one of/)
    end
  end

  # Panel probe D (Torvalds/Evans): dedupe-by-digest alone would append a
  # diverged tip AFTER the old chain -- on-disk records that only fail at LOAD
  # time, as Corrupt, far from the bug. The refusal must be write-time loud.
  describe "a rewound or diverged timeline is refused at write time" do
    it "raises the named refusal, the file unchanged past the last good record" do
      scribe.catch_up(timeline)
      before = journal_io.string.dup
      diverged = timeline.rewind(2).commit(role: :user, content: text("other path"))

      expect { scribe.catch_up(diverged) }
        .to raise_error(Lain::SessionRecord::Scribe::Diverged, /does not extend the written chain/)
      expect(journal_io.string).to eq(before)
    end

    it "refuses a plain rewind too -- moving the append point backward is the same corruption" do
      scribe.catch_up(timeline)

      expect { scribe.catch_up(timeline.rewind(1)) }
        .to raise_error(Lain::SessionRecord::Scribe::Diverged)
    end

    it "still accepts the same head twice (idempotent) and a straight extension" do
      scribe.catch_up(timeline)
      scribe.catch_up(timeline)
      grown = timeline.commit(role: :user, content: text("more"))

      expect { scribe.catch_up(grown) }.not_to raise_error
      expect(of_type("turn").last.fetch("digest")).to eq(grown.head_digest)
    end
  end

  # {Scribe#rewound} is the ONE sanctioned backward move -- it announces
  # the rewind as an additive `rewound` record, so the {Diverged} raise above
  # keeps guarding every divergence that was NOT announced through it.
  describe "#rewound -- the announced backward move" do
    it "appends rewound {from:, to:} and moves the append point so post-rewind turns extend the target" do
      scribe.catch_up(timeline)
      target = timeline.rewind(2)

      scribe.rewound(to: target.head_digest)
      retried = target.commit(role: :user, content: text("try again"))
      scribe.catch_up(retried)

      expect(of_type("rewound"))
        .to contain_exactly(a_hash_including("type" => "rewound", "from" => timeline.head_digest,
                                             "to" => target.head_digest))
      expect(of_type("turn").last.fetch("digest")).to eq(retried.head_digest)
      expect(journal_io).to be_valid_ndjson
    end

    # The parent-hole this seam closes: a rewind-and-retry that re-commits
    # IDENTICAL content yields an identical digest, which the skip-set would
    # swallow -- the record would then jump from the rewound checkout straight
    # to a turn whose parent record never re-landed. Pruning the skip-set
    # above the target makes the re-made turn a fresh append in file order.
    it "prunes the skip-set above the target: an identical re-commit re-lands after the rewound record" do
      scribe.catch_up(timeline)

      scribe.rewound(to: timeline.rewind(1).head_digest)
      scribe.catch_up(timeline)

      expect(of_type("turn").size).to eq(5)
      expect(of_type("turn").last.fetch("digest")).to eq(timeline.head_digest)
      expect(records.map { |record| record.fetch("type") }).to eq(%w[session turn turn turn turn rewound turn])
    end

    it "anchors a graceful close at the post-rewind head" do
      scribe.catch_up(timeline)
      target = timeline.rewind(2)

      scribe.rewound(to: target.head_digest)
      scribe.close(reason: :exit)

      expect(of_type("session_closed").first).to include("head" => target.head_digest)
    end

    it "rewinds to the empty session with to: nil, the whole chain re-recordable" do
      scribe.catch_up(timeline)

      scribe.rewound(to: nil)
      scribe.catch_up(timeline)

      expect(of_type("rewound").first).to include("from" => timeline.head_digest, "to" => nil)
      expect(of_type("turn").size).to eq(8)
    end

    # Panel (Aaron): the prune, end to end through Scribe -> Loader,
    # twice over -- the same digest must re-land after EACH rewound record,
    # and the file must fold.
    it "double rewind with identical re-commits: the digest re-lands after each rewound and the file folds" do
      scribe.catch_up(timeline)
      scribe.rewound(to: timeline.rewind(1).head_digest)
      scribe.catch_up(timeline)
      scribe.rewound(to: timeline.rewind(1).head_digest)
      scribe.catch_up(timeline)

      expect(of_type("turn").count { |record| record["digest"] == timeline.head_digest }).to eq(3)
      loaded = Lain::Bench::Session::Loader.new(records).recording
      expect(loaded.timeline.head_digest).to eq(timeline.head_digest)
    end

    it "refuses a target never written to this record, the file unchanged" do
      scribe.catch_up(timeline)
      before = journal_io.string.dup

      expect { scribe.rewound(to: "blake3:#{"f" * 64}") }
        .to raise_error(Lain::SessionRecord::Scribe::Diverged, /never/)
      expect(journal_io.string).to eq(before)
    end

    it "keeps refusing an UNANNOUNCED divergence after a legitimate rewound -- the announce is per move" do
      scribe.catch_up(timeline)
      scribe.rewound(to: timeline.rewind(1).head_digest)
      diverged = timeline.rewind(3).commit(role: :user, content: text("other path"))

      expect { scribe.catch_up(diverged) }
        .to raise_error(Lain::SessionRecord::Scribe::Diverged, /does not extend the written chain/)
    end
  end

  # A fold replaces the unanswered prompt at the head with one turn cut from
  # its parent. The retreat and the replacement land as ONE write: a crash
  # between two records would resume onto a chain holding neither prompt.
  describe "#replaced -- a retreat and its replacement, as one write" do
    let(:stranded) { timeline.commit(role: :user, content: text("unanswered")) }
    let(:folded) { timeline.commit(role: :user, content: text("unanswered") + text("and this")) }

    it "writes the rewound record and the replacement's turns in one journal write" do
      scribe.catch_up(stranded)
      writes = []
      allow(journal_io).to(receive(:write).and_wrap_original do |original, bytes|
        writes << bytes and original.call(bytes)
      end)

      scribe.replaced(to: timeline.head_digest, with: folded)

      expect(writes.size).to eq(1)
      expect(records.last(2).map { |record| record["type"] }).to eq(%w[rewound turn])
      expect(of_type("rewound").last).to include("from" => stranded.head_digest, "to" => timeline.head_digest)
      expect(Lain::Bench::Session::Loader.new(records).recording.timeline.head_digest).to eq(folded.head_digest)
    end

    # The retreat names the turn it precedes, so a reader can refuse to apply
    # a retreat whose replacement never landed. An ordinary rewind names none.
    it "names the replacement's first turn on the retreat, and an ordinary rewind names nothing" do
      scribe.catch_up(stranded)
      scribe.replaced(to: timeline.head_digest, with: folded)
      scribe.rewound(to: timeline.head_digest)

      retreat, rewind = of_type("rewound")
      expect(retreat).to include("then" => folded.head_digest)
      expect(rewind).not_to have_key("then")
    end

    it "extends from the replacement afterwards, and can replace back" do
      scribe.catch_up(stranded)
      scribe.replaced(to: timeline.head_digest, with: folded)

      scribe.replaced(to: timeline.head_digest, with: stranded)
      scribe.catch_up(stranded.commit(role: :assistant, content: text("answered")))

      expect(Lain::Bench::Session::Loader.new(records).recording.timeline.to_a.map(&:role).last(2))
        .to eq(%w[user assistant])
    end

    it "refuses a target never written, or a replacement that does not stand on it, the file unchanged" do
      scribe.catch_up(stranded)
      before = journal_io.string.dup

      expect { scribe.replaced(to: "blake3:#{"f" * 64}", with: folded) }
        .to raise_error(Lain::SessionRecord::Scribe::Diverged, /never/)
      elsewhere = stranded.rewind(3).commit(role: :user, content: text("x"))
      expect { scribe.replaced(to: timeline.rewind(1).head_digest, with: elsewhere) }
        .to raise_error(Lain::SessionRecord::Scribe::Diverged, /does not stand on/)
      expect(journal_io.string).to eq(before)
    end
  end

  describe "a run that a stop beat" do
    it "marks run_interrupted anchored at the last committed turn" do
      scribe.catch_up(timeline)
      scribe.interrupted(reason: :torn)

      expect(of_type("run_interrupted").first).to include("head" => timeline.head_digest, "reason" => "torn")
    end

    # The record has to carry WHY, not just that: a Ctrl-C, an expired grace
    # window and a provider that went quiet are three different failures, and
    # the file was previously unable to tell a reader which one it held.
    it "carries the reason it was handed, so a reader can tell the three stops apart" do
      scribe.catch_up(timeline)
      scribe.interrupted(reason: :stalled_stream)

      expect(of_type("run_interrupted").first).to include("reason" => "stalled_stream")
    end
  end

  describe "ask_human Q&A survives (observed ChainWriter, not a Timeline walk)" do
    let(:parent) { CoreGraph.timeline(store:).commit(role: :user, content: text("ask me")) }

    it "journals both :message events as `message` records, every envelope+body field pinned" do
      writer = Lain::EventLog::ChainWriter.new(observer: scribe)

      question = writer.put(parent, kind: :message, from: parent.correlation, to: "human",
                                    causal_parents: [parent.head_digest], body: { "question" => "which file?" })
      answer = writer.put(parent, kind: :message, from: "human", to: parent.correlation,
                                  causal_parents: [question.digest], body: { "answer" => "the readme" })

      messages = of_type("message")
      expect(messages.size).to eq(2)
      expect(messages.first).to include(
        "digest" => question.digest, "kind" => "message", "from" => parent.correlation,
        "to" => "human", "payload" => { "question" => "which file?" },
        "causal_parents" => question.causal_parents, "correlation" => question.correlation
      )
      expect(messages.last).to include(
        "digest" => answer.digest, "from" => "human", "to" => parent.correlation,
        "payload" => { "answer" => "the readme" }, "causal_parents" => [question.digest]
      )
    end

    it "records a :spawn event under the same additive `message` type, kind distinguishing it" do
      writer = Lain::EventLog::ChainWriter.new(observer: scribe)
      spawn = writer.put(parent, kind: :spawn, from: parent.correlation, to: nil,
                                 causal_parents: [parent.head_digest], body: { "spawned_from" => parent.head_digest })

      expect(of_type("message").first).to include("digest" => spawn.digest, "kind" => "spawn", "to" => nil)
    end

    # The live inbox surfaces (nvim's lain://inbox, StatusFeed) fold Q/A
    # records off the telemetry tee, so the scribe routes its message records
    # through an injected sink when one is given -- ROUTED, not duplicated:
    # the tee's journal leg IS the session journal, so the record lands in the
    # file exactly once, and each live sink sees the same record.
    it "routes message records through an injected message_journal (a tee) with single delivery to the file" do
      sink = []
      tee = Lain::CLI::JournalTee.new(journal, sink)
      routed = described_class.new(journal:, context:, toolset:, workspace:, message_journal: tee,
                                   sections: SessionSections.complete)
      writer = Lain::EventLog::ChainWriter.new(observer: routed)

      question = writer.put(parent, kind: :message, from: parent.correlation, to: "human",
                                    causal_parents: [parent.head_digest], body: { "question" => "which file?" })

      expect(of_type("message").size).to eq(1) # the journal got it ONCE, via the tee's journal leg
      expect(of_type("message").first).to include("digest" => question.digest)
      expect(sink.size).to eq(1)
      expect(sink.first).to be_a(Lain::Telemetry::Message)
      expect(sink.first).to have_same_digest_as(question)
    end

    # Turn records are unaffected by the routing: they are record data, not
    # live-view telemetry, and stay on the journal directly.
    it "keeps turn records on the session journal even when a message_journal is injected" do
      sink = []
      routed = described_class.new(journal:, context:, toolset:, workspace:,
                                   message_journal: Lain::CLI::JournalTee.new(journal, sink),
                                   sections: SessionSections.complete)

      routed.catch_up(timeline)

      expect(of_type("turn").size).to eq(4)
      expect(sink).to be_empty
    end

    # The escalation this seam exists to close: a scribe that raises must not be
    # swallowed. The ChainWriter's pinned contract is that the raise propagates
    # AFTER the Store write lands, so the record loss is loud, never silent.
    it "propagates a scribe failure out of the ChainWriter, the write already landed" do
      broken = described_class.new(journal:, context:, toolset:, workspace:, sections: SessionSections.complete)
      def broken.call(_event) = raise("scribe down")
      writer = Lain::EventLog::ChainWriter.new(observer: broken)

      expect { writer.put(parent, kind: :message, from: "a", to: "b", causal_parents: [], body: {}) }
        .to raise_error("scribe down")
      expect(store.key?(parent.head_digest)).to be(true)
    end
  end
end

# The read side of Session's journaling. A journal that never
# saw a session_read/todo_snapshot/memory_root record (an older recording, or
# a run with no reads/writes) replays to the corresponding neutral state --
# the same tolerant zero-record precedent Bench::Session::MemoryReplay itself
# already sets for a memory_root-free chain.
RSpec.describe Lain::SessionRecord::Replay do
  let(:context) { CoreGraph.context(system: "be terse") }
  let(:toolset) { CoreGraph.toolset }
  let(:workspace) { Lain::Workspace.empty }
  let(:journal_io) { StringIO.new }
  let(:journal) { Lain::Journal.new(io: journal_io) }

  def todo(content, status) = Struct.new(:content, :status).new(content, status)

  # The chain a record with no turn records resumes onto.
  def empty_chain = CoreGraph.timeline

  def replayed_session(source = journal_io.string.each_line)
    described_class.new(source).session(on: empty_chain)
  end

  # Reads and todos round-trip.
  describe "reads and todos round-trip" do
    it "answers read? true for every recorded path and renders the LAST todo list only" do
      journaled = Lain::Session.new(journal:)
      journaled.record_read("/tmp/a.rb")
      journaled.record_read("/tmp/b.rb")
      journaled.write_todos([todo("first pass", "in_progress")])
      journaled.write_todos([todo("second pass", "completed")])

      fresh = replayed_session

      expect(fresh.read?("/tmp/a.rb")).to be(true)
      expect(fresh.read?("/tmp/b.rb")).to be(true)
      expect(fresh.read?("/tmp/never.rb")).to be(false)
      expect(fresh.reminders).to eq(["Current todo list:\n- [completed] second pass"])
    end

    it "accepts already-parsed Hash entries, not only raw NDJSON lines (the Journal.parse duck)" do
      journaled = Lain::Session.new(journal:)
      journaled.record_read("/tmp/a.rb")

      hashes = journal_records(journal_io)

      expect(replayed_session(hashes).read?("/tmp/a.rb")).to be(true)
    end

    it "skips foreign records the parse duck answers nil for" do
      journaled = Lain::Session.new(journal:)
      journaled.record_read("/tmp/a.rb")
      lines = ["not json at all\n", "[1, 2, 3]\n"] + journal_io.string.each_line.to_a

      expect(replayed_session(lines).read?("/tmp/a.rb")).to be(true)
    end

    # Completeness has to survive the round trip, or a resumed run could
    # clobber lines the model never saw.
    describe "read completeness round-trips" do
      def journaled = Lain::Session.new(journal:)

      it "replays a partial read as partial, not as a whole read" do
        journaled.record_read("/tmp/secret.rb", lines: 1..10)

        fresh = replayed_session

        expect(fresh.read?("/tmp/secret.rb")).to be(false)
        expect(fresh.partially_read?("/tmp/secret.rb")).to be(true)
      end

      # Two lines folding to one final state -- the end state is what a resume
      # has to reconstruct, not the line count.
      it "replays two windows that add up as complete" do
        writer = journaled
        writer.record_read("/tmp/a.rb", lines: 1..10)
        writer.record_read("/tmp/a.rb", lines: 11..)

        expect(replayed_session.read?("/tmp/a.rb")).to be(true)
      end

      # The security property: the refusal has to survive the resume, or the
      # boundary only holds within a single process.
      it "still refuses edit_file after replaying a partial read", :seam do
        in_tmpdir do |dir|
          path = File.join(dir, "hello.txt")
          File.write(path, "hello world")
          journaled.record_read(path, lines: 1..1)

          invocation = Lain::Tool::Invocation.new(tool_use_id: "tu_1", context: replayed_session)

          expect do
            Lain::Tools::EditFile.new.call({ path:, old_string: "hello", new_string: "goodbye" }, invocation)
          end.to raise_error(Lain::Tool::ContractViolation)
          expect(File.read(path)).to eq("hello world")
        end
      end

      # A MASK replays from `source_masked`, not from `session_read`, and it has
      # to: `record_read` by construction cannot reach the masked set -- so the
      # whole read
      # `Tools::ReadFile` records BELOW the middleware would win on replay and a
      # resumed session would permit the write a mask exists to refuse. This is
      # the record `Middleware::RedactSecretReads` already writes.
      it "replays a masked read as masked, not as the whole read recorded under it" do
        journaled.record_read("/tmp/.env")
        journal << Lain::Telemetry::SourceMasked.new(tool_use_id: "tu_1", kind: :file, key: "/tmp/.env",
                                                     regions: 2, released: 0)

        fresh = replayed_session

        expect(fresh.read?("/tmp/.env")).to be(false)
        expect(fresh.withheld?(Lain::Session::Withheld::Source.file("/tmp/.env"))).to be(true)
      end

      # A `source_masked` with no `session_read` beside it still masks. This is
      # what makes the redaction the RECORD of the mask rather than a modifier
      # on a read line: a salvaged journal that lost the read still rebuilds the
      # refusal.
      it "masks from the redaction alone, with no session_read to modify" do
        fresh = replayed_session([{ "type" => "source_masked", "tool_use_id" => "t", "kind" => "file",
                                    "key" => "/tmp/.env", "regions" => 1, "released" => 0 }])

        expect(fresh.withheld?(Lain::Session::Withheld::Source.file("/tmp/.env"))).to be(true)
        expect(fresh.read?("/tmp/.env")).to be(false)
      end

      # The FOLD order, not the journal order: `restore_reads` always folds
      # reads-then-redactions, so varying the entries' order in the file exercises
      # one path twice and proves nothing. What has to hold is that the read-set
      # itself reaches the same state either way -- that is the add-only property
      # the fixed fold order is allowed to rely on, and it belongs to
      # {Lain::Session}, which is where it is driven from.
      it "reaches the same state whichever order the two facts are applied in" do
        masked_first = Lain::Session.new.record_withheld(Lain::Session::Withheld::Source.file("/tmp/.env")).record_read("/tmp/.env")
        read_first = Lain::Session.new.record_read("/tmp/.env").record_withheld(Lain::Session::Withheld::Source.file("/tmp/.env"))

        [masked_first, read_first].each do |fresh|
          expect(fresh.read?("/tmp/.env")).to be(false)
          expect(fresh.withheld?(Lain::Session::Withheld::Source.file("/tmp/.env"))).to be(true)
        end
      end

      # The security property, on the tool that destroys rather than clobbers:
      # a resumed write_file over a masked file would replace the secret on disk
      # with the placeholder the model was shown.
      it "still refuses write_file after replaying a masked read", :seam do
        in_tmpdir do |dir|
          path = File.join(dir, ".env")
          File.write(path, "API_KEY=sk-ant-api03-QZ9vK2mR7xT4wL8nB3jH6yD1sA5fG0pE\n")
          journaled.record_read(path)
          journal << Lain::Telemetry::SourceMasked.new(tool_use_id: "tu_1", kind: :file, key: path, regions: 1,
                                                       released: 0)

          invocation = Lain::Tool::Invocation.new(tool_use_id: "tu_2", context: replayed_session)

          expect do
            Lain::Tools::WriteFile.new.call({ "path" => path, "content" => "API_KEY=<redacted:1>\n" }, invocation)
          end.to raise_error(Lain::Tool::ContractViolation, /read only in part/)
          expect(File.read(path)).to include("sk-ant-api03")
        end
      end

      # A memory item read masked before the resume must not be rewritten after
      # it, though the resumed model never reads it again.
      it "refuses a memory_write to an item read masked before the resume" do
        index = Lain::Memory::Index.empty.write(
          Lain::Memory::Item.new(id: "db-creds", description: "d", body: "DB_PASSWORD=hunter2pass\n")
        )
        reader = Lain::Middleware::RedactSecretReads.new(identity: Lain::Sensitivity::Secrets::Identity.new(pairs: []),
                                                         ledger: Lain::Sensitivity::Ledger.new, journal:,
                                                         queue: Lain::Middleware::RedactSecretReads::Unqueued.instance)
        read = Lain::Effect::ToolCall.new(tool_use_id: "tu_r", name: "memory_read", input: { "id" => "db-creds" })
        reader.call({ effect: read, context: Lain::Session.new(journal:) }) do |inner|
          inner.merge(result: Lain::Tools::MemoryRead.new(index:).call(inner.fetch(:effect).input))
        end

        emptied = { "id" => "db-creds", "description" => "d", "body" => "DB_PASSWORD=" }
        rewrite = Lain::Effect::ToolCall.new(tool_use_id: "tu_w", name: "memory_write", input: emptied)
        refused = Lain::Middleware::RefuseSecretWrites.new.call({ effect: rewrite, context: replayed_session }) do
          raise "the rewrite reached the store"
        end

        expect(refused.fetch(:result)).to have_attributes(is_error: true, content: /read masked this session/)
      end

      it "replays a memory source_masked record alone, for its id only" do
        fresh = replayed_session([{ "type" => "source_masked", "tool_use_id" => "t", "kind" => "memory",
                                    "key" => "db-creds", "regions" => 1, "released" => 0 }])

        expect(fresh.withheld?(Lain::Session::Withheld::Source.memory("db-creds"))).to be(true)
        expect(fresh.withheld?(Lain::Session::Withheld::Source.memory("other"))).to be(false)
      end

      # A record with no span says nothing about how much of the file was seen,
      # and guessing a whole read is the unsafe direction: it is refused as the
      # corrupt record it is, which a resume turns into "cannot resume".
      it "refuses a read record that carries no span, as a corrupt session record" do
        spanless = [{ "type" => "session_read", "path" => "/tmp/old.rb", "identity" => {}, "tool_use_id" => nil }]

        expect { replayed_session(spanless) }
          .to raise_error(Lain::Bench::Session::Corrupt, /session_read .*missing keywords: :lines/)
      end
    end

    it "replays cleanly to empty run-state from a journal with no session_read/todo_snapshot records" do
      CoreGraph.scribe(journal:, context:, toolset:, workspace:)

      fresh = replayed_session

      expect(fresh.read?("/tmp/anything.rb")).to be(false)
      expect(fresh.reminders).to eq([])
    end
  end

  # The manifest pair needs no new record -- reconstructed through the
  # existing Bench::Session::MemoryReplay root, over the SAME turn/memory_root
  # records a memory-bearing run already journals.
  describe "the manifest pair needs no new record" do
    it "reconstructs manifest reminders through the existing MemoryReplay root" do
      recorder = Lain::Memory::Recorder.new
      memory_toolset = CoreGraph.toolset([Lain::Tools::MemoryWrite.new(recorder:, author: Lain::Memory::Author.chat)])
      memory_journal = Lain::Memory::JournalMemoryRoot.new(journal:, recorder:)
      input = { "id" => "aspirin-dosing", "description" => "Aspirin dosing bounds", "body" => "40mg/kg max" }
      usage = Lain::Usage.new(input_tokens: 10, output_tokens: 5)
      responses = [tool_response(["tu_1", "memory_write", input], usage:, model: "claude-opus-4-8"),
                   text_response("done", usage:, model: "claude-opus-4-8")]

      agent, = record_journaled_run(responses, journal: memory_journal, toolset: memory_toolset, context:,
                                               workspace:)
      CoreGraph.scribe(journal:, context:, toolset: memory_toolset, workspace:)
               .catch_up(agent.timeline)

      expect(replayed_session.reminders.last).to include("aspirin-dosing | Aspirin dosing bounds")
    end
  end
end

# The turn record's causal edge. `causal_parents` is part of the content
# address (Event#payload), so a record that drops it cannot be re-committed back
# to its own digest -- and the empty set writes NO key, `resumed_from`'s idiom,
# so every turn without a causal edge stays byte-identical to what this writer
# emitted before the field existed.
RSpec.describe Lain::SessionRecord do
  let(:store) { CoreGraph.store }

  def text(body) = [{ "type" => "text", "text" => body }]

  def message(to:, body:)
    Lain::Dag::Factory.event(kind: :message, body: { "text" => body }, from: "human", to:).tap do |event|
      store.put(event.carried_payload)
      store.put(event)
    end
  end

  describe ".header_of" do
    around do |example|
      Dir.mktmpdir("lain-header-of") { |dir| @dir = dir and example.run }
    end

    def session_file(name, *records)
      path = File.join(@dir, name)
      File.write(path, records.map { |record| "#{JSON.generate(record)}\n" }.join)
      path
    end

    it "answers the header of a session file whose first record is one" do
      header = { "type" => "session", "model" => "m" }
      path = session_file("s.ndjson", header, { "type" => "turn" })

      expect(described_class.header_of(path)).to eq(header)
    end

    it "answers nil for an empty file and for a path that does not exist" do
      expect([described_class.header_of(session_file("empty.ndjson")),
              described_class.header_of(File.join(@dir, "none.ndjson"))]).to eq([nil, nil])
    end
  end

  # A turn with no causal parents is unchanged -- proven as BYTES, against
  # a COMMITTED fixture recorded before this field existed. Its first turn line
  # is re-committed from its own recorded content and re-journaled under its own
  # recorded timestamp; anything but a byte-for-byte match means the format
  # moved under every session already on disk.
  # The one rule both the resume pick and the Loader ask, so a file the pick
  # answers with is never one the Loader then refuses.
  describe ".current_format?" do
    it "accepts a header recording this format" do
      expect(described_class.current_format?({ "format" => Lain::SessionRecord::FORMAT })).to be(true)
    end

    it "refuses a missing key, another number, and the right number as a String" do
      expect([{}, { "format" => 1 }, { "format" => Lain::SessionRecord::FORMAT.to_s }].map do |header|
        described_class.current_format?(header)
      end)
        .to eq([false, false, false])
    end
  end

  describe ".turn, for a turn with no causal parents" do
    fixture = File.expand_path("../fixtures/sessions/variance/one.ndjson", __dir__)

    let(:line) { File.readlines(fixture).find { |raw| JSON.parse(raw)["type"] == "turn" } }
    let(:recorded) { JSON.parse(line) }

    let(:turn) do
      CoreGraph.timeline(store:)
               .commit(role: recorded.fetch("role"), content: recorded.fetch("content"),
                       meta: recorded.fetch("meta"))
               .head
    end

    it "re-journals byte-identically to the committed pre-change record" do
      io = StringIO.new
      Lain::Journal.new(io:, clock: -> { recorded.fetch("ts") }) << described_class.turn(turn)

      expect(io.string).to eq(line)
    end

    it "writes no causal_parents key at all: absence, never an empty value" do
      expect(described_class.turn(turn)).not_to have_key("causal_parents")
    end
  end

  # The writer half; the fold back is spec'd in bench/session/chain_fold_spec.
  describe ".turn, for a turn that folded two messages" do
    let(:asked) { message(to: "human", body: "which dose?") }
    let(:answered) { message(to: "agent", body: "81 mg") }

    let(:turn) do
      CoreGraph.timeline(store:)
               .commit(role: :user, content: text("what is the aspirin dosing?"))
               .commit(role: :assistant, content: text("81 mg"),
                       causal_parents: [asked.digest, answered.digest])
               .head
    end

    it "records both parent digests, in the sorted order the content address holds them" do
      expect(described_class.turn(turn).fetch("causal_parents")).to eq([asked.digest, answered.digest].sort)
    end
  end
end

# Which context pipeline rendered the session. Written only when one was NAMED,
# `resumed_from`'s idiom again: a chat launched without the flag must keep
# writing the header every session on disk already has.
RSpec.describe Lain::SessionRecord, ".header" do
  def sections(**given) = SessionSections.complete(**given)

  let(:toolset) { CoreGraph.toolset }

  def header(context)
    described_class.header(context:, toolset:, writer: CoreGraph::NO_WRITER, sections: SessionSections.complete)
  end

  it "names the pipeline a context was built under" do
    named = Lain::CLI::ContextPipeline.named("prune+cache-breakpoints").context(model: "m", max_tokens: 8)

    expect(header(named)).to include("context_pipeline" => "prune+cache-breakpoints")
  end

  it "lays the sections after the context's own keys in a fixed order" do
    context = Lain::CLI::ContextPipeline.named("prune+cache-breakpoints").context(model: "m", max_tokens: 8,
                                                                                  effort: "low")
    sections = sections(profile: { "provider" => "ollama" }, compaction: { "compact_schedule" => "idle" },
                        arms: { "confine" => "workspace" }, middleware: { "project" => "d1" },
                        provenance: { "provenance" => { "harness" => "h" } })
    record = described_class.header(context:, toolset:, sections:, resumed_from: { "file" => "a" },
                                    writer: Lain::Liveness::Writer.current)

    expect(record.keys.last(9)).to eq(%w[context_pipeline effort provider compact_schedule arms middleware provenance
                                         writer resumed_from])
  end

  it "records the effort a context carries, and no key without one" do
    with = Lain::Context.new(model: "m", max_tokens: 8, effort: "low")

    expect(header(with)).to include("effort" => "low")
    expect(header(Lain::Context.new(model: "m", max_tokens: 8))).not_to have_key("effort")
  end

  it "writes no context_pipeline key for a context no name was given" do
    expect(header(Lain::Context.new(model: "m", max_tokens: 8))).not_to have_key("context_pipeline")
  end

  # Every writer is a process a reader may ask after, so a header that forgets
  # to say which one is refused where it is built.
  it "refuses to build a header that names no writer" do
    expect { described_class.header(context: Lain::Context.new(model: "m", max_tokens: 8), toolset:, sections: SessionSections.complete) }
      .to raise_error(ArgumentError, /writer/)
  end

  it "records no writer field for a writer that is unrecorded" do
    expect(header(Lain::Context.new(model: "m", max_tokens: 8))).not_to have_key("writer")
  end

  # "turn" is what a run with no compaction configured schedules on, so every
  # writer records it rather than leaving the reader to guess from an absence.
  it "records the turn schedule when there is no compaction section" do
    expect(header(Lain::Context.new(model: "m", max_tokens: 8))).to include("compact_schedule" => "turn")
  end

  # A section with no schedule is a writer that forgot it, not a run without compaction.
  it "refuses a compaction section that names no schedule" do
    expect do
      described_class.header(context: Lain::Context.new(model: "m", max_tokens: 8), toolset:,
                             sections: sections(compaction: { "compact_fallback" => "none" }), writer: CoreGraph::NO_WRITER)
    end.to raise_error(ArgumentError, /compact_schedule/)
  end

  it "keeps the schedule the compaction section names" do
    expect(described_class.header(context: Lain::Context.new(model: "m", max_tokens: 8), toolset:,
                                  sections: sections(compaction: { "compact_schedule" => "idle" }), writer: CoreGraph::NO_WRITER))
      .to include("compact_schedule" => "idle")
  end

  describe "on a real launch" do
    include ChatLaunchProbe

    around do |example|
      Dir.mktmpdir("lain-session-header") do |dir|
        @root = File.realpath(dir)
        with_short_runtime_dir { example.run }
      end
    end

    def launched_header(options)
      _agent, records = launch_chat(options, root: @root)
      records.select { |record| record["type"] == described_class::HEADER_TYPE }.sole
    end

    it "names the pipeline the chat was launched with" do
      expect(launched_header(context_pipeline: "dedupe-tool-calls+default"))
        .to include("context_pipeline" => "dedupe-tool-calls+default")
    end

    it "writes no key when the chat was launched without the flag" do
      expect(launched_header({})).not_to have_key("context_pipeline")
    end

    it "records --no-compact and the turn schedule for a chat launched with it" do
      expect(launched_header(compact: false)).to include("compact" => false, "compact_schedule" => "turn")
    end

    it "writes no compact key for a chat launched without a compaction flag" do
      expect(launched_header({})).not_to have_key("compact")
    end

    # The argv goes through the exe's own flag band and profile resolution, so
    # the header holds what the launch really resolved: the typed fields, and
    # the environment's answer for the rest.
    it "records the profile it ran with: provider, api base, num_batch, and num_ctx as resolved" do
      load File.expand_path("../../exe/lain", __dir__) unless defined?(LainCLI)
      argv = %w[--provider ollama --api-base http://127.0.0.1:11434 --num-batch 2048]
      options = Thor::Options.new(LainCLI.commands.fetch("chat").options).parse(argv)
      profile = with_env("LAIN_NUM_CTX" => "8192", "LAIN_PROVIDER" => nil, "LAIN_API_BASE" => nil) do
        Lain::CLI::Exe::ModelFlags.profile(options)
      end

      expect(launched_header(profile.to_options))
        .to include("provider" => "ollama", "api_base" => "http://127.0.0.1:11434",
                    "num_batch" => 2048, "num_ctx" => 8192)
    end
  end
end
