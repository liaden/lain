# frozen_string_literal: true

module Lain
  module Tools
    # Tier 1 (structured): appends one `Improvement` note to the cross-project
    # sink via an injected `Improvement::Sink`. Direct Ruby, no subprocess, no
    # model-controlled command string -- the same shape as `Tools::MemoryWrite`.
    #
    # `sink` already knows WHERE the file lives and WHO is writing; the model
    # only supplies WHAT: one change to the user's own lain setup. A config
    # note's change is read by the same parser `lain improvements accept`
    # re-checks it with, so a line the user's config would refuse never lands.
    class ImprovementWrite < Tool
      # `evidence_digests` is a comma-separated String, the shape the improve
      # pass's scaffold and its recorded replies already use.
      class Input < Tool::Input
        field :note, :string,
              description: "Why the change helps, in at most 2 sentences " \
                           "(#{Improvement::NOTE_MAX_BYTES} bytes at most).",
              required: true
        field :kind, :string,
              description: "config: a verb line for the user's or the project's lain config file; " \
                           "slot: a prompt slot fill to suggest; skill: a skill to suggest.",
              required: true
        field :target, :string,
              description: "Required for config: user (~/.config/lain/config.rb) or project (.lain/config.rb)."
        field :change, :string,
              description: "Required for config: the exact verb line, for example `approval judge_timeout: 60`."
        field :signal, :string,
              description: "The friction signal key from the report this answers, such as rephrase_loop:bash.",
              required: true
        field :evidence_digests, :string,
              description: "Comma-separated turn or request digests from the report backing this note; " \
                           "at least 1.",
              required: true

        validates :kind, inclusion: { in: Improvement::KINDS, message: "must be one of #{Improvement::KINDS.inspect}" }
        validates :target, inclusion: { in: Improvement::TARGETS, message: "must be user or project" }, allow_nil: true
        validate :change_reads_as_a_config_line

        private

        def change_reads_as_a_config_line
          return unless kind == "config" && change.present? && Improvement::TARGETS.include?(target)

          refusal = Config::VerbLine.check(change, target: target.to_sym).refusal
          errors.add(:change, "is refused by the #{target} config reader: #{refusal.message}") if refusal
        end
      end

      input_model Input

      def initialize(sink:)
        super()
        @sink = sink
      end

      def name = "improvement_write"

      def description
        "Records one suggested change to the user's own lain setup -- a config verb line, a slot fill, or " \
          "a skill -- answering one friction signal, for the user to accept or dismiss later. Lain's own " \
          "bugs are not notes; use memory_write for recall."
      end

      protected

      def perform(input, _invocation)
        record = sink.append(note: input.note, kind: input.kind, target: input.target, change: input.change,
                             signal: input.signal, evidence_digests: Listed.comma(input.evidence_digests))
        return Tool::Result.ok("already recorded") unless record

        Tool::Result.ok("recorded #{record.kind} improvement #{record.id} for project #{record.project_hash} " \
                        "(#{record.evidence_digests.size} evidence digest(s))")
      rescue ArgumentError => e
        Tool::Result.error(e.message)
      end

      private

      attr_reader :sink
    end
  end
end
