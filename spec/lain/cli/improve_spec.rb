# frozen_string_literal: true

require "tmpdir"

# The harness-improver pass. Offline, it renders a session's
# {Lain::Friction::Report} plus a per-turn digest summary into the
# `harness_improver` role scaffold and spawns the role ONCE (a one-shot). The
# improver's notes land in the cross-project {Lain::Improvement::Sink}, guarded
# by a dispatch chain THIS class builds with {Middleware::RefuseSecretWrites}
# mounted (the spawn seam supplies no tool middleware). Distinct from
# {CLI::Friction} by AUDIENCE: that pass tells the USER which knob to turn;
# this one tells the lain DEV what lain should grow.
RSpec.describe Lain::CLI::Improve do
  # The committed friction fixture's conversation as the session under review:
  # it produces two real friction signals (rephrase_loop on bash, tool_steering
  # on grep), so the scaffold carries genuine signal lines to assert on. The
  # fixture's own digests are placeholders a report spec asserts on, and this
  # pass reads a session whole, so its turns are re-committed to real content
  # addresses here rather than copied.
  def fixture_path = File.join(__dir__, "..", "..", "fixtures", "friction", "frustrating.ndjson")

  def write_frustrating_session(path)
    header, *turns = File.foreach(fixture_path).map { |line| JSON.parse(line) }
    toolset = Lain::Bench::Session::RecordedToolset.new(schema: header["tools"])
    File.write(path, session_lines(recommitted(turns), recorded_context(header), toolset))
  end

  # An open session, header and turns: all this pass reads.
  def session_lines(timeline, context, toolset)
    records = []
    Lain::SessionRecord::Scribe.new(journal: records, context:, toolset:, writer: CoreGraph::NO_WRITER,
                                    sections: SessionSections.complete)
                               .catch_up(timeline)
    records.map { |record| JSON.generate(record) }.join("\n")
  end

  def recommitted(turns)
    turns.inject(Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)) do |chain, turn|
      chain.commit(role: turn.fetch("role").to_sym, content: turn.fetch("content"), meta: turn.fetch("meta"))
    end
  end

  def recorded_context(header)
    Lain::Context.new(model: header.fetch("model"), max_tokens: header.fetch("max_tokens"), system: header["system"])
  end

  let(:context) { Lain::Context.new(model: "improver-model", max_tokens: 256) }

  # A real tmp XDG tree, not a doubled {Lain::Paths}: this pass's own journal
  # and the improvements sink are both files, and "it was recorded" is a claim
  # about bytes on disk.
  around do |example|
    Dir.mktmpdir do |root|
      @root = root
      @state = File.join(root, "state")
      @project = File.join(root, "project")
      FileUtils.mkdir_p(@project)
      @session_dir = paths.sessions_dir
      write_frustrating_session(session_path)
      @slots = Lain::Prompt::Slots.load(root:)
      example.run
    end
  end

  attr_reader :slots

  def paths = Lain::Paths.new(env: { "HOME" => @root, "XDG_STATE_HOME" => @state })

  def project_dir = Lain::ProjectDir.new(root: @project, paths:)

  def project_hash = paths.project_hash

  def improvements_path = paths.improvements_path

  def session_path(name = "s1") = File.join(@session_dir, "#{name}.ndjson")

  # The pass's own journal directory: its own kind beside `sessions`, keyed by
  # project, so a reader listing this project's chats never finds an improver
  # pass among them.
  def pass_journals
    dir = project_dir.container(described_class::JOURNAL_KIND)
    Dir.exist?(dir) ? Dir.children(dir).sort.map { |name| File.join(dir, name) } : []
  end

  def journaled(type)
    pass_journals.flat_map { |path| Lain::Journal.records(File.foreach(path), type:).to_a }
  end

  def improve(provider, session: "s1", secrets: Lain::Sensitivity::Secrets::Source::DEFAULT)
    described_class.new(path: session_path(session), paths:, project_dir:, secrets:,
                        profile: Lain::CLI::RunProfile.from_options({ provider: "anthropic" }),
                        backend: -> { instance_double(Lain::CLI::Backend, provider:, context:, slots:) })
  end

  # A pass whose backend is never built: a dry report that reached for one fails.
  def dry(session = "s1")
    described_class.new(path: session_path(session), paths:, project_dir:,
                        profile: Lain::CLI::RunProfile.from_options({ provider: "anthropic" }),
                        backend: -> { raise "a dry run built the improver's backend" })
  end

  # An [id, name, input] triple naming an improvement_write for the mock to emit.
  def improvement_write(id, note, kind: "slot", evidence: "d-t1")
    ["tu_#{id}", "improvement_write",
     { "note" => note, "kind" => kind, "signal" => "rephrase_loop:bash", "evidence_digests" => evidence }]
  end

  def written_improvements
    return [] unless File.exist?(improvements_path)

    File.foreach(improvements_path).map { |line| JSON.parse(line) }
  end

  # Every text block across every request the provider was handed -- the scaffold
  # the improver actually saw.
  def prompts_seen(provider)
    provider.requests.flat_map do |request|
      request.messages.flat_map { |message| Array(message["content"]).grep(Hash).map { |block| block["text"] } }
    end.compact
  end

  describe "a dogfood pass records improver notes" do
    it "lands two improvement records carrying the project hash and session id" do
      provider = Lain::Provider::Mock.new(responses: [
                                            tool_response(improvement_write("k1", "add an approval-queue timeout knob",
                                                                            evidence: "d-t8")),
                                            tool_response(improvement_write("k2", "grep description over-claims",
                                                                            kind: "skill", evidence: "d-t5")),
                                            text_response("recorded two improvements")
                                          ])

      report = improve(provider).report

      records = written_improvements
      expect(records.size).to eq(2)
      expect(records.map { |record| record["project_hash"] }).to all(eq(project_hash))
      expect(records.map { |record| record["session"] }).to all(eq("s1"))
      expect(records.map { |record| record["note"] })
        .to contain_exactly("add an approval-queue timeout knob", "grep description over-claims")
      expect(report).to include("harness_improver pass over session s1")
    end

    it "the spawned prompt contains the friction report's signal lines" do
      provider = Lain::Provider::Mock.new(responses: [
                                            tool_response(improvement_write("k1", "a note")),
                                            text_response("done")
                                          ])

      improve(provider).report

      seen = prompts_seen(provider)
      expect(seen.any? { |text| text.include?("rephrase_loop") }).to be(true)
      expect(seen.any? { |text| text.include?("tool_steering") }).to be(true)
      # The whole {Friction::Report} render is embedded verbatim, so the two
      # surfaces cannot drift.
      expected = Lain::Friction::Report.new(Lain::Journal.records(File.foreach(session_path)).to_a).render
      expect(seen.any? { |text| text.include?(expected) }).to be(true)
    end
  end

  # The pass is not a chat, so its record is not a session: it lands in its own
  # kind beside `sessions`, keyed by project. Without it the improver's turn
  # usage, its refusals and its masks all went to a Null channel and nothing
  # could say afterwards what the pass had cost or withheld.
  describe "the pass keeps its own journal" do
    it "records the improver's turn usage under the improve kind, keyed by project" do
      provider = Lain::Provider::Mock.new(responses: [tool_response(improvement_write("k1", "a note")),
                                                      text_response("done")])

      improve(provider).report

      expect(pass_journals.size).to eq(1)
      expect(pass_journals.first)
        .to start_with(File.join(@state, "lain", "improve", paths.project_hash(@project)))
      expect(journaled("turn_usage")).not_to be_empty
    end

    # A Journal that created its file and wrote no record removes it on close,
    # so a dry pass leaves nothing behind -- and opens no file while it is
    # still deciding whether to spawn at all.
    it "leaves no journal behind for a dry run" do
      dry.dry_report

      expect(pass_journals).to be_empty
    end
  end

  describe "the report says what the pass stored" do
    it "leads with the count of notes stored and follows with the model's text" do
      provider = Lain::Provider::Mock.new(responses: [
                                            tool_response(improvement_write("k1", "first note")),
                                            tool_response(improvement_write("k2", "second note", kind: "skill")),
                                            text_response("recorded two improvements")
                                          ])

      lines = improve(provider).report.lines.map(&:chomp)

      expect(lines.first).to include("stored 2 notes")
      expect(lines.last).to eq("recorded two improvements")
    end

    it "says a single note in the singular" do
      provider = Lain::Provider::Mock.new(responses: [tool_response(improvement_write("k1", "a note")),
                                                      text_response("done")])

      expect(improve(provider).report.lines.first.chomp).to end_with("stored 1 note")
    end

    it "says stored nothing when the improver wrote no note" do
      provider = Lain::Provider::Mock.new(responses: [text_response("nothing worth a maintainer's time")])

      expect(improve(provider).report.lines.first).to include("stored nothing")
    end

    it "does not count a note the sink refused" do
      provider = Lain::Provider::Mock.new(responses: [tool_response(improvement_write("k1", "")),
                                                      text_response("done")])

      expect(improve(provider).report.lines.first).to include("stored nothing")
    end
  end

  describe "a pass that does not finish still says what it stored" do
    it "names the ceiling and the stored count when the loop runs past it" do
      stores = [tool_response(improvement_write("k1", "first note")),
                tool_response(improvement_write("k2", "second note", kind: "skill"))]
      loops = Array.new(30) { |i| tool_response(improvement_write("r#{i}", "", kind: "knob#{i}")) }
      provider = Lain::Provider::Mock.new(responses: stores + loops)

      expect { improve(provider).report }
        .to raise_error(Lain::Error, /stopped at the ceiling, stored 2 notes.*ceiling is \d+/) do |error|
        expect(error.cause).to be_a(Lain::Budget::Exceeded)
      end
    end

    it "keeps the notes it stored before the ceiling" do
      loops = Array.new(30) { |i| tool_response(improvement_write("r#{i}", "", kind: "knob#{i}")) }
      provider = Lain::Provider::Mock.new(responses: [tool_response(improvement_write("k1", "kept")), *loops])

      expect { improve(provider).report }.to raise_error(Lain::Error)
      expect(written_improvements.map { |record| record["note"] }).to eq(["kept"])
    end

    it "names the failure and the stored count for a prose tool call, not the envelope" do
      prose = text_response("<tool_call>{\"name\":\"x\"}</tool_call>", stop_reason: :malformed)
      provider = Lain::Provider::Mock.new(responses: [tool_response(improvement_write("k1", "a note")), prose])

      expect { improve(provider).report }.to raise_error(Lain::Error) do |error|
        expect(error.message).to include("stored 1 note")
        expect(error.message).not_to include("tool_call>")
        expect(error.cause).to be_a(Lain::Response::Failed)
      end
    end
  end

  describe "a pass that overflows its window still says what it stored" do
    let(:refusing_class) do
      Class.new(Lain::Provider::Mock) do
        const_set(:Refusal, Class.new(Lain::Error) { include Lain::WindowExceeded })

        def complete(request, **)
          return super if call_count < 2

          raise self.class::Refusal.new('{"error":"requires more system memory"}',
                                        prompt_tokens: 41_000, window_tokens: 32_768, source: "ollama")
        end
      end
    end

    it "names the window, the prompt size and the stored count, not the server body" do
      provider = refusing_class.new(responses: [tool_response(improvement_write("k1", "first")),
                                                tool_response(improvement_write("k2", "second", kind: "skill"))])

      expect { improve(provider).report }.to raise_error(Lain::Error) do |error|
        expect(error.message.lines.size).to eq(1)
        expect(error.message).to include("32768", "41000", "stored 2 notes")
        expect(error.message).not_to include("{")
        expect(error.cause).to be_a(Lain::WindowExceeded)
      end
    end
  end

  describe "the improver cannot write memories" do
    # A named capability the union can hold, without wiring the recorder-bearing
    # real tools (role_spec's idiom).
    def tool(named)
      Class.new(Lain::Tool) do
        define_method(:name) { named.to_s }
        define_method(:description) { "the #{named} capability" }
        define_method(:input_schema) { { type: :object, properties: {} } }
        define_method(:perform) { |_input, _invocation| Lain::Tool::Result.ok("ok") }
      end.new
    end

    it "attenuates to improvement_write, never memory_write" do
      role = Lain::Role::Catalog.fetch(:harness_improver)
      union = Lain::Toolset.new(
        %i[read_file list_files glob grep improvement_write memory_write memory_read].map { |name| tool(name) }
      )

      names = role.attenuate(union).names

      expect(names).to include("read_file", "list_files", "glob", "grep")
      expect(names).to include("improvement_write")
      expect(names).not_to include("memory_write")
    end
  end

  describe "the secret guard gates the improver's writes" do
    let(:pem) { "-----BEGIN PRIVATE KEY-----\nMIIB...\n-----END PRIVATE KEY-----" }

    it "refuses a credential-shaped write with the standard telemetry and continues the pass" do
      provider = Lain::Provider::Mock.new(responses: [
                                            tool_response(improvement_write("k1", pem)),
                                            tool_response(improvement_write("k2", "a clean knob note")),
                                            text_response("done")
                                          ])

      improve(provider).report

      # The PEM write was withheld before the sink; the clean note landed.
      expect(written_improvements.map { |record| record["note"] }).to eq(["a clean knob note"])
      expect(journaled("write_refused").map { |record| record["pattern"] }).to eq(["pem private key block"])
    end
  end

  # The improver reads the session's files, and nobody is at an out-of-chat
  # surface to release a credential region it finds there.
  describe "the read guard masks what the improver reads" do
    let(:secret) { "AKIAIOSFODNN7EXAMPLE" }

    def blocks_sent(provider) = provider.requests.flat_map { |request| request.messages.flat_map { |m| m["content"] } }

    def result_of(provider, id)
      block = blocks_sent(provider).grep(Hash).find { |b| b["type"] == "tool_result" && b["tool_use_id"] == id }
      Array(block.fetch("content")).map { |part| part.is_a?(Hash) ? part["text"] : part }.join("\n")
    end

    it "masks a credential region in a file the improver reads" do
      path = File.join(@root, "creds.txt")
      File.write(path, "harmless line\naws_access_key_id = #{secret}\ntail\n")
      provider = Lain::Provider::Mock.new(responses: [tool_response(["tu_r", "read_file", { "path" => path }]),
                                                      text_response("done")])

      improve(provider).report

      expect(result_of(provider, "tu_r")).to include("<redacted:1>")
      expect(result_of(provider, "tu_r")).not_to include(secret)
    end
  end

  describe "a session whose retry folds 2 results" do
    def text(body) = [{ "type" => "text", "text" => body }]

    def say(from, body, causal: [])
      from.commit(role: :user, content: text(body), causal_parents: causal)
    end

    def call_turns
      use = { "type" => "tool_use", "id" => "t1", "name" => "boom", "input" => {} }
      result = { "type" => "tool_result", "tool_use_id" => "t1", "content" => "no", "is_error" => true }
      Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store).commit(role: :user, content: text("go"))
                        .commit(role: :assistant, content: [use]).commit(role: :user, content: [result])
    end

    def child_turn_line(branch)
      record = Lain::Telemetry::ChildTurn.from_event(branch.head).to_h
      JSON.generate(record.merge(type: Lain::SessionRecord::CHILD_TURN_TYPE))
    end

    def write_fan_in_session(path)
      base = call_turns
      x = say(base, "x")
      y = say(base, "y")
      tips = [say(x, "tip_x", causal: [y.head_digest]), say(y, "tip_y", causal: [x.head_digest])]
      retry_use = [{ "type" => "tool_use", "id" => "t2", "name" => "boom", "input" => {} }]
      folded = base.commit(role: :assistant, content: retry_use, causal_parents: tips.map(&:head_digest))
      lines = session_lines(folded, context, Lain::Bench::Session::RecordedToolset.new(schema: []))
      File.write(path, [lines, *[x, y, *tips].map { |branch| child_turn_line(branch) }].join("\n"))
      [x.head_digest, y.head_digest]
    end

    it "names both maximal common ancestors as the cause in what the improver is shown" do
      bounds = write_fan_in_session(session_path("fan"))

      expect(dry("fan").dry_report).to include(bounds.sort.join(", "))
    end
  end

  describe "a session whose rebills are mostly render_changed" do
    def request_sent(prefix, anchor, system)
      { "type" => "request_sent", "digest" => "blake3:req", "prefix_chain_version" => Lain::Request::PREFIX_CHAIN_VERSION,
        "payload" => { "model" => "claude-opus-4-8", "tools" => [], "system" => system },
        "prefix_digests" => [[0, prefix]], "stands_on" => anchor }
    end

    def usage
      { "type" => "turn_usage", "digest" => "blake3:turn", "model" => "claude-opus-4-8",
        "usage" => { "input_tokens" => 10, "output_tokens" => 10,
                     "cache_creation_input_tokens" => 1_000, "cache_read_input_tokens" => 0 } }
    end

    def append_rebill(path)
      digests = File.foreach(path).map { JSON.parse(_1) }.select { _1["type"] == "turn" }.map { _1["digest"] }
      extra = [request_sent("a", digests.first, "s"), usage, request_sent("b", digests.last, "s"), usage]
      File.write(path, "\n#{extra.map { JSON.generate(_1) }.join("\n")}", mode: "a")
    end

    it "carries the render_changed cause and its knob in the scaffold's friction section" do
      append_rebill(session_path)

      expect(dry.dry_report).to include("the render changed (compaction, recall or workspace) 1",
                                        "compaction, recall and the workspace tail")
    end
  end

  # A release put real bytes on the record for THAT session's model. This pass
  # is a second reader, out of chat, with nobody at a surface to release
  # anything to it -- {CLI::ToolGuard::Unreleased}'s posture, applied to the
  # prompt instead of to a tool result. The dry surface is where a human reads
  # the scaffold, so it is masked by the same walk rather than separately.
  describe "the scaffold is masked before any provider sees it" do
    let(:secret) { "AKIAIOSFODNN7EXAMPLE" }

    def write_session_echoing(path, text)
      timeline = CoreGraph.timeline.commit(role: :user, content: [{ "type" => "text", "text" => text }])
      File.write(path, session_lines(timeline, context, Lain::Bench::Session::RecordedToolset.new(schema: [])))
    end

    it "withholds a released credential the session echoed into a turn's text" do
      write_session_echoing(session_path("leaky"), "the deploy key is #{secret} and it works")
      provider = Lain::Provider::Mock.new(responses: [text_response("nothing to note")])

      improve(provider, session: "leaky").report

      seen = prompts_seen(provider).join("\n")
      expect(seen).to include("<redacted:1>")
      expect(seen).not_to include(secret)
    end

    # Only the RECORD's bytes are masked. A turn digest is a high-entropy token
    # the detector would withhold, and a scaffold that asked the improver to
    # cite digests it had just masked would be useless -- as would a friction
    # report whose every signal named `<redacted:3>`.
    it "leaves the digests the improver is told to cite intact" do
      write_session_echoing(session_path("leaky"), "the deploy key is #{secret} and it works")
      digest = Lain::Journal.records(File.foreach(session_path("leaky")), type: "turn").first["digest"]

      report = dry("leaky").dry_report

      expect(report).to include(digest)
      expect(report).not_to include(secret)
    end

    it "masks a value the run's environment lent, wherever it appears, though no detector shapes it" do
      literal = "correcthorsebatterystaple"
      secrets = Lain::Sensitivity::Secrets::Source.new(
        child_env: Lain::Exec::ChildEnv.new(env: { "API_TOKEN" => literal }),
        history: Lain::Sensitivity::HistoryLiterals::Null
      )
      write_session_echoing(session_path("lent"), "the word is #{literal}, and #{literal} again")
      provider = Lain::Provider::Mock.new(responses: [text_response("nothing to note")])

      improve(provider, session: "lent", secrets:).report

      expect(prompts_seen(provider).join("\n")).not_to include(literal)
    end

    it "masks a bare repeat of a secret an earlier turn revealed in context" do
      value = "Zq8vK2mXp9Lw4Rt7Yb3N"
      said = ->(text) { [{ "type" => "text", "text" => text }] }
      timeline = CoreGraph.timeline.commit(role: :user, content: said["DB_PASSWORD=#{value}"])
                          .commit(role: :assistant, content: said["noted"])
                          .commit(role: :user, content: said[value])
      File.write(session_path("repeat"),
                 session_lines(timeline, context, Lain::Bench::Session::RecordedToolset.new(schema: [])))

      expect(dry("repeat").dry_report).not_to include(value)
    end
  end

  # A value a project's sensitive path held in git history reaches no reader
  # through a file read, and no detector shapes it, so the pass masks it as a
  # chat's board does: under the built-in table and under the project's own.
  describe "the values a project's sensitive paths hold in history" do
    let(:history) { "plainhistoryvalue" }
    let(:table) { "customtablevalue" }
    let(:root) { File.join(@root, "repo") }
    let(:project) { Lain::Project.new(root:, cwd: root, kind: :project, detected_by: :flag) }
    let(:ollama) { Lain::CLI::RunProfile.from_options({ provider: "ollama", model: "qwen3:4b" }) }

    # HEAD~1 committed both files and HEAD deleted them, so only history holds
    # the values. Only the project's own table marks creds.txt secret.
    def seed_history
      SeedRepo.derived("improve history secrets", into: root) do |dir|
        FileUtils.mkdir_p(File.join(dir, "deploy"))
        File.write(File.join(dir, ".env"), "SERVICE_PASSWORD=#{history}\n")
        File.write(File.join(dir, "deploy", "creds.txt"), "DEPLOY_TOKEN=#{table}\n")
        SeedRepo.git(dir, "add", "-A")
        SeedRepo.git(dir, "commit", "-q", "-m", "add secrets")
        SeedRepo.git(dir, "rm", "-q", ".env", "deploy/creds.txt")
        SeedRepo.git(dir, "commit", "-q", "-m", "drop secrets")
      end
      FileUtils.mkdir_p(File.join(root, ".lain"))
      File.write(File.join(root, ".lain", "config.rb"), "sensitivity denied: %w[creds.txt]\n")
    end

    def pass(profile: ollama)
      write_session_echoing(session_path("echo"), "values #{history} and #{table}")
      described_class.from_options({ max_tokens: 64 }, selector: session_path("echo"), profile:, paths:, project:,
                                                       project_dir:)
    end

    def write_session_echoing(path, text)
      timeline = CoreGraph.timeline.commit(role: :user, content: [{ "type" => "text", "text" => text }])
      File.write(path, session_lines(timeline, context, Lain::Bench::Session::RecordedToolset.new(schema: [])))
    end

    it "knows a value only the project's own table marks secret" do
      seed_history
      trust_project(root, paths:)

      expect(described_class.secrets_of(project, paths).to_a).to include(history, table)
    end

    it "keeps the history's pointer file under the paths it was given" do
      seed_history
      trust_project(root, paths:)

      described_class.secrets_of(project, paths).to_a

      container = paths.container("history-pointers", key: paths.project_hash(root))
      expect(Dir.glob(File.join(container, "pointers-*.json"))).not_to be_empty
    end

    it "masks both values on the dry surface" do
      seed_history
      trust_project(root, paths:)

      expect(pass.dry_report).not_to include(history, table)
    end

    it "sends the improver request with both values masked" do
      seed_history
      trust_project(root, paths:)
      chat = stub_request(:post, "http://localhost:11434/api/chat")
             .to_return(status: 200, headers: { "Content-Type" => "application/x-ndjson" },
                        body: "#{JSON.generate("model" => "qwen3:4b", "done" => true, "done_reason" => "stop",
                                               "message" => { "role" => "assistant", "content" => "noted" })}\n")

      pass.report

      expect(chat).to have_been_requested.at_least_once
      leaked = a_request(:post, "http://localhost:11434/api/chat")
               .with { |req| [history, table].any? { req.body.include?(_1) } }
      expect(leaked).not_to have_been_made
    end

    # The same refusal a chat launched in this project meets.
    it "refuses a project whose config nobody has trusted" do
      seed_history

      expect { pass }.to raise_error(Lain::Project::Trust::Untrusted)
    end
  end

  # Project memory and compaction are separate subsystems. A cut's replacement
  # is a derived view of the chat's own history, and an improver reasoning from
  # one would cite a summary as what the session did.
  describe "a compaction replacement never reaches the improver" do
    it "renders no part of a compaction_cut the session recorded" do
      cut = { "ts" => "2026-09-15T00:00:00.000000Z", "type" => "compaction_cut", "digest" => "d1",
              "head" => "d2", "strategy" => "summarize", "kind" => "handoff", "parent" => nil,
              "supersedes" => [], "plan_step_completions" => 0,
              "collapses" => [{ "span" => %w[d1 d2],
                                "content" => [{ "type" => "text", "text" => "SUMMARY-MARKER" }] }] }
      File.write(session_path("cut"), "#{File.read(session_path).chomp}\n#{JSON.generate(cut)}\n")

      expect(dry("cut").dry_report).not_to include("SUMMARY-MARKER")
    end
  end

  # A separate METHOD, not `report(dry_run: true)`: a boolean that changes what a
  # method means is the smell, and the dry surface renders a different sentence
  # from a different half of the pass.
  describe "the shipped harness_improver role template" do
    it "points the role at the user's own setup and rules out lain bugs" do
      template = Lain::Prompt::Slots.shipped_role_templates.fetch("harness_improver")

      expect(template).to include("user's own lain setup", "Lain bugs are not your output")
    end
  end

  describe "#dry_report" do
    it "renders the scaffold the improver would see, building no backend" do
      report = dry.dry_report

      expect(report).to include("would review session s1")
      expect(report).to include("rephrase_loop") # the friction render is present
      expect(written_improvements).to be_empty
    end

    it "names each signal key, frames notes as changes to the user's own setup, and rules out lain bugs" do
      report = dry.dry_report

      expect(report).to include("rephrase_loop:bash", "tool_steering:grep")
      expect(report).to include("the user's own lain setup")
      expect(report).to include("Lain bugs are not your output")
    end
  end

  # A subagent's turns are no `turn` records -- the chat recorded them as
  # `child_turn`s under a `:spawn` -- so the summary reads them through the
  # session's lineages, or the improver never sees the work a child did.
  describe "a session that spawned a subagent" do
    let(:spawned) do
      RecordedSpawnSession.new(
        parent_responses: [tool_response(["tu_s", "subagent", { "prompt" => "survey the flaky specs" }]),
                           text_response("parent done")],
        child_responses: [tool_response(["tu_e", "echo", { "text" => "spec/a_spec.rb" }]),
                          text_response("one flaky spec")]
      ).run
    end

    def child_digests = spawned.of_type(Lain::SessionRecord::CHILD_TURN_TYPE).map { |record| record["digest"] }

    it "summarizes each child's turns by digest under the parent turn that spawned it" do
      spawned.write(session_path("s2"))
      spawn = spawned.of_type("message").find { |record| record["kind"] == "spawn" }

      report = dry("s2").dry_report

      expect(report).to include(*child_digests, "survey the flaky specs", "called echo", "one flaky spec")
      expect(report).to include("spawned from #{spawn.dig("payload", "spawned_from")}")
    end

    it "reviews a resumed session that spawned, listing the child it ran" do
      prior = RecordedSpawnSession.new(parent_responses: [text_response("hello")], child_responses: []).run
      prior.write(session_path("prior"))
      resumed = RecordedSpawnSession.new(
        resuming: [prior, "prior.ndjson"],
        parent_responses: [tool_response(["tu_s", "subagent", { "prompt" => "resumed child" }]), text_response("ok")],
        child_responses: [text_response("resumed child done")]
      ).run("again")
      resumed.write(session_path("resumed"))

      expect(dry("resumed").dry_report)
        .to include("would review session resumed", "resumed child done")
    end

    it "reviews a live session whose child is still running, listing the child that completed" do
      live = RecordedSpawnSession.new(
        parent_responses: [tool_response(["tu_a", "subagent", { "prompt" => "first" }]),
                           tool_response(["tu_b", "subagent", { "prompt" => "second" }]), text_response("done")],
        child_responses: [text_response("first done"), tool_response(["tu_snap", "snapshot", {}]),
                          text_response("second done")]
      ).run
      File.write(session_path("live"), live.snapshots.first)

      report = dry("live").dry_report

      expect(report).to include("first done")
      expect(report).not_to include("second done")
    end

    it "refuses a session whose child_turn line is torn, naming the file" do
      lines = spawned.lines
      torn = lines.index { |line| JSON.parse(line)["type"] == Lain::SessionRecord::CHILD_TURN_TYPE }
      lines[torn] = "#{lines[torn][0, 40]}\n"
      File.write(session_path("torn"), lines.join)

      expect { dry("torn").dry_report }
        .to raise_error(Lain::Error, /torn\.ndjson: /)
    end
  end

  # The four-nils smell, removed: a dry run builds no backend at all, so every
  # collaborator can be required and a mis-wire is loud where it happened.
  describe "the collaborators are required at construction" do
    it "raises ArgumentError naming the keyword the wiring forgot" do
      expect { described_class.new(path: "s1.ndjson", profile: SessionSections.untyped, project_dir:) }
        .to raise_error(ArgumentError, /backend/)
    end
  end

  describe ".from_options" do
    # The session under review, re-headed as a chat run on this profile.
    def recorded_on(profile)
      records = File.readlines(session_path).map { |line| JSON.parse(line) }
      reheaded = records.map { |record| record["type"] == "session" ? record.merge(profile) : record }
      File.write(session_path, reheaded.map { |record| JSON.generate(record) }.join("\n"))
    end

    def from_options(options, profile: Lain::CLI::RunProfile.from_options(options))
      described_class.from_options({ max_tokens: 64, **options },
                                   selector: "s1", profile:, paths:, project_dir:)
    end

    def untyped = Lain::CLI::RunProfile.from_options({}).with_defaults(provider: "anthropic")

    before { allow(Lain::CLI::Backend).to receive(:new).and_call_original }

    it "follows the provider the session recorded when none was typed" do
      recorded_on("provider" => "ollama", "model" => "qwen3:4b")

      expect(from_options({}, profile: untyped).dry_report).to include("on ollama, model qwen3:4b (provider untouched)")
    end

    it "builds the live improver over that same profile" do
      recorded_on("provider" => "ollama", "model" => "qwen3:4b")
      stub_request(:post, "http://localhost:11434/api/chat")
        .to_return(status: 200, headers: { "Content-Type" => "application/x-ndjson" },
                   body: "#{JSON.generate("model" => "qwen3:4b", "done" => true, "done_reason" => "stop",
                                          "message" => { "role" => "assistant", "content" => "nothing to note" })}\n")

      expect(from_options({}, profile: untyped).report).to include("nothing to note")
      expect(Lain::CLI::Backend).to have_received(:new)
        .with(anything, profile: have_attributes(provider: "ollama", model: "qwen3:4b"), root: @project)
    end

    # The model id stands in for a value the environment names as a secret,
    # because it is the one string every request certainly carries.
    it "refuses an improver request that carries a secret from the command's environment" do
      recorded_on("provider" => "ollama", "model" => "qwen3:4b")
      chat = stub_request(:post, "http://localhost:11434/api/chat")

      outcome = with_env("SPEC_SERVICE_TOKEN" => "qwen3:4b") do
        from_options({}, profile: untyped).report
      rescue Lain::Error => e
        e.message
      end

      expect(outcome).to include("known secret")
      expect(chat).not_to have_been_requested
    end

    it "lets a typed provider win, and says so ahead of the report" do
      recorded_on("provider" => "ollama", "model" => "qwen3:4b")

      report = from_options({ provider: "anthropic" }).dry_report

      expect(report.lines.first).to include("recorded with provider ollama; continuing with anthropic")
      expect(report).to include("on anthropic, model the provider's default")
    end

    # The dry run's promise is no key: a session recorded on the hosted arm
    # must still print its scaffold on a box that holds no credential for it.
    it "dry-runs a session recorded on ollama-cloud with no OLLAMA_API_KEY, building no backend" do
      recorded_on("provider" => "ollama-cloud", "model" => "gpt-oss:120b")

      report = with_env("OLLAMA_API_KEY" => nil, "ANTHROPIC_API_KEY" => nil) do
        from_options({}, profile: untyped).dry_report
      end

      expect(report).to include("would review session s1 on ollama-cloud", "rephrase_loop")
      expect(Lain::CLI::Backend).not_to have_received(:new)
    end

    it "refuses a mistyped --provider by name on a dry run, building no backend" do
      expect { from_options({ provider: "olama" }).dry_report }
        .to raise_error(Lain::CLI::UnknownProvider, /unknown provider "olama", expected one of.*ollama/)
      expect(Lain::CLI::Backend).not_to have_received(:new)
    end

    describe "with --if-friction" do
      def close(path)
        head = File.readlines(path).map { JSON.parse(_1) }.reverse.find { _1["type"] == "turn" }.fetch("digest")
        File.open(path, "a") { _1.puts("", JSON.generate("type" => "session_closed", "head" => head)) }
      end

      def calm_session
        header, *turns = File.foreach(fixture_path).map { |line| JSON.parse(line) }
        toolset = Lain::Bench::Session::RecordedToolset.new(schema: header["tools"])
        File.write(session_path, session_lines(recommitted(turns.first(2)), recorded_context(header), toolset))
      end

      it "exits quietly over a session that never closed, whatever it showed" do
        pass = from_options({ if_friction: true })

        expect([pass.report, pass.dry_report]).to eq(["", ""])
        expect(Lain::CLI::Backend).not_to have_received(:new)
      end

      it "exits quietly over a closed session with fewer than 2 signals" do
        calm_session
        close(session_path)

        expect(from_options({ if_friction: true }).dry_report).to eq("")
      end

      it "reviews a closed session with 2 signals" do
        close(session_path)

        expect(from_options({ if_friction: true }, profile: untyped).dry_report).to include("would review session s1")
      end

      it "reviews an open session when the flag is not given" do
        expect(from_options({}, profile: untyped).dry_report).to include("would review session s1")
      end
    end

    it "reads the scaffold from the file it resolved, not from a second resolution" do
      pass = from_options({ provider: "anthropic" })
      File.write(File.join(@session_dir, "s1"), "a file the selector would now resolve to first\n")

      expect(pass.dry_report).to include("would review session s1 ", "rephrase_loop")
    end
  end

  describe "resolution" do
    it "raises the shared SessionFile refusal, listing what it looked at" do
      expect { described_class.from_options({ max_tokens: 64 }, selector: "nope", paths:, project_dir:) }
        .to raise_error(Lain::CLI::SessionFile::SessionNotFound, /nope/)
    end
  end
end
