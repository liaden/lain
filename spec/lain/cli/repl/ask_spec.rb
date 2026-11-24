# frozen_string_literal: true

require "fileutils"
require "stringio"
require "tmpdir"

# The unit half of the value-path rule. `repl_spec.rb` drives the whole thing --
# a real Agent, a real Conductor, a real Async task -- and measures what reaches
# the human's stderr, which is the only place the defect was ever visible. This
# file states the contract that makes that possible, on its own subject: which
# outcomes come back as VALUES, which still raise, and what a refusal costs the
# session record.
RSpec.describe Lain::CLI::Repl::Ask do
  let(:timeline) { instance_double(Lain::Ext::Timeline, head_digest: "sha-head") }
  let(:context) { instance_double(Lain::Context, max_tokens: 4096) }
  let(:agent) { instance_double(Lain::Agent, timeline:, context:, iterations: 3) }
  let(:tty) do
    instance_double(Lain::Frontend::TTY, render_error: nil, render_warning: nil, render_response: nil, announce: nil)
  end
  let(:journal) { [] }
  let(:chronicle) do
    instance_double(Lain::CLI::Chronicle::Null, catch_up: nil, interrupted: nil, replaced: nil).tap do |double|
      allow(double).to receive(:settled) { |record| journal << record }
    end
  end
  let(:ask) { described_class.new(agent:, tty:, chronicle:) }
  let(:response) { Lain::Response.new(content: [{ "type" => "text", "text" => "hi" }], stop_reason: :end_turn) }

  # The shape a stall ACTUALLY reaches an ask in. {Provider::HTTP::Streaming::
  # StalledStreamError} is not a {Lain::Error} and never escapes the provider as
  # itself: `ErrorWrapping#wrapping_errors` re-raises it as the backend's own
  # APIError, so the stall survives only as the `cause`. A spec that handed the
  # raw error in would pin a path production cannot take.
  let(:stall) { Lain::Provider::HTTP::Streaming::StalledStreamError.new("no chunk for 30.0s") }
  let(:wrapped_stall) do
    raise Lain::Provider::Anthropic::APIError.new("no chunk for 30.0s"), cause: stall
  rescue Lain::Provider::Anthropic::APIError => e
    e
  end

  describe "#attempt with an iteration ceiling for this ask" do
    it "hands the ceiling to the agent's ask" do
      allow(agent).to receive(:ask).and_return(response)

      ask.attempt("go", iterations: 124)

      expect(agent).to have_received(:ask).with("go", on_fold: anything, iterations: 124)
    end

    it "asks the agent exactly as before when no ceiling is named" do
      allow(agent).to receive(:ask).and_return(response)

      ask.attempt("go")

      expect(agent).to have_received(:ask).with("go", on_fold: anything)
    end

    it "raises the ceiling of one ask on a real agent and not of the next" do
      call = { "type" => "tool_use", "id" => "t1", "name" => "noop", "input" => {} }
      calls = Array.new(3) do |i|
        Lain::Response.new(content: [call.merge("id" => "t#{i}", "input" => { "n" => i })], stop_reason: :tool_use)
      end
      noop = Class.new(Lain::Tool) do
        def name = "noop"
        def description = "Does nothing."
        def input_schema = { type: :object, properties: {} }
        def perform(_input, _context) = Lain::Tool::Result.ok("ok")
      end
      done = Lain::Response.new(content: [{ "type" => "text", "text" => "done" }], stop_reason: :end_turn)
      real = Lain::Agent.new(provider: Lain::Provider::Mock.new(responses: [*calls, done, *calls]),
                             toolset: Lain::Toolset.new([noop.new]),
                             context: Lain::Context.new(model: "m", max_tokens: 100),
                             budget: Lain::Budget.ceilings(iterations: 2))
      asked = described_class.new(agent: real, tty:, chronicle: Lain::CLI::Chronicle::Null.new)

      raised = asked.attempt("long", iterations: 4)
      plain = asked.attempt("again")

      expect([raised.text, plain.class, real.budget.iterations]).to eq(["done", Lain::Budget::Exceeded, 2])
    end
  end

  describe "#settle of a held ask, through a real agent" do
    let(:holding) do
      Class.new(Lain::Tool) do
        def name = "hold"
        def description = "Waits for the human."
        def input_schema = { type: :object, properties: {} }
        def perform(_input, _context) = Lain::Tool::Result.held("wait for me")
      end
    end
    let(:display) { [] }
    let(:real) do
      reply = Lain::Response.new(content: [{ "type" => "text", "text" => "submitted" },
                                           { "type" => "tool_use", "id" => "h1", "name" => "hold", "input" => {} }],
                                 stop_reason: :tool_use)
      Lain::Agent.new(provider: Lain::Provider::Mock.new(responses: [reply]), toolset: Lain::Toolset.new([holding.new]),
                      context: Lain::Context.new(model: "m", max_tokens: 100), display:)
    end

    it "shows the model's text once, beside the call, and hands back only the held text to render" do
      asked = described_class.new(agent: real, tty:, chronicle: Lain::CLI::Chronicle::Null.new)

      shown = asked.settle(asked.attempt("go"))

      painted = display.grep(Lain::Telemetry::AssistantText).map(&:text)
      expect([*painted, shown.text]).to eq(["submitted", "wait for me"])
      expect(real.timeline.head.content.first["content"]).to eq("wait for me")
    end
  end

  describe "#settle of a finished ask" do
    it "journals ask_settled after the turns are caught up" do
      allow(agent).to receive(:ask).and_return(response)

      ask.settle(ask.attempt("go"))

      expect(chronicle).to have_received(:catch_up).with(timeline)
      expect(journal.map(&:class)).to eq([Lain::Telemetry::AskSettled])
      expect(journal.first).to have_attributes(head: "sha-head", stop_reason: "end_turn", turns: 3)
      expect(journal.first.seconds).to be_a(Float).and be >= 0
    end

    it "hands the settled record back for the caller to announce after the reply, and announces nothing itself" do
      allow(agent).to receive(:ask).and_return(response)

      ask.settle(ask.attempt("go"))

      expect(ask.settled).to eq([journal.first])
      expect(tty).not_to have_received(:announce)
    end

    it "announces a failed stop to the terminal as the interruption it journaled" do
      truncated = Lain::Response.new(content: [], stop_reason: :max_tokens)
      allow(agent).to receive(:ask).and_return(truncated)

      ask.settle(ask.attempt("go"))

      expect(tty).to have_received(:announce).once
      expect(tty).to have_received(:announce)
        .with(Lain::Telemetry::RunInterrupted.new(head: "sha-head", reason: :max_tokens))
    end

    it "announces a refusal, and not a settled ask" do
      allow(agent).to receive(:ask).and_raise(Lain::Budget::Exceeded.new("ceiling"))

      ask.settle(ask.attempt("go"))

      expect(tty).to have_received(:announce).once
      expect(tty).to have_received(:announce).with(an_instance_of(Lain::Telemetry::RunInterrupted))
    end

    it "journals a held ask as settled, saying held" do
      held = Lain::Response.new(content: [{ "type" => "text", "text" => "waiting" }], stop_reason: :held)
      allow(agent).to receive(:ask).and_return(held)

      expect(ask.settle(ask.attempt("go"))).to eq(held)
      expect(journal.first).to have_attributes(stop_reason: "held")
    end

    it "journals nothing for a refusal" do
      allow(agent).to receive(:ask).and_raise(Lain::Budget::Exceeded.new("ceiling"))

      ask.settle(ask.attempt("go"))

      expect(chronicle).to have_received(:interrupted)
      expect(journal).to be_empty
    end

    it "journals nothing for a failed stop" do
      truncated = Lain::Response.new(content: [{ "type" => "text", "text" => "hi" }], stop_reason: :max_tokens)
      allow(agent).to receive(:ask).and_return(truncated)

      ask.settle(ask.attempt("go"))

      expect(journal).to be_empty
    end
  end

  describe "over a real Agent, Chronicle and Journal", :seam do
    let(:real_context) { Lain::Context.new(model: "claude-opus-4-8", max_tokens: 256, system: "be terse") }
    let(:real_agent) do
      Lain::Agent.new(provider: Lain::Provider::Mock.new(responses: [text_response("hello")]),
                      toolset: Lain::Toolset.new([]), context: real_context)
    end
    let(:io) { StringIO.new }
    let(:real_chronicle) { Lain::CLI::Chronicle.new(journal: Lain::Journal.new(io:)) }
    let(:display) { [] }
    let(:records) { io.string.each_line.map { |line| JSON.parse(line) } }

    let(:session_limit) { limit_in(120) }
    let(:limited) do
      Class.new(Lain::Provider::Mock) do
        def initialize(limits:, **)
          super(**)
          @limits = limits
        end

        def complete(request, **)
          return super if @limits.empty?

          @requests << request
          wrapped(@limits.shift)
        end

        # How a usage limit reaches an ask: as the backend's status error, with the limit as its cause.
        def wrapped(limit)
          raise limit
        rescue Lain::Provider::HTTP::QuotaError
          raise Lain::Provider::Ollama::APIStatusError.new("429", status: 429)
        end
      end
    end
    let(:clock) do
      Class.new do
        attr_reader :now, :waits

        def initialize(now)
          @now = now
          @waits = []
        end

        def until(time)
          @waits << time
          @now = [time, @now].max
        end
      end.new(Time.now)
    end

    def limit_in(seconds)
      reset = Lain::Provider::HTTP::QuotaReset.new(window: "session", at: clock.now + seconds)
      Lain::Provider::HTTP::QuotaError.new(nil, "you have reached your session usage limit", reset:)
    end

    def quota_records = records.select { _1["type"] == "run_interrupted" }

    it "journals a quota stop with the provider's words when the reset is too far off to wait for" do
      real_chronicle.start(context: real_context, toolset: real_agent.toolset, sections: SessionSections.complete)
      quota = limit_in(Lain::Agent::QuotaWait::LONGEST_WAIT + 60)
      wrapped = begin
        raise quota
      rescue StandardError
        begin
          raise Lain::Provider::Ollama::APIStatusError.new("429", status: 429)
        rescue StandardError => e
          e
        end
      end
      allow(real_agent).to receive(:ask).and_raise(wrapped)
      real_ask = described_class.new(agent: real_agent, tty:, chronicle: real_chronicle, sleeper: clock)

      real_ask.settle(real_ask.attempt("hi"))

      expect(quota_records.map { _1.slice("reason", "detail", "paused") })
        .to eq([{ "reason" => "quota", "detail" => "you have reached your session usage limit" }])
      expect(clock.waits).to eq([])
    end

    # Scenario: A quota stop in the chat waits and resumes
    it "says the pause, waits out the reset on its clock, then answers the same prompt" do
      provider = limited.new(limits: [session_limit], responses: [text_response("after the reset")])
      agent = Lain::Agent.new(provider:, toolset: Lain::Toolset.new([]), context: real_context)
      real_chronicle.start(context: real_context, toolset: agent.toolset, sections: SessionSections.complete)
      real_ask = described_class.new(agent:, tty:, chronicle: real_chronicle, sleeper: clock)

      shown = real_ask.settle(real_ask.attempt("hi"))

      resumes = clock.now.getlocal.strftime("%H:%M")
      expect(tty).to have_received(:render_warning).with(a_string_starting_with(
                                                           "paused: session quota, resumes at #{resumes}"
                                                         )).once
      expect([clock.waits.size, shown.text]).to eq([1, "after the reset"])
      prompts = provider.last_request.messages.select { |message| message["role"] == "user" }
      expect(prompts.map { |message| message["content"].first["text"] }).to eq(["hi"])
      expect(quota_records.map { _1.slice("reason", "paused") }).to eq([{ "reason" => "quota", "paused" => true }])
    end

    it "records 1 pause and says it once over 2 limits with the same reset, then answers" do
      provider = limited.new(limits: [limit_in(120), limit_in(120)], responses: [text_response("answered")])
      agent = Lain::Agent.new(provider:, toolset: Lain::Toolset.new([]), context: real_context)
      real_chronicle.start(context: real_context, toolset: agent.toolset, sections: SessionSections.complete)
      real_ask = described_class.new(agent:, tty:, chronicle: real_chronicle, sleeper: clock)

      shown = real_ask.settle(real_ask.attempt("hi"))

      expect([shown.text, clock.waits.size, quota_records.size]).to eq(["answered", 2, 1])
      expect(tty).to have_received(:render_warning).once
    end

    it "says the pause again when the reset moves, still as 1 record" do
      provider = limited.new(limits: [limit_in(120), limit_in(7200)], responses: [text_response("answered")])
      agent = Lain::Agent.new(provider:, toolset: Lain::Toolset.new([]), context: real_context)
      real_chronicle.start(context: real_context, toolset: agent.toolset, sections: SessionSections.complete)
      real_ask = described_class.new(agent:, tty:, chronicle: real_chronicle, sleeper: clock)

      real_ask.settle(real_ask.attempt("hi"))

      expect(tty).to have_received(:render_warning).with(a_string_starting_with("paused: session quota")).twice
      expect(quota_records.size).to eq(1)
    end

    it "leaves the paused time out of the seconds the settled ask took" do
      provider = limited.new(limits: [session_limit], responses: [text_response("answered")])
      agent = Lain::Agent.new(provider:, toolset: Lain::Toolset.new([]), context: real_context)
      real_chronicle.start(context: real_context, toolset: agent.toolset, sections: SessionSections.complete)
      real_ask = described_class.new(agent:, tty:, chronicle: real_chronicle, sleeper: clock,
                                     clock: -> { clock.now.to_f })

      real_ask.settle(real_ask.attempt("hi"))

      expect(records.find { _1["type"] == "ask_settled" }["seconds"]).to be_within(0.001).of(0)
    end

    # Scenario: /stop ends the wait
    it "ends the wait on a stop, with the run recorded as interrupted by the quota" do
      provider = limited.new(limits: [session_limit], responses: [text_response("never")])
      agent = Lain::Agent.new(provider:, toolset: Lain::Toolset.new([]), context: real_context)
      real_chronicle.start(context: real_context, toolset: agent.toolset, sections: SessionSections.complete)
      real_ask = described_class.new(agent:, tty:, chronicle: real_chronicle)

      Sync do |task|
        asking = task.async { real_ask.attempt("hi") }
        asking.stop
        expect(asking).to be_stopped
      end

      expect(provider.call_count).to eq(1)
      expect(records.select { _1["type"] == "run_interrupted" }.map { _1["reason"] }).to eq(["quota"])
    end

    it "journals ask_settled once after the last turn record and tells the display channel" do
      real_chronicle.wrap_tee(display)
      real_chronicle.start(context: real_context, toolset: real_agent.toolset, sections: SessionSections.complete)
      real_ask = described_class.new(agent: real_agent, tty:, chronicle: real_chronicle)

      real_ask.settle(real_ask.attempt("hi"))

      types = records.map { |record| record["type"] }
      expect(types.count("ask_settled")).to eq(1)
      expect(types.last).to eq("ask_settled")
      expect(types.rindex("turn")).to be < types.index("ask_settled")
      expect(display.map(&:class)).to include(Lain::Telemetry::AskSettled)
    end
  end

  # Scenario: hold stops the agent until the human speaks
  #
  # The one-shot ask over the chat's own epic_submit tool, its in-chat
  # submitter, the interactive gate and ask_human, with nothing doubled but the
  # model: the human's hold is the last thing the turn hears.
  describe "a hold answered at an epic gate the agent submitted", :seam do
    around do |example|
      Dir.mktmpdir do |dir|
        @dir = dir
        example.run
      ensure
        @chronicle&.close
      end
    end

    let(:paths) { Lain::Paths.new(env: { "XDG_STATE_HOME" => File.join(@dir, "state"), "HOME" => @dir }) }
    let(:config) { Lain::Config.new(epics: Lain::Config::Epics.new(home: :repo, gates: {})) }
    let(:ask_human) { Lain::Tools::AskHuman.new(parent: CoreGraph.timeline) }
    let(:submit_call) do
      Lain::Response.new(content: [{ "type" => "tool_use", "id" => "s1", "name" => "epic_submit",
                                     "input" => { "stage" => "epic_plan", "slug" => "frugirl-mvp" } }],
                         stop_reason: :tool_use)
    end
    let(:provider) { Lain::Provider::Mock.new(responses: [submit_call, text_response("carried on")]) }
    let(:real_context) { Lain::Context.new(model: "m", max_tokens: 256) }
    let(:chronicle) { @chronicle ||= Lain::CLI::Chronicle.for(enabled: true, paths:, root: @dir) }
    let(:agent) do
      submitter = Lain::CLI::EpicSubmit.in_chat(chronicle:, root: @dir, paths:, config:, asker: ask_human,
                                                role_spawn: nil)
      tool = Lain::Tools::EpicSubmit.new(submitter:, reviews: -> { [] })
      Lain::Agent.new(provider:, toolset: Lain::Toolset.new([tool]), context: real_context)
    end

    def records(type) = Lain::Journal.records(File.foreach(chronicle.journal_path), type:).to_a

    before do
      home = Lain::Epic::Home.resolve(config:, paths:, root: @dir, slug: "frugirl-mvp")
      home.write_epic(Lain::Epic::Graph.new(issues: [Lain::Epic::Issue.new(id: "a", title: "the a issue")]))
      research = Lain::Epic::Submission.research(text: "notes\n", slug: "frugirl-mvp")
      home.research.write("notes\n")
      approved = Lain::Epic::GateDecision.new(artifact_digest: research.digest, epic_slug: "frugirl-mvp",
                                              stage: "research",
                                              verdict: Lain::Approval::Verdict::Approve.new, answered_by: "human",
                                              policy: "interactive", latency: 1.0)
      FileUtils.mkdir_p(paths.filing_dir(root: @dir))
      File.open(File.join(paths.filing_dir(root: @dir), "earlier.ndjson"), "w") do |io|
        Lain::Journal.new(io:).record(approved)
      end
      chronicle.start(context: real_context, toolset: agent.toolset, sections: SessionSections.complete)
    end

    it "ends the turn with no further provider request and journals the gate as held, not a denial" do
      asked = described_class.new(agent:, tty:, chronicle:)

      shown = Sync do |task|
        task.async do
          task.yield until ask_human.pending?
          ask_human.reply("hold, I'll run the review myself", ask_human.last_question.digest)
        end
        asked.settle(asked.attempt("submit the epic plan"))
      end

      expect(provider.requests.size).to eq(1)
      expect(shown.text).to eq("the human asked you to wait: I'll run the review myself")
      expect(records("ask_settled").map { _1["stop_reason"] }).to eq(["held"])
      expect(records("gate_decision").last).to include("stage" => "epic_plan", "verdict" => "hold",
                                                       "answered_by" => "human")
    end
  end

  describe "#attempt" do
    it "answers what the agent answered when the ask settles" do
      allow(agent).to receive(:ask).with("go", on_fold: anything).and_return(response)

      expect(ask.attempt("go")).to equal(response)
    end

    # THE WHOLE POINT. A raise here dies inside `Conductor#supervise`'s
    # `Async::Task`, which reports the harness's own decision to halt as
    # `Task may have ended with unhandled exception.` plus its backtrace.
    it "answers a harness refusal as a value rather than raising it" do
      refusal = Lain::Budget::Exceeded.new("loop ran 25 iterations, ceiling is 25")
      allow(agent).to receive(:ask).and_raise(refusal)

      expect(ask.attempt("go")).to equal(refusal)
    end

    # The other direction, and the reason the rescue is narrow: a bug is not a
    # refusal, and a session that swallows one is worse than a noisy one.
    it "lets anything outside the harness's own vocabulary keep raising" do
      allow(agent).to receive(:ask).and_raise(TypeError, "genuinely broken")

      expect { ask.attempt("go") }.to raise_error(TypeError, "genuinely broken")
      expect(agent).to have_received(:ask).with("go", on_fold: anything)
    end

    # The Agent folds a stranded prompt into the new one; the record and the
    # human are the chat's to tell. The written chain retreats to the stranded
    # turn's parent BEFORE the folded turn can be caught up, or the scribe
    # would refuse a chain that no longer extends what it wrote.
    describe "over a stranded prompt" do
      let(:stranded) do
        CoreGraph.timeline.commit(role: :user, content: [{ "type" => "text", "text" => "a" }])
                 .commit(role: :assistant, content: [{ "type" => "text", "text" => "b" }])
                 .commit(role: :user, content: [{ "type" => "text", "text" => "earlier" }])
      end
      let(:folded) do
        stranded.rewind(1).commit(role: :user, content: [{ "type" => "text", "text" => "earlier" },
                                                         { "type" => "text", "text" => "go" }])
      end

      def folding(outcome)
        allow(agent).to receive(:ask) do |_text, on_fold:|
          on_fold.call(stranded, folded)
          outcome.is_a?(Exception) ? raise(outcome) : outcome
        end
      end

      # The folded turn is durable before the request can reach the wire: a
      # crash while it is out resumes onto a turn still carrying the earlier
      # text, never onto the parent with both prompts gone.
      it "journals the stranded chain, then replaces it with the folded turn in the record" do
        folding(response)

        ask.attempt("go")

        expect(chronicle).to have_received(:catch_up).with(stranded).ordered
        expect(chronicle).to have_received(:replaced).with(to: stranded.head.parent, with: folded).ordered
      end

      # True for every head that folds -- a failure, a stop, a failed resend, a
      # /rewind onto an answered prompt -- and whether or not the request then
      # reaches a model; and it names the way out.
      it "tells the human the prompt at the head goes with this one, and how to leave it out" do
        folding(response)

        ask.attempt("go")

        expect(tty).to have_received(:render_warning).with(%r{no answer on this chain.*carries it too.*/rewind 1})
      end

      # The Agent stepped back to the stranded head, while the record holds the
      # folded turn: the record follows it back before the stop is recorded.
      it "replaces the folded turn with the stranded one in the record when the Agent withdraws the ask" do
        unsent = Lain::Provider::Ollama::PreWireError.new("connection refused").withdrawn!
        folding(unsent)

        ask.settle(ask.attempt("go"))

        expect(chronicle).to have_received(:replaced).with(to: stranded.head.parent, with: stranded).ordered
        expect(chronicle).to have_received(:interrupted).with(head: "sha-head", reason: :transport,
                                                              paused: false).ordered
      end

      it "leaves the folded turn in the record when the failure came after the wire" do
        folding(Lain::Provider::Ollama::APIError.new("connection reset"))

        ask.settle(ask.attempt("go"))

        expect(chronicle).not_to have_received(:replaced).with(to: stranded.head.parent, with: stranded)
      end
    end
  end

  describe "#settle" do
    def stopped(reason, text)
      Lain::Response.new(content: [{ "type" => "text", "text" => text }], stop_reason: reason)
    end

    it "says a malformed turn as an error and never prints its envelope as the answer" do
      malformed = stopped(:malformed, "<function=write_file>{}</function>")

      expect(ask.settle(malformed)).to be_nil
      expect(tty).to have_received(:render_error).with(malformed.failure.message)
      expect(tty).not_to have_received(:render_response)
    end

    it "says max_tokens before any text as an error" do
      ask.settle(stopped(:max_tokens, ""))

      expect(tty).to have_received(:render_error).with("model hit max_tokens before finishing")
    end

    it "names the flag on the line under the max_tokens error" do
      ask.settle(stopped(:max_tokens, ""))

      expect(tty).to have_received(:render_error).with("model hit max_tokens before finishing").ordered
      expect(tty).to have_received(:render_error)
        .with("raise --max-tokens (now 4096); a thinking model's reasoning counts against it").ordered
    end

    it "names the context window, not the flag, when the reply filled the window" do
      cut = Lain::Response.new(content: [], stop_reason: :context_full)

      ask.settle(cut)

      expect(tty).to have_received(:render_error).with(a_string_matching(/filled the context window/))
      expect(tty).to have_received(:render_error).with(a_string_matching(/LAIN_NUM_CTX/))
      expect(tty).not_to have_received(:render_error).with(a_string_matching(/max_tokens/))
    end

    it "keeps the flag for an unmarked max_tokens stop, however few tokens it generated" do
      short = Lain::Response.new(content: [], stop_reason: :max_tokens, usage: Lain::Usage.new(output_tokens: 3))

      ask.settle(short)

      expect(tty).to have_received(:render_error).with(a_string_matching(/--max-tokens/))
      expect(tty).not_to have_received(:render_error).with(a_string_matching(/context window/))
    end

    it "keeps the flag out of the Failure message a subagent's parent reads" do
      expect(stopped(:max_tokens, "").failure.message).not_to include("--max-tokens")
    end

    it "adds no remedy line to other failures" do
      ask.settle(stopped(:refusal, ""))

      expect(tty).to have_received(:render_error).once
    end

    it "prints partial text and then the error line for max_tokens after some text" do
      cut = stopped(:max_tokens, "partial")

      ask.settle(cut)

      expect(tty).to have_received(:render_response).with(cut).ordered
      expect(tty).to have_received(:render_error).with("model hit max_tokens before finishing").ordered
    end

    describe "journaling a failed stop" do
      %i[truncated max_tokens context_full refusal malformed unknown].each do |reason|
        it "records one run_interrupted naming #{reason} and the head" do
          ask.settle(stopped(reason, "partial"))

          expect(chronicle).to have_received(:interrupted).once.with(head: "sha-head", reason:, paused: false)
        end
      end

      it "catches the journal up before anchoring the stop" do
        ask.settle(stopped(:truncated, ""))

        expect(chronicle).to have_received(:catch_up).with(timeline).ordered
        expect(chronicle).to have_received(:interrupted).ordered
      end

      it "journals nothing for a finished reply" do
        ask.settle(response)

        expect(chronicle).not_to have_received(:interrupted)
      end
    end

    it "passes a response through untouched" do
      expect(ask.settle(response)).to equal(response)
    end

    it "renders a refusal as its own message and delivers nothing over it" do
      ask.settle(Lain::Budget::Exceeded.new("spent 200 tokens, ceiling is 50"))

      expect(tty).to have_received(:render_error).with("spent 200 tokens, ceiling is 50")
    end

    it "answers nil for a refusal, so the caller has nothing to deliver" do
      expect(ask.settle(Lain::Error.new("torn"))).to be_nil
    end

    # This ordering, kept with the code that moved: a raise can land AFTER
    # commits, so the committed turns are journaled BEFORE the stop is recorded
    # and `interrupted` then names the true last commit rather than an earlier
    # head.
    it "journals the committed turns before anchoring the interruption" do
      ask.settle(Lain::Error.new("torn"))

      expect(chronicle).to have_received(:catch_up).with(timeline).ordered
      expect(chronicle).to have_received(:interrupted).with(head: "sha-head", reason: :torn, paused: false).ordered
    end

    it "leaves the session record alone when nothing was refused" do
      ask.settle(response)

      expect(chronicle).not_to have_received(:interrupted)
    end

    # Triage has to be doable from the file: "the model went quiet" and
    # "the harness stopped the run" are different failures with different
    # owners, and before this they were one indistinguishable record.
    it "names a provider stall rather than a generic interruption" do
      ask.settle(wrapped_stall)

      expect(chronicle).to have_received(:interrupted).with(head: "sha-head", reason: :stalled_stream, paused: false)
    end

    it "journals the status of a request the provider rejected" do
      ask.settle(Lain::Provider::Ollama::APIStatusError.new("model not found", status: 404))

      expect(chronicle).to have_received(:interrupted).with(head: "sha-head", reason: :rejected, paused: false,
                                                            status: 404)
    end

    it "follows a stall's error with the variable that waits longer" do
      ask.settle(wrapped_stall)

      expect(tty).to have_received(:render_error).with("no chunk for 30.0s").ordered
      expect(tty).to have_received(:render_error)
        .with("set LAIN_STREAM_STALL_TIMEOUT to wait longer (in seconds; 0 turns the stall check off)").ordered
    end

    it "adds no remedy line to a transport error that is not a stall" do
      ask.settle(Lain::Provider::Ollama::PreWireError.new("connection refused"))

      expect(tty).to have_received(:render_error).once
    end

    it "says why by type: a ceiling, a refusal, a stop, a transport failure, or torn" do
      over_window = Lain::Middleware::RequestBudget::OverWindow.new("refused", prompt_tokens: 9, window_tokens: 8,
                                                                               source: "ollama")
      { Lain::Budget::Exceeded.new("loop ran 25 iterations, ceiling is 25") => :ceiling,
        over_window => :over_window,
        Lain::Stopped.new("stopped") => :stopped,
        Lain::Provider::Ollama::PreWireError.new("connection refused") => :transport,
        Lain::Error.new("no known kind") => :torn }.each do |error, reason|
        ask.settle(error)

        expect(chronicle).to have_received(:interrupted).with(head: "sha-head", reason:, paused: false)
      end
    end
  end
end
