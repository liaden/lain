# frozen_string_literal: true

module Lain
  module Grader
    # An LLM judge. Where {Fixture} is a deterministic bundle of hard assertions,
    # a Rubric asks a model to score a subject against prose criteria -- the tool
    # for "is this answer actually good?", which no assertion can decide.
    #
    # Two properties make it trustworthy rather than a black box:
    #
    # * A SEPARATE context window. The judge is a fresh {Request} built from the
    #   rubric and the subject alone -- never the run-under-study's own Timeline.
    #   A judge that could see the trajectory it is grading would be scoring the
    #   reasoning, not the result, and its verdict would leak the very thing it
    #   is meant to assess independently.
    # * `#why` is mandatory. An unexplainable judgment is unusable, so the judge
    #   is required to return a reason and a blank one is a LOUD failure (the
    #   {Grade} constructor raises), not a silent zero.
    #
    # One round trip, no loop: judging is a single completion, so this drives a
    # {Provider} directly rather than an Agent. That keeps it usable against the
    # real API under `:api_integration` and against {Provider::Mock} offline with no change.
    class Rubric
      # The judge answered in a shape we cannot read a verdict out of. Raising
      # rather than inventing a score keeps a malformed judgment from silently
      # becoming data.
      class Unparseable < Lain::Error; end

      # Kept terse: the criteria carry the substance.
      INSTRUCTION = <<~PROMPT
        You are a strict grader. Score how well the answer below satisfies the criteria.
        Reply with ONE JSON object and nothing else:
        {"score": <number between 0 and 1>, "why": "<one sentence explaining the score>"}
      PROMPT

      # @param criteria [String] what a good answer looks like
      # @param provider [Lain::Provider] the judge model's provider
      # @param model [String] the judge model
      # @param max_tokens [Integer] the judge's reply budget
      # @param scale [Symbol] the answer shape asked of the judge, one of {Scale::NAMES}
      def initialize(criteria:, provider:, model:, max_tokens: 512, scale: :unit)
        @criteria = criteria.to_s
        @provider = provider
        @model = model
        @max_tokens = max_tokens
        @scale = Scale.fetch(scale)
        @scale_name = scale.to_s.freeze
      end

      # What changes this judge's verdict, for {Journaling} to digest. The criteria ride as a digest so
      # the identity stays small however long they are.
      # @return [Hash{String=>Object}] deeply frozen
      def identity
        { "class" => self.class.name, "criteria_digest" => Canonical.digest(@criteria), "scale" => @scale_name,
          "model" => @model.to_s.freeze, "max_tokens" => @max_tokens,
          "instruction" => @scale.instruction.freeze }.freeze
      end

      # Score `subject` against the criteria.
      #
      # DO NOT READ `Grade#pass?` AS THE JUDGE'S VERDICT. A Rubric scores on a
      # CONTINUOUS 0..1 scale, so `#pass?` carries {Grade}'s default meaning
      # (score >= 1.0) and an LLM judge almost never returns a hard 1.0.
      # Threshold `#score` yourself. It is not overridden here because a Rubric
      # has no one true threshold -- that policy belongs to the caller.
      #
      # @param subject [#to_s] the answer/output under judgment
      # @return [Grade] score + mandatory explanation
      # @raise [Unparseable] when the judge's reply carries no JSON verdict
      # @raise [ArgumentError] when the judge omits the required explanation
      def grade(subject)
        response = @provider.complete(request_for(subject))
        verdict = parse(response.text)
        Grade.new(score: @scale.score(verdict), why: @scale.why(verdict))
      end

      private

      def request_for(subject)
        Request.new(
          model: @model,
          system: "#{@scale.instruction}\n\nCriteria:\n#{@criteria}",
          messages: [{ "role" => "user", "content" => [{ "type" => "text", "text" => subject.to_s }] }],
          max_tokens: @max_tokens,
          stream: false
        )
      end

      # Prefer the whole reply as JSON; fall back to the first balanced-looking
      # object embedded in prose. A judge that returns neither is Unparseable --
      # we do not guess a score for it.
      def parse(text)
        object = json_object(text) || json_object(text[/\{.*\}/m].to_s)
        raise Unparseable, "judge reply carried no JSON verdict: #{text.inspect}" unless object.is_a?(Hash)

        object
      end

      def json_object(candidate) = Blankness.blank?(candidate) ? nil : Journal.parse(candidate)
    end
  end
end
