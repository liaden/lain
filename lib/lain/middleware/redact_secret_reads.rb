# frozen_string_literal: true

module Lain
  module Middleware
    # Masks the sensitive regions of a `read_file` result that nobody has agreed
    # to send, and parks an approval so somebody can.
    #
    # {RefuseSecretWrites}' mirror image, and the same rule turned around: the
    # only place a leak can be stopped is before the thing that remembers it. This
    # one rewrites `env[:result]` on the way OUT of the tool phase, so unreleased
    # bytes never exist above the middleware -- never in an {Ext::Event}, never in a
    # digest, never in the prompt-cache prefix.
    #
    # == Why this boundary exists when the path boundary already refused
    #
    # {Sensitivity::Policy} judges a PATH before the read, which is the only thing
    # it can judge -- content is not knowable until the bytes are in hand. So this
    # is the one boundary that can see a secret in a file classified ORDINARY: a
    # `.env` copied to `notes.txt`, a key pasted into a fixture, a token committed
    # to a spec. A path rule structurally cannot catch those.
    #
    # == Masking comes with a release path wherever a human is attached
    #
    # An arm that only masked would leave the agent reading `Cargo.lock`, getting
    # `<redacted:1>` forever, with no move available to model or human. So when
    # anything would be masked this parks a {Approval::Parked::Queue::Pending} and awaits
    # it; the fail-closed default is the queue's own and is not reimplemented
    # here. A run with no human masks without asking; see {Unqueued}. An
    # unreleased region renders as `<redacted:N>` and a released one as
    # its real bytes, so the model keeps the file's STRUCTURE and partial approval
    # falls out for free. A value lain already holds as a secret masks with no
    # park, and shows only where it overlaps a region the human released in the
    # same read.
    #
    # == The ordinal in the placeholder is not the region's length
    #
    # `N` counts masked regions in reading order, so three masked values render as
    # three distinguishable placeholders and the model can say which one it needs.
    # The obvious alternative -- the byte length withheld -- would disclose how
    # long the secret is, which is a fact about the secret. The ordinal discloses
    # only how many there are, which the prompt already tells the human.
    #
    # == It never short-circuits, and it never lets a raise escape
    #
    # {Base#downstream} runs first and the merge happens afterwards, so `:result`
    # is always set by the tool and only ever REPLACED here.
    #
    # Keeping that true needs an explicit rescue, which pure masking did not:
    # {#settle} AWAITS a human. A raise from here escapes into
    # {Agent::ToolRunner}, which has already committed the `tool_use` -- so the
    # turn ends with a tool_use no tool_result answers, the state machine wedges
    # at `awaiting_tools`, and every later turn is a 400 from the real API.
    # {Provider::Mock} accepts that shape, which is why no spec would show it. The
    # rescue answers with an ERROR result and never with the bytes.
    #
    # == Detection is not size-capped, deliberately
    #
    # {Sensitivity::Regions} costs about 30 ms a MB (measured 2026-11-10), linearly, with no blowup on
    # adversarial input, and hands the cap decision to whichever arm holds the
    # bytes. This one declines: a cap has two shapes and both are worse than the
    # cost -- scan a prefix and the tail ships unmasked, a leak the size of the
    # file; refuse the read outright and a legitimate large file becomes
    # unreadable with no move. A megabyte costs about 30 ms once, before anything parks.
    # If a cap is ever taken it must come back through `complete: false`, or every
    # read past it forgets its releases and re-prompts forever.
    #
    # == A command's output masks, and no approval of a command releases
    #
    # A `bash` result parks nothing, and a human's approval of the call releases
    # nothing either: what a command printed is not what a human was shown. Only a
    # value `read_file` released for a file the command names is shown. The output
    # of an automatically approved command that holds a credential is withheld
    # whole by {WithholdAutomaticOutput} below. The detector
    # misses a secret with no recognisable shape, so the value of every
    # secret-named variable in the process environment is masked wherever it
    # appears too. The live pane is masked as the command runs by
    # {Sensitivity::Display}, which reads the same {Sensitivity::Secrets}, so
    # the channel the pane and `lain://journal` read never carries them raw.
    #
    # == A memory item's body masks on every read, with no release
    #
    # A stored body names no file to key a release on, and its reader may be the
    # clerk, which no human watches, so it is masked as a command's output is.
    # The author line is lain's own and is left whole, as is a cited lineage
    # digest. The session remembers each item read masked, and
    # {RefuseSecretWrites} refuses to rewrite it from that read; a
    # {Telemetry::SourceMasked} record carries that across a resume. The journaled `memory_loaded` copy stays
    # raw: masking it would move the item digests every resume checks.
    class RedactSecretReads < Base
      # Exact membership, {RefuseSecretWrites::GUARDED_TOOLS}' rule: a tool that
      # returns file bytes under some other name is unguarded by design until it
      # earns a place here. `bash` is masked as {COMMAND_TOOLS} and never parks:
      # what file `cat` read is the path boundary's question.
      GUARDED_TOOLS = Set["read_file", "git_show"].freeze

      COMMAND_TOOLS = Set["bash"].freeze
      OUTPUT_TRAILER = "%<count>d %<noun>s masked in this command's output%<prior>s; " \
                       "a value a file holds is shown once read_file releases it, " \
                       "and /release lets a declined file ask again."

      # A row is a partial view, so its regions are masked and never parked: a park per
      # matched file would turn one search into a queue of prompts, and
      # `read_file` stays the way to ask.
      ROW_TOOLS = Set["grep", "ast_search"].freeze

      MEMORY_TOOLS = Set["memory_read"].freeze
      MEMORY_TRAILER = "%<count>d %<noun>s masked in this memory item%<prior>s; a memory item cannot be released."
      LINEAGE_DIGEST = /((?<![[:alnum:]:])blake3:\h{64}(?![[:alnum:]]))/

      SCANNED_TOOLS = [GUARDED_TOOLS, ROW_TOOLS, COMMAND_TOOLS, MEMORY_TOOLS].freeze
      # A mask nobody declined: a postpone still waits for a human, and a command's release is per requester
      # where a decline would mask the file for every one.
      UNRULED = %i[postponed released].freeze

      # The provider content-block key this can read. Anything else in an Array
      # result is bytes this detector cannot see -- see {Scan}.
      TEXT = "text"

      # The key a guarded tool names its file under. Named rather than inline
      # because {TEXT} above is a different string that happens to look related.
      PATH_INPUT = "path"

      # The tools whose path names a file in a ref, beside the input that names the ref. Such a blob is not
      # the working tree's file, so its regions are ruled on under their own ledger key and cannot reconcile
      # away a release made for that file.
      REF_INPUTS = { "git_show" => "ref" }.freeze

      REF_SEPARATOR = ::Lain::Sensitivity::Ledger::SCOPED

      # @param path [String] absolute
      # @param ref [String]
      # @return [String] the ledger key a blob of `path` in `ref` is ruled on under
      def self.ref_key(path, ref) = "#{path}#{REF_SEPARATOR}#{ref}"

      # @param key [String] a ledger key
      # @return [String] the file it is for, which is what a path's sensitivity is judged by
      def self.file_of(key) = key.partition(REF_SEPARATOR).first

      # The queue an unattended run does not wire. `--non-interactive` is its only
      # caller: {CLI::Switchboard#approvals} is nil there, and the gate of the same
      # run denies what nobody can settle, so a sensitive read masks with no park
      # and no release. A model left `<redacted:1>` is the safe side of a run with
      # nobody to ask; full bytes would be the one place such a run fails open.
      #
      # It is passed EXPLICITLY and `queue:` carries no default, so a forgotten
      # injection raises rather than choosing for the run.
      module Unqueued
        def self.instance = self
      end

      # Where no `related:` is wired, nothing is related, so every flagged
      # region still asks.
      module Unrelated
        def self.related?(_path) = false
        def self.checksums?(_path, **) = false
      end

      # The contract the required `ledger:` keeps, named so the raise below and
      # the doc above it cannot drift into two different arguments.
      LEDGER_CONTRACT = "the run has ONE region ledger, built on the Switchboard and injected -- " \
                        "a second one holds releases nobody ever sees"

      # {LEDGER_CONTRACT}'s sibling, read at the moment somebody is hunting for a
      # value to inject, so it says what the stand-in does.
      QUEUE_CONTRACT = "pass Middleware::RedactSecretReads::Unqueued where a run wires none, " \
                       "which masks every sensitive read"

      # Readable for {Agent::ToolRunner#handler}'s reason, plus one: the wiring
      # spec has to be able to assert IDENTITY -- that this holds the board's one
      # ledger and the board's one queue, not a second of either. Asserting on
      # behaviour instead cannot tell a fresh ledger from the board's, which is
      # exactly the mutation that survived review.
      attr_reader :ledger, :queue, :journal, :related, :secrets, :file_facts

      # @param ledger [Sensitivity::Ledger] the run's ONE region ledger.
      #   REQUIRED, with no default and no Null Object: a default is how a
      #   second ledger gets constructed in silence, and a Null would answer
      #   "nothing outstanding" forever -- a release control that releases
      #   everything, wearing this codebase's Null idiom as camouflage.
      # @param queue [#adjudicate, Unqueued] where a read parks for release, or
      #   {Unqueued} when a run wires none, which masks without asking. Required for the same reason.
      # @param journal [#<<] where {Telemetry::SourceMasked},
      #   {Telemetry::SearchRedacted} and {Telemetry::ReadReleased} land
      # @param related [#related?, #checksums?] answers whether an absolute path lies under
      #   a `sensitivity related:` directory, whose regions mask without asking,
      #   and whether it is a lockfile whose checksums the entropy arm skips.
      #   A default is safe here, unlike the two above: the default asks, and scans every file whole.
      # @param secrets [Sensitivity::Secrets::Source] read on every command result for the
      #   launch's secret-named variables and the project's history values, beside the
      #   calling worker's own, and on every file read and search for its narrower
      #   {Sensitivity::Secrets::Source#for_reads} set
      # @param file_facts [FileFacts::Live, FileFacts::Recorded] what tells a searched directory from a
      #   file, from {Sensitivity::Policy#file_facts}
      # @param identity [Sensitivity::Secrets::Identity] whose account name is aliased inside a command's output
      # @param known_paths [Sensitivity::KnownPaths] the directories lain owns, which a command's output may name
      # @raise [ArgumentError] on a nil ledger or queue
      def initialize(ledger:, queue:, identity:, journal: Channel::Null.instance, related: Unrelated,
                     secrets: ::Lain::Sensitivity::Secrets::Source::DEFAULT, file_facts: FileFacts::LIVE,
                     known_paths: ::Lain::Sensitivity::KnownPaths::NONE)
        # A missing KEYWORD is Ruby's error; a nil VALUE is not, and nil is
        # exactly what `Switchboard#approvals` carries in an unattended run -- so
        # without this the argument that "no default means no silent approval"
        # rests on nobody ever passing the value the wiring actually holds.
        raise ArgumentError, "a ledger is required: #{LEDGER_CONTRACT}" unless ledger
        raise ArgumentError, "a queue is required: #{QUEUE_CONTRACT}" unless queue

        @ledger = ledger
        @queue = queue
        @journal = journal
        @related = related
        @secrets = secrets
        @file_facts = file_facts
        @identity = identity
        @known_paths = known_paths
        # Kept apart from the ledger's declines because a row mask is not a ruling: a
        # file masked in a search must still park on its next `read_file`. Two
        # parallel searches can both journal the same mask, the race
        # the ledger accepts for its extra prompt.
        @row_masked = Set.new
        @known_masked = Set.new
        super()
        freeze
      end

      Withheld = Data.define(:session, :path, :key, :scan, :unreleased, :shown)

      # What one masking decision needs to carry, so the collaborators it touches
      # do not become five parameters on every method. `path` is the file, for
      # everything a human or the record reads; `key` is the ledger's.
      class Withheld
        # A known value inside a masked region shares its placeholder, so slots are counted, not finds.
        def found = released + scan.placeholders(unreleased, shown)

        def masks? = unreleased.any? || scan.known?

        # Counts, never bytes -- what {Telemetry::SourceMasked} carries.
        #
        # DERIVED from the snapshot and NOT re-asked of the ledger: `unreleased`
        # is captured BEFORE the park and the ledger is read AFTER it, with a human
        # await in between and {Tools::ReadFile#parallel_safe?} siblings in the
        # same reactor. Measured with two concurrent reads, one approved and one
        # denied, the ledger form reports `released: 1` for the read that masked
        # the region and sent nothing.
        #
        # This record describes ONE read, so the snapshot it acted on is what it
        # must report. The ledger answers "what does the run believe now", and
        # writing that here puts a false entry inside the very count
        # {Telemetry::Carriers::SourceMasked}'s `released <= regions` validator
        # exists to keep honest.
        def released = scan.regions.length - unreleased.length
      end

      # A command's scan rides the env down, so the whole spill {WithholdAutomaticOutput} scans and the head
      # this masks are read with one checksums flag and one set of known values.
      def call(env, &app)
        effect = env.fetch(:effect)
        scan = output_scan(env, effect) if COMMAND_TOOLS.include?(effect.name)
        carried = downstream(scan ? env.merge(output_scan: scan) : env, &app)
        return carried unless SCANNED_TOOLS.any? { _1.include?(effect.name) }

        named_within_words(effect, holding(guarded(carried, effect, scan), carried))
      end

      private

      # Command output is never edited back into a file, so the account name can be hidden inside a longer word
      # here; a file read keeps whole-word matching and only the egress guard aliases it.
      def named_within_words(effect, carried)
        result = carried.fetch(:result)
        return carried unless COMMAND_TOOLS.include?(effect.name) && result.content.is_a?(String)

        aliased = @identity.alias_within_words(result.content)
        aliased.equal?(result.content) ? carried : carried.merge(result: result.with(content: aliased))
      end

      # `Async::Stop` is deliberately NOT rescued: it is not a StandardError, and
      # a stopped requester must keep unwinding. {#settle}'s `ensure` is what
      # makes that safe -- it has already recorded the mask by the time the stop
      # passes through here.
      def guarded(carried, effect, scan)
        result = carried.fetch(:result)
        # A failed command can still quote what it printed.
        return printed(carried, effect, scan.call(result.text)) if COMMAND_TOOLS.include?(effect.name)
        # A failed read carries a message, never file bytes, so there is nothing
        # here to mask and no read to record.
        return carried if result.error?
        return recalled(carried, effect, result) if MEMORY_TOOLS.include?(effect.name)
        return searched(carried, effect, result) if ROW_TOOLS.include?(effect.name)

        adjudicate(carried, effect, result)
      rescue StandardError => e
        # The CLASS only. An exception's message can quote the input that
        # produced it, and the input here is a file full of the bytes this class
        # exists to withhold.
        carried.merge(result: Tool::Result.error(
          "#{effect.name} could not be checked for unreleased secrets (#{e.class}); nothing was returned."
        ))
      end

      # The call order the ledger's contract fixes: detect, ask what is
      # outstanding, adjudicate, and release ONLY on approval -- the unreleased
      # list, never every region, because what the human agreed to send is not a
      # statement about what else the file holds.
      def adjudicate(carried, effect, result)
        path = read_path(carried, effect)
        scan = Scan.new(result.content, checksums: lockfile(carried).call(path), known: read_known(carried))
        # Refused BEFORE the ledger is touched. `outstanding` RECONCILES -- it
        # drops the releases for regions the file no longer holds -- so asking it
        # about a view we are about to refuse would forget releases for regions
        # nobody looked at, and re-prompt for them forever after.
        return unreadable(carried, effect) unless scan.readable?

        withheld = withheld_in(carried, path, ledger_key(effect, path), scan)
        return carried unless withheld.masks?

        why = remembered(withheld) || (:released if released_whole?(withheld))
        return mask(carried, effect, withheld, why) if why

        settle(carried, effect, withheld)
      end

      def printed(carried, effect, input)
        released = named_files(carried, effect).flat_map { @ledger.released(_1) }
        found = input.regions
        masked = output_mask(input, released).scanned(input, found)
        return carried unless masked.fresh.positive? || masked.prior.positive?

        record_printed(effect, masked, found.reject { released.include?(_1.digest) }) if masked.fresh.positive?
        carried.merge(result: Tool::Result.new(content: with_trailer(masked),
                                               is_error: carried.fetch(:result).error?))
      end

      def record_printed(effect, masked, shown)
        record(Telemetry::CommandRedacted) do
          Telemetry::CommandRedacted.new(tool_use_id: effect.tool_use_id, regions: masked.fresh, prior: masked.prior,
                                         arms: ::Lain::Sensitivity::Regions.arms(shown))
        end
        record_over_masked(effect, shown)
      end

      def output_mask(input, released) = ::Lain::Sensitivity::TextMask.new(secrets: input.literals, released:)

      # Built on first use and kept, so the spill and the head share one parse lookup and one read of the secrets.
      # The last text's regions are kept too: when nothing spilled, the withhold scan and the mask read the same
      # text, and the second is answered from the first by content.
      def output_scan(env, effect)
        input = nil
        last = nil
        lambda do |text|
          return last if last && last.text == text

          last = (input ||= output_input(env[:context], effect)).over(text).detecting
        end
      end

      def output_input(context, effect)
        command = Shell::Named.field_of(effect.input, Shell::Named::COMMAND)
        parse = ParsedCommand.carried(command, context) || (Shell::Parse.new.call(command) if command.is_a?(String))
        ::Lain::Sensitivity::ScanInput.of_bash("", parse:, named: ParsedCommand.named_in(effect, context, home: nil),
                                                   policy: @related, secrets: @secrets.for(context),
                                                   known: @known_paths)
      end

      # One record per shape, so the count a projection reads is how many results held one, not how many bytes.
      def record_over_masked(effect, regions)
        regions.filter_map(&:over_masked_by).tally.each do |shape, spans|
          record(Telemetry::OverMasked) { Telemetry::OverMasked.new(tool: effect.name, shape:, spans:) }
        end
      end

      # A body that holds only placeholders is read back with a trailer saying so but is not
      # recorded as masked: nothing in it was lost to this read, so a rewrite stays lossless.
      def recalled(carried, effect, result)
        author, body = result.text.split("\n", 2)
        masked = recalled_body(text_mask(carried), body.to_s)
        return carried unless masked.fresh.positive? || masked.prior.positive?

        record_recalled(carried, effect, masked, body.to_s) if masked.fresh.positive?
        carried.merge(result: Tool::Result.ok("#{author}\n#{with_trailer(masked, MEMORY_TRAILER)}"))
      end

      def record_recalled(carried, effect, masked, body)
        id = effect.input["id"]
        found = ::Lain::Sensitivity::Regions.detect(body)
        (carried.fetch(:context) || Session::Null.instance).record_withheld(Session::Withheld::Source.memory(id))
        record(Telemetry::SourceMasked) do
          Telemetry::SourceMasked.new(tool_use_id: effect.tool_use_id, kind: :memory, key: id, regions: masked.fresh,
                                      arms: ::Lain::Sensitivity::Regions.arms(found))
        end
        record_over_masked(effect, found)
      end

      # A lineage digest is the evidence a clerk is asked to cite, and the
      # entropy detector would take it for a token, so the text around each one
      # is masked and the digest is kept, with one numbering across the pieces.
      def recalled_body(mask, body)
        masked = ::Lain::Sensitivity::Masked
        ordinals = ::Lain::Sensitivity::Regions.numbering_after(body)
        body.split(LINEAGE_DIGEST).each_slice(2).inject(masked.plain("")) do |kept, (piece, digest)|
          kept + mask.mask(piece, ordinals) + masked.plain(digest.to_s)
        end
      end

      def text_mask(carried) = ::Lain::Sensitivity::TextMask.new(secrets: @secrets.for(carried.fetch(:context)))

      def read_known(carried) = @secrets.for_reads(carried.fetch(:context))

      # Every `bash` call passes here, so nothing is stat'd until a release could be shown.
      def named_files(carried, effect)
        return [] if @ledger.empty?

        named = ParsedCommand.named_in(effect, carried.fetch(:context), home: nil)
        named.paths.reject { _1.written || _1.guess }.map(&:resolved).uniq.select { @file_facts.file?(_1) }
      end

      def with_trailer(masked, trailer = OUTPUT_TRAILER)
        text = masked.text
        lead = text.end_with?("\n") ? text : "#{text}\n"
        count = masked.fresh
        lead + format(trailer, count:, noun: count == 1 ? "region was" : "regions were",
                               prior: masked.prior.positive? ? ", #{masked.prior} already redacted" : "")
      end

      # Content this class cannot scan cannot be vouched for, so it is not sent.
      # The alternative -- pass the unscannable blocks through and mask only the
      # ones it understood -- is the fail-open shape {Scan} documents.
      def unreadable(carried, effect)
        carried.merge(result: Tool::Result.error(
          "#{effect.name} returned content this secret boundary cannot scan, so it was withheld."
        ))
      end

      # Ask the ledger what nobody has agreed to send.
      #
      # `complete: true` unconditionally, and that is a claim this class earns
      # rather than assumes: content it could not fully scan is REFUSED above,
      # never scanned in part, and there is no size cap. So a scan that reaches
      # the ledger has by construction seen every byte, which is what makes the
      # reconcile inside `outstanding` sound.
      def withheld_in(carried, path, key, scan)
        Withheld.new(session: session_of(carried), path:, key:, scan:, shown: [],
                     unreleased: @ledger.outstanding(key, scan.regions, complete: true))
      end

      # ABSOLUTE, resolved against the READING WORKER's cwd and never the
      # process's: the ledger is per-run and reaches every child, so it has no
      # cwd of its own and raises on a relative path. This is the same rule
      # {Tools::ReadFile} resolved by, so the ledger, the prompt and the
      # read-set all name one file.
      def read_path(carried, effect)
        Session.normalize_path(effect.input[PATH_INPUT], cwd: session_of(carried).worker_env.cwd)
      end

      def session_of(carried) = carried.fetch(:context) || Session::Null.instance

      def ledger_key(effect, path)
        field = REF_INPUTS[effect.name]
        field ? self.class.ref_key(path, effect.input[field]) : path
      end

      # Judged from the reading worker's base, as the gate judges the same path.
      def lockfile(carried)
        within = ::Lain::Sensitivity::Policy.base_of(carried.fetch(:context))
        ->(path) { @related.checksums?(path, within:) }
      end

      # Already asked about, and not approved. Asking again cannot produce a
      # different answer without a human doing something the model cannot prompt
      # for, and each re-ask costs another full timeout window -- 300 seconds by
      # default -- so a model told to re-read a denied file turns one refusal into
      # an unbounded series of five-minute stalls. A TIMEOUT counts as a decline:
      # nobody answered.
      #
      # Run-scoped and add-only, so the worst it can do is mask something a human
      # would have released. Two sibling fibers can both park for the same digests
      # (the check and the record sit either side of the await), which costs one
      # extra prompt and nothing else.
      def declined?(withheld) = withheld.unreleased.all? { @ledger.declined?(withheld.key, _1) }

      # Why a read is masked without asking, or nil when it must ask.
      def remembered(withheld)
        return :known if withheld.unreleased.empty?
        return :related if @related.related?(withheld.path)
        return :unattended if @queue.equal?(Unqueued)

        (lapsed?(withheld) ? :timed_out : :declined) if declined?(withheld)
      end

      def lapsed?(withheld) = withheld.unreleased.all? { @ledger.lapsed?(withheld.key, _1) }

      # A human's y on the unmask grant row of a command that read this file whole, unchanged since. A ref's blob is
      # keyed apart from the file and is never covered, and a file past the disclosure cap was never digested.
      def released_whole?(withheld)
        digest = Approval::Disclosure::Scanner.whole_digest(withheld.path) if withheld.key == withheld.path
        return false unless digest

        requester = Approval::Parked::Queue.identity_for.name
        @ledger.released_files?([[withheld.path, digest]], requester:)
      end

      # The await is the only place in this class that can be unwound from
      # outside, and the read-set is already wrong when it is.
      #
      # {Tools::ReadFile} recorded a COMPLETE read below this middleware before
      # the park began, and `@masked` is add-only, so if control leaves here
      # without a verdict nothing later repairs it: `read?` stays true,
      # `withheld?` stays false, and `edit_file` is ALLOWED over a file whose
      # secrets the model never saw -- fail-OPEN, in the one direction this exists
      # to prevent, and a Ctrl-C at the prompt is enough to reach it.
      #
      # `ensure`, gated on a DECISION rather than on the call returning, because
      # both halves can be skipped: a surface that raises unwinds `adjudicate`
      # itself, and a requester stopped mid-park raises `Async::Stop`, which no
      # rescue sees. Gating on `settled` alone would miss a duck whose `approved?`
      # raises. Recording the mask up front and retracting it on approval is not
      # available: `@masked` has no removal, by {Session::ReadSet}'s design.
      def settle(carried, effect, withheld)
        outstanding = Approval::Parked::Queue::Outstanding.new(path: withheld.path, regions: withheld.unreleased)
        decided = false
        settled = @queue.adjudicate(effect, carried.fetch(:context), outstanding:)
        approved = settled.approved?
        decided = true
        return release(carried, effect, withheld, settled) if approved

        why = if settled.timed_out? then :timed_out
              elsif settled.postponed? then :postponed
              else :declined
              end
        @ledger.lapse(withheld.key, withheld.unreleased) if why == :timed_out
        mask(carried, effect, withheld, why)
      ensure
        withheld.session.record_withheld(Session::Withheld::Source.file(withheld.path)) unless decided
      end

      # Nothing was withheld, so no mask is recorded. What is journaled is that
      # a secret was sent: the decision record names no file and no count, and a
      # {Telemetry::SourceMasked} would resume the file as masked.
      def release(carried, effect, withheld, settled)
        @ledger.release(withheld.key, withheld.unreleased, authority: settled.authority)
        record(Telemetry::ReadReleased) do
          Telemetry::ReadReleased.new(tool_use_id: effect.tool_use_id, path: Landing.real(withheld.path),
                                      regions: withheld.unreleased.length, requester: settled.requester,
                                      surface: settled.surface)
        end
        known = withheld.with(unreleased: [], shown: withheld.unreleased)
        return carried if known.scan.placeholders([], known.shown).zero?

        mask(carried, effect, known, :known)
      end

      # Journaled on a STATE TRANSITION, not on a call -- {Session#record_read}'s
      # rule, which this has to match or break. A redaction line per read would
      # mean an unmasked file journals once over ten iterations and a masked one
      # ten times, so the record would be noisiest exactly where the loop is most
      # likely. The ledger already holds "these digests at this path have been
      # ruled on", which IS the transition, so the check goes BEFORE it is added to.
      def mask(carried, effect, withheld, why)
        withheld.session.record_withheld(Session::Withheld::Source.file(withheld.path))
        if transition?(withheld)
          record(Telemetry::SourceMasked) { redaction(effect, withheld) }
          record_over_masked(effect, withheld.unreleased)
        end
        @ledger.decline(withheld.key, withheld.unreleased) unless UNRULED.include?(why)
        carried.merge(result: masked_read(withheld, why))
      end

      def masked_read(withheld, why)
        scan = withheld.scan
        held = [withheld.unreleased, withheld.shown]
        Tool::Result.ok(Trailer.append(scan.mask(*held), scan.placeholders(*held), why))
      end

      # A known value is never ruled on, so the ledger cannot say whether its mask is news.
      def transition?(withheld)
        withheld.unreleased.empty? ? @known_masked.add?(withheld.key) : !declined?(withheld)
      end

      # `complete: false`, because a row is a partial view: a complete reconcile
      # would drop the releases for every region the rows do not show.
      def searched(carried, effect, result)
        rows = rows_in(carried, effect, result.content)
        found = rows.regions
        unreleased = found.to_h { |path, regions| [path, @ledger.outstanding(path, regions, complete: false)] }
        known = rows.known_rows
        return carried if unreleased.values.all?(&:empty?) && known.empty?

        masked = rows.mask(unreleased)
        record_row_masks(effect, found, unreleased)
        record_known_rows(effect, found, masked.slots.select { |path, _| unreleased.fetch(path, []).empty? })
        carried.merge(result: Tool::Result.ok(masked.text))
      end

      # A file whose rows only a known value masks: its found regions were all released, so it
      # counts as many regions as those plus the placeholders its rows hold, as {Withheld#found}
      # does. Keyed apart from the digests, once per file, as {#record_row_masks} is.
      def record_known_rows(effect, found, slots)
        slots.reject { |path, _| @row_masked.include?([path, :known]) }.each do |path, count|
          shown = found.fetch(path, []).length
          record(Telemetry::SearchRedacted) do
            Telemetry::SearchRedacted.new(tool_use_id: effect.tool_use_id, path: Landing.real(path),
                                          regions: shown + count,
                                          released: shown,
                                          arms: ::Lain::Sensitivity::Regions.arms(found.fetch(path, [])))
          end
          @row_masked << [path, :known]
        end
      end

      def rows_in(carried, effect, content)
        cwd = session_of(carried).worker_env.cwd
        Rows.new(content, base: Session.normalize_path(effect.input[PATH_INPUT], cwd:), cwd:, facts: @file_facts,
                          lockfile: lockfile(carried), known: read_known(carried))
      end

      # {#mask}'s state-transition rule, over a set of its own so that nothing
      # here reads as a ruling to the next `read_file`. A {Telemetry::SearchRedacted},
      # never a {Telemetry::SourceMasked}, so a resume does not fold it into a mask.
      def record_row_masks(effect, found, unreleased)
        unreleased.reject { |path, held| row_masked?(path, held) }.each do |path, held|
          record(Telemetry::SearchRedacted) do
            Telemetry::SearchRedacted.new(tool_use_id: effect.tool_use_id, path: Landing.real(path),
                                          regions: found[path].length,
                                          released: found[path].length - held.length,
                                          arms: ::Lain::Sensitivity::Regions.arms(found[path]))
          end
          record_over_masked(effect, held)
          held.each { @row_masked << [path, _1.digest] }
        end
      end

      def row_masked?(path, held)
        held.all? { |region| @row_masked.include?([path, region.digest]) || @ledger.declined?(path, region) }
      end

      def redaction(effect, withheld)
        Telemetry::SourceMasked.new(tool_use_id: effect.tool_use_id, kind: :file, key: Landing.real(withheld.path),
                                    regions: withheld.found, released: withheld.released,
                                    arms: ::Lain::Sensitivity::Regions.arms(withheld.scan.regions))
      end

      # Evidence about a turn must never be able to COST the turn: the mask has
      # already happened, so a closed Journal or a full disk must not convert a
      # correctly-masked read into the error result {#guarded}'s rescue produces.
      #
      # It is not silent either: a lost release is a secret sent with no record
      # of it, so the failure degrades into the Journal's own `journal_error`
      # shape, naming the record it stood in for, as {Approval::Parked::Queue} does. A
      # lost mask costs a resumed session the knowledge that the path was masked,
      # since {SessionRecord::Replay} reads this record; the LIVE
      # session still knows.
      #
      # The entry is built in the block, so a record whose own construction
      # raises degrades here too rather than escaping past this rescue. `kind`
      # names it, because a raise mid-construction leaves no instance to name.
      def record(kind)
        @journal << yield
      rescue StandardError => e
        degrade(kind, e)
      end

      # When even the degraded write fails there is nowhere left to say so.
      def degrade(kind, error)
        @journal << { "type" => "journal_error", "error" => "#{error.class}: #{error.message}",
                      "entry_class" => kind.name }
      rescue StandardError
        nil
      end

      # The detector's view of one {Tool::Result}'s content, and the masked
      # rendering of it.
      #
      # `content` is a String or an Array of provider content blocks, so "the
      # file's bytes" is not one thing, and the difference is decided here rather
      # than papered over with a `to_s` that would corrupt a legitimate result. A
      # String IS the whole file. An Array is a partial view: its text blocks are
      # readable and everything else -- an image, a document -- is bytes this
      # detector structurally cannot see.
      #
      # `read_file` returns a String today, so the Array arm is unexercised in
      # production. It is here because the arm that guesses ships a corrupted
      # result the first time a tool returns blocks. An earlier edition guessed
      # wrong: a text block spelled any way it did not recognise (a Symbol `:text`
      # key, a bare String element, text nested a level down) produced no regions,
      # and a result with no regions takes the early return -- so the bytes went to
      # the model unmasked with nobody asked. Fail-open, in the class whose whole
      # purpose is the opposite.
      #
      # So {#readable?} is the question now, and an Array carrying anything this
      # cannot read is REFUSED. Deliberately loud and deliberately inconvenient:
      # whoever first makes a guarded tool return image or document blocks has to
      # decide what masking means for them, which is not a decision this class may
      # make silently on their behalf.
      class Scan
        # A piece of scannable text, and the key it has to be written back under.
        # `key` is nil when the block IS the String, so there is nothing to merge
        # into.
        Piece = Data.define(:text, :key)

        # @param content [String, Array] a tool result's content
        # @param checksums [Boolean] as on {Sensitivity::Regions.detect}
        # @param known [Array<String>] values masked wherever they recur, except where one
        #   overlaps a region shown by {#mask}
        # @param paths [Sensitivity::KnownPaths] as on {Sensitivity::Regions.detect}
        def initialize(content, checksums: false, known: [], paths: ::Lain::Sensitivity::KnownPaths::NONE)
          @content = content
          @pieces = content.is_a?(String) ? [Piece.new(text: content, key: nil)] : content.map { piece_of(_1) }
          @detected = @pieces.map do |piece|
            piece && ::Lain::Sensitivity::Regions.detect(piece.text, checksums:, known: paths)
          end
          @known = @pieces.map { |piece| piece ? ::Lain::Sensitivity::Regions.recurrences(piece.text, known) : [] }
          freeze
        end

        # Whether every piece of this content is text this could scan. False means
        # the result must not be sent at all: there is no "scan the part I
        # understood and forward the rest", because the rest is what would carry
        # the secret out.
        #
        # It replaced a `complete?` that answered the ledger's narrower "did I see
        # the whole file?" and then let an incomplete scan through anyway. Once an
        # unreadable result is refused outright the two questions collapse into
        # this one, and the ledger is always told `complete: true`, truthfully.
        def readable? = @pieces.all?

        # @return [Array<Sensitivity::Regions::Region>] every region found, in
        #   reading order
        def regions = @detected.compact.flatten

        # Whether a known value recurs anywhere, so the content masks with nothing unreleased.
        def known? = @known.any?(&:any?)

        # @param unreleased [Array<#digest>] the regions to withhold
        # @param shown [Array<#digest>] the regions a human released in this read, inside which a known value shows
        # @return [String, Array] content shaped exactly as it arrived
        def mask(unreleased, shown = [])
          # An Enumerator rather than a counter variable, so the ordinals stay
          # consecutive ACROSS pieces without a mutable local threaded through
          # two methods.
          ordinals = (1..).each
          rebuild(@pieces.zip(spans(unreleased, shown)).map do |piece, held|
            piece && redact(piece.text, held, ordinals)
          end)
        end

        # @param unreleased [Array<#digest>] the regions to withhold
        # @param shown [Array<#digest>] as on {#mask}
        # @return [Integer] how many placeholders {#mask} renders for them
        def placeholders(unreleased, shown = []) = spans(unreleased, shown).compact.sum { _1.list.length }

        private

        # The human was shown that region disclosed and chose to send it, so a
        # known value overlapping it goes too: a single-line value whole, since a
        # history literal is the whole assigned value and wider than the region,
        # and a multi-line one only on the lines the region overlaps. Anywhere
        # else it did not.
        def spans(unreleased, shown)
          withheld = unreleased.to_set(&:digest)
          released = shown.to_set(&:digest)
          @pieces.zip(@detected, @known).map do |piece, found, known|
            found && ::Lain::Sensitivity::Spans.of(found.select { withheld.include?(_1.digest) } +
                                                   unshown(piece.text, known,
                                                           found.select { released.include?(_1.digest) }))
          end
        end

        # A multi-line value is judged a line at a time, so a release of 1 line's region shows no other line.
        def unshown(text, known, released)
          return known if released.empty?

          known.flat_map { by_line(text, _1) }
               .reject { |span| released.any? { _1.start < span.finish && span.start < _1.start + _1.length } }
        end

        def by_line(text, span)
          lines = text.b.byteslice(span.start, span.length).split(/(?<=\n)/)
          starts = lines.inject([span.start]) { |at, line| [*at, at.last + line.bytesize] }
          lines.zip(starts).map { |line, start| ::Lain::Sensitivity::Spans::Span.new(start:, length: line.bytesize) }
        end

        # Every spelling of "this block is text", and nil for anything else. A
        # bare String element and a Symbol `:text` key are both text and were both
        # silently unscanned before; nil now refuses the result rather than
        # letting it through unmasked.
        #
        # The KEY is carried, not just the text, because writing the masked text
        # back under a hardcoded `"text"` beside an existing `:text` leaves the
        # original -- the secret survives in the same Hash, one key over.
        def piece_of(block)
          return Piece.new(text: block, key: nil) if block.is_a?(String)
          return nil unless block.is_a?(Hash)

          key = [TEXT, TEXT.to_sym].find { block[_1].is_a?(String) }
          Piece.new(text: block[key], key:) if key
        end

        # The masked rendering is {Sensitivity::Masking}'s, and this class owns
        # only the piece bookkeeping around it: {Survey::Projection} withholds
        # regions too, and two walks over the same byte offsets is how the read
        # path and a survey would drift on what a masked file looks like.
        # `ordinals` is threaded through so the numbering stays consecutive ACROSS
        # the pieces of one result.
        def redact(piece, hidden, ordinals) = ::Lain::Sensitivity::Masking.render(piece, hidden, ordinals:)

        # Written back under the key it was READ from, never a hardcoded one --
        # see {#piece_of}. A nil key means the element WAS the String, so the
        # masked text replaces it outright.
        def rebuild(rendered)
          return rendered.first if @content.is_a?(String)

          @content.zip(rendered, @pieces).map do |block, text, piece|
            next_block(block, text, piece&.key)
          end
        end

        def next_block(block, text, key)
          return block unless text
          return text if key.nil?

          block.merge(key => text)
        end
      end

      # What a masked read tells the model: the file is readable, so a refusal is not
      # a missing file, and the human is the one who can lift it.
      module Trailer
        ASK = "Tell the user which file you need unmasked."
        REASONS = {
          declined: "the release was declined. #{ASK}",
          timed_out: "the release timed out; the release waits for a human, and a human may still release it. #{ASK}",
          postponed: "the human postponed the release; the release waits for a human. #{ASK}",
          related: "the file lies under a related directory, so its regions are never released.",
          known: "it holds a value lain keeps as a secret, which no release shows.",
          unattended: "no human is attached to this run to release it.",
          released: "a human let commands read this file with its secrets masked, which releases none of them."
        }.freeze

        # @param content [String, Array] the masked result, shaped as it arrived
        # @param count [Integer] regions withheld
        # @param why [Symbol] a key of {REASONS}
        def self.append(content, count, why)
          text = line(count, why)
          content.is_a?(String) ? "#{content}\n#{text}" : [*content, { "type" => "text", "text" => text }]
        end

        def self.line(count, why)
          "#{placeholders(count)}. The file is readable; #{REASONS.fetch(why)}"
        end

        def self.placeholders(count)
          return "1 region is masked as <redacted:1>" if count == 1

          "#{count} regions are masked as <redacted:1> to <redacted:#{count}>"
        end

        private_class_method :line, :placeholders
      end

      # A directory target labels a row relative to the walked root and a file
      # target with the model's own spelling, so a row's file is its label
      # resolved against the root or the worker's cwd: the key `read_file` uses.
      class Rows
        TRAILER = "%<count>d %<noun>s masked%<prior>s: read_file on a file may ask for the release of its regions. " \
                  "A multi-line secret lain does not already hold, such as a PEM body, cannot be detected " \
                  "one line at a time and is not masked here."

        Row = Data.define(:prefix, :text, :path, :regions)
        NO_LOCKFILE = ->(_path) { false }

        # A region masks where it was found. Its bytes can recur in the row: an
        # ast_search capture quotes the matched value, escaped as `inspect`
        # escapes it, and a key-only shape is not found again there because the
        # capture does not repeat the key. Only a value of substance is sought
        # again, since a short one recurs in ordinary words and the placeholders
        # would spell it back out.
        class Row
          # @return [Array(String, Integer)] the row as sent, and how many placeholders it holds
          def masked(unreleased, ordinals, seek)
            spans = spans(unreleased, seek)
            [prefix + ::Lain::Sensitivity::Masking.render(text, spans, ordinals:), spans.count]
          end

          # @param seek [#call] `(text, values) -> values` the row holds a spelling of
          # @return [Boolean] whether a known value recurs in the row
          def known?(seek) = recurring(seek, []).any?

          private

          def spans(unreleased, seek)
            withheld = unreleased.to_set(&:digest)
            found = regions.select { withheld.include?(_1.digest) }
            ::Lain::Sensitivity::Spans.of(found + recurring(seek, unreleased.map(&:bytes)))
          end

          # Only a row that holds a spelling of some value pays for the placeholder scan.
          def recurring(seek, own)
            values = seek.call(text, own)
            values.empty? ? [] : ::Lain::Sensitivity::Regions.recurrences(text, values)
          end
        end

        Line = Data.define(:text)

        # A cap or skip trailer names no file, so there is nothing in it to key.
        class Line
          def path = nil

          def masked(_unreleased, _ordinals, _seek) = [text, 0]
        end

        # @param content [String] the tool's rows, newline-joined
        # @param base [String] the search target, resolved
        # @param cwd [String] the worker's cwd, against which a file target's label resolves
        # @param facts [FileFacts::Live, FileFacts::Recorded] what says whether a path is a directory or a file
        # @param lockfile [#call] whether a row's file is a lockfile, scanned as `read_file` scans it
        # @param known [Array<String>] values masked wherever they recur; a row is never released
        def initialize(content, base:, cwd:, facts: FileFacts::LIVE, lockfile: NO_LOCKFILE, known: [])
          @facts = facts
          @known = known
          @known_seek = seeker([])
          @directory = facts.directory?(base)
          @anchor = @directory ? base : cwd
          @base = base
          @text = content
          # One landing judged per file, however many of its rows matched.
          known = Hash.new { |judged, path| judged[path] = lockfile.call(path) }
          @rows = content.split("\n", -1).map { row_of(_1, known) }
          freeze
        end

        # @return [Hash{String => Array<Sensitivity::Regions::Region>}] every region per file, in row order
        def regions = matches.group_by(&:path).transform_values { |rows| rows.flat_map(&:regions) }

        # @return [Hash{String => Integer}] per file, how many rows a known value recurs in
        def known_rows = matches.select { _1.known?(@known_seek) }.map(&:path).tally

        Masked = Data.define(:text, :slots)

        # @param unreleased [Hash{String => Array<#digest>}] the regions to withhold, per file
        # @return [Masked] the rows with those regions masked and the trailer saying so, and per
        #   file how many placeholders its rows hold
        def mask(unreleased)
          ordinals = ::Lain::Sensitivity::Regions.numbering_after(@text)
          held = unreleased.values.flatten.map(&:bytes)
          seek = held.empty? ? @known_seek : seeker(held)
          rendered = @rows.map { [_1.path, *_1.masked(unreleased.fetch(_1.path, []), ordinals, seek)] }
          masked = rendered.count { |(_, _, placeholders)| placeholders.positive? }
          Masked.new(text: [*rendered.map { _1[1] }, trailer(masked)].join("\n"), slots: slots_of(rendered))
        end

        private

        def matches = @rows.grep(Row)

        def slots_of(rendered)
          rendered.select { |path, _, count| path && count.positive? }
                  .each_with_object(Hash.new(0)) { |(path, _, count), slots| slots[path] += count }
        end

        # The values' spellings are built once, so a row holding none skips the per-row search.
        def seeker(bytes)
          union = ::Lain::Sensitivity::TextMask::Union.new((bytes + @known).uniq)
          lambda do |text, own|
            present = union.in(text)
            (own + @known).select { present.include?(_1) }
          end
        end

        def trailer(masked)
          prior = ::Lain::Sensitivity::Regions.placeholders(@text)
          format(TRAILER, count: masked, noun: masked == 1 ? "row was" : "rows were",
                          prior: prior.positive? ? ", #{prior} already redacted" : "")
        end

        # A row whose file cannot be found keys on its first reading, so it still masks.
        def row_of(text, lockfile)
          fields = text.split(Middleware::WithholdSecretPaths::Matches::SEPARATOR, -1)
          labels = Middleware::WithholdSecretPaths::MATCHES.paths_in(text)
          return Line.new(text:) if labels.empty?

          label = labels.find { file?(resolved(_1)) } || labels.first
          at = label.count(Middleware::WithholdSecretPaths::Matches::SEPARATOR) + 2
          text = fields.drop(at).join(":")
          path = resolved(label)
          Row.new(prefix: "#{fields.take(at).join(":")}:", text:, path:,
                  regions: Scan.new(text, checksums: lockfile[path]).regions)
        end

        def resolved(label) = Session.normalize_path(label, cwd: @anchor)

        def file?(path) = @directory ? @facts.file?(path) : path == @base
      end
    end
  end
end
