# frozen_string_literal: true

require "bigdecimal"

module Lain
  module Friction
    # Joins the two halves of a cache-waste meter that shipped separately:
    # {Bench::Rewrites} knows WHERE a prompt prefix broke, the Journal's
    # `turn_usage` records know what the next call was BILLED for, and
    # {PriceBook} turns the difference into dollars. Journal bytes only -- no
    # Timeline, no provider, so two folds over the same entries agree.
    #
    # == Waste is a cache write that a BREAK preceded
    #
    # Not every `cache_creation_input_tokens` is waste: the first call of a
    # session buys a cache nobody had, and a growing conversation buys the new
    # tail. What this counts is the cache creation billed on the call whose
    # prefix chain diverged from the previous call's ON THE SAME MODEL. Summing
    # every cache write instead would report a healthy session as a wasteful one.
    #
    # == Segmentation is per MODEL, not per consecutive run
    #
    # `Request#prefix_digests` folds `model` into every chain entry, so a
    # `/model` switch disagrees at every shared position and {Bench::Rewrites}
    # reads it as one rewrite at the earliest (`rewrites.rb:34-42`, which tells
    # callers to segment per arm).
    #
    # Per ARM, and deliberately not per consecutive RUN. The prompt cache is
    # keyed `(model, prefix)`, so an intervening haiku call does not touch the
    # opus cache. Chunking into maximal consecutive runs would put every call of
    # an alternating session in a run of length 1 and make this meter
    # structurally incapable of ever reporting anything -- silently, and on the
    # sessions where `/model` is used most. So calls are grouped by model, while
    # `model_switches` is counted from consecutive boundaries because that is
    # what a switch IS. The model is read from the request's `payload["model"]`,
    # which IS the byte the chain folds in.
    #
    # == Pairing, and the usage that belongs to somebody else
    #
    # {Telemetry::TurnUsage} carries no `request_digest`, so positional pairing
    # is the only join the Journal offers -- and it is not safe on its own.
    # `Tools::Subagent` hands a child the SESSION's journal and its long-lived
    # actor outlives the parent's asks, so a child's `turn_usage` can land
    # between the parent's request and the parent's own.
    #
    # A pair whose two models disagree OUTRIGHT is REFUSED, the request stays
    # pending for the record that is really its own, and the refusal is counted
    # ({#refused_usages}). Containment rather than equality, because the fields
    # legitimately differ in specificity -- a request may name an alias where the
    # usage reports the resolved snapshot. The residual is therefore wider than
    # "the same model": measured, a `qwen3:8b` parent and a `qwen3:8b-instruct`
    # child attribute 777,777 tokens against a truth of 2,000. Equality would
    # refuse the ordinary alias/snapshot pair and make a normal session noisy, so
    # this is a real residual limit of a journal with no request/usage join key,
    # not a fixable one.
    #
    # == Three stated limits, so none is later mistaken for a defect
    #
    # 1. The re-billed figure is an UPPER BOUND, which is why the report says "at
    #    most". A break's depth is a message POSITION while the billed
    #    `cache_creation_input_tokens` covers the whole write, so a call that both
    #    broke its prefix AND appended new messages has its entire cache write
    #    attributed here. Splitting them needs per-message token accounting the
    #    Journal does not record.
    # 2. TTL EXPIRY over-attributes the same way. Comparison groups are per MODEL
    #    over the whole session, so two calls of one model are compared however
    #    many turns apart they sit, and a prefix that broke only because the cache
    #    had already EXPIRED counts as waste. It is still counted, but a gap over
    #    the assumed TTL on a cold cache is labelled `ttl_expired` by
    #    {BreakCause}, so the report separates it from an edit.
    # 3. Only the MAIN agent's calls are covered. {Middleware::JournalRequests} is
    #    wired into the main Agent's `model_middleware` alone, so a subagent's
    #    `turn_usage` has no `request_sent` to pair with. Every figure is scoped
    #    to "main-agent calls", and the render says so.
    #
    # == Two things the figures do not say for themselves
    #
    # Every figure assumed a prompt cache existed and asked only how well it was
    # used; a provider without one reports three true numbers that read as a
    # healthy cache. That missing fact is a CAPABILITY -- see
    # {#prompt_cache_degraded?}. And a model name is echoed into a report, so it
    # is reduced to a safe token first -- see {SAFE_MODEL}.
    class CacheWaste
      include Enumerable

      # The segment key for a call whose journal recorded no usable model --
      # an old journal, a provider that reports none, or a name this class
      # declines to echo. A Null Object rather than nil so segmentation,
      # `uniq` and the render never guard: it groups with its own kind, and it
      # matches no family token in {PriceBook}, so it declines to be priced
      # instead of being priced free.
      UNRECORDED_MODEL = "(no model recorded)"

      # A model NAME is a token: letters, digits and the separators vendors
      # actually use (`claude-opus-4-8`, `qwen3:8b`, `llama3.1-70b`). This
      # string is echoed into a report whose stated constraint is digests,
      # token counts and dollars, so anything else is not printed: a
      # path-shaped name keeps only its basename (the directories are where a
      # username lives), and whatever still fails becomes {UNRECORDED_MODEL}.
      #
      # The cost is that two local models whose paths differ but whose
      # basenames match would segment as one. That is a far better trade than
      # rendering `/home/<user>/models/...` into a file a user pastes into an
      # issue.
      SAFE_MODEL = /\A[A-Za-z0-9._:-]+\z/

      # A dollar figure that knows whether every token behind it could be
      # priced. {PriceBook} raises on an unknown model rather than guessing,
      # and a bare `BigDecimal` sum has nowhere to record that a rebill was
      # dropped -- so a partly-priceable journal rendered as a confident
      # `$0.000000`, which is the exact lie the raise exists to prevent. The
      # completeness travels WITH the number instead.
      Dollars = Data.define(:amount, :complete) do
        # Nothing was owed, and that is known exactly.
        def self.zero = new(amount: BigDecimal(0), complete: true)

        # Something was owed and could not be priced.
        def self.unknown = new(amount: BigDecimal(0), complete: false)

        def self.of(amount) = new(amount:, complete: true)

        def +(other)
          self.class.new(amount: amount + other.amount, complete: complete && other.complete)
        end

        def complete? = complete
      end

      # One model round trip the Journal actually BILLED: the request that went
      # out, paired with the usage that came back.
      Call = Data.define(:model, :chain, :chain_version, :usage, :at, :shape, :stands_on, :rewound) do
        # ROADMAP.md:221-225's cache-aware compaction scheduler sensor,
        # verbatim: "run only when the cache is already cold ... confirmed by
        # `cache_read_input_tokens == 0`". Reachable from a single record
        # through {CacheWaste.cache_fact}, so that scheduler never has to fold
        # a journal to ask it.
        def cold? = usage.cache_read_input_tokens.zero?

        def initialize(model:, chain:, chain_version:, usage:, at: nil, shape: nil, stands_on: nil, rewound: false)
          super(model: -model.to_s, chain: Canonical.normalize(chain), chain_version:, usage:, at:, shape:,
                stands_on: stands_on && -stands_on.to_s, rewound:)
        end
      end

      # One attributed re-billing: the prefix broke at `depth`, and the call
      # after the break re-bought `rebilled_tokens` at cache-creation rates.
      # `digests` are the prefix-chain digests the break moved from and to.
      Rebill = Data.define(:model, :depth, :rebilled_tokens, :cost, :cause, :digests, :detail, :rewritten) do
        def initialize(model:, depth:, rebilled_tokens:, cost:, rewritten:, cause: :unknown, digests: [], detail: nil)
          raise ArgumentError, "unknown break cause #{cause.inspect}" unless BreakCause::CAUSES.include?(cause)

          super(model: -model.to_s, depth: Integer(depth), rebilled_tokens: Integer(rebilled_tokens), cost:, cause:,
                digests: digests.map { -_1.to_s }.freeze, detail: detail && -detail.to_s, rewritten:)
        end
      end

      # Fold journal entries -- the {Journal.records} duck: parsed Hashes or
      # raw NDJSON lines -- into a priced waste attribution.
      #
      # @param entries [Enumerable<Hash, String>]
      # @param price_book [Lain::PriceBook]
      # @param store [Ext::Store] the turns the journal's `stands_on` anchors name
      # @return [CacheWaste]
      def self.from_journal(entries, price_book: PriceBook.default, store: Dag::Factory.store)
        walk = Pairing.new
        Journal.records(entries).each { |record| walk.observe(record) }
        new(calls: walk.calls, refused_usages: walk.refused, degraded: walk.degraded, price_book:, store:)
      end

      # The cache sensor's own door: one `turn_usage` record in, one cache fact
      # out, with no request, no chain and no journal fold. Reaching {Call}
      # through {.from_journal} instead would re-parse every `request_sent`
      # payload every turn, which {Telemetry::RequestSent} notes is O(n^2) in
      # bytes across a session -- so the cheap question gets a cheap answer.
      #
      # It RAISES on a usage-less record where {Pairing} declines, and the two
      # are not in tension: `Pairing` walks a whole journal a user handed to
      # `qa-lain friction`, where one torn record must not destroy the report; this
      # answers about a single record the caller has just observed, where a
      # malformed one is a bug in the writer.
      #
      # @param record [Hash] one `turn_usage` journal record
      # @return [Call] whose `chain` is nil: no request was consulted
      # @raise [ArgumentError] if the record carries no usage
      def self.cache_fact(record)
        entry = Ledger::Index::Entry.from_record(record)
        Call.new(model: safe_name(entry.model), chain: nil, chain_version: nil, usage: entry.usage, at: entry.at)
      end

      # Reduce a recorded model to a name safe to print, or {UNRECORDED_MODEL}.
      # See {SAFE_MODEL}.
      #
      # @param named [Object] whatever the journal recorded
      # @return [String]
      def self.safe_name(named)
        return UNRECORDED_MODEL unless named.is_a?(String)

        candidate = named.split(%r{[/\\]}).last.to_s
        SAFE_MODEL.match?(candidate) ? candidate : UNRECORDED_MODEL
      end

      # The journal walk's state, which is genuinely a small state machine: a
      # request waiting for its usage, the calls completed so far, the usages
      # refused because they belonged to somebody else, and what the provider
      # was recorded as unable to do.
      class Pairing
        attr_reader :calls, :refused

        def initialize
          @calls = []
          @refused = 0
          @capabilities = []
          @pending = nil
          @rewound = false
        end

        def observe(record)
          case record["type"]
          when SessionRecord::REWOUND_TYPE then @rewound = true unless record.key?("then")
          when "request_sent" then @pending = record if Telemetry::RequestSent.agent?(record)
          when "turn_usage" then pair(record) if record["spawn"].nil? && Telemetry::TurnUsage.agent?(record)
          when "capability_degraded" then @capabilities << record["capability"]
          end
        end

        # Collected on THIS walk: the state machine already visits every
        # record, so a second scan would be a second O(n) pass and a second
        # place that knows the record type's name -- and {CacheWaste.from_journal}'s
        # duck admits a one-shot enumerator, which no second scan could walk.
        #
        # Anything that cannot BE a capability name is dropped, which is wider
        # than nil: {Capability::DegradedSet} maps `to_sym` over its members, and
        # `qa-lain friction` reads whatever journal a user points it at, so a number
        # or an object there raised straight out of the report. That is the
        # decline-never-crash doctrine {#call_for} applies to a usage-less record
        # -- where {Bench::Session::Loader} `fetch`es instead, because a bench
        # must not replay a half-read degradation.
        #
        # @return [Capability::DegradedSet]
        def degraded
          Capability::DegradedSet.new(@capabilities.select { |name| name.respond_to?(:to_sym) })
        end

        private

        # A refusal deliberately does NOT clear `@pending`: the usage belonged
        # to somebody else, so the request is still waiting for its own.
        def pair(record)
          return if @pending.nil?

          call = call_for(@pending, record)
          return @refused += 1 if call.nil?

          @calls << call
          @pending = nil
          @rewound = false
        end

        # nil means REFUSE: either the models disagree outright (a
        # concurrently-journaled subagent turn) or the record carries no usage.
        #
        # A usage-less record declines rather than raising. {Ledger::Index}
        # raises there because a bench whose headline metric is cost must not
        # price a corrupt payment as free -- but this is a report a user ran
        # over whatever journal they had, and the same doctrine {#price_for}
        # already applies to an unknown model says DECLINE, never fabricate and
        # never crash. The refusal is counted, so it is not silent either.
        def call_for(request, usage_record)
          entry = Ledger::Index::Entry.from_record(usage_record)
          requested = requested_model(request)
          return nil unless agrees?(requested, entry.model)

          Call.new(model: CacheWaste.safe_name(requested || entry.model), chain: request["prefix_digests"],
                   chain_version: request["prefix_chain_version"], usage: entry.usage, at: entry.at,
                   shape: BreakCause.shape_of(request), stands_on: request["stands_on"], rewound: @rewound)
        rescue ArgumentError
          nil
        end

        # Containment, not equality: a request may name an alias where the
        # usage reports the resolved snapshot, or vice versa. Only an outright
        # disagreement means the record is somebody else's.
        def agrees?(requested, reported)
          return true if requested.nil? || reported.nil?

          requested.include?(reported) || reported.include?(requested)
        end

        # The raw recorded name, un-sanitized, because it is compared against
        # the usage's before either is reduced for printing.
        def requested_model(request)
          payload = request["payload"]
          named = payload.is_a?(Hash) ? payload["model"] : nil
          named.is_a?(String) ? named : nil
        end
      end

      # @param calls [Enumerable<Call>] every billed call, in journal order
      # @param refused_usages [Integer] usages that belonged to somebody else
      # @param degraded [Capability::DegradedSet] what the journal recorded the
      #   provider could not do -- the VALUE, not a list of names, so this class
      #   never has to decide what a capability name is and the object stays
      #   Ractor-shareable by construction
      # @param price_book [Lain::PriceBook]
      # @param store [Ext::Store] where the calls' `stands_on` anchors live
      def initialize(calls:, refused_usages: 0, degraded: Capability::DegradedSet.new([]),
                     price_book: PriceBook.default, store: Dag::Factory.store)
        @price_book = price_book
        @calls = calls.to_a.freeze
        @refused_usages = refused_usages
        @degraded = degraded
        @model_switches = [consecutive_runs.size - 1, 0].max
        @rebills = @calls.group_by(&:model).values.flat_map { |arm| rebills_in(arm, store) }.freeze
        @unpriced_models = unpriceable_models.freeze
        @unread_writes = unread_writes.freeze
        freeze
      end

      # Every billed call, in journal order -- the per-call cache facts.
      # @return [Array<Call>]
      attr_reader :calls

      # Consecutive calls whose model changed. Reported rather than merely
      # skipped: an unexplained absence reads as a metric that missed something.
      # @return [Integer]
      attr_reader :model_switches

      # `turn_usage` records refused because they belonged to another agent, or
      # carried no usage at all.
      # @return [Integer]
      attr_reader :refused_usages

      # Models this journal used that {PriceBook} declines to price.
      # @return [Array<String>]
      attr_reader :unpriced_models

      # What this session's provider was recorded as unable to do.
      # @return [Capability::DegradedSet]
      attr_reader :degraded

      # Whether there was a prompt cache to waste, as against how much of one
      # was wasted -- the question every token figure here silently assumed had
      # the answer "yes".
      #
      # ABSENCE IS NOT THE COMPLEMENT, so this is deliberately not spelled as a
      # positive `caches?`. {Telemetry::CapabilityDegraded} is written only
      # where a `:degrade` policy resolved a capability the provider lacks
      # (`capability/policy.rb`), and only on the live chat path -- a
      # strict-policy run, a recorded bench journal and a hand-assembled fixture
      # all carry none. False therefore means "the journal did not say", which
      # no caller may render as "it caches"; and it cannot be inferred from the
      # cache fields either, since an all-zero session is equally a cacheless
      # provider and a session too short to have cached anything.
      def prompt_cache_degraded? = @degraded.include?(:prompt_caching)

      # Whether a REPORT may say this session had no prompt cache -- narrower
      # than {#prompt_cache_degraded?}, and it must stay narrower.
      #
      # {Telemetry::CapabilityDegraded} is written once per session and names a
      # PROVIDER; every figure here is keyed by MODEL, because a model is all
      # {Telemetry::RequestSent} and {Telemetry::TurnUsage} record. There is no
      # provider field on either, so the two cannot be joined and the flag is
      # unavoidably session-wide in a class whose whole doctrine is per-model
      # segmentation. A session that degraded `prompt_caching` on a local
      # provider and then `/model`-switched to one that really caches carries
      # that flag over calls which genuinely read and re-bought a cache.
      #
      # So the claim is made only when NOTHING measured contradicts it: the
      # record said there was no cache, no cache read was served, and no cache
      # write was re-billed. Otherwise the tokens are reported as measured --
      # announcing cachelessness over them would bury real tokens and real
      # dollars under a sentence denying them, which is the same "two true
      # numbers that read as a lie" this class exists to remove, arrived at from
      # the other side.
      def no_prompt_cache? = prompt_cache_degraded? && cached_tokens.zero? && rebilled_tokens.zero?

      # @yieldparam rebill [Rebill]
      # @return [Enumerator<Rebill>, self]
      def each(&block)
        return @rebills.each unless block

        @rebills.each(&block)
        self
      end

      # @return [Array<String>] every model this journal called, in first-use order
      def models = @calls.map(&:model).uniq

      # @return [Integer] calls whose model has a price on record
      def priced_calls = @calls.count { |call| @unpriced_models.exclude?(call.model) }

      # @return [Hash{Symbol => Integer}] rebills per cause, in {BreakCause::CAUSES} order, zeros left out
      def causes
        tally = @rebills.map(&:cause).tally
        BreakCause::CAUSES.filter_map { |cause| [cause, tally[cause]] if tally.key?(cause) }.to_h
      end

      # @return [Integer] breaks found only through a journaled rewind, which {Bench::Rewrites} does not count
      def unrewritten_breaks = unrewritten.size

      # @return [Integer] tokens those breaks re-bought
      def unrewritten_tokens = unrewritten.sum(&:rebilled_tokens)

      # @return [Array<String>] where each rewound break went back to, in journal order
      def rewinds = @rebills.filter_map(&:detail)

      # @return [Array<String>] the prefix-chain digests every re-billed break moved between
      def rebill_digests = @rebills.flat_map(&:digests).uniq

      # @return [Integer] tokens re-bought because a prefix broke
      def rebilled_tokens = @rebills.sum(&:rebilled_tokens)

      # @return [Dollars] what those tokens cost, and whether all of them could be priced
      def rebilled_cost = @rebills.sum(Dollars.zero) { |rebill| rebill.cost || Dollars.unknown }

      # Cache creation no later call on the same model carried and read. Each
      # model's last call is left out because the cache is keyed per model and
      # nothing of its own could have read it yet; see {#final_write_tokens}.
      # Withheld when the provider has no prompt cache.
      #
      # @return [Integer]
      def never_read_tokens = @unread_writes.sum { |call| call.usage.cache_creation_input_tokens }

      # @return [Dollars]
      def never_read_cost = @unread_writes.sum(Dollars.zero) { |call| rebill_cost(call) || Dollars.unknown }

      # @return [Integer] cache tokens written by each model's last call, which no call had a chance to read
      def final_write_tokens
        return 0 if prompt_cache_degraded?

        @calls.group_by(&:model).values.sum { |arm| arm.last.usage.cache_creation_input_tokens }
      end

      # What the cache BOUGHT, reported beside what it wasted: a waste figure
      # alone is an anti-metric (ROADMAP.md:233), since an agent that reads
      # nothing wastes nothing.
      #
      # @return [Integer] tokens served from the prompt cache
      def cached_tokens = @calls.sum { |call| call.usage.cache_read_input_tokens }

      # @return [Dollars] the dollars those cached reads saved against full input rates
      def cached_savings = @calls.sum(Dollars.zero) { |call| saving_on(call) }

      private

      # Only for {#model_switches}: a switch is by definition a CONSECUTIVE
      # change. Comparison groups come from `group_by` instead -- see the class
      # comment on why per-arm and per-run are different questions.
      def unrewritten = @rebills.reject(&:rewritten)

      def consecutive_runs
        @calls.chunk_while { |before, after| before.model == after.model }.to_a
      end

      def unread_writes
        return [] if prompt_cache_degraded?

        @calls.group_by(&:model).values.flat_map { |arm| unread_in(arm) }
      end

      def unread_in(arm)
        arm[0...-1].each_with_index.filter_map do |call, index|
          call if wrote?(call) && arm[(index + 1)..].none? { |later| reads?(later, call) }
        end
      end

      def wrote?(call) = !call.chain.nil? && !call.chain.empty? && call.usage.cache_creation_input_tokens.positive?

      # An approximation: any cache read on a later call that carries the
      # digest counts, though the read may have served an earlier marker.
      # @return [Boolean]
      def reads?(later, written)
        later.model == written.model && later.chain_version == written.chain_version &&
          later.usage.cache_read_input_tokens.positive? && Array(later.chain).include?(written.chain.last)
      end

      def unpriceable_models
        @calls.map(&:model).uniq.reject { |model| price_for(model) }
      end

      # A call whose chain was never computed is skipped exactly as
      # {Bench::Rewrites} skips it, so its neighbours compare directly and the
      # break localizes on the later one that has a chain.
      def rebills_in(arm, store)
        arm.reject { |call| call.chain.nil? }
           .each_cons(2)
           .filter_map { |before, after| rebill_between(before, after, store) }
      end

      # The rewrite semantics -- shared-position rule, depth, and the
      # format refusal -- stay entirely inside {Bench::Rewrites}: this
      # asks it about one consecutive pair rather than re-deriving any of it.
      def rebill_between(before, after, store)
        rewrite = Bench::Rewrites.new(chains: [[before.chain_version, before.chain],
                                               [after.chain_version, after.chain]]).first
        return rebill_for(rewrite, before, after, store, rewritten: true) if rewrite

        lost = after.rewound && rewind_rewrite(before, after)
        lost && rebill_for(lost, before, after, store, rewritten: false)
      end

      # A rewind can leave every shared position identical while the cache entry at the
      # earlier call's last markers is gone, so {Bench::Rewrites} sees no break there. Only a marker
      # past the later chain's end is gone: a shorter earlier chain inside it is plain growth.
      #
      # @return [Bench::Rewrites::Rewrite, nil] nil when no marker was lost or the later chain has no digest to pair
      def rewind_rewrite(before, after)
        landing = after.chain.max_by(&:first)
        lost = before.chain.select { |position, _| landing && position > landing.first }.min_by(&:first)
        lost && Bench::Rewrites::Rewrite.new(depth: lost.first, from_digest: lost.last, to_digest: landing.last)
      end

      def rebill_for(rewrite, before, after, store, rewritten:)
        cause = cause_between(before, after, store)
        Rebill.new(model: after.model, depth: rewrite.depth, rebilled_tokens: after.usage.cache_creation_input_tokens,
                   cost: rebill_cost(after), digests: [rewrite.from_digest, rewrite.to_digest], cause:,
                   detail: rewind_detail(cause, before, after, store), rewritten:)
      end

      def cause_between(before, after, store)
        BreakCause.between(before.shape, after.shape, from: before.stands_on, to: after.stands_on,
                                                      store:, cold: after.cold?, rewound: after.rewound)
      end

      def rewind_detail(cause, before, after, store)
        BreakCause.rewind_point(before.stands_on, after.stands_on, store) if cause == :rewound
      end

      # nil is the REFUSAL, distinct from `Dollars.zero`: the caller turns it
      # into {Dollars.unknown} so the incompleteness survives the sum.
      def rebill_cost(call)
        rate = rate_for(call)
        rate && Dollars.of(rate.cache_creation * call.usage.cache_creation_input_tokens)
      end

      # Zero tokens at an unknown rate is exactly zero, so an unpriced model
      # only taints a figure that had tokens behind it. That argument is about
      # PRICING and it still stands; what it does not settle is which of two
      # facts a zero here reports -- "the cache served nothing on this call" or
      # "there was never a cache". Both sum to a `Dollars.zero`, which renders
      # as a confident `saving $0.000000`: the very shape {PriceBook}'s raise
      # exists to refuse, reached from the other side. The premise the argument
      # is missing was never a rate, and no token count can supply it: it is the
      # provider's CAPABILITY. So it is answered by {#prompt_cache_degraded?}
      # and the report WITHHOLDS the figure, rather than this method inventing a
      # third kind of zero and making every caller's arithmetic tri-valued.
      def saving_on(call)
        tokens = call.usage.cache_read_input_tokens
        return Dollars.zero if tokens.zero?

        rate = rate_for(call)
        rate ? Dollars.of((rate.input - rate.cache_read) * tokens) : Dollars.unknown
      end

      def rate_for(call)
        @price_book.rate(call.model, call.usage, at: call.at)
      rescue PriceBook::UnknownModel
        nil
      end

      # {PriceBook} raises rather than guessing, which is right for a bench
      # whose headline metric is cost and wrong for a report a user ran over
      # whatever journal they had. The refusal is caught here and surfaces as
      # {#unpriced_models}: tokens still counted, dollars withheld. A PriceBook
      # carrying an explicit fallback still prices everything.
      def price_for(model)
        @price_book.price(model)
      rescue PriceBook::UnknownModel
        nil
      end
    end
  end
end
