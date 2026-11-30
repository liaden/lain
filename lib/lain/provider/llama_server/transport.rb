# frozen_string_literal: true

module Lain
  class Provider
    class LlamaServer < Provider
      # The vendored HTTP stack pointed at one llama-server's OpenAI-compatible
      # chat route. It posts the payload as given and yields raw bytes; SSE
      # reassembly belongs to the stream assembler, so an error frame on a 200
      # reaches the block like any other frame.
      #
      # A non-2xx streamed body is the one thing read here, through
      # {Ollama::StreamedFailure}: its JSON error body is gone from the env by
      # the time the error middleware asks, and the shape is the same as ollama's.
      class Transport < Provider::HTTP::Provider
        COMPLETION_PATH = "v1/chat/completions"
        HEALTH_PATH = "health"
        PROPS_PATH = "props"
        SLOTS_PATH = "slots"
        MODELS_PATH = "v1/models"
        DEFAULT_API_BASE = "http://127.0.0.1:8099"

        # A probe that cannot answer promptly has answered; a dead server must not cost a completion's retries.
        PROBE_TIMEOUT_SECONDS = 2

        # `attempt` and `frame` ride the request context so {Ollama::RetryTap} reaches this
        # request's pair off the retried env, keeping the transport retry-blind.
        def sync_post(payload, headers = {}, attempt: Ollama::RetryTap::Attempt.new, frame: Spool::Null::Frame.new)
          terminating(frame) do
            connection.post(COMPLETION_PATH, payload) do |req|
              req.headers = headers.merge(req.headers) unless headers.empty?
              req.options.context = (req.options.context || {}).merge(retry_attempt: attempt, wal_frame: frame)
            end
          end
        end

        def stream(payload, headers = {}, attempt: Ollama::RetryTap::Attempt.new, frame: Spool::Null::Frame.new,
                   &on_chunk)
          failure = Ollama::StreamedFailure.new(self)
          terminating(frame) do
            connection.post(COMPLETION_PATH, payload) do |req|
              req.headers = headers.merge(req.headers) unless headers.empty?
              req.options.context = (req.options.context || {}).merge(retry_attempt: attempt, wal_frame: frame,
                                                                      streamed_failure: failure)
              install_on_data(req, failure, frame, &on_chunk)
            end
          end
        end

        # The streamed body is gone from the env by the time the error middleware asks, so the message
        # comes from the failure kept on the request context; that alone names the error, with its real status.
        def parse_error(response)
          super || streamed_failure_of(response)&.message
        end

        def streamed_failure_of(response)
          return unless response.respond_to?(:request)

          response.request&.context&.dig(:streamed_failure)
        end

        def health = probe_connection.get(HEALTH_PATH)

        def props = probe_connection.get(PROPS_PATH)

        def slots = probe_connection.get(SLOTS_PATH)

        def models = probe_connection.get(MODELS_PATH)

        # The same vendored stack with only the budget changed, so error mapping cannot drift from the completion path.
        def probe_connection
          @probe_connection ||= Provider::HTTP::Connection.new(self, probe_config, sink: @sink)
        end

        def api_base = @config.llama_server_api_base || DEFAULT_API_BASE

        def headers = {}

        def local? = Provider::Admission::Endpoint.local?(api_base)

        def remote? = !local?

        private

        # Closes on both exits: a buffered frame reaches the file only through `close`.
        def terminating(frame)
          result = yield
          frame.close(complete: true)
          result
        rescue StandardError
          frame.close(complete: false)
          raise
        end

        def probe_config
          @config.dup.tap do |config|
            config.max_retries = 0
            config.http_middleware = [].freeze
            config.request_timeout = PROBE_TIMEOUT_SECONDS
          end
        end

        # The failed arm only accumulates: the vendored handler would guess a status for it,
        # and a guessed 500 is retried.
        # The frame is fed before the block so the WAL records the wire, not what survived parsing.
        def install_on_data(req, failure, frame, &on_chunk)
          handler = Provider::HTTP::Streaming::FaradayHandlers.build(
            on_chunk: lambda { |chunk, _env|
              frame.append(chunk)
              yield(chunk)
            },
            on_failed_response: ->(chunk, _env) { failure.feed(chunk) }
          )
          assign_on_data(req, handler)
        end

        class << self
          def configuration_options = %i[llama_server_api_base]
        end
      end
    end
  end
end

Lain::Provider::HTTP::Configuration.register_provider_options(
  Lain::Provider::LlamaServer::Transport.configuration_options
)
