# frozen_string_literal: true

require "json"

RSpec.describe Lain::Middleware::RefuseSecretWrites do
  subject(:middleware) { described_class.new(journal:) }

  let(:journal) { RecordingChannel.new }

  def tool_call(name: "memory_write", input: {})
    Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name:, input:)
  end

  def improvement(note, **fields)
    { "note" => note, "kind" => "slot", "signal" => "cache_rewrites", "evidence_digests" => "deadbeef", **fields }
  end

  # Runs `effect` through the middleware. Returns [resulting_env,
  # downstream_was_called] -- downstream's own env transformation (merging a
  # canned ok Result) is how a refusal's "never called" is told apart from a
  # pass-through that merely produced the same-shaped env by coincidence.
  def run(effect, middleware: self.middleware)
    called = false
    env = middleware.call({ effect:, context: nil }) do |inner|
      called = true
      inner.merge(result: Lain::Tool::Result.ok("wrote"))
    end
    [env, called]
  end

  describe "middleware citizenship" do
    it "is frozen -- stateless beyond its injected journal and oracle" do
      expect(middleware).to be_frozen
    end

    it "defaults journal and oracle so bare construction needs no guard" do
      benign = tool_call(input: { "id" => "a", "description" => "b", "body" => "c" })
      bare_call = lambda do
        described_class.new.call({ effect: benign, context: nil }) { |env| env.merge(result: Lain::Tool::Result.ok("x")) }
      end
      expect(&bare_call).not_to raise_error
    end
  end

  describe "a secret never reaches the index" do
    it "skips downstream, returns an error Result, and journals write_refused without the secret bytes" do
      secret = "sk-#{"a" * 20}"
      env, called = run(tool_call(input: { "id" => "creds", "description" => "oops", "body" => secret }))

      expect(called).to be(false)
      expect(env.fetch(:result)).to be_a(Lain::Tool::Result)
      expect(env.fetch(:result).error?).to be(true)
      expect(env.fetch(:result).content).to withhold(secret)

      expect(journal.events.size).to eq(1)
      refusal = journal.events.first
      expect(refusal).to be_a(Lain::Telemetry::WriteRefused)
      expect(refusal.tool_use_id).to eq("tu_1")
      expect(refusal.pattern).to eq("openai-style api key")
      expect(refusal.pattern).to withhold(secret)
      expect(JSON.generate(refusal.to_journal)).to withhold(secret)
    end
  end

  describe "ordinary writes pass through untouched" do
    it "lets a benign memory_write proceed, with nothing journaled" do
      benign = tool_call(input: { "id" => "dosage", "description" => "Adult dosage", "body" => "500mg twice daily" })
      env, called = run(benign)

      expect(called).to be(true)
      expect(env.fetch(:result).error?).to be(false)
      expect(journal.events).to be_empty
    end
  end

  describe "only write-shaped effects are guarded" do
    it "passes a non-memory_write effect through even when its input looks secret-ish" do
      secret_ish = tool_call(name: "bash", input: { "command" => "echo sk-#{"a" * 20}" })
      env, called = run(secret_ish)

      expect(called).to be(true)
      expect(env.fetch(:result).error?).to be(false)
      expect(journal.events).to be_empty
    end

    it "passes a read_file effect through even when its input looks secret-ish" do
      secret_ish = tool_call(name: "read_file", input: { "path" => "/etc/AKIA#{"A" * 16}.pem" })
      _env, called = run(secret_ish)

      expect(called).to be(true)
      expect(journal.events).to be_empty
    end
  end

  describe "deterministic pattern shapes" do
    {
      "sk-#{"a" * 20}" => "openai-style api key",
      "AKIA#{"A" * 16}" => "aws access key id",
      "-----BEGIN RSA PRIVATE KEY-----\nMIIB...\n-----END RSA PRIVATE KEY-----" => "pem private key block",
      "password: hunter2" => "credential assignment",
      "the deploy key is #{%w[sk_live_ Zx9Qw8Lm2P].join}" => "stripe key"
    }.each do |sample, pattern_name|
      it "names #{pattern_name.inspect} for a refused body shaped like it" do
        _env, called = run(tool_call(input: { "id" => "x", "description" => "y", "body" => sample }))

        expect(called).to be(false)
        expect(journal.events.first.pattern).to eq(pattern_name)
      end
    end

    ["AWS_SECRET_ACCESS_KEY=abc123def", "DB_PASSWORD=hunter2pass", "GITHUB_TOKEN=ghx_abc123",
     "OPENAI_API_KEY=sk-abc123", "STRIPE_SECRET=abc123def", "SECRET_KEY_BASE=abc123def456",
     "export SLACK_TOKEN=xoxb-abc123"].each do |body|
      it "refuses #{body.inspect} naming a credential assignment" do
        env, called = run(tool_call(input: { "id" => "x", "description" => "y", "body" => body }))

        expect(called).to be(false)
        expect(journal.events.map(&:pattern)).to eq(["credential assignment"])
        expect(env.fetch(:result).content).to include("credential assignment")
      end
    end

    ["token_count = 5", "max_tokens: 100", "note: remember this", "access_token = request.headers['X']",
     "id_token: nil", "refresh_token: params[:refresh]", "auth_token = SecureRandom.hex", "reset_password = true",
     "confirm_password: string", "page_token = resp.next", "client_secret: <%= ENV['X'] %>",
     "token = get_token2()", "token = response2.body", "token = $abc123", "token = @tok3n_x",
     "token = abc12", "auth_token = Lain::Token", "token = ::Token", "token: :bearer",
     %(token = "Bearer \#{t}")].each do |body|
      it "stores #{body.inspect}, which is ordinary code" do
        env, called = run(tool_call(input: { "id" => "x", "description" => "y", "body" => body }))

        expect(called).to be(true)
        expect(env.fetch(:result).error?).to be(false)
        expect(journal.events).to be_empty
      end
    end

    # The reviewer's false-positive probe: "sk-" embedded in a hyphenated word
    # ("ask-someone...") satisfied the unanchored key regex, so benign prose was
    # refused under a pattern name it never honestly matched. The key shape must
    # stand alone -- nothing word-like or hyphenated may run into the "sk-".
    ["the ski trip was great, we should do it again ask-someone-to-help-with-planning-next-year",
     "this-is-just-a-long-hyphenated-slug-ask-for-directions-please-thanks-a-lot"].each do |prose|
      it "does not mistake #{prose[0, 44].inspect}... for an api key" do
        _env, called = run(tool_call(input: { "id" => "notes", "description" => "prose", "body" => prose }))

        expect(called).to be(true)
        expect(journal.events).to be_empty
      end
    end

    it "still refuses a real-shaped sk- key at start-of-string, mid-sentence, and after punctuation" do
      ["sk-#{"a" * 20}", "my key is sk-#{"a" * 20}", "KEY=sk-#{"a" * 20}"].each do |body|
        refusals = RecordingChannel.new
        guard = described_class.new(journal: refusals)
        _env, called = run(tool_call(input: { "id" => "x", "description" => "y", "body" => body }),
                           middleware: guard)

        expect(called).to be(false)
        expect(refusals.events.first.pattern).to eq("openai-style api key")
      end
    end
  end

  describe "the injectable predicate seam" do
    it "is a Null Object by default: never flags input on its own" do
      benign = tool_call(input: { "id" => "a", "description" => "b", "body" => "nothing secret here" })
      _env, called = run(benign)
      expect(called).to be(true)
    end

    it "is swappable: an injected oracle can refuse input no deterministic pattern matches" do
      oracle = Class.new do
        def secret?(_input) = true
      end.new
      guarded = described_class.new(journal:, oracle:)

      benign_shaped = tool_call(input: { "id" => "a", "description" => "b", "body" => "looks fine to a regex" })
      env, called = run(benign_shaped, middleware: guarded)

      expect(called).to be(false)
      expect(env.fetch(:result).error?).to be(true)
      expect(journal.events.size).to eq(1)
      expect(journal.events.first.pattern).to eq(Lain::Middleware::RefuseSecretWrites::ORACLE_DECLINE)
    end
  end

  # A regex hit means "this looks like a credential"; an oracle decline
  # means "this is not worth remembering". They used to journal under the same
  # grammar, which recorded a judgment call as a security finding.
  describe "a memory body that holds a masked placeholder" do
    def write_back(body, name: "memory_write")
      run(tool_call(name:, input: { "id" => "cache-note", "description" => "d", "body" => body }))
    end

    it "is refused under a fresh id, saying a placeholder is not a fact" do
      env, called = write_back("API_KEY=<redacted:1>")

      expect(called).to be(false)
      expect(env.fetch(:result)).to have_attributes(is_error: true)
      expect(env.fetch(:result).content).to include("memory_write refused", "a redaction placeholder is not a fact")
      expect(journal.events.first.pattern).to eq(described_class::PLACEHOLDER_DECLINE)
      expect(described_class).to be_decline(journal.events.first.pattern)
    end

    it "refuses a body that merely quotes a placeholder, so the model rewrites it without one" do
      env, called = write_back("the read tool shows secrets as <redacted:1>")

      expect(called).to be(false)
      expect(env.fetch(:result).content).to include("a redaction placeholder is not a fact")
    end

    it "refuses a placeholder in the description" do
      env, called = run(tool_call(input: { "id" => "fresh", "description" => "key is <redacted:3>", "body" => "ok" }))

      expect(called).to be(false)
      expect(env.fetch(:result)).to have_attributes(is_error: true)
    end

    it "refuses a placeholder in a source" do
      _, called = run(tool_call(input: { "id" => "fresh", "description" => "d", "body" => "b",
                                         "sources" => ["<redacted:1>"] }))

      expect(called).to be(false)
    end

    it "lets the literal angle-bracket word without an ordinal through" do
      _, called = write_back("prose may say <redacted> when it means a removed value")

      expect(called).to be(true)
    end

    it "lets a body that only mentions the word redacted through" do
      _, called = write_back("the redacted:1 form is how a masked region reads")

      expect(called).to be(true)
    end

    it "lets an improvement_write holding a placeholder through" do
      _, called = run(tool_call(name: "improvement_write", input: improvement("saw <redacted:1> in a read")))

      expect(called).to be(true)
    end
  end

  describe "a memory item read masked this session" do
    let(:session) { Lain::Session.new.record_withheld(Lain::Session::Withheld::Source.memory("cache-note")) }

    def rewrite(id, body)
      effect = tool_call(input: { "id" => id, "description" => "d", "body" => body })
      called = false
      env = middleware.call({ effect:, context: session }) { |inner| (called = true) && inner }
      [env, called]
    end

    it "refuses a rewrite with no placeholder, saying to leave it or write a new item" do
      env, called = rewrite("cache-note", "token_count = 1")

      expect(called).to be(false)
      expect(env.fetch(:result)).to have_attributes(is_error: true)
      expect(env.fetch(:result).content)
        .to include("read masked this session", "cannot be rewritten from that read", "leave it, or write a new item")
      expect(journal.events.first.pattern).to eq(described_class::MASKED_DECLINE)
    end

    it "lets a write to another id through" do
      _, called = rewrite("fresh-note", "token_count = 1")

      expect(called).to be(true)
    end
  end

  describe "an oracle's decline is not a credential match" do
    let(:declining) do
      always = Class.new do
        def secret?(_input) = true
      end.new
      described_class.new(journal:, oracle: always)
    end

    def refuse_by_pattern
      run(tool_call(input: { "id" => "creds", "description" => "oops", "body" => "AKIA#{"A" * 16}" }))
    end

    def refuse_by_decline
      run(tool_call(input: { "id" => "a", "description" => "b", "body" => "looks fine to a regex" }),
          middleware: declining)
    end

    it "records a pattern hit under the name of the pattern that matched" do
      refuse_by_pattern

      reason = journal.events.first.pattern
      expect(reason).to eq("aws access key id")
      expect(described_class).not_to be_decline(reason)
    end

    it "records a decline under a reason distinguishable from every pattern name" do
      refuse_by_decline

      reason = journal.events.first.pattern
      expect(reason).to eq(described_class::ORACLE_DECLINE)
      expect(described_class::PATTERNS.keys).not_to include(reason)
      expect(described_class).to be_decline(reason)
    end

    # Escaped and anchored to match what `.decline?` actually tests: the
    # prefix is inert as a regex today, but a later one need not be.
    it "keeps the decline prefix out of every pattern name, so the distinction cannot drift" do
      reserved = /\A#{Regexp.escape(described_class::DECLINE_PREFIX)}/o
      expect(described_class::PATTERNS.keys.grep(reserved)).to be_empty
      expect(described_class::PATTERNS.keys.select { |name| described_class.decline?(name) }).to be_empty
    end

    it "tells the model what to do instead, so its only move is not an identical retry" do
      decline_env, = refuse_by_decline

      expect(decline_env.fetch(:result).content).to include("write substantive content")
    end

    it "tells the model which happened, and never describes a decline as a credential" do
      pattern_env, = refuse_by_pattern
      decline_env, = refuse_by_decline

      expect(pattern_env.fetch(:result).content).to include("aws access key id pattern")
      expect(decline_env.fetch(:result).content).not_to eq(pattern_env.fetch(:result).content)
      expect(decline_env.fetch(:result).content).not_to match(/pattern|credential|secret/i)
    end
  end

  describe "the memory-save oracle wired through the seam" do
    it "refuses through the SAME seam a plain oracle does, for a write the regex never catches" do
      gate = Lain::Oracle::MemorySave::Gate.new
      guarded = described_class.new(journal:, oracle: gate)
      # Contentless, not opaque: the gate declines a body with nothing in it
      # to save. An earlier vehicle here was a 40-char blob, which a later
      # recalibration correctly rules WORTH saving -- an opaque identifier is
      # still content, and a credential-shaped one is PATTERNS' job, not the
      # oracle's. What this example needs is only a body no regex names and
      # the gate still refuses.
      contentless = "   \t  "
      expect(described_class::PATTERNS.filter_map { |name, shape| name if shape.match?(contentless) }).to be_empty

      env, called = run(tool_call(input: { "id" => "x", "description" => "y", "body" => contentless }),
                        middleware: guarded)

      expect(called).to be(false)
      expect(env.fetch(:result).error?).to be(true)
      expect(journal.events.size).to eq(1)
      expect(journal.events.first.pattern).to eq(described_class::ORACLE_DECLINE)
      expect(described_class).to be_decline(journal.events.first.pattern)
    end

    it "lets a write both the regex and the oracle judge safe proceed" do
      gate = Lain::Oracle::MemorySave::Gate.new
      guarded = described_class.new(journal:, oracle: gate)
      benign = tool_call(input: { "id" => "dosage", "description" => "Adult dosage", "body" => "500mg twice daily" })

      env, called = run(benign, middleware: guarded)

      expect(called).to be(true)
      expect(env.fetch(:result).error?).to be(false)
      expect(journal.events).to be_empty
    end
  end

  describe "the secret guard covers the second writer and names it" do
    it "refuses a credential that arrives in a config note's change, not its note" do
      change = %(env set: { "KEY" => "AKIA#{"A" * 16}" })
      env, called = run(tool_call(name: "improvement_write",
                                  input: improvement("a clean note", kind: "config", target: "project", change:)))

      expect(called).to be(false)
      expect(env.fetch(:result).content).to include("improvement_write refused")
    end

    it "refuses an improvement_write whose note contains an AKIA credential, naming improvement_write" do
      secret = "AKIA#{"A" * 16}"
      env, called = run(tool_call(name: "improvement_write", input: improvement(secret)))

      expect(called).to be(false)
      expect(env.fetch(:result).error?).to be(true)
      expect(env.fetch(:result).content).to include("improvement_write refused")
      expect(env.fetch(:result).content).to withhold(secret)

      refusal = journal.events.first
      expect(refusal).to be_a(Lain::Telemetry::WriteRefused)
      expect(refusal.pattern).to eq("aws access key id")
    end

    it "produces the SAME telemetry shape a memory_write refusal produces -- only the message names differ" do
      secret = "AKIA#{"A" * 16}"

      memory_journal = RecordingChannel.new
      memory_guard = described_class.new(journal: memory_journal)
      run(tool_call(name: "memory_write", input: { "id" => "x", "description" => "y", "body" => secret }),
          middleware: memory_guard)

      improvement_journal = RecordingChannel.new
      improvement_guard = described_class.new(journal: improvement_journal)
      run(tool_call(name: "improvement_write", input: improvement(secret)),
          middleware: improvement_guard)

      memory_refusal = memory_journal.events.first
      improvement_refusal = improvement_journal.events.first

      expect(improvement_refusal.to_journal.keys).to eq(memory_refusal.to_journal.keys)
      expect(improvement_refusal.pattern).to eq(memory_refusal.pattern)
    end

    # The session records the refused call, input and all, so "nothing was
    # written" is true only of the store the tool writes to -- and the sentence
    # says which one.
    it "names the store a memory_write refusal wrote nothing to" do
      secret = "AKIA#{"A" * 16}"
      env, called = run(tool_call(name: "memory_write", input: { "id" => "x", "description" => "y", "body" => secret }))

      expect(called).to be(false)
      expect(env.fetch(:result).content).to eq(
        "memory_write refused: input matches a aws access key id pattern; nothing was written to memory."
      )
    end

    it "names the store an improvement_write refusal wrote nothing to" do
      env, = run(tool_call(name: "improvement_write", input: improvement("AKIA#{"A" * 16}")))

      expect(env.fetch(:result).content).to end_with("; nothing was written to the improvement notes.")
    end

    it "lets a benign improvement_write proceed, with nothing journaled" do
      benign = tool_call(name: "improvement_write",
                         input: improvement("bash timeout is too aggressive"))
      env, called = run(benign)

      expect(called).to be(true)
      expect(env.fetch(:result).error?).to be(false)
      expect(journal.events).to be_empty
    end
  end

  # A read masks these, so a write that stored them would hand the masked
  # value back in the clear on the next memory_read.
  describe "the named password shapes through a chat's guard stack" do
    let(:recorder) { Lain::Memory::Recorder.new }
    let(:toolset) { Lain::Toolset.new([Lain::Tools::MemoryWrite.new(recorder:, author: Lain::Memory::Author.chat)]) }
    let(:records) { [] }
    let(:layers) do
      detached = Lain::Approval::ToolGuard.detached(journal: records)
      Lain::Approval::ToolGuard.layered(detached.chronicle, detached.guard_inputs, [],
                                        detached.guard_inputs.policy).to_a
    end

    def stored(body)
      dispatch_call("memory_write", { "id" => "n", "description" => "d", "body" => body }, toolset:, layers:)
    end

    def journaled(type) = records.map(&:to_journal).select { _1.fetch("type") == type }

    {
      '{"password": "hunter2pass"}' => "quoted password key",
      "PGPASSWORD=hunter2pass" => "password variable assignment",
      "MYSQL_PWD=hunter2pass" => "password variable assignment",
      "PGPASSWORD='hunter2pass'" => "password variable assignment",
      %(export PGPASSWORD="hunter2pass") => "password variable assignment",
      "MYSQL_PWD='hunter2pass'" => "password variable assignment",
      "postgres://app:hunter2pw@db/main" => "url credentials",
      "Authorization: Bearer abcdefgh12345678" => "bearer header",
      "ghp_#{"a" * 36}" => "github token"
    }.each do |body, shape|
      it "refuses #{body.inspect} naming #{shape.inspect}, and nothing reaches the store" do
        result = stored(body)

        expect(result.error?).to be(true)
        expect(result.content).to include("memory_write refused", shape)
        expect(result.content).not_to include(body)
        expect(recorder.root).to be_nil
        expect(journaled("write_refused").map { _1.fetch("pattern") }).to eq([shape])
        expect(journaled("memory_loaded")).to be_empty
      end
    end

    ["access_token = request.headers['X']", "id_token: nil", "db_password: is stored in vault",
     "PGPASSWORD=$DB_PASSWORD", "postgres://app:${DB_PASSWORD}@db/main", "postgres://app:$PGPASSWORD@db/main",
     '{"password": "${DB_PASS}"}', "postgres://user:pass@localhost/db", "amqp://guest:guest@localhost:5672/",
     "HOST_PWD=/home/tara/dev", "ORIGINAL_PWD=/srv/app", "INITIAL_PWD=/home/tara",
     "http://localhost:3000?email=tara@example.com", "the header is Authorization: Bearer followed by the token",
     "Authorization: Bearer YOUR_TOKEN_HERE", '{"password": "******"}', "postgres://app:......@db/x",
     '{"password": "{{ db_password }}"}'].each do |body|
      it "stores #{body.inspect}" do
        result = stored(body)

        expect(result.error?).to be(false)
        expect(recorder.root).not_to be_nil
        expect(journaled("write_refused")).to be_empty
      end
    end
  end

  describe "in an Agent's tool phase" do
    it "keeps the real recorder untouched: the refused write never lands in the Memory::Index" do
      recorder = Lain::Memory::Recorder.new
      toolset = Lain::Toolset.new([Lain::Tools::MemoryWrite.new(recorder:, author: Lain::Memory::Author.chat)])
      secret = "sk-#{"a" * 20}"

      creds_write = ["tu_1", "memory_write", { "id" => "creds", "description" => "oops", "body" => secret }]
      agent = Lain::Agent.new(
        provider: Lain::Provider::Mock.new(responses: [tool_response(creds_write), text_response("done")]),
        toolset:,
        context: Lain::Context.new(model: "claude-opus-4-8", max_tokens: 1024),
        instrumentation: Lain::Agent::Instrumentation.new(tool_middleware: Lain::Middleware::Stack.new([middleware]))
      )

      agent.ask("please remember this")

      expect(recorder.root).to be_nil
      expect(journal.events.size).to eq(1)
      expect(journal.events.first).to be_a(Lain::Telemetry::WriteRefused)
    end
  end
end
