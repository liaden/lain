# frozen_string_literal: true

# The adaptive-router arm. One agent, like {Arm::SingleThread}, but WHICH
# model (and shared sibling template) it runs under is chosen by
# {Oracle::Router} from the task's own text, BEFORE the child exists -- and
# that routing decision is journaled at the spawn boundary, never re-asked
# mid-session (the birth-boundary rule, made structural rather than a
# convention).
RSpec.describe Lain::Arm::AdaptiveRouter do
  subject(:arm) { described_class.new(router:) }

  let(:router) do
    Lain::Oracle::Router.heuristic(short_model: "claude-haiku-4", long_model: "claude-opus-4-8",
                                   long_after_chars: 20)
  end
  # A FRESH agent per call (Provider::Mock is stateful), built from whichever
  # `model:`/`template:` the router chose -- exactly the spawn_seam duck
  # `arm_spec`'s toy routing arm pins (`call(journal:, **spawn_opts) -> Agent`).
  #
  # `worker_env: nil` rides along in every recorded set because an unleased run
  # takes NoIsolation::Lease's own nil env; the seam coalesces it. Asserted
  # rather than filtered out, so an arm that stopped carrying its lease forward
  # would change these expectations rather than pass them silently.
  let(:seen_spawn_opts) { [] }
  let(:spawn_seam) do
    lambda do |journal:, **spawn_opts|
      seen_spawn_opts << spawn_opts
      Lain::Agent.new(
        provider: Lain::Provider::Mock.new(
          responses: [text_response("done", model: spawn_opts.fetch(:model),
                                            usage: Lain::Usage.new(input_tokens: 100, output_tokens: 20))]
        ),
        toolset: Lain::Toolset.new([]),
        context: Lain::Context.new(model: spawn_opts.fetch(:model), max_tokens: 256),
        instrumentation: Lain::Agent::Instrumentation.new(journal:)
      )
    end
  end
  let(:grader) do
    Lain::Grader::Fixture.new("settled") do |f|
      f.check("committed an assistant turn") { |timeline| timeline.to_a.map(&:role).include?("assistant") }
    end
  end

  describe "#run -- routes, then spawns, then runs" do
    it "spawns the child under the router's chosen model" do
      run = arm.run("fix the typo", spawn_seam:, grader:)

      expect(seen_spawn_opts).to eq([{ model: "claude-haiku-4", template: "", worker_env: nil }])
      expect(run).to be_a(Lain::Arm::Run)
      expect(run.timeline.to_a.map(&:role)).to eq(%w[user assistant])
    end

    it "routes a long task to the long model" do
      arm.run("a" * 25, spawn_seam:, grader:)

      expect(seen_spawn_opts).to eq([{ model: "claude-opus-4-8", template: "", worker_env: nil }])
    end

    it "grades the run with the injected grader" do
      run = arm.run("fix the typo", spawn_seam:, grader:)

      expect(run.grade).to be_a(Lain::Grader::Grade)
      expect(run.grade).to be_pass
    end

    # No "records a non-negative elapsed" example: elapsed is a delta off a
    # monotonic clock, so `Float` and `>= 0` are both true by construction. The
    # injected-clock example below pins the number instead.
    #
    # The same injected instrument every other arm measures with -- one
    # substrate, so wall-time means the same thing across topologies.
    it "takes elapsed off the injected instrument's clock" do
      ticks = 0.0
      timed_arm = described_class.new(router:, instrument: Lain::Arm::Instrument.new(clock: -> { ticks += 0.25 }))

      expect(timed_arm.run("fix the typo", spawn_seam:, grader:).elapsed).to eq(0.25)
    end

    it "produces a Run priced through the run's own Ledger" do
      run = arm.run("fix the typo", spawn_seam:, grader:)

      expect(run.total_tokens).to eq(120)
    end

    # See single_thread_spec: the real Lease, because reclaim-then-surrender
    # relies on its idempotent-loud release to reclaim exactly once.
    it "acquires and releases the injected isolation lease exactly once" do
      released = []
      lease = Lain::Isolation::Lease.new(worker_env: Lain::WorkerEnv.default, on_release: -> { released << :once })
      isolation = instance_double(Lain::Isolation::Null, acquire: lease)

      arm.run("fix the typo", spawn_seam:, grader:, isolation:)

      expect(isolation).to have_received(:acquire)
      expect(lease).to be_released
      expect(released).to eq([:once])
    end
  end

  # ---- Each routing decision is journaled at the spawn boundary -------------

  describe "the routing decision is journaled as an oracle_answer" do
    it "journals a Telemetry::OracleAnswer naming the router's own oracle_digest, on the run's own journal" do
      # #run drains the run's journal exactly once, into its own Ledger --
      # so the routing record is caught here, at the one seam it flows
      # through, rather than by re-draining an already-drained Channel.
      captured = nil
      allow(Lain::Ledger).to receive(:from_journal).and_wrap_original do |original, entries, **kwargs|
        captured = entries
        original.call(entries, **kwargs)
      end

      arm.run("fix the typo", spawn_seam:, grader:)

      oracle_records = captured.select { |entry| entry["type"] == "oracle_answer" }
      expect(oracle_records.size).to eq(1)
      expect(oracle_records.first).to include(
        "oracle_digest" => Lain::Oracle::Router.definition.digest,
        "answer" => { "model" => "claude-haiku-4", "template" => "", "reason" => "task length 12 < 20" }
      )
    end
  end

  # ---- The router and the definition are a PAIR ----------------------------

  # The journaled `oracle_digest` names the oracle that actually answered only
  # if the two agree. They used to agree by coincidence -- the arm defaulted to
  # a constant while the router was built over its own definition -- so the
  # first caller to pass a `router:` built over another tier would have
  # journaled a decision addressed to an oracle that never answered, with
  # nothing red anywhere.
  describe "the router and the definition it is journaled under" do
    def model_tier_definition = Lain::Oracle::Router.definition(tier: :model)

    it "takes the definition off the router when the caller names none" do
      tiered = Lain::Oracle::Heuristic.new(definition: model_tier_definition,
                                           predicate: ->(*) { { "model" => "m", "template" => "" } })
      captured = nil
      allow(Lain::Ledger).to receive(:from_journal).and_wrap_original do |original, entries, **kwargs|
        captured = entries
        original.call(entries, **kwargs)
      end

      described_class.new(router: tiered).run("fix the typo", spawn_seam:, grader:)

      expect(captured.find { |entry| entry["type"] == "oracle_answer" })
        .to include("oracle_digest" => model_tier_definition.digest)
    end

    it "refuses a definition that disagrees with the router it was handed" do
      expect { described_class.new(router:, definition: model_tier_definition) }
        .to raise_error(described_class::MismatchedDefinition, /oracle_digest|answered/)
    end

    it "names both digests in that refusal" do
      expect { described_class.new(router:, definition: model_tier_definition) }
        .to raise_error(described_class::MismatchedDefinition,
                        /#{model_tier_definition.digest}.*#{Lain::Oracle::Router.definition.digest}/m)
    end

    # A tier exposing no reader is not an error -- it simply cannot be checked,
    # so the caller's own definition stands.
    it "accepts a definition from a caller whose tier exposes none" do
      tierless = Object.new.tap do |tier|
        def tier.ask(_inputs) = Lain::Oracle::Router.definition.answer("model" => "m", "template" => "")
        def tier.model = nil
        def tier.usage = {}
      end

      expect { described_class.new(router: tierless, definition: Lain::Oracle::Router.definition) }
        .not_to raise_error
    end
  end

  # ---- Re-routing mid-session is structurally impossible --------------------

  describe "re-routing mid-session is structurally impossible" do
    it "never hands the router to the spawned Agent -- nothing returned from #run can reach it" do
      run = arm.run("fix the typo", spawn_seam:, grader:)

      expect(run.to_h.values).not_to include(router)
    end

    it "carries no public accessor back to the router or its definition on the arm itself" do
      expect(arm).not_to respond_to(:router)
      expect(arm).not_to respond_to(:definition)
    end

    it "asks the router exactly ONCE per #run -- never again once the child is spawned" do
      allow(router).to receive(:ask).and_call_original

      arm.run("fix the typo", spawn_seam:, grader:)

      expect(router).to have_received(:ask).once
    end
  end
end
