# frozen_string_literal: true

require "time"

module Lain
  module Epic
    # The morning review's domain: what a {Gate::Policy::Deferred} refused and
    # parked, or a human held, read from the project's session journals and
    # decided by journaling a terminal decision. Every surface that signs a gate
    # off goes through here, so `lain epic approve` and the phone journal the same
    # records.
    #
    # == Draining is journaling
    #
    # {SignoffQueue} is a FOLD, not a file: an artifact is parked exactly when a
    # `deferred` decision has no LATER terminal one for the same
    # `(artifact_digest, epic_slug, stage)`. So `approve`/`deny` APPEND a terminal
    # {GateDecision} rather than mutating a queue, and two readers of the same
    # journals agree by construction.
    #
    # == A failed rebuild ABORTS
    #
    # {SignoffQueue.from_journal} raises on a record it cannot read whole,
    # {Journal::SessionJournals} on a torn line a sign-off could rest on, and
    # NOTHING here rescues either. Only the listing reads past a torn line, and it
    # counts what it could not read so its surface can say so. An empty queue on
    # failure is maximally fail-open: an empty queue reads as drained, drained
    # opens the next stage, and the stage opens over work nobody signed off.
    #
    # ONE command per instance: the fold is memoized, so an instance reused after
    # its own `approve` would answer from the review it read before that decision
    # landed.
    class SignoffDesk
      # `approve`/`deny` named an address nothing is waiting on. Loud, and it
      # lists what IS parked: the digest is 71 characters, so what a reader needs
      # is the near-miss beside what they typed.
      class UnknownDigest < Error; end

      # Held apart from {UnknownDigest}: that one says "you named the wrong
      # thing", this one says "the record is damaged", and the remedies are
      # nothing alike. The fold's own refusal, so a damaged record reads the
      # same whether the fold or this desk found it.
      UnreadableRecord = SignoffQueue::UnreadableRecord

      # An approved issue plan puts its issue in flight, and an issue's status
      # is folded from the epic's own document -- so with no document where
      # this process resolves it, the approval refuses before anything lands,
      # naming the document and the path it looked at.
      class MissingEpicDocument < Error; end

      # `answered_by` names WHO decided; `policy` names HOW the verdict was
      # reached ({SignoffQueue::SIGNOFF_POLICY}) -- independent axes
      # ({GateDecision}'s contract), both known here without asking.
      HUMAN = "human"

      # {Gate::Adjudicator::GateEvidence}'s discriminator. A literal because
      # that class ships no constant for it; a spec pins this string against a
      # real record's `#journal_type`, so the two cannot drift.
      EVIDENCE_TYPE = "gate_evidence"

      PARKED_TYPE = "park"
      TESTS_TYPE = "tests_ran"

      DEFAULT_CLOCK = -> { Time.now.utc }

      # What the listing read: its rows, and what it understood of the journals,
      # so an empty listing can be checked rather than trusted.
      #
      # @!attribute [r] rows
      #   @return [Array<Row>] ordered reviewable-first
      # @!attribute [r] dirs
      #   @return [Array<String>] the directories it folded
      Listing = Data.define(:rows, :files, :lines, :records, :unreadable, :misfiled, :dirs)

      # What `approve` or `deny` journaled.
      #
      # @!attribute [r] decisions
      #   @return [Array<GateDecision>] one terminal decision per partition, in stage order
      # @!attribute [r] advances
      #   @return [Array<String>] one line per advancing approval, saying what moved
      Drained = Data.define(:decisions, :advances)

      # The one answer to "did a person decide this": the desk's surface, and the phone's, which names its
      # device after a colon. Ctrl-C, a silent window, the end of input and the judges each journal a name
      # of their own.
      #
      # @param answered_by [#to_s, nil] a decision's surface
      # @return [Boolean]
      def self.human?(answered_by)
        phone = Approval::RemoteSurface::SURFACE
        [HUMAN, phone].include?(answered_by.to_s) || answered_by.to_s.start_with?("#{phone}:")
      end

      # @param paths [Paths] resolves the filing directory, both for reading every
      #   journal and for the file a drain decision is appended to
      # @param root [String] the project root, where a chat files its journal
      # @param config [Config, nil] says where the epics live; nil loads the root's
      #   own when an approval first needs it
      # @param clock [#call] returns "now" as a Time; injected so the wait a
      #   sign-off records is a function of the journal rather than of when the
      #   command ran
      # @param standing [#stage, #progress, nil] answers where an epic stands,
      #   asked only when an approval advances its epic; nil builds the root's
      #   {Standing} at that moment
      def initialize(paths:, root:, config: nil, clock: DEFAULT_CLOCK, standing: nil)
        @paths = paths
        @root = root
        @config = config
        @clock = clock
        @standing = standing
      end

      # @param slug [String, nil] narrow to one epic; every epic when omitted
      # @return [Listing] the parked items, read past a torn line and counting it
      def listing(slug: nil)
        read = walk(Journal::SessionJournals::Tolerate)
        rows = Review.new(read.to_a, now: @clock.call).rows(slug).freeze
        Listing.new(rows:, **read.tally.to_h, dirs:)
      end

      # @param digest [String] the artifact address to sign off
      # @param reason [String, nil] the human's rationale, journaled verbatim
      # @param answered_by [String] the surface the human answered on
      # @param surface [String, nil] that surface's family, such as `remote` for `remote:pixel`
      # @return [Drained]
      # @raise [UnknownDigest] naming the digest and listing the parked ones
      def approve(digest, reason: nil, answered_by: HUMAN, surface: nil)
        drain(digest, Approval::Verdict::Approve.new(note: reason), answered_by, surface)
      end

      # A denial is terminal too: a refused artifact awaits nobody's sign-off
      # either, so it drains the partition exactly as an approval does.
      # @see #approve
      def deny(digest, reason: nil, answered_by: HUMAN, surface: nil)
        drain(digest, Approval::Verdict::Deny.new(note: reason), answered_by, surface)
      end

      # Read afresh from the journals on each call, unlike the memoized fold the verbs use.
      #
      # @return [Array<HeldGates::Gate>] every gate a human holds in this project's filing journals
      def held_gates = HeldGates.over(walk(Journal::SessionJournals::Tolerate)).held

      private

      attr_reader :root

      def dirs = @dirs ||= [@paths.filing_dir(root:)].freeze
      def review = @review ||= Review.new(journals.to_a, now: @clock.call)

      # The journal-discovery contract lives in {Journal::SessionJournals}, so this
      # desk and `lain epic status` cannot drift about which files they read or in
      # what order. This class contributes only its record types, which also
      # bounds the materialization that ordering forces.
      def journals = @journals ||= walk(Journal::SessionJournals::Refuse)

      # A decision refuses over a torn line; the listing alone tolerates one. The
      # listing's read is its own and never cached, so its tolerance cannot reach
      # the {#review} the deciding verbs read.
      def walk(damage)
        types = [SignoffQueue::JOURNAL_TYPE, EVIDENCE_TYPE, PARKED_TYPE, TESTS_TYPE]
        Journal::SessionJournals.new(dirs:, types:, damage:)
      end

      def drain(digest, verdict, answered_by, surface)
        digest = digest.to_s
        rows = review.find(digest)
        raise UnknownDigest, unknown_message(digest, approved: verdict.approved?) if rows.empty?

        decisions = in_stage_order(rows).map { |row| row.terminal(verdict, answered_by:, surface:) }
        advances = Advances.new(decisions) { standing }
        ensure_open!(decisions) if verdict.approved?
        Drained.new(decisions: decisions.freeze, advances: append(decisions, advances).freeze)
      end

      # Stable within a stage, so two issues' plans keep the fold's order.
      def in_stage_order(rows) = rows.sort_by.with_index { |row, at| [row.stage_index, at] }

      # A sign-off advances its epic as a verdict does, so it meets the same
      # boundary. Each approval is folded in before the next is checked: one
      # digest parked at research and at epic_plan opens epic_plan only over
      # the research approval this same drain journals.
      def ensure_open!(decisions)
        queue = SignoffQueue.from_journal(journals.to_a)
        boundary = Gate::Policy::Boundary.new(queue, Digests.new(config:, paths: @paths, root:))
        decisions.each do |decision|
          boundary.ensure_open!(decision.stage, epic_slug: decision.epic_slug, issue_id: decision.issue_id)
          queue.apply(decision.to_journal)
        end
      end

      def standing = @standing ||= Standing.new(paths: @paths, root:, config:)

      def config = @config ||= Config.load(root:, paths: @paths)

      # {Journal.open} creates a fresh file under the root's session directory, deliberately:
      # the fold reads every file there, so a decision journaled from a one-shot
      # command lands in the same truth the next fold sees. The decisions go first,
      # and whatever they advance after them, as a verdict writes them.
      def append(decisions, advances)
        journal = Journal.open(paths: @paths, root:)
        begin
          decisions.each { |decision| journal.record(decision) }
          advances.write(journal)
        ensure
          journal.close
        end
      end

      # `review.rows(nil)` widens to every epic: the near-miss beside what was
      # typed is the point of this message. That is also why a SLUG argument gets
      # a different sentence -- "no parked sign-off for alpha" beside a row
      # naming alpha reads as the fold missing a match it plainly has, when in
      # fact `approve`/`deny` key on `artifact_digest` and a slug could never
      # match. {#digest_shaped?} tells the two kinds of miss apart.
      def unknown_message(digest, approved:)
        parked = review.rows(nil)
        headline = digest_shaped?(digest) ? "no parked sign-off for #{digest.inspect}" : kind_hint(digest, approved:)
        return "#{headline} -- nothing is parked for sign-off" if parked.empty?

        "#{headline} -- parked right now:\n#{parked.map { |row| "  #{row.address}" }.join("\n")}"
      end

      # Judged by {Canonical::DIGEST_ALGORITHM}, the one place the scheme is
      # named, rather than by a length or hex check that a genuinely
      # wrong-but-well-typed digest could still fail.
      def digest_shaped?(digest) = digest.start_with?("#{Canonical::DIGEST_ALGORITHM}:")

      def kind_hint(digest, approved:)
        "#{approved ? "approve" : "deny"} names a parked artifact by digest, not #{digest.inspect}"
      end

      # One parked item joined to the two records that explain it: the deferral
      # that parked it and the spike evidence behind it. `spiked` is whether a
      # spike ran at all, because an empty evidence cell means something else
      # when no policy ever asked for one.
      Row = Data.define(:item, :parked_at, :waited, :reason, :question, :spiked, :tests, :held) do
        # There is a spike to read, so this one can be decided now. An item
        # parked with no evidence has nothing for a human to weigh yet, so it
        # sorts behind -- what "ready-to-review first" means here.
        def reviewable? = !item.evidence_digest.nil?

        # Reviewable first, then pipeline order (an earlier stage's partition
        # BLOCKS the later ones, so draining it unblocks the most work), then
        # oldest first. An unrecognized stage sorts last rather than raising: it
        # is read perfectly and merely has no place in the pipeline, so refusing
        # to ORDER it is no reason to hide every other item.
        def order_key = [reviewable? ? 0 : 1, stage_index, parked_at]

        def address = "#{item.artifact_digest}  (#{item.partition})"

        def terminal(verdict, answered_by:, surface:)
          GateDecision.new(artifact_digest: item.artifact_digest, epic_slug: item.epic_slug, stage: item.stage,
                           verdict:, answered_by:, policy: SignoffQueue::SIGNOFF_POLICY, latency: waited,
                           evidence_digest: item.evidence_digest, issue_id: item.issue_id,
                           criteria_digest: item.criteria_digest, surface:)
        end

        def stage_index = STAGES.index(item.stage) || STAGES.size
      end

      # What a drain advances, by {Advance}'s rule, so a sign-off here moves the
      # epic exactly as a verdict would: the epic driver launches only issues in
      # flight, and `lain epic status` reads the last stage started, so an
      # approval that moved neither would never be acted on. Where each epic
      # stands is read BEFORE anything is journaled, so a fold that refuses
      # refuses before the sign-off lands.
      class Advances
        # Yields once, for where the epics stand, and only when an approval moves
        # something -- so a drain that moves nothing never resolves a project.
        #
        # @raise [MissingEpicDocument] when an approved plan's epic has no
        #   document where this process resolves it
        def initialize(decisions)
          advances = decisions.select(&:approved?).map { |decision| [decision, advance(decision)] }
          moving = advances.select { |_decision, advance| advance.moves? }
          @ready = moving.empty? ? [] : read(moving, yield)
        end

        # @return [Array<String>] one line per advancing approval, saying what moved
        def write(journal) = @ready.map { |ready| ready.call(journal) }

        private

        def advance(decision)
          Advance.new(epic_slug: decision.epic_slug, stage: decision.stage, issue_id: decision.issue_id)
        end

        def read(moving, standing)
          moving.map do |decision, advance|
            advance.read(standing)
          rescue Home::MissingArtifact => e
            raise MissingEpicDocument, missing_message(decision, e)
          end
        end

        def missing_message(decision, cause)
          "cannot approve the #{decision.stage} for issue #{decision.issue_id.inspect} of epic " \
            "#{decision.epic_slug.inspect}: putting the issue in flight reads its status from the epic's document, " \
            "and there is #{cause.message} -- nothing was journaled"
        end
      end

      # The fold, joined. Held apart from the desk because rebuilding the review
      # is a separate responsibility from the decisions taken over it.
      class Review
        # The latest record of one type per key. Records arrive as the raw hashes the fold reads,
        # because the row builders index them by field name.
        class LatestBy < Journal::Projection
          def self.unit = new({})

          def step(record)
            admits?(record) ? self.class.new(state.merge(key_of(record) => record)) : self
          end

          private

          def admits?(record) = record["type"].to_s == self.class::TYPE

          def key_of(record)
            [record["artifact_digest"].to_s, record["epic_slug"].to_s, record["stage"].to_s]
          end
        end

        # Last write wins: an artifact deferred twice is one thing to sign off,
        # and the most recent attempt carries the hesitation a reader wants.
        class Deferrals < LatestBy
          TYPE = SignoffQueue::JOURNAL_TYPE
          DEFERRED = GateDecision::WORDS.fetch(GateDecision::Deferred)

          private

          def admits?(record) = super && record["verdict"] == DEFERRED
        end

        # A hold is answered by the next decision, so its newest record is what dates it.
        class Holds < LatestBy
          TYPE = SignoffQueue::JOURNAL_TYPE
          HELD = GateDecision::WORDS.fetch(Approval::Verdict::Hold)

          private

          def admits?(record) = super && record["verdict"] == HELD
        end

        # Only a deferred gate's wait: a live gate's is closed by its own decision.
        class Parks < LatestBy
          TYPE = PARKED_TYPE

          private

          def admits?(record) = super && record["kind"] == "gate" && record["deferred"] == true

          def key_of(record) = record.fetch("subject").values_at("ref", "epic_slug", "stage").map(&:to_s)
        end

        # A live gate's own wait, the only record of its question once a timeout holds it.
        class LiveWaits < LatestBy
          TYPE = PARKED_TYPE

          private

          def admits?(record) = super && record["kind"] == "gate" && record["deferred"] != true

          def key_of(record) = record.fetch("subject").values_at("ref", "epic_slug", "stage").map(&:to_s)
        end

        class Evidence < LatestBy
          TYPE = EVIDENCE_TYPE
        end

        # Keyed by the issue and the commit the tests ran at, as a parked row finds them.
        class TestRuns < LatestBy
          TYPE = TESTS_TYPE

          private

          def key_of(record) = [record["issue_id"].to_s, record["sha"].to_s]
        end

        private_constant :LatestBy, :Deferrals, :Holds, :Parks, :LiveWaits, :Evidence, :TestRuns

        def initialize(records, now:)
          @now = now
          # Materialized once: the queue fold and the record maps both read it, and a lazy source walks per reader.
          records = records.to_a
          # NO rescue, here or anywhere below it. See {SignoffDesk}'s class comment.
          @queue = SignoffQueue.from_journal(records)
          @signoff = Signoff.from_journal(records)
          @maps = Journal::Projections.of(deferrals: Deferrals.unit, holds: Holds.unit, parks: Parks.unit,
                                          live_waits: LiveWaits.unit, test_runs: TestRuns.unit,
                                          evidence: Evidence.unit)
                                      .over(Journal.records(records))
        end

        # @param slug [String, nil]
        # @return [Array<Row>] ordered reviewable-first
        def rows(slug = nil)
          wanted = slug.to_s
          ordered = built.sort_by(&:order_key)
          wanted.empty? ? ordered : ordered.select { |row| row.item.epic_slug == wanted }
        end

        # Plural because one artifact CAN be parked in two partitions (the same
        # bytes gated at two stages), and signing off "the digest" means signing
        # off each place it waits -- which the confirmation names one by one, so
        # nothing is drained silently.
        def find(digest) = built.select { |row| row.item.artifact_digest == digest }

        private

        def built
          @built ||= [*@queue.map { |item| row_for(item, deferrals, held: false) },
                      *@signoff.held_items.map { |item| row_for(item, holds, held: true) }]
        end

        def row_for(item, records, held:)
          deferral = records.fetch(address(item)) { raise UnreadableRecord, orphan_message(item) }
          parked_at = parked_at(deferral, item)
          Row.new(item:, parked_at:, waited: waited(parked_at, item), reason: deferral["reason"],
                  question: question_of(item, held:), spiked: evidence.key?(address(item)),
                  tests: tests_of(item), held:)
        end

        def question_of(item, held:)
          waits = held ? live_waits : parks
          evidence.dig(address(item), "question") || waits.dig(address(item), "summary")
        end

        def tests_of(item)
          sha = parks.dig(address(item), "subject", "sha")
          ran = sha && test_runs[[item.issue_id.to_s, sha]]
          ran && Submission.tests_said(Telemetry::TestsRan.new(**tests_ran_fields(ran)))
        end

        def tests_ran_fields(record) = record.symbolize_keys.slice(*Telemetry::TestsRan.members)

        # A deferral stamped AFTER now is refused here rather than downstream:
        # left alone it reached {Contracts::GateDecision} as a negative latency
        # and came back as a bare `ArgumentError` naming neither this desk nor a
        # remedy, while the listing rendered `waiting -3600s` and the item could
        # not be drained until the wall clock caught up. Clock skew between the
        # machine that journaled and the one reading is the ordinary cause, so the
        # message says to check that rather than implying corruption.
        def waited(parked_at, item)
          seconds = @now - parked_at
          return seconds unless seconds.negative?

          raise UnreadableRecord,
                "the deferral parking #{item.artifact_digest} is stamped #{parked_at.iso8601}, which is in the " \
                "FUTURE relative to now (#{@now.iso8601}) -- its wait cannot be measured, and a sign-off may " \
                "not journal a latency nobody could have waited. Check the clock on the machine that journaled it."
        end

        # The wait is journaled as the sign-off's latency, so an unreadable
        # timestamp is refused rather than defaulted: `to_f` would write a missing
        # `ts` into the experiment record as 0.0, "answered instantly", a
        # measurement nobody made. {Journal#record} stamps every line it writes,
        # so no producible record trips this -- it is a truncation canary.
        def parked_at(deferral, item)
          Time.iso8601(deferral["ts"].to_s)
        rescue ArgumentError, TypeError
          raise UnreadableRecord, "the deferral parking #{item.artifact_digest} carries no readable `ts` " \
                                  "(#{deferral["ts"].inspect}) -- its wait cannot be measured, and a " \
                                  "sign-off may not journal a latency nobody measured"
        end

        def deferrals = @maps[:deferrals].value

        def holds = @maps[:holds].value

        def parks = @maps[:parks].value

        def live_waits = @maps[:live_waits].value

        def test_runs = @maps[:test_runs].value

        def evidence = @maps[:evidence].value

        def address(item) = [item.artifact_digest, item.epic_slug, item.stage]

        # Nothing can park without a deferral behind it, so reaching this means
        # the records changed underneath the fold. Refused rather than rendered
        # with a blank age.
        def orphan_message(item)
          "#{item.artifact_digest} is parked in #{item.epic_slug}/#{item.stage} with no `deferred` " \
            "gate_decision behind it -- the queue and the journal disagree, and this surface will not guess"
        end
      end

      private_constant :Review
    end
  end
end
