# frozen_string_literal: true

require "async"
require "async/variable"

# Shared fixtures, kept out of the RSpec block (Lint/ConstantDefinitionInBlock).
module ToolRunnerSpecSupport
  # Null gate: announcing entry goes nowhere and release never parks, so an
  # ungated probe runs straight through -- no probe ever guards on nil.
  class OpenGate
    def enqueue(_value) = nil
    def dequeue = nil
  end

  # Logs "#{name}:enter" / "#{name}:resolve" around its own dispatch into one
  # shared list, so overlap and barrier ordering are assertions over a single
  # ordered log, never over a clock. Given entered/release queues it also
  # announces entry and parks until released -- the deterministic barrier
  # idiom from spec/lain/tools/parallel_safety_spec.rb. `body` is the
  # observable side effect (the shared-state write/read probes); its return
  # value becomes the result content.
  class ProbeTool < Lain::Tool
    def initialize(name:, safe:, log:, entered: OpenGate.new, release: OpenGate.new, body: nil)
      super()
      @tool_name = name
      @safe = safe
      @log = log
      @entered = entered
      @release = release
      @body = body || -> { @tool_name }
    end

    def name = @tool_name
    def description = "test double: logs dispatch boundaries around an optional gate"
    def input_schema = { type: :object, properties: {} }
    def parallel_safe? = @safe

    protected

    def perform(_input, _context)
      @log << "#{@tool_name}:enter"
      @entered.enqueue(@tool_name)
      @release.dequeue
      value = @body.call
      @log << "#{@tool_name}:resolve"
      Lain::Tool::Result.ok(value)
    end
  end

  # A probe whose call can be repeated with nothing lost, so a round budget may
  # withhold its result.
  class RerunnableProbe < ProbeTool
    def rerunnable? = true
  end

  # Post-dispatch fixtures. Records what the seam was handed and WHERE it
  # ran -- the Async task, so a spec can pin the observation to the caller's
  # own scope rather than to a gather child. Shares the dispatch log, so
  # ordering against the tools' own boundaries reads off one ordered list.
  class RecordingObserver
    attr_reader :blocks, :names, :tasks

    def initialize(log: [])
      @log = log
      @blocks = []
      @names = []
      @tasks = []
    end

    def observe(block, tool_name)
      @log << "observe:#{block["tool_use_id"]}"
      @blocks << block
      @names << tool_name
      @tasks << Async::Task.current?
    end
  end

  # Fails every observation and remembers what it was offered: containment is
  # per block, so a raising observer must cost the turn neither its results nor
  # the next block's observation.
  class RaisingObserver
    attr_reader :seen

    def initialize
      @seen = []
    end

    def observe(block, _tool_name)
      @seen << block["tool_use_id"]
      raise "observer exploded"
    end
  end

  # An oracle tier whose Promise stays pending until the spec resolves it, so a
  # fire can be watched outliving the turn that spawned it. eager_spec's idiom.
  class PendingOracle
    def initialize
      @promise = Lain::Promise.new
    end

    def ask(_inputs) = @promise
    def resolve(value) = @promise.resolve(value)
  end
end

# ToolRunner turns an assistant turn's tool_use blocks into the tool_result
# blocks that answer them. These close the spec-less gap on the collaborator
# directly, rather than only through agent_spec.
RSpec.describe Lain::Agent::ToolRunner do
  # Answers every call with a result naming the id it saw, so order and
  # id-matching are observable in the returned blocks.
  def echoing_handler
    Lain::Effect::Handler::Mock.new do |effect, _context|
      Lain::Tool::Result.ok("ran #{effect.tool_use_id}")
    end
  end

  # Gate 2: all of a turn's tool_results assemble into ONE user message, in the
  # order the tool_use blocks appeared. ToolRunner produces exactly that ordered
  # list; the Agent commits it as a single user turn.
  it "answers every tool_use with an ordered tool_result (gate 2, one user turn)" do
    response = tool_response(
      ["tu_1", "echo", { "text" => "a" }],
      ["tu_2", "echo", { "text" => "b" }]
    )

    blocks = described_class.new(handler: echoing_handler).run(response, context: nil)

    expect(blocks.map { |block| block["type"] }).to eq(%w[tool_result tool_result])
    # Gate 4: each result carries the id of the tool_use that asked for it, order preserved.
    expect(blocks.map { |block| block["tool_use_id"] }).to eq(%w[tu_1 tu_2])
    expect(blocks.map { |block| block["content"] }).to eq(["ran tu_1", "ran tu_2"])
  end

  it "reports a failed tool as is_error rather than raising past the loop (gate 3)" do
    handler = Lain::Effect::Handler::Mock.new do |_effect, _context|
      Lain::Tool::Result.error("boom")
    end
    response = tool_response(["tu_1", "boom", {}])

    block = described_class.new(handler:).run(response, context: nil).first

    expect(block["is_error"]).to be(true)
    expect(block["content"]).to eq("boom")
  end

  describe "a held answer" do
    let(:response) { tool_response(["tu_1", "echo", {}], ["tu_2", "hold", {}]) }
    let(:answers) { described_class::Answers.for(response) }
    let(:handler) do
      Lain::Effect::Handler::Mock.new do |effect, _context|
        effect.name == "hold" ? Lain::Tool::Result.held("wait") : Lain::Tool::Result.ok("ran")
      end
    end

    it "marks the round's answers held, with the wire blocks unchanged" do
      blocks = described_class.new(handler:).run(response, context: nil, answers:)

      expect(answers).to be_ends_turn
      expect(answers.ends_turn_text).to eq("wait")
      expect(blocks.map(&:keys).uniq).to eq([%w[type tool_use_id content is_error]])
    end

    it "keeps a held answer out of the round budget, so its text is the block the model is sent" do
      tiny = Lain::Tool::RoundBudget.new(:tiny) { |_room| Lain::Tool::RoundBudget::Limit.new(bytes: 2, scope: "tiny") }
      rerunnable = Class.new(EchoTool) do
        def name = "hold"
        def rerunnable? = true
      end
      runner = described_class.new(handler:, round_budget: tiny, toolset: Lain::Toolset.new([rerunnable.new]))
      held = tool_response(["tu_1", "hold", {}])
      single = described_class::Answers.for(held)

      blocks = runner.run(held, context: nil, answers: single)

      expect(blocks.first).to include("content" => single.ends_turn_text, "is_error" => false)
    end

    it "leaves a round with no held answer unheld" do
      plain = described_class::Answers.for(tool_response(["tu_1", "echo", {}]))
      described_class.new(handler:).run(tool_response(["tu_1", "echo", {}]), context: nil, answers: plain)

      expect(plain).not_to be_ends_turn
    end
  end

  describe "before-effect hooks" do
    let(:log) { [] }
    let(:hook) { ->(tool:, **) { log << "hook:#{tool.name}" } }
    let(:handler) do
      Lain::Effect::Handler::Mock.new do |effect, _context|
        log << "handler:#{effect.name}"
        Lain::Tool::Result.ok("ran")
      end
    end
    let(:toolset) { Lain::Toolset.new(%w[write_file bash read_file ast_search].map { |name| ToolRegistry.build(name) }) }

    def runner(middleware: Lain::Middleware::Stack.new)
      described_class.new(handler:, middleware:, toolset:,
                          before_effect: Lain::Agent::BeforeEffect.new([hook]))
    end

    it "runs the hook before the handler for an approved writing call" do
      runner.run(tool_response(["tu_1", "write_file", {}]), context: nil)

      expect(log).to eq(%w[hook:write_file handler:write_file])
    end

    it "runs no hook for a call the stack refused" do
      refusing = Class.new(Lain::Middleware::Base) do
        def call(env) = env.merge(result: Lain::Tool::Result.error("refused"))
      end.new

      runner(middleware: Lain::Middleware::Stack.new.use(refusing)).run(tool_response(["tu_1", "bash", {}]),
                                                                        context: nil)

      expect(log).to be_empty
    end

    it "runs no hook for tools with no side effects" do
      runner.run(tool_response(["tu_1", "read_file", {}], ["tu_2", "ast_search", {}]), context: nil)

      expect(log).to eq(%w[handler:read_file handler:ast_search])
    end

    it "runs no hook for a call whose tool the set withdrew after approval" do
      live = Lain::Toolset.new([ToolRegistry.build("write_file")])
      withdrawable = SimpleDelegator.new(live)
      withdrawable.define_singleton_method(:withdraw!) { @withdrawn = true }
      withdrawable.define_singleton_method(:fetch) { |name| @withdrawn ? raise(Lain::Toolset::UnknownTool, name) : live.fetch(name) }
      withdrawing = Class.new(Lain::Middleware::Base) do
        define_method(:call) { |env, &app| withdrawable.withdraw! && downstream(env, &app) }
      end.new

      described_class.new(handler:, toolset: withdrawable, middleware: Lain::Middleware::Stack.new.use(withdrawing),
                          before_effect: Lain::Agent::BeforeEffect.new([hook]))
                     .run(tool_response(["tu_1", "write_file", {}]), context: nil)

      expect(log).to be_empty
    end

    it "answers a hook's failure as a failed call" do
      failing = ->(**) { raise "sync failed" }
      failing_runner = described_class.new(handler:, toolset:, before_effect: Lain::Agent::BeforeEffect.new([failing]))

      block = failing_runner.run(tool_response(["tu_1", "write_file", {}]), context: nil).first

      expect(block["is_error"]).to be(true)
      expect(log).to be_empty
    end
  end

  describe "the judge prefetch" do
    let(:log) { [] }
    let(:toolset) { Lain::Toolset.new(%w[bash read_file].map { |name| ToolRegistry.build(name) }) }
    let(:handler) do
      Lain::Effect::Handler::Mock.new do |effect, _context|
        log << "ran:#{effect.tool_use_id}"
        Lain::Tool::Result.ok("ran")
      end
    end
    let(:turn) do
      Class.new do
        def initialize(log) = @log = log
        def finish = @log << "finish"
        def cancel = @log << "cancel"
      end.new(log)
    end
    let(:prefetch) do
      Class.new do
        def initialize(log, turn)
          @log = log
          @turn = turn
        end

        def start(calls, context:, **)
          @log << "start:#{calls.map(&:tool_use_id).to_a.join(",")}:#{context}"
          @turn
        end
      end.new(log, turn)
    end
    let(:response) { tool_response(["tu_1", "bash", {}], ["tu_2", "read_file", {}], ["tu_3", "bash", {}]) }

    def runner = described_class.new(handler:, toolset:, judge_prefetch: prefetch)

    it "starts over the calls that need approval before any call runs, finishes after the last, and cancels" do
      runner.run(response, context: "ctx")

      expect(log).to eq(["start:tu_1,tu_3:ctx", "ran:tu_1", "ran:tu_2", "ran:tu_3", "finish", "cancel"])
    end

    it "cancels what is in flight when the turn is stopped before its calls answer" do
      blocked = Async::Variable.new
      stopping = Lain::Effect::Handler::Mock.new { |_effect, _context| blocked.wait }

      Sync do |task|
        running = task.async do
          described_class.new(handler: stopping, toolset:, judge_prefetch: prefetch).run(response, context: nil)
        end
        running.stop
      end

      expect(log).to eq(["start:tu_1,tu_3:", "cancel"])
    end

    it "cancels it when the turn raises" do
      raising = Lain::Effect::Handler::Mock.new { |_effect, _context| raise Lain::Error, "boom" }

      expect { described_class.new(handler: raising, toolset:, judge_prefetch: prefetch).run(response, context: nil) }
        .to raise_error(Lain::Error)
      expect(log.last).to eq("cancel")
    end
  end

  describe "the call context" do
    let(:turn) { "blake3:turn" }
    let(:seen) { [] }
    let(:toolset) { Lain::Toolset.new(%w[bash read_file].map { |name| ToolRegistry.build(name) }) }
    let(:response) { tool_response(["tu_1", "bash", {}], ["tu_2", "read_file", {}]) }
    let(:probe) do
      records = seen
      Class.new(Lain::Middleware::Base) do
        define_method(:call) do |env, &app|
          records << env.call_context
          downstream(env, &app)
        end
      end.new
    end

    def call_id(index) = Lain::CallContext.mint(turn:, index:, tool_use_id: "").call_id

    it "mints each call from the head turn and its position, and hands it to the middleware and the handler" do
      handled = []
      handler = Lain::Effect::Handler::Mock.new do |_effect, _context|
        handled << Lain::CallContext.current
        Lain::Tool::Result.ok("ran")
      end

      described_class.new(handler:, toolset:, head: -> { turn }, middleware: Lain::Middleware::Stack.new([probe]))
                     .run(response, context: nil)

      expect(seen.map(&:call_id)).to eq([call_id(0), call_id(1)])
      expect(seen.map(&:tool_use_id)).to eq(%w[tu_1 tu_2])
      expect(handled).to eq(seen)
    end

    it "gives each of 2 gathered siblings its own call" do
      records = seen
      tools = %w[left right].map do |name|
        body = lambda do
          records << Lain::CallContext.current
          name
        end
        ToolRunnerSpecSupport::ProbeTool.new(name:, safe: true, log: [], body:)
      end
      runner = described_class.new(handler: Lain::Effect::Handler::Live.new, toolset: Lain::Toolset.new(tools),
                                   head: -> { turn })

      runner.run(tool_response(["tu_1", "left", {}], ["tu_2", "right", {}]), context: nil)

      expect(seen.map(&:call_id)).to contain_exactly(call_id(0), call_id(1))
      expect(seen.map(&:tool_use_id)).to contain_exactly("tu_1", "tu_2")
    end

    it "leaves no call current once the round is over" do
      described_class.new(handler: echoing_handler, toolset:, head: -> { turn }).run(response, context: nil)

      expect(Lain::CallContext.current).to be(Lain::CallContext::NONE)
    end

    it "marks a call with the origin the runner was built with" do
      child = Lain::CallContext::Origin.child(requester: "reviewer_code", spawn: "blake3:spawn")

      described_class.new(handler: echoing_handler, toolset:, head: -> { turn }, origin: child,
                          middleware: Lain::Middleware::Stack.new([probe])).run(response, context: nil)

      expect(seen.map(&:origin).uniq).to eq([child])
    end

    it "defaults to the main origin" do
      described_class.new(handler: echoing_handler, toolset:, middleware: Lain::Middleware::Stack.new([probe]))
                     .run(response, context: nil)

      expect(seen.map(&:origin).uniq).to eq([Lain::CallContext::Origin::MAIN])
    end

    describe "the sandbox inputs" do
      let(:middleware) { Lain::Middleware::Stack.new([probe]) }
      let(:calls) { seen.uniq }

      def run_with(context: nil, **given)
        described_class.new(handler: echoing_handler, toolset:, head: -> { turn }, middleware:, **given)
                       .run(response, context:)
      end

      def session_at(cwd, checkout: nil)
        Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd:, env: { "HOME" => "/home/me" }, checkout:))
      end

      it "are the nulls for a chat that wires none" do
        run_with

        expect(calls.size).to eq(2)
        expect(seen).to all(have_attributes(checkout: :rw, grants: [], marks: Set[], intent: nil))
      end

      it "mints the root from the chat's cwd" do
        run_with(context: session_at("/work/app"))

        expect(seen.map(&:root)).to eq(%w[/work/app /work/app])
      end

      it "mints the root from a leased child's checkout rather than its cwd" do
        run_with(context: session_at("/leases/7/app/sub", checkout: "/leases/7/app"))

        expect(seen.map(&:root)).to eq(%w[/leases/7/app /leases/7/app])
      end

      it "carries the checkout mode read at dispatch, so a reviewer's call is read-only" do
        mode = Lain::Role::Catalog.fetch(:reviewer_code).checkout

        run_with(checkout: -> { mode })

        expect(seen.map(&:checkout)).to eq(%i[ro ro])
      end

      it "reads the checkout mode again for each round" do
        modes = %i[rw ro]
        runner = described_class.new(handler: echoing_handler, toolset:, head: -> { turn }, middleware:,
                                     checkout: -> { modes.shift })

        2.times { runner.run(response, context: nil) }

        expect(seen.map(&:checkout)).to eq(%i[rw rw ro ro])
      end

      it "asks the sources about the origin the runner was built with" do
        child = Lain::CallContext::Origin.child(requester: "reviewer_code", spawn: "blake3:spawn")
        sources = Lain::CallContext::Sources.new(grants: ->(who) { who == child ? ["host:crates.io"] : [] },
                                                 marks: ->(who) { who == child ? Set[:injection] : Set[] })

        run_with(origin: child, call_sources: sources)

        expect(seen).to all(have_attributes(grants: ["host:crates.io"], marks: Set[:injection]))
      end

      it "tells the call what the human last typed" do
        heard = Lain::Approval::Judge::Heard.new.tap { _1.remember("make the build green") }

        run_with(intent: heard)

        expect(seen.map(&:intent)).to all(eq(Lain::Approval::Judge::Request.new(text: "make the build green",
                                                                                model_written: false)))
      end

      it "stays shareable with every field set, as the gate receives it" do
        sources = Lain::CallContext::Sources.new(grants: ->(_) { [+"host:crates.io"] },
                                                 marks: ->(_) { Set[:injection] })
        heard = Lain::Approval::Judge::Heard.new.tap { _1.remember(+"build it") }

        run_with(context: session_at("/work/app"), checkout: -> { :ro }, call_sources: sources, intent: heard)

        expect(seen.map { Ractor.shareable?(_1) }).to eq([true, true])
      end

      it "runs a call whose context cannot name its environment, and raises only when the root is read" do
        broken = Class.new { def worker_env = raise("no env") }.new

        run_with(context: broken)

        expect(seen.size).to eq(2)
        expect { seen.first.root }.to raise_error(Lain::Error, /no env/)
        expect(Ractor.shareable?(seen.first)).to be(true)
      end

      it "hands the judge prefetch the enriched values too" do
        prefetch = Class.new do
          attr_reader :minted

          def start(_calls, call_contexts:, **)
            @minted = call_contexts
            Struct.new(:finish, :cancel).new(nil, nil)
          end
        end.new

        run_with(context: session_at("/work/app"), judge_prefetch: prefetch)

        expect(prefetch.minted.values.map(&:root)).to eq(%w[/work/app /work/app])
      end
    end

    it "hands the judge prefetch the very values the gate later sees" do
      prefetch = Class.new do
        attr_reader :minted

        def start(_calls, call_contexts:, **)
          @minted = call_contexts
          Struct.new(:finish, :cancel).new(nil, nil)
        end
      end.new

      described_class.new(handler: echoing_handler, toolset:, head: -> { turn }, judge_prefetch: prefetch,
                          middleware: Lain::Middleware::Stack.new([probe])).run(response, context: nil)

      expect(prefetch.minted).to eq("tu_1" => seen.first, "tu_2" => seen.last)
    end
  end

  it "names the tool whose output was not text in the refusal it answers with" do
    handler = Lain::Effect::Handler::Mock.new do |_effect, _context|
      Lain::Tool::Result.ok("caf\xE9".b)
    end
    response = tool_response(["tu_1", "grep", {}])

    block = described_class.new(handler:).run(response, context: nil).first

    expect(block["is_error"]).to be(true)
    expect(block["content"]).to include("grep's output was not text")
  end

  # Gate 5: the Provider has already parsed `tool_use.input` into a Hash;
  # ToolRunner fetches it and hands it to the effect verbatim, performing no
  # String -> Hash re-parse of its own. So the effect sees a Hash, never a raw
  # JSON String -- the parsing responsibility stays with the Provider.
  it "passes the parsed Hash input through to the effect, never re-parsing (gate 5)" do
    seen_input = nil
    handler = Lain::Effect::Handler::Mock.new do |effect, _context|
      seen_input = effect.input
      Lain::Tool::Result.ok("ok")
    end
    input = { "text" => "hi" }
    response = tool_response(["tu_1", "echo", input])

    described_class.new(handler:).run(response, context: nil)

    expect(seen_input).to be_a(Hash)
    expect(seen_input).to eq(input)
  end

  it "threads the effect through its middleware phase, terminating in the handler" do
    seen = nil
    probe = Class.new(Lain::Middleware::Base) do
      define_method(:call) do |env, &downstream|
        seen = env
        downstream.call(env)
      end
    end.new
    stack = Lain::Middleware::Stack.new.use(probe)
    response = tool_response(["tu_1", "echo", { "text" => "a" }])
    session = Lain::Session.new

    described_class.new(handler: echoing_handler, middleware: stack).run(response, context: session)

    expect(seen).to be_a(Lain::Middleware::Env)
    expect(seen.effect).to be_a(Lain::Effect::ToolCall)
    expect(seen[:context]).to be(session)
  end

  describe "the tool-call line" do
    let(:display) { [] }

    def run_with(handler, *calls, **runner)
      described_class.new(handler:, display:, **runner).run(tool_response(*calls), context: nil)
    end

    def ok_handler = Lain::Effect::Handler::Mock.new { |_effect, _context| Lain::Tool::Result.ok("done") }

    it "announces a call before it runs and again once its result is committed" do
      run_with(ok_handler, ["tu_1", "edit_file", { "path" => "lib/a.rb" }])

      expect(display.map { |event| [event.phase, event.tool, event.summary, event.outcome] })
        .to eq([["start", "edit_file", "lib/a.rb", nil], ["end", "edit_file", "lib/a.rb", "ok"]])
      expect(display.last.seconds).to be >= 0
    end

    it "names a child's spawn on both edges the journal's observer sees, and none for the main chat" do
      seen = []
      display = Lain::Journal.new(io: StringIO.new).observe(seen)
      child = Lain::CallContext::Origin.child(requester: "kid", spawn: "spawn-digest")
      [child, Lain::CallContext::Origin::MAIN].each do |origin|
        described_class.new(handler: ok_handler, display:, origin:, head: -> { "head" })
                       .run(tool_response(["tu_1", "edit_file", { "path" => "a" }]), context: nil)
      end

      expect(seen.map { |event| [event.phase, event.spawn] })
        .to eq([%w[start spawn-digest], %w[end spawn-digest], ["start", ""], ["end", ""]])
    end

    it "names a failure with the first line of its error" do
      handler = Lain::Effect::Handler::Mock.new { |_effect, _context| Lain::Tool::Result.error("boom\nmore") }

      run_with(handler, ["tu_1", "edit_file", { "path" => "lib/a.rb" }])

      expect(display.last.outcome).to eq("failed boom")
    end

    it "summarises a long command by its first 80 columns" do
      run_with(ok_handler, ["tu_1", "bash", { "command" => "echo #{"x" * 2048}" }])

      expect(display.first.summary).to eq("echo #{"x" * 74}…")
    end

    it "keeps to the first line of a multi-line command" do
      run_with(ok_handler, ["tu_1", "bash", { "command" => "ls\nrm -rf /" }])

      expect(display.first.summary).to eq("ls")
    end

    it "masks a credential in the summary" do
      secret = "ghp_aB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1gI3kM5"

      run_with(ok_handler, ["tu_1", "bash", { "command" => "curl -H 'Authorization: token #{secret}' x" }])

      expect(display.first.summary).not_to include(secret)
    end

    it "shows a file under the project root it is told of" do
      root = "/home/alice/tmp/lain/sfb-Q3/runs/sandbox-1/nyotes"
      known = Lain::Sensitivity::KnownPaths.new([], root:)

      run_with(ok_handler, ["tu_1", "read_file", { "path" => "#{root}/SPEC.md" }],
               line_mask: Lain::Sensitivity::LineMask.new(known_paths: known))

      expect(display.first.summary).to eq("#{root}/SPEC.md")
    end

    it "masks a secret literal the session knows, even one no detector would flag" do
      known = double("secrets", for: ["hunter2-plain"]) # rubocop:disable RSpec/VerifiedDoubles

      run_with(ok_handler, ["tu_1", "bash", { "command" => "login --pass hunter2-plain" }],
               line_mask: Lain::Sensitivity::LineMask.new(secrets: known))

      expect(display.first.summary).not_to include("hunter2-plain")
    end

    it "masks a credential in an error's first line" do
      token = "ghp_aB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1gI3kM5"
      handler = Lain::Effect::Handler::Mock.new { |_effect, _context| Lain::Tool::Result.error("401 bad #{token}") }

      run_with(handler, ["tu_1", "web_fetch", { "url" => "https://x.io" }])

      expect(display.last.outcome).not_to include(token)
    end

    it "never cuts a placeholder in two" do
      token = "ghp_aB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1gI3kM5"

      run_with(ok_handler, ["tu_1", "bash", { "command" => "#{"a" * 70} #{token}" }])

      expect(display.first.summary).to eq("#{"a" * 70} <redacted:1>…")
    end

    it "builds no summary when nothing is shown" do
      secrets = double("secrets") # rubocop:disable RSpec/VerifiedDoubles
      expect(secrets).not_to receive(:for)

      runner = described_class.new(handler: ok_handler, line_mask: Lain::Sensitivity::LineMask.new(secrets:))

      runner.run(tool_response(["tu_1", "bash", { "command" => "ls" }]), context: nil)
    end

    it "commits the result when the display raises at either edge" do
      broken = Class.new { def <<(_event) = raise("display down") }.new

      block = described_class.new(handler: ok_handler, display: broken).run(tool_response(["tu_1", "echo", {}]),
                                                                            context: nil).first

      expect(block["content"]).to eq("done")
    end

    it "commits the result when the context cannot name its worker environment" do
      context = Class.new { def worker_env = raise("no env") }.new
      runner = described_class.new(handler: ok_handler, display:, line_mask: Lain::Sensitivity::LineMask.new)

      block = runner.run(tool_response(["tu_1", "bash", { "command" => "ls" }]), context:).first

      expect(block["content"]).to eq("done")
    end

    it "ends the line as interrupted when the call is torn down" do
      torn = Class.new(Exception) # rubocop:disable Lint/InheritException
      handler = Lain::Effect::Handler::Mock.new { |_effect, _context| raise torn }

      expect { run_with(handler, ["tu_1", "bash", { "command" => "sleep 9" }]) }.to raise_error(torn)
      expect(display.map(&:phase)).to eq(%w[start end])
      expect(display.last.outcome).to eq("interrupted")
    end

    it "reads a call's duration from the injected clock" do
      readings = [10.0, 12.5].each
      run_with(ok_handler, ["tu_1", "echo", {}], clock: -> { readings.next })

      expect(display.last.seconds).to eq(2.5)
    end

    it "gives a call with no input an empty summary" do
      run_with(ok_handler, ["tu_1", "list_files", {}])

      expect(display.first.summary).to eq("")
    end

    it "says nothing when no display was wired" do
      expect { described_class.new(handler: ok_handler).run(tool_response(["tu_1", "echo", {}]), context: nil) }
        .not_to raise_error
    end
  end

  # The digest gate, asked of a runner an {Lain::Agent} was HANDED rather than
  # built. It lives here because this is where a toolset means something: the
  # harvest that becomes the committed turn's `causal_parents:` reads THIS
  # object's toolset, so the rule and the reader are one file apart no longer.
  describe ".refuse_foreign_toolset" do
    let(:toolset) { Lain::Toolset.new([EchoTool.new]) }

    def runner(over: toolset) = described_class.new(handler: Lain::Effect::Handler::Mock.new, toolset: over)

    it "passes a runner harvesting from the very same Toolset" do
      expect { described_class.refuse_foreign_toolset(runner, toolset:) }.not_to raise_error
    end

    # Identity, not equality: the harvest drains per-INSTANCE state, so two
    # equal toolsets holding different tool objects would harvest the wrong ones.
    it "refuses a runner built over an equal-but-distinct Toolset" do
      expect { described_class.refuse_foreign_toolset(runner(over: Lain::Toolset.new([EchoTool.new])), toolset:) }
        .to raise_error(ArgumentError, /different Toolset/)
    end

    # This seam exists for duck-typed runners, so the gate has to answer a duck
    # that cannot be asked. A NoMethodError would be the one crash among
    # refusals that all say what to do.
    it "refuses a runner stand-in that cannot answer #toolset, by name" do
      mute = Class.new { def delivery(_response, context:) = { content: [], causal_parents: [context] } }.new

      expect { described_class.refuse_foreign_toolset(mute, toolset:) }
        .to raise_error(ArgumentError, /tool_runner:.*#toolset/m)
    end
  end

  # One user-turn delivery = the tool_result blocks PLUS the consumption
  # edges harvested from the toolset -- pinned here at the collaborator's own
  # boundary with consume-once fakes, so the contract does not rest on
  # agent_spec's end-to-end examples alone.
  describe "#delivery" do
    # A Struct rather than a Tool subclass because the harvest is the only
    # behaviour under test, but a Toolset digests its members' schemas at
    # construction, so even this fake answers #to_schema -- agent_spec's
    # equivalent hand-over fake does the same, for the same reason.
    def fake_tool(name)
      fake = Struct.new(:name).new(name)
      fake.define_singleton_method(:to_schema) do
        { "name" => name, "description" => "probe", "input_schema" => { "type" => "object" } }
      end
      # The runner reads a turn's concurrency off the tools its toolset holds.
      fake.define_singleton_method(:parallel_safe?) { false }
      fake.define_singleton_method(:side_effects?) { false }
      fake
    end

    # The real Tools::AskHuman#take_answered_questions shape: hands its
    # digests over exactly once, empty ever after.
    def handover_tool(name, digests)
      fake = fake_tool(name)
      queue = digests.dup
      fake.define_singleton_method(:take_answered_questions) do
        handed = queue.dup
        queue.clear
        handed
      end
      fake
    end

    def plain_tool(name) = fake_tool(name)

    def runner(*tools)
      described_class.new(handler: echoing_handler, toolset: Lain::Toolset.new(tools))
    end

    it "pairs the tool_result blocks with the harvested digests as causal_parents" do
      subject = runner(plain_tool("echo"), handover_tool("ask_human", ["blake3:q1"]))

      delivery = subject.delivery(tool_response(["tu_1", "ask_human", { "question" => "q?" }]), context: nil)

      expect(delivery.fetch(:content).map { |block| block["tool_use_id"] }).to eq(["tu_1"])
      expect(delivery.fetch(:causal_parents)).to eq(["blake3:q1"])
    end

    it "harvests exactly once: the next delivery cites nothing" do
      subject = runner(handover_tool("ask_human", ["blake3:q1"]))
      subject.delivery(tool_response(["tu_1", "ask_human", { "question" => "q?" }]), context: nil)

      second = subject.delivery(tool_response(["tu_2", "ask_human", { "question" => "again?" }]), context: nil)

      expect(second.fetch(:causal_parents)).to eq([])
    end

    it "collects across every hand-over tool and ignores tools without the message" do
      subject = runner(plain_tool("echo"), handover_tool("ask_a", ["blake3:q1"]),
                       handover_tool("ask_b", ["blake3:q2"]))

      delivery = subject.delivery(tool_response(["tu_1", "echo", {}]), context: nil)

      # Toolset iterates name-sorted, so the collection order is deterministic.
      expect(delivery.fetch(:causal_parents)).to eq(%w[blake3:q1 blake3:q2])
    end

    it "yields causal_parents: [] for a toolset with nothing to hand over (ordinary turns unmoved)" do
      delivery = runner(plain_tool("echo")).delivery(tool_response(["tu_1", "echo", {}]), context: nil)

      expect(delivery.fetch(:causal_parents)).to eq([])
    end

    it "yields causal_parents: [] under the default (empty) toolset" do
      delivery = described_class.new(handler: echoing_handler)
                                .delivery(tool_response(["tu_1", "echo", {}]), context: nil)

      expect(delivery.fetch(:causal_parents)).to eq([])
    end
  end

  # What a torn turn commits, asserted at this collaborator's own
  # boundary by driving {Answers} directly -- the states an interrupt can leave
  # it in are reachable here without a clock. The end-to-end tear, a real
  # `Async` cancel landing inside a real parked tool, is
  # spec/lain/seams/tool_cancellation_spec.rb.
  describe "#cancelled_delivery" do
    let(:response) { tool_response(["tu_1", "echo", {}], ["tu_2", "echo", {}], ["tu_3", "echo", {}]) }
    let(:answers) { described_class::Answers.for(response) }
    let(:finished) do
      { "type" => "tool_result", "tool_use_id" => "tu_1", "content" => "real output", "is_error" => false }
    end

    def content_of(answers, *tools)
      toolset = tools.empty? ? Lain::Toolset.new : Lain::Toolset.new(tools)
      described_class.new(handler: echoing_handler, toolset:).cancelled_delivery(answers)
    end

    # The first AC, and the reason {Answers} exists: the obvious repair replaces
    # a finished tool's real output with "cancelled", which fabricates.
    it "keeps the finished tool's own output and answers only the calls with none" do
      answers.dispatching(answers.uses.first)
      answers.answered(answers.uses.first, finished)
      answers.dispatching(answers.uses[1])

      blocks = content_of(answers).fetch(:content)

      expect(blocks.map { |block| block["tool_use_id"] }).to eq(%w[tu_1 tu_2 tu_3])
      expect(blocks.first).to eq(finished)
      expect(blocks.drop(1).map { |block| block["is_error"] }).to eq([true, true])
    end

    it "tells a call that was running from one that was never dispatched" do
      answers.dispatching(answers.uses[1])

      blocks = content_of(answers).fetch(:content)

      expect(blocks[1]["content"]).to eq(Lain::Tool::Cancellation::NOTICES.fetch(:was_running))
      expect(blocks[2]["content"]).to eq(Lain::Tool::Cancellation::NOTICES.fetch(:never_dispatched))
    end

    # Driven through a real middleware stack: the call is stopped inside the
    # stack, before the layer that would pass it on, as a parked approval is.
    it "says a call stopped before it passed the gate waited for approval and never ran" do
      parked = Class.new(Lain::Middleware::Base) do
        def call(_env) = raise(Interrupt)
      end.new
      runner = described_class.new(handler: echoing_handler, middleware: Lain::Middleware::Stack.new.use(parked))
      single = described_class::Answers.for(tool_response(["tu_1", "echo", {}]))

      expect do
        runner.run(tool_response(["tu_1", "echo", {}]), context: nil, answers: single)
      end.to raise_error(Interrupt)

      expect(single.partition).to include(cancelled: %w[tu_1], running: [], never_ran: %w[tu_1])
      expect(runner.cancelled_delivery(single).fetch(:content).first["content"])
        .to eq(Lain::Tool::Cancellation::NOTICES.fetch(:awaiting_approval))
    end

    it "keeps a call stopped after it passed the gate as running" do
      stopping = Lain::Effect::Handler::Mock.new { |_effect, _context| raise Interrupt }
      runner = described_class.new(handler: stopping)
      single = described_class::Answers.for(tool_response(["tu_1", "echo", {}]))

      expect do
        runner.run(tool_response(["tu_1", "echo", {}]), context: nil, answers: single)
      end.to raise_error(Interrupt)

      expect(single.partition).to include(cancelled: %w[tu_1], running: %w[tu_1], never_ran: [])
      expect(runner.cancelled_delivery(single).fetch(:content).first["content"])
        .to eq(Lain::Tool::Cancellation::NOTICES.fetch(:was_running))
    end

    it "reports which calls were cancelled, which were running, and which completed" do
      answers.dispatching(answers.uses.first)
      answers.answered(answers.uses.first, finished)
      answers.dispatching(answers.uses[1])

      expect(answers.partition).to eq(cancelled: %w[tu_2 tu_3], running: %w[tu_2], never_ran: %w[tu_3],
                                      completed: %w[tu_1])
      expect(answers).to be_cancelled
    end

    # A tear that lands after every tool answered is not a cancellation at all:
    # it commits the real results and says nothing about being torn.
    it "reports nothing cancelled once every call has answered" do
      answers.uses.each { |use| answers.answered(use, finished.merge("tool_use_id" => use.id)) }

      expect(answers).not_to be_cancelled
      expect(content_of(answers).fetch(:content).map { |block| block["is_error"] }).to eq([false, false, false])
    end

    # The harvest DECISION: a cancellation commit harvests. The blocks it
    # commits include any ask_human that completed before the tear, and that
    # block is the answer's delivery into the conversation -- so this is the
    # turn whose causal_parents retire the question. Not harvesting would leave
    # the answer in the record with nothing citing it, and let a later,
    # unrelated turn claim the edge instead.
    it "cites the questions answered before the tear as the torn turn's causal_parents" do
      subject = handover_runner(["blake3:q1"])
      torn = subject.class::Answers.for(response)

      expect(subject.cancelled_delivery(torn).fetch(:causal_parents)).to eq(["blake3:q1"])
    end

    # The half-harvest hazard, closed by exclusivity rather than by a memo:
    # #delivery computes `content` FIRST, so a raise out of #run means it never
    # reached its own harvest, and exactly one of the two paths ever harvests.
    it "harvests once, so a settled turn after a torn one cites nothing" do
      subject = handover_runner(["blake3:q1"])
      subject.cancelled_delivery(subject.class::Answers.for(response))

      settled = subject.delivery(tool_response(["tu_9", "echo", {}]), context: nil)

      expect(settled.fetch(:causal_parents)).to eq([])
    end

    # The one way a mixed turn could manufacture the hole `Conversation#valid?`
    # does not count: two tool_uses sharing an id would answer as two blocks
    # with one id, which validates here and 400s at the provider. It cannot
    # happen, because the pairing is refused at the TOP of #run -- before a tool
    # is dispatched, and therefore before either commit path exists.
    it "refuses a duplicate id before any tool is dispatched, so no path can commit one twice" do
      dispatched = []
      handler = Lain::Effect::Handler::Mock.new do |effect, _context|
        dispatched << effect.tool_use_id
        Lain::Tool::Result.ok("ran")
      end
      duplicated = tool_response(["dup", "echo", {}], ["dup", "echo", {}])

      expect { described_class.new(handler:).delivery(duplicated, context: nil) }
        .to raise_error(described_class::DuplicateToolUse)
      expect(dispatched).to be_empty
    end

    # Once `answers:` is written, every use comes off the accumulator -- so a
    # pair from two different turns would answer one turn's calls with the
    # other's ids and commit it. Loud, at the door.
    it "refuses answers built for a different turn rather than answering the wrong one" do
      foreign = described_class::Answers.for(tool_response(["tu_9", "echo", {}]))

      expect { described_class.new(handler: echoing_handler).run(response, context: nil, answers: foreign) }
        .to raise_error(Lain::Error, /built for a different turn/)
    end

    # Gate 4 refuses to name a result for an id no result can name. Translated,
    # not left as the builder's ArgumentError, so {Agent::ToolDelivery} can tell
    # it from a genuine bug and let the interrupt outrank it -- the same
    # translation the load side makes, through the same Tool::Cancellation mint.
    it "names an unpairable stranded call rather than leaking the builder's ArgumentError" do
      unpairable = described_class::Answers.for(tool_response(["", "echo", {}]))

      expect { described_class.new(handler: echoing_handler).cancelled_delivery(unpairable) }
        .to raise_error(Lain::Tool::Cancellation::Unpairable, /non-empty String id/)
    end

    def handover_runner(digests)
      queue = digests.dup
      fake = Struct.new(:name).new("ask_human")
      fake.define_singleton_method(:to_schema) do
        { "name" => "ask_human", "description" => "probe", "input_schema" => { "type" => "object" } }
      end
      fake.define_singleton_method(:take_answered_questions) { queue.slice!(0, queue.size) }
      described_class.new(handler: echoing_handler, toolset: Lain::Toolset.new([fake]))
    end
  end

  # Barrier semantics for mixed turns. The turn partitions into maximal
  # CONTIGUOUS runs of parallel-safe tools; each safe run gathers
  # concurrently, and each unsafe tool is a barrier that runs alone --
  # strictly after everything before it, strictly before everything after --
  # so execution order never diverges from the wire order the model saw.
  describe "barrier semantics over contiguous runs" do
    def probe(name, safe:, log:, **options)
      ToolRunnerSpecSupport::ProbeTool.new(name:, safe:, log:, **options)
    end

    def runner_for(*tools)
      described_class.new(handler: Lain::Effect::Handler::Live.new, toolset: Lain::Toolset.new(tools))
    end

    it "overlaps a leading safe run, runs the barrier alone after it, then the trailing safe tool" do
      entered = Async::Queue.new
      release = Async::Queue.new
      log = []
      runner = runner_for(
        probe("safe_a", safe: true, log:, entered:, release:),
        probe("safe_b", safe: true, log:, entered:, release:),
        probe("unsafe_c", safe: false, log:, entered:, release:),
        probe("safe_d", safe: true, log:, entered:, release:)
      )
      response = tool_response(["tu_1", "safe_a", {}], ["tu_2", "safe_b", {}],
                               ["tu_3", "unsafe_c", {}], ["tu_4", "safe_d", {}])

      Sync do |task|
        run = task.async { runner.run(response, context: nil) }

        # Both leading safe tools are provably mid-dispatch before either
        # resolves. The timeout is a failure bound, never a synchronization:
        # a sequential dispatch parks safe_a on `release` and never enters
        # safe_b, and without the bound that failure would hang, not report.
        overlap = task.with_timeout(1) { [entered.dequeue, entered.dequeue] }
        expect(overlap).to contain_exactly("safe_a", "safe_b")
        release.enqueue(:go)
        release.enqueue(:go)

        # The barrier enters only once BOTH safe results have resolved. The
        # include() guard first: on a regression it fails with a readable
        # diff, where a bare index comparison would raise Integer-vs-nil.
        expect(task.with_timeout(1) { entered.dequeue }).to eq("unsafe_c")
        expect(log).to include("safe_a:resolve", "safe_b:resolve", "unsafe_c:enter")
        barrier_entered = log.index("unsafe_c:enter")
        expect(barrier_entered).to be > log.index("safe_a:resolve")
        expect(barrier_entered).to be > log.index("safe_b:resolve")
        release.enqueue(:go)

        # ...and the trailing safe tool only once the barrier has.
        expect(task.with_timeout(1) { entered.dequeue }).to eq("safe_d")
        expect(log).to include("unsafe_c:resolve", "safe_d:enter")
        expect(log.index("safe_d:enter")).to be > log.index("unsafe_c:resolve")
        release.enqueue(:go)

        blocks = run.wait
        expect(blocks.map { |block| block["tool_use_id"] }).to eq(%w[tu_1 tu_2 tu_3 tu_4])
        expect(blocks.map { |block| block["content"] }).to eq(%w[safe_a safe_b unsafe_c safe_d])
      ensure
        run&.stop
      end
    end

    # The pin against the rejected alternative (gather the safe SUBSET first,
    # unsafe remainder after): reordering execution against wire order would
    # run safe_reader BEFORE the barrier's write and observe "safe-wrote" --
    # a silent causal lie. Barrier semantics must observe exactly what full
    # sequential would.
    it "lets a trailing safe tool observe the barrier's write, exactly as sequential would" do
      state = { value: "initial" }
      log = []
      runner = runner_for(
        probe("safe_writer", safe: true, log:, body: -> { state[:value] = "safe-wrote" }),
        probe("unsafe_writer", safe: false, log:, body: -> { state[:value] = "barrier-wrote" }),
        probe("safe_reader", safe: true, log:, body: -> { state[:value] })
      )
      response = tool_response(["tu_1", "safe_writer", {}], ["tu_2", "unsafe_writer", {}],
                               ["tu_3", "safe_reader", {}])

      blocks = runner.run(response, context: nil)

      expect(blocks.map { |block| block["content"] }).to eq(%w[safe-wrote barrier-wrote barrier-wrote])
      # Runs of one gain nothing: this schedule is exactly the sequential one.
      expect(log).to eq(%w[safe_writer:enter safe_writer:resolve
                           unsafe_writer:enter unsafe_writer:resolve
                           safe_reader:enter safe_reader:resolve])
    end

    it "runs a single-tool turn strictly sequentially" do
      log = []
      runner = runner_for(probe("safe_only", safe: true, log:))

      blocks = runner.run(tool_response(["tu_1", "safe_only", {}]), context: nil)

      expect(log).to eq(%w[safe_only:enter safe_only:resolve])
      expect(blocks.map { |block| block["tool_use_id"] }).to eq(%w[tu_1])
    end

    it "runs an all-unsafe turn strictly sequentially in wire order" do
      log = []
      runner = runner_for(
        probe("unsafe_a", safe: false, log:),
        probe("unsafe_b", safe: false, log:),
        probe("unsafe_c", safe: false, log:)
      )
      response = tool_response(["tu_1", "unsafe_a", {}], ["tu_2", "unsafe_b", {}],
                               ["tu_3", "unsafe_c", {}])

      blocks = runner.run(response, context: nil)

      expect(log).to eq(%w[unsafe_a:enter unsafe_a:resolve unsafe_b:enter unsafe_b:resolve
                           unsafe_c:enter unsafe_c:resolve])
      expect(blocks.map { |block| block["tool_use_id"] }).to eq(%w[tu_1 tu_2 tu_3])
    end
  end

  # The post-dispatch observation seam. An eager summary of a tool result
  # must be spawned where the CALLER's reactor is -- the agent loop's, which
  # lives for the whole run -- and never from inside #gather, whose `Sync`
  # spins up and closes its own reactor whenever no reactor is ambient. Every
  # parallel-safe read tool goes through #gather, and those are exactly the
  # tools whose results are worth summarizing, so the inside-gather mount
  # misses systematically. Worse than a miss: {Oracle::Eager#fire} consumes the
  # digest BEFORE it spawns, so a reaped fire poisons that content's key for
  # the rest of the session.
  describe "post-dispatch observation" do
    # Distinct per tool, so the two fires do not collapse into one digest.
    def big(name) = "#{name}:#{"x" * 5000}"

    def probe(name, log:) = ToolRunnerSpecSupport::ProbeTool.new(name:, safe: true, log:, body: -> { big(name) })

    # Two parallel-safe tools: this turn is gatherable, so its results come
    # back through the very scope the observation must outlive.
    def gathering_runner(log:, **options)
      described_class.new(
        handler: Lain::Effect::Handler::Live.new,
        toolset: Lain::Toolset.new([probe("safe_a", log:), probe("safe_b", log:)]),
        **options
      )
    end

    def gathered_response = tool_response(["tu_1", "safe_a", {}], ["tu_2", "safe_b", {}])

    # A bounded spin, never a synchronization: the fire resolves on its own
    # fiber and the timeout only turns "it never did" into a report instead of
    # a hang. Nothing here awaits the fire's task -- that would prove nothing.
    def settle(task, eager, digest)
      task.with_timeout(1) { task.sleep(0.001) while eager.held(digest).nil? }
    end

    it "hands each result to the observer in the caller's own task, after the gather scope closed" do
      log = []
      observer = ToolRunnerSpecSupport::RecordingObserver.new(log:)

      outer = nil
      Sync do |task|
        outer = task
        gathering_runner(log:, observer:).run(gathered_response, context: nil)
      end

      expect(observer.blocks.map { |block| block["tool_use_id"] }).to eq(%w[tu_1 tu_2])
      # The tool NAME rides alongside the block: gate 4 pins the block's four
      # keys, so the name a summarizer routes on cannot live inside it.
      expect(observer.names).to eq(%w[safe_a safe_b])
      expect(log.index("observe:tu_1")).to be > log.index("safe_b:resolve")
      # The observation ran in the CALLER's task, not in a gather child -- which
      # is exactly what lets a fire it spawns outlive the fan-out.
      expect(observer.tasks).to all(be(outer))
    end

    it "keeps a real Oracle::Eager fire alive past the gather scope, resolving after the turn returns" do
      oracle = ToolRunnerSpecSupport::PendingOracle.new
      eager = Lain::Oracle::Eager.new(oracle:)
      digest = Lain::Canonical.digest(big("safe_a"))
      observer = Lain::Compaction::SummaryObserver.new(eager:)

      Sync do |task|
        blocks = gathering_runner(log: [], observer:).run(gathered_response, context: nil)

        expect(blocks.map { |block| block["tool_use_id"] }).to eq(%w[tu_1 tu_2])
        expect(eager.held(digest)).to be_nil # still in flight: the turn waited on nothing
        oracle.resolve({ "summary" => "compressed" })
        settle(task, eager, digest)
      end

      expect(eager.held(digest)).to eq({ "summary" => "compressed" })
    end

    # The pin against the inside-gather mount. With no ambient reactor #gather's
    # `Sync` builds one and closes it, so a fire spawned in there is reaped AND
    # its digest stays consumed -- the summary could never be produced again.
    # Firing post-dispatch inherits the caller's (absent) reactor instead, where
    # #fire is a documented no-op that leaves the digest untouched.
    it "leaves the digest unconsumed when no reactor is ambient, so a later fire still runs" do
      oracle = ToolRunnerSpecSupport::PendingOracle.new
      eager = Lain::Oracle::Eager.new(oracle:)
      text = big("safe_a")
      digest = Lain::Canonical.digest(text)
      observer = Lain::Compaction::SummaryObserver.new(eager:)

      gathering_runner(log: [], observer:).run(gathered_response, context: nil)
      expect(eager.held(digest)).to be_nil

      Sync do |task|
        eager.fire(digest, text)
        oracle.resolve({ "summary" => "later" })
        settle(task, eager, digest)
      end

      expect(eager.held(digest)).to eq({ "summary" => "later" })
    end

    # `to_h` is last-wins, so two tool_uses sharing an id would route the FIRST
    # block under the SECOND tool's name -- a silent mislabel where the `fetch`
    # beside it was chosen for loudness. Gate 4 is already violated by such a
    # turn; the pairing says so rather than inventing an answer.
    it "refuses two tool_uses sharing one id rather than mislabelling the pairing" do
      observer = ToolRunnerSpecSupport::RecordingObserver.new
      response = tool_response(["dup", "echo", {}], ["dup", "echo", {}])

      expect { described_class.new(handler: echoing_handler, observer:).run(response, context: nil) }
        .to raise_error(described_class::DuplicateToolUse, /two tool_uses share id "dup"/)
    end

    it "summarizes nothing under the default observer, leaving the blocks byte-identical" do
      response = tool_response(["tu_1", "echo", { "text" => "a" }], ["tu_2", "echo", { "text" => "b" }])

      blocks = described_class.new(handler: echoing_handler).run(response, context: nil)

      expect(Lain::Canonical.dump(blocks)).to eq(Lain::Canonical.dump(
                                                   [{ "type" => "tool_result", "tool_use_id" => "tu_1",
                                                      "content" => "ran tu_1", "is_error" => false },
                                                    { "type" => "tool_result", "tool_use_id" => "tu_2",
                                                      "content" => "ran tu_2", "is_error" => false }]
                                                 ))
    end

    it "returns the tool results unchanged when the observer raises, and still offers the next block" do
      observer = ToolRunnerSpecSupport::RaisingObserver.new
      response = tool_response(["tu_1", "echo", {}], ["tu_2", "echo", {}])

      blocks = described_class.new(handler: echoing_handler, observer:).run(response, context: nil)

      expect(blocks.map { |block| block["tool_use_id"] }).to eq(%w[tu_1 tu_2])
      expect(blocks.map { |block| block["content"] }).to eq(["ran tu_1", "ran tu_2"])
      expect(observer.seen).to eq(%w[tu_1 tu_2])
    end
  end

  describe "a round budget" do
    let(:journal) { [] }
    let(:room) { ->(usage) { Lain::Tool::Room.new(window: 32_768, usage: usage + Lain::Usage.new(input_tokens: 7_492), ceiling: 16_384) } }

    def reader(name, body, release: ToolRunnerSpecSupport::OpenGate.new)
      ToolRunnerSpecSupport::RerunnableProbe.new(name:, safe: true, log: [], release:, body: -> { body })
    end

    def bounded_runner(*tools, round_budget: Lain::Tool::RoundBudget.window, head: -> { "blake3:asked" })
      described_class.new(handler: Lain::Effect::Handler::Live.new, toolset: Lain::Toolset.new(tools),
                          round_budget:, room:, head:, journal:)
    end

    it "journals the head of the turn that made the calls" do
      runner = bounded_runner(reader("one", "a" * 40), reader("again", "a" * 40))

      runner.run(tool_response(["tu_1", "one", {}], ["tu_2", "again", {}]), context: nil)

      expect(journal.map(&:head)).to eq(["blake3:asked"])
    end

    it "holds the round's results to the budget the policy builds from the room, and journals it" do
      runner = bounded_runner(reader("one", "a" * 20_000), reader("two", "b" * 20_000), reader("again", "a" * 20_000))
      response = tool_response(["tu_1", "one", {}], ["tu_2", "two", {}], ["tu_3", "again", {}])

      blocks = runner.run(response, context: nil)

      expect(blocks.map { |block| [block["tool_use_id"], block["is_error"]] })
        .to eq([["tu_1", false], ["tu_2", true], ["tu_3", false]])
      expect(blocks.last["content"]).to eq("same result as call tu_1")
      expect(journal.map(&:to_journal)).to contain_exactly(include("type" => "round_bounded", "withheld" => %w[tu_2]))
    end

    it "delivers the same set whichever order the calls finish in" do
      outcomes = [%w[one two three], %w[three two one]].map do |finish|
        gates = finish.to_h { |name| [name, Async::Queue.new] }
        runner = bounded_runner(*%w[one two three].map { |name| reader(name, name * 3_000, release: gates[name]) })
        response = tool_response(["tu_1", "one", {}], ["tu_2", "two", {}], ["tu_3", "three", {}])
        Sync do |task|
          run = task.async { runner.run(response, context: nil) }
          finish.each { |name| gates.fetch(name).enqueue(:go) }
          run.wait
        end
      end

      expect(outcomes.first).to eq(outcomes.last)
      expect(outcomes.first.map { |block| block["is_error"] }).to eq([false, false, true])
    end

    it "observes the results the model is sent" do
      observer = ToolRunnerSpecSupport::RecordingObserver.new
      runner = described_class.new(handler: Lain::Effect::Handler::Live.new, round_budget: Lain::Tool::RoundBudget.window,
                                   toolset: Lain::Toolset.new([reader("one", "a" * 40_000)]), room:, observer:)

      runner.run(tool_response(["tu_1", "one", {}]), context: nil)

      expect(observer.blocks.map { |block| block["is_error"] }).to eq([true])
    end

    it "holds a torn round's earned results to the budget too, from the usage of the turn that made the calls" do
      runner = bounded_runner(reader("read", "r"))
      calls = (1..4).map { |n| { "type" => "tool_use", "id" => "tu_#{n}", "name" => "read", "input" => {} } }
      usage = Lain::Usage.new(output_tokens: 2_000)
      response = Lain::Response.new(content: calls, stop_reason: :tool_use, usage:)
      answers = described_class::Answers.for(response)
      answers.uses.first(3).each_with_index do |use, index|
        answers.answered(use, { "type" => "tool_result", "tool_use_id" => use.id, "content" => index.to_s * 10_000,
                                "is_error" => false })
      end

      content = runner.cancelled_delivery(answers).fetch(:content)

      expect(content.map { |block| block["is_error"] }).to eq([false, false, true, true])
      expect(content[2]["content"]).to include("25125-byte budget")
      expect(journal.map(&:withheld)).to eq([%w[tu_3]])
    end

    it "delivers an ok answer to a name the set does not hold, past the budget, as it is" do
      handler = Lain::Effect::Handler::Mock.new(default: Lain::Tool::Result.ok("z" * 40_000))
      runner = described_class.new(handler:, round_budget: Lain::Tool::RoundBudget.window, room:)

      blocks = runner.run(tool_response(["tu_1", "ghost", {}]), context: nil)

      expect(blocks.map { |block| block["is_error"] }).to eq([false])
    end

    it "withholds under the window budget when no room is given, because the default room has no window" do
      runner = described_class.new(handler: Lain::Effect::Handler::Live.new, round_budget: Lain::Tool::RoundBudget.window,
                                   toolset: Lain::Toolset.new([reader("one", "a" * 2_000)]))

      blocks = runner.run(tool_response(["tu_1", "one", {}]), context: nil)

      expect(blocks.first).to include("is_error" => true,
                                      "content" => start_with("not delivered: this round reached its 0-byte budget"))
    end

    it "changes nothing with no budget" do
      tools = [reader("one", "a" * 40_000), reader("two", "a" * 40_000)]
      runner = described_class.new(handler: Lain::Effect::Handler::Live.new, journal:, toolset: Lain::Toolset.new(tools))

      blocks = runner.run(tool_response(["tu_1", "one", {}], ["tu_2", "two", {}]), context: nil)

      expect(blocks.map { |block| block["content"] }).to eq(["a" * 40_000] * 2)
      expect(journal).to be_empty
    end
  end

  describe "a gathered run in which one call fails and another meets the usage limit" do
    it "raises the usage limit, whichever call failed first" do
      log = []
      handler = Lain::Effect::Handler::Mock.new do |effect, _|
        raise "boom" if effect.tool_use_id == "tu_1"

        raise Lain::Provider::HTTP::QuotaError, "session usage limit"
      end
      tools = [ToolRunnerSpecSupport::ProbeTool.new(name: "a", safe: true, log:),
               ToolRunnerSpecSupport::ProbeTool.new(name: "b", safe: true, log:)]
      runner = described_class.new(handler:, toolset: Lain::Toolset.new(tools))

      expect { Sync { runner.run(tool_response(["tu_1", "a", {}], ["tu_2", "b", {}]), context: nil) } }
        .to raise_error(Lain::Provider::HTTP::QuotaError)
    end
  end
end
