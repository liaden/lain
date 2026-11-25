# frozen_string_literal: true

RSpec.describe Lain::Tools::Subagent::LabelledDisplay do
  let(:sink) { [] }

  def call(**over)
    Lain::Telemetry::ToolCalled.new(tool_use_id: "tu_1", tool: "grep", summary: "x", phase: "start",
                                    outcome: nil, seconds: nil, **over)
  end

  it "stamps its label on a tool call it forwards" do
    described_class.new(sink, label: "m0-review") << call

    expect(sink.map(&:who)).to eq(["m0-review"])
  end

  it "keeps the innermost label when a grandchild's call passes through two displays" do
    inner = described_class.new(sink, label: "grandchild")
    described_class.new(inner, label: "child") << call

    expect(sink.map(&:who)).to eq(["child"])
  end

  it "keeps the innermost label for a call that came up through the inner display" do
    outer = described_class.new(sink, label: "child")
    described_class.new(outer, label: "grandchild") << call

    expect(sink.map(&:who)).to eq(["grandchild"])
  end

  it "stamps its label on a step change it forwards" do
    described_class.new(sink, label: "test_engineer") << Lain::Telemetry::StepChanged.new(step: "write the tests")

    expect(sink.map(&:who)).to eq(["test_engineer"])
  end

  it "forwards any other event untouched" do
    other = Lain::Telemetry::RunAllowance.new(iterations: 3)
    described_class.new(sink, label: "m0-review") << other

    expect(sink).to eq([other])
  end
end
