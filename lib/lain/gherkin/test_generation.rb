# frozen_string_literal: true

require "digest"

module Lain
  module Gherkin
    # The glue between an APPROVED {Criteria} (the approval gate lives
    # elsewhere; this class trusts what it is handed) and the `test_engineer`
    # role. Dispatches through {Skill::RoleSpawn} in fresh-context mode, so the
    # child sees exactly this scaffold and never the parent's conversation.
    #
    # Scenarios flagged `mechanical: false` (the `# rubric` marker) are excluded
    # from the prompt entirely and handed back as `rubric_scenarios` -- they are
    # human-judged, not testable. This class only carries the split forward,
    # verbatim, rather than leaving it to be improvised downstream.
    #
    # Tests go where the project's {TestLayout} says: the prompt names the one
    # target path the layout mirrors from the subject at the level asked for.
    # Afterwards the call compares the target with what was there before the
    # spawn and asks the layout guard about it, so a result says both whether
    # the child did the work and whether the work sits where the guard will
    # accept it. The target is judged as declared, since it may be a new file
    # inside a module whose own test lives elsewhere. The layout also names
    # the framework, so no detection lives here.
    class TestGeneration
      SKILL = :"gherkin-tests"
      private_constant :SKILL

      ROLE = :test_engineer

      # The most of a previous attempt's last text the prompt quotes, of each question or answer it was
      # handed, of how it ended, how many exchanges, and the whole section. No writer bounded any of it,
      # and every character here is paid for again on each of the test engineer's turns.
      MAX_QUOTE = 4_000
      MAX_EXCHANGE = 600
      MAX_LINE = 200
      MAX_ANSWERED = 10
      MAX_SECTION = 12_000

      # Wraps {Skill::RoleSpawn}'s one-shot result rather than replacing it: the
      # extra fields ride ALONGSIDE its return, not inside it. Deeply frozen --
      # `result` is already a frozen {Tool::Result}, `criteria_digest` is
      # `Canonical.digest`'s frozen String, and `rubric_scenarios` holds
      # already-frozen {Scenario}s behind a frozen Array.
      #
      # `before` and `after` are the target's digests either side of the
      # spawn, nil where it did not exist; `verdict` is the guard's reading of
      # the target afterwards. A misplaced or missing test is a report, not a
      # raise: the caller decides whether it is fatal.
      Record = Data.define(:result, :criteria_digest, :rubric_scenarios, :target, :before, :after, :verdict) do
        def initialize(result:, criteria_digest:, rubric_scenarios:, target:, before:, after:, verdict:)
          super(result:, criteria_digest: -criteria_digest.to_s, rubric_scenarios: rubric_scenarios.freeze,
                target: target.dup.freeze, before: before&.dup&.freeze, after: after&.dup&.freeze, verdict:)
        end

        def missing? = after.nil?
        def created? = before.nil? && !after.nil?
        def changed? = !before.nil? && !after.nil? && before != after

        # The child wrote the target, and the guard accepts what it wrote or
        # refuses it only as `:no_source`: tests are generated before their
        # implementation, so a correctly placed test for a class that does not
        # exist yet is the outcome asked for. A target left as it was reads
        # false even when a sibling was written.
        def generated? = (created? || changed?) && (!verdict.refused? || verdict.rule == :no_source)
      end

      # @param renderer [Skill::Renderer] renders the `gherkin-tests` scaffold
      # @param role_spawn [#call] dispatches the test_engineer child, as
      #   {Skill::RoleSpawn} does
      # @param guard [TestLayout::Guard] over the checkout the child writes
      #   into; its layout places the target and its verdict judges it
      def initialize(renderer:, role_spawn:, guard:)
        @renderer = renderer
        @role_spawn = role_spawn
        @guard = guard
      end

      # @param criteria [Criteria] an approved Criteria
      # @param subject [String] the source file the tests are for, relative to the root
      # @param level [String] a level the layout declares
      # @param name [String, nil] names the test file at a level whose tests
      #   mirror no source
      # @param previous [#stop, #last_text, #answered, nil] what a previous test engineer left when it
      #   stopped, already masked by whoever read it; nil for a first attempt
      # @param draft [#call, nil] `call(path) -> String, nil`, the bytes an earlier attempt left uncommitted at a path
      # @return [Record]
      # @raise [TestLayout::Unplaceable] before anything is spawned, when the
      #   layout has nowhere to put the subject's tests
      def call(criteria, subject:, level:, name: nil, previous: nil, draft: nil)
        mechanical, rubric_scenarios = criteria.partition(&:mechanical)
        if mechanical.empty?
          # Raised by {#call} when EVERY scenario in the Criteria is rubric-flagged
          # (`mechanical: false`): spawning a child with an empty scenario section
          # would be a silent no-op, indistinguishable from the caller's side from
          # "generated nothing because nothing needed generating". Loud beats both
          # that and an implicit "the caller already checked" precondition, the same
          # doctrine {MalformedBlock} applies to an empty gherkin fence. Names the
          # criteria digest so the caller can trace which Criteria was empty.
          raise Error, "criteria #{criteria.digest} has no mechanical scenarios to generate " \
                       "tests for -- every scenario is rubric-flagged"
        end

        target = @guard.layout.mapping.test_path(subject, level:, name:)
        before = digest(target)
        carried = carry_draft(draft, target)
        result = @role_spawn.call(ROLE, :fresh,
                                  prompt(mechanical, subject, level, target) + previous_section(previous, carried))
        Record.new(result:, criteria_digest: criteria.digest, rubric_scenarios:, target:, before:,
                   after: digest(target), verdict: @guard.check_file(target, declared: target))
      end

      private

      def digest(target)
        path = File.join(@guard.root, target)
        File.file?(path) ? Digest::SHA256.file(path).hexdigest : nil
      end

      # The previous test engineer's words, labelled as its own: nobody reviewed them. The exchanges go last,
      # since they are what the cap may cut.
      def previous_section(previous, carried)
        return "" if previous.nil? && carried.nil?

        section = ["## Your previous attempt", *(earlier_words(previous) if previous), *draft_note(carried)]
        if previous
          section.push("Use what it found, but check it before you rely on it.",
                       *exchanges(previous.answered))
        end
        "\n#{Lain::Quotation.capped(section.join("\n\n"), limit: MAX_SECTION)}\n"
      end

      def earlier_words(previous)
        stop = Lain::Quotation.line(previous.stop, limit: MAX_LINE)
        ["An earlier #{ROLE} started on these tests and stopped. How it ended: #{stop}.",
         *last_text(previous.last_text)]
      end

      # Only the target is the test engineer's to write. `before` is read first, so a draft left as it was put
      # still counts as this attempt's work; the red run judges it either way.
      def carry_draft(draft, target)
        bytes = draft&.call(target)
        if bytes.equal?(Lain::Isolation::Worktree::Draft::UNAVAILABLE)
          return Lain::Isolation::Worktree::Draft::UNAVAILABLE
        end
        return if bytes.nil? || !placed?(target, bytes)

        target if Lain::Isolation::Worktree::Draft.write(@guard.root, target, bytes)
      end

      # A draft the layout refuses is not handed on as a starting point, `:no_source` apart, as for a new test. A
      # check that cannot read it at all is a refusal too: it is a child's file, never the run's to die of.
      def placed?(target, bytes)
        verdict = @guard.check(target, bytes, declared: target)
        !verdict.refused? || verdict.rule == :no_source
      rescue StandardError, SystemStackError
        false
      end

      def unavailable?(carried) = carried.equal?(Lain::Isolation::Worktree::Draft::UNAVAILABLE)

      def draft_note(carried)
        return [] if carried.nil?
        if unavailable?(carried)
          return ["This platform could not check for an earlier #{ROLE} draft, so none was carried."]
        end

        name = Lain::Quotation.line(carried, limit: MAX_LINE)
        fence = "`" * (name.scan(/`+/).map(&:size).max.to_i + 1)
        pad = " " if fence.size > 1
        ["An earlier #{ROLE} left #{fence}#{pad}#{name}#{pad}#{fence} uncommitted. The file is in your checkout " \
         "with the bytes it left: its own work, unreviewed, so read it before you build on it."]
      end

      def last_text(text)
        text = text.to_s.strip
        text.empty? ? [] : ["The last text the earlier #{ROLE} wrote:", Lain::Quotation.block(text, limit: MAX_QUOTE)]
      end

      def exchanges(answered)
        return [] if answered.empty?

        left_out = answered.size - MAX_ANSWERED
        ["The questions it asked, and the answers it was handed:", *answered.last(MAX_ANSWERED).map { exchange(_1) },
         *("#{left_out} earlier questions are left out." if left_out.positive?)]
      end

      def exchange(asked)
        "Asked:\n#{Lain::Quotation.block(asked.question, limit: MAX_EXCHANGE)}\n" \
          "Answered:\n#{Lain::Quotation.block(asked.answer, limit: MAX_EXCHANGE)}"
      end

      def target_sentence(subject, level, target)
        if target == subject
          "Write every test below in a `#[cfg(test)]` module inside `#{subject}`, at the #{level} level. " \
            "Not in a mirrored file, and not in another directory."
        elsif @guard.layout.mapping.level(level).flat?
          "Write every test below into `#{target}`: this issue's integration test file at the #{level} " \
            "level, exercising `#{subject}` through its public interface. Not another file."
        else
          "Write every test below into `#{target}`: the file this project's test layout mirrors from\n" \
            "`#{subject}` at the #{level} level. Not a sibling file, and not another directory."
        end
      end

      def prompt(mechanical_scenarios, subject, level, target)
        <<~PROMPT
          #{@renderer.render(SKILL)}

          ## Framework

          #{@guard.layout.preset.name}

          ## Target

          #{target_sentence(subject, level, target)}

          ## Scenarios

          #{mechanical_scenarios.map(&:render).join("\n\n")}
        PROMPT
      end
    end
  end
end
