# frozen_string_literal: true

require "json"
require "securerandom"

RSpec.describe Lain::Provider::LlamaServer do
  let(:fixtures) { Pathname(__dir__).join("../../fixtures/llama_server") }
  let(:chat_url) { "http://127.0.0.1:8099/v1/chat/completions" }
  let(:json) { { "Content-Type" => "application/json" } }

  def request(**overrides)
    Lain::Request.new(model: "m", max_tokens: 64, stream: false,
                      messages: [{ role: "user", content: "hi" }], **overrides)
  end

  it "loads as a Provider class" do
    expect(described_class).to be_a(Class).and(have_attributes(ancestors: include(Lain::Provider)))
  end

  describe "a sync round trip", :webmock do
    it "returns the Response with the text and usage, from one POST" do
      stub = stub_request(:post, chat_url).to_return(status: 200, headers: json,
                                                     body: fixtures.join("chat_sync.json").read)

      response = described_class.new(config: zero_retry_config).complete(request)

      expect(response.text).to start_with("Since the **zorbel** is a fictional fruit")
      expect(response.usage).to have_attributes(input_tokens: 24, output_tokens: 177)
      expect(stub).to have_been_requested.times(1)
    end

    it "dials the api_base it was given" do
      stub = stub_request(:post, "http://127.0.0.1:9123/v1/chat/completions")
             .to_return(status: 200, headers: json, body: fixtures.join("chat_sync.json").read)

      described_class.new(config: nil, api_base: "http://127.0.0.1:9123").complete(request)

      expect(stub).to have_been_requested.times(1)
    end

    it "tees the sync body into a complete llama-server-json frame" do
      in_tmpdir(prefix: "llama-wal") do |dir|
        path = File.join(dir, "session.wal")
        body = fixtures.join("chat_sync.json").read
        stub_request(:post, chat_url).to_return(status: 200, headers: json, body:)

        described_class.new(config: zero_retry_config, spool: Lain::Provider::ResponseWal.new(path)).complete(request)

        frame = Lain::Provider::ResponseWal.new(path).frames.to_a.fetch(0)
        expect([frame.complete?, frame.wire, frame.bytes]).to eq([true, "llama-server-json", body.b])
      end
    end

    it "is built by .local exactly as by .new" do
      stub_request(:post, chat_url).to_return(status: 200, headers: json, body: fixtures.join("chat_sync.json").read)

      expect(described_class.local(config: zero_retry_config).complete(request).text).to include("zorbel")
    end
  end

  describe "a request shaped like a real chat's", :webmock do
    let(:conversation) do
      [{ role: "user", content: "read it" },
       { role: "assistant", content: [{ type: "tool_use", id: "call_1", name: "read", input: { path: "a" } }] },
       { role: "user", content: [{ type: "tool_result", tool_use_id: "call_1", content: "file body" }] }]
    end

    it "sends the system prompt, the tool result and the assistant turn in one POST" do
      sent = []
      stub_request(:post, chat_url).to_return do |req|
        sent << JSON.parse(req.body)
        { status: 200, headers: json, body: fixtures.join("chat_sync.json").read }
      end

      described_class.new(config: zero_retry_config).complete(request(system: "be brief", messages: conversation))

      expect(sent.sole["messages"].map { _1.values_at("role", "content") })
        .to eq([["system", "be brief"], ["user", "read it"], ["assistant", ""], ["tool", "file body"]])
    end
  end

  describe "a prompt refused for not fitting the window", :webmock do
    def refused(stream:)
      described_class.new(config: zero_retry_config).complete(request(stream:))
      raise "expected a refusal"
    rescue described_class::APIStatusError => e
      e
    end

    where(:stream) { [[false], [true]] }
    with_them do
      it "raises the window error carrying both counts for that stream setting" do
        stub = stub_request(:post, chat_url).to_return(status: 400, headers: json,
                                                       body: fixtures.join("error_window_exceeded.json").read)

        error = refused(stream:)

        expect(error).to be_a(described_class::WindowExceededError).and be_a(Lain::WindowExceeded)
        expect(error).to have_attributes(prompt_tokens: 150_052, window_tokens: 32_768, status: 400,
                                         source: "llama-server")
        expect(error.message).to include("exceeds the available context size")
        expect(stub).to have_been_requested.times(1)
      end
    end

    it "leaves a context-size refusal without its counts the plain status error it was" do
      stub_request(:post, chat_url).to_return(
        status: 400, headers: json,
        body: JSON.generate("error" => { "code" => 400, "type" => "exceed_context_size_error", "message" => "too big" })
      )

      expect(refused(stream: false)).not_to be_a(Lain::WindowExceeded)
    end

    # Two readers once disagreed here: the body took any Integer, the sentence any digits.
    describe "a count past ten digits" do
      let(:huge) { 12_345_678_901_234_567_890_123 }

      def object_body(prompt: 150_052, window: 32_768)
        JSON.generate("error" => { "code" => 400, "type" => "exceed_context_size_error",
                                   "message" => sentence(prompt, window),
                                   "n_prompt_tokens" => prompt, "n_ctx" => window })
      end

      def sentence(prompt, window) = "request (#{prompt} tokens) exceeds the available context size (#{window} tokens)"

      def sentence_body(prompt:, window:) = JSON.generate("error" => sentence(prompt, window))

      where(:stream) { [[false], [true]] }
      with_them do
        it "is a plain status error on both readers for that stream setting" do
          stub_request(:post, chat_url).to_return(status: 400, headers: json, body: object_body(prompt: huge))
          from_object = refused(stream:)
          stub_request(:post, chat_url).to_return(status: 400, headers: json,
                                                  body: sentence_body(prompt: huge, window: 32_768))
          from_sentence = refused(stream:)

          expect([from_object, from_sentence]).to all(be_a(described_class::APIStatusError))
          expect([from_object, from_sentence]).not_to include(be_a(Lain::WindowExceeded))
        end

        it "is a plain status error for a huge window in the sentence for that stream setting" do
          stub_request(:post, chat_url).to_return(status: 400, headers: json,
                                                  body: sentence_body(prompt: 150_052, window: huge))

          expect(refused(stream:)).not_to be_a(Lain::WindowExceeded)
        end

        it "is a plain status error for a zero count for that stream setting" do
          stub_request(:post, chat_url).to_return(status: 400, headers: json, body: object_body(window: 0))
          from_object = refused(stream:)
          stub_request(:post, chat_url).to_return(status: 400, headers: json,
                                                  body: sentence_body(prompt: 0, window: 32_768))
          from_sentence = refused(stream:)

          expect([from_object, from_sentence]).not_to include(be_a(Lain::WindowExceeded))
        end

        it "reads a ten digit count the same from the object and the sentence for that stream setting" do
          stub_request(:post, chat_url).to_return(status: 400, headers: json,
                                                  body: object_body(prompt: 9_999_999_999))
          from_object = refused(stream:)
          stub_request(:post, chat_url).to_return(status: 400, headers: json,
                                                  body: sentence_body(prompt: 9_999_999_999, window: 32_768))
          from_sentence = refused(stream:)

          expect([from_object, from_sentence]).to all(have_attributes(prompt_tokens: 9_999_999_999))
        end
      end
    end

    it "prefers the error object's counts to the sentence when a sync body carries both" do
      body = JSON.generate("error" => { "type" => "exceed_context_size_error", "n_prompt_tokens" => 150_052,
                                        "n_ctx" => 32_768,
                                        "message" => "request (1 tokens) exceeds the available " \
                                                     "context size (2 tokens)" })
      stub_request(:post, chat_url).to_return(status: 400, headers: json, body:)

      expect(refused(stream: false)).to have_attributes(prompt_tokens: 150_052, window_tokens: 32_768)
    end

    it "leaves every other 400 the plain status error it was" do
      stub_request(:post, chat_url).to_return(status: 400, headers: json,
                                              body: JSON.generate("error" => { "message" => "bad field" }))

      expect(refused(stream: false)).to be_a(described_class::APIStatusError).and have_attributes(status: 400)
    end
  end

  describe "what it declares" do
    let(:provider) { described_class.new(config: zero_retry_config) }

    it "reads its capabilities from the deployment and claims no cache" do
      expect(provider.capabilities).to eq(described_class::Deployment.local.capabilities)
      expect(provider.capabilities).to eq(%i[streaming structured_output])
      expect(provider.cache_profile).to eq(Lain::CacheProfile::NO_CACHING)
    end

    it "answers its capabilities from the deployment it was given" do
      deployment = Class.new(described_class::Deployment) { def capabilities = %i[streaming thinking] }.local

      expect(described_class.new(config: zero_retry_config, deployment:).capabilities).to eq(%i[streaming thinking])
    end

    it "refuses a deployment: keyword on .local, as Ollama.local does" do
      expect { described_class.local(deployment: described_class::Deployment.local) }
        .to raise_error(ArgumentError, /deployment/)
    end

    it "makes a combinator requiring prompt_caching degrade, journaled, under the degrade policy" do
      journal = RecordingChannel.new

      Lain::Capability::Policy.for(:degrade, journal:)
                              .resolve(Lain::Context.pipeline(Lain::Workspace.empty), provider)

      expect(journal.events.grep(Lain::Telemetry::CapabilityDegraded).map(&:capability)).to include(:prompt_caching)
    end

    it "names its default model" do
      expect(described_class::DEFAULT_MODEL).to eq("qwen3.8:27b")
    end
  end

  describe "a second request on the same endpoint" do
    # Signals from inside the transport once the round trip holds its slot, so ordering needs no sleep.
    def slow_transport(events, name, hold, entered: nil)
      Class.new do
        define_method(:sync_post) do |_payload, _headers = {}, **|
          events << :"#{name}_in"
          entered&.push(:in)
          sleep(hold)
          events << :"#{name}_out"
          Struct.new(:body).new({})
        end
      end.new
    end

    let(:base) { "http://127.0.0.1:8099/#{SecureRandom.hex(4)}" }
    let(:entered) { Queue.new }

    it "enters admission after the first finishes, journaling the wait when it queues" do
      events = []
      journal = []
      first = described_class.new(api_base: base, transport: slow_transport(events, :first, 0.15, entered:))
      second = described_class.new(api_base: base, journal:, transport: slow_transport(events, :second, 0))

      holder = Thread.new { first.complete(request) }
      entered.pop
      waiter = Thread.new { second.complete(request) }
      [holder, waiter].each(&:join)

      expect(events).to eq(%i[first_in first_out second_in second_out])
      expect(journal.grep(Lain::Telemetry::ProviderWait).map(&:kind)).to include(:waited)
    end

    it "is refused rather than queued when the provider may not queue" do
      first = described_class.new(api_base: base, transport: slow_transport([], :first, 0.15, entered:))
      impatient = described_class.new(api_base: base, queue: false, transport: slow_transport([], :second, 0))

      holder = Thread.new { first.complete(request) }
      entered.pop

      expect { impatient.complete(request) }.to raise_error(Lain::Provider::Admission::Busy)
      holder.join
    end
  end

  # A local gate has width 1 and a hosted one is unbounded, so a narrowing is not observable
  # through the wire; the attempt is what the retry tap narrows through, so it is asked for it.
  describe "the gate a retry may narrow", :webmock do
    let(:base) { "http://127.0.0.1:8099/#{SecureRandom.hex(4)}" }

    let(:retries) do
      Class.new do
        attr_reader :gates

        def initialize = @gates = []
        def open_frame(**) = Lain::Provider::Spool::Null::Frame.new
        def retry_block(**) = nil
        def exhausted_block = nil

        def open_attempt(&)
          Lain::Provider::Ollama::RetryTap::Attempt.new(&).tap do |attempt|
            gates = @gates
            attempt.define_singleton_method(:narrowing) { |gate| gates << gate and super(gate) }
          end
        end
      end.new
    end

    where(:stream) { [[false], [true]] }
    with_them do
      it "is the endpoint's own admission for that stream setting" do
        file = stream ? "chat_stream.sse" : "chat_sync.json"
        type = stream ? "text/event-stream" : "application/json"
        stub_request(:post, "#{base}/v1/chat/completions")
          .to_return(status: 200, headers: { "Content-Type" => type }, body: fixtures.join(file).read)
        provider = described_class.new(config: zero_retry_config.tap { _1.llama_server_api_base = base }, retries:)

        provider.complete(request(stream:))

        expect(retries.gates.map(&:endpoint)).to eq([Lain::Provider::Admission.canonical(provider.admission_endpoint)])
      end
    end
  end
end
