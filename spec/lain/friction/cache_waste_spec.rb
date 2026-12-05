# frozen_string_literal: true

require "bigdecimal"

# The two halves of a cache-waste meter, joined. `Bench::Rewrites` knows
# WHERE a prompt prefix broke; the Journal's `turn_usage` records know what the
# next call was BILLED for; `PriceBook` turns the difference into dollars.
#
# The card's central difficulty is segmentation. `Bench::Rewrites` documents
# (rewrites.rb:34-42) that `Request#prefix_digests` folds `model` into every
# entry, so a `/model` switch disagrees at every shared position and reads as
# one rewrite at the earliest -- "indistinguishable from a real prefix edit".
# `/model` is a normal move, so an unsegmented waste meter inflates on most real
# sessions. Every chain below that must be genuinely per-model is built through
# a REAL `Lain::Request`, so the pin breaks if that conflation ever changes.
#
# Fixtures are literal Hashes with NON-ZERO cache fields on purpose:
# `Provider::Mock` reports all-zero cache fields (`response.rb:49`), so a
# mock-backed fixture would let every assertion here pass while asserting
# nothing.
RSpec.describe Lain::Friction::CacheWaste do
  # The `request_sent` shape `Telemetry::RequestSent#to_journal` writes: the
  # model lives in `payload` because the payload IS `Request#cache_payload`.
  def request_sent(chain, model: "claude-opus-4-8")
    { "type" => "request_sent", "digest" => "blake3:req", "payload" => { "model" => model },
      "stream" => true, "extra" => {}, "prefix_digests" => chain,
      "prefix_chain_version" => Lain::Request::PREFIX_CHAIN_VERSION }
  end

  # The `turn_usage` shape, which is where the BILLED cache split lives.
  def turn_usage(model: "claude-opus-4-8", creation: 0, read: 0, input: 0, output: 0)
    { "type" => "turn_usage", "digest" => "blake3:turn", "model" => model, "stop_reason" => "end_turn",
      "usage" => { "input_tokens" => input, "output_tokens" => output,
                   "cache_creation_input_tokens" => creation, "cache_read_input_tokens" => read } }
  end

  # A real chain, so "the chains are per-model" is exercised rather than assumed.
  def real_chain(model:, text: "hi")
    Lain::Request.new(
      model:,
      system: [{ "type" => "text", "text" => "be terse", "cache" => true }],
      messages: [{ "role" => "user", "content" => [{ "type" => "text", "text" => text, "cache" => true }] }],
      max_tokens: 64
    ).prefix_digests
  end

  # The `capability_degraded` shape `Telemetry::CapabilityDegraded#to_journal`
  # writes, and which `Bench::Session::Loader#degraded` already reads offline.
  # Taken verbatim from the round-8 ollama session journal.
  def capability_degraded(capability: "prompt_caching")
    { "type" => "capability_degraded", "capability" => capability,
      "requirer" => "Lain::Context", "provider" => "Lain::Provider::Ollama" }
  end

  # A broken prefix reports re-billed tokens and their cost.
  describe "a prefix that broke, and the cache creation the next call was billed for" do
    subject(:waste) { described_class.from_journal(entries) }

    let(:entries) do
      [request_sent([[0, "blake3:a"]]),
       turn_usage(creation: 20_000),
       request_sent([[0, "blake3:a-EDITED"]]),
       turn_usage(creation: 12_000)]
    end

    it "attributes one re-billing, at the depth the prefix broke" do
      expect(waste.count).to eq(1)
      expect(waste.first.depth).to eq(0)
    end

    it "counts the tokens the call AFTER the break re-bought" do
      expect(waste.rebilled_tokens).to eq(12_000)
    end

    # 12_000 tokens x opus cache-creation ($6.25/MTok, the corrected table)
    # = $0.075 exactly. BigDecimal throughout: a drifting cost metric is worse
    # than none (price_book.rb's own reasoning).
    it "prices those tokens at that call's own model rate" do
      expect(waste.rebilled_cost.amount).to eq(BigDecimal("0.075"))
      expect(waste.rebilled_cost).to be_complete
    end

    # The non-inflation guard, and the reason this is not just "sum every
    # cache_creation": the FIRST call's 20_000-token write had no preceding
    # break, so it bought a cache rather than re-buying one.
    it "does not count a cache write that no break preceded" do
      expect(waste.rebilled_tokens).not_to eq(32_000)
    end
  end

  # A model switch is not counted as waste. THE card's central difficulty.
  describe "a prefix divergence that is only a model switch" do
    subject(:waste) { described_class.from_journal(entries) }

    let(:entries) do
      [request_sent(real_chain(model: "claude-opus-4-8"), model: "claude-opus-4-8"),
       turn_usage(model: "claude-opus-4-8", creation: 20_000),
       request_sent(real_chain(model: "claude-haiku-4-5"), model: "claude-haiku-4-5"),
       turn_usage(model: "claude-haiku-4-5", creation: 12_000)]
    end

    # The half that makes the rest non-vacuous: UNSEGMENTED, this exact journal
    # reads as a real prefix edit. If Bench::Rewrites ever stopped reporting it,
    # this example fails and the segmentation below stops proving anything.
    it "is one rewrite to the unsegmented projection" do
      expect(Lain::Bench::Rewrites.from_journal(entries).count).to eq(1)
    end

    it "attributes no re-billing to it" do
      expect(waste.count).to eq(0)
      expect(waste.rebilled_tokens).to eq(0)
      expect(waste.rebilled_cost.amount).to eq(BigDecimal(0))
      expect(waste.rebilled_cost).to be_complete
    end

    it "reports the switch, so the absence is explained rather than merely silent" do
      expect(waste.model_switches).to eq(1)
    end

    it "still sees both models" do
      expect(waste.models).to contain_exactly("claude-opus-4-8", "claude-haiku-4-5")
    end
  end

  # The other half: segmentation must not SUPPRESS a real edit that
  # happens to sit near a switch. Within one model's segment, a real break is
  # still a break.
  describe "a real edit inside one model's run, after a switch" do
    subject(:waste) { described_class.from_journal(entries) }

    let(:entries) do
      [request_sent([[0, "blake3:a"]], model: "claude-opus-4-8"),
       turn_usage(model: "claude-opus-4-8", creation: 20_000),
       request_sent([[0, "blake3:h"]], model: "claude-haiku-4-5"),
       turn_usage(model: "claude-haiku-4-5", creation: 5_000),
       request_sent([[0, "blake3:h-EDITED"]], model: "claude-haiku-4-5"),
       turn_usage(model: "claude-haiku-4-5", creation: 8_000)]
    end

    it "counts the in-segment edit and not the switch" do
      expect(waste.count).to eq(1)
      expect(waste.rebilled_tokens).to eq(8_000)
      expect(waste.model_switches).to eq(1)
    end

    # 8_000 x haiku cache-creation ($1.25/MTok) = $0.01. Priced at HAIKU, not
    # at the opus rate the session opened with.
    it "prices the re-billing at the segment's model, not the session's first" do
      expect(waste.rebilled_cost.amount).to eq(BigDecimal("0.01"))
    end
  end

  # A session whose cache never broke.
  describe "a session where every call read the cache" do
    subject(:waste) { described_class.from_journal(entries) }

    let(:entries) do
      [request_sent([[0, "blake3:a"]], model: "claude-sonnet-4-6"),
       turn_usage(model: "claude-sonnet-4-6", read: 100_000),
       request_sent([[0, "blake3:a"]], model: "claude-sonnet-4-6"),
       turn_usage(model: "claude-sonnet-4-6", read: 100_000)]
    end

    it "reports no waste" do
      expect(waste.count).to eq(0)
      expect(waste.rebilled_tokens).to eq(0)
    end

    # The anti-metric guard (ROADMAP.md:233): a waste figure alone rewards an
    # agent that reads nothing. What the cache BOUGHT is reported beside it.
    it "reports what the cache bought" do
      expect(waste.cached_tokens).to eq(200_000)
    end

    # 200_000 sonnet tokens at the cache-read rate ($0.30/MTok) rather than as
    # fresh input ($3/MTok): $0.60 - $0.06 = $0.54 saved.
    it "prices what the cache bought" do
      expect(waste.cached_savings.amount).to eq(BigDecimal("0.54"))
      expect(waste.cached_savings).to be_complete
    end
  end

  # The reusable object the card asks for: `cache_read_input_tokens == 0`,
  # segmented per model, is exactly ROADMAP.md:221-225's cache-aware compaction
  # scheduler sensor ("run only when the cache is already cold"). It is an
  # object so that scheduler is a card, not a re-derivation out of report prose.
  describe "the per-call cache fact" do
    subject(:waste) do
      described_class.from_journal(
        [request_sent([[0, "blake3:a"]]), turn_usage(creation: 20_000, read: 0),
         request_sent([[0, "blake3:a"]]), turn_usage(creation: 0, read: 90_000)]
      )
    end

    it "answers cold? per call, from the billed cache read alone" do
      expect(waste.calls.map(&:cold?)).to eq([true, false])
    end

    it "carries the model each reading belongs to, so a scheduler segments the same way" do
      expect(waste.calls.map(&:model)).to eq(%w[claude-opus-4-8 claude-opus-4-8])
    end

    # A `request_sent` with no following `turn_usage` is how a FAILURE reads
    # (middleware/journal_requests.rb:20). An attempt that was never billed is
    # not a priced call and must not become a free one.
    it "counts only calls the Journal actually billed" do
      unbilled = described_class.from_journal([request_sent([[0, "blake3:a"]])])

      expect(unbilled.calls).to be_empty
    end

    # The mirror limit, and the reason every figure is scoped to "priced
    # calls" rather than to the session: `Middleware::JournalRequests` is wired
    # into the MAIN agent alone, so a subagent's `turn_usage` arrives with no
    # `request_sent` beside it -- no chain, so no attributable prefix.
    it "ignores a usage record that no request preceded" do
      orphan = described_class.from_journal([turn_usage(creation: 50_000, read: 50_000)])

      expect(orphan.calls).to be_empty
      expect(orphan.cached_tokens).to eq(0)
    end
  end

  describe "a summarizer's request journaled between a request and its own usage" do
    let(:summarizer) do
      request_sent([[0, "blake3:other"]], model: "claude-haiku-4-5").merge("requester" => "summarizer")
    end

    it "pairs the usage to the agent's request, not the summarizer's" do
      waste = described_class.from_journal([request_sent([[0, "blake3:a"]]), summarizer, turn_usage(creation: 10)])

      expect(waste.calls.map(&:chain)).to eq([[[0, "blake3:a"]]])
      expect(waste.refused_usages).to eq(0)
    end

    it "reads a request with no requester as the agent's" do
      expect(described_class.from_journal([request_sent([[0, "blake3:a"]]), turn_usage(creation: 10)]).calls.size)
        .to eq(1)
    end
  end

  describe "a model with no price" do
    subject(:waste) do
      described_class.from_journal(
        [request_sent([[0, "blake3:a"]], model: "claude-fable-5"),
         turn_usage(model: "claude-fable-5", creation: 10_000),
         request_sent([[0, "blake3:a-EDITED"]], model: "claude-fable-5"),
         turn_usage(model: "claude-fable-5", creation: 7_000)]
      )
    end

    # PriceBook raises UnknownModel rather than guessing, and `qa-lain friction`
    # must not die on a journal it was handed. Reported in TOKENS, never priced
    # at zero: "a silently-free model is a lie" (price_book.rb:48-50).
    it "still counts the tokens" do
      expect(waste.rebilled_tokens).to eq(7_000)
    end

    it "prices nothing rather than pricing it free, and says the figure is incomplete" do
      expect(waste.rebilled_cost.amount).to eq(BigDecimal(0))
      expect(waste.rebilled_cost).not_to be_complete
      expect(waste.unpriced_models).to eq(["claude-fable-5"])
    end
  end

  describe "a journal that records no model at all" do
    subject(:waste) do
      described_class.from_journal(
        [{ "type" => "request_sent", "prefix_digests" => [[0, "blake3:a"]],
           "prefix_chain_version" => Lain::Request::PREFIX_CHAIN_VERSION },
         { "type" => "turn_usage", "digest" => "d", "model" => nil, "stop_reason" => "end_turn",
           "usage" => { "cache_creation_input_tokens" => 4_000 } },
         { "type" => "request_sent", "prefix_digests" => [[0, "blake3:b"]],
           "prefix_chain_version" => Lain::Request::PREFIX_CHAIN_VERSION },
         { "type" => "turn_usage", "digest" => "d", "model" => nil, "stop_reason" => "end_turn",
           "usage" => { "cache_creation_input_tokens" => 3_000 } }]
      )
    end

    # Nothing to segment ON, so the un-modelled calls form one segment and read
    # exactly as Bench::Rewrites reads them today -- no worse, and no dollars
    # invented for a model nobody recorded.
    it "keeps the unsegmented reading and reports it unpriced" do
      expect(waste.rebilled_tokens).to eq(3_000)
      expect(waste.rebilled_cost.amount).to eq(BigDecimal(0))
      expect(waste.rebilled_cost).not_to be_complete
      expect(waste.unpriced_models).to eq([described_class::UNRECORDED_MODEL])
    end
  end

  # `chunk_while` chunked into MAXIMAL CONSECUTIVE runs, so an alternating
  # `/model` session put every opus call in a run of length 1 and the meter
  # became structurally incapable of reporting anything. But the prompt cache is
  # keyed per `(model, prefix)` -- an intervening haiku call does not touch the
  # opus cache, so two opus calls with a haiku between them genuinely share a
  # cache and genuinely re-bill. `rewrites.rb:41` says segment per ARM, not per
  # consecutive run.
  describe "a session that alternates models across a real edit" do
    subject(:waste) { described_class.from_journal(entries) }

    # opus prefix genuinely edited on every opus turn; haiku's never changes.
    let(:entries) do
      %w[a a-EDIT-1 a-EDIT-2].each_with_index.flat_map do |opus_digest, index|
        [request_sent([[0, "blake3:#{opus_digest}"]], model: "claude-opus-4-8"),
         turn_usage(model: "claude-opus-4-8", creation: 30_000),
         request_sent([[0, "blake3:h"]], model: "claude-haiku-4-5"),
         turn_usage(model: "claude-haiku-4-5", creation: 1_000, read: index)]
      end
    end

    it "compares the opus calls across the intervening haiku ones" do
      expect(waste.count).to eq(2)
      expect(waste.rebilled_tokens).to eq(60_000)
    end

    # 60_000 x opus cache-creation ($6.25/MTok) = $0.375.
    it "prices the whole re-billing" do
      expect(waste.rebilled_cost.amount).to eq(BigDecimal("0.375"))
      expect(waste.rebilled_cost).to be_complete
    end

    it "still counts every consecutive model change as a switch" do
      expect(waste.model_switches).to eq(5)
    end

    # The contradiction the panel found: the unsegmented analyzer reported five
    # rewrites in the SAME render where the priced one issued a clean bill.
    it "does not issue a clean bill while Bench::Rewrites reports churn" do
      expect(Lain::Bench::Rewrites.from_journal(entries).count).to be_positive
      expect(Lain::Friction::Report.new(entries).render).not_to include("cache_waste: none")
    end
  end

  # `Tools::Subagent` hands the child the SESSION's journal, and its
  # long-lived actor can land a `turn_usage` between the parent's `request_sent`
  # and the parent's own. Positional pairing then consumes the CHILD's record as
  # the parent's and discards the parent's real one.
  describe "a subagent's usage journaled between a request and its own usage" do
    subject(:waste) { described_class.from_journal(entries) }

    # The ORDER here is the fixture, not an arrangement detail. The interloper
    # must sit after a request that already has a predecessor IN ITS ARM --
    # placed before the first request's usage it does not reproduce at all, and
    # an early draft of this example scored a coincidentally-correct 12,000 and
    # proved nothing. Both orderings pass now, so nothing else in the suite can
    # catch a later tidy that moves it back to the harmless position.
    let(:entries) do
      [request_sent([[0, "blake3:a"]], model: "claude-opus-4-8"),
       turn_usage(model: "claude-opus-4-8", creation: 20_000),
       request_sent([[0, "blake3:a-EDITED"]], model: "claude-opus-4-8"),
       turn_usage(model: "claude-haiku-4-5", creation: 500_000),
       turn_usage(model: "claude-opus-4-8", creation: 12_000)]
    end

    it "refuses the interloper rather than pairing it with the parent's request" do
      expect(waste.calls.size).to eq(2)
      expect(waste.models).to eq(["claude-opus-4-8"])
    end

    it "keeps the request pending so its OWN usage still pairs" do
      expect(waste.rebilled_tokens).to eq(12_000)
      expect(waste.rebilled_cost.amount).to eq(BigDecimal("0.075"))
    end

    it "counts the refusal rather than dropping it silently" do
      expect(waste.refused_usages).to eq(1)
    end

    it "never pairs a spawned child's usage on the parent's own model with the parent's request" do
      child = turn_usage(model: "claude-opus-4-8", creation: 500_000).merge("spawn" => "blake3:spawn")
      paired = described_class.from_journal(
        [request_sent([[0, "blake3:a"]]), child, turn_usage(model: "claude-opus-4-8", creation: 9_000)]
      )

      expect(paired.calls.map { |call| call.usage.cache_creation_input_tokens }).to eq([9_000])
    end

    it "never pairs the judge's usage on the parent's own model with the parent's request" do
      judged = turn_usage(model: "claude-opus-4-8", creation: 500_000).merge("requester" => "auto_approver")
      paired = described_class.from_journal(
        [request_sent([[0, "blake3:a"]]), judged, turn_usage(model: "claude-opus-4-8", creation: 9_000)]
      )

      expect(paired.calls.map { |call| call.usage.cache_creation_input_tokens }).to eq([9_000])
    end

    # Containment, not equality: the two fields legitimately differ in
    # specificity (a request may name the alias where the usage reports the
    # resolved snapshot).
    it "accepts a usage whose model merely differs in specificity" do
      paired = described_class.from_journal(
        [request_sent([[0, "blake3:a"]], model: "claude-opus-4-8"),
         turn_usage(model: "claude-opus-4-8-20260101", creation: 9_000)]
      )

      expect(paired.calls.size).to eq(1)
      expect(paired.refused_usages).to eq(0)
    end
  end

  # `rebilled_cost` summed only the priceable rebills, so a mixed journal
  # with the break on the UNPRICED side printed the exact `$0.000000` that was
  # already removed for the all-unpriced case. The object must know whether the
  # figure behind it is complete.
  describe "a figure that could only be partly priced" do
    subject(:waste) { described_class.from_journal(entries) }

    # fable breaks (unpriced); opus never does. So models != unpriced_models,
    # while every DOLLAR of the re-billing is unknown.
    let(:entries) do
      [request_sent([[0, "blake3:f"]], model: "claude-fable-5"),
       turn_usage(model: "claude-fable-5", creation: 10_000),
       request_sent([[0, "blake3:f-EDITED"]], model: "claude-fable-5"),
       turn_usage(model: "claude-fable-5", creation: 7_000),
       request_sent([[0, "blake3:o"]], model: "claude-opus-4-8"),
       turn_usage(model: "claude-opus-4-8", read: 100_000)]
    end

    it "counts the tokens but declares the cost incomplete" do
      expect(waste.rebilled_tokens).to eq(7_000)
      expect(waste.rebilled_cost.amount).to eq(BigDecimal(0))
      expect(waste.rebilled_cost).not_to be_complete
    end

    it "marks a savings figure incomplete when an unpriced model read the cache" do
      mixed = described_class.from_journal(
        [request_sent([[0, "blake3:f"]], model: "claude-fable-5"),
         turn_usage(model: "claude-fable-5", read: 1_000_000),
         request_sent([[0, "blake3:o"]], model: "claude-opus-4-8"),
         turn_usage(model: "claude-opus-4-8", read: 2_000)]
      )

      expect(mixed.cached_savings).not_to be_complete
    end

    # Zero tokens at an unknown rate is exactly zero, so absence of pricing
    # only taints a figure that had tokens behind it.
    it "keeps a figure complete when the unpriced model bought nothing" do
      quiet = described_class.from_journal(
        [request_sent([[0, "blake3:f"]], model: "claude-fable-5"),
         turn_usage(model: "claude-fable-5", read: 0),
         request_sent([[0, "blake3:o"]], model: "claude-opus-4-8"),
         turn_usage(model: "claude-opus-4-8", read: 2_000)]
      )

      expect(quiet.cached_savings).to be_complete
    end
  end

  # `payload["model"]` reached the render verbatim. A local model is
  # routinely configured BY PATH, and this report's stated constraint is
  # digests, token counts and dollars -- never a path.
  describe "a model name that is not a model name" do
    it "reduces a path-configured local model to its basename" do
      waste = described_class.from_journal(
        [request_sent([[0, "blake3:a"]], model: "/home/tara/models/qwen3-8b.gguf"),
         turn_usage(model: "/home/tara/models/qwen3-8b.gguf", creation: 5_000)]
      )

      expect(waste.models).to eq(["qwen3-8b.gguf"])
      expect(waste.models.join).not_to include("/home/tara")
    end

    it "refuses a non-String model rather than stringifying whatever it is" do
      leaky = { "note" => "sk-ant-LEAKED", "path" => "/home/someone/private" }
      waste = described_class.from_journal(
        [request_sent([[0, "blake3:a"]], model: leaky),
         { "type" => "turn_usage", "digest" => "d", "model" => leaky, "stop_reason" => "end_turn",
           "usage" => { "cache_creation_input_tokens" => 5_000 } }]
      )

      expect(waste.models).to eq([described_class::UNRECORDED_MODEL])
    end

    it "leaves an ordinary vendor or namespaced name alone" do
      %w[claude-opus-4-8 qwen3:8b llama3.1-70b].each do |name|
        waste = described_class.from_journal(
          [request_sent([[0, "blake3:a"]], model: name), turn_usage(model: name, creation: 1)]
        )

        expect(waste.models).to eq([name])
      end
    end
  end

  # The card asked for the cache fact as a REUSABLE object, and
  # ROADMAP.md:221-225's scheduler asks "is the cache cold right now" of the
  # `turn_usage` it just saw. Reaching it through `from_journal` would re-fold
  # the whole journal every turn, over `request_sent` payloads that
  # `Telemetry::RequestSent` itself calls O(n^2) in bytes.
  describe "the cache fact, reachable from one usage record alone" do
    it "answers cold? without a request, a chain or a journal fold" do
      fact = described_class.cache_fact(turn_usage(creation: 5_000, read: 0))

      expect(fact.cold?).to be(true)
      expect(fact.model).to eq("claude-opus-4-8")
    end

    it "answers warm when the cache served the turn" do
      expect(described_class.cache_fact(turn_usage(read: 90_000))).not_to be_cold
    end

    it "sanitizes the model name on this door too" do
      fact = described_class.cache_fact(turn_usage(model: "/home/tara/models/qwen3-8b.gguf", read: 1))

      expect(fact.model).to eq("qwen3-8b.gguf")
    end
  end

  # NIT: `cache_waste.rb` argued to inherit Ledger::Index::Entry's raise on a
  # usage-less record while `price_for` twenty lines below declined instead.
  # One doctrine: DECLINE, never fabricate and never crash a report the user
  # ran over whatever journal they had.
  describe "a corrupt payment record" do
    subject(:waste) do
      described_class.from_journal(
        [request_sent([[0, "blake3:a"]]),
         { "type" => "turn_usage", "digest" => "d", "model" => "claude-opus-4-8",
           "stop_reason" => "end_turn" },
         request_sent([[0, "blake3:a-EDITED"]]),
         turn_usage(creation: 12_000)]
      )
    end

    it "does not crash the report" do
      expect { waste }.not_to raise_error
    end

    it "declines the record and counts it, rather than pricing it free" do
      expect(waste.refused_usages).to eq(1)
      expect(waste.calls.size).to eq(1)
    end
  end

  # A provider with no prompt cache reports BOTH cache fields as 0 on every
  # call (`provider/ollama/decoding.rb:91-93`), so the fixtures in this block are
  # all-zero where every other fixture in this file is deliberately not. That is
  # not an exemption from the premise at the top: all-zero IS the shape under
  # test here, and what is asserted is the capability the journal recorded --
  # a fact no cache field can supply, and the one every token figure in this
  # class had silently assumed the answer to.
  describe "a journal that records the provider had no prompt cache" do
    subject(:waste) do
      described_class.from_journal(
        [capability_degraded,
         request_sent([[0, "blake3:a"]], model: "qwen3-coder:30b"),
         turn_usage(model: "qwen3-coder:30b"),
         request_sent([[0, "blake3:a-EDITED"]], model: "qwen3-coder:30b"),
         turn_usage(model: "qwen3-coder:30b")]
      )
    end

    it "carries the degraded capability the journal recorded" do
      expect(waste.degraded.to_a).to eq(%i[prompt_caching])
    end

    it "answers that there was no prompt cache to waste" do
      expect(waste).to be_prompt_cache_degraded
    end

    it "still attributes the prefix break, which happened whether or not it was billed" do
      expect(waste.count).to eq(1)
      expect(waste.rebilled_tokens).to be_zero
    end

    it "stays deeply frozen with the capability fact aboard" do
      expect(waste).to be_deeply_frozen
    end
  end

  # Review fix (Linus). `capability_degraded` is written ONCE per session and
  # names a PROVIDER; every figure in this class is keyed by MODEL, because a
  # model is all `request_sent`/`turn_usage` record. The two cannot be joined,
  # so a session that degraded prompt_caching on ollama and then `/model`-switched
  # to a provider that really caches carries a session-wide "degraded" flag over
  # calls that genuinely read and re-bought a cache. Claiming cachelessness there
  # would swallow those tokens under a sentence contradicting them -- the exact
  # "two true numbers that read as a lie" defect this card exists to remove.
  describe "a degraded record over calls that did use a cache" do
    def switched(read:, creation: 0)
      [capability_degraded,
       request_sent([[0, "blake3:a"]], model: "qwen3-coder:30b"), turn_usage(model: "qwen3-coder:30b"),
       request_sent([[0, "blake3:b"]], model: "claude-opus-4-8"), turn_usage(model: "claude-opus-4-8", read:),
       request_sent([[0, "blake3:b-EDITED"]], model: "claude-opus-4-8"),
       turn_usage(model: "claude-opus-4-8", creation:, read: 100_000)]
    end

    it "still answers that the RECORD said the cache was degraded" do
      expect(described_class.from_journal(switched(read: 200_000, creation: 90_000)))
        .to be_prompt_cache_degraded
    end

    it "declines the cacheless CLAIM while a cache read contradicts it" do
      expect(described_class.from_journal(switched(read: 200_000, creation: 90_000)))
        .not_to be_no_prompt_cache
    end

    # The re-billed half of the predicate, ISOLATED: not one cache read in the
    # whole session, so `cached_tokens.zero?` is true and only the re-billing
    # stands between the record and the cacheless claim. A mutant dropping that
    # conjunct survives every other example here.
    it "declines it on a re-billed cache write alone, with no cache read anywhere" do
      waste = described_class.from_journal(
        [capability_degraded,
         request_sent([[0, "blake3:a"]], model: "claude-opus-4-8"),
         turn_usage(model: "claude-opus-4-8"),
         request_sent([[0, "blake3:a-EDITED"]], model: "claude-opus-4-8"),
         turn_usage(model: "claude-opus-4-8", creation: 40_000)]
      )

      expect(waste.cached_tokens).to be_zero
      expect(waste.rebilled_tokens).to eq(40_000)
      expect(waste).to be_prompt_cache_degraded
      expect(waste).not_to be_no_prompt_cache
    end

    it "makes the claim only when nothing measured contradicts the record" do
      quiet = described_class.from_journal(
        [capability_degraded, request_sent([[0, "blake3:a"]], model: "qwen3-coder:30b"),
         turn_usage(model: "qwen3-coder:30b")]
      )

      expect(quiet).to be_no_prompt_cache
    end
  end

  # Review fix (Jeremy). `qa-lain friction` is a reader of whatever journal a user
  # points it at, and `Capability::DegradedSet` maps `to_sym` over every member.
  # Any non-nil value that does not answer it raised NoMethodError straight out
  # of the report -- the crash `Pairing`'s decline-never-crash doctrine exists to
  # prevent, and which the source comment already claimed was handled.
  describe "a capability_degraded record whose capability is not a name" do
    it "drops every value that cannot be a capability, rather than raising" do
      %i[nil number array object boolean].zip([nil, 7, [], { "n" => 1 }, true]).each do |label, value|
        waste = described_class.from_journal(
          [{ "type" => "capability_degraded", "capability" => value },
           request_sent([[0, "blake3:a"]]), turn_usage(read: 5)]
        )

        expect(waste.degraded.to_a).to eq([]), "#{label} was not dropped"
        expect(waste).not_to be_prompt_cache_degraded
      end
    end

    it "keeps a real capability recorded alongside a torn one" do
      waste = described_class.from_journal(
        [{ "type" => "capability_degraded", "capability" => 7 }, capability_degraded,
         request_sent([[0, "blake3:a"]]), turn_usage]
      )

      expect(waste.degraded.to_a).to eq(%i[prompt_caching])
    end
  end

  # The last AC, and the reason the fact is a RECORD rather than an inference:
  # `capability_degraded` is written only where a `:degrade` policy resolved a
  # missing capability, on the live chat path. A strict-policy run and a
  # hand-assembled journal both carry none, and neither is evidence of a cache.
  describe "a journal that records no degraded capability" do
    it "does not read that absence as a working prompt cache" do
      waste = described_class.from_journal([request_sent([[0, "blake3:a"]]), turn_usage])

      expect(waste).not_to be_prompt_cache_degraded
      expect(waste.degraded).to be_empty
    end

    it "reads some OTHER degraded capability as no answer about the cache" do
      waste = described_class.from_journal(
        [capability_degraded(capability: "thinking"), request_sent([[0, "blake3:a"]]), turn_usage]
      )

      expect(waste.degraded.to_a).to eq(%i[thinking])
      expect(waste).not_to be_prompt_cache_degraded
    end
  end

  describe "as a value" do
    # Two calls with a break between them, so `@rebills` is POPULATED and the
    # Rebill/Dollars members are actually exercised -- a one-call fixture
    # leaves the array empty and proves nothing about them.
    it "is deeply frozen, like every value derived from the Journal" do
      waste = described_class.from_journal(
        [request_sent([[0, "blake3:a"]]), turn_usage(creation: 20_000, read: 5_000),
         request_sent([[0, "blake3:a-EDITED"]]), turn_usage(creation: 12_000, read: 9_000)]
      )

      expect(waste.count).to eq(1)
      expect(waste).to be_deeply_frozen
    end
  end

  # Rendered through the report this joins, which is where the ACs are phrased.
  describe "rendered through Friction::Report" do
    def render(entries) = Lain::Friction::Report.new(entries).render

    it "is named among the analyzers that ran" do
      expect(Lain::Friction::Report::ANALYZERS).to include("Friction::CacheWaste")
    end

    it "states the re-billed token count and its cost" do
      rendered = render([request_sent([[0, "blake3:a"]]), turn_usage(creation: 20_000),
                         request_sent([[0, "blake3:a-EDITED"]]), turn_usage(creation: 12_000)])

      expect(rendered).to include("cache_waste")
      expect(rendered).to include("12000")
      expect(rendered).to include("0.075")
    end

    # The anti-metric half: never a waste figure on its own.
    it "reports the waste beside what the cache bought" do
      rendered = render([request_sent([[0, "blake3:a"]]), turn_usage(creation: 20_000, read: 5_000),
                         request_sent([[0, "blake3:a-EDITED"]]), turn_usage(creation: 12_000, read: 40_000)])

      expect(rendered).to include("45000")
      expect(rendered).to include("served from cache")
    end

    # The report must attribute no waste to it AND SAY WHY.
    it "says why a model switch is not waste" do
      rendered = render([request_sent(real_chain(model: "claude-opus-4-8"), model: "claude-opus-4-8"),
                         turn_usage(model: "claude-opus-4-8", creation: 20_000),
                         request_sent(real_chain(model: "claude-haiku-4-5"), model: "claude-haiku-4-5"),
                         turn_usage(model: "claude-haiku-4-5", creation: 12_000)])

      expect(rendered).to include("model switch")
      expect(rendered).to include(Lain::Friction::Report::MODEL_SWITCH_NOTE)
    end

    # Stated, not omitted.
    it "states there was no cache waste rather than omitting the section" do
      rendered = render([request_sent([[0, "blake3:a"]], model: "claude-sonnet-4-6"),
                         turn_usage(model: "claude-sonnet-4-6", read: 100_000),
                         request_sent([[0, "blake3:a"]], model: "claude-sonnet-4-6"),
                         turn_usage(model: "claude-sonnet-4-6", read: 100_000)])

      expect(rendered).to include("cache_waste: none")
      expect(rendered).to include("200000")
    end

    # The round-8 ollama session rendered `4 prefix rewrites detected`
    # and, two lines later, `saving $0.000000` -- a confident dollar figure from
    # a provider that has no cache to save with.
    it "says the provider does not cache, and quotes no saving, when the journal recorded that" do
      rendered = render([capability_degraded,
                         request_sent([[0, "blake3:a"]], model: "qwen3-coder:30b"),
                         turn_usage(model: "qwen3-coder:30b"),
                         request_sent([[0, "blake3:a-EDITED"]], model: "qwen3-coder:30b"),
                         turn_usage(model: "qwen3-coder:30b")])

      expect(rendered).to include("does not cache")
      expect(rendered).not_to include("saving $")
      expect(rendered).not_to include("$0.000000")
    end

    # The headline and the context sentence are two withholdings, and each needs
    # its own pin: "0 tokens served from cache" is a true measurement that still
    # implies a cache which happened to serve nothing, so a cacheless session
    # must not be described with it even once the vacuous dollar tail is gone.
    it "does not describe a cacheless session as a cache that served zero" do
      rendered = render([capability_degraded,
                         request_sent([[0, "blake3:a"]], model: "qwen3-coder:30b"),
                         turn_usage(model: "qwen3-coder:30b")])

      expect(rendered).to include("with no prompt cache to serve or save against")
      expect(rendered).not_to include("tokens served from cache")
    end

    # Two journals identical but for the one record, so the cacheless
    # statement is pinned to the RECORD rather than to the all-zero cache
    # fields both journals share -- an inference from those fields cannot tell a
    # cacheless provider from a session too short to have cached anything, and
    # the report may claim neither.
    it "does not read an absent capability record as either answer" do
      session = [request_sent([[0, "blake3:a"]], model: "qwen3-coder:30b"),
                 turn_usage(model: "qwen3-coder:30b"),
                 request_sent([[0, "blake3:a-EDITED"]], model: "qwen3-coder:30b"),
                 turn_usage(model: "qwen3-coder:30b")]

      unrecorded = render(session)

      expect(unrecorded).to include("cache_waste")
      expect(unrecorded).not_to include("does not cache")
      expect(unrecorded).not_to eq(render([capability_degraded] + session))
    end

    # Review fix (Linus), rendered. The cacheless sentence must not appear over a
    # line that is simultaneously billing a cache, and the real tokens and the
    # real saving must survive.
    it "reports the real cache reads and saving when a degraded session switched to a caching model" do
      rendered = render([capability_degraded,
                         request_sent([[0, "blake3:a"]], model: "qwen3-coder:30b"),
                         turn_usage(model: "qwen3-coder:30b"),
                         request_sent([[0, "blake3:b"]], model: "claude-opus-4-8"),
                         turn_usage(model: "claude-opus-4-8", read: 200_000),
                         request_sent([[0, "blake3:b-EDITED"]], model: "claude-opus-4-8"),
                         turn_usage(model: "claude-opus-4-8", creation: 90_000, read: 100_000)])

      expect(rendered).to include("300000 tokens served from cache")
      expect(rendered).to include("saving $1.350000")
      expect(rendered).not_to include("does not cache")
      expect(rendered).not_to include("no prompt cache to serve or save against")
    end

    # The same, with nothing re-billed: the "none" headline must not become the
    # cacheless one while a quarter-million cache reads sit under it.
    it "does not swallow real cache reads under the cacheless headline" do
      rendered = render([capability_degraded,
                         request_sent([[0, "blake3:a"]], model: "qwen3-coder:30b"),
                         turn_usage(model: "qwen3-coder:30b"),
                         request_sent([[0, "blake3:b"]], model: "claude-opus-4-8"),
                         turn_usage(model: "claude-opus-4-8", read: 250_000)])

      expect(rendered).to include("250000 tokens served from cache")
      expect(rendered).not_to include("does not cache")
    end

    # Review fix (Jeremy, judgement taken). The reported sentence -- `saving
    # $0.000000` -- survived on any journal carrying no capability record, which
    # is every recorded bench session and every strict-policy run. Withheld now
    # for a reason that needs no inference about the provider: zero tokens times
    # any rate is zero, so the figure reports the multiplication, not the
    # session. The token count stays; only the vacuous dollar tail goes.
    it "quotes no dollar saving when no cache tokens were served, capability record or not" do
      rendered = render([request_sent([[0, "blake3:a"]], model: "qwen3-coder:30b"),
                         turn_usage(model: "qwen3-coder:30b"),
                         request_sent([[0, "blake3:a-EDITED"]], model: "qwen3-coder:30b"),
                         turn_usage(model: "qwen3-coder:30b")])

      expect(rendered).to include("0 tokens served from cache")
      expect(rendered).not_to include("$0.000000")
      expect(rendered).not_to include("saving $")
    end

    # The Friction doctrine (ROADMAP.md:1218-1223): a section PROPOSES with
    # evidence, it never applies. The waste line carries a knob, like every
    # other signal in this report.
    it "proposes a knob rather than applying anything" do
      rendered = render([request_sent([[0, "blake3:a"]]), turn_usage(creation: 20_000),
                         request_sent([[0, "blake3:a-EDITED"]]), turn_usage(creation: 12_000)])

      expect(rendered).to include(Lain::Friction::Report::KNOBS.fetch(:cache_waste))
    end

    # A "$0.000000" beside a non-zero token count reads as "this was free" --
    # the lie PriceBook refuses to tell by raising. Withheld, never zeroed.
    it "withholds the dollar figure when no model in the journal has a price" do
      rendered = render([request_sent([[0, "blake3:a"]], model: "claude-fable-5"),
                         turn_usage(model: "claude-fable-5", creation: 10_000),
                         request_sent([[0, "blake3:a-EDITED"]], model: "claude-fable-5"),
                         turn_usage(model: "claude-fable-5", creation: 7_000)])

      expect(rendered).to include("7000 tokens re-billed")
      expect(rendered).to include("cost unpriced")
      expect(rendered).to include("claude-fable-5")
      # The re-billing specifically carries no dollar figure. This assertion is
      # about the RE-BILLING alone and stays scoped to it: the savings figure is
      # withheld here too, but for the unrelated reason that zero tokens were
      # served (review fix, Jeremy) -- two withholdings with two causes, and
      # conflating them would let either one's regression hide behind the other.
      expect(rendered).not_to match(/re-billed[^;]*costing \$/)
    end

    # The bug the all-unpriced guard missed. `models != unpriced_models`
    # here, so the old predicate printed a figure -- and `rebilled_cost` had
    # dropped every unpriced rebill, so that figure was exactly `$0.000000`.
    it "withholds the dollar figure when the BREAK is on the unpriced side of a mixed journal" do
      rendered = render([request_sent([[0, "blake3:f"]], model: "claude-fable-5"),
                         turn_usage(model: "claude-fable-5", creation: 10_000),
                         request_sent([[0, "blake3:f-EDITED"]], model: "claude-fable-5"),
                         turn_usage(model: "claude-fable-5", creation: 7_000),
                         request_sent([[0, "blake3:o"]], model: "claude-opus-4-8"),
                         turn_usage(model: "claude-opus-4-8", read: 100_000)])

      expect(rendered).to include("7000 tokens re-billed")
      expect(rendered).to include("unpriced")
      expect(rendered).not_to include("$0.000000")
    end

    # The upper-bound reasoning and the main-agent scoping are both argued
    # in the source, where nobody running `qa-lain friction SESSION` sees them.
    it "puts the error direction and the scope in the sentence a user reads" do
      rendered = render([request_sent([[0, "blake3:a"]]), turn_usage(creation: 20_000),
                         request_sent([[0, "blake3:a-EDITED"]]), turn_usage(creation: 12_000)])

      expect(rendered).to include("at most 12000 tokens re-billed")
      expect(rendered).to include("main-agent calls")
    end

    it "counts every call and says how many were priced when none could be" do
      rendered = render([request_sent([[0, "blake3:a"]], model: "claude-fable-5"),
                         turn_usage(model: "claude-fable-5", creation: 10_000),
                         request_sent([[0, "blake3:a-EDITED"]], model: "claude-fable-5"),
                         turn_usage(model: "claude-fable-5", creation: 7_000)])

      expect(rendered).to include("2 main-agent calls, 0 priced")
      expect(rendered).to include("dollar figures exclude claude-fable-5")
    end

    it "says call, not calls, for a single call" do
      rendered = render([request_sent([[0, "blake3:a"]]), turn_usage(creation: 20_000)])

      expect(rendered).to include("1 main-agent call, 1 priced")
    end

    it "counts only the priced calls of a mixed journal as priced" do
      rendered = render([request_sent([[0, "blake3:a"]]), turn_usage(creation: 20_000),
                         request_sent([[0, "blake3:z"]], model: "claude-fable-5"),
                         turn_usage(model: "claude-fable-5", creation: 9_000)])

      expect(rendered).to include("2 main-agent calls, 1 priced")
    end

    # Integration check 9 greps a real run's journal for a credential
    # against exactly this. A local model is configured BY PATH.
    it "never renders a filesystem path, even as a model name" do
      rendered = render([request_sent([[0, "blake3:a"]], model: "/home/tara/models/qwen3-8b.gguf"),
                         turn_usage(model: "/home/tara/models/qwen3-8b.gguf", creation: 5_000)])

      expect(rendered).not_to include("/home/tara")
      expect(rendered).to include("qwen3-8b.gguf")
    end

    it "still prints dollars when only SOME of the journal's models are unpriced" do
      rendered = render([request_sent([[0, "blake3:a"]]), turn_usage(creation: 20_000),
                         request_sent([[0, "blake3:a-EDITED"]]), turn_usage(creation: 12_000),
                         request_sent([[0, "blake3:z"]], model: "claude-fable-5"),
                         turn_usage(model: "claude-fable-5", creation: 9_000)])

      expect(rendered).to include("$0.075000")
      expect(rendered).to include("dollar figures exclude claude-fable-5")
    end

    it "leaves a journal with no priced call alone, rather than reporting a zero" do
      expect(render([request_sent([[0, "blake3:a"]])])).not_to include("cache_waste")
    end

    it "renders byte-identical output across repeated calls" do
      entries = [request_sent([[0, "blake3:a"]]), turn_usage(creation: 20_000),
                 request_sent([[0, "blake3:a-EDITED"]]), turn_usage(creation: 12_000)]

      expect(render(entries)).to eq(render(entries))
    end

    # The privacy constraint, checked at integration against a real run's
    # journal: digests, token counts and dollars only. The model name is read
    # OUT of `payload`, which carries the whole message history -- so the one
    # field taken from it must be the only thing that can reach the render.
    it "emits no message content and no path, though it reads a payload full of both" do
      loud = request_sent([[0, "blake3:a"]])
      loud["payload"] = loud["payload"].merge(
        "messages" => [{ "role" => "user",
                         "content" => [{ "type" => "text", "text" => "the token is sk-ant-SECRETVALUE" }] }],
        "system" => "/home/someone/private/notes.md"
      )

      rendered = render([loud, turn_usage(creation: 20_000),
                         request_sent([[0, "blake3:a-EDITED"]]), turn_usage(creation: 12_000)])

      expect(rendered).not_to include("SECRETVALUE")
      expect(rendered).not_to include("/home/someone")
    end
  end

  describe "a long prompt that rewrote its prefix" do
    let(:tier) { Lain::Price.per_mtok(input: 2, output: 10, cache_creation: 2.5, cache_read: 0.2) }
    let(:price_book) do
      Lain::PriceBook.new(prices: {
                            "haiku" => Lain::Price.per_mtok(
                              input: 1, output: 5, cache_creation: 1.25, cache_read: 0.1,
                              tiers: [Lain::Price::Tier.new(above_prompt_tokens: 100_000, price: tier)]
                            )
                          })
    end
    let(:entries) do
      [request_sent([[0, "blake3:a"]], model: "claude-haiku-5-5"),
       turn_usage(model: "claude-haiku-5-5", creation: 20_000),
       request_sent([[0, "blake3:a-EDITED"]], model: "claude-haiku-5-5"),
       turn_usage(model: "claude-haiku-5-5", creation: 150_000)]
    end

    it "charges the rebill at the tier's cache-write rate" do
      waste = described_class.from_journal(entries, price_book:)

      expect(waste.rebilled_cost.amount).to eq(BigDecimal("0.375"))
    end

    it "prices the saving of a long cached prompt at the tier's rates" do
      cached = entries + [request_sent([[0, "blake3:a-EDITED"]], model: "claude-haiku-5-5"),
                          turn_usage(model: "claude-haiku-5-5", read: 150_000)]

      expect(described_class.from_journal(cached, price_book:).cached_savings.amount).to eq(BigDecimal("0.27"))
    end
  end

  describe "the time a call was journaled" do
    let(:half) { Lain::Price.per_mtok(input: 0, output: 0, cache_creation: 3, cache_read: 0) }
    let(:price_book) do
      Lain::PriceBook.new(prices: {
                            "deepseek" => Lain::Price.per_mtok(
                              input: 0, output: 0, cache_creation: 6, cache_read: 0,
                              off_peak: Lain::Price::OffPeak.new(price: half)
                            )
                          })
    end

    def rebilled_at(stamp)
      usage = turn_usage(model: "deepseek-v4", creation: 1_000_000).merge("ts" => stamp)
      entries = [request_sent([[0, "blake3:a"]], model: "deepseek-v4"), turn_usage(model: "deepseek-v4"),
                 request_sent([[0, "blake3:b"]], model: "deepseek-v4"), usage]
      described_class.from_journal(entries, price_book:).rebilled_cost.amount
    end

    it "charges a Sunday rebill at the off-peak rate" do
      expect(rebilled_at("2026-10-25T14:00:00Z")).to eq(BigDecimal(3))
    end

    it "charges a record with no ts at the standard rate" do
      expect(rebilled_at(nil)).to eq(BigDecimal(6))
    end
  end

  describe "the cause of each rebill" do
    def tool(name) = { "name" => name }

    def sent(chain, tools: [tool("read")], system: "s", reasoning: nil, stamp: "2026-10-23T10:00:00Z")
      request_sent(chain).merge("ts" => stamp, "payload" => { "model" => "claude-opus-4-8", "tools" => tools,
                                                              "system" => system, "reasoning" => reasoning })
    end

    def paid(creation: 100, read: 0) = turn_usage(creation:, read:)

    def causes_of(requests)
      described_class.from_journal(requests.flat_map { |request| [request, paid] }).map(&:cause)
    end

    it "names why each prefix broke" do
      requests = [sent([[0, "blake3:a"]]),
                  sent([[0, "blake3:b"]], tools: [tool("read"), tool("bash")]),
                  sent([[0, "blake3:c"]], tools: [tool("bash"), tool("read")]),
                  sent([[0, "blake3:d"]], tools: [tool("bash"), tool("read")], system: "t"),
                  sent([[0, "blake3:e"]], tools: [tool("bash"), tool("read")], system: "t",
                                          reasoning: { "effort" => "high" })]

      expect(causes_of(requests)).to eq(%i[tools_changed tool_order_changed system_changed effort_changed])
    end

    it "counts rebills by cause" do
      requests = [sent([[0, "blake3:a"]]), sent([[0, "blake3:b"]], system: "t"), sent([[0, "blake3:c"]], system: "u")]
      waste = described_class.from_journal(requests.flat_map { |request| [request, paid] })

      expect(waste.causes).to eq(system_changed: 2)
    end

    it "calls an edit at a message position an earlier-messages edit" do
      expect(causes_of([sent([[0, "blake3:a"]]), sent([[0, "blake3:b"]])])).to eq(%i[history_edited])
    end

    it "reads anchors the store lacks as an earlier-messages edit" do
      anchored = [sent([[0, "blake3:a"]]).merge("stands_on" => "blake3:#{"a" * 64}"),
                  sent([[0, "blake3:b"]]).merge("stands_on" => "blake3:#{"b" * 64}")]
      waste = described_class.from_journal(anchored.flat_map { |request| [request, paid] })

      expect(waste.map(&:cause)).to eq(%i[history_edited])
    end

    context "with the store the anchors live in" do
      let(:store) { Lain::Dag::Factory.store }
      let(:first) { Lain::Ext::Timeline.empty(store:).commit(role: :user, content: [{ "type" => "text", "text" => "1" }]) }
      let(:grown) { first.commit(role: :user, content: [{ "type" => "text", "text" => "2" }]) }
      let(:other) { first.commit(role: :user, content: [{ "type" => "text", "text" => "3" }]) }

      def waste_between(from, to)
        requests = [sent([[0, "blake3:a"]]).merge("stands_on" => from.head_digest),
                    sent([[0, "blake3:b"]]).merge("stands_on" => to.head_digest)]
        described_class.from_journal(requests.flat_map { |request| [request, paid] }, store:)
      end

      it "reads a history that only grew as a changed render" do
        expect(waste_between(first, grown).causes).to eq(render_changed: 1)
      end

      def rewound_record = { "type" => "rewound", "from" => grown.head_digest, "to" => first.head_digest }

      def waste_around_rewind(chains, anchors: [first, first])
        requests = chains.zip(anchors).map { |chain, anchor| sent(chain).merge("stands_on" => anchor.head_digest) }
        described_class.from_journal([requests[0], paid, rewound_record, requests[1], paid], store:)
      end

      it "reads a rewind and a new prompt on the same anchor as rewound, not a changed render" do
        waste = waste_around_rewind([[[0, "blake3:a"], [7, "blake3:b"]], [[0, "blake3:a"], [7, "blake3:c"]]])

        expect(waste.map(&:cause)).to eq(%i[rewound])
      end

      it "finds a rewind that left no shared position differing" do
        waste = waste_around_rewind([[[0, "blake3:a"], [7, "blake3:b"], [14, "blake3:c"]],
                                     [[0, "blake3:a"], [7, "blake3:b"], [12, "blake3:d"]]])

        expect(waste.map(&:cause)).to eq(%i[rewound])
        expect(waste.rebilled_tokens).to eq(100)
      end

      it "does not invent a break from a rewind when the final marker only moved along" do
        waste = waste_around_rewind([[[0, "blake3:a"], [7, "blake3:b"]], [[0, "blake3:a"], [9, "blake3:c"]]])

        expect(waste.count).to eq(0)
      end

      it "makes no break when the later chain is empty, having no digest to pair" do
        expect(waste_around_rewind([[[0, "blake3:a"]], []]).count).to eq(0)
      end

      it "dates the break at the smallest of several lost markers" do
        waste = waste_around_rewind([[[0, "blake3:a"], [7, "blake3:b"], [14, "blake3:c"], [20, "blake3:e"]],
                                     [[0, "blake3:a"], [7, "blake3:b"], [12, "blake3:d"]]])

        expect(waste.first).to have_attributes(depth: 14, digests: %w[blake3:c blake3:d], rewritten: false)
      end

      def anchored(*chains) = chains.map { |chain| sent(chain).merge("stands_on" => first.head_digest) }

      def fold_record = rewound_record.merge("then" => "blake3:#{"f" * 64}")

      it "stops reading a rewind once a call has followed it" do
        requests = anchored([[0, "blake3:a"], [7, "blake3:b"], [14, "blake3:c"]],
                            [[0, "blake3:a"], [7, "blake3:b"], [12, "blake3:d"]],
                            [[0, "blake3:a"], [7, "blake3:b"], [10, "blake3:e"]])
        entries = [requests[0], paid, rewound_record, requests[1], paid, requests[2], paid]

        expect(described_class.from_journal(entries, store:).count).to eq(1)
      end

      it "does not read a folded resend as a rewind, whose record names the turn that replaces it" do
        requests = anchored([[0, "blake3:a"], [7, "blake3:b"], [14, "blake3:c"]],
                            [[0, "blake3:a"], [7, "blake3:b"], [12, "blake3:d"]])

        expect(described_class.from_journal([requests[0], paid, fold_record, requests[1], paid], store:).count).to eq(0)
      end

      it "does not read a failed request then a new question as a break when the markers only moved along" do
        requests = anchored([[-1, "blake3:s"], [0, "blake3:a"]], [[-1, "blake3:s"], [2, "blake3:c"]],
                            [[-1, "blake3:s"], [2, "blake3:d"]])
        entries = [requests[0], paid, fold_record, requests[1], requests[2], paid]

        expect(described_class.from_journal(entries, store:).count).to eq(0)
      end

      it "keeps a rewind across a failed request and the fold that resends it" do
        requests = anchored([[0, "blake3:a"], [7, "blake3:b"], [14, "blake3:c"]],
                            [[0, "blake3:a"], [7, "blake3:b"], [12, "blake3:d"]],
                            [[0, "blake3:a"], [7, "blake3:b"], [12, "blake3:d"]])
        entries = [requests[0], paid, rewound_record, requests[1], fold_record, requests[2], paid]

        expect(described_class.from_journal(entries, store:).map(&:cause)).to eq(%i[rewound])
      end

      it "finds no break when a rewind is followed by the same final marker and digest" do
        same = [[0, "blake3:a"], [7, "blake3:b"], [14, "blake3:c"]]

        expect(waste_around_rewind([same, same]).count).to eq(0)
      end

      it "names an expired cache over a rewind" do
        early = sent([[0, "blake3:a"], [7, "blake3:b"], [14, "blake3:c"]]).merge("stands_on" => first.head_digest)
        late = sent([[0, "blake3:a"], [7, "blake3:b"], [12, "blake3:d"]], stamp: "2026-10-23T10:06:00Z")
               .merge("stands_on" => first.head_digest)

        expect(described_class.from_journal([early, paid, rewound_record, late, paid], store:).map(&:cause))
          .to eq(%i[ttl_expired])
      end

      it "reads a branch as a rewind and names where to" do
        grown
        rebill = waste_between(grown, other).first

        expect(rebill).to have_attributes(cause: :rewound,
                                          detail: "rewound to #{Lain::Canonical.abbreviate(first.head_digest)}, turn 1")
      end
    end

    it "reads a six minute gap with a cold cache as expiry" do
      requests = [sent([[0, "blake3:a"]]), sent([[0, "blake3:b"]], stamp: "2026-10-23T10:06:00Z")]

      expect(causes_of(requests)).to eq(%i[ttl_expired])
    end

    it "does not read the gap as expiry when the second call read cache" do
      requests = [sent([[0, "blake3:a"]]), sent([[0, "blake3:b"]], stamp: "2026-10-23T10:06:00Z")]
      waste = described_class.from_journal([requests[0], paid, requests[1], paid(read: 50)])

      expect(waste.map(&:cause)).to eq(%i[history_edited])
    end

    it "says unknown when the payloads were not recorded" do
      bare = [request_sent([[0, "blake3:a"]]).except("payload"), request_sent([[0, "blake3:b"]]).except("payload")]

      expect(causes_of(bare)).to eq(%i[unknown])
    end

    it "carries the digests each break moved between" do
      waste = described_class.from_journal(
        [request_sent([[0, "blake3:a"]]), paid, request_sent([[0, "blake3:b"]]), paid]
      )

      expect(waste.map(&:digests)).to eq([%w[blake3:a blake3:b]])
      expect(waste.rebill_digests).to eq(%w[blake3:a blake3:b])
    end

    it "refuses a rebill whose cause is not a named one" do
      expect do
        described_class::Rebill.new(model: "m", depth: 0, rebilled_tokens: 1, cost: nil, cause: :bogus, rewritten: true)
      end
        .to raise_error(ArgumentError, /bogus/)
    end

    it "builds a Call without a shape, as the cache sensor does" do
      expect(described_class.cache_fact(turn_usage(creation: 5)).shape).to be_nil
    end
  end

  describe "cache writes no later call reads" do
    def chain(*digests) = digests.each_with_index.map { |digest, index| [index, "blake3:#{digest}"] }

    def journal(*calls)
      calls.flat_map { |(digests, usage)| [request_sent(chain(*digests)), turn_usage(**usage)] }
    end

    it "counts a write whose prefix no later call carried" do
      waste = described_class.from_journal(journal([%w[d1], { creation: 4_000 }], [%w[x], {}], [%w[y], {}]))

      expect(waste.never_read_tokens).to eq(4_000)
    end

    it "prices the unread write at cache-creation rates" do
      waste = described_class.from_journal(journal([%w[d1], { creation: 4_000 }], [%w[x], {}], [%w[y], {}]))

      expect(waste.never_read_cost.amount).to eq(BigDecimal("0.025"))
    end

    it "does not count a write a later call carried and read" do
      waste = described_class.from_journal(journal([%w[d1], { creation: 4_000 }], [%w[d1 d2], { read: 4_000 }],
                                                   [%w[d1 d2 d3], { read: 4_000 }]))

      expect(waste.never_read_tokens).to eq(0)
    end

    it "counts a write a later call carried but did not read" do
      waste = described_class.from_journal(journal([%w[d1], { creation: 4_000 }], [%w[d1 d2], {}], [%w[d1 d2], {}]))

      expect(waste.never_read_tokens).to eq(4_000)
    end

    it "judges a write against its own model's later calls only" do
      other = request_sent(chain("d1", "d2"), model: "claude-haiku-4-5")
      entries = journal([%w[d1], { creation: 4_000 }]) + [other, turn_usage(model: "claude-haiku-4-5", read: 4_000)] +
                journal([%w[z], {}])

      expect(described_class.from_journal(entries).never_read_tokens).to eq(4_000)
    end

    it "reports the final call's write separately, not as waste" do
      waste = described_class.from_journal(journal([%w[d1], { creation: 100 }],
                                                   [%w[d1 d2], { read: 100, creation: 900 }]))

      expect([waste.never_read_tokens, waste.final_write_tokens]).to eq([0, 900])
    end

    it "exempts each model's last call, not only the journal's" do
      haiku = "claude-haiku-4-5"
      entries = [request_sent(chain("x")), turn_usage, request_sent(chain("y"), model: haiku), turn_usage(model: haiku),
                 request_sent(chain("z")), turn_usage(creation: 500), request_sent(chain("w"), model: haiku),
                 turn_usage(model: haiku)]
      waste = described_class.from_journal(entries)

      expect([waste.never_read_tokens, waste.final_write_tokens]).to eq([0, 500])
    end

    it "clears a write whose deepest real marker digest a later real request carries" do
      message = ->(text) { { "role" => "user", "content" => [{ "type" => "text", "text" => text, "cache" => true }] } }
      build = lambda do |*texts|
        Lain::Request.new(model: "claude-opus-4-8", max_tokens: 64, messages: texts.map(&message),
                          system: [{ "type" => "text", "text" => "be terse", "cache" => true }]).prefix_digests
      end
      entries = [request_sent(build.call("hi")), turn_usage(creation: 4_000),
                 request_sent(build.call("hi", "more")), turn_usage(read: 4_000, creation: 10),
                 request_sent(build.call("hi", "more", "again")), turn_usage(read: 4_010)]

      expect(described_class.from_journal(entries).never_read_tokens).to eq(0)
    end

    it "does not clear a write when a later real request shares only the shallower system digest" do
      build = lambda do |text|
        block = { "type" => "text", "text" => text, "cache" => true }
        Lain::Request.new(model: "claude-opus-4-8", max_tokens: 64,
                          messages: [{ "role" => "user", "content" => [block] }],
                          system: [{ "type" => "text", "text" => "be terse", "cache" => true }]).prefix_digests
      end
      entries = [request_sent(build.call("hi")), turn_usage(creation: 4_000),
                 request_sent(build.call("different")), turn_usage(read: 500)]

      expect(described_class.from_journal(entries).never_read_tokens).to eq(4_000)
    end

    it "skips calls with no recorded chain" do
      entries = [request_sent(nil), turn_usage(creation: 500), request_sent(nil), turn_usage]

      expect(described_class.from_journal(entries).never_read_tokens).to eq(0)
    end

    it "withholds the figure when the journal records prompt caching degraded" do
      entries = [capability_degraded] + journal([%w[d1], { creation: 4_000 }], [%w[x], {}])

      expect(described_class.from_journal(entries).never_read_tokens).to eq(0)
    end
  end
end
