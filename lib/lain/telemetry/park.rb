# frozen_string_literal: true

require "active_support/core_ext/object/blank"
require "active_support/core_ext/string/filters"
require "time"

module Lain
  module Telemetry
    module Carriers
      # Every field a kind does not carry stays out of the record, so the subject holds only what the
      # kind names; a nil there would intern to "" and read as a name. The park's id is checked as
      # given, because an interned nil is a blank that passes for one.
      class Park < Declarative::Carrier
        KINDS = %w[approval gate question].freeze
        SUBJECTS = { "approval" => %w[call grant decision], "gate" => %w[gate], "question" => %w[question] }.freeze
        NAMED = { "call" => %w[tool_use_id tool requester], "grant" => %w[tool_use_id tool requester grant],
                  "decision" => %w[decision ref requester], "gate" => %w[ref], "question" => %w[ref] }.freeze

        attribute :park_id, :lain_interned
        attribute :kind, :lain_interned
        attribute :subject
        attribute :deadline
        attribute :summary
        attribute :prompt
        attribute :notes, default: -> { [] }
        attribute :humans_only, default: false
        attribute :deferred, default: false
        attribute :question_key
        attribute :spawn
        attribute :grant_subject
        attribute :foreign, default: false
        validates :kind, inclusion: { in: KINDS, message: "must be approval, gate or question, got %<value>s" }
        validates :park_id, raw_present: { message: "must name the park, so its answer can" }
        validates :summary, presence: { message: "must say what the human is asked, got nil" }
        validate :subject_fits_kind

        private

        def subject_fits_kind
          type = subject.is_a?(Hash) ? subject["type"] : nil
          return errors.add(:subject, "must be a #{kind} subject, got #{subject.inspect}") unless
            SUBJECTS.fetch(kind.to_s, []).include?(type)

          missing = unnamed(NAMED.fetch(type))
          errors.add(:subject, "must name its #{missing.join(", ")}, got #{subject.inspect}") unless missing.empty?
        end

        def unnamed(fields) = fields.reject { |field| subject[field].is_a?(String) && subject[field].present? }
      end
    end

    # A human is being waited on: a parked tool call, a gate, or the model's own question. The one
    # record that opens a wait, closed by an {Answer} on its `park_id`, or for a gate and a question
    # by the decision and the consumed question that already name their `ref`.
    #
    # The subject says what is waited on and has one shape per kind: a `call` (a gated tool call), a
    # `grant` (a call whose row names the grant a yes would take), a `decision` (a yes or no that is
    # no tool call), a `gate` (an artifact at an epic stage) or a `question`.
    #
    # `deadline` is the wall-clock moment the wait is denied unanswered, nil when no clock ends it.
    # `deferred` marks a gate parked for the morning review: it is written after the denial that
    # closed its gate, and only the sign-off queue reads it, by the address its subject carries.
    # `prompt` is the question as the human was shown it, masked as shown; nil before parks recorded it.
    #
    # @!attribute [r] park_id
    #   @return [String] this park's identity, which its answer names
    # @!attribute [r] kind
    #   @return [String] approval, gate or question
    # @!attribute [r] subject
    #   @return [Hash{String=>String}] what is waited on, tagged by its `type`
    # @!attribute [r] deadline
    #   @return [String, nil] ISO 8601, UTC
    # @!attribute [r] summary
    #   @return [String] what the human is asked
    # @!attribute [r] question_key
    #   @return [String, nil] what the waits of one question share, so a reader counts a wave asked as one question once
    # @!attribute [r] spawn
    #   @return [String, nil] the digest of the :spawn a child's wait belongs to; nil for the main chat's
    # @!attribute [r] grant_subject
    #   @return [String, nil] what a held decision asks a grant of, such as `host:example.org`, masked as `summary` is
    # @!attribute [r] foreign
    #   @return [Boolean] whether a held decision is about a host that first appeared in tool output
    Park = Data.define(:park_id, :kind, :subject, :deadline, :summary, :prompt, :notes, :humans_only, :deferred,
                       :question_key, :spawn, :grant_subject, :foreign) do
      include Journalable

      # The parked call's `input` and its `outstanding` regions are ABSENT and must stay absent: both
      # may carry credential bytes, and the only thing keeping them out of the Journal is that this
      # list does not name them. No test would catch the field being added, because every test asserts
      # the fields that ARE listed. `input_digest` names the bytes without carrying them. The command's
      # text reaches the record by one route only, `summary`, which holds just `summary_face`: masked,
      # then cut.
      #
      # @param pending [Approval::Parked::Queue::Pending]
      # @param prompt [String, nil] the question as the terminal draws it, which is already masked
      # @return [Park]
      def self.approval(pending, prompt: nil)
        new(park_id: pending.park, kind: "approval", subject: call_subject(pending), deadline: pending.deadline,
            summary: pending.summary_face, humans_only: pending.humans_only?, notes: pending.notes,
            spawn: pending.spawn, grant_subject: pending.held_grant, foreign: pending.foreign?, prompt:)
      end

      # @return [Park] a gate's wait on one artifact; a live one and a deferred one are two parks
      def self.gate(ref:, summary:, epic_slug: nil, stage: nil, issue_id: nil, sha: nil, deadline: nil, prompt: nil,
                    question_key: nil, deferred: false, spawn: nil)
        subject = { "type" => "gate", "ref" => ref, "epic_slug" => epic_slug, "stage" => stage,
                    "issue_id" => issue_id, "sha" => sha }.compact.transform_values(&:to_s)
        new(park_id: Canonical.digest(["park", "gate", ref, epic_slug, stage, issue_id, deferred == true]),
            kind: "gate", subject:, deadline:, summary:, prompt:, question_key:, deferred:, spawn:)
      end

      # @return [Park] the model's own question, which waits on no clock
      def self.question(ref:, summary:, requester: nil, spawn: nil, prompt: nil)
        subject = { "type" => "question", "ref" => ref, "requester" => requester }.compact.transform_values(&:to_s)
        new(park_id: Canonical.digest(["park", "question", ref, spawn]), kind: "question", subject:, summary:,
            prompt:, spawn:)
      end

      # A part second is rounded up, so a deadline never reads earlier than the clock that enforces it.
      #
      # @param seconds [Numeric, nil] how long until the wait is denied unanswered
      # @param from [Time] when it opened
      # @return [String, nil]
      def self.deadline(seconds, from:) = seconds && (from + seconds.ceil).utc.iso8601

      # The first sentence of a question's first line, bounded: a gate's prompt carries its reply
      # instructions, which say nothing about what is waiting.
      #
      # @param question [String]
      # @return [String]
      def self.lead(question)
        line = question.to_s.strip.lines.first.to_s.chomp
        (line[/\A.*?[?.!](?=\s|\z)/] || line).truncate(120, omission: "...")
      end

      # A decision that is no tool call is named by what it asks and the digest of its bytes, so it
      # pairs as a call does.
      def self.call_subject(pending)
        return decision_subject(pending) unless pending.tool_call?

        grant = pending.grant
        { "type" => grant ? "grant" : "call", "call_id" => pending.call_fields["call_id"],
          "tool_use_id" => pending.tool_use_id, "tool" => pending.tool, "requester" => pending.requester,
          "input_digest" => pending.input_digest, "grant" => grant }.compact
      end

      def self.decision_subject(pending)
        { "type" => "decision", "call_id" => pending.call_fields["call_id"], "decision" => pending.kind,
          "ref" => pending.tool_use_id, "requester" => pending.requester }.compact
      end
      private_class_method :call_subject, :decision_subject

      def initialize(park_id:, kind:, subject:, summary:, deadline: nil, prompt: nil, notes: [], humans_only: false,
                     deferred: false, question_key: nil, spawn: nil, grant_subject: nil, foreign: false)
        named = { deadline:, summary:, prompt:, question_key:, spawn:, grant_subject: }
                .transform_values { |value| value.presence && -value.to_s }
        super(**Carriers::Park.settle!(park_id:, kind:, subject:, humans_only: humans_only == true,
                                       deferred: deferred == true, foreign: foreign == true,
                                       notes: notes.map { -_1.to_s }, **named))
      end

      # The id of what is waited on: the call's, the artifact's or the question's.
      def ref = subject["ref"] || subject["tool_use_id"]

      def requester = subject["requester"]

      # The gated tool, or what a decision asks; nil for a gate or a question.
      def tool = subject["tool"] || subject["decision"]

      def tool_use_id = subject["tool_use_id"]
      def call_id = subject["call_id"]
      def input_digest = subject["input_digest"]
      def grant = subject["grant"]
      def epic_slug = subject["epic_slug"]
      def stage = subject["stage"]
      def issue_id = subject["issue_id"]
      def sha = subject["sha"]

      def to_journal
        omitting_defaults(super, Carriers::Park, :prompt, :notes, :humans_only, :deferred, :question_key, :spawn,
                          :grant_subject, :foreign)
      end
    end
  end
end
