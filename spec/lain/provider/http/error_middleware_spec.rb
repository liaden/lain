# frozen_string_literal: true

# Ported near-verbatim from ruby_llm 1.16.0 (2cf34b9),
# spec/ruby_llm/error_middleware_spec.rb. Only the namespace changed
# (RubyLLM:: -> Lain::Provider::HTTP::); `.parse_error`'s status-dispatch
# behavior (including the 400/429 context-length sniff) is unchanged even
# though its implementation was refactored away from a ten-branch `case`
# with an inline `rubocop:disable` -- these examples are exactly what
# proves the refactor preserved behavior.
RSpec.describe Lain::Provider::HTTP::ErrorMiddleware do
  describe ".parse_error" do
    let(:provider) { instance_double(Lain::Provider::HTTP::Provider, parse_error: "provider error") }

    it "maps 502 to ServiceUnavailableError" do
      response = Struct.new(:status, :body).new(502, '{"error":{"message":"down"}}')

      expect do
        described_class.parse_error(provider:, response:)
      end.to raise_error(Lain::Provider::HTTP::ServiceUnavailableError)
    end

    it "maps 503 to ServiceUnavailableError" do
      response = Struct.new(:status, :body).new(503, '{"error":{"message":"down"}}')

      expect do
        described_class.parse_error(provider:, response:)
      end.to raise_error(Lain::Provider::HTTP::ServiceUnavailableError)
    end

    it "maps 504 to ServiceUnavailableError" do
      response = Struct.new(:status, :body).new(504, '{"error":{"message":"timeout"}}')

      expect do
        described_class.parse_error(provider:, response:)
      end.to raise_error(Lain::Provider::HTTP::ServiceUnavailableError)
    end

    it "maps context-length-like 429 errors to ContextLengthExceededError" do
      response = Struct.new(:status, :body).new(429, '{"error":{"message":"Request too large for model"}}')
      provider = instance_double(Lain::Provider::HTTP::Provider, parse_error: "Request too large for model")

      expect do
        described_class.parse_error(provider:, response:)
      end.to raise_error(Lain::Provider::HTTP::ContextLengthExceededError)
    end

    it "keeps regular 429 errors as RateLimitError" do
      response = Struct.new(:status, :body).new(429, '{"error":{"message":"Rate limit exceeded"}}')
      provider = instance_double(Lain::Provider::HTTP::Provider, parse_error: "Rate limit exceeded")

      expect do
        described_class.parse_error(provider:, response:)
      end.to raise_error(Lain::Provider::HTTP::RateLimitError)
    end

    it "maps a usage-limit 429 to QuotaError, which is not a RateLimitError" do
      message = "you have reached your session usage limit"
      response = Struct.new(:status, :body).new(429, %({"error":"#{message}"}))
      provider = instance_double(Lain::Provider::HTTP::Provider, parse_error: message)

      expect { described_class.parse_error(provider:, response:) }
        .to raise_error(Lain::Provider::HTTP::QuotaError, message) { |error|
          expect(error).not_to be_a(Lain::Provider::HTTP::RateLimitError)
        }
    end

    describe "a usage limit that names the account" do
      let(:message) do
        "you (someone) have reached your session usage limit, upgrade for higher limits (ref: x)"
      end
      let(:aliased) { "you (<lain:account>) have reached your session usage limit, upgrade for higher limits (ref: x)" }
      let(:provider) { instance_double(Lain::Provider::HTTP::Provider, parse_error: message) }

      it "raises it with the account aliased" do
        response = Struct.new(:status, :body).new(429, %({"error":"#{message}"}))

        expect { described_class.parse_error(provider:, response:) }
          .to raise_error(Lain::Provider::HTTP::QuotaError) { |error|
            expect([error.message, Lain::Agent::StopReason.for(error)]).to eq([aliased, :quota])
          }
      end

      it "raises it aliased on the streamed path too" do
        failure = Lain::Provider::Ollama::StreamedFailure.new(provider)
        failure.feed(%({"error":"#{message}"}))
        first = Lain::Provider::HTTP::Error.new(Struct.new(:status, :body).new(429, nil), nil)

        expect { failure.reraise(first) }
          .to raise_error(Lain::Provider::HTTP::QuotaError) { |error|
            expect([error.message, Lain::Agent::StopReason.for(error)]).to eq([aliased, :quota])
          }
      end
    end

    describe "the account alias leaves other text alone" do
      def raised(status, message)
        response = Struct.new(:status, :body).new(status, "")
        provider = instance_double(Lain::Provider::HTTP::Provider, parse_error: message)
        described_class.parse_error(provider:, response:)
      rescue Lain::Provider::HTTP::Error => e
        e
      end

      it "keeps a parenthesised 'you' that is not the usage-limit sentence" do
        error = raised(403, "Make sure you (or your admin) have access")

        expect([error.class, error.message]).to eq([Lain::Provider::HTTP::ForbiddenError,
                                                    "Make sure you (or your admin) have access"])
      end

      it "keeps a rate-limit text a RateLimitError, text intact" do
        message = "Rate limit: you (50 req/min) are over the cap per min"
        error = raised(429, message)

        expect([error.class, error.message]).to eq([Lain::Provider::HTTP::RateLimitError, message])
      end

      it "still raises the classified error for a Hash message" do
        expect(raised(500, { "detail" => "boom" })).to be_a(Lain::Provider::HTTP::ServerError)
      end

      it "still raises the classified error for an Integer message" do
        expect(raised(500, 42)).to be_a(Lain::Provider::HTTP::ServerError)
      end
    end

    it "reads a quota ahead of the context-length patterns" do
      message = "monthly quota: input tokens exhausted"
      response = Struct.new(:status, :body).new(429, message)
      provider = instance_double(Lain::Provider::HTTP::Provider, parse_error: message)

      expect { described_class.parse_error(provider:, response:) }
        .to raise_error(Lain::Provider::HTTP::QuotaError)
    end

    [
      "rate limit: input tokens per minute",
      "This request would exceed the rate limit for your organization of 30,000 input tokens per minute",
      "Rate limit reached for gpt-4 in organization org-x on tokens per min (TPM): Limit 10000, Used 9000"
    ].each do |message|
      it "keeps the per-minute 429 #{message[0, 40].inspect} a retried RateLimitError" do
        response = Struct.new(:status, :body).new(429, message)
        provider = instance_double(Lain::Provider::HTTP::Provider, parse_error: message)

        expect { described_class.parse_error(provider:, response:) }
          .to raise_error(Lain::Provider::HTTP::RateLimitError)
      end
    end

    it "reads a usage limit as a quota even when the text also says rate limit" do
      message = "You've hit your usage limit. Rate limit resets in 3 hours"
      response = Struct.new(:status, :body).new(429, message)
      provider = instance_double(Lain::Provider::HTTP::Provider, parse_error: message)

      expect { described_class.parse_error(provider:, response:) }
        .to raise_error(Lain::Provider::HTTP::QuotaError)
    end

    it "keeps a concurrency 429 a RateLimitError" do
      message = "too many concurrent requests"
      response = Struct.new(:status, :body).new(429, message)
      provider = instance_double(Lain::Provider::HTTP::Provider, parse_error: message)

      expect { described_class.parse_error(provider:, response:) }
        .to raise_error(Lain::Provider::HTTP::RateLimitError)
    end

    it "maps context-length-like 400 errors to ContextLengthExceededError" do
      msg = "This model's maximum context length is 8192 tokens."
      response = Struct.new(:status, :body).new(400, %({"error":{"message":"#{msg}"}}))
      provider = instance_double(Lain::Provider::HTTP::Provider, parse_error: msg)

      expect do
        described_class.parse_error(provider:, response:)
      end.to raise_error(Lain::Provider::HTTP::ContextLengthExceededError)
    end

    it "maps Anthropic's 'prompt is too long' 400 error to ContextLengthExceededError" do
      msg = "prompt is too long: 209025 tokens > 200000 maximum"
      response = Struct.new(:status, :body).new(400, %({"error":{"message":"#{msg}"}}))
      provider = instance_double(Lain::Provider::HTTP::Provider, parse_error: msg)

      expect do
        described_class.parse_error(provider:, response:)
      end.to raise_error(Lain::Provider::HTTP::ContextLengthExceededError)
    end

    it "keeps regular 400 errors as BadRequestError" do
      response = Struct.new(:status, :body).new(400, '{"error":{"message":"Invalid model specified"}}')
      provider = instance_double(Lain::Provider::HTTP::Provider, parse_error: "Invalid model specified")

      expect do
        described_class.parse_error(provider:, response:)
      end.to raise_error(Lain::Provider::HTTP::BadRequestError)
    end

    it "maps 410 to an error saying the model was retired and naming it" do
      msg = "glm-5.1 was retired at 2026-09-25"
      response = Struct.new(:status, :body).new(410, %({"error":"#{msg}"}))
      provider = instance_double(Lain::Provider::HTTP::Provider, parse_error: msg)

      expect { described_class.parse_error(provider:, response:) }
        .to raise_error(Lain::Provider::HTTP::Error, /retired.*glm-5\.1/i)
    end

    it "still says retired when the body names nothing" do
      response = Struct.new(:status, :body).new(410, "")
      provider = instance_double(Lain::Provider::HTTP::Provider, parse_error: nil)

      expect { described_class.parse_error(provider:, response:) }
        .to raise_error(Lain::Provider::HTTP::Error, /retired/i)
    end
  end
end
