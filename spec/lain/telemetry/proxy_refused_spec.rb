# frozen_string_literal: true

require "json"

RSpec.describe Lain::Telemetry::ProxyRefused do
  def record(**fields) = described_class.new(host: "paste.example", klass: :ungranted, call: "call-1", **fields)

  it "journals byte for byte" do
    expect(JSON.generate(record.to_journal))
      .to eq('{"type":"proxy_refused","host":"paste.example","klass":"ungranted","call":"call-1"}')
  end

  it "journals no host for a request that names none" do
    expect(record(host: nil, klass: :malformed).to_journal).to include("host" => nil, "klass" => :malformed)
  end

  it "reads back as the value it was written from" do
    line = JSON.parse(JSON.generate(record.to_journal))

    expect(Lain::Telemetry.read(line)).to eq(record)
  end

  it "is deeply frozen, whatever it was given" do
    expect(record(host: +"paste.example", call: +"call-1")).to be_deeply_frozen
  end

  it "refuses a record that names no class or no call" do
    expect { record(klass: "") }.to raise_error(ArgumentError, /class/)
    expect { record(call: nil) }.to raise_error(ArgumentError, /call/)
  end
end
