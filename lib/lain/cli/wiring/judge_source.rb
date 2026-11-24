# frozen_string_literal: true

module Lain
  module CLI
    class Wiring
      # What `auto` approval asks first, built at the first judged call, so a
      # chat that never judges never builds the judge's provider.
      class JudgeSource
        # @param backend [Backend]
        # @param config [Config] whose judge timeout bounds the judge
        # @return [JudgeSource] whose judge asks through a Tier, which journals and pays for it
        def self.for(backend, config:)
          tier = Backend::Tier.new(role: Approval::Judge::ROLE, backend:, model: :follow, queue: true)
          new(provider: -> { tier.provider }, model: -> { tier.model }, extra: -> { thinking_off(tier) },
              slots: backend.slots, timeout: config.judge_timeout)
        end

        # The graded names ollama's `/api/show` lists under `thinking.values` for
        # a model that reasons in steps (gpt-oss: low, medium, high), lowest first.
        GRADED_LEVELS = %w[minimal low medium high].freeze

        # A thinking model can spend the judge's whole output budget reasoning
        # before it names a verdict, which parks the call as unaskable. Only a
        # model that lists `false` is sent it, since a levels-only model refuses
        # `false` with a 400; one listing graded names alone gets its lowest, and
        # a name no one grades sends nothing.
        def self.thinking_off(tier)
          levels = tier.thinking_levels.to_a
          named = levels.grep(String)
          level = if levels.include?(false) then false
                  elsif named.any? && (named - GRADED_LEVELS).empty? then named.min_by { GRADED_LEVELS.index(_1) }
                  end
          level.nil? ? tier.extra : tier.extra.merge(Provider::Ollama::Encoding::THINK_KEY => level)
        end
        private_class_method :thinking_off

        # @param provider [#call] builds the provider the judge asks through
        # @param model [String, #call] the model the judge asks, read at each judged call
        # @param extra [Hash, #call] the runner options its request carries, read at each judged call
        # @param slots [Prompt::Slots] what the judge's sealed prompt renders from
        # @param timeout [Numeric] seconds the judge may take
        def initialize(provider:, model:, slots:, extra: {}, timeout: Config::DEFAULT_JUDGE_TIMEOUT)
          @provider = provider
          @built = { model:, extra:, slots:, timeout: }
        end

        # A judge that cannot be built is a fault like any other the judge has,
        # so the call goes to a human rather than out of the rung as a raise.
        #
        # @param question [Hash] the requester, tool and input being judged
        # @yieldparam why [String] what went wrong, when the judge faults
        # @return [Symbol] the judge's verdict, or `:fault`
        def call(**question, &on_fault)
          @judge ||= Approval::Judge.new(provider: @provider.call, **@built)
          @judge.call(**question, &on_fault)
        rescue StandardError => e
          on_fault&.call("#{e.class}: #{e.message}")
          :fault
        end
      end
    end
  end
end
