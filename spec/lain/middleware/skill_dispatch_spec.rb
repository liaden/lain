# frozen_string_literal: true

require "tmpdir"

# A fake role-spawn seam: it records the (role, context, prompt) tuple the
# dispatch hands it and returns a canned Tool::Result, so a role-bound line's
# ROUTING is asserted without a real subagent. `raises:` drives the unknown-role
# path -- the real seam raises Role::Catalog::Unknown BEFORE any spawn, and the
# dispatch lets that Lain::Error propagate exactly as Malformed.
class SkillDispatchFakeRoleSpawn
  attr_reader :calls, :models, :skills

  def initialize(answer: "the child's final answer", raises: nil)
    @answer = answer
    @raises = raises
    @calls = []
    @models = []
    @skills = []
  end

  # The model choice rides its own list rather than the tuple, so what a skill
  # declared is asserted without restating the routing every other example pins.
  def call(role, context, prompt, model: Lain::Tools::Subagent::ModelChoice::Null, skill: nil)
    @calls << [role, context, prompt]
    @models << model
    @skills << skill
    raise @raises if @raises

    Lain::Tool::Result.ok(@answer)
  end
end

# The role spawn a held-round critique reaches, recorded: the checkout each child
# was lent and the prompt it was handed. `seam` answers the child's context,
# which is where a critique reads the model it sizes against.
class SkillDispatchCritiqueSpawn
  Seam = Struct.new(:context_factory, :provider)

  def initialize = @calls = []

  attr_reader :calls

  def seam = Seam.new(-> { Lain::Context.new(model: "critic-model", max_tokens: 256) }, Lain::Provider::Mock.new)

  def within(worker_env)
    lambda_spawn = self
    Class.new do
      define_method(:call) do |role, mode, prompt, model: Lain::Tools::Subagent::ModelChoice::Null|
        lambda_spawn.calls << { cwd: worker_env.cwd, role:, mode:, prompt:, model: }
        Lain::Tool::Result.ok("critic findings")
      end
    end.new
  end

  # The line-level role-bound seam, which a critique never reaches.
  def call(*) = raise("a held-round critique spawned through the role-bound seam")
end

# A checkout that is only a directory name, recording the revision it was cut at.
class SkillDispatchCheckouts
  def initialize = @held = []

  attr_reader :held

  def hold(revision)
    @held << revision
    yield Lain::WorkerEnv.new(cwd: "/checkout/#{revision}", env: {})
  end
end

# The chat's held review, as the two messages the dispatch sends it. A duck and
# not the real outbox: which round a chat holds is `/review`'s business, and
# the real one is driven in `spec/lain/seams/critique_over_held_review_spec.rb`.
SkillDispatchRound = Struct.new(:held_changeset) do
  def open? = !held_changeset.nil?
end

RSpec.describe Lain::Middleware::SkillDispatch do
  # A throwaway project tree, the renderer_spec pattern: a "shipped" skill dir
  # the catalog loads over, plus the Slots the renderer fills holes from. The
  # dispatch is a pure function of the frozen catalog + renderer built here, plus
  # the injected role-spawn seam (a fake by default; the real seam is exercised
  # in its own block below).
  def with_dispatch(shipped: {}, role_spawn: SkillDispatchFakeRoleSpawn.new, outbox: SkillDispatchRound.new(nil),
                    allowance: Lain::Budget::Allowance::NONE, &block)
    in_tmpdir do |root|
      shipped_dir = File.join(root, "shipped")
      shipped.each { |path, body| write(File.join(shipped_dir, path), body) }
      catalog = Lain::Skill::Catalog.load(root:, shipped_dir:)
      slots = Lain::Prompt::Slots.load(root:, skill_shipped_dir: shipped_dir)
      renderer = Lain::Skill::Renderer.new(catalog:, slots:)
      yield(described_class.new(catalog:, renderer:, role_spawn:, outbox:, window: served_window,
                                checkouts:, journal:, slots:, allowance:), role_spawn)
    end
  end

  let(:checkouts) { SkillDispatchCheckouts.new }
  let(:journal) { [] }
  let(:the_agent) { instance_double(Lain::Agent, :command= => nil) }

  def served_window = Lain::CLI::Backend::WindowBook::Served.new(model: "critic-model", window_tokens: 32_768)

  def write(path, body)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, body)
  end

  # A minimal shipped skill: no front-matter, so no holes -- the scaffold is the
  # whole file. Enough to prove expansion without needing hole-default fixtures.
  def create_plan = { "create-plan/skill.md" => "# Create plan\nDo the planning.\n" }

  # exe/lain's dispatch in miniature: `:text`/`:agent` in, downstream records
  # the env it was handed (so we can assert what reached the model turn) and
  # answers with a `:response`.
  def run(dispatch, text, agent: the_agent)
    seen = nil
    result = dispatch.call({ text:, agent: }) do |env|
      seen = env
      env.merge(response: "ran(#{env.fetch(:text)})")
    end
    [result, seen]
  end

  describe "an in-line skill invocation expands into the turn text" do
    it "hands downstream the rendered scaffold with the args appended, role unchanged" do
      with_dispatch(shipped: create_plan) do |dispatch|
        _result, seen = run(dispatch, "/create-plan add a write_file tool")

        expect(seen.fetch(:text)).to eq("# Create plan\nDo the planning.\n\n\nadd a write_file tool")
        expect(seen.fetch(:agent)).to be(the_agent) # one timeline, session role unchanged
      end
    end

    it "hands downstream the bare scaffold when the invocation carries no args" do
      with_dispatch(shipped: create_plan) do |dispatch|
        _result, seen = run(dispatch, "/create-plan")

        expect(seen.fetch(:text)).to eq("# Create plan\nDo the planning.\n")
      end
    end
  end

  describe "the command the agent's usage belongs to" do
    let(:accounting) { Lain::Agent::Accounting.new }
    let(:agent) do
      Lain::Agent.new(provider: Lain::Provider::Mock.new(responses: []), toolset: Lain::Toolset.new, accounting:,
                      context: Lain::Context.new(model: "m", max_tokens: 1))
    end

    it "is named for every skill line, whether or not the allowance grants it anything" do
      with_dispatch(shipped: create_plan) do |dispatch|
        run(dispatch, "/create-plan", agent:)

        expect(accounting.command).to eq("create-plan")
      end
    end

    it "is cleared by a plain line, which is not that command's work" do
      with_dispatch(shipped: create_plan) do |dispatch|
        run(dispatch, "/create-plan", agent:)
        run(dispatch, "just talk", agent:)

        expect(accounting.command).to be_nil
      end
    end
  end

  describe "an in-line skill the allowance grants iterations" do
    let(:allowance) { Lain::Budget::Allowance.new(table: Lain::Budget::Table.new, issues: -> { 33 }) }
    let(:agent) { instance_double(Lain::Agent, allow: nil, :command= => nil) }

    it "grants the agent that skill's ceiling" do
      with_dispatch(shipped: { "create-epic-issues/skill.md" => "# Issues\n" }, allowance:) do |dispatch|
        run(dispatch, "/create-epic-issues", agent:)

        expect(agent).to have_received(:allow).once
        expect(agent).to have_received(:allow).with(having_attributes(iterations: 124))
      end
    end

    it "grants a skill the table has no row for nothing" do
      with_dispatch(shipped: create_plan, allowance:) do |dispatch|
        run(dispatch, "/create-plan", agent:)

        expect(agent).not_to have_received(:allow)
      end
    end

    it "leaves an epic skill's grant standing through an unnamed skill and a plain line" do
      real = Lain::Agent.new(provider: Lain::Provider::Mock.new(responses: []), toolset: Lain::Toolset.new,
                             context: Lain::Context.new(model: "m", max_tokens: 1))
      shipped = create_plan.merge("create-epic-issues/skill.md" => "# Issues\n")
      with_dispatch(shipped:, allowance:) do |dispatch|
        ["/create-epic-issues", "/create-plan", "just talk"].each { |line| run(dispatch, line, agent: real) }

        expect(real.allowed).to eq(124)
      end
    end

    it "grants a plain line nothing, so the skill's allowance stands" do
      with_dispatch(allowance:) do |dispatch|
        _result, seen = run(dispatch, "just talk", agent:)

        expect(agent).not_to have_received(:allow)
        expect(seen.to_h).not_to have_key(:iterations)
      end
    end

    it "grants nothing when no allowance is wired" do
      with_dispatch(shipped: create_plan) do |dispatch|
        run(dispatch, "/create-plan", agent:)

        expect(agent).not_to have_received(:allow)
      end
    end
  end

  describe "a non-skill line passes through untouched" do
    it "reaches downstream with env[:text] unchanged and runs a normal turn" do
      with_dispatch(shipped: create_plan) do |dispatch|
        result, seen = run(dispatch, "please help me plan")

        expect(seen.fetch(:text)).to eq("please help me plan")
        expect(result.fetch(:response)).to eq("ran(please help me plan)")
      end
    end

    it "treats a leading-slash path as prose, not a skill" do
      with_dispatch(shipped: create_plan) do |dispatch|
        _result, seen = run(dispatch, "/etc/passwd was modified")

        expect(seen.fetch(:text)).to eq("/etc/passwd was modified")
      end
    end
  end

  describe "an unknown skill is reported, not sent to the model" do
    it "short-circuits with a loud response naming the known set, no downstream turn" do
      with_dispatch(shipped: create_plan) do |dispatch|
        result, seen = run(dispatch, "/nope do a thing")

        expect(seen).to be_nil # downstream never ran -- no model turn spent
        expect(result.fetch(:response).text).to include("unknown skill", "nope", "create-plan")
      end
    end
  end

  describe "a role-bound invocation spawns through the RoleSpawn seam" do
    it "hands the seam the skill it runs, so the child can be named by it" do
      fake = SkillDispatchFakeRoleSpawn.new
      with_dispatch(shipped: create_plan, role_spawn: fake) do |dispatch|
        run(dispatch, "@researcher/create-plan go")

        expect(fake.skills).to eq(["create-plan"])
      end
    end

    it "routes @role/skill to the seam with an :inherit context and the scaffold+args prompt, no downstream turn" do
      fake = SkillDispatchFakeRoleSpawn.new
      with_dispatch(shipped: create_plan, role_spawn: fake) do |dispatch|
        result, seen = run(dispatch, "@researcher/create-plan go build it")

        expect(seen).to be_nil # short-circuit -- no model turn spent on the parent
        expect(fake.calls).to eq([["researcher", :inherit,
                                   "# Create plan\nDo the planning.\n\n\ngo build it"]])
        expect(result.fetch(:response).text).to eq("the child's final answer")
      end
    end

    it "routes @role[/skill] to the seam with a :fresh context, otherwise identical" do
      fake = SkillDispatchFakeRoleSpawn.new
      with_dispatch(shipped: create_plan, role_spawn: fake) do |dispatch|
        run(dispatch, "@researcher[/create-plan] go")

        expect(fake.calls).to eq([["researcher", :fresh, "# Create plan\nDo the planning.\n\n\ngo"]])
      end
    end

    it "folds the seam's final result into env[:response] as a real Response" do
      fake = SkillDispatchFakeRoleSpawn.new(answer: "PLAN: step one, step two")
      with_dispatch(shipped: create_plan, role_spawn: fake) do |dispatch|
        result, _seen = run(dispatch, "@researcher/create-plan go")

        expect(result.fetch(:response)).to be_a(Lain::Response)
        expect(result.fetch(:response).text).to eq("PLAN: step one, step two")
      end
    end

    it "lets an unknown role's Role::Catalog::Unknown propagate, before any spawn, with no downstream turn" do
      fake = SkillDispatchFakeRoleSpawn.new(raises: Lain::Role::Catalog::Unknown.new("unknown role :nope"))
      with_dispatch(shipped: create_plan, role_spawn: fake) do |dispatch|
        expect { run(dispatch, "@nope/create-plan go") }
          .to raise_error(Lain::Role::Catalog::Unknown)
      end
    end
  end

  # The fourth front-matter key, read off a real catalog built from a real
  # skill.md rather than from a hand-made Skill value.
  describe "a skill that names its own model" do
    def triaged(model) = { "triage/skill.md" => "---\nmodel: #{model}\n---\n# Triage\nSort it.\n" }

    it "hands the declared model to the spawn, naming the skill that declared it" do
      fake = SkillDispatchFakeRoleSpawn.new
      with_dispatch(shipped: triaged("claude-haiku-4"), role_spawn: fake) do |dispatch|
        run(dispatch, "@dev/triage go")

        expect(fake.models.map(&:model)).to eq(["claude-haiku-4"])
        expect(fake.models.first.declared_by).to eq("skill :triage")
      end
    end

    it "hands the spawn no choice at all when the front-matter names no model" do
      fake = SkillDispatchFakeRoleSpawn.new
      with_dispatch(shipped: create_plan, role_spawn: fake) do |dispatch|
        run(dispatch, "@dev/create-plan go")

        expect(fake.models).to eq([Lain::Tools::Subagent::ModelChoice::Null])
      end
    end

    # An in-line invocation spawns nothing, so there is no child to give a
    # declared model to. Refused where the skill is read, not ignored.
    it "refuses an in-line invocation of it, naming the skill and the model, with no downstream turn" do
      with_dispatch(shipped: triaged("claude-haiku-4")) do |dispatch|
        seen = nil
        expect { dispatch.call({ text: "/triage go" }) { |env| seen = env } }
          .to raise_error(Lain::Middleware::SkillDispatch::ModelWithoutSpawn,
                          /triage.*claude-haiku-4/m)
        expect(seen).to be_nil
      end
    end

    # A `model:` key that is PRESENT and blank has declared nothing, so the
    # in-line refusal must read the value rather than the key.
    it "still expands an in-line invocation whose model key is present and blank" do
      with_dispatch(shipped: triaged("")) do |dispatch|
        _result, seen = run(dispatch, "/triage go")

        expect(seen.fetch(:text)).to eq("# Triage\nSort it.\n\n\ngo")
      end
    end

    # `to_s` would coerce a sequence into the non-blank "[]" and send it on as a
    # model id, so the catalog refuses it where it refuses an unknown key.
    it "refuses front-matter whose model is not a name at all, at load" do
      expect do
        with_dispatch(shipped: { "triage/skill.md" => "---\nmodel:\n  - a\n  - b\n---\n# Triage\n" }) do
          raise "the catalog loaded a skill whose model is a sequence"
        end
      end.to raise_error(Lain::Skill::Catalog::Malformed, /triage.*model.*Array/m)
    end
  end

  # The real seam, wired end-to-end against a Provider::Mock: proves the
  # out-of-band invariant -- the folded child answer renders, but the PARENT
  # session Timeline head does NOT move (the subagent's turns live in the shared
  # Store, never in the parent's rendered conversation).
  describe "the fold renders but never moves the parent head (real seam)" do
    def with_real_seam(roles: Lain::Config::Roles.empty, provider: nil, skill_front_matter: nil, &block)
      in_tmpdir do |root|
        catalog, renderer = real_catalog_and_renderer(root, skill_front_matter)
        parent = two_turn_parent
        seam = real_seam(parent:, slots: Lain::Prompt::Slots.load(root:), roles:, provider:)
        yield(described_class.new(catalog:, renderer:, role_spawn: seam, outbox: SkillDispatchRound.new(nil),
                                  window: served_window, checkouts:, journal:,
                                  slots: Lain::Prompt::Slots.load(root:)), parent)
      end
    end

    def real_catalog_and_renderer(root, front_matter = nil)
      shipped_dir = File.join(root, "shipped")
      head = front_matter && "---\n#{front_matter}---\n"
      write(File.join(shipped_dir, "create-plan", "skill.md"), "#{head}# Create plan\nDo the planning.\n")
      catalog = Lain::Skill::Catalog.load(root:, shipped_dir:)
      [catalog,
       Lain::Skill::Renderer.new(catalog:, slots: Lain::Prompt::Slots.load(root:, skill_shipped_dir: shipped_dir))]
    end

    def two_turn_parent
      Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                        .commit(role: :user, content: [{ "type" => "text", "text" => "hi" }])
                        .commit(role: :assistant, content: [{ "type" => "text", "text" => "yo" }])
    end

    # The researcher role attenuates to read_file/list_files/glob/grep/web_fetch/web_search/bash/write_file;
    # the union must hold every one of those or Toolset#only fails loudly.
    def real_seam(parent:, slots:, roles:, provider:)
      union = Lain::Toolset.new([Lain::Tools::ReadFile.new, Lain::Tools::ListFiles.new,
                                 Lain::Tools::Glob.new, Lain::Tools::Grep.new,
                                 Lain::Tools::WebFetch.new, Lain::Tools::WebSearch.new,
                                 Lain::Tools::Bash.new, Lain::Tools::WriteFile.new])
      child_context = Lain::Context.new(model: "child-model", max_tokens: 256)
      Lain::Skill::RoleSpawn.new(roles:, toolchain: Lain::Prompt::Toolchain::NONE,
                                 provider: provider || Lain::Provider::Mock.new(responses: [text_response("the plan")]),
                                 context_factory: -> { child_context }, toolset: union, parent:, slots:,
                                 tool_middleware: ToolRegistry::UNGUARDED)
    end

    it "runs a role-bound skill on the skill's own model, whatever the roles table names for the role" do
      roles = Lain::Config::Roles.from({ "researcher" => { "model" => "qwen3:32b" } }, path: nil)
      provider = Lain::Provider::Mock.new(responses: [text_response("the plan")])

      with_real_seam(roles:, provider:, skill_front_matter: "model: claude-haiku-4\n") do |dispatch, _parent|
        run(dispatch, "@researcher/create-plan draft it")
      end

      expect(provider.requests.map(&:model)).to eq(["claude-haiku-4"])
    end

    it "runs a role-bound skill naming no model on the model the roles table names" do
      roles = Lain::Config::Roles.from({ "researcher" => { "model" => "qwen3:32b" } }, path: nil)
      provider = Lain::Provider::Mock.new(responses: [text_response("the plan")])

      with_real_seam(roles:, provider:) { |dispatch, _parent| run(dispatch, "@researcher/create-plan draft it") }

      expect(provider.requests.map(&:model)).to eq(["qwen3:32b"])
    end

    it "folds the child's final answer into env[:response] without moving the parent head" do
      with_real_seam do |dispatch, parent|
        head_before = parent.head_digest

        result, seen = run(dispatch, "@researcher/create-plan draft it")

        expect(seen).to be_nil # short-circuit: no parent model turn
        expect(result.fetch(:response).text).to eq("the plan")
        expect(parent.head_digest).to eq(head_before) # parent head unchanged
      end
    end
  end

  describe "/critique with a review round held" do
    def critique_skill = { "critique/skill.md" => "# critique\nReview what is in front of you.\n" }

    def reviewed_diff
      <<~DIFF
        diff --git a/app.rb b/app.rb
        index 1111111..2222222 100644
        --- a/app.rb
        +++ b/app.rb
        @@ -1,1 +1,1 @@
        -old line
        +reviewed line
      DIFF
    end

    def held_outbox
      source = DiffSource.over(instance_double(Lain::Review::Source::LocalBranch,
                                               diff: reviewed_diff.b, base_ref: "b" * 40, head_ref: "h" * 40,
                                               commits: [Lain::Review::Source::Commit.new(
                                                 sha: "h" * 40, subject: "the change", body: "",
                                                 numstat: [Lain::Review::Source::FileStat.new(path: "app.rb", added: 1,
                                                                                              deleted: 1)].freeze
                                               )].freeze))
      SkillDispatchRound.new(Lain::Review::Changeset.new(source:))
    end

    it "critiques the held changeset in a checkout of its head rather than expanding a turn" do
      spawn = SkillDispatchCritiqueSpawn.new
      with_dispatch(shipped: critique_skill, role_spawn: spawn, outbox: held_outbox) do |dispatch|
        result, seen = run(dispatch, "/critique")

        expect(seen).to be_nil
        expect(checkouts.held).to eq(["h" * 40])
        expect(spawn.calls.map { |call| [call[:role], call[:mode], call[:cwd]] })
          .to eq([[:diff_critic, :fresh, "/checkout/#{"h" * 40}"]])
        expect(result.fetch(:response).text).to include("chunk 1 of 1", "app.rb", "critic findings")
      end
    end

    it "hands the child the skill's instructions, the focus typed after it, and the held hunks" do
      spawn = SkillDispatchCritiqueSpawn.new
      with_dispatch(shipped: critique_skill, role_spawn: spawn, outbox: held_outbox) do |dispatch|
        run(dispatch, "/critique the error paths")

        expect(spawn.calls.first[:prompt])
          .to include("# critique\nReview what is in front of you.", "the error paths", "+reviewed line")
      end
    end

    it "journals the chunk to the journal it was wired with" do
      with_dispatch(shipped: critique_skill, role_spawn: SkillDispatchCritiqueSpawn.new,
                    outbox: held_outbox) do |dispatch|
        run(dispatch, "/critique")

        expect(journal.map { |record| record.to_journal["type"] }).to eq(["critique_chunk"])
      end
    end

    it "reads critics= from the invocation and keeps the rest as the focus" do
      spawn = SkillDispatchCritiqueSpawn.new
      with_dispatch(shipped: critique_skill, role_spawn: spawn, outbox: held_outbox) do |dispatch|
        result, = run(dispatch, "/critique critics=3 the error paths")

        expect(spawn.calls.size).to eq(3)
        expect(spawn.calls.first[:prompt]).to include("the error paths")
        expect(spawn.calls.first[:prompt]).not_to include("critics=3")
        expect(journal.map(&:critic)).to eq([1, 2, 3])
        expect(result.fetch(:response).text).to include("3 critics read this chunk")
      end
    end

    it "refuses a critics value that is not a positive integer, before any spawn" do
      spawn = SkillDispatchCritiqueSpawn.new
      with_dispatch(shipped: critique_skill, role_spawn: spawn, outbox: held_outbox) do |dispatch|
        expect { run(dispatch, "/critique critics=many") }
          .to raise_error(Lain::Review::Critique::Refused, /critics/)
        expect(spawn.calls).to be_empty
      end
    end

    it "binds the named reviewer model for every critic and never asks the chat's model to summarise" do
      spawn = SkillDispatchCritiqueSpawn.new
      with_dispatch(shipped: critique_skill, role_spawn: spawn, outbox: held_outbox) do |dispatch|
        result, seen = run(dispatch, "/critique model=glm-5.3:cloud")

        expect(seen).to be_nil
        expect(spawn.calls.map { |call| call[:model].model }).to eq(["glm-5.3:cloud"])
        expect(result.fetch(:response).text).to include("read on glm-5.3:cloud", "critic findings")
      end
    end

    it "refuses a present but blank model=, by name, before any spawn" do
      spawn = SkillDispatchCritiqueSpawn.new
      with_dispatch(shipped: critique_skill, role_spawn: spawn, outbox: held_outbox) do |dispatch|
        expect { run(dispatch, "/critique model= the error paths") }
          .to raise_error(Lain::Review::Critique::Refused, /model/)
        expect(spawn.calls).to be_empty
      end
    end

    it "refuses a repeated key, by name, before any spawn" do
      spawn = SkillDispatchCritiqueSpawn.new
      with_dispatch(shipped: critique_skill, role_spawn: spawn, outbox: held_outbox) do |dispatch|
        expect { run(dispatch, "/critique critics=2 critics=3") }
          .to raise_error(Lain::Review::Critique::Refused, /critics.*twice|twice.*critics/)
        expect { run(dispatch, "/critique model=a model=b") }
          .to raise_error(Lain::Review::Critique::Refused, /model.*twice|twice.*model/)
        expect(spawn.calls).to be_empty
      end
    end

    it "reads options only up front: a focus that opens with a key word, or carries one later, stays focus" do
      spawn = SkillDispatchCritiqueSpawn.new
      with_dispatch(shipped: critique_skill, role_spawn: spawn, outbox: held_outbox) do |dispatch|
        run(dispatch, "/critique critics are slow here")
        run(dispatch, "/critique Critics=3 model=x")
        run(dispatch, "/critique watch the model=x flag")

        expect(spawn.calls.size).to eq(3)
        expect(spawn.calls.map { |call| call[:model].model }).to eq([""] * 3)
        expect(spawn.calls.map { |call| call[:prompt][/critics are slow here|Critics=3 model=x|model=x flag/] })
          .to eq(["critics are slow here", "Critics=3 model=x", "model=x flag"])
      end
    end

    describe "asked for by another command, rather than typed" do
      it "answers the very text the typed line does, once the prepared critique is called" do
        typed_spawn = SkillDispatchCritiqueSpawn.new
        typed = with_dispatch(shipped: critique_skill, role_spawn: typed_spawn, outbox: held_outbox) do |dispatch|
          run(dispatch, "/critique critics=2 the error paths").first.fetch(:response).text
        end
        asked_spawn = SkillDispatchCritiqueSpawn.new
        with_dispatch(shipped: critique_skill, role_spawn: asked_spawn, outbox: held_outbox) do |dispatch|
          prepared = dispatch.critique("critics=2 the error paths")

          expect(asked_spawn.calls).to be_empty
          expect(prepared.call).to eq(typed)
          expect(asked_spawn.calls.map { |call| call[:prompt] }).to eq(typed_spawn.calls.map { |call| call[:prompt] })
        end
      end

      where(:count) { [["0"], ["99"], ["abc"]] }
      with_them do
        it "refuses that critics= count while preparing, before the held round is read or anything spawns" do
          spawn = SkillDispatchCritiqueSpawn.new
          round = SkillDispatchRound.new(nil)
          with_dispatch(shipped: critique_skill, role_spawn: spawn, outbox: round) do |dispatch|
            expect { dispatch.critique("critics=#{count} the error paths") }
              .to raise_error(Lain::Review::Critique::Refused, /critics must be a whole number.*got "?#{count}/)
            expect(spawn.calls).to be_empty
          end
        end
      end

      it "reads the held round when the prepared critique is called, not when it was prepared" do
        round = SkillDispatchRound.new(nil)
        with_dispatch(shipped: critique_skill, role_spawn: SkillDispatchCritiqueSpawn.new, outbox: round) do |dispatch|
          prepared = dispatch.critique("")
          round.held_changeset = held_outbox.held_changeset

          expect(prepared.call).to include("critic findings")
        end
      end

      it "refuses a blank model= before anything is spawned" do
        spawn = SkillDispatchCritiqueSpawn.new
        with_dispatch(shipped: critique_skill, role_spawn: spawn, outbox: held_outbox) do |dispatch|
          expect { dispatch.critique("model= the error paths") }
            .to raise_error(Lain::Review::Critique::Refused, /model/)
          expect(spawn.calls).to be_empty
        end
      end

      it "refuses a critique skill that declares a model, as the typed line does" do
        declared = { "critique/skill.md" => "---\nmodel: claude-haiku-4\n---\n# critique\nLook.\n" }
        with_dispatch(shipped: declared, role_spawn: SkillDispatchCritiqueSpawn.new, outbox: held_outbox) do |dispatch|
          expect { dispatch.critique("") }
            .to raise_error(Lain::Middleware::SkillDispatch::ModelWithoutSpawn, /critique.*claude-haiku-4/m)
        end
      end
    end

    it "leaves every other skill in-line" do
      with_dispatch(shipped: create_plan.merge(critique_skill), outbox: held_outbox) do |dispatch|
        _result, seen = run(dispatch, "/create-plan go")

        expect(seen.fetch(:text)).to eq("# Create plan\nDo the planning.\n\n\ngo")
        expect(checkouts.held).to be_empty
      end
    end

    it "leaves a role-bound critique on the role-bound seam" do
      fake = SkillDispatchFakeRoleSpawn.new
      with_dispatch(shipped: critique_skill, role_spawn: fake, outbox: held_outbox) do |dispatch|
        run(dispatch, "@reviewer_code/critique")

        expect(fake.calls.map(&:first)).to eq(["reviewer_code"])
        expect(checkouts.held).to be_empty
      end
    end
  end

  describe "/critique with no review round held" do
    it "runs the critique skill in-line as before" do
      with_dispatch(shipped: { "critique/skill.md" => "# critique\nReview it.\n" }) do |dispatch|
        _result, seen = run(dispatch, "/critique some/path")

        expect(seen.fetch(:text)).to eq("# critique\nReview it.\n\n\nsome/path")
        expect(checkouts.held).to be_empty
      end
    end
  end

  describe "a malformed invocation propagates (the dispatch boundary rescues it)" do
    it "raises Skill::Invocation::Malformed rather than passing through" do
      with_dispatch(shipped: create_plan) do |dispatch|
        expect { run(dispatch, "@foo/ broken") }
          .to raise_error(Lain::Skill::Invocation::Malformed)
      end
    end
  end
end
