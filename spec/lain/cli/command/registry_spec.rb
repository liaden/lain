# frozen_string_literal: true

RSpec.describe Lain::CLI::Command::Registry do
  # A command is one message -- call(args, env) -- so a bare Struct satisfies
  # the whole duck. It records its call so dispatch's parse -> call handoff is
  # observable.
  let(:probe_class) do
    Struct.new(:name, :log) do
      def usage = "/#{name} -- probe"

      def call(args, env)
        log << [args, env]
        "probe ran"
      end
    end
  end
  let(:log) { [] }
  let(:probe) { probe_class.new("help", log) }
  let(:registry) { described_class.new([probe]) }
  let(:env) { build_command_env }

  describe "#dispatch" do
    it "runs a registered command with the parsed args and the shared env" do
      outcome = registry.dispatch("/help --all", env) { raise "fallthrough must not run" }

      expect(outcome).to eq("probe ran")
      expect(log).to eq([["--all", env]])
    end

    it "hands an argless invocation empty args, never nil" do
      registry.dispatch("/help", env) { raise "fallthrough must not run" }

      expect(log).to eq([["", env]])
    end

    it "falls through to the block for an unregistered /word -- SkillDispatch's turf" do
      expect(registry.dispatch("/nope", env) { :skill_dispatch }).to eq(:skill_dispatch)
      expect(log).to be_empty
    end

    it "falls through for plain prose" do
      expect(registry.dispatch("hello there", env) { :downstream }).to eq(:downstream)
    end

    it "falls through for a role-bound line even when the skill name is registered" do
      expect(registry.dispatch("@researcher/help go", env) { :downstream }).to eq(:downstream)
      expect(log).to be_empty
    end

    it "falls through for a path-shaped line, which is prose, not a typo" do
      expect(registry.dispatch("/etc/passwd was modified", env) { :downstream }).to eq(:downstream)
    end
  end

  describe "a command failing mid-call (panel fix 2)" do
    let(:failing_class) do
      Struct.new(:name, :error) do
        def usage = "/#{name} -- probe"

        def call(_args, _env) = raise(error)
      end
    end

    it "wraps a non-Lain raise into a loud ATTRIBUTED Lain::Error for the dispatch boundary to render" do
      registry.register(failing_class.new("boom", RuntimeError.new("kaboom")))

      expect { registry.dispatch("/boom", env) { raise "fallthrough must not run" } }
        .to raise_error(Lain::Error, "command /boom failed: kaboom")
    end

    it "lets a Lain::Error raise through unwrapped -- already loud, already renderable" do
      registry.register(failing_class.new("boom", Lain::Error.new("already loud")))

      expect { registry.dispatch("/boom", env) { raise "fallthrough must not run" } }
        .to raise_error(Lain::Error, "already loud")
    end

    it "never rescues the fallthrough path -- a middleware raise is the boundary's, untouched" do
      expect { registry.dispatch("not a command", env) { raise "downstream boom" } }
        .to raise_error(RuntimeError, "downstream boom")
    end
  end

  describe "#register" do
    it "returns self and lists commands in registration order" do
      quit = Lain::CLI::Command::Quit.new

      expect(registry.register(quit)).to be(registry)
      expect(registry.map(&:name)).to eq(%w[help quit])
    end

    it "refuses a second command claiming a registered name, loudly" do
      expect { registry.register(probe_class.new("help", [])) }
        .to raise_error(Lain::Error, /command "help" is already registered/)
    end
  end

  describe "#bind" do
    it "curries the one Wiring-assembled env, so the Repl dispatches with text alone" do
      bound = registry.bind(env)

      expect(bound).to be_frozen
      expect(bound.dispatch("/help now") { raise "fallthrough must not run" }).to eq("probe ran")
      expect(log).to eq([["now", env]])
    end

    it "still falls through for an unregistered word" do
      expect(registry.bind(env).dispatch("/nope") { :skill_dispatch }).to eq(:skill_dispatch)
    end

    it "answers whether the line serves replies, so the Repl asks the bound registry and not the raw one" do
      expect(registry.bind(env).serves_replies?("/help")).to be(false)
    end
  end

  # A command that opens its OWN `human> ` read ({Command::Inbox}) declares it,
  # so a reply prompt can detour into that drain for the set it is parked on
  # rather than run a second drain for whichever set is oldest.
  describe "#serves_replies?" do
    let(:draining) do
      Struct.new(:name) do
        def usage = "/#{name} -- probe"
        def call(_args, _env) = nil
        def serves_replies? = true
      end.new("inbox")
    end

    it "is false for a command that never says otherwise" do
      expect(registry.serves_replies?("/help")).to be(false)
    end

    it "is true for one that declares it" do
      expect(described_class.new([draining]).serves_replies?("/inbox")).to be(true)
    end

    it "is false for a line no command claims, so prose and skills are unaffected" do
      expect(registry.serves_replies?("hello there")).to be(false)
      expect(registry.serves_replies?("@researcher/help go")).to be(false)
    end

    # The declaration and the only command making it are pinned to each other:
    # `/inbox` is the whole reason this message exists, and a rename that lost
    # the declaration would put two readers back on one terminal in silence.
    it "is true for the shipped /inbox" do
      expect(described_class.new([Lain::CLI::Command::Inbox.new]).serves_replies?("/inbox")).to be(true)
    end
  end

  # The reply prompt cannot honour a Repl action, so it asks BEFORE calling.
  describe "#returns_action?" do
    let(:acting) do
      Struct.new(:name) do
        def usage = "/#{name} -- probe"
        def call(_args, _env) = :quit
        def returns_action?(_args) = true
      end.new("leave")
    end

    it "is false for a command that never says otherwise" do
      expect(registry.returns_action?("/help")).to be(false)
    end

    it "is true for one that declares it, and through a bound registry" do
      acting_registry = described_class.new([acting])

      expect(acting_registry.returns_action?("/leave")).to be(true)
      expect(acting_registry.bind(env).returns_action?("/leave")).to be(true)
    end

    it "asks the command with the arguments typed after its name" do
      asked = []
      probing = Struct.new(:name, :asked) do
        def usage = "/#{name} -- probe"
        def call(_args, _env) = nil
        def returns_action?(args) = asked.push(args) && args.include?("--now")
      end.new("probe", asked)
      probing_registry = described_class.new([probing])

      expect(probing_registry.returns_action?("/probe later")).to be(false)
      expect(probing_registry.returns_action?("/probe --now")).to be(true)
      expect(asked).to eq(["later", "--now"])
    end

    it "is false for prose and for a line no command claims" do
      expect(registry.returns_action?("hello")).to be(false)
      expect(registry.returns_action?("/nope")).to be(false)
    end

    # A command that forgets the declaration gets its side effects fired at a reply prompt
    # that then refuses its :quit.
    # Reads the call's source for a :quit literal, so an action returned through a constant from
    # another file or through a helper method is not seen.
    it "is declared by every shipped command that can return :quit" do
      shipped = Lain::CLI::Command.constants.map { |name| Lain::CLI::Command.const_get(name) }
                                  .grep(Class).select { |klass| klass.method_defined?(:call, false) }
      quitting = shipped.select do |klass|
        File.read(klass.instance_method(:call).source_location.first).match?(/:quit\b/)
      end

      expect(quitting).not_to be_empty
      expect(quitting.reject { |klass| klass.method_defined?(:returns_action?) }).to be_empty
    end

    it "is true for the shipped /quit and /clear" do
      shipped = described_class.new([Lain::CLI::Command::Quit.new, Lain::CLI::Command::Clear.new(pane: nil)])

      expect(shipped.returns_action?("/quit")).to be(true)
      expect(shipped.returns_action?("/clear")).to be(true)
    end
  end

  # A control command acts the moment it is typed, even while a run holds the
  # chat; every other line waits behind the run, and a control command with
  # nothing to act on is refused at once rather than held.
  describe "#disposition" do
    let(:declaring) do
      Struct.new(:name, :kind, :reason) do
        def usage = "/#{name} -- probe"
        def call(_args, _env) = nil
        def disposition = kind
        def refusal(_env) = reason
      end
    end
    let(:controls) { described_class.new([declaring.new("approve", :control, "nothing to approve"), probe]) }

    def disposed(registry, text, against = env) = registry.disposition(text, against).to_h

    it "holds prose, a skill, and a command that never says otherwise, each as typed" do
      expect(["/help", "hello there", "@researcher/help go"].map { disposed(controls, _1) })
        .to eq([{ kind: :hold, said: "/help" }, { kind: :hold, said: "hello there" },
                { kind: :hold, said: "@researcher/help go" }])
    end

    it "refuses a control command with nothing to act on, saying why against the env" do
      expect(disposed(controls, "/approve")).to eq(kind: :refuse, said: "nothing to approve")
    end

    it "answers control for a control command with something to act on" do
      acting = described_class.new([declaring.new("approve", :control, nil)])

      expect(disposed(acting, "/approve")).to eq(kind: :control, said: "/approve")
    end

    it "holds a command that declares itself held, even one that names a refusal" do
      held = described_class.new([declaring.new("approve", :hold, "never said")])

      expect(disposed(held, "/approve")).to eq(kind: :hold, said: "/approve")
    end

    it "answers through the bound registry, which holds the env" do
      expect(controls.bind(env).disposition("/approve").to_h).to eq(kind: :refuse, said: "nothing to approve")
    end

    # Read once: a call parking between two reads of the queue answered :refuse with nothing to say.
    it "reads the refusal once, so a call parking as the line is judged never leaves a refusal that says nothing" do
      parked = Lain::Approval::Parked::Queue::Pending.new(
        effect: Struct.new(:name, :input, :tool_use_id).new("bash", { "command" => "ls" }, "tu"),
        identity: Lain::Requester.main, clock: -> { 0.0 }
      )
      reads = 0
      approvals = Object.new
      approvals.define_singleton_method(:each) { (reads += 1) == 1 ? [].each : [parked].each }
      shipped = described_class.new([Lain::CLI::Command::Deny.new(prompt: nil)])
      bound = shipped.bind(build_command_env(approvals:))

      disposition = Lain::Frontend::Intake::Disposition.of("/deny x", notes: Lain::Frontend::UnplacedNotes,
                                                                      commands: bound)

      expect(disposition.to_h).to eq(kind: :refuse, said: "no pending approvals")
    end

    it "acts on /held, /inbox and /stop during a run" do
      shipped = described_class.new([Lain::CLI::Command::Held.new(rail: nil), Lain::CLI::Command::Inbox.new,
                                     Lain::CLI::Command::Stop.new])

      expect(["/held clear", "/inbox", "/stop"].map { disposed(shipped, _1)[:kind] }).to eq(%i[control control control])
    end

    it "refuses /approve and /deny with nothing parked, and acts on them with a call parked" do
      prompt = Lain::Frontend::ApprovalPolicy.new
      shipped = described_class.new([Lain::CLI::Command::Approve.new(prompt:), Lain::CLI::Command::Deny.new(prompt:)])
      effect = Struct.new(:name, :input, :tool_use_id).new("bash", { "command" => "ls" }, "tu")
      parked = Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.main, clock: -> { 0.0 })
      waiting = build_command_env(approvals: [parked])

      expect([%w[/approve /deny].map { disposed(shipped, _1)[:kind] },
              %w[/approve /deny].map { disposed(shipped, _1, waiting)[:kind] }])
        .to eq([%i[refuse refuse], %i[control control]])
    end

    it "is the one question a line's kind is asked: no shipped command defines perishable?" do
      commands = Lain::CLI::Command.constants.map { Lain::CLI::Command.const_get(_1) }.grep(Class)

      expect(commands.select { _1.method_defined?(:perishable?) }).to eq([])
    end
  end

  describe "the command interface" do
    it "is one message -- call(args, env) -- plus a name and a one-line usage" do
      help = Lain::CLI::Command::Help.new(registry:, catalog: Lain::Skill::Catalog.new({}))

      [help, Lain::CLI::Command::Quit.new].each do |command|
        expect(command.name).to be_a(String)
        expect(command.usage).to start_with("/#{command.name}")
        expect(command.method(:call).arity).to eq(2)
      end
    end

    it "/quit returns the Repl's wind-down action" do
      expect(Lain::CLI::Command::Quit.new.call("", env)).to eq(:quit)
    end
  end
end
