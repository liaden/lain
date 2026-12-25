# frozen_string_literal: true

require "json"
require "stringio"

# LiveReplay re-runs a recorded task against a real provider, SEQUENTIALLY (n:
# sweeps are deferred to a later concurrency choice), and records fresh
# Usage/Journal. The network path is exercised only under :api_integration; the mechanics
# below drive it with Provider::Mock, which never touches the network, so they
# are safe untagged.
RSpec.describe Lain::Bench::LiveReplay do
  let(:toolset) { Lain::Toolset.new([EchoTool.new]) }
  let(:context) { Lain::Context.new(model: "claude-opus-4-8", max_tokens: 1024) }
  let(:journal_io) { StringIO.new }
  let(:journal) { Lain::Journal.new(io: journal_io) }

  def records = journal_records(journal_io)

  describe ".prompts_from" do
    it "extracts only the human asks, skipping tool_result user turns" do
      agent, = record_run([tool_response(["t1", "echo", { "text" => "hi" }]), text_response("done")],
                          toolset:, context:)

      expect(described_class.prompts_from(agent.timeline)).to eq(["please echo hi"])
    end
  end

  describe "#replay" do
    let(:usage) { Lain::Usage.new(input_tokens: 120, output_tokens: 30) }

    let(:live_provider) do
      Lain::Provider::Mock.new(responses: [text_response("pong", usage:, model: "claude-opus-4-8")])
    end

    let(:replay) do
      described_class.new(provider: live_provider, toolset:, context:, journal:)
    end

    it "re-runs the task and returns a fresh Timeline and Usage" do
      result = replay.replay(["say pong"])

      expect(result.timeline.to_a.map(&:role)).to eq(%w[user assistant])
      expect(result.usage.total_tokens).to eq(150)
      expect(result.responses.first.text).to eq("pong")
    end

    it "drives the prompts sequentially, one ask per prompt" do
      replay.replay(["say pong"])
      expect(live_provider.call_count).to eq(1)
    end

    it "records a fresh usage summary to the Journal, priced by the context model" do
      replay.replay(["say pong"])

      summary = records.find { |r| r["type"] == "live_replay" }
      expect(summary).not_to be_nil
      expect(summary.dig("usage", "output_tokens")).to eq(30)
      expect(BigDecimal(summary.fetch("cost"))).to be > 0
    end

    it "records one turn record per prompt" do
      replay.replay(["say pong"])
      expect(records.count { |r| r["type"] == "live_replay_turn" }).to eq(1)
    end

    it "journals the Agent's per-model-call turn_usage records alongside its own turn records" do
      replay.replay(["say pong"])

      turn_usage = records.select { |r| r["type"] == "turn_usage" }
      expect(turn_usage.size).to eq(1)
      expect(journal_io).to include_journal_record("turn_usage", model: "claude-opus-4-8")
      expect(turn_usage.first.dig("usage", "output_tokens")).to eq(30)
    end

    it "renders each ask through the pipeline source it is handed" do
      source = Module.new do
        extend Lain::Agent::PipelineSource::Null

        def self.context_for(base:, **) = base.with_system("rendered by the source")
      end
      described_class.new(provider: live_provider, toolset:, context:, journal:, pipeline_source: source)
                     .replay(["say pong"])

      expect(live_provider.last_request.system.map { _1["text"] }).to eq(["rendered by the source"])
    end

    it "stops under the dollar ceiling it is handed" do
      budget = Lain::Budget.ceilings.with(dollars: BigDecimal("0.000001"))
      capped = described_class.new(provider: live_provider, toolset:, context:, journal:, budget:)

      expect { capped.replay(["say pong"]) }.to raise_error(Lain::Budget::Exceeded, /ceiling is 0.000001/)
    end
  end

  # The one network-touching example: real money, opt-in (LAIN_INTEGRATION=1 + a key),
  # skipped otherwise. It re-runs a trivial recorded task against the API and
  # asserts fresh usage came back and was journaled.
  describe "against the real API", :api_integration do
    it "re-runs the task live and records fresh Usage" do
      require "lain/provider/anthropic"

      replay = described_class.new(
        provider: Lain::Provider::AnthropicReference.new,
        toolset: Lain::Toolset.new([]),
        context: Lain::Context.new(model: "claude-opus-4-8", max_tokens: 16, system: "Reply with one word."),
        journal:
      )

      result = replay.replay(["Reply with the single word: pong"])

      expect(result.usage.total_tokens).to be > 0
      expect(records.find { |r| r["type"] == "live_replay" }).not_to be_nil
    end
  end
end
