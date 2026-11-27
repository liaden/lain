# frozen_string_literal: true

module Lain
  module Epic
    GateDecision = Data.define(:artifact_digest, :epic_slug, :stage, :verdict, :answered_by, :policy,
                               :latency, :evidence_digest, :issue_id, :criteria_digest, :admitted, :surface) do
      include Telemetry::Journalable

      # `reason` fills in a note the verdict does not carry: a policy's
      # rationale, forwarded by a caller that is not the one answering.
      def initialize(artifact_digest:, epic_slug:, stage:, verdict:, answered_by:, policy:, latency:,
                     evidence_digest: nil, reason: nil, issue_id: nil, criteria_digest: nil, admitted: nil,
                     surface: nil)
        # Stringified BEFORE the guard, so `presence:` judges the bytes that
        # actually get journaled: a stage object whose `#to_s` is blank passes a
        # presence check on the raw object and then writes an empty partition
        # key -- the one value a queue folding on (epic_slug, stage) can never
        # match back.
        epic_slug = interned(epic_slug)
        stage = interned(stage)
        answered_by = interned(answered_by)
        policy = interned(policy)
        issue_id = SignoffQueue::IssueId.read(issue_id)
        verdict = noted(GateDecision.coerce(verdict), reason)
        Contracts::GateDecision.check!(artifact_digest:, epic_slug:, stage:, answered_by:, policy:,
                                       latency:, issue_id:)

        super(artifact_digest: artifact_digest.dup.freeze, epic_slug:, stage:, verdict:, answered_by:, policy:,
              latency: latency.to_f, evidence_digest: frozen(evidence_digest),
              issue_id:, criteria_digest: frozen(criteria_digest),
              admitted: (admitted || GateDecision.admitted_in(verdict)).map { -_1.to_s }.freeze,
              surface: surface&.then { interned(_1) })
      end

      # @return [String, nil] the verdict's note
      def reason = verdict.note

      def approved? = verdict.approved?

      def held? = verdict.held?

      def deferred? = GateDecision.deferred?(verdict)

      # @return [Hash{String=>Object}] the verdict as its word, its note as `reason`
      # `admitted` only when it admits something and `surface` only when named: absent and empty read alike, and
      # every other decision keeps the shape it always had.
      def to_journal
        journal = super.merge("verdict" => GateDecision.word(verdict), "reason" => reason)
        journal = journal.except("admitted") if admitted.empty?
        surface ? journal : journal.except("surface")
      end

      private

      def noted(verdict, reason)
        return verdict if verdict.note || reason.nil?

        verdict.class.new(note: reason.to_s)
      end

      # Interned where the digests are dup'd-and-frozen: a stage or a surface
      # repeats across every record in a run, a digest does not.
      def interned(value) = -value.to_s

      # nil stays nil: "nothing was carried" is a value on this record.
      def frozen(value) = value&.dup&.freeze
    end

    # One verdict over one artifact, journaled as `gate_decision`.
    # `artifact_digest` is the JOIN KEY and addresses CONTENT, so an edited plan
    # is a different, un-approved address rather than a stale match. `epic_slug`
    # and `stage` are the PARTITION key a sign-off queue folds on, which is why
    # both are required and neither is derivable from the digest.
    #
    # `answered_by` (which surface) and `policy` (how it was reached) are
    # INDEPENDENT: a `"deferred"` policy still journals a real surface, and
    # reading either off the other would be a guess.
    #
    # `verdict` is an {Approval::Verdict} or {Deferred}, journaled as its word in
    # {WORDS}; `reason` is that verdict's note, journaled beside it. A hold is a
    # verdict of its own, never a denial under a surface name, and a park is
    # {Deferred}, never a denial under a policy name.
    #
    # `evidence_digest` and `reason` are nullable, and nullable is a value here
    # ("nothing was gathered", "no rationale was given"), not a missing field.
    #
    # `issue_id` is the partition's third member: nil for the epic-wide
    # stages, the issue's id for `issue_plan` and `implementation`, whose gates
    # are one issue's. `criteria_digest` is the {Gherkin::Criteria#digest} an
    # issue plan was approved WITH -- the same join key a grade record carries,
    # so a later grade can be matched to the criteria somebody signed off.
    # Both joined the shape after records were already on disk; a record
    # written before reads them as nil, which is exactly what it was.
    #
    # `admitted` is the path prefixes an approval's note lets land outside the
    # issue's allowed paths, as in "approve, admit spike/". It is read off the
    # note, so a record written before the field existed reads the same way.
    #
    # This reopen holds the verdict's wire form, and the one place a journaled
    # decision becomes a verdict again.
    class GateDecision
      # A gate that parked for a human: it settles nothing, and a human answer
      # is never one, so it lives here and not among {Approval::Verdict}'s
      # variants. It shares their base so a note is cleaned by the one rule.
      Deferred = Class.new(Approval::Verdict.const_get(:Base)) { def deferred? = true }

      VARIANTS = [*Approval::Verdict::VARIANTS, Deferred].freeze

      WORDS = { Approval::Verdict::Approve => "approve", Approval::Verdict::Hold => "hold",
                Approval::Verdict::Deny => "deny", Deferred => "deferred" }.freeze

      # @param value [Approval::Verdict::Approve, Approval::Verdict::Hold, Approval::Verdict::Deny, Deferred]
      # @return [Approval::Verdict::Approve, Approval::Verdict::Hold, Approval::Verdict::Deny, Deferred] the same value
      # @raise [ArgumentError] for anything that is not one of {VARIANTS}
      def self.coerce(value)
        return value if VARIANTS.any? { value.is_a?(_1) }

        raise ArgumentError, "not a gate verdict: #{value.inspect}; expected Approve, Hold, Deny or Deferred"
      end

      # @param verdict [Approval::Verdict::Approve, Approval::Verdict::Hold, Approval::Verdict::Deny, Deferred]
      # @return [String] approve, hold, deny or deferred
      def self.word(verdict) = WORDS.fetch(verdict.class)

      # The word, then what follows it up to the end of its clause.
      ADMIT = /(?:\A|[\s;,])admit\s+(?<words>[^;\n]+)/i
      # Only a word with a slash or a dot is a path, so "admit spike/ for lib" admits spike/ and stops,
      # and "cannot admit defeat" admits nothing.
      PATHLIKE = %r{[/.]}

      # @param verdict [Approval::Verdict::Approve, Approval::Verdict::Hold, Approval::Verdict::Deny, Deferred]
      # @return [Array<String>] the path prefixes an approval's note admits; none for any other verdict
      def self.admitted_in(verdict)
        return [] unless verdict.approved? && verdict.note

        verdict.note.scan(ADMIT).flat_map { |(words)| leading_paths(words) }
      end

      def self.leading_paths(words)
        paths = words.split(/[\s,]+/).reject(&:empty?).take_while { _1.match?(PATHLIKE) }
        paths.map { _1.delete_prefix("./") }.select { |path| path.split("/").any? { !_1.empty? && _1 != "." } }
      end
      private_class_method :leading_paths

      # @param paths [Array<String>] project-relative paths
      # @return [String] the reply that approves and admits them all, each in a form {.admitted_in} reads back
      def self.admit_reply(paths) = "approve, admit #{paths.map { _1.match?(PATHLIKE) ? _1 : "./#{_1}" }.join(", ")}"

      # A space, comma, semicolon or tab splits a reply, so a path holding one reads back as nothing.
      UNNAMEABLE = /[\s,;]/

      # @param paths [Array<String>] the changed paths outside the issue's allowed ones
      # @return [String] how to admit those a reply can name, and that the rest must leave the commit
      def self.admit_advice(paths)
        unnameable, named = paths.partition { _1.match?(UNNAMEABLE) }
        [(admit_named(named) unless named.empty?), (unnameable_said(unnameable) unless unnameable.empty?)]
          .compact.join("; ")
      end

      def self.admit_named(named) = "answer admit <path> to land it anyway, as in \"#{admit_reply(named)}\""
      private_class_method :admit_named

      def self.unnameable_said(paths)
        "#{paths.join(", ")} cannot be admitted by name; remove #{paths.one? ? "it" : "them"} from the commit"
      end
      private_class_method :unnameable_said

      # The one test for a park, since a human's verdicts carry no `deferred?` of their own.
      #
      # @param verdict [Approval::Verdict::Approve, Approval::Verdict::Hold, Approval::Verdict::Deny, Deferred]
      # @return [Boolean] whether the verdict parks rather than settles
      def self.deferred?(verdict) = verdict.respond_to?(:deferred?) && verdict.deferred?

      # @param record [Hash{String=>Object}] one journaled gate_decision
      # @return [Approval::Verdict::Approve, Approval::Verdict::Hold, Approval::Verdict::Deny, Deferred] with
      #   `reason` as its note
      # @raise [ArgumentError] when `verdict` is not one of {WORDS}' words
      def self.verdict_in(record)
        kind = WORDS.key(record["verdict"])
        return kind.new(note: record["reason"]) if kind

        raise ArgumentError, "verdict must be one of #{WORDS.values.join(", ")}, got #{record["verdict"].inspect}"
      end
    end
  end
end
