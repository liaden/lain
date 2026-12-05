# frozen_string_literal: true

require "json"

module Lain
  class Provider
    # The OpenAI-compatible `/v1/chat/completions` arm for one patched
    # llama-server, one model per server.
    #
    # One server holds one model, so there is no residency to hold and no
    # hosted deployment to dial; the only deployment is the loopback one. A
    # retry rotates the spool frame, so a severed attempt and its replacement
    # are two frames and the Response is built from the second alone.
    class LlamaServer < Provider
      include Encoding
      include Decoding
      include ErrorWrapping.under(Lain::Error)
      include Admitted

      # The server's refusal of a prompt that does not fit the context it was
      # started with. Still an {APIStatusError}, so a rescue of this arm's
      # failures catches it; also a {Lain::WindowExceeded}, so readers that act
      # on the exact figures need not know which provider spoke.
      class WindowExceededError < APIStatusError
        include Lain::WindowExceeded
      end

      EXCEEDED = "exceed_context_size_error"

      # Counts past ten digits are no window anyone serves; one bound is applied to the
      # body's counts and the sentence's alike, so the two cannot disagree.
      MAX_COUNT = 9_999_999_999

      SENTENCE = /request \((?<prompt>\d+) tokens\) exceeds the available context size \((?<window>\d+) tokens\)/

      DEFAULT_MODEL = "qwen3.8:27b"

      # Exactly `.new`, but a deployment is refused: the factory names the loopback one.
      #
      # @param options [Hash] forwarded verbatim to {#initialize}
      # @option options [String] :api_base override the base this arm dials
      # @raise [ArgumentError] when `options` names a deployment
      def self.local(**options)
        if options.key?(:deployment)
          raise ArgumentError, "LlamaServer.local already states its deployment; pass deployment: to .new instead"
        end

        new(**options)
      end

      # @param transport [#sync_post, #stream] injected in specs; a real {Transport} otherwise
      # @param config [Provider::HTTP::Configuration, nil] taken as given; built from the deployment otherwise
      # @param channel [Lain::Channel] where the retry tap narrates retries
      # @param retries [RetryTap, nil] injected in specs
      # @param sink [Lain::Sink] where the transport's log lines go
      # @param api_base [String, nil] overrides the base the deployment resolves, applied after it
      # @param queue [Boolean] whether a round trip may wait for {Admission} to free a slot
      # @param journal [#<<] where a wait, a truncated stream and a malformed reply are recorded
      # @param deployment [Deployment] where this server is; loopback by default
      # @param spool [#open_frame, nil] where each round trip's raw response bytes are teed
      # @param http_middleware [Array<Array>] `[klass, *args, kwargs]` entries, for a config built here
      # @raise [ArgumentError] when `retries:` and `spool:` are both given, since the
      #   tap owns the spool and an injected tap would silently drop it
      def initialize(transport: nil, config: nil, channel: Channel::Null.instance, retries: nil,
                     sink: Sink::Null.new, api_base: nil, queue: true, journal: Channel::Null::INSTANCE,
                     deployment: Deployment.local, spool: nil, http_middleware: [])
        super()
        raise ArgumentError, Ollama::RETRIES_OWN_THE_SPOOL if retries && spool

        @queue = queue
        @journal = journal
        @deployment = deployment
        @http_middleware = http_middleware
        @retries = retries || RetryTap.new(channel:, journal:, spool: spool || Spool::Null.new)
        @config = journaled_retries(config || build_config(api_base:))
        @transport = transport || Transport.new(@config, sink:)
      end

      def capabilities = @deployment.capabilities

      def cache_profile = @deployment.cache_profile

      # One round trip into a neutral Response. Streaming and non-streaming
      # converge on the same body Hash, so both decode through one #build_response.
      #
      # {Admission} is taken here, outside the stall clock and inside the retry
      # loop, for the reasons {Ollama#complete} gives: a request queued below
      # this point would hold an armed clock while nothing is sending, and a
      # retrying round trip must keep its slot across attempts.
      def complete(request)
        witness = ErrorWrapping::WireWitness.new
        admitted do
          wrapping_errors(witness) do
            build_response(dispatch(request, witness), request.max_tokens, @journal)
          end
        end
      end

      private

      # A streamed failure leaves the response body empty, so the counts fall back to the
      # sentence llama.cpp words them in.
      def wrap_error(error)
        wrapped = super
        refusal = wrapped.is_a?(APIStatusError) && window_exceeded(error.response, wrapped.message)
        refusal ? WindowExceededError.new(wrapped.message, status: wrapped.status, **refusal) : wrapped
      end

      def window_exceeded(response, message)
        detail = error_detail(response.respond_to?(:body) ? response.body : nil)
        detail = sentence_detail(message) if detail.empty?
        return nil unless detail["type"] == EXCEEDED

        prompt_tokens, window_tokens = detail.values_at("n_prompt_tokens", "n_ctx")
        return nil unless [prompt_tokens, window_tokens].all? { |count| counted?(count) }

        { prompt_tokens:, window_tokens:, source: "llama-server" }
      end

      def counted?(count) = count.is_a?(Integer) && count.between?(1, MAX_COUNT)

      def sentence_detail(message)
        counts = SENTENCE.match(message.to_s)
        return {} if counts.nil?

        { "type" => EXCEEDED, "n_prompt_tokens" => counts[:prompt].to_i, "n_ctx" => counts[:window].to_i }
      end

      def error_detail(body)
        parsed = body.is_a?(String) ? JSON.parse(body) : body
        detail = parsed.is_a?(Hash) ? parsed["error"] : nil
        detail.is_a?(Hash) ? detail : {}
      rescue JSON::ParserError
        {}
      end

      def queue_for_capacity? = @queue

      def wait_journal = @journal

      def admission = Admission.for(endpoint: admission_endpoint, width: admission_width)

      def resolved_endpoint = @config.llama_server_api_base || Transport::DEFAULT_API_BASE

      def dispatch(request, witness)
        frame = @retries.open_frame(request_digest: request.digest, stream: request.stream)
        request.stream ? stream_body(request, frame, witness) : sync_body(request, frame, witness)
      end

      def sync_body(request, frame, witness)
        attempt = @retries.open_attempt.witnessed_by(witness).narrowing(admission)
        @transport.sync_post(encode(request), attempt:, frame:).body || {}
      end

      # The assembler's reset is the retry's discard, so the Response is built
      # from the surviving attempt alone.
      def stream_body(request, frame, witness)
        assembler = StreamAssembler.new
        attempt = @retries.open_attempt { assembler.reset }.witnessed_by(witness).narrowing(admission)
        @transport.stream(encode(request), attempt:, frame:) { |chunk| assembler.feed(chunk) }
        assembler.result.tap { note_truncated_stream(assembler, request) }
      rescue JSON::ParserError => e
        raise APIError, "corrupt event in stream: #{e.message}"
      end

      def note_truncated_stream(assembler, request)
        reading = assembler.truncation
        return if reading.nil?

        @journal << Telemetry::TruncatedStream.new(**reading, request_digest: request.digest)
      end

      # The api_base is applied after the deployment, or the deployment's own
      # base would silently win.
      def build_config(api_base:)
        config = @deployment.apply(Provider::HTTP::Configuration.new)
        config.llama_server_api_base = api_base unless api_base.nil?
        config.http_middleware = @http_middleware
        config
      end

      # Faraday's middleware stack is snapshotted when the transport is built, so the
      # tap's retry block has to be on the config before then.
      def journaled_retries(config)
        config.dup.tap do |wired|
          wired.retry_block = @retries.retry_block(then_call: config.retry_block)
          wired.exhausted_retries_block ||= @retries.exhausted_block
        end
      end
    end
  end
end
