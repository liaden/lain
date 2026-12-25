# frozen_string_literal: true

require "tmpdir"

# A stand-in role-spawn seam: the exe hands `.build` a real Skill::RoleSpawn
# wired from the session's provider/toolset/parent; a spec injects this fake so
# `.build` is exercised without the exe. It records the tuple and answers with a
# canned Tool::Result.
class ReplMiddlewareStubRoleSpawn
  attr_reader :calls

  def initialize
    @calls = []
  end

  # Mirrors {Lain::Skill::RoleSpawn#call}, whose `model:` carries a skill's
  # declared model to the spawn -- defaulted here so a caller that names none
  # reads the same as one that cannot.
  def call(role, context, prompt, model: Lain::Tools::Subagent::ModelChoice::Null, **)
    @calls << [role, context, prompt, model]
    Lain::Tool::Result.ok("child said hi")
  end
end

RSpec.describe Lain::CLI::ReplMiddleware do
  # A project tree with one user skill under `.lain/skills`, the convention
  # Catalog.load overlays onto the (empty) shipped tree. No front-matter, so the
  # scaffold needs no hole-default fixtures to render.
  def with_project(&block)
    Dir.mktmpdir do |root|
      write(File.join(root, ".lain", "skills", "greet", "skill.md"), "# Greet\nSay hello.\n")
      yield(root)
    end
  end

  def write(path, body)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, body)
  end

  # The session's one library, which every caller now hands over: `root:` came
  # off this module entirely, because it was only ever here to feed the
  # from-disk defaults -- and a from-disk default is the second read the whole
  # threading exists to remove.
  def library_for(root) = Lain::Skill::Library.load(root:)

  # The four critique keywords, over nothing held: a line never reaches them
  # unless a review round is open, which only the example that opens one does.
  def critique_seams(outbox: Struct.new(:open?).new(false), checkouts: nil, journal: [])
    { outbox:, journal:, checkouts: checkouts || Object.new,
      window: Lain::CLI::Backend::WindowBook::Served.new(model: "critic-model", window_tokens: 32_768) }
  end

  describe "a tool middleware that raises" do
    let(:raising) { Class.new(Lain::Middleware::Base) { def call(_env) = raise("boom") } }
    let(:tty) { instance_double(Lain::Frontend::TTY, render_error: nil, announce: nil) }
    let(:chronicle) { instance_double(Lain::CLI::Chronicle::Null, catch_up: nil, interrupted: nil) }

    it "ends the ask as a refusal naming the member, journaled as middleware" do
      stub_const("SpecRaisingToolMember", raising)
      agent = Lain::Agent.new(
        provider: CoreGraph.provider(tool_response(["tu_1", "echo", { "text" => "a" }])),
        toolset: CoreGraph.toolset([EchoTool.new]), context: CoreGraph.context,
        instrumentation: Lain::Agent::Instrumentation.new(
          tool_middleware: Lain::Middleware::Stack.new([SpecRaisingToolMember.new])
        )
      )
      ask = Lain::CLI::Repl::Ask.new(agent:, tty:, chronicle:)

      expect(ask.attempt("go")).to be_a(Lain::Middleware::MemberFailed)
      expect(ask.settle(ask.attempt("go"))).to be_nil
      expect(tty).to have_received(:render_error).with(/SpecRaisingToolMember/)
      expect(chronicle).to have_received(:interrupted).with(hash_including(reason: :middleware))
    end
  end

  describe ".build" do
    it "returns a Middleware::Stack carrying a SkillDispatch" do
      with_project do |root|
        stack = described_class.build(library: library_for(root), role_spawn: ReplMiddlewareStubRoleSpawn.new,
                                      **critique_seams)

        expect(stack).to be_a(Lain::Middleware::Stack)
        expect(stack.to_a).to include(an_instance_of(Lain::Middleware::SkillDispatch))
      end
    end

    it "expands an in-line invocation through the stack" do
      with_project do |root|
        stack = described_class.build(library: library_for(root), role_spawn: ReplMiddlewareStubRoleSpawn.new,
                                      **critique_seams)

        seen = nil
        stack.call({ text: "/greet warmly", agent: instance_double(Lain::Agent, :command= => nil) }) do |env|
          seen = env
          env.merge(response: "ran")
        end

        expect(seen.fetch(:text)).to eq("# Greet\nSay hello.\n\n\nwarmly")
      end
    end

    it "reports an unknown skill without spending a downstream turn" do
      with_project do |root|
        stack = described_class.build(library: library_for(root), role_spawn: ReplMiddlewareStubRoleSpawn.new,
                                      **critique_seams)

        ran = false
        result = stack.call({ text: "/nope", agent: :the_agent }) do |env|
          ran = true
          env.merge(response: "ran")
        end

        expect(ran).to be(false)
        expect(result.fetch(:response).text).to include("unknown skill", "nope")
      end
    end

    # The catalog and the slots used to be injected separately; they are one
    # library now, so dispatch, /help, Backend#context and Tools::RunSkill read
    # one object rather than four reads of the same tree.
    it "dispatches and renders through the INJECTED library, reading no disk of its own" do
      with_project do |root|
        library = library_for(root)
        stack = described_class.build(library:, role_spawn: ReplMiddlewareStubRoleSpawn.new, **critique_seams)
        dispatch = stack.to_a.first

        expect(dispatch.instance_variable_get(:@catalog)).to be(library.catalog)
        renderer = dispatch.instance_variable_get(:@renderer)
        expect(renderer.instance_variable_get(:@catalog)).to be(library.catalog)
        expect(renderer.instance_variable_get(:@slots)).to be(library.slots)
      end
    end

    # The keyword is required, not defaulted, for the reason Command::Surface's
    # is: a forgotten library must be a loud ArgumentError, never a quiet second
    # read of the tree far from the bug.
    it "refuses to build without one" do
      expect { described_class.build(role_spawn: ReplMiddlewareStubRoleSpawn.new, **critique_seams) }
        .to raise_error(ArgumentError, /library/)
    end

    it "threads the role-spawn seam through so a role-bound line reaches it" do
      with_project do |root|
        fake = ReplMiddlewareStubRoleSpawn.new
        stack = described_class.build(library: library_for(root), role_spawn: fake, **critique_seams)

        result = stack.call({ text: "@researcher/greet warmly", agent: :the_agent }) do |env|
          env.merge(response: "ran")
        end

        # The fourth member is the seam's `model:`: a role-bound line whose skill
        # declares none reaches the spawn as the Null choice, not as nil.
        expect(fake.calls)
          .to eq([["researcher", :inherit, "# Greet\nSay hello.\n\n\nwarmly",
                   Lain::Tools::Subagent::ModelChoice::Null]])
        expect(result.fetch(:response).text).to eq("child said hi")
      end
    end

    # The window is required for the reason the library is: a defaulted book is
    # a guessed window, and a critique sized to a guess is the over-window
    # request this keyword exists to stop.
    it "refuses to build without the window a critique is sized against" do
      with_project do |root|
        expect do
          described_class.build(library: library_for(root), role_spawn: ReplMiddlewareStubRoleSpawn.new,
                                **critique_seams.except(:window))
        end.to raise_error(ArgumentError, /window/)
      end
    end

    it "refuses to build without the outbox a held round is read from" do
      with_project do |root|
        expect do
          described_class.build(library: library_for(root), role_spawn: ReplMiddlewareStubRoleSpawn.new,
                                **critique_seams.except(:outbox))
        end.to raise_error(ArgumentError, /outbox/)
      end
    end

    it "hands the skill dispatch the outbox, window, checkouts and journal it was given" do
      with_project do |root|
        seams = critique_seams
        library = library_for(root)
        dispatch = described_class.build(library:, role_spawn: ReplMiddlewareStubRoleSpawn.new, **seams).to_a.last

        expect(dispatch.instance_variable_get(:@outbox)).to be(seams[:outbox])
        expect(dispatch.instance_variable_get(:@critique))
          .to include(window: seams[:window], checkouts: seams[:checkouts], journal: seams[:journal],
                      slots: library.slots)
      end
    end
  end
end
