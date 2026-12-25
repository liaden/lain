# frozen_string_literal: true

require "json"

RSpec.describe Lain::Telemetry::ClosureRecord do
  subject(:record) do
    described_class.new(closure_digest: "blake3:c", step_id: "s1", plan_digest: "blake3:p")
  end

  it "prints its journal line" do
    expect(JSON.generate(record.to_journal)).to eq(
      '{"type":"closure_record","closure_digest":"blake3:c","step_id":"s1","plan_digest":"blake3:p"}'
    )
  end

  it "is shareable when built from mutable input" do
    mutable = described_class.new(closure_digest: +"blake3:c", step_id: +"s1", plan_digest: +"blake3:p")

    expect(mutable).to be_deeply_frozen
  end

  it "refuses a record naming no closure" do
    expect do
      described_class.new(closure_digest: nil, step_id: "s1", plan_digest: "blake3:p")
    end.to raise_error(ArgumentError, /closure_digest must name the closure/)
  end
end
