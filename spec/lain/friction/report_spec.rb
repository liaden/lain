# frozen_string_literal: true

# The friction-observer's deterministic core, for the lain USER. Folds
# Grader::FrustrationRepair, Grader::ToolSteering, and Bench::Rewrites over
# one session Journal and renders each detected signal beside the knob that
# addresses it -- no model call, so the render is byte-identical across runs.
#
# The fixtures below are committed NDJSON, the same on-disk shape a real
# session writes (spec/fixtures/grader/*'s convention) -- built by hand from
# ToolCallIndex/FrustrationRepair/ToolSteering's own specs (their "digest"/
# "parent"/"meta" fields are read directly, never re-verified as a Merkle
# chain, so hand-picked digest strings are exactly as valid as real
# content-addressed ones for these graders).
#
# The "session whose payments name an ollama model" section below
# characterizes what this class already does over a session priced on an arm
# {Lain::PriceBook::DEFAULT} has no row for -- Ollama Cloud is metered by
# subscription quota, not per-token dollars, and the report must neither
# fabricate a figure nor crash trying to produce one. Both halves turned out
# to already be true: {Friction::CacheWaste} rescues {PriceBook::UnknownModel}
# per model (`cache_waste.rb:502`) and
# {Friction::Report::CacheWasteSection#figure_phrase} withholds a figure with
# nothing priceable behind it (`report.rb:317-335`) rather than printing a
# confident `$0.000000`.
RSpec.describe Lain::Friction::Report do
  def fixture(name)
    File.foreach(File.join(__dir__, "..", "..", "fixtures", "friction", "#{name}.ndjson"))
  end

  describe "a frustrating session (rephrase loop on bash, steering flag on grep)" do
    subject(:report) { described_class.new(fixture("frustrating")) }

    it "names the rephrase-loop signal with its turn digest and the tier-3 knob line" do
      rendered = report.render

      expect(rendered).to include("rephrase_loop")
      expect(rendered).to include("d-t8") # the turn that issued the retried bash call
      expect(rendered).to include("d-t4") # caused_by: the turn that issued the errored call
      expect(rendered).to include("bash")
      expect(rendered).to include("approval queue timeout")
    end

    it "names the tool-steering signal on grep with its knob line" do
      rendered = report.render

      expect(rendered).to include("tool_steering")
      expect(rendered).to include("grep")
      expect(rendered).to include("2.1") # observed/declared ratio, ~2.1x
      expect(rendered).to include("rewrite this tool's description")
    end

    it "does not flag bash or read_file for steering (proportionate selection)" do
      rendered = report.render

      expect(rendered).not_to include("tool_steering: bash")
      expect(rendered).not_to include("tool_steering: read_file")
    end

    it "exposes its signals as typed values in render order, each with its evidence digests" do
      expect(report.signals.map(&:key)).to eq(%w[rephrase_loop:bash tool_steering:grep])
      expect(report.signals.first.evidence).to include("d-t8", "d-t4")
      expect(report.signals.last.evidence).not_to be_empty
    end

    it "counts exactly two signals" do
      expect(report.render).to start_with("2 friction signal(s):")
    end

    it "renders byte-identical output across repeated calls" do
      expect(described_class.new(fixture("frustrating")).render)
        .to eq(described_class.new(fixture("frustrating")).render)
    end

    # NullOracle::INSTANCE is frozen (deeply-frozen value object doctrine), so
    # it cannot be a message-expectation double -- reading the ivar directly
    # pins "never anything but Null by default" without needing a live
    # provider or a mock that a frozen singleton would reject.
    it "never touches a provider -- the injected oracle stays Null by default" do
      expect(report.instance_variable_get(:@oracle)).to be(Lain::Grader::FrustrationRepair::NullOracle.instance)
    end
  end

  describe "a clean session" do
    subject(:report) { described_class.new(fixture("clean")) }

    it "states no friction was found" do
      expect(report.render).to include("no friction found")
    end

    it "lists the analyzers that ran" do
      rendered = report.render

      expect(rendered).to include("Grader::FrustrationRepair")
      expect(rendered).to include("Grader::ToolSteering")
      expect(rendered).to include("Bench::Rewrites")
    end

    it "renders byte-identical output across repeated calls" do
      expect(described_class.new(fixture("clean")).render)
        .to eq(described_class.new(fixture("clean")).render)
    end

    # NullOracle::INSTANCE is frozen (deeply-frozen value object doctrine), so
    # it cannot be a message-expectation double -- reading the ivar directly
    # pins "never anything but Null by default" without needing a live
    # provider or a mock that a frozen singleton would reject.
    it "never touches a provider -- the injected oracle stays Null by default" do
      expect(report.instance_variable_get(:@oracle)).to be(Lain::Grader::FrustrationRepair::NullOracle.instance)
    end
  end

  # One report, one projection. FrustrationRepair and ToolSteering read the
  # SAME ToolCallIndex over the same records, so the Report builds it once and
  # injects it -- three parses of one in-memory array was the defect.
  describe "one render builds one ToolCallIndex" do
    it "builds exactly one index across a render that finds both grader signals" do
      allow(Lain::Grader::ToolCallIndex).to receive(:new).and_call_original

      described_class.new(fixture("frustrating")).render

      expect(Lain::Grader::ToolCallIndex).to have_received(:new).once
    end

    it "renders the same report as it did when each grader parsed the records itself" do
      report = described_class.new(fixture("frustrating")).render

      expect(report).to start_with("2 friction signal(s):")
      expect(report).to include("rephrase_loop", "bash", "tool_steering: grep")
    end
  end

  describe "entries given as an already-materialized Array (the Journal.records duck)" do
    it "works the same as a lazy File.foreach enumerator" do
      entries = Lain::Journal.records(fixture("frustrating")).to_a

      expect(described_class.new(entries).render).to eq(described_class.new(fixture("frustrating")).render)
    end
  end

  # CACHE_REWRITE_THRESHOLD is a strictly-greater-than bound, the same
  # convention Grader::ToolSteering::DEFAULT_THRESHOLD documents ("selected
  # more than double" -- exactly double does not flag). N request_sent
  # records with a shared position but a fresh digest each time produce
  # exactly N-1 rewrites (one per consecutive pair); no turn/session records
  # are needed, so FrustrationRepair/ToolSteering both find nothing and this
  # isolates the boundary to Bench::Rewrites alone.
  describe "the cache-rewrite count is a strictly-greater-than threshold (boundary)" do
    def request_sent_chain(digests)
      digests.map do |digest|
        { "type" => "request_sent", "prefix_chain_version" => Lain::Request::PREFIX_CHAIN_VERSION,
          "prefix_digests" => [[0, digest]] }
      end
    end

    it "renders no cache_rewrites line at exactly the threshold (3 rewrites)" do
      entries = request_sent_chain(%w[a b c d]) # 4 records -> 3 consecutive rewrites

      expect(described_class.new(entries).render).not_to include("cache_rewrites")
    end

    it "renders the cache_rewrites line one past the threshold (4 rewrites)" do
      entries = request_sent_chain(%w[a b c d e]) # 5 records -> 4 consecutive rewrites

      rendered = described_class.new(entries).render

      expect(rendered).to include("cache_rewrites: 4 prefix rewrites detected")
      expect(rendered).to include("compaction scheduling knobs")
    end

    it "exposes the rewrites as a subjectless signal carrying the digests that broke" do
      signals = described_class.new(request_sent_chain(%w[a b c d e])).signals

      expect(signals).to match([have_attributes(kind: :cache_rewrites, subject: nil, key: "cache_rewrites",
                                                evidence: %w[a b c d e])])
    end
  end

  # The round-8 ollama report printed `4 prefix rewrites detected` and,
  # two lines later, `none -- no prefix break was re-billed`. Both true: the
  # rewrite line reads `request_sent` prefix chains and nothing else, while the
  # waste line multiplies those same breaks by the cache-creation tokens the next
  # call was BILLED. Neither said which question it had answered, so the pair read
  # as a contradiction. Reconciled by saying what each measured -- NOT by making
  # the counts agree: the rewrite line is unsegmented and the waste line is per
  # model, so across a `/model` switch they legitimately differ.
  describe "the two cache lines, when one fires and the other reports nothing" do
    def request_sent(digest)
      { "type" => "request_sent", "digest" => "blake3:req", "payload" => { "model" => "claude-opus-4-8" },
        "prefix_chain_version" => Lain::Request::PREFIX_CHAIN_VERSION, "prefix_digests" => [[0, digest]] }
    end

    def turn_usage(read:)
      { "type" => "turn_usage", "digest" => "blake3:turn", "model" => "claude-opus-4-8",
        "usage" => { "input_tokens" => 10, "output_tokens" => 10,
                     "cache_creation_input_tokens" => 0, "cache_read_input_tokens" => read } }
    end

    # 5 chains -> 4 rewrites, one past CACHE_REWRITE_THRESHOLD, and every call
    # billed zero cache creation, so nothing is attributable as waste.
    subject(:rendered) { described_class.new(entries).render }

    let(:entries) do
      %w[a b c d e].flat_map { |digest| [request_sent(digest), turn_usage(read: 50_000)] }
    end

    it "still reports the rewrite count and still reports nothing re-billed" do
      expect(rendered).to include("cache_rewrites: 4 prefix rewrites detected")
      expect(rendered).to include("cache_waste: none -- no prefix break was re-billed")
    end

    it "says what the rewrite line measured" do
      expect(rendered).to include("prefix chains that diverged")
    end

    it "says what the waste line measured" do
      expect(rendered).to include("cache-creation tokens billed")
    end
  end

  def request_sent(digest, model)
    { "type" => "request_sent", "digest" => "blake3:req", "payload" => { "model" => model },
      "prefix_chain_version" => Lain::Request::PREFIX_CHAIN_VERSION, "prefix_digests" => [[0, digest]] }
  end

  def turn_usage(model, read: 0, create: 0)
    { "type" => "turn_usage", "digest" => "blake3:turn", "model" => model,
      "usage" => { "input_tokens" => 10, "output_tokens" => 10,
                   "cache_creation_input_tokens" => create, "cache_read_input_tokens" => read } }
  end

  # A prefix break followed by a re-billed cache-creation write and a
  # served cache-read, both against a model PriceBook::DEFAULT has no row for
  # -- the shape that would otherwise raise UnknownModel mid-render.
  describe "a session whose payments name an ollama model" do
    subject(:rendered) { described_class.new(entries).render }

    let(:model) { "qwen3:4b" }
    let(:entries) do
      [request_sent("a", model), turn_usage(model),
       request_sent("b", model), turn_usage(model, read: 5_000, create: 2_000)]
    end

    it "does not raise" do
      expect { rendered }.not_to raise_error
    end

    it "states token figures" do
      expect(rendered).to include("2000 tokens re-billed")
      expect(rendered).to include("5000 tokens served from cache")
    end

    it "states no dollar figure" do
      expect(rendered).not_to include("$")
    end

    it "exposes the re-billed break as a cache_waste signal evidenced by the digests it moved between" do
      signals = described_class.new(entries).signals

      expect(signals).to match([have_attributes(kind: :cache_waste, subject: nil, key: "cache_waste",
                                                evidence: %w[a b])])
    end

    it "leaves a model switch's digests out of the evidence, since that break is not re-billed" do
      switched = entries + [request_sent("c", "qwen3:8b"), turn_usage("qwen3:8b", create: 900)]

      expect(described_class.new(switched).signals.find { _1.kind == :cache_waste }.evidence).to eq(%w[a b])
    end

    it "says which model the withheld figures exclude" do
      expect(rendered).to include("dollar figures exclude qwen3:4b -- no price recorded")
    end
  end

  describe "a session whose prefix broke for named reasons" do
    subject(:rendered) { described_class.new(entries).render }

    def sent(digest, tools: [{ "name" => "read" }], system: "s")
      { "type" => "request_sent", "digest" => "blake3:req", "prefix_chain_version" => Lain::Request::PREFIX_CHAIN_VERSION,
        "payload" => { "model" => "claude-opus-4-8", "tools" => tools, "system" => system },
        "prefix_digests" => [[0, digest]] }
    end

    let(:entries) do
      both = [{ "name" => "read" }, { "name" => "bash" }]
      [sent("a"), sent("b", tools: both), sent("c", tools: both, system: "t")]
        .flat_map { |request| [request, turn_usage("claude-opus-4-8", create: 1_000)] }
    end

    it "lists the rebills by cause" do
      expect(rendered).to include("tools changed 1", "system changed 1")
    end
  end

  describe "a session whose history was rewound between two requests" do
    let(:store) { Lain::Dag::Factory.store }
    let(:first) { Lain::Ext::Timeline.empty(store:).commit(role: :user, content: [{ "type" => "text", "text" => "1" }]) }
    let(:grown) { first.commit(role: :user, content: [{ "type" => "text", "text" => "2" }]) }
    let(:branch) { first.commit(role: :user, content: [{ "type" => "text", "text" => "3" }]) }

    def sent(digest, anchor)
      { "type" => "request_sent", "digest" => "blake3:req", "prefix_chain_version" => Lain::Request::PREFIX_CHAIN_VERSION,
        "payload" => { "model" => "claude-opus-4-8", "tools" => [], "system" => "s" },
        "prefix_digests" => [[0, digest]], "stands_on" => anchor.head_digest }
    end

    def rendered(from, to)
      entries = [sent("a", from), turn_usage("claude-opus-4-8", create: 1_000),
                 sent("b", to), turn_usage("claude-opus-4-8", create: 1_000)]
      described_class.new(entries, store:).render
    end

    it "labels a render that changed over a history that only grew" do
      expect(rendered(first, grown)).to include("the render changed (compaction, recall or workspace) 1")
    end

    it "points the knob at the render's sources when the render changed" do
      line = rendered(first, grown).lines.grep(/\Acache_waste: at most/).first

      expect(line).to include("compaction, recall and the workspace tail")
      expect(line).not_to include("earlier messages edited", "PREFIX")
    end

    describe "a break only the rewind found" do
      def chain(*marks) = marks.map { |position| [position, "blake3:p#{position}"] }

      def paid(create) = turn_usage("claude-opus-4-8", create:)

      def rewind_entries(create:, rewrites: 0, last: create)
        churn = (1..rewrites).flat_map { |n| [sent("x#{n}", first), paid(create)] }
        [*churn, sent("a", first).merge("prefix_digests" => chain(0, 7, 14)), paid(create),
         { "type" => "rewound", "from" => "x", "to" => "y" },
         sent("b", first).merge("prefix_digests" => chain(0, 7, 12)), paid(last)]
      end

      def render_of(entries) = described_class.new(entries, store:).render

      it "says in words that a break came from a /rewind when no rewrites line is printed" do
        report = render_of(rewind_entries(create: 1_000))

        expect(report).to include("including 1 found from a /rewind")
        expect(report).not_to include("not in the cache_rewrites count")
      end

      it "names no rewind on a break line when the rewind break re-billed nothing" do
        [2, 4].each do |rewrites|
          report = render_of(rewind_entries(create: 1_000, rewrites:, last: 0))

          expect(report).to include("at most")
          expect(report).not_to include("rewind break(s)", "/rewind")
        end
      end

      it "points at the rewrites line only when it is printed and the break re-billed tokens" do
        report = render_of(rewind_entries(create: 1_000, rewrites: 4))

        expect(report).to include("1 rewind break(s) are not in the cache_rewrites count")
        expect(report).not_to include("found from a /rewind")
      end

      it "says nothing of a rewind on the none line, whatever the rewrites line does" do
        none = render_of(rewind_entries(create: 0, rewrites: 4)).lines.grep(/\Acache_waste: none/).join

        expect(none).to include("no prefix break was re-billed")
        expect(none).not_to include("rewind")
      end
    end

    it "keeps the prefix-edit knob when the history was rewound" do
      grown
      line = rendered(grown, branch).lines.grep(/\Acache_waste: at most/).first

      expect(line).to include("edits the prompt PREFIX mid-session")
    end

    describe "the knob over a mix of causes" do
      let(:grown2) { grown.commit(role: :user, content: [{ "type" => "text", "text" => "4" }]) }
      let(:branch2) { first.commit(role: :user, content: [{ "type" => "text", "text" => "5" }]) }
      let(:waste_line) { rendered_chain(chain).lines.grep(/\Acache_waste: at most/).first }

      def rendered_chain(anchors)
        entries = anchors.each_with_index.flat_map do |anchor, index|
          request = anchor ? sent("p#{index}", anchor) : unrecorded("p#{index}")
          [request, turn_usage("claude-opus-4-8", create: 1_000)]
        end
        described_class.new(entries, store:).render
      end

      def unrecorded(digest)
        { "type" => "request_sent", "digest" => "blake3:req", "prefix_digests" => [[0, digest]],
          "prefix_chain_version" => Lain::Request::PREFIX_CHAIN_VERSION }
      end

      context "with 1 render_changed against 1 rewound" do
        let(:chain) { [first, grown, branch] }

        it "keeps the prefix-edit knob" do
          expect(waste_line).to include("edits the prompt PREFIX mid-session")
        end
      end

      context "with 2 render_changed against 1 rewound" do
        let(:chain) { [first, grown, grown2, branch2] }

        it "takes the render knob" do
          expect(waste_line).to include("compaction, recall and the workspace tail")
        end
      end

      context "with 2 render_changed against 1 rewound and 1 unknown" do
        let(:chain) { [first, grown, grown2, branch2, nil] }

        it "keeps the prefix-edit knob" do
          expect(waste_line).to include("edits the prompt PREFIX mid-session")
        end
      end
    end

    it "names the turn a rewind landed on" do
      grown
      expect(rendered(grown, branch)).to include("rewound to #{Lain::Canonical.abbreviate(first.head_digest)}, turn 1")
    end

    it "says no common turn was found when the two anchors share none" do
      stranger = Lain::Ext::Timeline.empty(store:).commit(role: :user, content: [{ "type" => "text", "text" => "x" }])

      expect(rendered(grown, stranger)).to include("history rewound 1 (no common turn found)")
    end

    it "reads the anchors as an edit when no store is given" do
      entries = [sent("a", first), turn_usage("claude-opus-4-8", create: 1_000),
                 sent("b", grown), turn_usage("claude-opus-4-8", create: 1_000)]

      expect(described_class.new(entries).render).to include("earlier messages edited 1")
    end
  end

  describe "a rephrase loop whose retry folds 2 results" do
    let(:store) { Lain::Dag::Factory.store }
    let(:entries) do
      base = Lain::Dag::Factory.timeline(store:)
                               .commit(role: :user, content: [{ "type" => "text", "text" => "go" }])
                               .commit(role: :assistant, content: [{ "type" => "tool_use", "id" => "t1",
                                                                     "name" => "boom", "input" => {} }])
                               .commit(role: :user, content: [{ "type" => "tool_result", "tool_use_id" => "t1",
                                                                "content" => "no", "is_error" => true }])
      x = say(base, "x")
      y = say(base, "y")
      folded = [say(x, "tip_x", causal: [y.head_digest]).head_digest,
                say(y, "tip_y", causal: [x.head_digest]).head_digest]
      retry_use = [{ "type" => "tool_use", "id" => "t2", "name" => "boom", "input" => {} }]
      retry_turn = base.commit(role: :assistant, content: retry_use, causal_parents: folded)
      @bounds = [x.head_digest, y.head_digest].sort
      retry_turn.to_a.map { |turn| Lain::SessionRecord.turn(turn) }
    end

    def say(from, body, causal: [])
      from.commit(role: :user, content: [{ "type" => "text", "text" => body }], causal_parents: causal)
    end

    it "names every maximal common ancestor as a cause when given the turns' store" do
      line = described_class.new(entries, store:).render[/^rephrase_loop.*$/]

      expect(line).to include(@bounds.join(", "))
    end

    it "names the single lineage cause when no store is given" do
      expect(described_class.new(entries).render[/^rephrase_loop.*$/]).not_to include(@bounds.first)
    end
  end

  describe "a session that wrote cache nobody read" do
    subject(:rendered) { described_class.new(entries).render }

    let(:model) { "claude-opus-4-8" }
    let(:entries) do
      [request_sent("a", model), turn_usage(model, create: 4_000),
       request_sent("b", model), turn_usage(model),
       request_sent("c", model), turn_usage(model, create: 700)]
    end

    it "says how much was written and never read, with a cost" do
      expect(rendered).to include("4000 tokens written to cache and never read, costing $0.025000")
    end

    it "names the final call's write apart from the waste" do
      expect(rendered).to include("700 tokens written by each model's final call")
    end

    it "says nothing about unread writes when every write was read" do
      read = [request_sent("a", model), turn_usage(model, create: 4_000),
              { **request_sent("a", model), "prefix_digests" => [[0, "a"], [1, "b"]] },
              turn_usage(model, read: 4_000)]

      expect(described_class.new(read).render).not_to include("never read")
    end
  end

  describe "a session whose final text claims work no call backs" do
    subject(:report) { described_class.new(File.foreach(path)) }

    let(:path) { File.join(__dir__, "..", "..", "fixtures", "friction", "claims", "false_tests.ndjson") }

    it "lists the unbacked claim at the turn that made it" do
      expect(report.render).to include(
        "unbacked_claim at d-claim: ran the tests (no test-runner call in the session)"
      )
    end

    it "counts it as a friction signal" do
      expect(report.render).to start_with("1 friction signal(s):")
    end

    it "exposes it as an unbacked_claim signal evidenced by the turn that made it" do
      expect(report.signals).to match([have_attributes(kind: :unbacked_claim, subject: nil, evidence: ["d-claim"])])
    end
  end

  describe "a session whose every claim is backed" do
    subject(:report) { described_class.new(File.foreach(path)) }

    let(:path) { File.join(__dir__, "..", "..", "fixtures", "friction", "claims", "clean_tests.ndjson") }

    it "keeps the analyzers sentence and adds a separate line saying Claims checked" do
      expect(report.render.lines.map(&:chomp)).to include(
        "no friction found -- analyzers run: #{described_class::ANALYZERS.join(", ")}",
        "claims: 1 checked, none unbacked (Friction::Claims)"
      )
    end
  end

  it "says nothing about claims when the session made none" do
    expect(described_class.new(fixture("clean")).render).not_to include("claims:")
  end

  # A failed one-shot never writes a later mark, so the stopped one after it is built by hand, journaled
  # as the scribe journals a message.
  def stopped_after_failing(records)
    failed = records.find { |record| record.dig("payload", "lifecycle") == "failed" }
    body = failed["payload"].except("error").merge("lifecycle" => "stopped")
    event = Lain::Ext::Event.new(kind: :message, body:,
                                 from: failed["from"], to: failed["to"], causal_parents: failed["causal_parents"],
                                 correlation: failed["correlation"])
    io = StringIO.new
    Lain::Journal.new(io:) << Lain::Telemetry::Message.from_event(event)
    [*records, JSON.parse(io.string)]
  end

  def answered_and_failed
    RecordedSpawnSession.new(
      parent_responses: [tool_response(["tu_1", "subagent", { "prompt" => "investigate" }]),
                         tool_response(["tu_2", "subagent", { "prompt" => "loop" }]), text_response("parent done")],
      child_responses: [text_response("found it"), tool_response(["e1", "echo", { "text" => "again" }])]
    ).run.records
  end

  it "raises on a session whose spawn moves after it failed, since it reads the lineages whole" do
    expect { described_class.new(stopped_after_failing(answered_and_failed)) }
      .to raise_error(Lain::TransitionTable::IllegalMove, /no move :stopped from :failed/)
  end
end
