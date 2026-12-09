# frozen_string_literal: true

module Lain
  module CLI
    class Wiring
      # What `auto` approval asks first, built at the first judged call, so a
      # chat that never judges never builds the judge's provider.
      class JudgeSource
        # @param backend [Backend]
        # @param config [Config] whose judge timeout bounds the judge
        # @param keys [#call] reads the {Config::JudgeKeys} the user configured, at the first judged call, so a
        #   launch that never judges never reads the user's file
        # @param history [#block] what the judge's question tells of the lineage's earlier calls
        # @return [JudgeSource] whose judge asks through a Tier, which journals and pays for it
        def self.for(backend, config:, keys:, history: Approval::Judge::History::Off)
          lazy = Configured.new(backend, keys)
          new(provider: -> { lazy.tier.provider }, model: -> { lazy.tier.model },
              extra: -> { thinking(lazy.tier, lazy.keys.think) }, slots: backend.slots,
              timeout: config.judge_timeout, history:,
              max_tokens: -> { lazy.keys.max_tokens || Approval::Judge::MAX_TOKENS })
        end

        # The user's judge keys and the Tier they pick, each read once and only when first asked.
        class Configured
          def initialize(backend, reader)
            @backend = backend
            @reader = reader
          end

          def keys = @keys ||= @reader.call

          def tier
            @tier ||= Backend::Tier.new(role: Approval::Judge::ROLE, backend: @backend,
                                        model: keys.model || :follow, queue: true)
          end
        end
        private_constant :Configured

        # The graded names ollama's `/api/show` lists under `thinking.values` for
        # a model that reasons in steps (gpt-oss: low, medium, high), lowest first.
        GRADED_LEVELS = %w[minimal low medium high].freeze

        def self.thinking(tier, level)
          level ? configured(tier, level) : thinking_off(tier)
        end
        private_class_method :thinking

        # The model's levels are only known from its `/api/show`, which is not asked until
        # the first judged call, so an unlisted level faults there and parks to a human.
        def self.configured(tier, level)
          accepted = tier.thinking_levels
          raise Backend::Thinking::Invalid, unlisted(level, tier.model, accepted) unless accepted&.include?(level)

          tier.extra.merge(Provider::Ollama::Encoding::THINK_KEY => level)
        end
        private_class_method :configured

        def self.unlisted(level, model, accepted)
          return "judge_think #{level.inspect} cannot be checked: no thinking metadata from #{model}" unless accepted

          "judge_think #{level.inspect} is not accepted by #{model}; it accepts #{accepted.join(", ")}"
        end
        private_class_method :unlisted

        # A thinking model can spend the judge's whole output budget reasoning
        # before it names a verdict, which parks the call as unaskable. Only a
        # model that lists `false` is sent it, since a levels-only model refuses
        # `false` with a 400; one listing `off` (a llama-server's template switch) gets that,
        # one listing graded names alone gets its lowest, and a name no one grades sends nothing.
        def self.thinking_off(tier)
          levels = tier.thinking_levels.to_a
          named = levels.grep(String)
          level = if levels.include?(false) then false
                  elsif levels.include?("off") then "off"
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
        # @param max_tokens [Integer, #call] the judge's output cap, read when the judge is built
        # @param history [#block] what its question tells of the lineage's earlier calls
        def initialize(provider:, model:, slots:, extra: {}, timeout: Config::DEFAULT_JUDGE_TIMEOUT,
                       max_tokens: Approval::Judge::MAX_TOKENS, history: Approval::Judge::History::Off)
          @provider = provider
          @built_with = { model:, extra:, slots:, timeout:, history: }
          @max_tokens = max_tokens
        end

        # Answered without building the judge, so the rung can name the model on a record it writes.
        #
        # @return [String] the model the next judged call asks
        def model = current(@built_with.fetch(:model))

        # @return [String, nil] what the judge's next call sends, for the rung to digest; nil where the judge
        #   cannot be built, which the call that follows faults on
        def prompt(**question) = guarded(nil) { built.prompt(**question) }

        # A judge that cannot be built is a fault like any other the judge has,
        # so the call goes to a human rather than out of the rung as a raise.
        #
        # @param question [Hash] the requester, tool and input being judged
        # @yieldparam why [String] what went wrong, when the judge faults
        # @return [Symbol] the judge's verdict, or `:fault`
        def call(**question, &on_fault) = guarded(:fault, on_fault) { built.call(**question, &on_fault) }

        private

        def guarded(otherwise, on_fault = nil)
          yield
        rescue StandardError => e
          on_fault&.call("#{e.class}: #{e.message}")
          otherwise
        end

        def built
          @built ||= Approval::Judge.new(provider: @provider.call, max_tokens: current(@max_tokens), **@built_with)
        end

        def current(value) = value.respond_to?(:call) ? value.call : value
      end
    end
  end
end
