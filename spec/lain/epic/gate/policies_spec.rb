# frozen_string_literal: true

require "stringio"

# Policies is the factory between `[epics.gates]` and the Policy family: config
# names a policy per stage, one dependencies value carries every seam any policy
# could need, and the factory refuses loudly when the two do not line up.
RSpec.describe Lain::Epic::Gate::Policies do
  def artifact(digest: "blake3:plan", question: "Approve the epic plan? Reply approve or deny.")
    Data.define(:digest, :gate_question).new(digest:, gate_question: question)
  end

  # The ask_human-shaped duck Interactive delegates to (policy_spec's helper).
  def scripted_asker(&resolver)
    Object.new.tap do |asker|
      asker.define_singleton_method(:ask) do |question|
        Lain::Promise.new.tap { |promise| yield(promise, question) }
      end
    end
  end

  def config_with(**gates)
    Lain::Config.new(
      epics: Lain::Config::Epics.new(
        home: :xdg, gates: Lain::Config::Epics::Gates.new(table: gates.transform_keys(&:to_s))
      )
    )
  end

  let(:plan) { artifact }
  let(:journal_io) { StringIO.new }
  let(:journal) { Lain::Journal.new(io: journal_io) }
  let(:gate) { Lain::Epic::Gate.new(journal:, timeout: 0.5) }
  let(:queue) { approved_queue }
  let(:asked) { [] }
  let(:asker) do
    questions = asked
    scripted_asker do |promise, question|
      questions << question
      promise.resolve(Lain::Epic::Gate::Answer.approve("human"))
    end
  end
  # Each artifact's digest as it stands now: the one its approval was given at.
  let(:current) { Data.define { def digest(_epic_slug, stage, _issue_id) = "blake3:#{stage}-approved" }.new }
  let(:deps) { described_class::Deps.new(queue:, digests: current, asker:, journal:) }

  def decide(policy, stage:, epic_slug: "alpha")
    Sync { policy.decide(plan, gate:, stage:, epic_slug:) }
  end

  # The stage boundary opens only over approved earlier stages, so the queue
  # starts with alpha's research and epic plan approved.
  def approved_queue(epic_slug = "alpha")
    %w[research epic_plan].each_with_object(Lain::Epic::SignoffQueue.new) do |stage, folded|
      folded.apply(Lain::Epic::GateDecision.new(artifact_digest: "blake3:#{stage}-approved", epic_slug:, stage:,
                                                verdict: Lain::Approval::Verdict::Approve.new,
                                                answered_by: "human", policy: "signoff",
                                                latency: 1.0).to_journal)
    end
  end

  describe "per-stage policies resolve from config" do
    let(:config) { config_with(research: "hands_off", epic_plan: "deferred") }

    it "builds a HandsOff for a stage the table names hands_off" do
      expect(described_class.for(stage: "research", config:, deps:))
        .to be_a(Lain::Epic::Gate::Policy::HandsOff)
    end

    it "builds a Deferred for a stage the table names deferred" do
      expect(described_class.for(stage: "epic_plan", config:, deps:))
        .to be_a(Lain::Epic::Gate::Policy::Deferred)
    end

    # "holding the injected queue", asked behaviourally: a deferral parks onto
    # THAT queue, which no ivar peek could prove and a wrong wiring would fail.
    it "hands the Deferred the injected queue -- the deferral parks there" do
      decide(described_class.for(stage: "epic_plan", config:, deps:), stage: "epic_plan")

      expect(queue.parked("alpha", "epic_plan").size).to eq(1)
    end

    it "hands the Deferred the deps' journal -- the park is journaled where the gate writes" do
      decide(described_class.for(stage: "epic_plan", config:, deps:), stage: "epic_plan")

      expect(journal_records(journal_io, "park")).to contain_exactly(
        include("subject" => include("ref" => plan.digest, "stage" => "epic_plan"), "summary" => plan.gate_question,
                "deferred" => true)
      )
    end

    it "hands the Interactive the injected asker -- the question reaches it" do
      decide(described_class.for(stage: "issue_plan", config:, deps:), stage: "issue_plan")

      expect(asked).to eq([plan.gate_question])
    end

    it "defaults an unnamed stage to Interactive" do
      expect(described_class.for(stage: "issue_plan", config:, deps:))
        .to be_a(Lain::Epic::Gate::Policy::Interactive)
    end

    it "defaults every stage to Interactive when no config names any" do
      built = Lain::Epic::STAGES.map { |stage| described_class.for(stage:, config: Lain::Config.empty, deps:) }

      expect(built).to all(be_a(Lain::Epic::Gate::Policy::Interactive))
    end

    it "accepts a Stage value as readily as its name" do
      expect(described_class.for(stage: Lain::Epic::Stage.new("research"), config:, deps:))
        .to be_a(Lain::Epic::Gate::Policy::HandsOff)
    end
  end

  describe "the catalog" do
    it "names exactly the policies that ship" do
      expect(described_class.names).to contain_exactly("interactive", "hands_off", "deferred", "adjudicated")
    end

    it "defaults to interactive, the label Gate's own un-wrapped path journals" do
      expect(described_class::DEFAULT).to eq(Lain::Epic::Gate::DEFAULT_POLICY)
    end

    it "agrees with what Config validates against -- one list, widened in one place" do
      expect(described_class.names.all? { |name| described_class.known?(name) }).to be(true)
    end

    # Every declared seam has to be a reader on Deps, or the refusal path would
    # itself NoMethodError on the seam it was trying to name.
    it "declares only seams the dependencies value actually carries" do
      declared = described_class::CATALOG.values.flat_map(&:seams).uniq

      expect(declared - described_class::Deps.members).to be_empty
    end
  end

  describe "the current digests in deps" do
    it "refuses deps built without them, so no session skips the boundary's digest check" do
      expect { described_class::Deps.new(queue:, asker:, journal:) }.to raise_error(ArgumentError, /digests/)
    end
  end

  describe "a policy whose seams are nil in deps" do
    # The requirement is DATA, per policy: hands_off needs no asker and builds
    # without one, while interactive at the same stage with the same deps
    # refuses. A blanket "all seams present" check passes the first and fails
    # the second, so this pair is what pins the per-policy declaration.
    it "builds a policy that does not declare the missing seam" do
      askerless = described_class::Deps.new(queue:, digests: current, asker: nil, journal:)

      expect(described_class.for(stage: "research", config: config_with(research: "hands_off"), deps: askerless))
        .to be_a(Lain::Epic::Gate::Policy::HandsOff)
    end

    it "refuses hands_off with no journal, because a manual issue parks into one" do
      journalless = described_class::Deps.new(queue:, digests: current, asker: nil, journal: nil)

      expect { described_class.for(stage: "research", config: config_with(research: "hands_off"), deps: journalless) }
        .to raise_error(described_class::Refusal) { |error|
              expect([error.kind, error.seams]).to eq([:missing_seam, ["journal"]])
            }
    end

    it "refuses a policy that does declare it, naming the stage, the policy, and the seam" do
      askerless = described_class::Deps.new(queue:, digests: current, asker: nil, journal:)

      expect { described_class.for(stage: "research", config: config_with(research: "interactive"), deps: askerless) }
        .to raise_error(described_class::Refusal) do |error|
          expect(error.kind).to eq(:missing_seam)
          expect(error.message).to include("research")
          expect(error.message).to include("interactive")
          expect(error.message).to include("asker")
        end
    end

    # The Gherkin's literal case (`role_spawn`), exercised through the same
    # Recipe every catalog entry is -- the mechanism, not a stubbed factory.
    # Adjudicated is one more Recipe with these seams declared.
    it "names role_spawn for a recipe that declares it" do
      recipe = described_class::Recipe.new(seams: %i[queue role_spawn brief],
                                           builder: ->(_deps) { raise "must not be built" })

      expect { recipe.build(deps, stage: "epic_plan", policy: "adjudicated") }
        .to raise_error(described_class::Refusal) do |error|
          expect(error.kind).to eq(:missing_seam)
          expect([error.stage, error.policy, error.seams]).to eq(["epic_plan", "adjudicated", %w[role_spawn brief]])
          expect(error.message).to include("epic_plan")
          expect(error.message).to include("adjudicated")
          expect(error.message).to include("role_spawn")
        end
    end

    it "names every missing seam in one pass, not just the first" do
      recipe = described_class::Recipe.new(seams: %i[role_spawn brief],
                                           builder: ->(_deps) { raise "must not be built" })

      expect { recipe.build(deps, stage: "epic_plan", policy: "adjudicated") }
        .to raise_error(/role_spawn.*brief/m)
    end

    it "builds through the recipe, handing it the whole dependencies value" do
      recipe = described_class::Recipe.new(seams: %i[queue journal], builder: ->(wiring) { [wiring] })

      expect(recipe.build(deps, stage: "epic_plan", policy: "whatever")).to eq([deps])
    end

    # Panel NIT: "which needs role_spawn -- this session wired none" is false
    # twice over when the queue IS wired. The message may only claim what is
    # actually missing.
    it "says what is missing rather than claiming nothing was wired" do
      recipe = described_class::Recipe.new(seams: %i[queue role_spawn], builder: ->(*) {})

      expect { recipe.build(deps, stage: "epic_plan", policy: "adjudicated") }
        .to raise_error(described_class::Refusal) do |error|
          expect(error.kind).to eq(:missing_seam)
          expect(error.message).to include("is missing role_spawn")
          expect(error.message).not_to include("none")
        end
    end

    # Panel NIT: the rule this class documents is "nil-able", so nil is the test.
    # A seam deliberately wired to `false` is wired.
    it "treats a seam wired to false as present -- the rule is nil, not falsiness" do
      falsey = described_class::Deps.new(queue: false, digests: current, asker:, journal:)
      recipe = described_class::Recipe.new(seams: %i[queue], builder: ->(wiring) { [wiring.queue] })

      expect(recipe.build(falsey, stage: "research", policy: "hands_off")).to eq([false])
    end
  end

  # Panel Fix 1: a seam name Deps has no reader for made the refusal path itself
  # die unnamed (`NoMethodError: undefined method 'askr'`) inside the one method
  # whose whole job is to refuse BY NAME. A fourth catalog row is added by hand,
  # so the guard belongs in the constructor rather than in a spec over the three
  # rows that ship today.
  describe "a recipe declaring a seam the dependencies value does not carry" do
    it "refuses at construction, naming the typo and the members that exist" do
      expect { described_class::Recipe.new(seams: %i[askr], builder: ->(*) {}) }
        .to raise_error(described_class::Refusal) do |error|
          expect(error.kind).to eq(:unknown_seam)
          expect(error.message).to include("askr")
          expect(error.message).to include("asker")
        end
    end

    it "names every unknown seam in one pass, not just the first" do
      expect { described_class::Recipe.new(seams: %i[askr rolespawn], builder: ->(*) {}) }
        .to raise_error(/askr.*rolespawn/m)
    end

    it "accepts every member Deps actually carries" do
      expect { described_class::Recipe.new(seams: described_class::Deps.members, builder: ->(*) {}) }
        .not_to raise_error
    end

    # Asserted on the instance THIS path raises, not on the class: one refusal
    # now serves four kinds, so a class-level ancestry check would be the same
    # example in every group that has one.
    it "is a Lain::Error, so exe/lain's mapping catches it" do
      expect { described_class::Recipe.new(seams: %i[askr], builder: ->(*) {}) }
        .to raise_error(Lain::Error) { |error| expect(error.kind).to eq(:unknown_seam) }
    end
  end

  # Panel Fix 3: `.for` is per-stage, so a session whose `implementation` policy
  # needs a seam it never wired builds the first three stages happily and
  # refuses hours in, unattended -- the very failure this class's doc claims to
  # prevent. Resolving the whole pipeline up front is what pays that claim.
  describe ".for_all" do
    it "resolves every stage in the pipeline, in pipeline order" do
      built = described_class.for_all(config: config_with(research: "hands_off"), deps:)

      expect(built.keys).to eq(Lain::Epic::STAGES)
    end

    it "gives each stage the policy its config names, and interactive elsewhere" do
      built = described_class.for_all(config: config_with(research: "hands_off", epic_plan: "deferred"), deps:)

      expect(built.values.map(&:name)).to eq(%w[hands_off deferred interactive interactive])
    end

    it "refuses at wiring time for a seam only a LATER stage needs" do
      askerless = described_class::Deps.new(queue:, digests: current, asker: nil, journal:)
      config = config_with(research: "hands_off", epic_plan: "hands_off", issue_plan: "hands_off")

      expect { described_class.for_all(config:, deps: askerless) }
        .to raise_error(described_class::Refusal) do |error|
          expect(error.kind).to eq(:missing_seam)
          expect(error.message).to include("implementation")
          expect(error.message).to include("asker")
        end
    end

    # The point of the pair: `.for` alone is happy to build the early stages of
    # exactly the session `.for_all` refuses, which is why late is the defect.
    it "refuses a session whose earlier stages .for would have built without complaint" do
      askerless = described_class::Deps.new(queue:, digests: current, asker: nil, journal:)
      config = config_with(research: "hands_off", epic_plan: "hands_off", issue_plan: "hands_off")

      expect(described_class.for(stage: "research", config:, deps: askerless))
        .to be_a(Lain::Epic::Gate::Policy::HandsOff)
    end

    it "hands back a frozen map, so a caller cannot edit the session's wiring" do
      expect(described_class.for_all(config: Lain::Config.empty, deps:)).to be_frozen
    end
  end

  describe "a policy name outside the catalog" do
    # Config refuses these at load, so this is the factory answering for the
    # config ducks it does NOT parse -- loud, and a Lain::Error rather than the
    # bare KeyError a plain fetch would raise.
    it "refuses, naming the stage, the name, and the known policies" do
      config = Object.new
      config.define_singleton_method(:gate_policy_for) { |_stage| "signoff" }

      expect { described_class.for(stage: "research", config:, deps:) }
        .to raise_error(described_class::Refusal) do |error|
          expect(error.kind).to eq(:unknown_policy)
          expect(error.message).to include("signoff")
          expect(error.message).to include("research")
          expect(error.message).to include("hands_off")
        end
    end

    it "is a Lain::Error, so exe/lain's mapping catches it" do
      config = Object.new
      config.define_singleton_method(:gate_policy_for) { |_stage| "signoff" }

      expect { described_class.for(stage: "research", config:, deps:) }
        .to raise_error(Lain::Error) { |error| expect(error.kind).to eq(:unknown_policy) }
    end
  end

  # A one-stage session says which stage it decides. A missing asker is then
  # refused only there, while every other seam is still refused for every stage.
  describe ".for_all(asking:)" do
    let(:askerless) { described_class::Deps.new(queue:, digests: current, asker: nil, journal:) }

    it "builds a hands_off stage it decides, with no asker at all, beside interactive stages it does not" do
      built = described_class.for_all(config: config_with(research: "hands_off"), deps: askerless,
                                      asking: ["research"])

      expect(built.fetch("research")).to be_a(Lain::Epic::Gate::Policy::HandsOff)
      expect(built.values_at("epic_plan", "issue_plan", "implementation"))
        .to all(be_a(Lain::Epic::Gate::Policy::Interactive))
    end

    it "refuses the missing asker at the one stage it decides, naming the seam" do
      expect { described_class.for_all(config: Lain::Config.empty, deps: askerless, asking: ["research"]) }
        .to raise_error(described_class::Refusal) { |error|
          expect(error.kind).to eq(:missing_seam)
          expect(error.stage).to eq("research")
          expect(error.seams).to eq(["asker"])
        }
    end

    it "still refuses a seam a stage it does not decide is missing" do
      config = config_with(research: "hands_off", epic_plan: "adjudicated")

      expect { described_class.for_all(config:, deps: askerless, asking: ["research"]) }
        .to raise_error(described_class::Refusal, /epic_plan.*adjudicated.*role_spawn, brief/m)
    end

    it "builds the stages it does not decide over Nobody, never over the nil it was handed" do
      built = described_class.for_all(config: config_with(research: "hands_off"), deps: askerless,
                                      asking: ["research"])

      expect { decide(built.fetch("epic_plan"), stage: "epic_plan") }
        .to raise_error(described_class::Refusal, /nobody to put a gate's question to/)
    end

    it "leaves a session that has an asker exactly as it was" do
      built = described_class.for_all(config: Lain::Config.empty, deps:, asking: ["research"])

      expect(decide(built.fetch("epic_plan"), stage: "epic_plan")).to be(true)
    end

    # A typo here would quietly stop every stage from asking.
    it "refuses a stage name the pipeline does not hold" do
      expect { described_class.for_all(config: Lain::Config.empty, deps:, asking: ["reserch"]) }
        .to raise_error(Lain::Epic::UnknownStage, /reserch/)
    end
  end

  describe ".runnable" do
    it "names the policies an askerless session with no adjudication seams can run" do
      expect(described_class.runnable(described_class::Deps.new(queue:, digests: current, asker: nil, journal:)))
        .to eq(%w[hands_off deferred])
    end

    it "names every policy for a session wired with every seam" do
      wired = described_class::Deps.new(queue:, digests: current, asker:, journal:,
                                        role_spawn: ->(*) {}, brief: ->(*) { "" })

      expect(described_class.runnable(wired)).to eq(described_class.names)
    end
  end

  describe "Recipe#runs_on?" do
    let(:recipe) { Lain::Epic::Gate::Policies::CATALOG.fetch("interactive") }

    it "answers true when every declared seam is present" do
      expect(recipe.runs_on?(deps)).to be(true)
    end

    it "answers false when a declared seam is nil" do
      expect(recipe.runs_on?(Lain::Epic::Gate::Policies::Deps.new(queue:, digests: current, asker: nil,
                                                                  journal:))).to be(false)
    end
  end

  describe described_class::Nobody do
    it "refuses to ask, by name, as a missing asker" do
      expect { described_class.ask("Approve?") }.to raise_error(Lain::Epic::Gate::Policies::Refusal) { |error|
        expect(error.kind).to eq(:missing_seam)
        expect(error.seams).to eq(["asker"])
        expect(error.message).to include("nobody to put a gate's question to")
      }
    end

    it "is shareable, since it stands in a frozen dependencies value" do
      expect(Ractor.shareable?(described_class)).to be(true)
    end
  end

  describe "the dependencies value" do
    it "is frozen -- one value passed around, never mutated by a recipe" do
      expect(deps).to be_frozen
    end

    it "leaves the adjudication seams nil by default" do
      expect([deps.role_spawn, deps.brief]).to eq([nil, nil])
    end

    it "carries the adjudication seams when a caller fills them" do
      spawn = ->(*) {}
      filled = described_class::Deps.new(queue:, digests: current, asker:, journal:, role_spawn: spawn,
                                         brief: ->(*) { "" })

      expect(filled.role_spawn).to equal(spawn)
    end
  end
end
