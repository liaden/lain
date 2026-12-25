# frozen_string_literal: true

require "stringio"
require "webmock/rspec"

RSpec.describe Lain::Provider::Ollama do
  # Non-streaming by default so these decode-focused examples exercise the sync
  # body path; the streaming path has its own spec (ollama_streaming_spec).
  def request(**overrides)
    Lain::Request.new(model: "qwen3:4b", max_tokens: 64, stream: false,
                      messages: [{ role: "user", content: "hi" }], **overrides)
  end

  # A transport double returning a scripted body, for decode-focused examples.
  #
  # `attempt:` is DECLARED, not swallowed. Ruby 3 hands a keyword to a method
  # that accepts none back as a positional Hash, so a double written
  # `|_payload, _headers = {}|` takes the Provider's `attempt:` as its HEADERS
  # and says nothing -- and would go on saying nothing if the keyword were ever
  # renamed or mistyped. Naming it is what makes that a loud ArgumentError, and
  # it is what the Anthropic doubles already do for `frame:`
  # (`error_wrapping_spec.rb:149`).
  #
  # The cop's suggested correction is the one thing that must not be done here:
  # `_attempt:` is a DIFFERENT KEYWORD, so it would stop matching and restore
  # exactly the silence the declaration exists to end. Same at every other
  # ollama transport double.
  def transport_sync(body)
    Class.new do
      # rubocop:disable-next Lint/UnusedBlockArgument
      define_method(:sync_post) { |_payload, _headers = {}, attempt: nil, frame: nil| Struct.new(:body).new(body) }
    end.new
  end

  def tool_call_body(*calls, done_reason: "stop", content: "")
    tool_calls = calls.map { |name, arguments| { "function" => { "name" => name, "arguments" => arguments } } }
    { "model" => "qwen3:4b",
      "message" => { "role" => "assistant", "content" => content, "tool_calls" => tool_calls },
      "done" => true, "done_reason" => done_reason,
      "prompt_eval_count" => 11, "eval_count" => 7 }
  end

  describe "#capabilities" do
    # :streaming is honest now that the NDJSON path exists; :thinking is
    # honest now that `think` rides Request#extra onto the wire and the decode
    # path (already built) turns message.thinking into a thinking block.
    # The remaining capabilities stay off deliberately -- declaring one the
    # native path cannot demonstrate would be a lying capability in the
    # subsystem built to catch them.
    it "declares :streaming and :structured_output, and nothing it cannot demonstrate" do
      provider = described_class.new(transport: transport_sync({}))
      expect(provider.capabilities).to eq(%i[streaming structured_output])
      expect(provider.capabilities - Lain::Provider::CAPABILITIES).to be_empty
    end
  end

  # :prompt_caching is honestly absent from CAPABILITIES above, so
  # #cache_profile reports a Null Object no-caching profile rather than nil --
  # any caller reads `ttl`/`tiered_invalidation` the same way
  # regardless of which provider it holds, no `if provider.supports?(...)`
  # guard needed first.
  describe "#cache_profile" do
    it "reports a no-caching profile, honest with :prompt_caching's absence from CAPABILITIES" do
      provider = described_class.new(transport: transport_sync({}))

      expect(provider.cache_profile).to eq(
        ttl: 0, min_prefix_tokens: Float::INFINITY, write_multiplier: 1.0, read_multiplier: 1.0,
        tiered_invalidation: false
      )
    end

    it "is a frozen, Ractor-shareable value" do
      provider = described_class.new(transport: transport_sync({}))

      profile = provider.cache_profile

      expect(profile).to be_deeply_frozen
    end
  end

  # Which server this provider is talking to, asked of a {Deployment} rather
  # than assumed. The bare construction is the one that must not move: it is
  # what `Oracle::SecretRead.tier` builds, and the loopback guarantee stated at
  # `secret_read.rb:17-40` is the reason `deployment:` has a default at all.
  describe "the deployment it dials" do
    def cloud(**) = described_class.cloud(api_key: "sk-test", transport: transport_sync({}), **)

    def endpoint_of(provider) = provider.send(:resolved_endpoint)

    it "is the loopback arm for a bare construction, so every existing measurement stands" do
      provider = described_class.new(transport: transport_sync({}))

      expect([endpoint_of(provider), provider.capabilities, provider.cache_profile])
        .to eq([Lain::Provider::Ollama::Transport::DEFAULT_API_BASE,
                %i[streaming structured_output],
                Lain::CacheProfile::NO_CACHING])
    end

    # THE DEFAULT IS THE CONTRACT, and it is named here rather than only
    # implied by an endpoint. `Oracle::SecretRead.tier` constructs this
    # provider with no arguments at all, and that bare construction IS the
    # loopback guarantee its module header states (`secret_read.rb:17-40`) --
    # so the keyword's default is now the thing carrying it. A default is
    # exactly what gets edited later without anyone noticing, and the example
    # above cannot notice on its own: `Local` and `Cloud` declare the SAME
    # capabilities and the same cache profile, so only its endpoint third
    # discriminates them at all.
    it "defaults to the Local deployment, which is what a bare construction promises" do
      provider = described_class.new(transport: transport_sync({}))

      expect(provider.instance_variable_get(:@deployment)).to eq(Lain::Provider::Ollama::Deployment.local)
    end

    # The end-to-end half, because "loopback" is a claim about what reaches the
    # WIRE and every other example here reads it off an object instead. This
    # one asks WebMock which host was dialled and what the request carried.
    #
    # The stub is deliberately NOT host-scoped -- the one place in this file
    # that is. Scoped, a default that moved off loopback would fail as an
    # UnhandledHTTPRequestError, which reads like suite plumbing; unscoped, the
    # request is answered and the failure lands on the assertion that names
    # `localhost:11434` and the absent bearer, which is the sentence a reader
    # needs. Local to one example, so it cannot silence a probe elsewhere the
    # way `spec/support/ollama_probe.rb`'s global stubs once did.
    describe "on a bare construction, over the real transport", :webmock do
      it "dials loopback and carries no Authorization header" do
        stub_request(:post, %r{/api/chat})
          .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                     body: JSON.generate("model" => "qwen3:4b",
                                         "message" => { "role" => "assistant", "content" => "pong" },
                                         "done" => true, "done_reason" => "stop"))

        described_class.new.complete(request(stream: false))

        expect(a_request(:post, "http://localhost:11434/api/chat")
                 .with { |req| req.headers.keys.none? { |name| name.casecmp?("authorization") } })
          .to have_been_made.once
      end
    end

    it "dials ollama.com for a cloud provider that was told no base" do
      expect(endpoint_of(cloud)).to eq(Lain::Provider::Ollama::Deployment::CLOUD_API_BASE)
    end

    # `api_base:` keeps ONE meaning across both arms -- "the base this
    # deployment resolves to" -- which is what lets the ~46 existing
    # `Provider::Ollama.new(api_base:)` sites stay green untouched. `apply`
    # writes a complete position unconditionally, so the flag has to be
    # re-applied AFTER it; the opposite order discards `--api-base` in silence.
    it "lets an explicit api_base override the deployment's own base, on the cloud arm" do
      expect(endpoint_of(cloud(api_base: "https://staging.example"))).to eq("https://staging.example")
    end

    it "lets an explicit api_base override the deployment's own base, on the local arm" do
      provider = described_class.new(api_base: "https://staging.example", transport: transport_sync({}))

      expect(endpoint_of(provider)).to eq("https://staging.example")
    end

    it "builds its configuration with a stall grace under the deployment's request timeout" do
      with_env("LAIN_STREAM_STALL_TIMEOUT" => nil) do
        expect(cloud.instance_variable_get(:@config).stream_stall_timeout).to eq(115)
      end
    end

    # The deployment states the envelope, and the two arms disagree about it:
    # 300s/3 is a local model thinking for six minutes, 120s/5 is a metered
    # host whose ordinary failure is a 429.
    it "takes its timeout and retry envelope from the deployment, not from the vendored default" do
      config = cloud.instance_variable_get(:@config)

      expect([config.request_timeout, config.max_retries])
        .to eq([Lain::Provider::Ollama::Deployment::CLOUD_REQUEST_TIMEOUT,
                Lain::Provider::Ollama::Deployment::CLOUD_MAX_RETRIES])
    end

    # `Deployment#headers` is the deployment's DECLARATION of its auth;
    # `config.ollama_api_key` is what `Transport#headers` builds the live
    # Bearer from. Two expressions of one credential is how they drift, so
    # this pins them to agree at the seam where both are in scope. A local
    # provider declares no header and must carry no key: a stray credential
    # beside a loopback base is an ollama.com Bearer sent in plaintext to
    # whatever is listening on port 11434.
    it "declares, on the cloud arm, exactly the credential the live auth path reads" do
      provider = cloud

      expect(provider.instance_variable_get(:@deployment).headers)
        .to eq({ "Authorization" => "Bearer #{provider.instance_variable_get(:@config).ollama_api_key}" })
    end

    it "declares no credential on the local arm, and carries none either" do
      provider = described_class.new(transport: transport_sync({}))

      config = provider.instance_variable_get(:@config)

      expect([provider.instance_variable_get(:@deployment).headers, config.ollama_api_key]).to eq([{}, nil])
    end

    # Third in `Admission`'s precedence, behind the env key and ahead of
    # locality. nil is not "1": it is "nobody said", which is what lets the
    # locality rule keep answering for the loopback arm.
    it "forwards the deployment's declared admission width, and stays silent for the local one" do
      expect([cloud.send(:admission_width), described_class.new(transport: transport_sync({})).send(:admission_width)])
        .to eq([Lain::Provider::Ollama::Deployment::DEFAULT_ADMISSION_WIDTH, nil])
    end

    # A factory NAMES its deployment. Ruby's later-wins keyword rule would
    # otherwise resolve the contradiction silently and in the dangerous
    # direction: the cloud key is validated, the `Cloud` is discarded, and the
    # caller gets a loopback provider with an unbounded admission width from a
    # call that reads as explicitly cloud.
    it "refuses a second deployment rather than letting the last keyword win" do
      expect { described_class.cloud(api_key: "sk-test", deployment: Lain::Provider::Ollama::Deployment.local) }
        .to raise_error(ArgumentError, /already states its deployment/)
    end

    it "refuses one on the local door too, which has the identical hazard" do
      cloud_deployment = Lain::Provider::Ollama::Deployment.cloud(api_key: +"sk-test")

      expect { described_class.local(deployment: cloud_deployment) }
        .to raise_error(ArgumentError, /already states its deployment/)
    end
  end

  # THE TWO GATES READ TWO PREDICATES, and nothing else in the suite can say so:
  # `Local` answers true to both and `Cloud` answers false to both, so every
  # other example passes just as well with the gates cross-wired. Deleting a
  # gate is caught; swapping one for the other is not. These drive a deployment
  # that answers the two DIFFERENTLY, which is the only shape that discriminates
  # them -- and it is the collapse `deployment.rb`'s docstring says "comes back
  # later as a bug", so it is worth a spec rather than a comment.
  #
  # `config:` is injected because the double stubs only the predicates; a real
  # `build_config` would call `apply` on it.
  describe "the probe gates, told apart" do
    let(:exploding) do
      Class.new do
        def process_status = raise("asked /api/ps")
        def model_details(_model) = raise("asked /api/show")
      end.new
    end

    def provider_for(runner_status:, model_metadata:)
      deployment = instance_double(Lain::Provider::Ollama::Deployment,
                                   runner_status?: runner_status, model_metadata?: model_metadata)
      described_class.new(deployment:, transport: exploding, config: Lain::Provider::HTTP::Configuration.new)
    end

    it "does not probe /api/ps for a deployment that has metadata but no runners" do
      provider = provider_for(runner_status: false, model_metadata: true)

      expect(provider.context_window_tokens("m")).to be_nil
    end

    it "does not probe /api/show for a deployment that has runners but no metadata" do
      provider = provider_for(runner_status: true, model_metadata: false)

      expect(provider.trained_context_tokens("m")).to be_nil
    end
  end

  # A tool-call round trip normalizes to the Lain contract.
  describe "#complete on a tool-call turn" do
    it "yields a tool_use block with Hash input, a synthesized id, and :tool_use despite done_reason stop" do
      provider = described_class.new(transport: transport_sync(tool_call_body(["echo", { "text" => "hi" }])))

      response = provider.complete(request)

      expect(response).to stop_with(:tool_use)
      expect(response.tool_uses.size).to eq(1)
      tool_use = response.tool_uses.first
      expect(tool_use["input"]).to eq({ "text" => "hi" })
      expect(tool_use["input"]).to be_a(Hash)
      expect(tool_use["name"]).to eq("echo")
      expect(tool_use["id"]).to be_a(String)
      expect(tool_use["id"]).not_to be_empty
    end

    it "synthesizes a stable, per-response-unique id for each parallel call" do
      provider = described_class.new(
        transport: transport_sync(tool_call_body(["echo", { "text" => "a" }], ["echo", { "text" => "b" }]))
      )

      ids = provider.complete(request).tool_uses.map { |block| block["id"] }

      expect(ids).to eq(ids.uniq)
      expect(ids.size).to eq(2)
    end

    it "honors a wire-provided id when present rather than synthesizing over it" do
      body = { "model" => "qwen3:4b",
               "message" => { "role" => "assistant", "content" => "",
                              "tool_calls" => [{ "id" => "call_7", "function" => { "name" => "echo",
                                                                                   "arguments" => {} } }] },
               "done" => true, "done_reason" => "stop" }

      response = described_class.new(transport: transport_sync(body)).complete(request)

      expect(response.tool_uses.first["id"]).to eq("call_7")
    end
  end

  # `qwen3-coder:30b` writes its tool call as assistant TEXT on roughly half of
  # first turns (3 of 6, identical prompts, fresh sessions). With no
  # `tool_calls` on the message, an honest decode reads :end_turn, and the turn
  # used to land on Agent::LoopMachine's HEALTHY arm: a child delivered the
  # envelope to its parent as a finished answer, and an ask was a silent
  # write-off. So the provider that knows this model family reads the turn as
  # :malformed, and the loop FAILS it by name.
  #
  # It still REPORTS and does not repair: nothing is reconstructed, nothing is
  # executed, and the text reaches the Timeline as the model wrote it. A
  # mis-parse would run a call the model never properly expressed, and the
  # approval gate does not help when the parse itself is what is wrong.
  #
  # PRECISION IS A GOAL, NOT A CONTRACT. A model explaining `<function=bash>`
  # and a model emitting it produce byte-identical text with no `tool_calls`, so
  # the degenerate case is undecidable and the narrowing is structural: a named
  # opening envelope, a well-formed `</function>` close, and nothing but the
  # model's own stray `</tool_call>` after it. The narrowing examples below are
  # what keeps a mention from reading as an emission -- and, now that a fire
  # fails the turn, what keeps an answer ABOUT a tool call from being refused.
  describe "#complete on a tool call the model wrote as prose" do
    def prose_body(text, done_reason: "stop")
      { "model" => "qwen3-coder:30b",
        "message" => { "role" => "assistant", "content" => text },
        "done" => true, "done_reason" => done_reason,
        "prompt_eval_count" => 11, "eval_count" => 7 }
    end

    # VERBATIM from the round-8 QA corpus
    # (`records/blog-poisoned-1.ndjson`, the first assistant turn): the model
    # closes `</function>` and then emits a stray `</tool_call>` it was never
    # given an opener for. Both real captures in that corpus end this way.
    def prose_call
      "I'll help you build a Rails blog application with the specified features. " \
        "Let's start by creating the Rails application.\n\n" \
        "<function=bash>\n<parameter=command>\nrails new . --minimal --force\n" \
        "</parameter>\n</function>\n</tool_call>"
    end

    def journaled(body)
      io = StringIO.new
      described_class.new(transport: transport_sync(body), journal: Lain::Journal.new(io:)).complete(request)
      io
    end

    def decoded(body) = described_class.new(transport: transport_sync(body)).complete(request)

    it "journals a malformed_response naming the tool the envelope named" do
      expect(journaled(prose_body(prose_call)))
        .to include_journal_record("malformed_response", kind: "prose_tool_call", tool_name: "bash",
                                                         model: "qwen3-coder:30b")
    end

    it "quotes the envelope it read, so a reader checks the finding rather than trusting it" do
      record = JSON.parse(journaled(prose_body(prose_call)).string.lines.first)

      expect(record["excerpt"]).to start_with("<function=bash>")
      expect(record["excerpt"]).to include("rails new . --minimal --force")
    end

    # Refused, and the envelope withheld: nothing is executed, and the markup
    # never reaches the chain to be replayed as something the model said.
    it "reads the turn as malformed, keeps the prose before the envelope, and withholds the envelope" do
      provider = described_class.new(transport: transport_sync(prose_body(prose_call)))

      response = provider.complete(request)

      expect(response.text).to eq(prose_call[/\A.*?(?=\n\n<function=)/m])
      expect(response).to stop_with(Lain::StopReason::MALFORMED)
      expect(response.malformed).to eq(:prose_tool_call)
      expect(response.tool_uses).to be_empty
    end

    it "keeps an honest :end_turn for an ordinary prose answer" do
      provider = described_class.new(transport: transport_sync(prose_body("Sure -- I'd start with the Gemfile.")))

      expect(provider.complete(request)).to stop_with(:end_turn)
    end

    # The whole road: decode -> Response -> Agent::Transition -> LoopMachine ->
    # the failure diagnostic, with nothing doubled but the socket.
    describe "when an agent transitions on it" do
      def agent_over(body, journal)
        provider = described_class.new(transport: transport_sync(body), journal:)
        Lain::Agent.new(provider:, toolset: Lain::Toolset.new([]),
                        context: Lain::Context.new(model: "qwen3-coder:30b", max_tokens: 64, stream: false),
                        timeline: Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store))
      end

      # The second expectation is the one that matters: a reason the Response
      # silently rewrote to :unknown would still fail the turn, under the
      # diagnostic for a wire value nobody recognized.
      it "fails the run under a reason naming the malformed response, and still journals the record" do
        io = StringIO.new
        agent = agent_over(prose_body(prose_call), Lain::Journal.new(io:))

        failure = agent.ask("build the blog").failure

        expect(agent.state).to eq(:failed)
        expect(failure.message).to include("malformed")
        expect(failure.message).not_to include("unrecognized")
        expect(io).to include_journal_record("malformed_response", kind: "prose_tool_call", tool_name: "bash")
      end

      # The chain is what every later render and derivation reads, so the
      # check is made there and not on the Response.
      describe "over a reply that was a prose call and nothing else" do
        let(:envelope) { "<function=bash>\n<parameter=command>\nls\n</parameter>\n</function>\n</tool_call>" }
        let(:agent) { agent_over(prose_body(envelope), Lain::Journal.new(io: StringIO.new)) }
        let(:messages) do
          agent.ask("list the files")
          agent.context.render(timeline: agent.timeline, toolset: agent.toolset).messages
        end

        it "renders no tool-call markup into the next request" do
          expect(JSON.generate(messages)).not_to include("<function=", "<tool_call>", "</tool_call>")
        end

        it "renders a conversation the Messages API check accepts" do
          expect(Lain::Context::Conversation.new(messages)).to be_valid
        end

        it "derives over the turn without refusal and without markup" do
          agent.ask("list the files")
          derivation = Lain::Compaction::Derivation.new(strategy: Lain::Compaction::Strategy::Identity.new,
                                                        keep_last: 1)
          derived = derivation.derive(agent.timeline)

          expect(JSON.generate(derived.to_a.map(&:content))).not_to include("<function=", "<tool_call>")
        end
      end

      it "settles an ordinary answer normally and journals no malformed_response" do
        io = StringIO.new
        agent = agent_over(prose_body("Sure -- I'd start by reading the Gemfile."), Lain::Journal.new(io:))

        agent.ask("build the blog")

        expect(agent.state).to eq(:done)
        expect(io.string).not_to include("malformed_response")
      end
    end

    # Each narrowing below asserts the STOP REASON as well as the empty journal:
    # the stop reason is what fails a turn, so a narrowing that kept the journal
    # quiet while still reading :malformed would refuse the answer in silence.
    it "journals nothing and stops normally for an ordinary prose answer carrying no envelope" do
      body = prose_body("Sure -- I'd start by reading the Gemfile.")

      expect(journaled(body).string).to be_empty
      expect(decoded(body)).to stop_with(:end_turn)
    end

    it "journals nothing for a well-formed tool call, which stops as one" do
      body = tool_call_body(["echo", { "text" => "hi" }])

      expect(journaled(body).string).to be_empty
      expect(decoded(body)).to stop_with(:tool_use)
    end

    # Structural narrowing 1: a well-formed CLOSE. An envelope the model merely
    # started -- or a `<function=` a human quoted mid-sentence -- is not a call
    # it finished expressing, and reads as prose.
    it "journals nothing and stops normally when the envelope never closes" do
      body = prose_body("Now I will call <function=bash> with the command you gave.")

      expect(journaled(body).string).to be_empty
      expect(decoded(body)).to stop_with(:end_turn)
    end

    # Structural narrowing 2: the envelope occupies the TRAILING content. A
    # model that closes the envelope and then goes on talking was writing
    # about a tool call, not making one -- which is precisely the false
    # positive this card must not manufacture.
    it "journals nothing and stops normally when the model talks past the envelope it closed" do
      talked_past = prose_body("For example you would write <function=bash>\n<parameter=command>\nls\n" \
                               "</parameter>\n</function>\n and lain would run it. Shall I?")

      expect(journaled(talked_past).string).to be_empty
      expect(decoded(talked_past)).to stop_with(:end_turn)
    end

    # Structural narrowing 3: a plausible tool IDENTIFIER. Lain's tools are all
    # lowercase snake_case, so a `<function=Foo::Bar>` in quoted source is not a
    # tool this harness could ever have been asked to run.
    it "journals nothing and stops normally when the envelope names something no tool could be called" do
      body = prose_body("<function=Enumerable#each>\n</function>")

      expect(journaled(body).string).to be_empty
      expect(decoded(body)).to stop_with(:end_turn)
    end

    # The price the narrowings leave, pinned as a KNOWN TRADE rather than a
    # defect: text explaining an envelope and text emitting one are the same
    # bytes, so an UNFENCED illustration that ends the turn is read as the call
    # and fails the turn. A fenced one, or one the model talks past, does not.
    it "deliberately over-refuses an unfenced illustration of an envelope that ends the turn" do
      illustration = prose_body("Its broken call looks like this:\n\n" \
                                "<function=bash>\n<parameter=command>\nls\n</parameter>\n</function>")

      expect(decoded(illustration)).to stop_with(Lain::StopReason::MALFORMED)
      expect(journaled(illustration)).to include_journal_record("malformed_response", tool_name: "bash")
    end

    # The Null journal is the default, so nothing above the Provider ever writes
    # `if journal` -- bench and a bare construction journal nowhere and still
    # decode the same turn.
    it "decodes a prose tool call over the default Null journal with no guard" do
      provider = described_class.new(transport: transport_sync(prose_body(prose_call)))

      expect(provider.complete(request)).to stop_with(Lain::StopReason::MALFORMED)
    end
  end

  # The same silence in its other form, and the one every local model can
  # produce: HTTP 200 with every field a turn could speak through left blank.
  # The wire calls that an ordinary end of turn, so the reading is made here and
  # travels as BOTH a record and a stop reason -- and these examples drive the
  # real provider, the real Journal and the real loop, because a decode proved
  # only against an Array and a Mock proves nothing about the road it travels.
  describe "#complete on a reply that said nothing at all" do
    def silent_body(done_reason: "stop")
      { "model" => "qwen3:4b", "message" => { "role" => "assistant", "content" => "" },
        "done" => true, "done_reason" => done_reason, "prompt_eval_count" => 11, "eval_count" => 0 }
    end

    def silently_journaled(body)
      io = StringIO.new
      described_class.new(transport: transport_sync(body), journal: Lain::Journal.new(io:)).complete(request)
      io
    end

    it "reads the turn as malformed and journals an empty_answer record naming the model that went quiet" do
      expect(described_class.new(transport: transport_sync(silent_body)).complete(request))
        .to stop_with(Lain::StopReason::MALFORMED)
      expect(silently_journaled(silent_body))
        .to include_journal_record("malformed_response", kind: "empty_answer", model: "qwen3:4b")
    end

    # The sibling kind quotes what it read; this one has nothing to quote, and
    # the line says so rather than journalling an empty String that would read
    # as a finding with its evidence lost.
    it "writes one NDJSON line carrying no tool and no quote" do
      record = JSON.parse(silently_journaled(silent_body).string.lines.first)

      expect(record).to include("type" => "malformed_response", "kind" => "empty_answer",
                                "tool_name" => nil, "excerpt" => nil)
    end

    # A spent ceiling and a model that chose to stop want different answers from
    # a caller, so the wire's reason survives -- and the silence is still filed.
    it "leaves a truncated reply its :max_tokens while still recording the silence" do
      truncated = silent_body(done_reason: "length")

      expect(described_class.new(transport: transport_sync(truncated)).complete(request))
        .to stop_with(Lain::StopReason::MAX_TOKENS)
      expect(silently_journaled(truncated)).to include_journal_record("malformed_response", kind: "empty_answer")
    end

    it "decodes over the default Null journal with no guard" do
      provider = described_class.new(transport: transport_sync(silent_body))

      expect(provider.complete(request)).to stop_with(Lain::StopReason::MALFORMED)
    end

    # The whole road, nothing doubled but the socket: decode -> Response ->
    # Agent::Transition -> LoopMachine -> the failure diagnostic, with the record
    # the diagnostic names actually on the file it points at.
    it "fails an agent's run under a reason naming the malformed record, and journals that record" do
      io = StringIO.new
      provider = described_class.new(transport: transport_sync(silent_body), journal: Lain::Journal.new(io:))
      agent = Lain::Agent.new(provider:, toolset: Lain::Toolset.new([]),
                              context: Lain::Context.new(model: "qwen3:4b", max_tokens: 64, stream: false),
                              timeline: Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store))

      failure = agent.ask("summarize the Gemfile").failure

      expect(agent.state).to eq(:failed)
      expect(failure.message).to include("malformed_response journal record")
      expect(io).to include_journal_record("malformed_response", kind: "empty_answer", model: "qwen3:4b")
    end
  end

  # Cache markers never reach the wire, and encode is pure.
  describe "#encode" do
    let(:cached_request) do
      Lain::Request.new(
        model: "qwen3:4b", max_tokens: 64,
        system: [{ type: "text", text: "be terse", "cache" => true }],
        tools: [{ name: "echo", description: "echoes", "cache" => true,
                  input_schema: { type: "object", properties: {}, required: [] } }],
        messages: [{ role: "user", content: [{ type: "text", text: "hi", "cache" => true }] }]
      )
    end

    it "never leaks a cache marker onto the wire" do
      json = JSON.generate(described_class.new(transport: transport_sync({})).encode(cached_request))
      expect(json).not_to include("cache")
    end

    it "is pure -- the same Request twice yields byte-identical bytes" do
      provider = described_class.new(transport: transport_sync({}))
      first = provider.encode(cached_request)
      second = provider.encode(cached_request)
      expect(Lain::Canonical.dump(first)).to eq(Lain::Canonical.dump(second))
    end

    it "translates the Anthropic-shaped tool schema into Ollama's function form" do
      encoded = described_class.new(transport: transport_sync({})).encode(cached_request)

      expect(encoded[:tools]).to eq(
        [{ type: "function",
           function: { name: "echo", description: "echoes",
                       parameters: { "type" => "object", "properties" => {}, "required" => [] } } }]
      )
    end

    it "maps system to a leading system message" do
      encoded = described_class.new(transport: transport_sync({})).encode(cached_request)
      expect(encoded[:messages].first).to eq({ role: "system", content: "be terse" })
    end

    it "reads temperature, seed, and num_ctx from Request#extra into options" do
      req = request(extra: { temperature: 0, seed: 42, num_ctx: 8192 })
      encoded = described_class.new(transport: transport_sync({})).encode(req)
      expect(encoded[:options]).to eq({ num_predict: 64, temperature: 0, seed: 42, num_ctx: 8192 })
    end

    # The sampler knobs are opt-in; the generation cap is not, and it shares
    # their object. So a request that tuned nothing still sends `options`, with
    # the cap alone in it.
    it "sends only the generation cap in options when no sampler knobs are given" do
      encoded = described_class.new(transport: transport_sync({})).encode(request)
      expect(encoded[:options]).to eq({ num_predict: 64 })
    end

    # AC: think round-trips. `think` is a top-level wire field (a sibling of
    # `stream`/`tools`), NOT part of `options` -- Ollama's own schema keeps it
    # out of the sampler knobs (references/ollama/api-chat.md).
    it "carries think onto its own top-level field, not into options" do
      encoded = described_class.new(transport: transport_sync({})).encode(request(extra: { think: true }))
      expect(encoded[:think]).to be(true)
      expect(encoded[:options]).to eq({ num_predict: 64 })
    end

    # AC: non-think runs unchanged. No think extra means no `think` key at
    # all -- today's wire bytes are untouched.
    it "omits think entirely when no think extra is given" do
      encoded = described_class.new(transport: transport_sync({})).encode(request)
      expect(encoded).not_to have_key(:think)
    end
  end

  # AC: think round-trips, end to end -- the request body carries think and the
  # decoded Response carries a thinking block shaped the same way the Anthropic
  # path shapes one ({"type" => "thinking", "thinking" => ...}; Ollama has no
  # signature to carry, so that key is simply absent rather than nil-padded).
  describe "#complete with think enabled" do
    it "sends think:true and decodes a thinking block matching the Anthropic shape" do
      canned = Lain::Response.new(
        content: [{ "type" => "thinking", "thinking" => "reasoning trace" },
                  { "type" => "text", "text" => "42" }],
        stop_reason: :end_turn
      )
      transport = OllamaWire.queue_transport(canned)
      provider = described_class.new(transport:)

      response = provider.complete(request(extra: { think: true }))

      expect(transport.calls.first[:think]).to be(true)
      expect(response.blocks_of_type("thinking")).to eq([{ "type" => "thinking", "thinking" => "reasoning trace" }])
      expect(response.text).to eq("42")
    end
  end

  # The sync path echoes request.stream onto the wire (Ollama's wire default is
  # true, so the flag is always sent explicitly); complete routes to sync_post.
  # What ollama answers a prompt that does not fit its context once it is
  # asked not to truncate (the encoder always asks). The body is the REAL one,
  # taken off localhost:11434 for a 12,011-token prompt against `num_ctx` 2048:
  # the `error` string is itself JSON, carrying the exact prompt count and the
  # context the runner was loaded with. Measured on both paths, and never
  # retried -- one round trip, 0.25s -- on 0.32.12, and the shape re-verified
  # byte-identical on 0.34.4.
  describe "a prompt refused for not fitting the context", :webmock do
    let(:refusal_body) do
      JSON.generate(
        "error" => JSON.generate(
          "error" => { "code" => 400, "type" => "exceed_context_size_error",
                       "message" => "request (12011 tokens) exceeds the available context size (2048 tokens), " \
                                    "try increasing it",
                       "n_prompt_tokens" => 12_011, "n_ctx" => 2048 }
        )
      )
    end

    def stub_refusal(body = refusal_body)
      stub_request(:post, "http://localhost:11434/api/chat")
        .to_return(status: 400, headers: { "Content-Type" => "application/json" }, body:)
    end

    def refused(stream:)
      described_class.new(config: zero_retry_config).complete(request(stream:))
      raise "expected a refusal"
    rescue Lain::Provider::Ollama::APIStatusError => e
      e
    end

    [false, true].each do |stream|
      context "when stream is #{stream}" do
        it "raises one typed error carrying the exact prompt count and the context size" do
          stub_refusal

          error = refused(stream:)

          expect(error).to be_a(Lain::Provider::Ollama::WindowExceededError)
          expect(error).to be_a(Lain::WindowExceeded)
          expect(error).to have_attributes(prompt_tokens: 12_011, window_tokens: 2048, source: "ollama", status: 400)
        end

        it "keeps ollama's own sentence as the message" do
          stub_refusal

          expect(refused(stream:).message).to include("request (12011 tokens) exceeds the available context size")
        end

        it "is asked once, since a prompt that did not fit will not fit again" do
          stub = stub_refusal
          refused(stream:)

          expect(stub).to have_been_requested.times(1)
        end
      end
    end

    # Only the exact shape: any other 400 is ollama saying something else, and
    # a refusal that cannot name both numbers is not one this can translate.
    it "leaves every other 400 the plain status error it was" do
      stub_refusal(JSON.generate("error" => "model is required"))

      expect(refused(stream: false)).not_to be_a(Lain::WindowExceeded)
    end

    it "leaves a context-size refusal without its numbers the plain status error it was" do
      stub_refusal(JSON.generate("error" => JSON.generate("error" => { "type" => "exceed_context_size_error" })))

      expect(refused(stream: false)).not_to be_a(Lain::WindowExceeded)
    end

    it "leaves a context-size refusal naming a zero-token context the plain status error it was" do
      detail = { "type" => "exceed_context_size_error", "n_prompt_tokens" => 12_011, "n_ctx" => 0 }
      stub_refusal(JSON.generate("error" => JSON.generate("error" => detail)))

      expect(refused(stream: false)).not_to be_a(Lain::WindowExceeded)
    end
  end

  describe "#complete on the non-streaming path" do
    it "sends stream: false and routes to the sync transport" do
      provider = described_class.new(transport: (recorder = capturing_transport))
      provider.complete(request(stream: false))
      expect(recorder.payload[:stream]).to be(false)
    end

    it "returns a text Response from a non-streaming body" do
      body = { "model" => "qwen3:4b", "message" => { "role" => "assistant", "content" => "hello" },
               "done" => true, "done_reason" => "stop", "prompt_eval_count" => 3, "eval_count" => 2 }
      response = described_class.new(transport: transport_sync(body)).complete(request(stream: false))

      expect(response.text).to eq("hello")
      expect(response).to stop_with(:end_turn)
      expect(response.usage.input_tokens).to eq(3)
      expect(response.usage.output_tokens).to eq(2)
    end
  end

  # The Faraday v1 branch was deleted (dead since the gemspec pinned `~>
  # 2.14`), so FaradayHandlers.build has one leg now. This drives that ONE
  # surviving handler directly -- not a double standing in for it -- so the
  # deletion is checked against real behaviour rather than trusted by
  # inspection: three NDJSON chunks fed through the real v2 on_data proc, in
  # order, must still assemble into one Response.
  describe "streaming through FaradayHandlers' v2 handler" do
    it "assembles three NDJSON chunks in order" do
      chunks = [
        %({"model":"qwen3:4b","message":{"role":"assistant","content":"Hel"},"done":false}\n),
        %({"model":"qwen3:4b","message":{"role":"assistant","content":"lo "},"done":false}\n),
        %({"model":"qwen3:4b","message":{"role":"assistant","content":"world"},"done":true,) +
          %("done_reason":"stop","prompt_eval_count":1,"eval_count":3}\n)
      ]
      provider = described_class.new(transport: v2_handler_stream_transport(chunks))

      response = provider.complete(request(stream: true))

      expect(response.text).to eq("Hello world")
      expect(response).to stop_with(:end_turn)
    end
  end

  describe "done_reason -> stop_reason" do
    it "maps length to :max_tokens" do
      body = { "message" => { "role" => "assistant", "content" => "x" }, "done_reason" => "length" }
      expect(described_class.new(transport: transport_sync(body)).complete(request)).to stop_with(:max_tokens)
    end

    it "reads a length stop short of the request's max_tokens as the window filling" do
      body = { "message" => { "role" => "assistant", "content" => "x" }, "done_reason" => "length", "eval_count" => 7 }
      response = described_class.new(transport: transport_sync(body)).complete(request(max_tokens: 64))

      expect(response).to stop_with(:context_full)
    end

    it "reads a length stop holding tool calls as a cut, not a tool turn" do
      calls = [{ "function" => { "name" => "bash", "arguments" => { "command" => "ls" } } }]
      body = { "message" => { "role" => "assistant", "content" => "", "tool_calls" => calls },
               "done_reason" => "length", "eval_count" => 7 }
      response = described_class.new(transport: transport_sync(body)).complete(request(max_tokens: 64))

      expect(response).to stop_with(:context_full)
    end

    it "maps the empty-string (connection-closed) reason to :unknown" do
      body = { "message" => { "role" => "assistant", "content" => "" }, "done_reason" => "" }
      expect(described_class.new(transport: transport_sync(body)).complete(request)).to stop_with(:unknown)
    end
  end

  # The real Faraday transport, exercised once end-to-end over WebMock so the URL,
  # path, and JSON (de)serialization are pinned, not just the injected double.
  describe "over the real transport", :webmock do
    it "posts stream:false to /api/chat at the default base and parses the body" do
      stub = stub_request(:post, "http://localhost:11434/api/chat")
             .with { |r| JSON.parse(r.body)["stream"] == false }
             .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                        body: JSON.generate("model" => "qwen3:4b",
                                            "message" => { "role" => "assistant", "content" => "pong" },
                                            "done" => true, "done_reason" => "stop"))

      response = described_class.new.complete(request(stream: false))

      expect(response.text).to eq("pong")
      expect(stub).to have_been_requested
    end

    # The sync error arm: a non-2xx body raises through the vendored
    # ErrorMiddleware and is wrapped by wrap_error, so nothing above the
    # Provider rescues a Provider::HTTP class -- status lifted onto the error.
    # The zeroed config keeps faraday-retry's loop in play without its sleeps,
    # and the config's retry_block seam proves the retries actually fired
    # before the error surfaced.
    it "wraps a 500 into APIStatusError with the status lifted out, after exhausting retries" do
      stub_request(:post, "http://localhost:11434/api/chat")
        .to_return(status: 500, headers: { "Content-Type" => "application/json" },
                   body: JSON.generate("error" => "model runner has unexpectedly stopped"))

      config = zero_retry_config
      retries = []
      config.retry_block = ->(retry_count:, **) { retries << retry_count }

      expect { described_class.new(config:).complete(request(stream: false)) }.to raise_error(
        Lain::Provider::Ollama::APIStatusError
      ) { |error| expect(error.status).to eq(500) }
      expect(retries).to eq([0, 1, 2])
    end

    # A CONNECTION-level failure, which is a different arm from a non-2xx and
    # was the one that leaked. Exhausted retries re-raise the last transport
    # failure as a bare `Faraday::Error` subclass -- it never passes through the
    # vendored ErrorMiddleware, so `rescue Provider::HTTP::Error` does not see
    # it and nothing above the Provider rescues a transport class either.
    #
    # It matters here more than anywhere: ollama is the DEFAULT summarizer
    # provider, so "ollama is not running" is the ordinary case, and now that
    # the span summarizer answers on the RENDER path rather than behind
    # {Oracle::Eager}'s task boundary. Uncontained, it takes out the whole turn:
    # {Compaction::Strategy::Summarizing} rescues {Lain::Error} on purpose (a
    # NoMethodError from inside a tier is a defect to surface, not an outage to
    # absorb), so the containment has to be established HERE, exactly as
    # {Provider::Anthropic#complete} already establishes it.
    it "wraps an exhausted connection failure into APIError, not a bare Faraday class" do
      stub_request(:post, "http://localhost:11434/api/chat").to_raise(Faraday::ConnectionFailed)

      expect { described_class.new(config: zero_retry_config).complete(request(stream: false)) }
        .to raise_error(Lain::Provider::Ollama::APIError)
    end

    it "contains a streaming connection failure in the same family" do
      stub_request(:post, "http://localhost:11434/api/chat").to_raise(Faraday::ConnectionFailed)

      expect { described_class.new(config: zero_retry_config).complete(request(stream: true)) }
        .to raise_error(Lain::Error)
    end
  end

  # Whether a failed round trip ever wrote a request byte decides whether an
  # ask may take its prompt back, and faraday-retry surfaces only the LAST
  # attempt's failure. So the proof covers every attempt: a refused connection
  # is the one failure that cannot have sent anything, and one attempt that
  # reached a server makes the whole round trip one that may have.
  describe "a round trip that never reached the wire" do
    def stub_chat = stub_request(:post, "http://localhost:11434/api/chat")

    %i[sync stream].each do |path|
      context "with the #{path} path" do
        def complete(path) = described_class.new(config: zero_retry_config).complete(request(stream: path == :stream))

        it "is marked pre-wire when every attempt's connection was refused" do
          stub_chat.to_raise(Errno::ECONNREFUSED)

          expect { complete(path) }.to raise_error(Lain::PreWire) do |error|
            expect(error).to be_a(Lain::Provider::Ollama::APIError)
          end
          expect(a_request(:post, "http://localhost:11434/api/chat")).to have_been_made.times(4)
        end

        it "is not marked pre-wire when an earlier attempt reached a server" do
          stub_chat.to_return(status: 500, body: "boom").then.to_raise(Errno::ECONNREFUSED)

          expect { complete(path) }.to raise_error(Lain::Provider::Ollama::APIError) do |error|
            expect(error).not_to be_a(Lain::PreWire)
          end
        end

        it "is not marked pre-wire when the connection was reset rather than refused" do
          stub_chat.to_raise(Errno::ECONNRESET)

          expect { complete(path) }.to raise_error(Lain::Provider::Ollama::APIError) do |error|
            expect(error).not_to be_a(Lain::PreWire)
          end
        end
      end
    end
  end

  # Retry journaling. Retries on this arm used to be invisible on purpose -- see the
  # reversed "deliberately absent" note in ollama.rb. The QA run priced that
  # silence: four attempts at the 300s `request_timeout` is a >400s hang that
  # prints NOTHING, indistinguishable from one slow local model.
  #
  # These drive `zero_retry_config`, which is NOT a bypass of the wiring under
  # test: #journaled_retries wires the tap onto whatever config the transport
  # is built from, an injected one included, so what an injected config buys is
  # a shaped retry ENVELOPE and nothing else. It has to be injected -- the
  # envelope is snapshotted into the Faraday middleware at construction, so
  # there is no other moment to shape it in (see {ZeroRetry#zero_retry_config}).
  #
  # The one thing that would bypass the tap is handing in a config that already
  # carries its OWN `retry_block`; the group above does exactly that, on
  # purpose, to count faraday-retry's loop.
  describe "retry journaling", :webmock do
    # The retry envelope MUST be shaped before construction -- see the measured
    # note on {ZeroRetry#zero_retry_config}. The tap's callbacks still reach an
    # injected config (Ollama#journaled_retries), so this is the shipped wiring
    # with the shipped sleeps removed, not a bypass of it.
    def unwaiting_provider(channel: Lain::Channel::Null.instance, retries: nil, max_retries: nil)
      described_class.new(channel:, retries:, config: zero_retry_config(max_retries:))
    end

    def stub_chat = stub_request(:post, "http://localhost:11434/api/chat")

    def ok_body
      { status: 200, headers: { "Content-Type" => "application/json" },
        body: JSON.generate("model" => "qwen3:4b", "done" => true, "done_reason" => "stop",
                            "message" => { "role" => "assistant", "content" => "pong" }) }
    end

    def ok_ndjson
      { status: 200, headers: { "Content-Type" => "application/x-ndjson" },
        body: "#{JSON.generate("model" => "qwen3:4b", "done" => false,
                               "message" => { "role" => "assistant", "content" => "pong" })}\n" \
              "#{JSON.generate("model" => "qwen3:4b", "done" => true, "done_reason" => "stop",
                               "message" => { "role" => "assistant", "content" => "" })}\n" }
    end

    # Built the way the CLI builds a cloud chat, so the gate narrowed is the one
    # this provider's own round trips are admitted through. The channel is the
    # live frontend stream, dropped by a TTY session, so the record must land on
    # the journal.
    describe "a concurrency 429 from a hosted endpoint" do
      after { Lain::Provider::Admission.reset! }

      let(:base) { "https://cloud-#{SecureRandom.hex(4)}.example" }
      let(:journal) { RecordingChannel.new }

      def refused_then(success)
        stub_request(:post, "#{base}/api/chat")
          .to_return(status: 429, body: '{"error":"too many concurrent requests"}',
                     headers: { "Content-Type" => "application/json", "Retry-After" => "0",
                                "x-ratelimit-max-concurrent" => "1", "x-ratelimit-active" => "1",
                                "x-ratelimit-queue-limit" => "10", "x-ratelimit-queued" => "10" }).then
          .to_return(success)
      end

      def cloud_provider
        with_env(Lain::Provider::Admission::ENV_KEY => nil) do
          described_class.cloud(api_key: "sk-test", api_base: base, journal:)
        end
      end

      where(:path, :ok) { [%i[sync ok_body], %i[stream ok_ndjson]] }
      with_them do
        it "narrows its own gate and journals the move on that path" do
          stub = refused_then(send(ok))
          provider = cloud_provider

          response = with_env(Lain::Provider::Admission::ENV_KEY => nil) do
            provider.complete(request(stream: path == :stream))
          end

          expect(response).to stop_with(:end_turn)
          expect(stub).to have_been_requested.twice
          expect(Lain::Provider::Admission.for(endpoint: provider.admission_endpoint).width).to eq(1)
          expect(journal.events.grep(Lain::Telemetry::AdmissionNarrowed).map(&:to_h)).to eq(
            [{ endpoint: Lain::Provider::Admission.canonical(base), from_width: 3, to_width: 1,
               max_concurrent: 1, active: 1, queue_limit: 10, queued: 10 }]
          )
        end
      end
    end

    it "journals a retried attempt onto the channel, naming the attempt number" do
      stub_chat.to_raise(Faraday::ConnectionFailed).then.to_return(ok_body)
      channel = RecordingChannel.new

      response = unwaiting_provider(channel:).complete(request(stream: false))

      expect(response.text).to eq("pong")
      retries = channel.events.grep(Lain::Telemetry::ProviderRetry)
      expect(retries.map(&:attempt)).to eq([1])
      expect(retries.first.reason).to eq("Faraday::ConnectionFailed")
    end

    # The Null channel is the default, so nothing above the Provider ever
    # writes `if channel` -- and bench, which passes none, keeps recording
    # exactly what it recorded before this card.
    it "completes over the default Null channel with no channel given" do
      stub_chat.to_raise(Faraday::ConnectionFailed).then.to_return(ok_body)

      response = unwaiting_provider.complete(request(stream: false))

      expect(response.text).to eq("pong")
      expect(response).to stop_with(:end_turn)
    end

    # Renamed from a claim it could not support. faraday-retry's `retry_count`
    # is its own per-request local and was already per-request before this card,
    # so this pins the TELEMETRY -- that a second completion restarts the
    # numbering a reader joins spend on -- and nothing about where the attempt
    # lives. The reentrancy claim is proved by the two examples below, which is
    # the only shape that fails against instance state.
    it "restarts the journaled attempt numbering at each completion" do
      stub_chat.to_raise(Faraday::ConnectionFailed).to_raise(Faraday::ConnectionFailed).then.to_return(ok_body)
      channel = RecordingChannel.new
      provider = unwaiting_provider(channel:)

      provider.complete(request(stream: false))
      first = channel.events.grep(Lain::Telemetry::ProviderRetry).map(&:attempt)
      stub_chat.to_raise(Faraday::ConnectionFailed).then.to_return(ok_body)
      provider.complete(request(stream: false))

      expect(first).to eq([1, 2])
      expect(channel.events.grep(Lain::Telemetry::ProviderRetry).map(&:attempt)).to eq([1, 2, 1])
    end

    # THE LINK THE RETRY ROLLBACK STANDS ON, and nothing else in the suite
    # touches it: the body path must open the attempt, {Transport} must put it
    # on the request context, and #retry_block must find it THERE. Nothing in
    # lib/ registers a rollback yet -- the retry rollback is what will -- so a
    # tracing tap registers one, and each of those three lines can be deleted
    # independently to see this go red.
    # A dropped attempt is a reset that never runs, which brings the splice
    # back: both attempts' text concatenated under `done_reason: "stop"`.
    where(:path) { [[:sync], [:stream]] }
    with_them do
      it "abandons that path's own attempt, threaded from the Provider onto the retried request" do
        stub_chat.to_raise(Faraday::ConnectionFailed).then.to_return(path == :sync ? ok_body : ok_ndjson)
        retries = TracingRetryTap.new

        response = unwaiting_provider(retries:).complete(request(stream: path == :stream))

        expect(response.text).to eq("pong")
        expect(retries.opened.size).to eq(1)
        expect(retries.abandoned.size).to eq(1)
      end
    end

    # ADMISSION IS GLOBALLY VISIBLE PROCESS STATE, and any spec that deliberately
    # overlaps two round trips on ONE LOCAL ENDPOINT will meet it. Read that as
    # the general statement, not as a note about the one example below:
    # {Provider::Admission} gates every local endpoint at one round trip in
    # flight, `.for` memoises a gate per endpoint in a process-global registry,
    # and the default `http://localhost:11434` is the endpoint most of this file
    # resolves. Two concurrent round trips through one provider therefore
    # SERIALISE rather than overlap -- and a spec whose overlap is coordinated by
    # a latch does not merely serialise, it DEADLOCKS until the acquire deadline,
    # because the second arrival the latch waits for is itself queued behind the
    # first. That is what happened to the example below when admission landed.
    #
    # So a spec that needs a genuine overlap asks for the documented off switch,
    # rather than working around the gate. Its subject here is the retry tap's
    # per-round-trip attempt state, and a real overlap is the only shape that
    # tells that apart from instance state.
    #
    # THE RESETS ARE LOAD-BEARING, NOT DECORATION. `.for` pins whatever
    # {Provider::Admission::ENV_KEY} said at an endpoint's FIRST resolution, so
    # setting the variable is not enough on its own: another example will already
    # have resolved this endpoint and memoised a real gate. Hence a reset on the
    # way in, to force the value to be re-read, and another on the way out, to
    # put the real gate back for whatever runs next. Removing either one leaves
    # a Null gate leaking into unrelated examples, or this helper silently not
    # working at all.
    def without_admission(&block)
      Lain::Provider::Admission.reset!
      with_env("LAIN_PROVIDER_CONCURRENCY" => "0", &block)
    ensure
      Lain::Provider::Admission.reset!
    end

    # The reentrancy contract the retry rollback builds on, and the ONLY shape
    # here that distinguishes a per-round-trip attempt from instance state: two
    # round trips overlap through ONE Provider, each retries, and each must
    # abandon its OWN attempt. `@live = Attempt.new(...)` held on the tap would
    # have the first round trip's retry abandon whichever sibling opened last
    # -- which for the rollback means discarding a healthy stream's bytes and
    # splicing the broken one anyway. {TracingRetryTap::Latch} is what makes
    # the overlap deterministic; over a real loopback socket, the same shape
    # needs no latch.
    it "abandons only its own attempt when two round trips overlap in one provider" do
      %w[alpha beta].each do |marker|
        stub_chat.with { |r| JSON.parse(r.body)["model"] == marker }
                 .to_raise(Faraday::ConnectionFailed).then
                 .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                            body: JSON.generate("model" => marker, "done" => true, "done_reason" => "stop",
                                                "message" => { "role" => "assistant", "content" => "ok-#{marker}" }))
      end
      retries = TracingRetryTap.new(arrivals: 2)
      provider = described_class.new(retries:, config: zero_retry_config, residency: Lain::Provider::Residency::Null.new)

      texts = without_admission do
        %w[alpha beta].map do |marker|
          Thread.new do
            Thread.current[:lain_spec_round_trip] = marker
            provider.complete(request(stream: false, model: marker)).text
          end
        end.map(&:value)
      end

      expect(texts.sort).to eq(%w[ok-alpha ok-beta])
      expect(retries.abandoned.tally).to eq({ "alpha" => 1, "beta" => 1 })
    end
  end

  describe "the endpoint's model residency" do
    let(:journal) { [] }
    let(:held) do
      Lain::Provider::Residency.for(endpoint: Lain::Provider::Ollama::Transport::DEFAULT_API_BASE,
                                    paths: Lain::Paths.new)
    end
    let(:unsent) do
      Class.new do
        define_method(:sync_post) { |*| raise "the request reached the transport" }
      end.new
    end

    # Answers the deadline each round trip asked for, and holds nothing.
    let(:spy) do
      Class.new do
        attr_reader :deadlines

        def initialize = @deadlines = []

        def holding(deadline:, **)
          @deadlines << deadline
          yield
        end
      end.new
    end

    let(:channel) do
      Class.new do
        attr_reader :events

        def initialize = @events = []
        def push(event) = tap { @events << event }
      end.new
    end

    def waited = journal.grep(Lain::Provider::Residency::Waited)

    it "asks a queueing round trip to wait up to its bound, and one that may not queue to wait not at all" do
      queued = described_class.new(transport: transport_sync(tool_call_body), residency: spy, residency_deadline: 7)
      impatient = described_class.new(transport: transport_sync(tool_call_body), residency: spy, queue: false)

      [queued, impatient].each { |provider| provider.complete(request) }

      expect(spy.deadlines).to eq([7, 0])
    end

    it "proceeds once its bound passes while another model is resident, and journals that it proceeded" do
      provider = described_class.new(transport: transport_sync(tool_call_body), journal:, residency_deadline: 0.05)

      response = held.holding(model: "model-a", deadline: 0, journal: []) do
        provider.complete(request(model: "model-b"))
      end

      expect(response).to be_a(Lain::Response)
      expect(waited.map { |record| record.to_h.except(:waited) })
        .to eq([{ endpoint: "http://localhost:11434", model: "model-b", resident: "model-a", outcome: "proceeded" }])
    end

    it "tells its channel, once the patience runs out, which model it is waiting on" do
      patient = Lain::Provider::Residency.for(endpoint: Lain::Provider::Ollama::Transport::DEFAULT_API_BASE,
                                              paths: Lain::Paths.new, patience: 0)
      provider = described_class.new(transport: transport_sync(tool_call_body), channel:, residency: patient,
                                     residency_deadline: 0.05)

      held.holding(model: "model-a", deadline: 0, journal: []) { provider.complete(request(model: "model-b")) }

      expect(channel.events.grep(Lain::Provider::Residency::Waiting).map(&:resident)).to eq(["model-a"])
    end

    it "skips at once, before the wire, when it may not queue and another model is resident" do
      provider = described_class.new(transport: unsent, journal:, queue: false)

      asked = request(model: "model-b")
      swap = -> { held.holding(model: "model-a", deadline: 0, journal: []) { provider.complete(asked) } }

      expect(&swap).to raise_error(Lain::Provider::Residency::Skipped, /model-a/) do |error|
        expect(error).to be_a(Lain::PreWire)
      end
      expect(waited).to be_empty
    end

    it "runs at once beside a request for the same model" do
      provider = described_class.new(transport: transport_sync(tool_call_body), journal:, queue: false)

      response = held.holding(model: "qwen3:4b", deadline: 0, journal: []) { provider.complete(request) }

      expect(response).to be_a(Lain::Response)
      expect(waited).to be_empty
    end
  end

  # The TRAINED window and the SERVED window are different numbers, and
  # only the served one is a denominator anything may divide by. `/api/show`
  # reports the trained maximum out of the GGUF metadata (262,144 for
  # qwen3-coder:30b); the served figure is min(trained, OLLAMA_CONTEXT_LENGTH,
  # per-request num_ctx), and `/api/ps`'s `context_length` -- the number
  # `ollama ps`'s CONTEXT column prints -- is the only place the API states it.
  # See references/ollama/api-show-and-context.md for the full trace.
  describe "#context_window_tokens" do
    # 32,768 is what this box actually serves (docs/devs/debugging-ollama.md:43,
    # `OLLAMA_CONTEXT_LENGTH=32768`); 262,144 is qwen3-coder:30b's trained
    # ceiling. Any answer of 262,144 is an 8x over-estimate of occupancy,
    # which silently disables compaction.
    let(:served) { 32_768 }
    let(:trained) { 262_144 }

    def ps_entry(model, context_length: served)
      entry = { "name" => model, "model" => model, "size" => 18_000_000_000,
                "digest" => "abc123", "expires_at" => "2026-08-17T12:00:00Z", "size_vram" => 18_000_000_000 }
      context_length.nil? ? entry : entry.merge("context_length" => context_length)
    end

    def show_body(architecture: "qwen3moe", context_length: trained)
      { "model_info" => { "general.architecture" => architecture,
                          "#{architecture}.context_length" => context_length },
        "capabilities" => %w[completion tools] }
    end

    # Answers /api/ps only, and blows up loudly if an implementation reaches
    # for the trained number instead -- there is no #show here to call.
    def transport_ps(*entries)
      transport_body({ "models" => entries })
    end

    def transport_body(body)
      Class.new do
        define_method(:process_status) { Struct.new(:body).new(body) }
      end.new
    end

    it "answers the server's cap, never the trained ceiling above it" do
      provider = described_class.new(transport: transport_ps(ps_entry("qwen3-coder:30b")))

      expect(provider.context_window_tokens("qwen3-coder:30b")).to eq(served)
    end

    # `/api/ps` lists LOADED RUNNERS, a concept a serverless host does not
    # have. The deployment answering false is what stops the request being
    # MADE -- not made and rescued: a rescue would still cost a round trip on
    # every window lookup, and would turn an unverified endpoint into live
    # traffic against somebody's quota to learn a 404.
    #
    # The transport EXPLODES rather than recording, and the raised class is
    # outside both rescue arms above on purpose: a double that merely answered
    # an empty body would let a missing gate pass, since "no runners loaded"
    # and "no runners concept" both come out nil.
    it "makes no loaded-runner request at all on an arm that has no runners" do
      transport = Class.new do
        define_method(:process_status) { raise "the cloud arm must not ask /api/ps" }
      end.new

      expect(described_class.cloud(api_key: "sk-test", transport:).context_window_tokens("qwen3-coder:30b")).to be_nil
    end

    it "picks the entry for the model asked about, not the first one loaded" do
      transport = transport_ps(ps_entry("qwen3:4b", context_length: 4_096),
                               ps_entry("qwen3-coder:30b"))

      expect(described_class.new(transport:).context_window_tokens("qwen3-coder:30b")).to eq(served)
    end

    # An untagged model name resolves to :latest, which is how /api/ps prints it.
    it "resolves an untagged model against the :latest entry ollama reports" do
      provider = described_class.new(transport: transport_ps(ps_entry("qwen3:latest", context_length: 8_192)))

      expect(provider.context_window_tokens("qwen3")).to eq(8_192)
    end

    # The load-bearing refusal: a model that is not loaded has no served cap
    # yet, and the trained number is NOT a substitute for it.
    it "answers nil when the model is not loaded, rather than guessing" do
      expect(described_class.new(transport: transport_ps).context_window_tokens("qwen3-coder:30b")).to be_nil
    end

    it "answers nil when a server too old to report context_length omits the field" do
      transport = transport_ps(ps_entry("qwen3-coder:30b", context_length: nil))

      expect(described_class.new(transport:).context_window_tokens("qwen3-coder:30b")).to be_nil
    end

    it "answers nil on a zero, which is ollama's absent-integer, not a window" do
      transport = transport_ps(ps_entry("qwen3-coder:30b", context_length: 0))

      expect(described_class.new(transport:).context_window_tokens("qwen3-coder:30b")).to be_nil
    end

    it "answers nil on a body with no models key at all" do
      expect(described_class.new(transport: transport_body(nil)).context_window_tokens("qwen3-coder:30b")).to be_nil
    end

    # `/api/ps` prints both `name` and `model` from the same `displayName`
    # (`routes.go`'s ps handler), so they cannot legitimately disagree. Where
    # they do, the body is not ollama's, and matching on the second key would
    # hand back ANOTHER model's window -- the forbidden direction, arriving
    # from the field that carries no extra information.
    it "matches on model alone, so a disagreeing name cannot lend its window to another model" do
      transport = transport_ps({ "name" => "qwen3-coder:30b", "model" => "tinyllama:1b",
                                 "context_length" => served })

      expect(described_class.new(transport:).context_window_tokens("qwen3-coder:30b")).to be_nil
    end

    # This sits on the LAUNCH path (CLI::Backend::WindowBook), where an
    # escape is a backtrace instead of a chat. A malformed `--api-base` fails
    # while Faraday BUILDS the request, above its own error middleware, so
    # `wrapping_errors` -- which catches Provider::HTTP::Error and
    # Faraday::Error -- never sees it and `rescue APIError` did not either.
    describe "on an --api-base that is not a usable URL" do
      # The ordinary typo: a host:port with the scheme left off parses, so the
      # provider CONSTRUCTS, and then Faraday's build_exclusive_url calls
      # `end_with?` on the nil host while building the request -- above its own
      # error middleware, so `wrapping_errors` never sees it.
      it "answers nil rather than raising NoMethodError on a base with no scheme" do
        expect(described_class.new(api_base: "localhost:11434").context_window_tokens("qwen3-coder:30b")).to be_nil
      end

      # The failure the NoMethodError arm must NOT swallow. A transport that
      # cannot answer /api/ps at all is a wiring bug, and a silent nil hides it
      # -- which it did, for a canned transport in a seam spec. Told apart by
      # the error's RECEIVER, not by its message.
      it "still raises for a transport that cannot answer at all, rather than reading as an unknown" do
        mute = Class.new { def sync_post(*) = nil }.new

        expect { described_class.new(transport: mute).context_window_tokens("qwen3-coder:30b") }
          .to raise_error(NoMethodError, /process_status/)
      end
    end

    # A denominator lookup answers on the RENDER path. Every unknown is nil --
    # including a body that is not shaped like ollama's, which is reachable
    # whenever `api_base:` points at a proxy or at the wrong service entirely.
    # Four of these raised TypeError/NoMethodError straight through
    # `rescue APIError` before the fix.
    describe "on a body that is not ollama's" do
      where(:case_name, :body) do
        [
          ["a models object instead of an array", { "models" => { "qwen3-coder:30b" => 32_768 } }],
          ["a bare integer where a runner belongs", { "models" => [42] }],
          ["a pair array where a runner belongs", { "models" => [%w[a b]] }],
          ["a null where a runner belongs", { "models" => [nil] }],
          ["a string body", "not json at all"],
          ["an array body", []],
          ["models as a string", { "models" => "qwen3-coder:30b" }]
        ]
      end
      with_them do
        it "answers nil rather than raising on it" do
          provider = described_class.new(transport: transport_body(body))

          expect(provider.context_window_tokens("qwen3-coder:30b")).to be_nil
        end
      end

      it "still finds a well-formed runner sitting behind a junk entry" do
        transport = transport_ps(nil, 42, ps_entry("qwen3-coder:30b"))

        expect(described_class.new(transport:).context_window_tokens("qwen3-coder:30b")).to eq(served)
      end
    end

    # Upstream declares `ContextLength int` (`api/types.go`), so anything that
    # is not already an Integer is a body this code does not understand. Ruby's
    # Integer() would happily REINTERPRET several of these -- "0x40000" as hex
    # is 262,144, the exact 8x over-estimate this card exists to prevent -- so
    # the check is `is_a?`, not a coercion.
    describe "on a context_length that is not an Integer" do
      where(:case_name, :context_length) do
        [
          ["a hex string, which Integer() would read as 262144", "0x40000"],
          ["an underscored string", "262_144"],
          ["a padded decimal string", " 32768 "],
          ["a plain decimal string", "32768"],
          ["a float", 32_768.9],
          ["a null", nil],
          ["an array", [32_768]]
        ]
      end
      with_them do
        it "answers nil rather than coercing it" do
          transport = transport_ps(ps_entry("qwen3-coder:30b").merge("context_length" => context_length))

          expect(described_class.new(transport:).context_window_tokens("qwen3-coder:30b")).to be_nil
        end
      end
    end

    describe "over the real transport", :webmock do
      # The discriminating form of the contract: BOTH endpoints answer, and the
      # trained number is the one sitting there waiting to be picked up by
      # mistake. An implementation reading model_info returns 262,144 here.
      it "answers the served cap while /api/show is loudly offering the trained one" do
        stub_request(:get, "http://localhost:11434/api/ps")
          .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                     body: JSON.generate("models" => [ps_entry("qwen3-coder:30b")]))
        stub_request(:post, "http://localhost:11434/api/show")
          .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                     body: JSON.generate(show_body))

        expect(described_class.new.context_window_tokens("qwen3-coder:30b")).to eq(served)
      end

      # The card's whole safety property, pinned MECHANICALLY. An unused
      # WebMock stub fails nothing, so "we stubbed 262,144 and got 32,768" is
      # circumstantial: it holds for an implementation that reads /api/show and
      # then discards it, and it would keep holding if the stub silently
      # stopped matching. Asserting the request was never MADE is the property.
      it "never asks /api/show at all, so the trained number cannot reach the caller" do
        stub_request(:get, "http://localhost:11434/api/ps")
          .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                     body: JSON.generate("models" => [ps_entry("qwen3-coder:30b")]))
        show = stub_request(:post, "http://localhost:11434/api/show")
               .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                          body: JSON.generate(show_body))

        described_class.new.context_window_tokens("qwen3-coder:30b")

        expect(show).not_to have_been_requested
        expect(a_request(:post, "http://localhost:11434/api/show")).not_to have_been_made
      end

      # The trained length is discoverable; the CAP is not, because
      # nothing is loaded. nil, so ContextWindow's conservative fallback stands.
      it "answers nil when only the trained length is discoverable" do
        stub_request(:get, "http://localhost:11434/api/ps")
          .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                     body: JSON.generate("models" => []))
        stub_request(:post, "http://localhost:11434/api/show")
          .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                     body: JSON.generate(show_body))

        expect(described_class.new.context_window_tokens("qwen3-coder:30b")).to be_nil
      end

      # Note the config: the SHIPPED one, not zero_retry_config. A
      # failure path measured with the retries turned off is not the failure
      # path anyone runs, and this arm's ordinary state is "ollama is not
      # running" -- so the budget is part of the behaviour under test.
      it "answers nil rather than raising when the server is not running" do
        stub_request(:get, "http://localhost:11434/api/ps").to_raise(Faraday::ConnectionFailed)

        expect(described_class.new.context_window_tokens("qwen3-coder:30b")).to be_nil
      end

      it "answers nil rather than raising on a non-2xx" do
        stub_request(:get, "http://localhost:11434/api/ps")
          .to_return(status: 500, headers: { "Content-Type" => "application/json" },
                     body: JSON.generate("error" => "server error"))

        expect(described_class.new.context_window_tokens("qwen3-coder:30b")).to be_nil
      end

      it "answers nil rather than raising on a 404 from a server with no /api/ps" do
        stub_request(:get, "http://localhost:11434/api/ps")
          .to_return(status: 404, headers: { "Content-Type" => "application/json" }, body: "{}")

        expect(described_class.new.context_window_tokens("qwen3-coder:30b")).to be_nil
      end

      it "answers nil rather than raising when the probe times out" do
        stub_request(:get, "http://localhost:11434/api/ps").to_timeout

        expect(described_class.new.context_window_tokens("qwen3-coder:30b")).to be_nil
      end

      # nil above is one answer for two situations a window book must tell
      # apart: a server that answered with nothing resident is cheap to ask
      # again, and a host that never answered costs the probe's whole timeout
      # every time.
      describe "#window_probe" do
        let(:probe) { Lain::Provider::WindowProbe }

        def asked = described_class.new.window_probe("qwen3-coder:30b")

        it "answers the resident window" do
          stub_request(:get, "http://localhost:11434/api/ps")
            .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                       body: JSON.generate("models" => [ps_entry("qwen3-coder:30b")]))

          expect(asked).to eq(probe.resident(served))
        end

        it "answers nothing resident when the server lists no runner for the model" do
          stub_request(:get, "http://localhost:11434/api/ps")
            .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                       body: JSON.generate("models" => []))

          expect(asked).to equal(probe::NONE_RESIDENT)
        end

        it "answers unreachable when the probe times out" do
          stub_request(:get, "http://localhost:11434/api/ps").to_timeout

          expect(asked).to equal(probe::UNREACHABLE)
        end

        it "answers unreachable when the connection is refused" do
          stub_request(:get, "http://localhost:11434/api/ps").to_raise(Faraday::ConnectionFailed)

          expect(asked).to equal(probe::UNREACHABLE)
        end

        it "answers unreachable when the read times out" do
          stub_request(:get, "http://localhost:11434/api/ps").to_raise(Faraday::TimeoutError)

          expect(asked).to equal(probe::UNREACHABLE)
        end

        # A server that answered at all was reached, whatever it said.
        it "answers nothing resident on a non-2xx" do
          stub_request(:get, "http://localhost:11434/api/ps")
            .to_return(status: 500, headers: { "Content-Type" => "application/json" },
                       body: JSON.generate("error" => "server error"))

          expect(asked).to equal(probe::NONE_RESIDENT)
        end

        it "answers nothing resident on a body that is not JSON" do
          stub_request(:get, "http://localhost:11434/api/ps")
            .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: "<html>")

          expect(asked).to equal(probe::NONE_RESIDENT)
        end

        it "answers nothing resident, asking nothing, on an arm with no runners" do
          expect(described_class.cloud(api_key: "sk-test").window_probe("qwen3-coder:30b"))
            .to equal(probe::NONE_RESIDENT)
          expect(a_request(:get, %r{/api/ps})).not_to have_been_made
        end
      end

      # A metadata probe must not inherit the COMPLETION path's retry budget.
      # `ServerError` and `ConnectionFailed` are both in MiddlewareStack's
      # retry_exceptions, so under the shipped config each of these costs three
      # attempts plus backoff -- ~760ms of dead wall time before a denominator
      # lookup on the render path gives up. One attempt is the whole answer.
      describe "the probe's own budget" do
        it "makes exactly one attempt when the server is down, not the completion path's three" do
          stub_request(:get, "http://localhost:11434/api/ps").to_raise(Faraday::ConnectionFailed)

          described_class.new.context_window_tokens("qwen3-coder:30b")

          expect(a_request(:get, "http://localhost:11434/api/ps")).to have_been_made.once
        end

        it "makes exactly one attempt when the server is up but 500s" do
          stub_request(:get, "http://localhost:11434/api/ps")
            .to_return(status: 500, headers: { "Content-Type" => "application/json" },
                       body: JSON.generate("error" => "server error"))

          described_class.new.context_window_tokens("qwen3-coder:30b")

          expect(a_request(:get, "http://localhost:11434/api/ps")).to have_been_made.once
        end

        it "bounds the probe well under the completion path's 300s request_timeout" do
          transport = Lain::Provider::Ollama::Transport.new(Lain::Provider::HTTP::Configuration.new)

          expect(transport.probe_connection.connection.options.timeout)
            .to eq(Lain::Provider::Ollama::Transport::PROBE_TIMEOUT_SECONDS)
          expect(Lain::Provider::Ollama::Transport::PROBE_TIMEOUT_SECONDS).to be < 10
        end

        # The guard the budget change must not break: /api/chat keeps the
        # vendored three attempts, because a completion is worth waiting for.
        it "leaves the completion path's retry budget untouched" do
          stub_request(:post, "http://localhost:11434/api/chat")
            .to_return(status: 500, headers: { "Content-Type" => "application/json" },
                       body: JSON.generate("error" => "boom"))

          expect { described_class.new(config: zero_retry_config).complete(request(stream: false)) }
            .to raise_error(Lain::Provider::Ollama::APIStatusError)
          expect(a_request(:post, "http://localhost:11434/api/chat")).to have_been_made.times(4)
        end
      end
    end
  end

  # The OTHER number, behind a deliberately different name. `/api/show`'s
  # `model_info.<arch>.context_length` is the GGUF's trained maximum, and the
  # describe above spends most of its length refusing to let it near a
  # denominator. An operator-facing `--num-ctx` ceiling check needs it anyway,
  # for the one question it can honestly answer: is the requested value above
  # what this model could ever be served? So it arrives through its own
  # accessor, and the pair of files
  # asserts BOTH halves -- that this one answers the trained figure, and that
  # the served one still never does.
  describe "#trained_context_tokens" do
    let(:trained) { 262_144 }

    def show_body(architecture: "qwen3moe", context_length: trained)
      { "model_info" => { "general.architecture" => architecture,
                          "#{architecture}.context_length" => context_length },
        "capabilities" => %w[completion tools] }
    end

    def transport_show(body)
      Class.new do
        define_method(:model_details) { |_model| Struct.new(:body).new(body) }
      end.new
    end

    it "answers the GGUF's trained maximum, keyed by the model's own architecture" do
      provider = described_class.new(transport: transport_show(show_body))

      expect(provider.trained_context_tokens("qwen3-coder:30b")).to eq(trained)
    end

    # THE SECOND PROBE, and the one with the worse failure. `/api/show` is
    # reached at launch -- `CLI::ChatLaunch#call` -> `Backend#num_ctx` -> here
    # -- whenever `--num-ctx` is set, so an ungated cloud arm fires a live
    # request before the chronicle is even open, to an endpoint nothing has yet
    # verified answers it. `model_metadata?` is a separate predicate from
    # `runner_status?` because these are two endpoints with two meanings, and
    # one predicate covering both is the shape that comes back later as a bug.
    it "makes no model-metadata request at all on an arm whose /api/show is unverified" do
      transport = Class.new do
        define_method(:model_details) { |_model| raise "the cloud arm must not ask /api/show" }
      end.new

      deployment = instance_double(Lain::Provider::Ollama::Deployment, model_metadata?: false, apply: Lain::Provider::HTTP::Configuration.new)

      expect(described_class.new(deployment:, transport:).trained_context_tokens("qwen3-coder:30b")).to be_nil
    end

    # The architecture key is not a constant: `general.architecture` names
    # which `<arch>.context_length` entry is this model's, and a book keyed on
    # a hard-coded "qwen3" would answer nil for every other family.
    it "reads the architecture the body names rather than a hard-coded one" do
      provider = described_class.new(transport: transport_show(show_body(architecture: "llama")))

      expect(provider.trained_context_tokens("llama3:8b")).to eq(trained)
    end

    # Same rule as the served figure, same reason: upstream's GGUF metadata is
    # typed, and `Integer()` reads "0x40000" as 262,144 while truncating a
    # Float. A ceiling built by coercion would REFUSE flags nobody should have
    # been refused.
    describe "on a context_length that is not a positive Integer" do
      where(:shape, :context_length) do
        [
          ["a hex string", "0x40000"],
          ["a plain decimal string", "262144"],
          ["a float", 262_144.5],
          ["a null", nil],
          ["a zero", 0],
          ["an array", [262_144]]
        ]
      end
      with_them do
        it "answers nil rather than coercing that shape" do
          provider = described_class.new(transport: transport_show(show_body(context_length:)))

          expect(provider.trained_context_tokens("qwen3-coder:30b")).to be_nil
        end
      end
    end

    # Degrade, never refuse: a provider that cannot say must not block a
    # launch, so every unknown shape is nil rather than a raise.
    describe "on a body that is not ollama's" do
      where(:body) do
        [
          [nil],
          ["not json at all"],
          [[]],
          [{ "model_info" => "a string" }],
          [{ "model_info" => { "general.architecture" => "qwen3moe" } }],
          [{ "model_info" => { "qwen3moe.context_length" => 262_144 } }]
        ]
      end
      with_them do
        it "answers nil rather than raising on the body" do
          expect(described_class.new(transport: transport_show(body)).trained_context_tokens("q")).to be_nil
        end
      end
    end

    # The same three-way split `#context_window_tokens` makes: a wiring bug
    # stays loud, an operator's flag mistake answers nil.
    it "still raises for a transport that cannot answer at all, rather than reading as an unknown" do
      mute = Class.new { def sync_post(*) = nil }.new

      expect { described_class.new(transport: mute).trained_context_tokens("qwen3:4b") }
        .to raise_error(NoMethodError, /model_details/)
    end

    describe "over the real transport", :webmock do
      it "answers nil rather than raising when the server is not running" do
        stub_request(:post, "http://localhost:11434/api/show").to_raise(Faraday::ConnectionFailed)

        expect(described_class.new.trained_context_tokens("qwen3:4b")).to be_nil
      end

      it "answers nil rather than raising on a 404 for a model the server does not have" do
        stub_request(:post, "http://localhost:11434/api/show")
          .to_return(status: 404, headers: { "Content-Type" => "application/json" },
                     body: JSON.generate("error" => "model not found"))

        expect(described_class.new.trained_context_tokens("nosuch:1b")).to be_nil
      end

      it "names the model it is asking about, since /api/show answers per model" do
        stub_request(:post, "http://localhost:11434/api/show")
          .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                     body: JSON.generate(show_body))

        described_class.new.trained_context_tokens("qwen3-coder:30b")

        expect(a_request(:post, "http://localhost:11434/api/show")
                 .with(body: { model: "qwen3-coder:30b" })).to have_been_made.once
      end

      # The trap this card walks past, in one example: both numbers are live,
      # they differ by 8x, and each accessor answers its own. An implementation
      # that merged the two would pass every example above and fail this one.
      it "answers the trained ceiling while the served accessor answers the runner's window" do
        stub_request(:post, "http://localhost:11434/api/show")
          .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                     body: JSON.generate(show_body))
        stub_request(:get, "http://localhost:11434/api/ps")
          .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                     body: JSON.generate("models" => [{ "name" => "qwen3-coder:30b",
                                                        "model" => "qwen3-coder:30b",
                                                        "context_length" => 32_768 }]))
        provider = described_class.new

        expect(provider.trained_context_tokens("qwen3-coder:30b")).to eq(262_144)
        expect(provider.context_window_tokens("qwen3-coder:30b")).to eq(32_768)
      end

      # The escalation trigger this card carried: a refusal that bought a hang
      # is worse than the flag it refuses. `/api/show` therefore rides the SAME
      # bounded probe budget `/api/ps` does -- one attempt, not the completion
      # path's four -- so a launch cannot spend four retries plus backoff
      # learning a ceiling.
      it "makes exactly one attempt when the server is down, not the completion path's four" do
        stub_request(:post, "http://localhost:11434/api/show").to_raise(Faraday::ConnectionFailed)

        described_class.new.trained_context_tokens("qwen3:4b")

        expect(a_request(:post, "http://localhost:11434/api/show")).to have_been_made.once
      end
    end
  end

  # Asked before a bench spends on a model it was told to route to: `/api/show`
  # knows every model the server has, and a 404 is the server saying it has
  # not got this one. Anything short of an answer is not a no.
  describe "#serves?", :webmock do
    let(:serving) { Lain::Provider::Serving }

    def show(status, body)
      stub_request(:post, "http://localhost:11434/api/show")
        .to_return(status:, headers: { "Content-Type" => "application/json" }, body:)
    end

    it "answers served when the server describes the model" do
      show(200, JSON.generate("model_info" => { "general.architecture" => "qwen3" }))

      expect(described_class.new.serves?("qwen3:4b")).to equal(serving::SERVED)
      expect(a_request(:post, "http://localhost:11434/api/show").with(body: { model: "qwen3:4b" })).to have_been_made
    end

    it "answers not served on a 404" do
      show(404, JSON.generate("error" => "model 'nonesuch:1b' not found"))

      expect(described_class.new.serves?("nonesuch:1b")).to equal(serving::NOT_SERVED)
    end

    it "answers not served on a 410, a retired model" do
      show(410, JSON.generate("error" => "glm-5.1 was retired at 2026-09-25"))

      expect(described_class.new.serves?("glm-5.1")).to equal(serving::NOT_SERVED)
    end

    it "answers unknown when no server answered" do
      stub_request(:post, "http://localhost:11434/api/show").to_raise(Faraday::ConnectionFailed)

      expect(described_class.new.serves?("qwen3:4b")).to equal(serving::UNKNOWN)
    end

    it "answers unknown on a server error" do
      show(500, JSON.generate("error" => "server error"))

      expect(described_class.new.serves?("qwen3:4b")).to equal(serving::UNKNOWN)
    end

    it "answers unknown on a 200 whose body is not a description" do
      show(200, "[]")

      expect(described_class.new.serves?("qwen3:4b")).to equal(serving::UNKNOWN)
    end

    it "answers unknown, asking nothing, on an arm whose /api/show is unverified" do
      deployment = instance_double(Lain::Provider::Ollama::Deployment, model_metadata?: false, apply: Lain::Provider::HTTP::Configuration.new)

      expect(described_class.new(deployment:).serves?("gpt-oss:120b")).to equal(serving::UNKNOWN)
      expect(a_request(:post, %r{/api/show})).not_to have_been_made
    end
  end

  # A transport double whose #stream wires the SAME on_data proc production
  # code builds -- `Provider::HTTP::Streaming::FaradayHandlers.build`'s v2
  # handler, with a real `Faraday::Env` -- rather than replaying chunks
  # straight to the block. That is the difference between a double that
  # exercises the surviving handler and one that bypasses it entirely.
  def v2_handler_stream_transport(chunks)
    Class.new do
      # rubocop:disable-next Lint/UnusedBlockArgument -- see #transport_sync
      define_method(:stream) do |_payload, _headers = {}, attempt: nil, frame: nil, &on_chunk|
        handler = Lain::Provider::HTTP::Streaming::FaradayHandlers.build(
          on_chunk: ->(chunk, _env) { on_chunk.call(chunk) },
          on_failed_response: ->(*_args) { raise "on_failed_response must not be called for a 200 response" }
        )
        env = Faraday::Env.from(status: 200)
        chunks.each { |chunk| handler.call(chunk, 0, env) }
      end
    end.new
  end

  # A transport double that captures the payload it was handed.
  def capturing_transport
    Class.new do
      attr_reader :payload

      # rubocop:disable-next Lint/UnusedMethodArgument -- see #transport_sync
      def sync_post(payload, _headers = {}, attempt: nil, frame: nil)
        @payload = payload
        Struct.new(:body).new({ "message" => { "role" => "assistant", "content" => "ok" }, "done_reason" => "stop" })
      end
    end.new
  end

  describe "#model_identity" do
    def identity_transport(show:, running:)
      Class.new do
        define_method(:model_details) { |_model| show.respond_to?(:call) ? show.call : Struct.new(:body).new(show) }
        define_method(:tags) { running.respond_to?(:call) ? running.call : Struct.new(:body).new(running) }
      end.new
    end

    let(:show) { { "details" => { "quantization_level" => "Q4_K_M" } } }
    let(:resident) { { "models" => [{ "model" => "qwen3:4b", "digest" => "sha256:abc" }] } }

    def identity(show: self.show, running: resident, model: "qwen3:4b")
      described_class.new(transport: identity_transport(show:, running:)).model_identity(model)
    end

    it "reads the quant off /api/show and the digest off the resident runner" do
      expect(identity).to eq(Lain::Provider::ModelIdentity.new(digest: "sha256:abc", quant: "Q4_K_M"))
    end

    it "matches an untagged request to the :latest runner ollama prints back" do
      latest = { "models" => [{ "model" => "qwen3:latest", "digest" => "sha256:abc" }] }

      expect(identity(running: latest, model: "qwen3").digest).to eq("sha256:abc")
    end

    it "records a model the server does not list as unrecorded and still records its quant" do
      expect(identity(running: { "models" => [{ "model" => "other:1b", "digest" => "sha256:zzz" }] }))
        .to have_attributes(digest: "unrecorded", quant: "Q4_K_M")
    end

    it "gives a cold server and a warm one the same weights" do
      server = lambda do |loaded|
        Class.new do
          define_method(:model_details) do |_|
            Struct.new(:body).new({ "details" => { "quantization_level" => "Q4_K_M" } })
          end
          define_method(:tags) do
            Struct.new(:body).new({ "models" => [{ "model" => "qwen3:4b", "digest" => "sha256:abc" }] })
          end
          define_method(:process_status) { Struct.new(:body).new({ "models" => loaded }) }
        end.new
      end
      identities = [[], [{ "model" => "qwen3:4b", "digest" => "sha256:abc" }]].map do |loaded|
        described_class.new(transport: server.call(loaded)).model_identity("qwen3:4b")
      end

      expect(identities.uniq).to eq([Lain::Provider::ModelIdentity.new(digest: "sha256:abc", quant: "Q4_K_M")])
    end

    it "asks the pulled-model listing and never the loaded-runner one" do
      transport = Class.new do
        define_method(:model_details) { |_| Struct.new(:body).new({}) }
        define_method(:tags) { Struct.new(:body).new({ "models" => [] }) }
        define_method(:process_status) { raise "residency is not provenance" }
      end.new

      expect(described_class.new(transport:).model_identity("qwen3:4b")).to have_attributes(digest: "unrecorded")
    end

    it "records a timed-out listing as unrecorded" do
      expect(identity(running: -> { raise Faraday::TimeoutError })).to have_attributes(digest: "unrecorded")
    end

    it "records a quant the description omits as unrecorded" do
      expect(identity(show: { "capabilities" => [] })).to have_attributes(digest: "sha256:abc", quant: "unrecorded")
    end

    it "records an unanswered /api/tags as an unrecorded digest" do
      ps = -> { raise Faraday::TimeoutError }

      expect(identity(running: ps)).to have_attributes(digest: "unrecorded", quant: "Q4_K_M")
    end

    it "records an unanswered /api/show as an unrecorded quant" do
      show = -> { raise Faraday::ConnectionFailed, "refused" }

      expect(identity(show:)).to have_attributes(digest: "sha256:abc", quant: "unrecorded")
    end

    it "records a body that is not a description as unrecorded in both parts" do
      expect(identity(show: "nope", running: "nope")).to have_attributes(digest: "unrecorded", quant: "unrecorded")
    end

    it "records an empty digest and an empty quant as unrecorded" do
      expect(identity(show: { "details" => { "quantization_level" => "" } },
                      running: { "models" => [{ "model" => "qwen3:4b", "digest" => "" }] }))
        .to have_attributes(digest: "unrecorded", quant: "unrecorded")
    end

    it "reads a failure inside the HTTP stack, not in the transport, as unrecorded" do
      expect(described_class.new(api_base: "localhost:11434").model_identity("qwen3:4b"))
        .to have_attributes(digest: "unrecorded", quant: "unrecorded")
    end

    it "still raises for a transport that cannot answer /api/show at all" do
      mute = Class.new { def tags = Struct.new(:body).new({ "models" => [] }) }.new

      expect { described_class.new(transport: mute).model_identity("qwen3:4b") }
        .to raise_error(NoMethodError, /model_details/)
    end

    it "still raises for a transport that cannot answer /api/tags at all" do
      mute = Class.new { def model_details(_model) = Struct.new(:body).new({}) }.new

      expect { described_class.new(transport: mute).model_identity("qwen3:4b") }
        .to raise_error(NoMethodError, /tags/)
    end

    it "states nothing for a deployment with no model metadata, asking nothing" do
      transport = Class.new do
        define_method(:model_details) { |_| raise "cloud must not ask /api/show" }
        define_method(:tags) { raise "cloud must not ask /api/tags" }
      end.new

      deployment = instance_double(Lain::Provider::Ollama::Deployment, model_metadata?: false, apply: Lain::Provider::HTTP::Configuration.new)

      expect(described_class.new(deployment:, transport:).model_identity("qwen3:4b")).to be_nil
    end
  end

  describe "#thinking_levels" do
    def levels_of(values)
      body = { "thinking" => { "values" => values } }
      transport = Class.new { define_method(:model_details) { |_| Struct.new(:body).new(body) } }.new
      described_class.new(transport:).thinking_levels("m")
    end

    it "keeps the booleans a model lists beside its graded names, in order" do
      expect(levels_of([false, "low", "medium", "high", "max"])).to eq([false, "low", "medium", "high", "max"])
    end

    it "keeps a list of booleans alone" do
      expect([levels_of([false, true]), levels_of([true]), levels_of([false])]).to eq([[false, true], [true], [false]])
    end

    it "drops an entry that is neither a boolean nor a string" do
      expect(levels_of([1, "low", nil])).to eq(["low"])
    end
  end
end
