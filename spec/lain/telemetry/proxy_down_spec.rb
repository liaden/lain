# frozen_string_literal: true

require "json"

RSpec.describe Lain::Telemetry::ProxyDown do
  def record(**fields) = described_class.new(call: "call-1", restarted: true, **fields)

  it "journals byte for byte" do
    expect(JSON.generate(record.to_journal)).to eq('{"type":"proxy_down","call":"call-1","restarted":true}')
  end

  it "journals a restart that failed as false" do
    expect(record(restarted: false).to_journal).to include("restarted" => false)
  end

  it "reads back as the value it was written from" do
    line = JSON.parse(JSON.generate(record.to_journal))

    expect(Lain::Telemetry.read(line)).to eq(record)
  end

  it "is deeply frozen, whatever it was given" do
    expect(record(call: +"call-1")).to be_deeply_frozen
  end

  it "refuses a record that names no call, or whose restart is neither true nor false" do
    expect { record(call: nil) }.to raise_error(ArgumentError, /call/)
    expect { record(restarted: nil) }.to raise_error(ArgumentError, /restarted/)
  end
end
