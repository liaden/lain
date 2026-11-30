# frozen_string_literal: true

module Lain
  class Provider
    class LlamaServer < Provider
      Deployment = Data.define

      # The one arm llama-server has: a loopback server holding no credential,
      # with the same patient envelope as local ollama (a model may think for
      # minutes). Named as a deployment so the provider reads its numbers from
      # one place, as the ollama arms do.
      class Deployment
        CAPABILITIES = %i[streaming structured_output].freeze
        NO_AUTHORIZATION = {}.freeze

        def self.local = new

        def api_base = Transport::DEFAULT_API_BASE

        def headers = NO_AUTHORIZATION

        def capabilities = CAPABILITIES

        def cache_profile = CacheProfile::NO_CACHING

        def request_timeout = Ollama::Deployment::LOCAL_REQUEST_TIMEOUT

        def max_retries = Ollama::Deployment::LOCAL_MAX_RETRIES

        def stream_stall_timeout = request_timeout - Ollama::Deployment::STALL_MARGIN

        # @param config [Provider::HTTP::Configuration]
        # @return [Provider::HTTP::Configuration] the same object
        def apply(config)
          config.llama_server_api_base = api_base
          config.request_timeout = request_timeout
          config.max_retries = max_retries
          config.stream_stall_timeout = stream_stall_timeout unless stall_env_set?
          config
        end

        private

        def stall_env_set? = !Blankness.blank?(ENV.fetch(Ollama::Deployment::STALL_ENV, nil))
      end
    end
  end
end
