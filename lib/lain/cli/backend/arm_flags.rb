# frozen_string_literal: true

module Lain
  module CLI
    class Backend
      # What each arm does with the flags a chat was given: which sampler keys
      # ride the Request's `extra`, which a refusal or a model drops, and which
      # the arm cannot take at all. {Backend} asks one of these rather than
      # branching on the provider name in every method.
      class ArmFlags
        # A `--num-ctx` a llama-server cannot take: its window is fixed at
        # launch, so the flag would be accepted, shown in the session header
        # and never reach the wire.
        class UnsendableNumCtx < Error; end

        # @param options [Hash] the flags as typed
        # @param backend [Backend] asked for the run's profile, model, thinking level and keep-alive,
        #   each only by the arm that needs it, so no arm probes for another's
        # @option options [Numeric] :temperature the sampling temperature
        # @option options [Integer] :seed the sampling seed
        def initialize(options:, backend:)
          @options = options
          @backend = backend
        end

        # @return [Hash{String=>Object}] what the Request's `extra` carries, nils dropped
        def sampler_extra
          case profile.provider
          when *OllamaTier::NAMES then ollama
          when LlamaServerTier::NAME then llama_server
          else hosted
          end
        end

        # @return [Array<String>] the sampling flags a hosted model refuses
        def dropped = flags.keys - hosted.keys

        # @param requested [Integer, nil] `--num-ctx` after its shape was checked
        # @raise [UnsendableNumCtx] when one was given to a llama-server chat
        def refuse_num_ctx(requested)
          return unless requested && profile.provider == LlamaServerTier::NAME

          raise UnsendableNumCtx, "--num-ctx #{requested} cannot be sent to a llama-server: its window is " \
                                  "fixed at launch by its -c flag"
        end

        private

        def profile = @backend.run_profile

        def flags = { "temperature" => @options[:temperature], "seed" => @options[:seed] }.compact

        def hosted = flags.except(*Provider::AnthropicEncoding.refused_sampling(@backend.model, flags))

        # A server fixes its runner at launch, so only the keys its encoder takes per request travel.
        def llama_server
          Provider::LlamaServer::Encoding::SAMPLER_KEYS.to_h { |key| [key, @options[key.to_sym]] }
                                                       .merge(@backend.thinking.extra).compact
        end

        # `num_ctx` stays opt-in (a flag nobody set adds nothing), while `num_batch` is always sent:
        # {DEFAULT_NUM_BATCH} fills it when neither flag nor environment did. `keep_alive` lives outside
        # `options` on the wire, so it joins after the sampler loop. `nil` is the only absence, so a
        # `--temperature 0` or `--seed 0` survives the compact.
        def ollama
          runner = profile.to_options
          extra = Provider::Ollama::Encoding::SAMPLER_KEYS.to_h do |key|
            [key, runner.fetch(key.to_sym) { @options[key.to_sym] }]
          end
          extra["num_batch"] = DEFAULT_NUM_BATCH if extra["num_batch"].nil?
          extra.merge(Provider::Ollama::Encoding::KEEP_ALIVE_KEY => @backend.keep_alive,
                      **@backend.thinking.extra).compact
        end
      end
    end
  end
end
