# frozen_string_literal: true

module Lain
  class Config
    # What a user's `approval` may carry (the judge's model, thinking level and output cap) and what a project's
    # may not, held until a refusal can name the line the keys came from.
    class JudgeSection
      NONE = { judge_model: nil, judge_think: nil, judge_max_tokens: nil }.freeze

      # @param judge [Hash{Symbol => Object}] the three judge keywords as given
      # @param others [Hash{Symbol => Object}] every other `approval` keyword as given
      # @param rules [Boolean] whether a rule block came with them
      def initialize(judge, others, rules)
        @judge = judge.compact
        @others = others.compact
        @rules = rules
      end

      # @raise [Refusal] naming what a project's file may not carry, the judge keys
      def refuse_in_project(at, owner)
        refuse("#{@judge.keys.join(", ")} belongs in #{owner}", at, @judge) if @judge.any?
      end

      # @return [Hash{Symbol => String, Integer, nil}] every key, nil where absent
      # @raise [Refusal] when the user's file carries a rule block or a project key, or a key is badly valued
      def checked(at)
        refuse("rules belong in a project's #{ProjectDir.config}", at, @others) if @rules
        refuse("#{@others.keys.join(", ")} belongs in a project's #{ProjectDir.config}", at, @others) if @others.any?
        NONE.merge(@judge.to_h { |key, value| [key, valid(key, value, at)] })
      end

      # @param key [Symbol] `:timeout` or `:judge_timeout`
      # @param at [String] the file and line a refusal names
      # @param current [Numeric] what stands when the file gave none
      # @return [Numeric] the seconds given, or `current` when the file gave none
      # @raise [Refusal] when it is not a finite number above 0
      def timeout(key, at, current)
        seconds = @others.fetch(key, current)
        return seconds if seconds.is_a?(Numeric) && seconds.finite? && seconds.positive?

        refuse("#{key} must be above 0 seconds, got #{seconds.inspect}", at, { key => seconds })
      end

      # @return [Symbol] the silence given, or `current` when the file gave none
      # @raise [Refusal] when it is neither :hold nor :deny
      def silence(at, current)
        silence = @others.fetch(:silence, current)
        return silence if Approval::Silence.named?(silence)

        refuse("silence must be :hold or :deny, got #{silence.inspect}", at, { silence: })
      end

      # @return [Boolean] the memo setting, or `current` when the file gave none
      # @raise [Refusal] when it is not true or false
      def memo(at, current)
        memo = @others.fetch(:judge_memo, current)
        return memo if [true, false].include?(memo)

        refuse("judge_memo must be true or false, got #{memo.inspect}", at, { judge_memo: memo })
      end

      private

      def refuse(detail, at, keys)
        raise(Refusal.new(detail, path: at, table: Answers::TABLE, key: keys.keys.map(&:to_s)))
      end

      def valid(key, value, at)
        return value.strip.-@ if key != :judge_max_tokens && value.is_a?(String) && !value.strip.empty?
        return value if key == :judge_max_tokens && value.is_a?(Integer) && value.positive?

        want = key == :judge_max_tokens ? "a whole number above 0" : "a non-blank string"
        refuse("#{key} must be #{want}, got #{value.inspect}", at, { key => value })
      end
    end
  end
end
