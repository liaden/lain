# frozen_string_literal: true

module Lain
  module CLI
    class Backend
      # What `--provider llama-server` means: one patched server on the loopback,
      # holding no credential, so unlike {OllamaTier} there is nothing to probe
      # at construction and no key for a wrong host to receive. Its own object,
      # and not a third name on {OllamaTier}, because ollama's two arms share a
      # protocol and a credential rule that this arm shares neither of.
      #
      # `--api-base` is its to use only when {BaseClaim.claims?} says so, the
      # one place that knows which arms own a base.
      class LlamaServerTier
        NAME = "llama-server"

        # A CLASS method for {OllamaTier.default_model}'s reason: {Backend#model}
        # is read per turn and must not build a tier to answer.
        def self.default_model = Provider::LlamaServer::DEFAULT_MODEL

        # @param api_base [String, nil] the base that applies to THIS arm,
        #   already decided by {BaseClaim.claims?} and validated by {Endpoint}
        def initialize(api_base: nil)
          @api_base = api_base
        end

        # What a fan-out may assume: the width of the admission gate on this
        # server's endpoint, which is one for a local server unless declared.
        #
        # @return [String]
        def concurrency
          width = Provider::Admission.for(endpoint: admission_endpoint).width
          return "has no concurrency limit that lain enforces" if width.infinite?
          return "serves 1 request at a time (one server, one model), so spawn researchers one at a time" if width == 1

          "runs #{width} requests at once, so spawn at most #{width} researchers at a time"
        end

        # @param channel [Lain::Channel] where retries and stalls are narrated
        # @param queue [Boolean] the caller's willingness to wait for a slot
        # @param journal [#<<] where a {Telemetry::ProviderWait} lands
        # @param spool [#open_frame] the run's response WAL
        # @param http_middleware [Array<Array>] `[klass, *args, kwargs]` entries for the chat connection
        # @return [Provider::LlamaServer]
        def provider(channel:, queue:, journal:, spool: Provider::Spool::Null.new, http_middleware: [])
          Provider::LlamaServer.local(api_base: @api_base, channel:, queue:, journal:, spool:, http_middleware:)
        end

        private

        def admission_endpoint
          provider(channel: Channel::Null.instance, queue: true, journal: Channel::Null.instance).admission_endpoint
        end
      end
    end
  end
end
