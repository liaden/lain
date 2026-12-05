# frozen_string_literal: true

module Lain
  module CLI
    # Turns the CLI flags into the two collaborators a run needs a CHOICE about --
    # which Provider backend, and the Context carrying the model and the sampler
    # params (temperature/seed) that ride Request#extra. A plain object, not a bag
    # of methods on the Thor executable: BOTH the chat and bench-record paths
    # resolve `--provider` through this one seam, so they agree on what a
    # provider name means.
    #
    # Errors here are Lain's, not Thor's: an unknown provider raises
    # {UnknownProvider} (a {Lain::Error}), which the exe layer maps to a
    # Thor::Error. Thor never crosses into lib/ (output/error discipline).
    class Backend
      # A missing key used to backtrace as {Provider::HTTP::ConfigurationError}
      # -- a plain StandardError, so it skipped the exe's `rescue Lain::Error`
      # and dumped a raw trace naming "Transport", an internal collaborator.
      # Named refusal, checked BEFORE construction.
      class MissingAPIKey < Error; end

      # A memoized factory answers its FIRST caller's arguments forever. The run
      # has one wiring site, so that is a cache hit; a SECOND, differing call
      # would hand back a {Compaction::Source} still bound to the first journal,
      # and every per-turn decision would land in `Channel::Null` with nothing
      # raising and nothing missing from the record's shape.
      class Rebound < Error; end

      # A summarizer ceiling of zero or less. Loud, because every other layer is
      # deaf to it: `0` is TRUTHY, so {#knob}'s `||` does not fall back for it;
      # `Request#max_tokens` only does `Integer()`, with no range check; the
      # provider 400s; and {Oracle::Eager}'s task boundary swallows that BY
      # DESIGN, leaving "compaction quietly stopped summarizing" as the only
      # symptom. A {Lain::Error} for {MissingAPIKey}'s reason: a bad flag reaches
      # the operator cleanly only if the exe's `rescue Lain::Error` can see it.
      class InvalidCeiling < Error; end

      # Loud for {InvalidCeiling}'s reason plus one peculiar to this flag: Thor
      # fills a `type: :string` option whose value was forgotten with the
      # option's own NAME, so `--keep-alive --model x` would send the literal
      # `"keep_alive"`. Numeric siblings inherit a check from `type: :numeric`.
      class InvalidKeepAlive < Error; end

      # This class's fifth error, {InvalidEndpoint}, lives beside the
      # {Endpoint} that raises it.

      # Of those, the two that KEY a runner rather than shape an answer: a
      # request whose value differs from the loaded runner's reloads the model.
      # This set, and not the one above, is what a secondary tier may carry --
      # `seed` would move its answers.
      #
      # `keep_alive` is not here either: a request carrying none leaves an
      # existing pin alone (probed -- docs/users/providers/ollama.md), so a tier
      # repeating it could only CHANGE the residency, never preserve it.
      RUNNER_KEYS = %w[num_batch num_ctx].freeze

      # ollama's own server default (512) undercorrects llama.cpp's actual
      # default (2048); {Provider::Ollama::Encoding::SAMPLER_KEYS} carries the
      # measured cost of staying at 512. Every other sampler knob reaches the
      # wire only when a flag or the environment set it; this is the one
      # {#sampler_extra} sends on every ollama chat regardless, because unlike
      # temperature or seed it changes nothing about the answer, only how fast
      # it arrives.
      DEFAULT_NUM_BATCH = 2048

      # Go's duration grammar, which ollama parses a STRING `keep_alive` with.
      KEEP_ALIVE_DURATION = /\A[-+]?(0|((\d+(\.\d+)?|\.\d+)(ns|us|µs|μs|ms|s|m|h))+)\z/

      # The providers `--provider` selects between. The unknown-name guard names
      # this set, matching Capability::Policy.for's voice.
      PROVIDERS = ["anthropic", *OllamaTier::NAMES, LlamaServerTier::NAME].freeze

      # The SUMMARIZER tier for a run whose chat names no provider. Otherwise an
      # unflagged summarizer follows the chat's own provider; an eager summary
      # fires once per large tool result, so `--summarizer-provider ollama` is
      # the way to keep that traffic free and local beside a hosted chat.
      DEFAULT_SUMMARIZER_PROVIDER = "ollama"

      # Compaction's knobs, in {Compaction::Head}'s canonical-byte proxy. They
      # live HERE rather than as Thor defaults so there is one authority: an
      # unset flag arrives as nil and falls through to these.
      #
      # 256 KiB of droppable head is roughly 64k tokens -- big enough that a
      # working session is never rewritten for nothing, small enough that it is
      # the trigger that actually fires under Anthropic's 1M window (where
      # {Need::ApproachingWindow} would not fire until ~900k). The hard cap is
      # 4x that: below it a WARM cache defers, because a cache read costs ~0.1x
      # what the rewrite costs.
      DEFAULT_BYTE_THRESHOLD = 262_144
      DEFAULT_HARD_CAP = 1_048_576

      # Trailing messages a compaction never touches. Twenty is about the last
      # ten exchanges: enough that the model keeps the thread of what it is
      # doing, since everything ahead survives only as summary or attestation.
      DEFAULT_KEEP_LAST = 20

      # What `--compact-fallback` chooses between once no cut can make room:
      # replace the history before the current ask with one state document and
      # answer the ask, or let the refusal stand. ON by default, because the
      # alternative is a session that can no longer be spoken to.
      HANDOFF_FALLBACK = "handoff"
      EARLY_HANDOFF_FALLBACK = "early-handoff"
      COMPACT_FALLBACKS = [HANDOFF_FALLBACK, EARLY_HANDOFF_FALLBACK, "none"].freeze

      # The share of the window the last turn must reach before `early-handoff` writes its document
      # at a clean break. Half, so the summarizer still reads the whole history it replaces.
      EARLY_HANDOFF_RATIO = 0.5
      DEFAULT_COMPACT_FALLBACK = HANDOFF_FALLBACK

      # A `--compact-fallback` outside {COMPACT_FALLBACKS}. Refused at
      # construction, for {InvalidCeiling}'s reason: a fallback that silently
      # resolved to "none" would show up only as an ask that died where it
      # should have been kept.
      class UnknownFallback < Error; end

      # A `--compact-schedule` outside {CompactionProfile::SCHEDULES}, refused
      # before the journal opens.
      class UnknownSchedule < Error; end

      # A `--compact-keep` that `Compaction.validate_keep_last` refuses, said in
      # the flag's name: its own ArgumentError names no flag.
      class InvalidKeep < Error; end

      # {Compaction::Scheduler} prices EVERY compacting turn, and the bench's
      # shared {PriceBook} raises on a model it has no list price for -- right
      # for a cost bench, fatal here, where it would turn the first compaction
      # of an ollama chat into a crash mid-conversation. `--model` is free-form,
      # so this is not only the local-provider case.
      #
      # So compaction gets its own book: the same DEFAULTS, degrading to zero.
      # Nothing a bench reads is under-reported -- `cost_saved` and `cost_spent`
      # annotate a decision already made on BYTES -- and the degrading is not
      # SILENT, since {Telemetry::Compaction} carries a model beside the figures.
      #
      # Read that record's `model` through its `#priced?`, though, and not as
      # "the tier these dollars are quoted in": it means one of three things
      # (see {Telemetry::Compaction}'s header), and this fallback's own zero is
      # the case neither of the other two covers -- `priced?` true and the
      # figure never measured.
      #
      # No `.freeze`: PriceBook freezes itself and its map at construction.
      COMPACTION_PRICES =
        PriceBook.new(fallback: Price.per_mtok(input: 0, output: 0, cache_creation: 0, cache_read: 0))

      # Both summarizer flags are refused HERE, at construction, rather than
      # where the tier is built. `--provider` refuses on every run because
      # {#provider} always runs; the summarizer's would not, because under
      # `--no-compact` {#tool_observer} answers the Null and {#summary_oracle}
      # is never built -- so a typo was accepted in exactly one configuration.
      # Construction is the single path every command takes.
      #
      # The keys below are the whole surface this class reads out of Thor's flag
      # set; `exe/lain` remains the authority on each flag's spelling, default and
      # help text.
      #
      # @param options [Hash] Thor's parsed flag set for the invoked command
      # @param root [String] the PROJECT's root, which is what {#library} reads
      #   `.lain/skills` and `.lain/slots` from. REQUIRED, and that is the
      #   point: defaulted to the working directory it read whatever tree the
      #   shell was standing in, so `lain chat --root` resolved a Project every
      #   other collaborator honoured and the system prompt ignored. Required
      #   means every caller states one, which is what makes the next omission
      #   impossible rather than merely unlikely.
      # @param profile [RunProfile] the provider, model, endpoint and runner
      #   knobs, carrying which of them were typed. Every command hands in the
      #   one it resolved; left out, it is read off `options`, where every field
      #   holding a value counts as typed. A keyword, so a caller passing both
      #   writes the option hash in braces and neither can be taken for the other.
      # @param compaction [CompactionProfile] the compaction arm, each field nil
      #   until said. Left out, it is read off `options`; a resumed chat hands in
      #   what it typed laid over the recording, and {#compaction_header} then
      #   records what is set, plus the schedule that runs.
      # @param middleware [Config::Middleware] what the user's and the
      #   project's config.rb registered, read once by {ChatLaunch}; empty for
      #   every command without a chat, so a bench arm never changes with the
      #   home directory
      # @param paths [Paths] where the epic home resolves its state directory
      # @param environment [Prompt::Environment] rendered into the system prompt; none renders nothing
      # @param ceiling_default [Integer, nil] the `--max-tokens` default the
      #   command declares, so a header names it as that rather than as typed
      # @option options [String] :provider name of the chat tier's provider
      # @option options [String] :model model id for the chat tier
      # @option options [String] :api_base base URL override, for the ollama and llama-server arms
      # @option options [Integer] :max_tokens ceiling on a chat completion; unset takes the model's own
      # @option options [Float] :temperature sampler temperature, 0 for determinism
      # @option options [Integer] :seed sampler seed, paired with temperature 0
      # @option options [Integer] :num_batch prompt batch size, ollama only
      # @option options [Integer] :num_ctx context length for the request, ollama only
      # @option options [String] :keep_alive how long the runner stays loaded, ollama only
      # @option options [Boolean] :compact whether history compaction runs at all
      # @option options [String] :compact_strategy which strategy collapses a span
      # @option options [Integer] :compact_bytes head size that triggers a compaction
      # @option options [Integer] :compact_cap hard ceiling a compaction must reach
      # @option options [Integer] :compact_keep turns held back from collapsing
      # @option options [String] :compact_fallback what happens when no cut can make room
      # @option options [String] :compact_schedule when a compaction runs, idle or turn
      # @option options [String] :summarizer_provider provider for the summarizer tier
      # @option options [String] :summarizer_model model id for the summarizer tier
      # @option options [Integer] :summarizer_max_tokens ceiling on a summarizer answer
      # @option options [String] :confirm_price_tier ask, allow or refuse before a request crosses its price tier
      # @option options [String] :supervise_egress off, oracle or all: whose model requests wait for the human
      def initialize(options, root:, profile: RunProfile.from_options(options),
                     compaction: CompactionProfile.typed(options), middleware: Config::Middleware.empty,
                     paths: Paths.new, environment: Prompt::Environment.none, ceiling_default: nil)
        @options = options
        @ceiling_default = ceiling_default
        @environment = environment
        @paths = paths
        @root = root
        @middleware = middleware
        @run_profile = profile
        @compaction = compaction
        summarizer_name
        summarizer_max_tokens
        max_cost
        compact_fallback
        # BOTH arms, built for their refusals and dropped: `--summarizer-provider
        # ollama-cloud` is the same credential on the same wire as `--provider`,
        # and the summarizer flags refuse at construction whatever `--no-compact`
        # says, so `lain up` cannot open a pane that dies at the first
        # compaction. It also evaluates {#api_base} on the way in, so that flag
        # stays validated for EVERY provider.
        [profile.provider, summarizer_name].each { |name| tier_for(name) }
        # `--num-ctx`'s SHAPE only: the trained-maximum half needs a probe, and
        # a constructor that probes is one {ChatLaunch#preflight} cannot run.
        # Still AFTER {#api_base}, unchanged: a base URL the probe will talk to
        # has to be a usable one before a window is judged against it.
        num_ctx_request.requested
        keep_alive
      end

      # A backend for a command with no board, so its requests are checked against the environment's secrets only.
      # @param options [Hash] the options {#initialize} takes
      # @option options [String] :provider which provider answers, as {#initialize} reads it
      # @return [Backend]
      def self.headless(options, **) = new(options, **).tap { _1.egress_literals.bind_env }

      # `flag` names WHICH flag was wrong: `--provider` and
      # `--summarizer-provider` are two different mistakes to make, and a
      # refusal that named neither would send the operator to the wrong one.
      # A class method, so a caller that builds no Backend -- a dry run, which
      # must read no key -- still refuses a typo by name.
      #
      # @param name [String, nil]
      # @param flag [String]
      # @return [String] the name, known
      # @raise [UnknownProvider]
      def self.validated(name, flag = "provider")
        return name if PROVIDERS.include?(name)

        raise UnknownProvider, "unknown #{flag} #{name.inspect}, expected one of #{PROVIDERS.inspect}"
      end

      # Anthropic is env-configured and reads its own credentials, so no flag
      # threads through here; the two ollama arms are {OllamaTier}'s whole
      # subject, since "which server, whose key, which default model" differs
      # between them. An unknown name fails loudly as {UnknownProvider}, naming
      # the valid set.
      #
      # The hosted name means a RAW (vendored-transport) provider here, for
      # uniform retry telemetry over one Faraday stack. The official-SDK class
      # is the `#encode` differential ORACLE and lives in spec/support, so no
      # run constructs it and the `anthropic` gem is not a runtime dependency.
      #
      # @param name [String] WHICH provider to build, already validated against
      #   PROVIDERS -- the chat's by default. {#summarizer_provider} passes its
      #   own name here rather than carrying a second copy of this case, so the
      #   two flags cannot come to disagree about what a provider name means.
      #   The ollama arm keys off {OllamaTier::NAMES} rather than a literal for
      #   that same reason: `--provider ollama-cloud` is a name, not a boolean,
      #   which is what lets `bench arms` and `bench record` reach it through
      #   the `provider:` their closed flag maps already forward.
      # @param spool [#open_frame] the chronicle's response spool -- a real
      #   {Provider::ResponseWal} only when journaling is on
      #   ({CLI::Chronicle::Null} answers {Provider::Spool::Null}, never nil, so
      #   this is never an `if spool` guard).
      # @param channel [Lain::Channel] where a raw provider's retry and
      #   stream_started events land -- chat's live TTY Channel, so a stream
      #   start reaches the frontend and {Frontend::Decorators::ProviderRetry}
      #   paints a retry storm as it happens rather than leaving a blank screen.
      #   Defaults to the Null instance, so headless and bench events land
      #   nowhere.
      # @param queue [Boolean] the caller's willingness to WAIT for
      #   {Provider::Admission} to free a slot; not a property of the endpoint.
      #   Every arm takes it now, so it is forwarded unconditionally.
      # @param journal [#<<] where the provider's own records land -- a wait,
      #   a truncated stream. This run's {#journal} by default, resolved per
      #   event; a command that records each run into its own file hands in a
      #   destination that follows the run instead.
      # @param requester [Symbol] whom the egress hold asks for: the chat's
      #   `:agent` unless a tier names its own
      def provider(name: provider_name, spool: Provider::Spool::Null.new, channel: Channel::Null.instance, queue: true,
                   journal: run_journal, requester: :agent)
        egress = egress_entries(journal, requester)
        case name
        when *OllamaTier::NAMES
          ollama_tier(name).provider(channel:, queue:, journal:, spool:, http_middleware: egress)
        when LlamaServerTier::NAME
          llama_server_tier(name).provider(channel:, queue:, journal:, spool:, http_middleware: egress)
        else
          anthropic_provider(spool, channel, journal, egress, queue:, flag: OllamaTier.flag_for(chat: chat_name?(name)))
        end
      end

      # The summarizer tier's provider, resolved through {#provider}'s validated
      # set. Deliberately handed neither the chat's spool nor its channel: an
      # oracle round trip is not a turn, so it belongs in neither the response
      # WAL a replay reads back as turns nor the live stream the frontend paints.
      # `queue:` is passed THROUGH rather than decided here, because
      # {Backend::Summarizer} and {Backend::SpanSummarizer} need opposite
      # answers; each says why at its own `#tier`.
      def summarizer_provider(queue: true) = provider(name: summarizer_name, queue:, requester: :summarizer)

      # `--summarizer-model`, defaulting to the CHAT's model while the tiers share
      # a provider (the default, so a local chat still inherits its own model)
      # and to the summarizer provider's own default when they do not.
      #
      # What FORCED the rule is local: one GPU holds one resident model, so an
      # unpinned summarizer on the chat's own provider evicts the chat model at
      # every compaction and the next turn reloads it -- **84.0s against 7.5s**,
      # measured. The rule fires for anthropic-on-anthropic too, where nothing is
      # resident and the reason is plainer: one provider is one model namespace,
      # and inheriting is at worst neutral, since the hosted provider's own
      # default is already its top tier.
      #
      # Across providers neither argument survives -- no shared residency, no
      # shared namespace, and a model id that does not parse on the other side
      # -- so `--provider anthropic` must not name the local tier's model.
      def summarizer_model = summarizer_tier.model

      # The tier a summary, a span collapse or a handoff asks through. It follows
      # the chat's live model unless `--summarizer-model` pins one or the arm is
      # not the chat's.
      #
      # @param role [Symbol] who its requests are journaled as sent by
      # @param queue [Boolean] whether its provider waits for a slot rather than skipping
      # @return [Tier]
      def summarizer_tier(role: :summarizer, queue: true)
        Tier.new(role:, backend: self, queue:, arm: summarizer_name, model: summarizer_pin)
      end

      # The provider the summarizer tier resolves to: `--summarizer-provider`,
      # else the chat's own.
      #
      # @return [String]
      def summarizer_name = validated(knob(:summarizer_provider, followed_provider), "summarizer provider")

      # `--summarizer-max-tokens`. A summary that runs out of ceiling is a
      # truncated summary, and a truncated summary REPLACES the result it
      # compressed, so the knob is worth exposing rather than inheriting the
      # chat's, which is sized for a turn rather than for a paragraph.
      #
      # Non-positive is refused rather than measured (see {InvalidCeiling} for
      # what stays silent otherwise). Both ceiling flags reach {Ceiling}, so
      # there is one place either can go wrong.
      def summarizer_max_tokens
        Ceiling.new(flag: "--summarizer-max-tokens",
                    value: knob(:summarizer_max_tokens, Oracle::Model::DEFAULT_MAX_TOKENS)).tokens
      end

      # The sampler options a SECONDARY model request may carry -- a summary, a
      # span collapse, a secret-read judgement.
      #
      # Only {RUNNER_KEYS}, and only when the tier is the chat's own ollama
      # runner: same arm, same endpoint, same model. There a request with a
      # different `num_batch` does not merely run differently, it RELOADS the
      # runner, and the chat's next turn reloads it back: 29.4s of oracle wall
      # against 1.6s, measured under LAIN_NUM_BATCH. On a different model the
      # chat's `num_ctx` would force that tier's own reload instead, so nothing
      # is carried. The chat's temperature and seed never are: they would move
      # the judge's verdicts and the summaries, which no runner needs.
      #
      # Endpoints compare as the arm's default when no base is given, with a
      # trailing slash stripped, and otherwise by spelling: `localhost` is not
      # `127.0.0.1`, since it may resolve to ::1 where another listener sits.
      # A miss costs one reload; the opposite mistake asks a tier under knobs
      # nobody chose.
      #
      # @param provider [String] which arm the tier dials, as `--provider`
      #   spells it; only the chat's own ollama arm can share its runner
      # @param model [String] the model the tier asks
      # @param api_base [String, nil] the base the tier's arm dials; nil is its
      #   arm's own default
      # @return [Hash{String=>Object}] frozen; empty unless the runner is shared
      def tier_options(provider:, model:, api_base: nil)
        shared = shares_chat_runner?(provider, model, api_base)
        (shared ? sampler_extra.slice(*RUNNER_KEYS) : {}).freeze
      end

      # The provider, model, endpoint, runner knobs and residency this run was handed, as
      # the one value a session header records. Every model-access read below
      # goes through it, so what is recorded is what was used.
      #
      # @return [RunProfile]
      attr_reader :run_profile

      # @return [Config::Middleware] the configured middleware this run's
      #   providers and stacks are built with
      attr_reader :middleware

      # Where this run's records land. Bound by the first {#pipeline_source}
      # call (the run has exactly one wiring site) and the Null channel until
      # then, so a path that never wires compaction -- bench, `--no-journal` --
      # reads a destination rather than a nil to guard.
      def journal = journal_slot.journal

      # @return [Summarizer::Slot] what a late-bound journal reader holds instead of this Backend
      def journal_slot = @journal_slot ||= Summarizer::Slot.new

      # Where every Anthropic client built here asks before a request crosses
      # its model's price tier, and the approvals they share. Late-bound
      # because the providers are built before the approval queue; {#attach}
      # binds it, and unbound it refuses.
      #
      # @return [Provider::HTTP::PriceTierGuard::Hold]
      def price_tier_hold = @price_tier_hold ||= Provider::HTTP::PriceTierGuard::Hold.new

      # What every provider built here refuses to send; {#attach} binds it.
      #
      # @return [EgressLiterals]
      def egress_literals = @egress_literals ||= EgressLiterals.new(middleware)

      # Where every provider built here asks the human before a request leaves,
      # under `--supervise-egress`; {#attach} binds it to the board's queue.
      #
      # @return [EgressHold]
      def egress_hold = @egress_hold ||= EgressHold.new(@options[:supervise_egress])

      # Before the first model request, so no provider sends unchecked or
      # unasked: the board's secrets for the egress guard, its queue for both
      # holds. The board and channel are checked here rather than by the
      # price-tier hold, which stays rebindable because the live compaction
      # sweep binds it once per lane.
      #
      # @param board [#guard_inputs, #approvals, #model_switch] a chat's {Switchboard}
      # @param channel [#push] where the price-tier hold shows a crossing an earlier approval carried
      # @param spend [Budget::Shared] the chat agent's, where every tier pays
      # @return [Attachment]
      # @raise [Rebound] when already attached to another board, channel or spend
      def attach(board, channel, spend: Budget::Shared::Null)
        attachment.admit!(board, channel, spend)
        egress_literals.bind(board.guard_inputs.secrets, ledger: board.ledger, sensitivity: board.sensitivity,
                                                         known: Sensitivity::KnownPaths.of(board.guard_inputs.paths))
        egress_hold.bind(board.approvals)
        price_tier_hold.bind(board.approvals, channel)
        @attachment = Attachment.new(board:, channel:, spend:)
      end

      # What {#attach} bound: the live model a tier follows and the spend it
      # pays into. Before it (headless, consolidate), the launch model and nowhere.
      #
      # @return [Attachment, Attachment::Detached]
      def attachment = @attachment || Attachment::Detached.new(model)

      # {#tier_options} for a tier on an arm, at the endpoint that arm dials.
      #
      # @param model [String] the model the tier asks
      # @param arm [String, nil] the tier's provider; the chat's when nil
      # @return [Hash{String=>Object}] frozen; empty unless the runner is shared
      def arm_tier_options(model, arm: nil)
        name = arm || provider_name
        tier_options(provider: name, model:, api_base: claimed_base(name))
      end

      # `--model` defaults to the SELECTED provider's own default (resolved here,
      # not in the Thor flag, whose default is fixed at load before `--provider`
      # is known). Sampler params ride Request#extra via the Context. The system
      # prompt renders from the loaded {#slots} unless a caller overrides it --
      # bench record's `--system` flag is the one caller that does.
      #
      # `--context-pipeline` is resolved here, so a typo refuses wherever a
      # context is first built -- the pre-flight included -- and an unset flag
      # builds the Context it always did.
      def context(system_override: nil)
        ContextPipeline.named(@options[:context_pipeline])
                       .context(model:, max_tokens:, extra: sampler_extra, system: system_override || slots.render,
                                effort: sent_effort)
      end

      # Ollama never puts effort on its wire, so only a model Anthropic would 400 on loses it here.
      def sent_effort = (run_profile.effort unless effort_rejected?)

      def effort_rejected?
        run_profile.effort && !ollama_chat? && !Provider::AnthropicEncoding.effort_accepted?(model, run_profile.effort)
      end

      # The ONE window book this run measures occupancy against, resolved by
      # {WindowBook} out of the window the provider says it is actually SERVING
      # (see there for why the shipped table cannot answer). Read by three
      # places that must agree -- {StatusFeed}, {Compaction::Source}'s per-turn
      # threshold, and {Agent#occupancy}, the `ctx` figure in the REPL prompt
      # line -- so it is MEMOIZED: three readers dividing by three different
      # numbers is the failure this exists to prevent.
      #
      # The memo is of the OBJECT, not of the answer inside it. A run launched
      # with `--num-ctx` while nothing is resident resolves to a guess, and a
      # memoized guess is permanent. So the three readers share one
      # {WindowBook::Live}, whose answer {Middleware::ResolveWindow} re-resolves
      # once per turn until it is authoritative. Both halves are load-bearing:
      # sharing is what keeps the readers agreeing, and the once-per-turn
      # trigger is what keeps them agreeing WITHIN a turn.
      #
      # @return [WindowBook::Live]
      def context_window = @context_window ||= WindowBook::Live.new(source: WindowBook.new(run: window_run))

      # Whether this run's chat provider is the hosted ollama arm.
      def cloud? = provider_name == OllamaTier::CLOUD

      # What this run tells the operator about its provider before the first
      # prompt; the tier owns the decision, so callers do not branch on a name.
      #
      # @return [Array<String>]
      def startup_notices
        notices = StartupNotices.new(provider: provider_name, model:, profile: run_profile,
                                     max_cost: @options[:max_cost], effort_rejected: effort_rejected?,
                                     compacting: compaction?, summarizer: summarizer_name, summarizer_model:)
        return notices.ollama(ollama_tier(provider_name).startup_notices) if ollama_chat?

        notices.hosted(hosted_sampling_flags.keys - hosted_sampler_extra.keys)
      end

      # The chat's ceilings: `--max-cost` is the root's dollar ceiling, which
      # a child inherits through attenuation.
      #
      # @return [Budget::Ceilings]
      # @raise [InvalidCeiling] on a `--max-cost` that is not positive
      def ceilings
        Budget.ceilings(iterations: Config.budget(root: @root, paths: @paths).iterations).with(dollars: max_cost)
      end

      # `--num-ctx`, through the same {Ceiling} both `--max-tokens` flags go
      # through, and OPTIONAL: unset means "serve the model's own". What is NOT
      # a real answer is a non-positive one, and `0` is where this bit --
      # truthy, so no `||` falls back for it; sent verbatim by {#sampler_extra};
      # and then adopted as a DENOMINATOR, taking the chat out mid-turn with
      # `ArgumentError: window_tokens must be a positive Integer, got 0` from
      # inside {Compaction::Need}. `--num-ctx` is `type: :numeric` with no range
      # check and `EnvDefaults.numeric` only rejects non-numbers, so
      # `LAIN_NUM_CTX=0` in an `.envrc` was that crash for every session in the
      # directory.
      #
      # The trained-maximum ceiling too, which only a running server publishes
      # -- so {ChatLaunch#call} forces this, construction does not, and
      # `Backend.new` opens no socket. {WindowBook} then reads it every turn.
      #
      # MEMOIZED, and so is the probe inside {NumCtx}: this memo holds an
      # ACCEPTED window, that one the figure a REFUSED one is measured against.
      def num_ctx = @num_ctx ||= num_ctx_request.tokens

      # The reasoning level this chat sends, `--think` over the project's `think`.
      # @return [Thinking]
      def thinking
        @thinking ||= Thinking.new(level: @options[:think] || Config.think(root: @root, paths: @paths), backend: self)
      end

      # `--keep-alive`, COERCED here because its two legal spellings are two
      # JSON types: an integer becomes an Integer (seconds, -1 forever), a
      # duration stays the String Go will parse. Sending `"-1"` instead is an
      # HTTP 400 on every turn -- docs/users/providers/ollama.md has the probe.
      #
      # Base 10 is PINNED: `Integer()` guesses one from the prefix, so `060` --
      # a plausible minute -- read as octal 48. The other literal forms fall to
      # the duration check and are refused, since a flag that exists to reject
      # what it cannot mean must not silently read a number nobody wrote.
      #
      # Refused at CONSTRUCTION for {#api_base}'s two reasons: a mistake should
      # arrive as a named refusal rather than the server's parse error mid-turn,
      # and a bad `--keep-alive` must refuse whatever `--provider` says.
      #
      # @return [Integer, String, nil] nil when nobody asked for a residency,
      #   which leaves ollama's own five-minute timer alone
      # @raise [InvalidKeepAlive]
      def keep_alive = run_profile.keep_alive&.then { |raw| Integer(raw, 10, exception: false) || duration(raw) }

      # `--api-base`, through {Endpoint}, and OPTIONAL the way `--num-ctx` is:
      # unset means "ollama's own default". {Endpoint} owns what an unusable one
      # is and why the obvious `URI::InvalidURIError` guard does not catch it.
      #
      # Refused at CONSTRUCTION, because {#provider} is the only other reader of
      # this flag and would not run at all for `bench record` on a non-ollama
      # provider. {#initialize} reaches it through {OllamaTier}, which takes the
      # validated value as an argument, so the eager refusal fires whatever
      # `--provider` says.
      def api_base = run_profile.api_base && Endpoint.new(flag: "--api-base", value: run_profile.api_base).url

      # `--model` resolved once, so {#context}, {WindowBook} and the compaction
      # book agree about which model this run is. {WindowBook} asks for it
      # lazily, since it must not be resolved before that object can rescue what
      # {#provider_name} raises for an option hash naming no provider at all.
      def model = run_profile.model || default_model(provider_name)

      # Which Context THIS turn renders through -- the live compaction source
      # by DEFAULT, since `lain chat` compacts unless `--no-compact` says
      # otherwise, and {Agent::PipelineSource::Null} when it does.
      #
      # MEMOIZED, unlike {#context}. The source is RUN state: {Compaction::Cold}
      # accumulates the cache warmth it has observed and {Oracle::Eager} the
      # summaries it has fired, so a source rebuilt per call would silently reset
      # both every turn and the `:cold` decision path would never fire. The first
      # call therefore BINDS the journal and the cache profile, and a differing
      # second call raises {Rebound} rather than quietly answering the first
      # binding.
      #
      # @param cache_profile [Lain::CacheProfile] the CHAT provider's own, so
      #   {Compaction::Cold} compares idle time against a TTL that exists (a
      #   TTL-less provider confirms cold off the zero cache-read alone)
      # @param journal [#<<] where the per-turn decision and the cold
      #   confirmation land
      # @param sink [Lain::Sink] where compaction reports what an operator has
      #   no other way to see: a `--compact-strategy` policy whose tier is
      #   DOWN, and a warranted compaction with nothing left to drop. It is
      #   still the one argument a caller may reasonably not have, so it keeps
      #   its Null default.
      #
      #   NOT bound by {#bind_once}, and that is now a GAP rather than the free
      #   choice it was. The justification used to be that this argument
      #   changes nothing about which Source gets built; it now decides whether
      #   the run can speak at all, so a second call with a different sink
      #   silently keeps the first and the operator goes permanently quiet with
      #   no error -- the same silence the sink was added to break.
      #   Unreachable today: {CLI::CompactionMount#source} memoizes and is the
      #   only production caller. Closing it is not a one-word change --
      #   `bind_once` compares argument VALUES and two default `Sink::Null.new`
      #   instances are not `==`, so listing `sink:` there raises {Rebound} on
      #   ordinary repeat calls until the Null answers value equality the way
      #   {ContextWindow::Occupancy::None} had to.
      # @raise [Rebound] on a second call with different arguments
      def pipeline_source(cache_profile:, journal: Channel::Null.instance, sink: Sink::Null.new)
        bind_once(:pipeline_source, cache_profile:, journal:)
        journal_slot.bind(journal)
        @pipeline_source ||= if compaction?
                               compaction_source(cache_profile:, journal:, sink:)
                             else
                               Agent::PipelineSource::Null
                             end
      end

      # A spawned child's own compaction Source, built fresh per call over the
      # run's arm, so the cuts an :inherit child is seeded with hold under it.
      # Not memoized and not bound: a Source is one Agent's run state, and the
      # run's own stays whatever {#pipeline_source} binds.
      #
      # Its decisions journal nowhere, and its cuts land only in the child's own
      # session, which journals nowhere either: the run's file is the parent's,
      # and a child's record read there would be counted as the parent's. Its
      # summarizer and handoff tiers are the run's, though, so their requests
      # and `oracle_answer` records do land in the run's file.
      #
      # @param cache_profile [Lain::CacheProfile] the child provider's own
      # @return [Compaction::Source, Agent::PipelineSource::Null]
      def child_compaction_source(cache_profile:)
        return Agent::PipelineSource::Null unless compaction?

        compaction_source(cache_profile:, journal: Channel::Null.instance, sink: Sink::Null.new)
      end

      # The post-dispatch observer {Agent::ToolRunner} fires eager summaries
      # through, over the run's ONE {Oracle::Eager} -- the store
      # {#pipeline_source} snapshots. Null under a named strategy, which replaces the eager tier.
      def tool_observer
        @tool_observer ||= if compaction? && @compaction.strategy.nil?
                             Compaction::SummaryObserver.new(eager:)
                           else
                             Agent::ToolRunner::Observer::Null.new
                           end
      end

      # The run's ONE summary store, shared by {#tool_observer} (which fires
      # into it) and {#pipeline_source} (which snapshots it per turn). Two
      # instances would mean every fire landed where no render reads.
      def eager = @eager ||= Oracle::Eager.new(oracle: summary_oracle)

      # @return [Boolean] whether this run compacts at all; on unless the
      #   profile holds `--no-compact`, typed or recorded
      def compaction? = @compaction.compacts?

      # @return [CompactionProfile] the arm this run was handed; an unset field
      #   falls to this class's DEFAULT_* constants where it is read
      attr_reader :compaction

      # `--compact-fallback`, validated. An unset flag is the default arm, not
      # "no fallback": a run that never typed the flag still keeps its asks.
      #
      # @return [String] a member of {COMPACT_FALLBACKS}
      # @raise [UnknownFallback] on a name outside that set
      def compact_fallback
        name = @compaction.fallback || DEFAULT_COMPACT_FALLBACK
        unless COMPACT_FALLBACKS.include?(name)
          raise UnknownFallback, "--compact-fallback #{name.inspect} is not one of " \
                                 "#{COMPACT_FALLBACKS.join(", ")}"
        end

        name
      end

      # Refuses the compaction flags by name while nothing is on disk; they
      # otherwise surface only when the first compaction builds. Under
      # `--no-compact` only the numeric flags TYPED this run are judged: a
      # recording from before they were checked may hold `compact_keep: 0`,
      # which the operator did not type and cannot be made to answer for.
      #
      # @raise [InvalidKeep]
      # @raise [InvalidCeiling]
      # @raise [CompactionStrategy::Unknown]
      def refuse_compaction_flags!
        refuse_counts!(compaction? ? @compaction : CompactionProfile.typed(@options))
        return unless compaction?

        refuse_schedule!
        refuse_strategy_spelling! if @compaction.strategy
      end

      # @return [String] "turn" under --no-compact, else the profile's schedule_or_default
      def compaction_schedule = compaction? ? @compaction.schedule_or_default : SessionRecord::UNCOMPACTED_SCHEDULE

      # The compaction section of the session header: the arm this run was handed, said
      # or inherited, so a resume can render under it and a bench can group runs by it. Only a
      # set field is written, except the schedule that runs, which is always
      # written ("turn" under --no-compact) because the Loader requires it. An on
      # switch is left out because an untyped run is on, so a compacting header
      # stays the one it always was. Any other unset flag is not "the default",
      # it is the absence a later resume must be able to tell from a choice; an
      # unset `compact_strategy` in particular is the run's own eager tool-result
      # tier, the comparability axis's CONTROL arm, which a reader normalizes
      # from the absence.
      #
      # The strategy travels VERBATIM and UNVALIDATED -- {SpanSummarizer} is the
      # object that refuses a name {CLI::CompactionStrategy} rejects, and
      # duplicating that refusal here would mean building a second resolver
      # just to check a string this one already checks for real.
      #
      # @return [Hash{String=>Object}]
      def compaction_header
        @compaction.to_header.except("compact_schedule").merge("compact_schedule" => compaction_schedule)
      end

      # The run's ONE {Skill::Library} -- the project's skills and the prompt
      # slots they render through, read once. Owned HERE because {#context}
      # renders the slots half into the system prompt, which makes this the
      # lowest object above every reader: the repl's command surface, the skill
      # middleware, {Tools::RunSkill} and {Skill::RoleSpawn} are all wired from
      # {Wiring}, which is handed a Backend and cannot be handed a library it
      # would then have to load itself.
      #
      # Read from the root this Backend was CONSTRUCTED with, never from the
      # working directory: that is the whole of what `--root` buys, and the
      # layering is unchanged -- Wiring still receives a loaded library, and the
      # root arrives from above rather than being resolved here.
      def library
        @library ||= Skill::Library.load(root: @root, environment: @environment, locals: skill_locals)
      end

      # The loaded prompt slots -- exposed (not just the rendered String
      # {#context} produces) so a caller can emit ONE Telemetry::SlotFills built
      # from the exact slots this Backend rendered, with no second disk read.
      # The library's, so `bench record`'s attribution and the chat's system
      # prompt cannot be reading two snapshots of one tree.
      def slots = library.slots

      # The {Tool::SpawnPolicy} for a cataloged {Role}, resolved through
      # {Role::Catalog} rather than hand-assembled at the call site. A spawn seam
      # names the ROLE it wants (`:researcher`) and the catalog is the one place
      # that name's `only`-set can change, so a role's capability set cannot
      # drift between a spawn site and its definition. An uncataloged name fails
      # loudly through {Role::Catalog.fetch}, so there is no separate refusal to
      # keep in sync.
      def spawn_policy(role_name) = Role::Catalog.fetch(role_name).spawn_policy

      private

      # Taken once, so the book holds these values and not this Backend. A refusal is
      # kept as the run's answer for its life, so a key exported after launch is never
      # seen: a window lookup is not where a launch refusal belongs, and re-asking per
      # lookup would rebuild a provider each turn.
      def window_run
        WindowBook::Run.new(provider:, model:, cloud: cloud?, num_ctx:)
      rescue UnknownProvider, MissingAPIKey, URI::Error => e
        WindowBook::Unresolved.new(e)
      end

      def skill_locals = SkillLocals.new(@root, @paths, method(:epic_home)) { ollama_tier(provider_name) }.to_h

      def epic_home
        @epic_home ||= ::Lain::Epic::Home.container(config: Config.load(root: @root, paths: @paths), paths: @paths,
                                                    root: @root)
      end

      def refuse_counts!(arm)
        refuse_keep!(arm.keep) if arm.keep
        refuse_count!("--compact-bytes", arm.bytes)
        refuse_count!("--compact-cap", arm.cap)
      end

      def refuse_keep!(keep)
        Compaction.validate_keep_last(keep)
      rescue ArgumentError, TypeError
        raise InvalidKeep, "--compact-keep #{keep.inspect} must be a positive integer"
      end

      def refuse_count!(flag, value)
        Ceiling.new(flag:, value:).tokens unless value.nil?
      end

      def refuse_schedule!
        return if CompactionProfile::SCHEDULES.include?(@compaction.schedule_or_default)

        raise UnknownSchedule, "--compact-schedule #{@compaction.schedule.inspect} is not one of " \
                               "#{CompactionProfile::SCHEDULES.join(", ")}"
      end

      # A tier that only satisfies the resolver's duck: the spelling is judged
      # without a key, a provider or a journal, all of which come later.
      SPELLING_ONLY_TIER = Data.define(:ask, :model, :usage).new(nil, nil, nil)
      private_constant :SPELLING_ONLY_TIER

      def refuse_strategy_spelling!
        CompactionStrategy.resolve(@compaction.strategy, tier: ->(_definition) { SPELLING_ONLY_TIER })
      end

      def num_ctx_request = @num_ctx_request ||= NumCtx.new(backend: self, value: run_profile.num_ctx)

      # Refuses BEFORE construction: {Provider::Anthropic} validates the key
      # eagerly too, but as {Provider::HTTP::ConfigurationError}, which is not a
      # {Lain::Error} and so reaches the operator as a raw backtrace instead of
      # the exe's clean Thor::Error mapping.
      #
      # `flag` is whichever one SELECTED this arm, resolved by the caller that
      # knows. `--summarizer-provider anthropic` used to be refused in
      # `--provider`'s name -- a flag the operator never typed.
      def anthropic_provider(spool, channel, journal, egress, queue: true, flag: OllamaTier::CHAT_FLAG)
        raise MissingAPIKey, "ANTHROPIC_API_KEY is not set; #{flag} anthropic needs it to build a client" \
          if ENV["ANTHROPIC_API_KEY"].to_s.empty?

        counter = Provider::HTTP::PriceTierGuard::LateCounter.new
        # Egress first, so a body it refuses is never sent to be counted.
        entries = [*egress, price_tier_entry(journal, counter)]
        counter.bind(Provider::Anthropic.new(spool:, channel:, queue:, journal:, http_middleware: entries))
      end

      # `requester` is the name {Provider::Journaled} records the provider's
      # requests under, so the human is asked as the journal reads.
      def egress_entries(journal, requester)
        egress_literals.entries(journal, hold: egress_hold.for(requester))
      end

      # The compaction book, because it degrades to zero: an unpriced model has
      # no tier to cross and is sent uncounted, where the default book raises.
      def price_tier_entry(journal, counter)
        [Provider::HTTP::PriceTierGuard,
         { prices: COMPACTION_PRICES, counter:, hold: price_tier_hold, journal:,
           mode: knob(:confirm_price_tier, :ask) }.freeze].freeze
      end

      # Where a provider's {Telemetry::ProviderWait} lands: this run's journal,
      # resolved per EVENT rather than captured here.
      #
      # {Backend::Summarizer::RunJournal}'s own reason, and it binds harder on
      # this path: `Wiring#spooled_provider` builds the chat provider inside
      # `#backing`, and {#pipeline_source} -- where {#journal} gets bound -- runs
      # a line later, through `CompactionMount`. A provider handed `journal` by
      # value would hold {Channel::Null} for the whole session: every wait
      # served, none recorded, nothing raised.
      def run_journal = Summarizer::RunJournal.new(journal_slot)

      # Validated once, so #provider and #default_model both key off a name
      # already known to be in PROVIDERS.
      def provider_name = validated(run_profile.provider, "provider")

      # An unknown chat provider is refused by {#provider_name} in its own words,
      # so it must not also become the summarizer's default and be refused first.
      def followed_provider = PROVIDERS.include?(name = run_profile.provider) ? name : DEFAULT_SUMMARIZER_PROVIDER

      def validated(name, flag) = self.class.validated(name, flag)

      def summarizer_pin
        @options[:summarizer_model] || (chat_name?(summarizer_name) ? :follow : default_model(summarizer_name))
      end

      # The one unvalidated provider read in this class, and it does NOT weaken
      # {#provider_name}'s seam: equality with an already-validated name IS the
      # validation. `summarizer_name` is refused at construction if unknown, so
      # a chat name equal to it is in PROVIDERS too, and an unequal one takes
      # the other branch and is never used here. What that buys is the
      # summarizer tier still resolving for a Backend assembled from an option
      # hash naming no chat provider, rather than refusing about a flag this
      # method does not read.
      def chat_name?(name) = name == run_profile.provider

      # WHOSE arm a tier is -- which decides the flag a refusal names -- and,
      # separately, whether `--api-base` is this tier's to use. NOT the same
      # question: {BaseClaim.claims?} carries the case that proves it. The
      # base is filtered HERE, so the tier is never handed one it will drop.
      def ollama_tier(name) = OllamaTier.new(name:, chat: chat_name?(name), api_base: claimed_base(name))

      def llama_server_tier(name) = LlamaServerTier.new(api_base: claimed_base(name))

      def tier_for(name) = name == LlamaServerTier::NAME ? llama_server_tier(name) : ollama_tier(name)

      def claimed_base(name) = BaseClaim.claims?(name, run_profile.provider) ? api_base : nil

      def max_cost
        cost = @options[:max_cost]
        return if cost.nil?

        raise InvalidCeiling, "--max-cost must be positive, got #{cost}" unless cost.positive?

        BigDecimal(cost.to_s)
      end

      def hosted_sampler_extra
        given = hosted_sampling_flags
        given.except(*Provider::AnthropicEncoding.refused_sampling(model, given))
      end

      def hosted_sampling_flags = { "temperature" => @options[:temperature], "seed" => @options[:seed] }.compact

      # The ollama arms answer from {OllamaTier}'s CLASS rather than an
      # instance: this must not build a tier, read ENV, or be able to raise
      # about a missing key, since {#model} is read per turn by three
      # collaborators.
      def default_model(name)
        return OllamaTier.default_model(name) if OllamaTier::NAMES.include?(name)
        return LlamaServerTier.default_model if name == LlamaServerTier::NAME

        Provider::Anthropic::DEFAULT_MODEL
      end

      # `--max-tokens`, through the same {Ceiling} the summarizer tier's flag goes
      # through. Set, it is fixed; unset, the ceiling is the model's own, read
      # through {#context_window} for whichever model the Context renders, so a
      # `/model` switch moves it. Building the Context asks no window; the first
      # read does, which on a chat is the session header at launch.
      #
      # A set value equal to the command's own default is recorded as that
      # default: Thor fills the default in, so the two cannot be told apart, and
      # a bench header must not claim somebody typed it.
      #
      # @return [OutputCeiling, OutputCeiling::PerModel] the Context's ceiling slot
      def max_tokens
        typed = Ceiling.new(flag: "--max-tokens", value: @options[:max_tokens]).typed
        return OutputCeiling.command_default(typed) if typed && typed == @ceiling_default
        return OutputCeiling.typed(typed) if typed

        OutputCeiling::PerModel.new(window: context_window)
      end

      # The byte threshold is derived ONCE, from the starting model. The window
      # is not resolved per turn here: the Source asks {#context_window} about
      # the live Context every turn, so a `/model` switch mid-session moves
      # window_tokens and `approaching_window` with it. What this method owns is
      # which BOOK answers -- the run's one provider-derived book, so the
      # threshold a journal reader sees fired and the occupancy a human reads
      # are the same division.
      #
      # `--compact-strategy` is resolved ONCE, HERE, and injected -- never
      # fetched per turn, because a model-backed strategy holds a memo whose
      # absence turns one range's two questions into two model calls.
      # {SpanSummarizer} owns what an unset flag means.
      #
      # The sink goes to BOTH -- the strategy reports a summarizer tier that is
      # down, the Source reports a warranted compaction with nothing to drop,
      # and either of them going silent leaves an operator unable to tell a stuck
      # session from a quiet one.
      def compaction_source(cache_profile:, journal:, sink:)
        Compaction::Source.new(
          need: @compaction.need(DEFAULT_BYTE_THRESHOLD, book: context_window, model:),
          cold: Compaction::Cold.new(cache_profile:, journal:),
          hard_cap: @compaction.cap || DEFAULT_HARD_CAP, keep_last: @compaction.keep || DEFAULT_KEEP_LAST,
          eager:, journal:, model:, price_book: COMPACTION_PRICES, context_window:, sink:, fallback:,
          strategy: SpanSummarizer.resolve(backend: self, options: @compaction.to_options, sink:)
        )
      end

      # The handoff tier answers on the render path's LAST chance, so it is
      # built like {SpanSummarizer#tier} and not like {Summarizer#tier}: no
      # `queue: false`, because the ask is already refused and a document worth
      # waiting for is the only thing between it and failing.
      def fallback
        return Compaction::Source::Fallback::None if compact_fallback == "none"

        Compaction::Source::Fallback.new(tier: method(:handoff_oracle), window: method(:handoff_window),
                                         early: (EARLY_HANDOFF_RATIO if compact_fallback == EARLY_HANDOFF_FALLBACK))
      end

      # The window the HANDOFF tier will be asked in -- the summarizer's model
      # through the run's own book, not the chat's. They can be different models
      # (a frontier chat summarizing locally under `--summarizer-provider ollama`),
      # and sizing the question to the chat's window is how a 1M-token Anthropic
      # run writes an input no local summarizer can read.
      #
      # Resolved per call, on {#run_journal}'s reasoning: the book probes, and
      # this is asked only after a prompt has already been refused.
      def handoff_window = context_window.resolve(summarizer_model).window_tokens

      # ONE definition, two uses -- {SpanSummarizer}'s rule, and the journaling
      # wrapper is what makes a failed handoff readable: it holds the
      # definition an `oracle_failed` record names itself by.
      def handoff_oracle = @handoff_oracle ||= journaling(Oracle::Handoff.definition)

      def journaling(definition)
        tier = summarizer_tier(role: :handoff).oracle(definition:, max_tokens: summarizer_max_tokens)
        Oracle::Recorded::Journaling.new(inner: tier, definition:, journal: run_journal)
      end

      # An unset numeric flag arrives as nil; the constant is the authority.
      def knob(flag, default) = @options[flag] || default

      # The binding half of a memoized factory (see {Rebound}). Same arguments
      # are a cache hit and pass silently; different ones name WHICH argument
      # moved, since "it was already built" is the diagnosis a caller cannot
      # make from the wrong Source it would otherwise be handed.
      #
      # Argument CLASSES, never their `#inspect`: a journal is a live sink that
      # may be holding the whole session's events, and a diagnostic that dumps
      # it is a second way to corrupt the record it is complaining about.
      def bind_once(slot, **arguments)
        bound = (@bound ||= {})
        drifted = bound[slot]&.reject { |name, value| arguments.fetch(name) == value }
        raise Rebound, rebound(slot, drifted) unless drifted.nil? || drifted.empty?

        bound[slot] ||= arguments
      end

      def rebound(slot, drifted)
        moved = drifted.map { |name, was| "#{name.to_s.tr("_", " ")} (was a #{was.class})" }.join(", ")
        "#{slot} was already built and is memoized for the run; this call would have changed #{moved}, " \
          "and the first binding is what every turn would keep using"
      end

      # The eager tier ({Oracle::Summarize}), assembled by {Summarizer} out of
      # the summarizer's OWN provider, model and ceiling. `--summarizer-provider`
      # may point it at a paid model independently of `--provider`, which is why
      # every answer it gives is journalled -- an unrecorded model call is spend
      # the bench cannot see.
      #
      # Construction opens no connection, so an absent ollama costs nothing here:
      # the fire fails inside {Oracle::Eager}'s task boundary and the compaction
      # renders an elision instead.
      #
      # {Oracle::RoutedSummarizer} goes OUTERMOST, above the journaling wrap
      # {Summarizer} builds: an answer the project's own `.lain/summarizers.rb`
      # produced cost no tokens, so it must not land on the record as a model
      # call, while a fallthrough still journals exactly once from inside.
      #
      # `Summarizer` here is {Backend::Summarizer} -- the flag resolution --
      # and `Lain::Summarizer` is the project's declared free tier. Two
      # different objects one lexical scope apart, hence the root-qualified name.
      def summary_oracle
        Oracle::RoutedSummarizer.new(inner: Summarizer.new(backend: self).oracle,
                                     catalog: Lain::Summarizer::Catalog.load(root: @root))
      end

      # Only the sampler flags the caller actually set, String-keyed to match
      # Request's normalized `extra` and Ollama's `options`. `Hash#compact`
      # (never `select(&:itself)` or a truthiness filter) so `--temperature 0`
      # -- the determinism recipe -- and a `--seed 0` are KEPT: an unset flag
      # arrives as nil, and nil is the only absence there is here.
      #
      # `num_ctx` is resolved HERE and not defaulted inside
      # {Provider::Ollama::Encoding}, because it is tuning an operator opts
      # into: a flag nobody set must add nothing to the payload. `num_batch` is
      # the opposite case now -- {DEFAULT_NUM_BATCH} fills it in when neither a
      # flag nor the environment did, so an ollama chat always sends one. The
      # generation cap is a third case again and lives in the encoder for its
      # own reason -- every Request already declares a max_tokens, so that one
      # is on every ollama payload rather than waiting for a flag. Only an
      # ollama chat gets any of it: Anthropic's sampling set is temperature,
      # top_p and top_k, which some models refuse, and seed is no Anthropic
      # parameter at all; {Provider::AnthropicEncoding} forwards any other
      # unknown `extra` key onto a wire that defines none. The runner knobs
      # come off the {#run_profile} and the sampling pair off the flags.
      #
      # `keep_alive` joins outside the loop, being no SAMPLER_KEY: it lives
      # outside `options` on the wire, follows `num_ctx`'s opt-in rule rather
      # than `num_batch`'s default, and reaches only an ollama chat.
      def sampler_extra
        return hosted_sampler_extra unless ollama_chat?

        keys = Provider::Ollama::Encoding::SAMPLER_KEYS
        runner = run_profile.to_options
        extra = keys.to_h { |key| [key, runner.fetch(key.to_sym) { @options[key.to_sym] }] }
        extra["num_batch"] = DEFAULT_NUM_BATCH if ollama_chat? && extra["num_batch"].nil?
        extra.merge(Provider::Ollama::Encoding::KEEP_ALIVE_KEY => keep_alive, **thinking.extra).compact
      end

      def duration(raw)
        return raw if KEEP_ALIVE_DURATION.match?(raw)

        raise InvalidKeepAlive, "--keep-alive #{raw.inspect} is neither a number of seconds nor a duration: " \
                                "-1 keeps the model resident, 0 releases it, 5m unloads it after five minutes"
      end

      def ollama_chat? = OllamaTier::NAMES.include?(run_profile.provider)

      # The chat's own endpoint is `--provider` at `--api-base`, since
      # {BaseClaim.claims?} always gives the chat's arm the base. Ordered
      # so {#model} is read last: it refuses an option hash naming no provider.
      def shares_chat_runner?(provider, model, base)
        ollama_chat? && provider == run_profile.provider &&
          ollama_endpoint(provider, base) == ollama_endpoint(provider, api_base) &&
          model == self.model
      end

      # NAMED for the arm it answers for, because it answers for one: every
      # provider that is not ollama-cloud gets ollama's loopback, anthropic
      # included, and the only thing keeping that honest is the `ollama_chat?`
      # guard its one caller opens with. Published under a general name it reads
      # as "the chat's endpoint" and silently gives a hosted run ollama's
      # address -- which is exactly what was nearly wired into the epic driver's
      # width derivation, where it would have halved every hosted run. The
      # honest general answer is {Lain::Provider::Admitted#admission_endpoint}.
      def ollama_endpoint(provider, base) = (base || ollama_default_base(provider)).chomp("/")

      def ollama_default_base(provider)
        return Provider::Ollama::Deployment::CLOUD_API_BASE if provider == OllamaTier::CLOUD

        Provider::Ollama::Transport::DEFAULT_API_BASE
      end
    end
  end
end
