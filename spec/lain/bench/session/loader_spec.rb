# frozen_string_literal: true

require "json"
require "stringio"

# Loader is the collaborator Session.load delegates the rebuild to: it folds
# parsed journal records back into a Recording, re-committing every turn so
# content-addressing doubles as the integrity check. Session_spec covers the
# seam end to end; this pins the Loader directly -- constructed from entries,
# not reached through Session.load -- so the unit has its own coverage.
RSpec.describe Lain::Bench::Session::Loader do
  let(:toolset) { Lain::Toolset.new([EchoTool.new]) }
  let(:context) { Lain::Context.new(model: "claude-opus-4-8", max_tokens: 1024, system: "be terse") }
  let(:workspace) { Lain::Workspace.empty }
  let(:journal_io) { StringIO.new }
  let(:journal) { Lain::Journal.new(io: journal_io) }
  let(:usage) { Lain::Usage.new(input_tokens: 120, output_tokens: 30) }

  let(:run) do
    responses = [tool_response(["tu_1", "echo", { "text" => "hi" }], usage:, model: "claude-opus-4-8"),
                 text_response("done", usage:, model: "claude-opus-4-8")]
    record_journaled_run(responses, journal:, toolset:, context:, workspace:)
  end

  let(:agent) { run.first }
  let(:provider) { run.last }

  # The Loader's own input duck: the Journal.parse entries, here the raw NDJSON
  # lines Session.load hands it from a file the one session writer closed.
  def entries(compact_strategy: nil)
    compaction = compact_strategy.nil? ? {} : { "compact_strategy" => compact_strategy, "compact_schedule" => "turn" }
    write_session(agent.timeline, toolset:, compaction:)
    journal_io.string.each_line
  end

  def write_session(timeline, toolset:, compaction: {})
    Lain::SessionRecord::Scribe.new(journal:, context:, toolset:, workspace:,
                                    sections: SessionSections.complete(compaction:), writer: CoreGraph::NO_WRITER)
                               .catch_up(timeline).close(reason: :exit)
  end

  def recording = described_class.new(entries).recording

  describe "#recording round-trips a recorded session" do
    it "rebuilds the timeline to the recorded head digest" do
      expect(recording.timeline.head_digest).to eq(agent.timeline.head_digest)
    end

    it "rebuilds the baseline to the requests the provider actually received, in order" do
      expect(recording.baseline).to eq(provider.requests)
    end

    it "leaves a summarizer's request out of the baseline" do
      lines = entries.to_a
      sent = JSON.parse(lines.find { |line| line.include?('"request_sent"') })
      lines << "#{JSON.generate(sent.merge("requester" => "summarizer"))}\n"
      expect(described_class.new(lines).recording.baseline).to eq(provider.requests)
    end

    it "counts a request_sent with no requester as the agent's" do
      lines = entries.to_a
      expect(lines.join).not_to include("requester")
      expect(described_class.new(lines).recording.baseline).to eq(provider.requests)
    end

    it "rebuilds a toolset answering the recorded schema and the recorded context inputs" do
      rebuilt = recording
      expect(rebuilt.toolset.to_schema).to eq(toolset.to_schema)
      expect(rebuilt.context.model).to eq("claude-opus-4-8")
      expect(rebuilt.context.system).to eq("be terse")
      expect(rebuilt.context_class).to eq("Lain::Context")
    end

    it "folds capability_degraded records into the degraded set" do
      degraded = { "type" => "capability_degraded", "capability" => "prompt_caching" }
      lines = entries.to_a + ["#{JSON.generate(degraded)}\n"]
      expect(described_class.new(lines).recording.degraded).to include(:prompt_caching)
    end

    # The mode trajectory rides on the same journal the degraded set does, and
    # for the same reason: it is what makes two recordings comparable at all, so
    # a Recording that could not answer it left Compare's guard unable to fire.
    it "folds mode_switch records into the recorded mode trajectory" do
      flips = [flip("ask", "bypass"), flip("bypass", "ask")]
      lines = entries.to_a + flips.map { |record| "#{JSON.generate(record)}\n" }
      expect(described_class.new(lines).recording.mode.to_s)
        .to eq("checkout/ask → checkout/bypass → checkout/ask")
    end

    it "answers an unrecorded mode for a journal holding no mode_switch record" do
      expect(recording.mode).to eq(Lain::Compare::Mode::UNRECORDED)
    end

    # The header's own `compact_strategy` key, not folded off any journal
    # record: unlike `degraded` and `mode` it is written once, on the header
    # itself, so the Loader has nothing to fold -- only a key to read back.
    it "rebuilds the recorded compact_strategy from the header" do
      expect(described_class.new(entries(compact_strategy: "elide")).recording.compaction).to eq("elide")
    end

    it "answers nil compaction for a header carrying no compact_strategy key" do
      expect(recording.compaction).to be_nil
    end

    it "rebuilds the recorded compact_schedule from the header" do
      lines = entries.map do |line|
        record = JSON.parse(line)
        record.key?("context_class") ? JSON.generate(record.merge("compact_schedule" => "idle")) : line
      end
      expect(described_class.new(lines).recording.schedule).to eq("idle")
    end

    it "builds the compaction tally from the records it holds" do
      extra = [{ "type" => "compaction_decision", "summary_misses" => 3 },
               { "type" => "compaction_prepared" }, { "type" => "compaction_applied" },
               { "type" => "compaction_prepared" }].map { |r| "#{JSON.generate(r)}\n" }
      tally = described_class.new(entries.to_a + extra).recording.compaction_tally
      expect(tally).to have_attributes(summary_misses: 3, prepared: 2, applied: 1, unapplied: 1)
    end

    it "tallies no cost delta for a journal with no compaction records" do
      expect(recording.compaction_tally).to have_attributes(summary_misses: 0, prepared: 0, cost_delta: Lain::Compare::Cost::NONE)
    end

    it "rebuilds the recorded arms from the header" do
      lines = entries.map do |line|
        record = JSON.parse(line)
        record.key?("context_class") ? JSON.generate(record.merge("arms" => { "confine" => "workspace" })) : line
      end
      expect(described_class.new(lines).recording.arms).to eq("confine" => "workspace")
    end

    it "drops a retired round budget or dedup key rather than pooling it" do
      lines = entries.map do |line|
        record = JSON.parse(line)
        arms = { "round_budget" => "window", "round_dedup" => "off", "confine" => "workspace" }
        record.key?("context_class") ? JSON.generate(record.merge("arms" => arms)) : line
      end
      expect(described_class.new(lines).recording.arms).to eq("confine" => "workspace")
    end

    it "refuses a header whose arms hold a value outside an arm's set, rather than pooling it" do
      lines = entries.map do |line|
        record = JSON.parse(line)
        record.key?("context_class") ? JSON.generate(record.merge("arms" => { "confine" => "maybe" })) : line
      end
      expect { described_class.new(lines).recording }.to raise_error(Lain::CLI::Arms::Unknown, /confine "maybe"/)
    end

    it "answers empty arms for a header whose arms is null" do
      lines = entries.map do |line|
        record = JSON.parse(line)
        record.key?("context_class") ? JSON.generate(record.merge("arms" => nil)) : line
      end
      expect(described_class.new(lines).recording.arms).to eq({})
    end

    it "carries the arms the header recorded" do
      expect(recording.arms).to eq("confine" => "workspace", "tripwire" => "observe", "boundary" => "sandbox")
    end

    it "rebuilds compact false from a header recording compaction off" do
      lines = entries.map do |line|
        record = JSON.parse(line)
        record.key?("context_class") ? JSON.generate(record.merge("compact" => false)) : line
      end
      expect(described_class.new(lines).recording.compact).to be(false)
    end

    it "answers nil compact for a header carrying no compact key" do
      expect(recording.compact).to be_nil
    end

    it "rebuilds the opaque policy from the run_arms record" do
      extra = "#{JSON.generate("type" => "run_arms", "arms" => { "confine" => "workspace", "opaque" => "refused" })}\n"
      expect(described_class.new(entries.to_a + [extra]).recording.opaque).to eq("refused")
    end

    it "answers nil opaque for a journal with no run_arms record" do
      expect(recording.opaque).to be_nil
    end

    it "reads the turn schedule the header records for a run that configured no compaction" do
      expect(recording.schedule).to eq("turn")
    end

    def flip(from, to, **over)
      { "type" => "mode_switch", "from_scope" => "checkout", "from_approval" => from,
        "to_scope" => "checkout", "to_approval" => to }.merge(over)
    end

    # Folding the mode HERE puts the axis's own refusals on every session load,
    # not just the bench's: `lain chat --resume` (CLI::Resume#rebuild) and
    # Supervisor::Restart#replay both come through this class, and all three
    # callers rescue Corrupt BY NAME. A damaged flip escaping as a bare
    # Lain::Error or ArgumentError makes a chat session unresumable with a raw
    # backtrace over one bad line -- and interleaved records are ordinary under
    # fan-out, so this is a real input class.
    describe "a damaged mode_switch record" do
      def loaded_with(*flips)
        lines = entries.to_a + flips.map { |record| "#{JSON.generate(record)}\n" }
        described_class.new(lines).recording
      end

      it "refuses an unchainable pair as Corrupt, not as a bare Lain::Error" do
        expect { loaded_with(flip("ask", "bypass"), flip("ask", "bypass")) }
          .to raise_error(Lain::Bench::Session::Corrupt, /mode_switch/)
      end

      it "refuses an approval name off the roster as Corrupt, not as a bare ArgumentError" do
        expect { loaded_with(flip("ask", "autto")) }.to raise_error(Lain::Bench::Session::Corrupt, /autto/)
      end

      it "refuses a flip missing a side as Corrupt, not as a bare ArgumentError" do
        expect { loaded_with(flip("ask", "bypass").except("from_approval")) }
          .to raise_error(Lain::Bench::Session::Corrupt)
      end

      # The loader reads the record shape a mode is journaled in now, and no
      # other: a line carrying only `from`/`to` names no scope and no approval.
      it "refuses a record in the retired from/to shape as Corrupt" do
        expect { loaded_with({ "type" => "mode_switch", "from" => "manual", "to" => "bypass" }) }
          .to raise_error(Lain::Bench::Session::Corrupt, /from_scope and from_approval/)
      end
    end

    it "accepts already-parsed Hash entries, not only raw lines" do
      hashes = entries.map { |line| JSON.parse(line) }
      expect(described_class.new(hashes).recording.timeline.head_digest).to eq(agent.timeline.head_digest)
    end

    it "skips foreign records the parse duck answers nil for" do
      lines = ["not json at all\n", "[1, 2, 3]\n"] + entries.to_a
      expect(described_class.new(lines).recording.timeline.head_digest).to eq(agent.timeline.head_digest)
    end
  end

  # Committed before records were chained, so its lines carry no link and must load as they always did.
  describe "a chainless session fixture" do
    let(:fixture) { File.expand_path("../../../fixtures/sessions/variance/one.ndjson", __dir__) }
    let(:head) { "blake3:43dc5b323e09e9fb7f4c506177dbc22a828f73e2933cdb2d47fd8cedc1c65c41" }

    it "loads through Bench::Session.load with the head it always had" do
      expect(File.foreach(fixture).map { |line| JSON.parse(line) }).to all(satisfy { |record| !record.key?("prev") })
      expect(Lain::Bench::Session.load(fixture).timeline.head_digest).to eq(head)
    end
  end

  describe "the injectable context factory" do
    it "defaults to rebuilding a plain Context with the recorded transport fields (byte-identical)" do
      ctx = recording.context
      expect(ctx).to be_a(Lain::Context)
      expect(ctx.model).to eq("claude-opus-4-8")
      expect(ctx.system).to eq("be terse")
      expect(ctx.max_tokens).to eq(1024)
    end

    it "hands the recorded transport fields to a custom factory and uses the Context it returns" do
      seen = nil
      sentinel = Lain::Context.new(model: "custom-pipeline", max_tokens: 7)
      factory = lambda do |**fields|
        seen = fields
        sentinel
      end

      rebuilt = described_class.new(entries, context_factory: factory).recording

      expect(rebuilt.context).to be(sentinel)
      expect(seen).to include(model: "claude-opus-4-8", max_tokens: 1024, system: "be terse")
    end

    describe "a session recorded under an effort" do
      let(:context) { Lain::Context.new(model: "claude-opus-4-8", max_tokens: 1024, system: "be terse", effort: "low") }

      it "reloads with that effort, so a resume keeps sending it" do
        expect(recording.context.effort).to eq("low")
      end
    end

    describe "a session recorded without an effort" do
      it "reloads with none" do
        expect(recording.context.effort).to be_nil
      end
    end

    # A replay that rendered the default for a session recorded under another
    # pipeline would diverge from its own baseline and blame the harness.
    describe "a session recorded under a named pipeline" do
      let(:context) do
        Lain::CLI::ContextPipeline.named("prune").context(model: "claude-opus-4-8", max_tokens: 1024,
                                                          system: "be terse")
      end

      def rendered(ctx) = ctx.render(timeline: agent.timeline, toolset:, workspace:)

      it "reloads under that pipeline, not the default" do
        reloaded = recording.context

        expect(reloaded.pipeline_name).to eq("prune")
        expect(rendered(reloaded)).to have_same_digest_as(rendered(context))
        expect(rendered(reloaded))
          .not_to have_same_digest_as(rendered(Lain::Context.new(model: "claude-opus-4-8", max_tokens: 1024,
                                                                 system: "be terse")))
      end

      it "hands the recorded name to a custom factory beside the transport fields" do
        seen = nil
        factory = lambda do |**fields|
          seen = fields
          Lain::Context.new(model: "custom-pipeline", max_tokens: 7)
        end

        described_class.new(entries, context_factory: factory).recording

        expect(seen).to include(context_pipeline: "prune")
      end

      it "refuses a name the catalog does not hold as Corrupt, the class every loader caller rescues" do
        renamed = entries.map { |line| line.sub('"context_pipeline":"prune"', '"context_pipeline":"prune-v0"') }

        expect { described_class.new(renamed).recording }
          .to raise_error(Lain::Bench::Session::Corrupt) do |error|
            expect(error.message).to include('session header records context_pipeline "prune-v0"')
            expect(error.message).to include('unknown part "prune-v0"')
            expect(error.message).not_to include("--context-pipeline")
          end
      end
    end

    it "reloads a session recorded without a name under the default, naming none" do
      expect(recording.context.pipeline_name).to be_nil
    end
  end

  describe "integrity" do
    def forge(type)
      records = entries.map { |line| JSON.parse(line) }
      target = records.reverse.find { |record| record["type"] == type }
      yield target
      records
    end

    it "raises Corrupt naming the recorded digest when a turn's content was edited under it" do
      records = forge("turn") { |turn| turn["content"] = [{ "type" => "text", "text" => "forged" }] }
      digest = records.reverse.find { |r| r["type"] == "turn" }.fetch("digest")
      expect { described_class.new(records).recording }
        .to raise_error(Lain::Bench::Session::Corrupt, /#{Regexp.escape(digest)}/)
    end

    it "raises Corrupt naming the expected head when the tail turn is truncated" do
      records = entries.map { |line| JSON.parse(line) }
      records.delete(records.reverse.find { |r| r["type"] == "turn" })
      records.delete(records.reverse.find { |r| r["type"] == "request_sent" })
      expect { described_class.new(records).recording }
        .to raise_error(Lain::Bench::Session::Corrupt, /#{Regexp.escape(agent.timeline.head_digest)}/)
    end

    it "raises Corrupt when two session headers claim one journal" do
      records = entries.map { |line| JSON.parse(line) }
      duplicate = records.find { |record| record["type"] == "session" }
      expect { described_class.new(records + [duplicate]).recording }
        .to raise_error(Lain::Bench::Session::Corrupt, /header/)
    end

    it "raises Corrupt as another format, never as predating, when the header has no format key" do
      records = forge("session") { |header| header.delete("format") }
      expect { described_class.new(records).recording }
        .to raise_error(Lain::Bench::Session::Corrupt) { |error|
              expect(error.message).to match(/format nil.*format #{Lain::SessionRecord::FORMAT}/o)
              expect(error.message).not_to include("predates")
            }
    end

    it "raises Corrupt when the header names a format this loader does not read" do
      records = forge("session") { |header| header["format"] = Lain::SessionRecord::FORMAT + 1 }
      expect { described_class.new(records).recording }
        .to raise_error(Lain::Bench::Session::Corrupt, /format #{Lain::SessionRecord::FORMAT + 1}.*format #{Lain::SessionRecord::FORMAT}/)
    end

    it "refuses a format 1 file, whose masked reads it recorded as records no reader folds any more" do
      records = forge("session") { |header| header["format"] = 1 }
      expect { described_class.new(records).recording }
        .to raise_error(Lain::Bench::Session::Corrupt, /format 1.*format #{Lain::SessionRecord::FORMAT}/o)
    end

    it "refuses a format 3 file, saying it reads format 4" do
      records = forge("session") { |header| header["format"] = 3 }
      expect { described_class.new(records).recording }
        .to raise_error(Lain::Bench::Session::Corrupt, /records format 3; this loader reads format 4/)
    end

    where(:key) { [["compact_schedule"], ["extra"]] }
    with_them do
      it "raises Corrupt naming the key when a stamped header lacks it" do
        records = forge("session") { |header| header.delete(key) }
        expect { described_class.new(records).recording }
          .to raise_error(Lain::Bench::Session::Corrupt, /session header has no #{key} key/)
      end
    end

    it "raises Corrupt naming meta when a turn record lacks it" do
      records = forge("turn") { |turn| turn.delete("meta") }
      expect { described_class.new(records).recording }
        .to raise_error(Lain::Bench::Session::Corrupt, /turn record \d+ \(\w+\) has no meta key/)
    end

    it "raises Corrupt rather than fabricating a context when no header is present" do
      expect { described_class.new([]).recording }.to raise_error(Lain::Bench::Session::Corrupt, /header/)
    end
  end

  describe "the compaction_cut chain" do
    in_tmpdir(:@root)

    # A method, not a let: a backend binds 1 session, and the resumed examples record a second.
    def backend = compacting_backend(root: @root)
    let(:session) { Lain::Session.new(journal:) }
    let(:run) { record_compacted_run(journal:, session:, backend:, toolset:, context:, workspace:) }
    let(:records) { entries(compact_strategy: "elide").map { |line| JSON.parse(line) } }
    let(:cut_records) { records.select { |record| record["type"] == "compaction_cut" } }

    it "loads both cuts the run recorded, in recorded order, the second naming the first" do
      cuts = described_class.new(records).recording.cuts.compaction_cuts
      expect(cuts.map(&:digest)).to eq(cut_records.map { |record| record["digest"] })
      expect(cuts.last.parent).to eq(cuts.first.address)
    end

    # Resume and restart rebuild through this same door and never replay, so a cut they
    # cannot restore must not refuse the session they can.
    describe "a cut whose parent record is missing" do
      before { records.delete(cut_records.first) }

      it "still loads the recording" do
        expect(described_class.new(records).recording.timeline.head_digest).to eq(agent.timeline.head_digest)
      end

      it "raises Corrupt naming the compaction_cut chain when the cuts are read" do
        expect { described_class.new(records).recording.cuts }
          .to raise_error(Lain::Bench::Session::Corrupt, /compaction_cut record chain is incomplete/)
      end

      it "raises the same Corrupt from a dry replay" do
        expect { described_class.new(records).recording.dry_replay }
          .to raise_error(Lain::Bench::Session::Corrupt, /compaction_cut record chain is incomplete/)
      end
    end

    it "raises Corrupt naming the compaction_cut record when one has lost a field it is rebuilt from" do
      cut_records.last.delete("collapses")
      expect { described_class.new(records).recording.cuts }
        .to raise_error(Lain::Bench::Session::Corrupt, /compaction_cut record.*collapses/)
    end

    # Resumed the way `lain resume` resumes: the prior file's cuts restored into the new
    # session, which journals into the new file only what it commits from there on.
    describe "a resumed file whose new cut's parent lives in the prior file" do
      let(:prior) { records.map { |record| "#{JSON.generate(record)}\n" } }
      let(:resumed_io) { StringIO.new }
      let(:resumed_lines) do
        resumed_journal = Lain::Journal.new(io: resumed_io)
        resumed = Lain::SessionRecord::Replay.new(prior).session(on: agent.timeline)
        resumed.journals_into(resumed_journal)
        scribe = Lain::SessionRecord::Scribe.new(
          journal: resumed_journal, context:, toolset:, workspace:, writer: CoreGraph::NO_WRITER,
          sections: SessionSections.complete(compaction: backend.compaction_header),
          written: agent.timeline.to_a.map(&:digest),
          resumed_from: { "file" => "a.ndjson", "head" => agent.timeline.head_digest }
        )
        later, = record_compacted_run(journal: resumed_journal, session: resumed, backend:, toolset:, context:,
                                      workspace:,
                                      timeline: agent.timeline, rounds: 6)
        scribe.catch_up(later.timeline).close(reason: :exit)
        resumed_io.string.lines
      end
      let(:resolve) { ->(basename) { basename == "a.ndjson" ? prior : raise(basename) } }

      it "cuts against a parent the resumed file does not carry" do
        cuts = resumed_lines.map { |line| JSON.parse(line) }.select { |record| record["type"] == "compaction_cut" }
        expect(cuts.map { |cut| cut["parent"] }).to include(session.compaction_cuts.last.address)
      end

      it "loads through the door resume and restart rebuild from" do
        expect(described_class.new(resumed_lines, resolve:).recording.timeline.to_a.size)
          .to be > agent.timeline.to_a.size
      end

      it "restores the cuts of both files, the prior file's first" do
        recording = described_class.new(resumed_lines, resolve:).recording
        resumed_cuts = resumed_lines.map { |line| JSON.parse(line) }.select { |r| r["type"] == "compaction_cut" }
        expect(resumed_cuts).not_to be_empty
        expect(recording.cuts.compaction_cuts.map(&:digest))
          .to eq((cut_records + resumed_cuts).map { |record| record["digest"] })
      end
    end
  end

  # Seven collaborators each ask this Loader for their own record type, so
  # the discrimination is a partition built once at initialize, not a linear
  # re-scan of the whole record array per caller.
  describe "the record partition" do
    subject(:loader) { described_class.new(entries.to_a) }

    it "answers of_type from one partition built at initialize, not a fresh scan per call" do
      expect(loader.send(:of_type, "turn")).to be(loader.send(:of_type, "turn"))
    end

    it "still answers exactly the records of that type, in file order" do
      turns = loader.send(:of_type, "turn")

      expect(turns.map { |record| record["type"] }.uniq).to eq(["turn"])
      expect(turns.map { |record| record.fetch("digest") }).to eq(agent.timeline.to_a.map(&:digest))
    end

    it "answers [] for a type no record in this journal carries" do
      expect(loader.send(:of_type, "nothing_writes_this")).to eq([])
    end

    # One Array per type is now SHARED by every caller asking for it, so a
    # mutation would corrupt the other readers' view rather than staying local.
    it "hands out frozen groups, the empty answer included" do
      expect(loader.send(:of_type, "turn")).to be_frozen
      expect(loader.send(:of_type, "nothing_writes_this")).to be_frozen
    end
  end

  # What produced the run rides on the Recording so Variance can refuse to pool
  # runs that differ in it; each fact is read as the header or journal wrote it.
  describe "the run's provenance" do
    let(:provenance) do
      Lain::SessionRecord::Provenance.new(harness: "abc123+blake3:d1", tool_surface: "blake3:t1", effort: "high",
                                          policy: "blake3:p1", cwd: "/w/sub", root: "/w", home: "/h",
                                          weights: Lain::Provider::ModelIdentity.new(digest: "sha256:w1",
                                                                                     quant: "Q4_K_M"))
    end
    let(:writer) { Lain::Liveness::Writer.new(pid: 7, start: "0", host: "bench-a") }

    def provenanced_entries
      Lain::SessionRecord::Scribe.new(journal:, context:, toolset:, workspace:, writer:,
                                      sections: SessionSections.complete(provenance: provenance.to_header))
                                 .catch_up(agent.timeline).close(reason: :exit)
      journal_io.string.each_line
    end

    it "carries the header's provenance block as the Scribe wrote it" do
      expect(described_class.new(provenanced_entries).recording.provenance)
        .to eq(JSON.parse(JSON.generate(provenance.to_header)).fetch("provenance"))
    end

    it "carries the provenance block of a header written without a Provenance of its own" do
      expect(recording.provenance).to eq(SessionSections.complete.provenance.fetch("provenance"))
    end

    it "carries the host of the header's writer" do
      expect(described_class.new(provenanced_entries).recording.host).to eq("bench-a")
    end

    it "carries an unrecorded host for a header naming no writer" do
      expect(recording.host).to eq("unrecorded")
    end

    it "carries each model the agent's turn_usage records name, once, leaving a spawned child's out" do
      lines = entries.to_a
      usage_line = JSON.parse(lines.find { |line| line.include?('"turn_usage"') })
      lines << "#{JSON.generate(usage_line.merge("model" => "claude-haiku-4-5"))}\n"
      lines << "#{JSON.generate(usage_line.merge("model" => "qwen3:4b", "spawn" => "child"))}\n"
      expect(described_class.new(lines).recording.served_models).to eq(%w[claude-haiku-4-5 claude-opus-4-8])
    end

    it "leaves the judge's model out of the models that served the run" do
      lines = entries.to_a
      usage_line = JSON.parse(lines.find { |line| line.include?('"turn_usage"') })
      lines << "#{JSON.generate(usage_line.merge("model" => "qwen3:4b", "requester" => "auto_approver"))}\n"
      expect(described_class.new(lines).recording.served_models).to eq(%w[claude-opus-4-8])
    end

    it "carries the time its header line was stamped, and nil for a header with no ts" do
      records = entries.map { |line| JSON.parse(line) }
      with_header_ts = lambda do |ts|
        records.map { |record| record["type"] == "session" ? record.except("ts").merge(ts) : record }
      end
      expect(described_class.new(with_header_ts.call("ts" => "2026-10-23T10:00:00Z")).recording.started_at)
        .to eq(Time.utc(2026, 10, 23, 10))
      expect(described_class.new(with_header_ts.call({})).recording.started_at).to be_nil
    end

    it "keeps every new member deeply frozen" do
      loaded = described_class.new(provenanced_entries).recording
      %i[provenance served_models started_at host].each do |member|
        expect(loaded.public_send(member)).to be_deeply_frozen
      end
    end
  end

  describe "a header that lacks provenance or a run profile" do
    def header_without(*keys)
      header = Lain::SessionRecord.header(context:, toolset:, workspace:, writer: CoreGraph::NO_WRITER,
                                          sections: SessionSections.complete)
      [JSON.parse(JSON.generate(header)).except(*keys)]
    end

    it "refuses a header with no provenance, naming it" do
      expect { described_class.new(header_without("provenance")).recording }
        .to raise_error(Lain::Bench::Session::Corrupt, /provenance/)
    end

    it "refuses a header with no run profile, naming the provider" do
      expect { described_class.new(header_without("provider")).recording }
        .to raise_error(Lain::Bench::Session::Corrupt, /provider/)
    end

    it "reads the provenance through the one sections reader" do
      read = SessionSections.complete(provenance: { "provenance" => { "harness" => "from-the-reader" } })
      allow(Lain::SessionRecord::Sections).to receive(:from_header).and_return(read)

      expect(described_class.new(header_without).recording.provenance).to eq("harness" => "from-the-reader")
    end

    it "loads a header carrying both" do
      expect(described_class.new(header_without).recording.open?).to be(true)
    end

    it "refuses a format-2 header, which predates both, as another format" do
      records = [header_without.first.merge("format" => 2)]

      expect { described_class.new(records).recording }
        .to raise_error(Lain::Bench::Session::Corrupt, /records format 2; this loader reads format #{Lain::SessionRecord::FORMAT}/o)
    end
  end

  # The live session format's open sessions and resume chains, built record
  # by record from {Lain::SessionRecord} rather than through a Scribe, so each
  # example can leave out exactly the record its shape lacks.
  describe "open sessions and resume chains" do
    def text(body) = [{ "type" => "text", "text" => body }]

    # Every record here is round-tripped through the SAME JSON encode/decode
    # a real file gives a Loader -- {Lain::Journal.parse}'s Hash path only
    # string-keys the TOP level, so a raw Ruby Hash (a Symbol `kind`, say)
    # would exercise a shape no file on disk actually has.
    def roundtrip(records) = records.map { |record| JSON.parse(JSON.generate(record)) }

    def open_header(resumed_from: nil)
      header = Lain::SessionRecord.header(context:, toolset:, workspace:, writer: CoreGraph::NO_WRITER,
                                          sections: SessionSections.complete)
      resumed_from.nil? ? header : header.merge("resumed_from" => resumed_from)
    end

    describe "an open (crashed) session" do
      it "loads flagged open, with the timeline head the last verified turn" do
        chain = Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                                  .commit(role: :user, content: text("hi"))
                                  .commit(role: :assistant, content: text("hello"))
        records = roundtrip([open_header] + chain.to_a.map { |turn| Lain::SessionRecord.turn(turn) })

        loaded = described_class.new(records).recording

        expect(loaded.open?).to be(true)
        expect(loaded.timeline.head_digest).to eq(chain.head_digest)
      end

      it "reads a header carrying a head like any other" do
        chain = Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store).commit(role: :user, content: text("hi"))
        records = roundtrip([open_header.merge("head" => "blake3:#{"0" * 64}"), Lain::SessionRecord.turn(chain.head)])

        expect(described_class.new(records).recording.open?).to be(true)
      end

      it "loads a header-only session (0 turns) flagged open with a nil head" do
        loaded = described_class.new(roundtrip([open_header])).recording

        expect(loaded.open?).to be(true)
        expect(loaded.timeline.head_digest).to be_nil
      end

      # run_interrupted.head is JOIN-OPTIONAL: a SIGKILL between the Agent's
      # commit+journal atom and catch_up can leave a run_interrupted naming a
      # head with no turn record in the file. Tolerated by never consulting
      # it -- the record marks one ASK, not the session's open/closed state.
      it "tolerates a run_interrupted whose head has no turn record, still open" do
        chain = Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store).commit(role: :user, content: text("hi"))
        interrupted = Lain::Telemetry::RunInterrupted.new(head: "blake3:#{"f" * 64}").to_journal
        records = roundtrip([open_header, Lain::SessionRecord.turn(chain.head), interrupted])

        loaded = described_class.new(records).recording

        expect(loaded.open?).to be(true)
        expect(loaded.timeline.head_digest).to eq(chain.head_digest)
      end

      # The cancellation repair is sited on the RESUME door alone, deliberately:
      # this class is also the BENCH rebuild path (`bench/variance.rb`,
      # `Compare::Run`), and projecting a tool_result here would change what a
      # recorded session replays as -- and with it every bench number measured
      # from one. So a head stranded mid-tool rebuilds stranded, and
      # {CLI::Resume} alone decides what a NEW session starts from.
      it "rebuilds a head stranded mid-tool exactly as recorded, projecting no cancellation" do
        chain = Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                                  .commit(role: :user, content: text("echo hi"))
                                  .commit(role: :assistant,
                                          content: [{ "type" => "tool_use", "id" => "tu_1", "name" => "echo",
                                                      "input" => { "text" => "hi" } }])
        records = roundtrip([open_header] + chain.to_a.map { |turn| Lain::SessionRecord.turn(turn) })

        loaded = described_class.new(records).recording

        expect(loaded.timeline.head_digest).to eq(chain.head_digest)
        expect(Lain::EventLog::Guards.pending_tool_use?(loaded.timeline.head)).to be(true)
      end
    end

    # A CLOSED live session's anchor lives in the session_closed record's OWN
    # head, never the header ({SessionRecord}'s format contract: the header is
    # written open and never rewritten) -- the most load-bearing Anchor branch.
    describe "a gracefully closed live session" do
      let(:chain) do
        Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                          .commit(role: :user, content: text("hi"))
                          .commit(role: :assistant, content: text("hello"))
      end

      def closed_records(head)
        closed = Lain::Telemetry::SessionClosed.new(head:, reason: :exit).to_journal
        roundtrip([open_header] + chain.to_a.map { |turn| Lain::SessionRecord.turn(turn) } + [closed])
      end

      it "verifies against session_closed's own head, not flagged open" do
        loaded = described_class.new(closed_records(chain.head_digest)).recording

        expect(loaded.open?).to be(false)
        expect(loaded.timeline.head_digest).to eq(chain.head_digest)
      end

      it "raises Corrupt when session_closed's head disagrees with the rebuilt chain" do
        wrong = "blake3:#{"0" * 64}"

        expect { described_class.new(closed_records(wrong)).recording }
          .to raise_error(Lain::Bench::Session::Corrupt) { |error| expect(error.message).to include(wrong, chain.head_digest) }
      end
    end

    describe "a resume chain" do
      let(:a_chain) { CoreGraph.timeline.commit(role: :user, content: text("first")) }
      let(:a_records) { roundtrip([open_header] + a_chain.to_a.map { |turn| Lain::SessionRecord.turn(turn) }) }
      let(:resolver) { ->(basename) { basename == "a.ndjson" ? a_records : raise("unexpected #{basename}") } }

      def resumed_header(head) = open_header(resumed_from: { "file" => "a.ndjson", "head" => head })

      it "loads file A then file B as one conversation, every digest verified" do
        b_chain = a_chain.commit(role: :assistant, content: text("second"))
        b_records = roundtrip([resumed_header(a_chain.head_digest), Lain::SessionRecord.turn(b_chain.head)])

        loaded = described_class.new(b_records, resolve: resolver).recording

        expect(loaded.timeline.to_a.map(&:digest)).to eq(b_chain.to_a.map(&:digest))
      end

      it "refuses when resumed_from's recorded head does not match A's actual head, naming both digests" do
        wrong = "blake3:#{"0" * 64}"
        new_turn = a_chain.commit(role: :assistant, content: text("second")).head
        b_records = roundtrip([resumed_header(wrong), Lain::SessionRecord.turn(new_turn)])

        expect { described_class.new(b_records, resolve: resolver).recording }
          .to raise_error(Lain::Bench::Session::Corrupt) { |error| expect(error.message).to include(wrong, a_chain.head_digest) }
      end

      it "raises ArgumentError naming the seam when resumed_from is present but no resolver was given" do
        b_records = roundtrip([resumed_header(a_chain.head_digest)])

        expect { described_class.new(b_records).recording }.to raise_error(ArgumentError, /a\.ndjson/)
      end

      it "refuses a resolver answering nil, naming the missing file" do
        b_records = roundtrip([resumed_header(a_chain.head_digest)])

        expect { described_class.new(b_records, resolve: ->(_basename) {}).recording }
          .to raise_error(Lain::Bench::Session::Corrupt, /a\.ndjson/)
      end

      # A cyclic chain must refuse as a CLASSIFIED error, never recurse to a
      # SystemStackError -- an Exception, not a StandardError, so no caller
      # can rescue it as the refusal the card demands.
      describe "cyclic chains" do
        it "refuses a self-referential chain (A resumed_from A), naming the revisited file" do
          records = roundtrip([resumed_header(a_chain.head_digest)] +
                              a_chain.to_a.map { |turn| Lain::SessionRecord.turn(turn) })
          cyclic_resolver = ->(basename) { basename == "a.ndjson" ? records : raise("unexpected #{basename}") }

          expect { described_class.new(records, resolve: cyclic_resolver).recording }
            .to raise_error(Lain::Bench::Session::Corrupt, /a\.ndjson/)
        end

        it "refuses a two-cycle (A resumed_from B, B resumed_from A), naming the revisited file" do
          a_records = roundtrip([open_header(resumed_from: { "file" => "b.ndjson", "head" => "blake3:#{"1" * 64}" })])
          b_records = roundtrip([open_header(resumed_from: { "file" => "a.ndjson", "head" => "blake3:#{"2" * 64}" })])
          cyclic_resolver = lambda do |basename|
            { "a.ndjson" => a_records, "b.ndjson" => b_records }.fetch(basename)
          end

          expect { described_class.new(a_records, resolve: cyclic_resolver).recording }
            .to raise_error(Lain::Bench::Session::Corrupt, /b\.ndjson/)
        end
      end

      # Allowed, not refused: a never-closed predecessor still resumes,
      # because B's own recorded head retroactively re-anchors A's otherwise
      # unverified tail (any A-side truncation changes A's rebuilt head, which
      # then disagrees with what B recorded at resume time).
      it "resumes from an OPEN (never-closed) predecessor, B's recorded head re-anchoring A" do
        b_chain = a_chain.commit(role: :assistant, content: text("second"))
        b_records = roundtrip([resumed_header(a_chain.head_digest), Lain::SessionRecord.turn(b_chain.head)])

        loaded = described_class.new(b_records, resolve: resolver).recording

        expect(loaded.timeline.head_digest).to eq(b_chain.head_digest)
        expect(loaded.open?).to be(true)
      end
    end

    # A `rewound` record ({from:, to:}) is a fold-position move, folded
    # in FILE order beside the turn records -- the fold checks out `to` and
    # subsequent turns verify as extending it. The turns above the rewind stay
    # in the Store and in fold membership, which is what keeps a child forked
    # above the rewind loadable (probe_rewind_membership, proven end-to-end
    # below).
    describe "a rewound session stays loadable" do
      let(:store) { Lain::Dag::Factory.store }
      let(:full) do
        Lain::Dag::Factory.timeline(store:)
                          .commit(role: :user, content: text("q1"))
                          .commit(role: :assistant, content: text("a1"))
                          .commit(role: :user, content: text("q2"))
                          .commit(role: :assistant, content: text("a2"))
      end
      let(:target) { full.rewind(2) }
      let(:retried) do
        target.commit(role: :user, content: text("q2, take two"))
              .commit(role: :assistant, content: text("a2, take two"))
      end

      def turn_records(chain) = chain.to_a.map { |turn| Lain::SessionRecord.turn(turn) }

      def rewound_records(to: target.head_digest, from: full.head_digest, tail: retried.to_a.last(2))
        roundtrip([open_header] + turn_records(full) +
                  [Lain::SessionRecord.rewound(from:, to:)] +
                  tail.map { |turn| Lain::SessionRecord.turn(turn) })
      end

      it "folds turn AND rewound records in file order, resuming at the post-rewind head" do
        loaded = described_class.new(rewound_records).recording

        expect(loaded.timeline.head_digest).to eq(retried.head_digest)
        expect(loaded.timeline.to_a.map(&:digest)).to eq(retried.to_a.map(&:digest))
      end

      it "keeps the pre-rewind head reachable: in the Store, and vouched by fold membership" do
        loader = described_class.new(rewound_records)

        expect(loader.timeline.store.key?(full.head_digest)).to be(true)
        expect(loader.on_chain?(full.head_digest)).to be(true)
      end

      it "folds an identical-content retry: the same digest re-recorded after the rewound record" do
        records = roundtrip([open_header] + turn_records(full) +
                            [Lain::SessionRecord.rewound(from: full.head_digest, to: full.rewind(1).head_digest),
                             Lain::SessionRecord.turn(full.head)])

        loaded = described_class.new(records).recording

        expect(loaded.timeline.head_digest).to eq(full.head_digest)
      end

      it "folds a rewind to the empty session (to: nil), fresh turns extending from the root" do
        fresh = Lain::Dag::Factory.timeline(store:).commit(role: :user, content: text("clean slate"))
        records = roundtrip([open_header] + turn_records(full) +
                            [Lain::SessionRecord.rewound(from: full.head_digest, to: nil),
                             Lain::SessionRecord.turn(fresh.head)])

        loaded = described_class.new(records).recording

        expect(loaded.timeline.head_digest).to eq(fresh.head_digest)
      end

      it "verifies a closed rewound session against the post-rewind anchor" do
        closed = Lain::Telemetry::SessionClosed.new(head: retried.head_digest, reason: :exit).to_journal
        records = rewound_records + roundtrip([closed])

        loaded = described_class.new(records).recording

        expect(loaded.open?).to be(false)
        expect(loaded.timeline.head_digest).to eq(retried.head_digest)
      end

      it "raises Corrupt when a rewound record's `from` disagrees with the fold position, naming both" do
        wrong = "blake3:#{"0" * 64}"

        expect { described_class.new(rewound_records(from: wrong)).recording }
          .to raise_error(Lain::Bench::Session::Corrupt) { |error| expect(error.message).to include(wrong, full.head_digest) }
      end

      it "raises Corrupt when a rewound record's target was never verified on this chain" do
        unverified = "blake3:#{"f" * 64}"

        expect { described_class.new(rewound_records(to: unverified, tail: [])).recording }
          .to raise_error(Lain::Bench::Session::Corrupt, /#{Regexp.escape(unverified)}/)
      end

      # Review panel (Linus): rewind, continue, rewind deeper -- the fold lands
      # on the final head and BOTH abandoned branches stay vouched, because
      # children forked above either rewind depend on it.
      it "folds two rewound records, every abandoned branch still vouched" do
        t1 = full.rewind(3)
        branch = target.commit(role: :user, content: text("q2 take two"))
                       .commit(role: :assistant, content: text("a2 take two"))
        final = t1.commit(role: :assistant, content: text("a1 rewrite"))
        loader = described_class.new(
          roundtrip([open_header] + turn_records(full) +
                    [Lain::SessionRecord.rewound(from: full.head_digest, to: target.head_digest)] +
                    branch.to_a.last(2).map { |turn| Lain::SessionRecord.turn(turn) } +
                    [Lain::SessionRecord.rewound(from: branch.head_digest, to: t1.head_digest),
                     Lain::SessionRecord.turn(final.head)])
        )

        expect(loader.timeline.head_digest).to eq(final.head_digest)
        expect(loader.on_chain?(full.head_digest)).to be(true)
        expect(loader.on_chain?(branch.head_digest)).to be(true)
        expect(loader.timeline.store.key?(full.head_digest)).to be(true)
      end

      # Review panel (Jeremy): the record's edge semantics, pinned.
      it "folds a first-record rewound ({from: nil, to: nil}) to the empty session" do
        fresh = Lain::Dag::Factory.timeline(store:).commit(role: :user, content: text("clean"))
        records = roundtrip([open_header, Lain::SessionRecord.rewound(from: nil, to: nil),
                             Lain::SessionRecord.turn(fresh.head)])

        expect(described_class.new(records).recording.timeline.head_digest).to eq(fresh.head_digest)
      end

      it "refuses a first-record rewound naming a digest this file never verified" do
        records = roundtrip([open_header, Lain::SessionRecord.rewound(from: nil, to: full.head_digest)])

        expect { described_class.new(records).recording }
          .to raise_error(Lain::Bench::Session::Corrupt, /never\s+verified/m)
      end

      it "folds a no-op rewound (to == from == head) without moving anything" do
        records = roundtrip([open_header] + turn_records(full) +
                            [Lain::SessionRecord.rewound(from: full.head_digest, to: full.head_digest)])

        expect(described_class.new(records).recording.timeline.head_digest).to eq(full.head_digest)
      end

      it "refuses a rewound SPLICED mid-file whose from is a verified turn that is not the fold head" do
        records = roundtrip([open_header] + turn_records(full))
        spliced = records[0..2] +
                  roundtrip([Lain::SessionRecord.rewound(from: full.rewind(3).head_digest, to: nil)]) +
                  records[3..]

        expect { described_class.new(spliced).recording }
          .to raise_error(Lain::Bench::Session::Corrupt, /fold order has been disturbed/)
      end

      it "refuses a rewound whose target is only verified LATER in the file (forward reference)" do
        t1_record, *rest = roundtrip(turn_records(full))
        forward = roundtrip([Lain::SessionRecord.rewound(from: full.rewind(3).head_digest,
                                                         to: full.head_digest)])

        expect { described_class.new([open_header, t1_record, *forward, *rest]).recording }
          .to raise_error(Lain::Bench::Session::Corrupt, /never\s+verified/m)
      end

      # Review panel finding 4, recorded as contract: the Loader ACCEPTS a
      # forward "rewound" (a redo onto a branch the fold already verified)
      # that the Scribe refuses to WRITE, because its skip-set pruned the
      # target. Read-tolerance and write-strictness deliberately differ --
      # verification stays sound either way (the target was proven) -- and
      # this example is where that asymmetry is pinned; ChainFold's
      # verified_target comment names it on the lib side.
      it "accepts a forward 'rewound' (redo) that the Scribe would refuse to write" do
        retry_turn = target.commit(role: :user, content: text("take two"))
        records = roundtrip([open_header] + turn_records(full) +
                            [Lain::SessionRecord.rewound(from: full.head_digest, to: target.head_digest),
                             Lain::SessionRecord.turn(retry_turn.head),
                             Lain::SessionRecord.rewound(from: retry_turn.head_digest, to: full.head_digest)])

        expect(described_class.new(records).recording.timeline.head_digest).to eq(full.head_digest)
      end

      # The panel's probe_rewind_membership, end-to-end with the real fold:
      # parent forks child at F, parent rewinds BELOW F and keeps going --
      # the child must stay loadable, and the parent by its own fold too.
      it "keeps a child forked above the rewind loadable after the parent rewinds below the fork point" do
        fork_point = full.rewind(2) # F
        below = full.rewind(3)
        parent_records = roundtrip([open_header] + turn_records(full) +
                                   [Lain::SessionRecord.rewound(from: full.head_digest, to: below.head_digest),
                                    Lain::SessionRecord.turn(
                                      below.commit(role: :assistant, content: text("a1 prime")).head
                                    )])
        child = fork_point.commit(role: :assistant, content: text("child continuation"))
        child_records = roundtrip(
          [open_header(resumed_from: { "file" => "a.ndjson", "head" => fork_point.head_digest }),
           Lain::SessionRecord.turn(child.head)]
        )
        resolver = ->(basename) { basename == "a.ndjson" ? parent_records : raise("unexpected #{basename}") }

        loaded = described_class.new(child_records, resolve: resolver).recording

        expect(loaded.timeline.head_digest).to eq(child.head_digest)
        expect(described_class.new(parent_records).recording.timeline.head.content).to eq(text("a1 prime"))
      end
    end

    describe "message records rejoin the Store" do
      let(:chain) { CoreGraph.timeline.commit(role: :user, content: text("ask me")) }
      let(:writer) { Lain::EventLog::ChainWriter.new }
      let(:question) do
        writer.put(chain, kind: :message, from: chain.correlation, to: "human",
                          causal_parents: [chain.head_digest], body: { "question" => "which file?" })
      end
      let(:answer) do
        writer.put(chain, kind: :message, from: "human", to: chain.correlation,
                          causal_parents: [question.digest], body: { "answer" => "the readme" })
      end

      it "are fetchable by digest with their causal edges intact" do
        records = roundtrip([open_header, Lain::SessionRecord.turn(chain.head),
                             Lain::Telemetry::Message.from_event(question).to_journal,
                             Lain::Telemetry::Message.from_event(answer).to_journal])

        loaded = described_class.new(records).recording

        expect(loaded.messages.map(&:digest)).to eq([question.digest, answer.digest])
        expect(loaded.timeline.store.fetch(question.digest).causal_parents).to eq(question.causal_parents)
        expect(loaded.timeline.store.fetch(answer.digest).causal_parents).to eq([question.digest])
      end

      it "fails an edited message record's digest check with Corrupt" do
        records = roundtrip([open_header, Lain::SessionRecord.turn(chain.head),
                             Lain::Telemetry::Message.from_event(question).to_journal])
        records.last["payload"] = { "question" => "forged" }

        expect { described_class.new(records).recording }
          .to raise_error(Lain::Bench::Session::Corrupt, /message record/)
      end
    end

    describe "an existing bench (offline) recording" do
      it "loads unchanged: not flagged open, and carries no messages" do
        loaded = recording

        expect(loaded.open?).to be(false)
        expect(loaded.messages).to eq([])
      end
    end
  end

  # The memory read path, event-sourced from the recording itself: successful
  # memory_write tool_use inputs ARE the write log, and content addressing
  # makes the journaled memory_root chain the proof -- replaying the same
  # writes into a fresh Index must land on the same roots, byte for byte.
  describe "memory replay" do
    def memory_input(id)
      { "id" => id, "description" => "notes on #{id}", "body" => "body of #{id}" }
    end

    let(:recorder) { Lain::Memory::Recorder.new }
    let(:memory_toolset) { Lain::Toolset.new([Lain::Tools::MemoryWrite.new(recorder:, author: Lain::Memory::Author.chat)]) }
    let(:memory_journal) { Lain::Memory::JournalMemoryRoot.new(journal:, recorder:) }

    let(:memory_responses) do
      [tool_response(["tu_1", "memory_write", memory_input("aspirin-dosing")], usage:, model: "claude-opus-4-8"),
       tool_response(["tu_2", "memory_write", memory_input("warfarin-inr")], usage:, model: "claude-opus-4-8"),
       text_response("done", usage:, model: "claude-opus-4-8")]
    end

    # One recorded memory-bearing run: the live records (request_sent /
    # turn_usage, plus memory_root when run_journal is the decorator) and the
    # session header and turn records the Scribe writes.
    def record_memory_run(run_journal)
      agent, = record_journaled_run(memory_responses, journal: run_journal,
                                                      toolset: memory_toolset, context:, workspace:)
      write_session(agent.timeline, toolset: memory_toolset)
    end

    def parsed_records
      journal_records(journal_io)
    end

    def memory_records
      record_memory_run(memory_journal)
      parsed_records
    end

    def journaled_roots(records)
      records.select { |record| record["type"] == "memory_root" }
    end

    it "replays roots equal to the journaled memory_root chain, answered by #memory_root_at" do
      records = memory_records
      loaded = described_class.new(records).recording

      roots = journaled_roots(records)
      expect(roots.size).to eq(3)
      roots.each do |record|
        expect(loaded.memory_root_at(record.fetch("turn_digest"))).to eq(record.fetch("root"))
      end
    end

    it "checks out as-of-turn-N: turn 3 sees the turn-2 write and not the turn-4 write" do
      loaded = described_class.new(memory_records).recording
      between = loaded.timeline.to_a[2] # the tool_result turn between the two writes

      snapshot = loaded.memory_at(between.digest)
      expect(snapshot.fetch("aspirin-dosing").body).to eq("body of aspirin-dosing")
      expect(snapshot.key?("warfarin-inr")).to be(false)
    end

    context "when one memory_write was refused (its tool_result is an error)" do
      let(:memory_responses) do
        # A multi-line description fails Memory::Item's one-line invariant, so
        # the tool answers an error Result and the recorder never advances.
        refused = { "id" => "leaky-item", "description" => "two\nlines", "body" => "b" }
        [tool_response(["tu_1", "memory_write", memory_input("aspirin-dosing")],
                       ["tu_2", "memory_write", refused], usage:, model: "claude-opus-4-8"),
         text_response("done", usage:, model: "claude-opus-4-8")]
      end

      it "keeps the refused id out of every checkout while roots still verify" do
        records = memory_records
        loaded = described_class.new(records).recording

        journaled_roots(records).each do |record|
          expect(loaded.memory_root_at(record.fetch("turn_digest"))).to eq(record.fetch("root"))
        end
        loaded.timeline.to_a.each do |turn|
          expect(loaded.memory_at(turn.digest).key?("leaky-item")).to be(false)
        end
      end
    end

    it "raises Corrupt naming the turn digest when a memory_root record was altered on disk" do
      records = memory_records
      target = journaled_roots(records).last
      target["root"] = "blake3:#{"0" * 64}"

      expect { described_class.new(records).recording }
        .to raise_error(Lain::Bench::Session::Corrupt, /#{Regexp.escape(target.fetch("turn_digest"))}/)
    end

    it "loads a memory-free journal with an empty index at every turn" do
      loaded = recording
      loaded.timeline.to_a.each do |turn|
        expect(loaded.memory_root_at(turn.digest)).to be_nil
        expect(loaded.memory_at(turn.digest)).to be_empty
      end
    end

    context "when the recording predates the memory_root decorator" do
      it "replays writes unverified and checkouts reflect them" do
        record_memory_run(journal)
        records = parsed_records
        expect(journaled_roots(records)).to be_empty

        loaded = described_class.new(records).recording
        head = loaded.timeline.to_a.last
        expect(loaded.memory_at(head.digest).to_h.keys).to match_array(%w[aspirin-dosing warfarin-inr])
      end
    end

    it "raises Corrupt when the memory_root chain covers only some write-bearing turns" do
      records = memory_records
      records.delete(journaled_roots(records).first)

      expect { described_class.new(records).recording }
        .to raise_error(Lain::Bench::Session::Corrupt, /memory_root/)
    end

    # The seed: a run that opened on a project store renders its items at every
    # turn, and its own roots still verify byte for byte -- which is what makes
    # the session file self-contained rather than a delta on a store the reader
    # would have to open.
    context "when the run opened on a non-empty view" do
      let(:seeded) do
        Lain::Memory::ProjectStore::Loaded.of(
          [Lain::Memory::Item.new(id: "db-conventions", description: "naming", body: "snake")]
        )
      end
      let(:recorder) { Lain::Memory::Recorder.new(index: seeded.index, loaded: seeded) }

      it "records the load once and replays every turn over it" do
        records = memory_records
        loaded = records.select { |record| record["type"] == "memory_loaded" }

        expect(loaded.size).to eq(1)
        expect(loaded.first.fetch("version")).to eq(seeded.version)
        loaded_recording = described_class.new(records).recording
        loaded_recording.timeline.to_a.each do |turn|
          expect(loaded_recording.memory_at(turn.digest).key?("db-conventions")).to be(true)
        end
      end

      it "keeps the journaled memory_root chain answerable by #memory_root_at" do
        records = memory_records
        loaded = described_class.new(records).recording

        journaled_roots(records).each do |record|
          expect(loaded.memory_root_at(record.fetch("turn_digest"))).to eq(record.fetch("root"))
        end
      end
    end
  end
end
