# frozen_string_literal: true

module Lain
  module Telemetry
    module Carriers
      # The three names held VERBATIM rather than referenced, so the verdict
      # names do not tie telemetry to the shell tier; the term does, as a
      # {Shell::Term}. {Shell::Verdict::Decision} is the authority for the
      # names; a fourth added there and not here refuses the record loudly
      # rather than journalling a name no decision answers to.
      #
      # `term` is checked for TYPE and for agreement with the verdict, which is
      # the record's whole content: it is a {Shell::Term}, and only an allow
      # ever authorised a non-empty one.
      #
      # `arm` is enumerated the same way and for the same reason, over the two
      # shapes {Tools::Bash} can hand a backend. It is held VERBATIM here too:
      # a third arm added at the tool and not here refuses the record loudly
      # rather than journalling a name nothing runs.
      class ShellArm < Declarative::Carrier
        attribute :tool_use_id, :lain_interned
        attribute :verdict
        attribute :arm
        attribute :reason, :lain_interned
        attribute :term
        attribute :claim, default: -> { Shell::Verdict::CLAIM }
        validates :tool_use_id,
                  presence: { message: "must name the call this record is about, got nil" }
        validates :verdict, presence: { message: "must name the verdict the call was given, got nil" },
                            inclusion: { in: %i[allow deny abstain],
                                         message: "must be allow, deny or abstain, got %<value>s" }
        validates :arm, presence: { message: "must name the arm the command ran on, got nil" },
                        inclusion: { in: %i[term string],
                                     message: "must be term or string, got %<value>s" }
        validates :reason, presence: { message: "must carry the verdict's reason, got nil" }
        validates :tool_use_id, :reason, raw_present: { only_false: true, message: "must not be false" }
        validate :term_is_a_term
        validate :term_absent_unless_allowed
        validate :term_arm_needs_an_authorised_term

        private

        # nil is refused here rather than coerced, because the empty term is
        # already a Null Object ({Shell::Verdict::NO_TERM}) and a record that
        # accepted nil would hand every reader back the guard that object exists
        # to remove.
        def term_is_a_term
          return if term.is_a?(Shell::Term)

          errors.add(:term, "must be a Shell::Term, Shell::Term::NONE when there is none, got #{term.inspect}")
        end

        # A record naming an abstention while carrying the argv of a chosen arm
        # tells a reader the opposite of what happened, and which arm ran is the
        # one question this record exists to answer. Skipped when the shape check
        # already failed: it has named the real problem.
        def term_absent_unless_allowed
          return if errors[:term].any? || verdict == :allow || term.empty?

          errors.add(:term, "must be empty unless the verdict allows, got #{term.inspect}")
        end

        # The term arm runs the reconstructed argv, and only an allow ever
        # authorises one, so a record claiming a call ran as a term under a
        # verdict that produced none describes something that cannot have
        # happened. The CONVERSE is deliberately unchecked: an allow that ran on
        # the string arm is the exact divergence `arm` exists to record.
        def term_arm_needs_an_authorised_term
          return if errors[:term].any? || arm != :term || (verdict == :allow && !term.empty?)

          errors.add(:arm, "must be string unless the verdict allows and authorised a term, got term")
        end
      end
    end
    # Which arm a gated shell call ran on, and why -- the Journal's only account
    # of arm selection when no ladder ran. The gate journals a `shell verdict`
    # line from inside its escalation record, but a gate over
    # {Middleware::Gate::ApproveAll} consults no rung and writes no escalation
    # record, so without this one such a gate records nothing about the choice
    # at all.
    #
    # TWO QUESTIONS, TWO MEMBERS, and the whole point is that they can disagree.
    # `verdict` is what {Shell::Verdict} DECIDED about the command; `arm` is what
    # actually ran. Only an allow ever authorises a term, but an allow does not
    # mean one was taken: {Tools::Bash} offers the term only where the backend
    # has a shape for it, and {Lain::Exec::Docker#takes_term?} takes one stage only --
    # so under `--exec docker` every allowed PIPE, `cat README.md | head -20`
    # included, falls back to the model's own string and runs as
    # `["sh", "-c", command]` inside the container. A record carrying the verdict
    # alone said `allow` there, and a reader who took that to mean "no shell
    # anywhere" was wrong on this chunk's own headline command.
    #
    # `arm` is therefore written from the tool's OWN resolved choice -- the same
    # value it hands the backend, never a second derivation of the same
    # predicate, which could disagree with what ran. Whether a non-allow ran at
    # all is a further question this record does not answer: every approval
    # level's triage rung refuses a deny, while a gate over ApproveAll runs it on
    # the string arm.
    #
    # `verdict`, `reason` and `term` are {Shell::Verdict::Decision#record}'s own
    # names, so a reader joining the two accounts of one call keys on the same
    # words in both. `arm` has no counterpart there, and cannot: a Decision does
    # not know which backend was handed it.
    #
    # `claim` is not a constructor argument: it rides on every record the shell
    # verdict hands a journal so no allow can be read as a claim about safety,
    # and a disclaimer a caller may pass is one a caller may weaken. The intended
    # consequence is that this record has NO working `#with` at all -- `Data#with`
    # re-calls `initialize` with every member, so `with(reason:)` raises
    # `unknown keyword: :claim` exactly as `with(claim:)` does, and nothing needs
    # to copy a journal record.
    #
    # Every String is interned on the way in, which is both what keeps the record
    # `Ractor.shareable?` and what makes the repetition free: a bench run's terms
    # are the same few program names many thousands of times over. The term
    # interns its own words when it is built, {Shell::Term.from_journal}
    # included, and journals through {Shell::Term#to_journal} because a `Data`
    # has no JSON form of its own.
    ShellArm = Data.define(:tool_use_id, :verdict, :arm, :reason, :term, :claim) do
      include Journalable

      # @param tool_use_id [String] the `tool_use` block this call answers
      # @param verdict [Symbol, String] `:allow`, `:deny` or `:abstain`
      # @param arm [Symbol, String] `:term` if the reconstructed argv is what
      #   ran, `:string` if the model's own command reached a shell. Required,
      #   with no default and no derivation from `verdict`: which arm ran is the
      #   one question this record exists to answer, and a guess at it would be
      #   wrong for every allowed pipe under `--exec docker`.
      # @param reason [String] the decision's own reason, verbatim
      # @param term [Shell::Term] the argv stages an allow authorised
      def initialize(tool_use_id:, verdict:, arm:, reason:, term: Shell::Verdict::NO_TERM)
        super(**Carriers::ShellArm.settle!(tool_use_id:, verdict: verdict.to_s.to_sym, arm: arm.to_s.to_sym,
                                           reason:, term: interned_term(term)))
      end

      # The term journals through {Shell::Term#to_journal}, so no declaration can cast it back.
      #
      # @param hash [Hash{String=>Object}] the record's line, the Journal's envelope stripped
      # @return [ShellArm]
      def self.from_journal(hash)
        new(tool_use_id: hash.fetch("tool_use_id"), verdict: hash.fetch("verdict"), arm: hash.fetch("arm"),
            reason: hash.fetch("reason"), term: Shell::Term.from_journal(hash.fetch("term")))
      end

      # THE TWO PREDICATES, and the difference between them is the whole reason
      # this record has two members. `allow?` is the DECISION -- {Shell::Verdict}
      # understood the command and authorised a term. `term_arm?` is what RAN --
      # that term was actually spawned as argv, with no shell anywhere. Every
      # `term_arm?` is an `allow?`; the reverse fails wherever the backend had no
      # shape for the term, which under `--exec docker` is every allowed pipe.
      #
      # SO: counting how many commands ran deterministically is `term_arm?`, and
      # `allow?` overcounts it. That asymmetry is why the predicate exists rather
      # than a note telling a reader to compare `arm` by hand.
      #
      # @return [Boolean] whether the shell verdict allowed the command, whatever
      #   then ran it.
      def allow? = verdict == :allow

      # @return [Boolean] whether the reconstructed term is what actually ran,
      #   which is the question "did this command avoid a shell" asks.
      def term_arm? = arm == :term

      # @return [Hash{String=>Object}] the attributes, string-keyed, tagged,
      #   with the term in its JSON-safe shape
      def to_journal = super.merge("term" => term.to_journal)

      private

      # An empty term is handed back as {Shell::Verdict::NO_TERM} ITSELF rather
      # than as another empty term, so every abstention and denial in a run
      # shares the one object a Null Object is meant to be. A rebuilt one would
      # still compare equal, which is why the identity is asserted in the spec.
      def interned_term(term) = term.is_a?(Shell::Term) && term.empty? ? Shell::Verdict::NO_TERM : term
    end
  end
end
