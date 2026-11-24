# frozen_string_literal: true

# Vendored from ruby_llm 1.16.0 (2cf34b9), lib/ruby_llm/error_middleware.rb.
# Registered under :lain_provider_http_errors instead of :llm_errors, so the
# global Faraday::Middleware registry never collides with an actual ruby_llm
# install. `.parse_error`'s status dispatch was a ten-branch `case` carrying an
# inline `rubocop:disable Metrics/PerceivedComplexity`; CLAUDE.md forbids
# disabling Metrics cops here, so it is a lookup table plus one collaborator
# instead. Behavior, including the 400/429 context-length sniff, is unchanged.

require "faraday"

module Lain
  class Provider
    module HTTP
      # Faraday middleware that maps provider-specific API errors to our own.
      class ErrorMiddleware < Faraday::Middleware
        # @param app [#call] the next Faraday middleware in the stack
        # @param options [Hash] the middleware's own configuration
        # @option options [Provider::HTTP::Provider] :provider the provider whose
        #   `parse_error` reads a failed body; the only key read here
        def initialize(app, options = {})
          super(app)
          @provider = options[:provider]
        end

        def call(env)
          @app.call(env).on_complete do |response|
            self.class.parse_error(provider: @provider, response: response)
          end
        end

        class << self
          STRONG_QUOTA = /usage limit|quota|credits/i

          # Alone it is ambiguous: OpenAI words a per-minute limit "Rate limit reached".
          WEAK_QUOTA = /limit reached/i

          # A per-minute window is a rate limit however it words the tokens it counted.
          RATE_WINDOW = /rate[\s_-]?limit|per[\s-]?min|\bTPM\b|\bRPM\b/i

          # A host's usage-limit text names the signed-in account, which must not reach a journal or a model.
          ACCOUNT_NAME = /\byou \([^)]*\)(?= have reached)/
          ACCOUNT_ALIAS = "you (<lain:account>)"

          CONTEXT_LENGTH_PATTERNS = [
            /context length/i,
            /context window/i,
            /maximum context/i,
            /request too large/i,
            /too many tokens/i,
            /token count exceeds/i,
            /input[_\s-]?token/i,
            /input or output tokens? must be reduced/i,
            /reduce the length of messages/i,
            /prompt is too long/i
          ].freeze

          # Only 400 and 429 are ever reinterpreted as a context-length problem --
          # Anthropic and OpenAI-alikes both surface it as one of these two codes.
          CONTEXT_SENSITIVE_STATUSES = [400, 429].freeze

          # A host answers 410 for a model it has withdrawn, which no retry cures.
          RETIRED_STATUS = 410

          STATUS_ERRORS = {
            400 => BadRequestError,
            401 => UnauthorizedError,
            402 => PaymentRequiredError,
            403 => ForbiddenError,
            429 => RateLimitError,
            500 => ServerError,
            529 => OverloadedError
          }.freeze

          STATUS_MESSAGES = {
            400 => "Invalid request - please check your input",
            401 => "Invalid API key - check your credentials",
            402 => "Payment required - please top up your account",
            403 => "Forbidden - you do not have permission to access this resource",
            429 => "Rate limit exceeded - please wait a moment",
            500 => "API server error - please try again",
            529 => "Service overloaded - please try again later"
          }.freeze

          def parse_error(provider:, response:)
            message = provider&.parse_error(response)
            status = response.status
            return message if success?(status)

            raise error_for(status, response, message, provider)
          end

          private

          def success?(status)
            (200..399).cover?(status)
          end

          def error_for(status, response, message, provider)
            shown = alias_account(message)
            return quota_error(response, shown, provider) if quota_exhausted?(status, message)
            return context_length_error(response, shown) if context_length_exceeded?(status, message)
            return unavailable_error(response, shown) if (502..504).cover?(status)
            return retired_error(response, shown) if status == RETIRED_STATUS

            klass = STATUS_ERRORS.fetch(status, Error)
            klass.new(response, shown || STATUS_MESSAGES[status] || "An unknown error occurred")
          end

          # Classification reads the raw text; only the text that is kept is aliased.
          def alias_account(message)
            message.is_a?(String) ? message.gsub(ACCOUNT_NAME, ACCOUNT_ALIAS) : message
          end

          # A provider that can date its own limit is asked, once, as the error is built.
          def quota_error(response, message, provider)
            QuotaError.new(response, message, reset: provider.respond_to?(:quota_reset) ? provider.quota_reset : nil)
          end

          def context_length_error(response, message)
            ContextLengthExceededError.new(response, message || "Context length exceeded")
          end

          def retired_error(response, message)
            Error.new(response, ["Model retired", message].compact.join(": "))
          end

          def unavailable_error(response, message)
            ServiceUnavailableError.new(response, message || "API server unavailable - please try again later")
          end

          def quota_exhausted?(status, message)
            text = message.to_s
            return false unless status == 429

            text.match?(STRONG_QUOTA) || (text.match?(WEAK_QUOTA) && !text.match?(RATE_WINDOW))
          end

          def context_length_exceeded?(status, message)
            return false unless CONTEXT_SENSITIVE_STATUSES.include?(status)
            return false if message.to_s.empty?
            return false if status == 429 && message.match?(RATE_WINDOW)

            CONTEXT_LENGTH_PATTERNS.any? { |pattern| message.match?(pattern) }
          end
        end
      end
    end
  end
end

Faraday::Middleware.register_middleware(lain_provider_http_errors: Lain::Provider::HTTP::ErrorMiddleware)
