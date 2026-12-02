# frozen_string_literal: true

require "json"

module Lain
  module LlamaRdna
    # What a llama-server answers, as the few words the commands need. The
    # transport is the one the provider uses, so the two cannot disagree on a
    # base URL or on what a 503 means.
    class Probe
      # @param api_base [String] a loopback URL
      def initialize(api_base:)
        config = Provider::HTTP::Configuration.new.tap { |c| c.llama_server_api_base = api_base }
        @transport = Provider::LlamaServer::Transport.new(config)
      end

      # @return [Symbol] :ready, :loading (a 503 while the weights load) or :down
      def health
        @transport.health.status == 200 ? :ready : :loading
      rescue Provider::HTTP::ServiceUnavailableError
        :loading
      rescue Provider::HTTP::Error, Faraday::Error, SystemCallError
        :down
      end

      # @return [Integer, nil] the context window served, nil when the answer is not a whole number
      def window
        body = @transport.props.body
        body = JSON.parse(body) if body.is_a?(String)
        settings = body["default_generation_settings"] if body.is_a?(Hash)
        figure = settings["n_ctx"] if settings.is_a?(Hash)
        Integer(figure.to_s, 10, exception: false)&.then { |count| count if count.positive? }
      rescue Provider::HTTP::Error, Faraday::Error, SystemCallError, JSON::ParserError
        nil
      end
    end
  end
end
