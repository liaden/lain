# frozen_string_literal: true

require "stringio"

# Support kept out of the RSpec block (Lint/ConstantDefinitionInBlock).
module PolicySwitchSpecSupport
  # A recording Gate policy (`#call(effect, context) -> Boolean`): answers the
  # scripted verdict and remembers being consulted, so a spec can witness which
  # side of a flip a gated call landed on.
  class RecordingPolicy
    attr_reader :calls

    def initialize(verdict)
      @verdict = verdict
      @calls = []
    end

    def call(effect, context)
      @calls << [effect, context]
      @verdict
    end
  end

  # A ladder of the board's, which answers one agent's copy of itself when asked to be held by that agent's cell.
  class Seatable
    Seated = Struct.new(:cell) do
      def rule(*) = cell
    end

    def rule(_effect, _context) = :board

    def holding(cell) = Seated.new(cell)
  end

  # A Gate policy answering one fixed ruling.
  class RulingPolicy
    def initialize(ruling) = @ruling = ruling
    def rule(_effect, _context) = @ruling
  end
end

RSpec.describe Lain::Approval::Parked::PolicySwitch do
  let(:journal_io) { StringIO.new }
  let(:journal) { Lain::Journal.new(io: journal_io) }
  let(:queue) { PolicySwitchSpecSupport::RecordingPolicy.new(false) }
  let(:switch) { described_class.new(queue, journal:) }

  def flips
    journal_records(journal_io, "policy_switch")
  end

  describe "the delegating slot (Gate's policy duck)" do
    it "answers #call through the current policy" do
      expect(switch.call("effect", "context")).to be(false)
      expect(queue.calls).to eq([%w[effect context]])
    end

    it "routes to the new policy after a switch, and the old one is never consulted again" do
      approve_all = Lain::Middleware::Gate::ApproveAll.new
      switch.switch(approve_all, surface: "tty")

      expect(switch.call("effect", nil)).to be(true)
      expect(queue.calls).to be_empty
    end

    it "restores a previously held policy on a second switch" do
      switch.switch(Lain::Middleware::Gate::ApproveAll.new, surface: "tty")
      switch.switch(queue, surface: "tty")

      expect(switch.call("effect", nil)).to be(false)
      expect(queue.calls.size).to eq(1)
    end

    it "answers #rule through the current policy, before and after a switch" do
      denied = Lain::Approval::Escalation::Ruling.deny(rung: "triage", because: "excluded", final: true)
      switch.switch(PolicySwitchSpecSupport::RulingPolicy.new(denied), surface: "tty")

      expect(switch.rule("effect", nil)).to be(denied)

      switch.switch(Lain::Middleware::Gate::ApproveAll.new, surface: "tty")
      expect(switch.rule("effect", nil)).to be_allow
    end

    # The slot is written AFTER the Gate adapted what it was handed, so it has
    # to adapt what it is handed too, or a bare callable switched in raises out
    # of the tool runner with the model's tool_use unanswered.
    it "gates through a bare callable switched in, rather than raising out of the turn" do
      toolset = Lain::Toolset.new(ToolRegistry.names.map { |name| ToolRegistry.build(name) })
      live = described_class.new(Lain::Middleware::Gate::DenyAll.new, journal:)
      live.switch(->(_e, _c) { false }, surface: "probe")
      gate = Lain::Middleware::Gate.new(policy: live)

      ran = Lain::Effect::Handler::Mock.new { |*| Lain::Tool::Result.ok("RAN") }

      result = dispatch_call("bash", { "command" => "ls" }, toolset:, layers: [gate], handler: ran)

      expect(result).to eq(Lain::Tool::Result.error('approval denied for tool "bash"'))
    end

    it "rules through a bare callable it was built over, and still exposes that callable as current" do
      approving = ->(_e, _c) { true }
      live = described_class.new(approving, journal:)

      expect(live.rule("effect", nil)).to be_allow
      expect(live.current).to be(approving)
    end

    it "answers #call through a policy that answers only #rule" do
      denied = Lain::Approval::Escalation::Ruling.deny(rung: "rules", because: "no")
      switch.switch(PolicySwitchSpecSupport::RulingPolicy.new(denied), surface: "tty")

      expect(switch.call("effect", nil)).to be(false)
    end

    it "exposes the current policy for a caller that must inspect the live side" do
      expect(switch.current).to be(queue)
    end
  end

  describe "the journaled flip (attributed evidence, not incident detail)" do
    it "journals each flip from/to (the model_switch symmetry) with the deciding surface" do
      switch.switch(Lain::Middleware::Gate::ApproveAll.new, surface: "tty")
      switch.switch(queue, surface: "tty")

      expect(flips.map { |record| record.values_at("from", "to") })
        .to eq([%w[recording_policy approve_all], %w[approve_all recording_policy]])
      expect(flips.map { |record| record["surface"] }).to eq(%w[tty tty])
    end

    it "journals nothing at construction -- the initial policy is the wiring's, not a flip" do
      switch
      expect(flips).to be_empty
    end

    # The same rule as the mode switch: the durable record landing commits the
    # flip, whatever a live sink does afterwards, and a durable failure moves
    # nothing.
    it "binds the new policy when a live sink raises after the durable record, then re-raises" do
      sink = Object.new
      def sink.<<(_event) = raise(IOError, "state file write failed")
      held = described_class.new(queue, journal: Lain::CLI::JournalTee.new(journal, sink))
      approving = Lain::Middleware::Gate::ApproveAll.new

      expect { held.switch(approving, surface: "tty") }.to raise_error(IOError)
      expect(held.current).to be(approving)
      expect(flips.size).to eq(1)
    end

    it "leaves the policy in force when the durable write itself fails" do
      journal.close

      expect { switch.switch(Lain::Middleware::Gate::ApproveAll.new, surface: "tty") }
        .to raise_error(Lain::Journal::Closed)
      expect(switch.current).to be(queue)
    end

    # The gate did not change, and a record would say it had.
    it "journals nothing for a switch to the policy already in force" do
      expect(switch.switch(queue, surface: "tty")).to be(queue)
      expect(flips).to be_empty
    end

    # Both approval levels are a ladder of one class, so a flip between them
    # would journal `escalation -> escalation` if the class named it.
    it "names a policy that labels itself by its label" do
      automatic = Lain::Approval::Escalation.new([], journal:, label: "bypass", tools: Lain::Toolset.new([]))
      switch.switch(automatic, surface: "tty")

      expect(flips.map { |record| record.values_at("from", "to") }).to eq([%w[recording_policy bypass]])
    end
  end

  # One agent's view of the slot: its own cell seated on whichever ladder is in force, flips included,
  # with the board's ladders left as they are.
  describe "#holding" do
    let(:board_ladder) { PolicySwitchSpecSupport::Seatable.new }
    let(:other_ladder) { PolicySwitchSpecSupport::RulingPolicy.new(:other) }
    let(:switch) { described_class.new(board_ladder, journal: Lain::Journal.new(io: StringIO.new)) }

    it "asks the ladder in force through the agent's cell, and a flip reaches it" do
      view = switch.holding(:mine)
      asked = [view.rule(:effect, nil)]
      switch.switch(other_ladder, surface: "tty")
      asked << view.rule(:effect, nil)

      expect(asked).to eq(%i[mine other])
      expect(board_ladder.rule(:effect, nil)).to eq(:board)
    end

    it "gives two agents on one board their own cells" do
      expect([switch.holding(:a).rule(:effect, nil), switch.holding(:b).rule(:effect, nil)]).to eq(%i[a b])
    end
  end
end
