# frozen_string_literal: true

require "webmock/rspec"

# The real ollama-cloud usage-limit 429, as probed: JSON body, no retry-after,
# no rate-limit headers. Streamed, Faraday empties the body before the error
# middleware sees it.
RSpec.describe Lain::Provider::Ollama, :webmock do
  let(:url) { "http://localhost:11434/api/chat" }
  let(:quota_body) do
    JSON.generate("error" => "you (someone) have reached your session usage limit, upgrade for higher limits: " \
                             "https://ollama.com/upgrade or add usage credits: https://ollama.com/settings (ref: abc)")
  end

  def request(stream:)
    Lain::Request.new(model: "qwen3:4b", max_tokens: 64, stream:, messages: [{ role: "user", content: "hi" }])
  end

  def failure_of
    yield
  rescue StandardError => e
    e
  end

  def reply(body)
    { status: 429, body:, headers: { "Content-Type" => "application/json" } }
  end

  describe "on the hosted endpoint" do
    after { Lain::Provider::Admission.reset! }

    let(:base) { "https://cloud-#{SecureRandom.hex(4)}.example" }
    let(:balance) do
      { included: { session: { remaining_percent: 0, resets_at: "2026-11-24T16:00:00Z" },
                    weekly: { remaining_percent: 67.87, resets_at: "2026-11-30T00:00:00Z" } },
        purchased: { balance_usd: 0 } }
    end

    def cloud(**) = described_class.cloud(api_key: "sk-test", api_base: base, **)

    def limited(stream:)
      stub_request(:post, "#{base}/api/chat").to_return(reply(quota_body))
      failure_of { cloud.complete(request(stream:)) }
    end

    where(:stream) { [[true], [false]] }
    with_them do
      it "dates the limit from the balance endpoint for that stream setting" do
        stub_request(:get, "#{base}/api/balance")
          .with(headers: { "Authorization" => "Bearer sk-test" })
          .to_return(status: 200, body: JSON.generate(balance), headers: { "Content-Type" => "application/json" })

        error = limited(stream:)

        expect(Lain::Agent::StopReason.reset_at(error)).to eq("2026-11-24T16:00:00Z")
        expect(Lain::Agent::StopReason.window(error)).to eq("session")
      end

      it "leaves the limit undated when the balance endpoint fails for that stream setting" do
        stub_request(:get, "#{base}/api/balance").to_return(status: 500, body: "boom")

        error = limited(stream:)

        expect([Lain::Agent::StopReason.for(error), Lain::Agent::StopReason.reset_at(error)]).to eq([:quota, nil])
      end
    end

    it "notes a failed balance lookup on the sink, naming no key" do
      sink = StringIO.new
      stub_request(:get, "#{base}/api/balance").to_return(status: 500, body: "boom")
      stub_request(:post, "#{base}/api/chat").to_return(reply(quota_body))

      failure_of { cloud(sink:).complete(request(stream: false)) }

      expect(sink.string).to include("ollama balance lookup failed").and(satisfy { |text| !text.include?("sk-test") })
    end

    it "stops at one balance lookup when the balance endpoint itself answers a usage-limit 429" do
      stub_request(:post, "#{base}/api/chat").to_return(reply(quota_body))
      balance_stub = stub_request(:get, "#{base}/api/balance").to_return(reply(quota_body))

      error = failure_of { cloud.complete(request(stream: false)) }

      expect(Lain::Agent::StopReason.for(error)).to eq(:quota)
      expect(balance_stub).to have_been_requested.once
    end

    it "does not ask the balance endpoint of a local server" do
      stub_request(:post, url).to_return(reply(quota_body))
      balance_stub = stub_request(:get, "http://localhost:11434/api/balance")

      failure_of { described_class.new(config: zero_retry_config).complete(request(stream: false)) }

      expect(balance_stub).not_to have_been_requested
    end
  end

  [true, false].each do |stream|
    context "when streaming is #{stream}" do
      it "raises a quota error and does not retry a usage-limit 429" do
        stub = stub_request(:post, url).to_return(reply(quota_body))

        error = failure_of { described_class.new(config: zero_retry_config).complete(request(stream:)) }

        expect(Lain::Agent::StopReason.for(error)).to eq(:quota)
        expect(Lain::Agent::StopReason.detail(error)).to include("session usage limit")
        expect(stub).to have_been_requested.once
      end

      it "still retries a per-minute rate limit" do
        stub = stub_request(:post, url).to_return(reply('{"error":"rate limit exceeded"}'))

        error = failure_of { described_class.new(config: zero_retry_config(max_retries: 2)).complete(request(stream:)) }

        expect(Lain::Agent::StopReason.for(error)).to eq(:transport)
        expect(stub).to have_been_requested.times(3)
      end
    end
  end
end
