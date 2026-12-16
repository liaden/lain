# frozen_string_literal: true

require "json"

RSpec.describe Lain::Telemetry::ProxyAdmitted do
  def record(**fields) = described_class.new(host: "huggingface.co", reason: :judge, call: "call-1", **fields)

  def lockfile = record(host: "index.crates.io", reason: :lockfile, source: "Cargo.lock")

  it "journals byte for byte" do
    expect(JSON.generate(record.to_journal))
      .to eq('{"type":"proxy_admitted","host":"huggingface.co","reason":"judge","call":"call-1","source":null}')
  end

  it "names the file that grants a lockfile host" do
    expect(JSON.generate(lockfile.to_journal)).to include('"source":"Cargo.lock"')
    expect(Lain::Telemetry.read(JSON.parse(JSON.generate(lockfile.to_journal)))).to eq(lockfile)
  end

  it "reads back as the value it was written from" do
    line = JSON.parse(JSON.generate(record(reason: :bypass).to_journal))

    expect(Lain::Telemetry.read(line)).to eq(record(reason: :bypass))
  end

  it "carries the spawn that asked and whether the host was foreign to it" do
    line = JSON.parse(JSON.generate(record(spawn: "blake3:abc", foreign: true).to_journal))

    expect(line).to include("spawn" => "blake3:abc", "foreign" => true)
    expect(Lain::Telemetry.read(line)).to eq(record(spawn: "blake3:abc", foreign: true))
  end

  it "is deeply frozen, whatever it was given" do
    expect(record(host: +"huggingface.co", call: +"call-1", reason: +"human")).to be_deeply_frozen
  end

  it "admits for 1 of 4 reasons only" do
    expect(described_class::REASONS).to eq(%i[lockfile judge human bypass])
    expect { record(reason: :because) }.to raise_error(ArgumentError, /reason/)
  end

  it "refuses a record that names no host or no call" do
    expect { record(host: "") }.to raise_error(ArgumentError, /host/)
    expect { record(call: nil) }.to raise_error(ArgumentError, /call/)
  end
end
