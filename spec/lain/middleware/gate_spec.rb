# frozen_string_literal: true

require "fileutils"
require "tmpdir"

# A policy that records every call it was asked about and answers a fixed
# verdict. Being ASKED is what "gated" means, so the examples read that off
# the record rather than inferring it from a refusal's wording.
# Kept out of the RSpec block (Lint/ConstantDefinitionInBlock).
module MiddlewareGateSpecSupport
  class SpyPolicy
    attr_reader :asked, :contexts

    def initialize(verdict:)
      @verdict = verdict
      @asked = []
      @contexts = []
    end

    def call(effect, context)
      @asked << effect
      @contexts << context
      @verdict
    end
  end

  # A policy answering one fixed ruling, which also answers `#call` so an
  # example can witness that the gate never falls back on the Boolean.
  class RulingPolicy
    attr_reader :called

    def initialize(ruling)
      @ruling = ruling
      @called = false
    end

    def rule(_effect, _context) = @ruling

    def call(_effect, _context)
      @called = true
      @ruling.allow?
    end
  end
end

RSpec.describe Lain::Middleware::Gate do
  def tool(tool_name, gated: false)
    Class.new(Lain::Tool) do
      define_method(:name) { tool_name.to_s }
      define_method(:description) { "the #{tool_name} tool" }
      define_method(:requires_approval?) { gated }
      def input_schema = { type: :object, properties: { text: { type: :string } }, required: [] }
      def perform(_input, _invocation) = Lain::Tool::Result.ok("ran")
    end.new
  end

  let(:safe) { tool(:safe) }
  let(:dangerous) { tool(:dangerous, gated: true) }
  let(:toolset) { Lain::Toolset.new([safe, dangerous]) }

  def tool_call(name, input = {}, id: "tu_1")
    Lain::Effect::ToolCall.new(tool_use_id: id, name:, input:)
  end

  def spy(verdict: false) = MiddlewareGateSpecSupport::SpyPolicy.new(verdict:)

  # The tool the env carries is resolved ONCE, upstream, by the runner; here it
  # is handed in, so an unheld name is the runner's stand-in and nothing else.
  def held(name, set = toolset) = set.include?(name) ? set.fetch(name) : Lain::Toolset::Unheld.new(name)

  # One pass through the gate over a downstream that records what reached it.
  # Answers the result and the effects that got past.
  def through(gate, effect, tool: held(effect.approval? ? effect.effect.name : effect.name), context: nil,
              call: a_call)
    reached = []
    env = Lain::Middleware::Stack.new([gate]).call({ effect:, tool:, context:, call_context: call }) do |inner|
      reached << inner.fetch(:effect)
      inner.merge(result: Lain::Tool::Result.ok("downstream ran"))
    end
    [env.fetch(:result), reached]
  end

  describe "where a write lands, for an agent that holds a cell" do
    it "is judged by that cell's bounds" do
      home = "/home/tester"
      policy = Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home:, cwd: "/srv/p", root: "/srv/p"),
                                             home:, root: "/srv/p")
      cell = Lain::Sensitivity::Bounds::Cell.new(Lain::Sensitivity::Bounds::NONE)
      spy = Class.new(SimpleDelegator) do
        def judged_by = @judged_by ||= []
        def confined(bounds) = __getobj__.confined(bounds).tap { judged_by << bounds }
      end.new(policy)
      gate = described_class.new(policy: Lain::Middleware::Gate::ApproveAll.new, sensitivity: spy, cell:)
      write = tool_call("write_file", { "path" => "/elsewhere/a.txt", "content" => "x" })
      session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: "/srv/p", env: {}))

      through(gate, write, tool: Lain::Tools::WriteFile.new, context: session)

      expect(spy.judged_by).to include(be(cell))
    end
  end

  describe "ungated tools" do
    it "passes straight downstream without consulting the policy" do
      policy = spy

      result, reached = through(described_class.new(policy:), tool_call("safe"))

      expect(result).to eq(Lain::Tool::Result.ok("downstream ran"))
      expect(reached).to eq([tool_call("safe")])
      expect(policy.asked).to be_empty
    end
  end

  # A tool that asks no approval never reaches the policy, so a config's
  # whole-tool deny has to be the gate's own question or it is inert.
  describe "a tool the trusted config denies" do
    it "refuses a tool that asks no approval, naming the config's deny, and never asks the policy" do
      policy = spy(verdict: true)

      result, reached = through(described_class.new(policy:, denied_tools: Set["safe"]), tool_call("safe"))

      expect(result).to eq(Lain::Tool::Result.error(
                             'refused tool "safe": remembered in .lain/config.rb: `deny_tool` in its `approval` ' \
                             "block refuses every safe call; no approval will lift this, so do not re-send the " \
                             "same command in another form"
                           ))
      expect(reached).to be_empty
      expect(policy.asked).to be_empty
    end

    it "refuses a gated tool before the policy is asked" do
      policy = spy(verdict: true)

      result, reached = through(described_class.new(policy:, denied_tools: Set["dangerous"]), tool_call("dangerous"))

      expect(result.content).to include("`deny_tool`", "no approval will lift this")
      expect(reached).to be_empty
      expect(policy.asked).to be_empty
    end

    it "passes a tool the config does not deny" do
      _, reached = through(described_class.new(policy: spy, denied_tools: Set["dangerous"]), tool_call("safe"))

      expect(reached).to eq([tool_call("safe")])
    end

    it "passes an effect that names no tool" do
      effect = Lain::Effect::ModelCall.new(request: nil)

      _, reached = through(described_class.new(denied_tools: Set["safe"]), effect, tool: nil)

      expect(reached).to eq([effect])
    end

    # No rung of the ladder is asked, so the gate is the only place the bench
    # can count the refusal from.
    it "journals the refusal as an escalation at the config rung, for the requester the call names" do
      journal = []
      gate = described_class.new(denied_tools: Set["safe"], journal:)

      through(gate, tool_call("safe", id: "tu_9"), call: a_child_call(requester: "researcher"))

      expect(journal).to contain_exactly(
        hash_including("type" => "escalation", "tool" => "safe", "tool_use_id" => "tu_9",
                       "requester" => "researcher", "rung" => "config", "verdict" => "deny", "final" => true)
      )
      expect(journal.first["reason"]).to include("`deny_tool`")
    end
  end

  describe "a configured deny_tool when the journal is closed" do
    let(:dead) { Class.new { def <<(_entry) = raise(IOError, "the journal is gone") }.new }

    it "still refuses with the configured reason, raising nothing" do
      gate = described_class.new(denied_tools: Set["safe"], journal: dead)

      result, reached = through(gate, tool_call("safe"))

      expect(result).to have_attributes(is_error: true, content: include("`deny_tool`"))
      expect(reached).to be_empty
    end
  end

  describe "a configured deny_tool through a chat's guard stack" do
    let(:detached) { Lain::CLI::ToolGuard.detached(journal:) }
    let(:inputs) { detached.guard_inputs.with(denied_tools: Set["safe"]) }
    let(:layers) do
      Lain::CLI::ToolGuard.layered(detached.chronicle, inputs, [], inputs.policy).to_a
    end

    def refused(origin: Lain::CallContext::Origin::MAIN) = dispatch_call("safe", {}, toolset:, layers:, origin:)

    context "when the journal is closed" do
      let(:journal) { Class.new { def <<(_entry) = raise(IOError, "the journal is gone") }.new }

      it "refuses with the configured reason and raises nothing" do
        expect(refused).to have_attributes(is_error: true, content: include("`deny_tool`"))
      end
    end

    context "when the call's origin names a requester" do
      let(:journal) { [] }

      it "journals that name on the escalation record" do
        refused(origin: Lain::CallContext::Origin.child(requester: "researcher"))

        expect(journal).to include(a_hash_including("type" => "escalation", "rung" => "config",
                                                    "requester" => "researcher"))
      end
    end
  end

  describe "a gated tool, denied" do
    it "answers an is_error Result rather than raising, and nothing reaches downstream" do
      result, reached = through(described_class.new(policy: described_class::DenyAll.new), tool_call("dangerous"))

      expect(result).to have_attributes(is_error: true, content: 'approval denied for tool "dangerous"')
      expect(reached).to be_empty
    end
  end

  describe "a gated tool, approved" do
    it "passes downstream and its result comes back" do
      result, reached = through(described_class.new(policy: described_class::ApproveAll.new), tool_call("dangerous"))

      expect(result).to eq(Lain::Tool::Result.ok("downstream ran"))
      expect(reached).to eq([tool_call("dangerous")])
    end
  end

  describe "DenyAll is the default policy" do
    it "denies a gated call when no policy is given" do
      expect(through(described_class.new, tool_call("dangerous")).first).to have_attributes(is_error: true)
    end
  end

  describe "the sentence a refusal is reported as" do
    it "is the injected one, with the tool's name in it" do
      gate = described_class.new(denial: "nobody can approve %<name>s")

      expect(through(gate, tool_call("dangerous")).first.content).to eq('nobody can approve "dangerous"')
    end
  end

  # A policy that answers a ruling can say WHY it refused, and whether asking
  # again could ever help. A deny no approval lifts is rendered with its reason,
  # so a model stops routing around a refusal it took for a missing tool.
  describe "a policy that answers a ruling" do
    let(:ruling) { Lain::Approval::Escalation::Ruling }

    def ruled(answer) = MiddlewareGateSpecSupport::RulingPolicy.new(answer)

    it "renders a final deny's reason, the tool, and that no approval will lift it" do
      policy = ruled(ruling.deny(rung: "triage", because: "the argv names /home/tester/.ssh/id_rsa", final: true))

      told = through(described_class.new(policy:), tool_call("dangerous")).first

      expect(told).to have_attributes(is_error: true)
      expect(told.content).to include('"dangerous"', "the argv names /home/tester/.ssh/id_rsa",
                                      "no approval will lift this",
                                      "do not re-send the same command in another form")
    end

    it "renders the clause a final ruling tells the model, never the journal's longer reason" do
      policy = ruled(ruling.deny(rung: "triage", because: "shell verdict allow -- journal detail", final: true,
                                 told: "the argv names a key"))

      expect(through(described_class.new(policy:), tool_call("dangerous")).first.content)
        .to eq('refused tool "dangerous": the argv names a key; no approval will lift this, ' \
               "so do not re-send the same command in another form")
    end

    it "renders a liftable final deny as its own clause, without promising that no approval will lift it" do
      policy = ruled(ruling.deny(rung: "bypass", because: "journal detail", final: true, liftable: true,
                                 told: "only a human may approve it; do not re-send it"))

      expect(through(described_class.new(policy:), tool_call("dangerous")).first.content)
        .to eq('refused tool "dangerous": only a human may approve it; do not re-send it')
    end

    it "renders a final deny that way whatever sentence was injected for the rest" do
      policy = ruled(ruling.deny(rung: "rules", because: "remembered no", final: true))

      told = through(described_class.new(policy:, denial: "nobody can approve %<name>s"), tool_call("dangerous"))

      expect(told.first.content).to include("remembered no", "no approval will lift this")
    end

    it "shows the human the line a ruling carries, leaving the model's text whole" do
      policy = ruled(ruling.deny(rung: "auto", because: "x", said: "the judge said no. really", shown: "denied by it"))

      result = through(described_class.new(policy:), tool_call("dangerous")).first

      expect(result.human).to eq("denied by it")
      expect(result.content).to eq('approval denied for tool "dangerous": the judge said no. really')
    end

    it "shows nothing extra for a ruling that carries no line" do
      policy = ruled(ruling.deny(rung: "surfaces", because: "x", said: "no thanks. really"))

      expect(through(described_class.new(policy:), tool_call("dangerous")).first.human).to be_nil
    end

    # Scenario: a human's denial is unchanged
    it "keeps the injected sentence for a deny that is not final, reason and all" do
      policy = ruled(ruling.deny(rung: "surfaces", because: "a surface refused this call (tty)", authority: :human))

      expect(through(described_class.new(policy:), tool_call("dangerous")).first)
        .to eq(Lain::Tool::Result.error('approval denied for tool "dangerous"'))
    end

    it "ends the injected sentence with the words the human denied it in" do
      policy = ruled(ruling.deny(rung: "surfaces", because: "a surface refused this call (tty)", authority: :human,
                                 said: "stay inside ~/dev/frugirl"))

      expect(through(described_class.new(policy:), tool_call("dangerous")).first)
        .to eq(Lain::Tool::Result.error('approval denied for tool "dangerous": stay inside ~/dev/frugirl'))
    end

    it "keeps the bare sentence when the human's words are blank" do
      policy = ruled(ruling.deny(rung: "surfaces", because: "a surface refused this call (tty)", authority: :human,
                                 said: "  "))

      expect(through(described_class.new(policy:), tool_call("dangerous")).first)
        .to eq(Lain::Tool::Result.error('approval denied for tool "dangerous"'))
    end

    it "passes an allowed call downstream" do
      _, reached = through(described_class.new(policy: ruled(ruling.allow(rung: "rules", because: "ok"))),
                           tool_call("dangerous"))

      expect(reached).to eq([tool_call("dangerous")])
    end

    it "asks the ruling alone, never the Boolean beside it" do
      policy = ruled(ruling.allow(rung: "rules", because: "ok"))

      through(described_class.new(policy:), tool_call("dangerous"))

      expect(policy.called).to be(false)
    end

    it "is held as it is, with no adapter between the gate and it" do
      policy = ruled(ruling.allow(rung: "rules", because: "ok"))

      expect(described_class.new(policy:).instance_variable_get(:@policy)).to be(policy)
    end
  end

  describe "a human's approval note" do
    let(:ruling) { Lain::Approval::Escalation::Ruling }

    def approved_with(said, authority: :human)
      policy = MiddlewareGateSpecSupport::RulingPolicy.new(ruling.allow(rung: "surfaces", because: "ok", said:,
                                                                        authority:))
      through(described_class.new(policy:), tool_call("dangerous"))
    end

    it "ends the tool result of the call it approved, which still runs" do
      result, reached = approved_with("keep spike/m0")

      expect(result).to have_attributes(is_error: false)
      expect(result.content).to eq("downstream ran\nthe human approved this, and said: keep spike/m0")
      expect(reached.size).to eq(1)
    end

    it "adds nothing for a plain approval" do
      expect(approved_with(nil).first.content).to eq("downstream ran")
    end

    it "adds nothing when a machine's allow carries words" do
      expect(approved_with("looks fine", authority: :automatic).first.content).to eq("downstream ran")
    end

    it "masks a secret in the note for a tool no secret reader covers" do
      key = "sk-ant-api03-QZ9vK2mR7xT4wL8nB3jH6yD1sA5fG0pE"
      policy = MiddlewareGateSpecSupport::RulingPolicy.new(
        ruling.allow(rung: "surfaces", because: "ok", said: "use #{key} here", authority: :human)
      )

      told = through(described_class.new(policy:), tool_call("dangerous")).first.content

      expect(told).to start_with("downstream ran\nthe human approved this, and said: use ")
      expect(told).not_to include(key)
    end

    it "adds a text block to a result of blocks" do
      policy = MiddlewareGateSpecSupport::RulingPolicy.new(ruling.allow(rung: "r", because: "ok", said: "go",
                                                                        authority: :human))
      env = described_class.new(policy:).call({ effect: tool_call("dangerous"), tool: held("dangerous"),
                                                context: nil }) do |inner|
        inner.merge(result: Lain::Tool::Result.ok([{ "type" => "text", "text" => "out" }]))
      end

      expect(env.fetch(:result).text).to eq("out\nthe human approved this, and said: go")
    end
  end

  # The layer that withholds automatically approved output reads back what the
  # gate settled on, so the gate hands its ruling to a context that takes one,
  # whichever policy made it -- including the fixed one that asks no ladder.
  describe "the ruling it hands the context" do
    let(:context) { Lain::Middleware::WithholdAutomaticOutput::Carried.new(:the_session, barred: false) }

    it "tells the context an approve-all policy's approval was an automatic allow" do
      through(described_class.new(policy: described_class::ApproveAll.new), tool_call("dangerous"), context:)

      expect(context).to be_automatically_allowed
    end

    it "tells the context a refusal settled it" do
      through(described_class.new(policy: described_class::DenyAll.new), tool_call("dangerous"), context:)

      expect(context).not_to be_automatically_allowed
    end

    it "tells the context a human's approval settled it" do
      human = Lain::Approval::Escalation::Ruling.allow(rung: "surfaces", because: "yes", authority: :human)

      through(described_class.new(policy: MiddlewareGateSpecSupport::RulingPolicy.new(human)), tool_call("dangerous"),
              context:)

      expect(context).not_to be_automatically_allowed
    end

    it "tells a bare callable's approval to the context as an automatic allow" do
      through(described_class.new(policy: ->(_e, _c) { true }), tool_call("dangerous"), context:)

      expect(context).to be_automatically_allowed
    end

    it "rules nothing onto a context for a call it does not gate" do
      through(described_class.new(policy: described_class::ApproveAll.new), tool_call("safe"), context:)

      expect(context).not_to be_automatically_allowed
    end

    it "judges a context that takes no ruling exactly as before" do
      expect(through(described_class.new(policy: described_class::ApproveAll.new), tool_call("dangerous"),
                     context: :the_session).last).to eq([tool_call("dangerous")])
    end
  end

  # Middleware is the Rack-idiom public API, so a bare callable stays a
  # legitimate policy. It is adapted once, at construction, and says nothing
  # beyond its Boolean.
  describe "a bare callable policy" do
    it "is wrapped once, at construction, in the named adapter" do
      policy = ->(_effect, _context) { true }

      held = described_class.new(policy:).instance_variable_get(:@policy)

      expect(held).to be_a(described_class::Callable).and have_attributes(policy:)
    end

    it "is approved by true and refused in the injected sentence by a falsy one" do
      _, reached = through(described_class.new(policy: ->(_e, _c) { true }), tool_call("dangerous"))
      refused, = through(described_class.new(policy: ->(_e, _c) {}), tool_call("dangerous"))

      expect(reached).to eq([tool_call("dangerous")])
      expect(refused).to eq(Lain::Tool::Result.error('approval denied for tool "dangerous"'))
    end

    it "is refused by an answer that is truthy without being true" do
      refused, reached = through(described_class.new(policy: ->(_e, _c) { "yes" }), tool_call("dangerous"))

      expect([refused.is_error, reached]).to eq([true, []])
    end

    it "is held to the ruling it answers, so a deny is never read as an approval" do
      deny = Lain::Approval::Escalation::Ruling.deny(rung: "surfaces", because: "a human said no", said: "not now")
      allow = Lain::Approval::Escalation::Ruling.allow(rung: "surfaces", because: "a human said yes")

      refused, = through(described_class.new(policy: ->(_e, _c) { deny }), tool_call("dangerous"))
      _, reached = through(described_class.new(policy: ->(_e, _c) { allow }), tool_call("dangerous"))

      expect(refused).to eq(Lain::Tool::Result.error('approval denied for tool "dangerous": not now'))
      expect(reached).to eq([tool_call("dangerous")])
    end

    it "refuses a call a bare asking rung's queue denied" do
      queue = Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: StringIO.new), timeout: 1)
      gate = described_class.new(policy: Lain::Approval::Escalation::Surfaces.new(queue))
      outcome = nil
      Sync do |task|
        asked = task.async { outcome = through(gate, tool_call("dangerous")) }
        task.with_timeout(1) { queue.dequeue }.deny(surface: "tty", authority: :human)
        task.with_timeout(1) { asked.wait }
      end

      expect(outcome.first.is_error).to be(true)
      expect(outcome.last).to be_empty
    end
  end

  # A human at the [y/N] prompt answers a parked call with one typed line.
  describe "a human's answer typed at the prompt" do
    let(:queue) { Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: StringIO.new), timeout: 1) }
    let(:gate) { described_class.new(policy: Lain::Approval::Escalation::Surfaces.new(queue)) }

    def answered(line)
      terminal = Lain::Frontend::ApprovalPolicy.new(output: StringIO.new, reader: ->(_prompt) { "#{line}\n" })
      Sync do |task|
        asked = task.async { through(gate, tool_call("dangerous")) }
        terminal.decide(task.with_timeout(1) { queue.dequeue })
        task.with_timeout(1) { asked.wait }
      end
    end

    # Scenario: a reasoned deny reaches the agent
    it "tells the agent a reasoned deny in the human's words" do
      result, reached = answered("n use lain epic status")

      expect(result).to eq(Lain::Tool::Result.error('approval denied for tool "dangerous": use lain epic status'))
      expect(reached).to be_empty
    end

    # Scenario: a blank answer still denies
    it "denies on an empty line" do
      result, reached = answered("")

      expect(result).to eq(Lain::Tool::Result.error('approval denied for tool "dangerous"'))
      expect(reached).to be_empty
    end

    # Scenario: a hold postpones the call
    it "tells the agent a hold postponed the call, in the human's words, and that it waits for a human" do
      result, reached = answered("hold after lunch")

      expect(result).to eq(Lain::Tool::Result.error('refused tool "dangerous": postponed by the human: after lunch; ' \
                                                    "the call waits for a human, so do not send it again: " \
                                                    "do other work, or tell the user you are waiting for their answer"))
      expect([result.ends_turn, reached]).to eq([false, []])
    end

    it "parks the same call again after a postpone, rather than refusing it unasked" do
      answered("hold after lunch")
      again, = answered("y")

      expect(again).to eq(Lain::Tool::Result.ok("downstream ran"))
    end
  end

  describe "the two fixed policies" do
    it "answer a ruling themselves, so neither is adapted" do
      [described_class::ApproveAll.new, described_class::DenyAll.new].each do |policy|
        expect(described_class.new(policy:).instance_variable_get(:@policy)).to be(policy)
      end
    end

    it "answer rulings that are not final" do
      effect = tool_call("dangerous")

      expect(described_class::ApproveAll.new.rule(effect, nil)).to be_allow
      expect(described_class::DenyAll.new.rule(effect, nil)).to be_deny
      expect(described_class::DenyAll.new.rule(effect, nil)).not_to be_final
    end
  end

  describe "an explicit Effect::Approval wrapper" do
    it "is gated regardless of the wrapped tool's own tier" do
      wrapped = Lain::Effect::Approval.new(effect: tool_call("safe"))

      expect(through(described_class.new(policy: described_class::DenyAll.new), wrapped).first)
        .to have_attributes(is_error: true, content: /denied/)
    end

    it "sends the call it wraps downstream once approved" do
      wrapped = Lain::Effect::Approval.new(effect: tool_call("safe", { text: "unwrapped" }))

      _, reached = through(described_class.new(policy: described_class::ApproveAll.new), wrapped)

      expect(reached).to eq([tool_call("safe", { text: "unwrapped" })])
    end
  end

  describe "a name the toolset does not hold" do
    it "is not gated, and passes downstream for the interpreter to refuse by name" do
      policy = spy

      _, reached = through(described_class.new(policy:), tool_call("ghost"))

      expect(policy.asked).to be_empty
      expect(reached).to eq([tool_call("ghost")])
    end
  end

  describe "one tool, by construction" do
    # The regression this guards: a gate holding its own Toolset could decide
    # tier against a different map than the interpreter runs from, running a
    # tier-3 call ungated. The gate reads the tier off the tool the env
    # carries -- the very object the interpreter will run.
    it "reads the tier off the tool it is handed, not off the name" do
      policy = spy

      through(described_class.new(policy:), tool_call("safe"), tool: dangerous)

      expect(policy.asked).to eq([tool_call("safe")])
    end

    it "does not accept a toolset of its own to diverge from" do
      expect { described_class.new(toolset: Lain::Toolset.new([safe])) }.to raise_error(ArgumentError)
    end
  end

  # ---- the path boundary, decided at the gate rather than in a tool ----------
  #
  # The whole point of putting it HERE is that no tool changes: `read_file`
  # still declares itself tier 1, and what makes one call reach a human is the
  # PATH it names. Pre-read, and content is deliberately not judged here.
  describe "a sensitive path on an otherwise ungated tool" do
    let(:shipped) { Lain::Toolset.new([Lain::Tools::ReadFile.new, Lain::Tools::Bash.new]) }
    let(:sensitivity) do
      Lain::Sensitivity::Policy.new(
        sensitivity: Lain::Sensitivity.new(home: "/home/tester", cwd: "/home/tester/project")
      )
    end

    def asks?(effect, sensitivity:)
      policy = spy
      through(described_class.new(policy:, sensitivity:), effect, tool: held(effect.name, shipped))
      policy.asked.any?
    end

    it "makes a gated path require approval, though the tool declares none" do
      expect(shipped.fetch("read_file").requires_approval?).to be(false)
      expect(asks?(tool_call("read_file", { "path" => ".env" }), sensitivity:)).to be(true)
    end

    # The policy is really consulted, not merely held: a denial must come back
    # as an is_error Result rather than reaching the reader.
    it "sends the gated path through the approval policy, and a denial withholds the read" do
      gate = described_class.new(policy: described_class::DenyAll.new, sensitivity:)

      result, reached = through(gate, tool_call("read_file", { "path" => ".env" }), tool: shipped.fetch("read_file"))

      expect(result).to have_attributes(is_error: true, content: /denied/)
      expect(reached).to be_empty
    end

    # `/mode plan` started in a subdirectory runs in a spike that mirrors it,
    # so directory names count from the checkout, not from the cwd below it.
    it "gates a file under a secret-named directory of the checkout, from a cwd below it", :seam do
      Dir.mktmpdir("lain-gate-checkout") do |dir|
        base = File.realpath(dir)
        root = File.join(base, "app")
        checkout = File.join(base, "spikes", "w1")
        FileUtils.mkdir_p([root, File.join(checkout, "sub"), File.join(checkout, "secrets")])
        File.write(File.join(checkout, "secrets", "prod.yml"), "hunter2\n")
        File.write(File.join(checkout, "README"), "plain\n")
        classifier = Lain::Sensitivity.new(home: "/home/tester", cwd: root, root:)
        guarded = Lain::Sensitivity::Policy.new(sensitivity: classifier)
        worker_env = Lain::WorkerEnv.new(cwd: File.join(checkout, "sub"), env: {}, checkout:)
        context = Lain::Session.new(worker_env:)
        asked = lambda do |path|
          approval = spy
          gate = described_class.new(policy: approval, sensitivity: guarded)
          through(gate, tool_call("read_file", { "path" => path }), tool: shipped.fetch("read_file"), context:)
          approval.asked.any?
        end

        paths = ["#{checkout}/secrets/prod.yml", "../secrets/prod.yml", "../README"]

        expect(paths.map(&asked)).to eq([true, true, false])
      end
    end

    describe "saying which path rule parked the call" do
      def noted_for(effect, context: nil, sensitivity: self.sensitivity)
        policy = spy
        through(described_class.new(policy:, sensitivity:), effect, tool: held(effect.name, shipped), context:)
        policy.contexts.first.parked_because
      end

      it "names a credential-shaped name" do
        expect(noted_for(tool_call("read_file", { "path" => ".env.local" }))).to eq(["a credential-shaped name"])
      end

      it "names a path outside the project" do
        confined = sensitivity.confined(Lain::Sensitivity::Bounds.of(writes: ["/home/tester/project"]))

        expect(noted_for(tool_call("read_file", { "path" => "/opt/x" }), sensitivity: confined).join)
          .to include("outside the project")
      end

      it "keeps the notes of a context that already has some" do
        inner = Lain::Approval::Escalation::Noted.new(Lain::Session.new, "earlier")

        expect(noted_for(tool_call("read_file", { "path" => ".env.local" }), context: inner))
          .to eq(["earlier", "a credential-shaped name"])
      end

      it "reaches the parked Pending and its awaiting_human record", :seam do
        journal = StringIO.new
        queue = Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: journal), timeout: 0.05)
        gate = described_class.new(policy: asking_ladder(queue), sensitivity:)

        result, = Sync do
          through(gate, tool_call("read_file", { "path" => ".env.local" }), tool: shipped.fetch("read_file"))
        end

        expect(result).to have_attributes(is_error: true)
        expect(journal.string).to include("awaiting_human").and include("a credential-shaped name")
      end

      it "adds nothing for a tier-gated call that names no gated path" do
        policy = spy
        through(described_class.new(policy:, sensitivity:), tool_call("bash", { "command" => "ls" }),
                tool: held("bash", shipped))

        expect(policy.contexts.first.respond_to?(:parked_because) && policy.contexts.first.parked_because).to be_falsey
      end
    end

    it "leaves an ordinary path to pass downstream untouched" do
      expect(asks?(tool_call("read_file", { "path" => "README.md" }), sensitivity:)).to be(false)
    end

    # `||`, not a replacement: the tier axis still decides on its own, so a
    # policy that gates nothing cannot ungate a tool that declares itself tier 3.
    it "keeps an already-gated tool gated, whatever the sensitivity policy says" do
      effect = tool_call("bash", { "command" => "ls", "cwd" => "README.md" })

      expect(asks?(effect, sensitivity:)).to be(true)
      expect(asks?(effect, sensitivity: Lain::Sensitivity::Policy::Null.instance)).to be(true)
    end

    # A name the toolset does not hold passes so the interpreter reports it,
    # rather than being gated on the strength of a path in an input nothing
    # will ever read. `read_file` IS in the path table, which is the case that
    # makes the difference.
    it "does not ask about a tool the toolset does not hold, sensitive path or not" do
      bare = Lain::Toolset.new([Lain::Tools::Bash.new])
      effect = tool_call("read_file", { "path" => ".env" })
      policy = spy

      through(described_class.new(policy:, sensitivity:), effect, tool: held("read_file", bare))

      expect(policy.asked).to be_empty
    end
  end

  # The Null default, stated over the WHOLE shipped registry rather than one
  # sample: "byte-identically to today" is a claim about every tool, and the
  # partition below is what a policy that quietly gated everything would break.
  describe "the default sensitivity policy" do
    let(:shipped) { Lain::Toolset.new(ToolRegistry.names.map { |name| ToolRegistry.build(name) }) }

    it "is the Null policy, which gates nothing" do
      expect(described_class.new.instance_variable_get(:@sensitivity)).to be(Lain::Sensitivity::Policy::Null.instance)
    end

    # `.env` in every path-ish field the tool declares, so a Null that gated
    # anything would land in this partition rather than passing unnoticed.
    it "gates exactly bash when every shipped tool is offered" do
      gated = ToolRegistry.names.select do |name|
        policy = spy
        through(described_class.new(policy:), tool_call(name, { "path" => ".env", "cwd" => ".env" }),
                tool: shipped.fetch(name))
        policy.asked.any?
      end

      expect(gated).to match_array(%w[bash])
    end
  end

  # Checkout scope gates no write by its location, so a write or a command
  # landing outside the project root is the one write the gate asks about for
  # where it lands rather than for what it names.
  describe "a write that lands outside the project root" do
    around do |example|
      Dir.mktmpdir("lain-gate-outside") do |dir|
        @base = File.realpath(dir)
        FileUtils.mkdir_p(%w[home/notes project/lib elsewhere spikes/w1].map { File.join(@base, _1) })
        example.run
      end
    end

    let(:shipped) { Lain::Toolset.new(ToolRegistry.names.map { |name| ToolRegistry.build(name) }) }
    let(:home) { File.join(@base, "home") }
    let(:root) { File.join(@base, "project") }
    let(:elsewhere) { File.join(@base, "elsewhere") }
    let(:rooted) do
      rules = Lain::Sensitivity::Rules.new(related: ["~/notes"])
      Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home:, cwd: root, root:, rules:), home:, root:)
    end
    let(:in_project) { Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: {})) }

    def write(path) = tool_call("write_file", { "path" => path, "content" => "x\n" })
    def runs(command) = tool_call("bash", { "command" => command })

    def asked(effect, sensitivity: rooted, context: in_project)
      policy = spy
      through(described_class.new(policy:, sensitivity:), effect, tool: held(effect.name, shipped), context:)
      policy
    end

    def notes(effect, **)
      context = asked(effect, **).contexts.first
      context.respond_to?(:parked_because) ? context.parked_because : []
    end

    it "asks about a write_file or an edit_file outside the root, noting it is outside the project" do
      edit = tool_call("edit_file", { "path" => File.join(elsewhere, "a.rb"), "old" => "a", "new" => "b" })

      expect([write(File.join(elsewhere, "src", "main.rs")), edit].map { notes(_1) })
        .to all(eq([Lain::Sensitivity::Policy::OUTSIDE_PROJECT.explanation]))
    end

    it "asks about a write through a link inside the root that lands outside it" do
      File.symlink(elsewhere, File.join(root, "out"))

      expect(asked(write("out/a.rb")).asked).not_to be_empty
    end

    it "notes a command that writes outside the root, changes directory out of it, or runs there" do
      calls = [runs("echo x > #{elsewhere}/out.txt"), runs("cd #{elsewhere} && make"),
               tool_call("bash", { "command" => "make", "cwd" => elsewhere })]

      expect(calls.map { notes(_1) })
        .to all(eq([Lain::Sensitivity::Policy::OUTSIDE_PROJECT.explanation]))
    end

    it "adds nothing for a command that writes inside the root or to a stream" do
      calls = [runs("echo x > lib/out.txt"), runs("echo x >/dev/stderr"), runs("cat #{elsewhere}/a.md")]

      expect(calls.map { notes(_1) }).to all(be_empty)
    end

    it "leaves a new file inside the root, one in a related directory and an outside read unasked" do
      calls = [write("lib/new/deep.rb"), write(File.join(root, "b.rb")), write(File.join(home, "notes", "n.md")),
               tool_call("read_file", { "path" => File.join(elsewhere, "a.md") })]

      expect(calls.map { asked(_1).asked }).to all(be_empty)
    end

    it "holds a leased checkout as the root, so a write there is not outside" do
      checkout = File.join(@base, "spikes", "w1")
      leased = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: checkout, env: {}, checkout:))

      expect(asked(write(File.join(checkout, "a.rb")), context: leased).asked).to be_empty
      expect(asked(write(File.join(elsewhere, "a.rb")), context: leased).asked).not_to be_empty
    end

    it "asks about a leased worker's write into the project root, which its lease does not lend it" do
      checkout = File.join(@base, "spikes", "w1")
      leased = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: checkout, env: {}, checkout:))

      expect(asked(write(File.join(root, "b.rb")), context: leased).asked).not_to be_empty
    end

    # A read root widens what is read without asking, never where a write may land.
    it "notes a write into a read root as outside the project, and leaves a read there unasked" do
      reading = Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home:, cwd: root, root:), home:,
                                              root:, read_roots: [elsewhere])
      writes = [write(File.join(elsewhere, "epic.md")), runs("echo x >> #{elsewhere}/epic.md"),
                runs("sed -i s/a/b/ #{elsewhere}/epic.md"), runs("rm #{elsewhere}/a.md"),
                runs("cp /tmp/x #{elsewhere}/a.md")]

      expect(writes.map { notes(_1, sensitivity: reading) })
        .to all(eq([Lain::Sensitivity::Policy::OUTSIDE_PROJECT.explanation]))
      expect(asked(tool_call("read_file", { "path" => File.join(elsewhere, "a.md") }), sensitivity: reading).asked)
        .to be_empty
    end

    it "asks nothing of a policy that holds no project root" do
      rootless = Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home:, cwd: root))

      expect([rootless, Lain::Sensitivity::Policy::Null.instance]
               .map { asked(write(File.join(elsewhere, "a.rb")), sensitivity: _1).asked }).to all(be_empty)
    end
  end

  # The board's own policy, so what parks here is what parks in a chat.
  describe "a write to a file that runs later", :seam do
    around do |example|
      Dir.mktmpdir("lain-gate-run-later") do |dir|
        @base = File.realpath(dir)
        FileUtils.mkdir_p(%w[home project/.github/workflows project/lib].map { File.join(@base, _1) })
        example.run
      end
    end

    let(:root) { File.join(@base, "project") }
    let(:shipped) { Lain::Toolset.new(%w[write_file edit_file read_file grep].map { ToolRegistry.build(_1) }) }
    let(:chronicle) do
      instance_double(Lain::CLI::Chronicle, record_journal: Lain::Journal.new(io: StringIO.new))
    end
    let(:board) do
      project = Lain::Project.new(root:, cwd: root, kind: :project, detected_by: :flag)
      Lain::CLI::Wiring::BoardBuild.for(
        human: Lain::CLI::Human.new(kind: :terminal), chronicle:, options: {}, model: "m",
        toolset: shipped, project:, paths: Lain::Paths.new(env: { "HOME" => File.join(@base, "home") }),
        judge: Lain::CLI::Switchboard::DEFERRING
      )
    end
    let(:session) { Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: root, env: {})) }
    let(:runs_later) { Lain::Sensitivity::Verdict::EXPLANATIONS.fetch(:runs_later) }

    def write(path) = tool_call("write_file", { "path" => path, "content" => "x\n" })
    def edit(path) = tool_call("edit_file", { "path" => path, "old_string" => "a", "new_string" => "b" })

    def parked(effect)
      journal = StringIO.new
      queue = Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: journal), timeout: 0.05)
      gate = described_class.new(policy: asking_ladder(queue), sensitivity: board.sensitivity)
      _, reached = Sync { through(gate, effect, tool: shipped.fetch(effect.name), context: session) }
      [journal_records(journal, "awaiting_human").size, reached.size]
    end

    def notes(effect)
      policy = spy
      through(described_class.new(policy:, sensitivity: board.sensitivity), effect, tool: shipped.fetch(effect.name),
                                                                                    context: session)
      policy.contexts.flat_map { _1.respond_to?(:parked_because) ? _1.parked_because : [] }
    end

    %w[mise.toml .pre-commit-config.yaml .githooks/pre-commit .github/workflows/ci.yml].each do |path|
      it "parks a write_file or an edit_file of #{path}, saying it runs later" do
        expect([write(path), edit(path)].map { parked(_1) }).to all(eq([1, 0]))
        expect([write(path), edit(path)].map { notes(_1) }).to all(eq([runs_later]))
      end
    end

    it "leaves an ordinary write to pass downstream" do
      expect(parked(write("lib/foo.rb"))).to eq([0, 1])
    end

    it "leaves a read and a search of the same file to pass downstream" do
      calls = [tool_call("read_file", { "path" => "mise.toml" }),
               tool_call("grep", { "path" => "mise.toml", "pattern" => "x" })]

      expect(calls.map { parked(_1) }).to all(eq([0, 1]))
    end

    it "says it runs later of a link that lands on such a file" do
      File.write(File.join(root, "mise.toml"), "x\n")
      File.symlink("mise.toml", File.join(root, "notes.txt"))

      expect(notes(write("notes.txt"))).to eq([runs_later])
    end

    it "parks a write to the top of the repository the project sits in, and to that repository's hooks" do
      FileUtils.mkdir_p([File.join(@base, ".git")])
      paths = ["../mise.toml", "../.git/hooks/pre-commit", "../.git/config.worktree"]

      expect(paths.map { parked(write(_1)) }).to all(eq([1, 0]))
      expect(paths.map { notes(write(_1)) }).to all(eq([runs_later]))
    end

    it "keeps the stricter reason of a path already gated" do
      expect([write(".envrc"), write(".git/config")].map { notes(_1) }).to all(eq(["a credential-shaped name"]))
    end
  end

  # The panel's probes, kept at the gate because the gate is where a user meets
  # this boundary. Two of them arrived asserting a defect and are inverted here
  # to guard the fix.
  describe "what the gate asks the classifier, and what hostile input does to it" do
    let(:home) { "/home/tester" }
    let(:classifier) { Lain::Sensitivity.new(home:, cwd: "/home/tester/project") }
    let(:path_policy) { Lain::Sensitivity::Policy.new(sensitivity: classifier) }
    let(:toolset) { Lain::Toolset.new([Lain::Tools::ReadFile.new, Lain::Tools::Bash.new, Lain::Tools::Glob.new]) }

    def reads(path) = tool_call("read_file", { "path" => path })

    def asks?(effect)
      policy = spy
      through(described_class.new(policy:, sensitivity: path_policy), effect)
      policy.asked.any?
    end

    # The `!ordinary?` decision, stated first as the classifier's own API so the
    # trap is visible rather than described: three levels, and `gated?` is TRUE
    # for exactly one of them. A policy asking `gated?` would ungate the DENIED
    # class -- the most sensitive there is -- and would pass every other example
    # in this file.
    it "sees a denied path answer gated? == false, which is why the policy asks !ordinary?" do
      expect(classifier.classify("#{home}/.ssh/id_rsa"))
        .to have_attributes(denied?: true, gated?: false, ordinary?: false)
      expect(classifier.classify("#{home}/Downloads/x"))
        .to have_attributes(denied?: false, gated?: true, ordinary?: false)
      expect(classifier.classify("README.md")).to have_attributes(ordinary?: true)
    end

    it "gates a denied path at the gate, not only a gated one" do
      expect(asks?(reads("#{home}/.ssh/id_rsa"))).to be(true)
      expect(asks?(reads("#{home}/Downloads/x"))).to be(true)
      expect(asks?(reads("README.md"))).to be(false)
    end

    # Every shape below is one a provider payload really can carry, because the
    # gate runs BEFORE {Tool::Input} validation. A raise here fails a turn, and
    # the repair it invites -- a rescue answering false -- is this boundary
    # failing open, so "does not raise" is a security property and not tidiness.
    hostile = {
      "a nil path" => ["read_file", { "path" => nil }],
      "an empty-string path" => ["read_file", { "path" => "" }],
      "an Integer path" => ["read_file", { "path" => 42 }],
      "an Array path" => ["read_file", { "path" => [".env", "b"] }],
      "a Hash path" => ["read_file", { "path" => { "a" => 1 } }],
      "a wholly empty input" => ["read_file", {}],
      "a bash with no cwd" => ["bash", { "command" => "ls" }],
      "a bash with a nil cwd" => ["bash", { "command" => "ls", "cwd" => nil }],
      "a NUL byte in the path" => ["read_file", { "path" => "note\0.md" }],
      "a UTF-16 path" => ["read_file", { "path" => ".env".encode("UTF-16LE") }],
      "an invalid-encoding path" => ["read_file", { "path" => (+"\xff\xfe.env").force_encoding("UTF-8") }],
      "a tool the toolset does not hold" => ["ghost", { "path" => ".env" }],
      "a tool the TABLE does not hold" => ["todo_write", { "path" => ".env" }],
      "an absurdly deep path" => ["read_file", { "path" => "../" * 4096 }],
      # `Effect::ToolCall` does not constrain `input`, so an Array once reached
      # `Array#[]("path")` and a nil reached `nil["path"]`.
      "a bare Array input" => ["read_file", [1, 2]],
      "a nil input" => ["read_file", nil],
      "a raw JSON String input" => ["read_file", '{"path":".env"}']
    }

    hostile.each do |label, (name, input)|
      it "does not raise on #{label}" do
        expect { asks?(tool_call(name, input)) }.not_to raise_error
      end
    end

    # Not merely "does not raise": unreadable bytes are hostile data, and this
    # boundary has to fail CLOSED on them.
    it "gates rather than waves through a path nothing can classify" do
      expect(asks?(reads("note\0.md"))).to be(true)
      expect(asks?(reads(".env".encode("UTF-16LE")))).to be(true)
    end

    # The fail-open the panel demonstrated end to end, inverted. {Tool::Input}
    # COERCES, so a gate that declined a Pathname let ReadFile read the file,
    # and `TOKEN=shhh` came back with no approval asked -- while the same path
    # spelled as a String was refused. Driven through the real runner because
    # the leak was the RESULT, not the predicate.
    it "refuses a Pathname read, as it already refused the same path as a String", :seam do
      dir = Dir.mktmpdir
      path = File.join(dir, ".env")
      File.write(path, "TOKEN=shhh")
      gate = described_class.new(
        policy: described_class::DenyAll.new,
        sensitivity: Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home:, cwd: dir))
      )
      readers = Lain::Toolset.new([Lain::Tools::ReadFile.new])

      expect(asks?(reads(Pathname.new(path)))).to be(true)
      expect(through(gate, reads(Pathname.new(path)), tool: readers.fetch("read_file")).first.content)
        .to include("approval denied")
      expect(dispatch_call("read_file", { "path" => path }, toolset: readers, layers: [gate],
                                                            context: Lain::Session.new).content)
        .to include("approval denied")
    ensure
      FileUtils.remove_entry(dir)
    end
  end

  describe "what the policy receives" do
    it "is the ToolCall itself, not the Approval wrapper, and the env's context" do
      policy = spy(verdict: true)

      through(described_class.new(policy:), Lain::Effect::Approval.new(effect: tool_call("safe")),
              context: "some context")

      expect(policy.asked).to eq([tool_call("safe")])
      expect(policy.contexts).to eq(["some context"])
    end
  end

  # The gate approves the tool the runner resolved and the input it was shown,
  # so its guarantee is positional: a layer after it could rewrite what it
  # approved. Every tool stack an agent runs is checked against that here,
  # before any tool is dispatched through it.
  describe ".closes!" do
    let(:tail) { [Lain::Middleware::Sensitivity.new, described_class.new] }

    def stack(*layers) = Lain::Middleware::Stack.new(layers)

    it "answers the very stack when the path refusal and then the gate end it" do
      closed = stack(Lain::Middleware::RefuseSecretWrites.new, *tail)

      expect(described_class.closes!(closed)).to be(closed)
    end

    it "refuses a stack with no gate at all, naming what it must end in" do
      expect { described_class.closes!(stack) }
        .to raise_error(described_class::Unclosed, /must end in the path refusal and then the gate.*\[\]/)
    end

    it "refuses a stack with a layer after the gate" do
      expect { described_class.closes!(stack(*tail, Lain::Middleware::RefuseSecretWrites.new)) }
        .to raise_error(described_class::Unclosed, /RefuseSecretWrites\]/)
    end

    # A denied path is not approvable, so its refusal has to be asked before
    # the gate that asks a human; a gate with anything else just ahead of it
    # lets a denied path reach the queue.
    it "refuses a gate the path refusal does not immediately precede" do
      expect { described_class.closes!(stack(described_class.new)) }
        .to raise_error(described_class::Unclosed)
      expect { described_class.closes!(stack(tail.first, Lain::Middleware::RefuseSecretWrites.new, tail.last)) }
        .to raise_error(described_class::Unclosed)
    end
  end
end
