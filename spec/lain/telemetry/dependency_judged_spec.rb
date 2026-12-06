# frozen_string_literal: true

require "json"

RSpec.describe Lain::Telemetry::DependencyJudged do
  def record(**fields)
    described_class.new(ecosystem: :cargo, name: "serde", version: "1.0.200", previous: "1.0.100", verdict: :approved,
                        by: :judge, reason: :popular, downloads: 2_000_000, first_published: "2015-01-01T00:00:00Z",
                        version_published: "2024-05-01T00:00:00Z", call: "call-1", **fields)
  end

  it "journals byte for byte, with the facts the answer read" do
    expect(JSON.generate(record.to_journal)).to eq(
      '{"type":"dependency_judged","ecosystem":"cargo","name":"serde","version":"1.0.200","previous":"1.0.100",' \
      '"verdict":"approved","by":"judge","reason":"popular","downloads":2000000,' \
      '"first_published":"2015-01-01T00:00:00Z","version_published":"2024-05-01T00:00:00Z","call":"call-1"}'
    )
  end

  it "reads back as the value it was written from, facts unread included" do
    unread = record(verdict: :parked, by: :lain, reason: :unread, downloads: nil, first_published: nil,
                    version_published: nil, previous: nil)

    expect(Lain::Telemetry.read(JSON.parse(JSON.generate(unread.to_journal)))).to eq(unread)
  end

  it "is deeply frozen, whatever it was given" do
    expect(record(name: +"serde", call: +"call-1")).to be_deeply_frozen
  end

  it "accepts a human's yes that was dropped because the package had gone, as parked for the reason gone" do
    expect(record(verdict: :parked, by: :human, reason: :gone)).to have_attributes(verdict: :parked, reason: :gone)
  end

  it "refuses a typo in a closed field" do
    expect { record(ecosystem: :pip) }.to raise_error(ArgumentError, /ecosystem/)
    expect { record(verdict: :maybe) }.to raise_error(ArgumentError, /verdict/)
    expect { record(by: :nobody) }.to raise_error(ArgumentError, /by/)
    expect { record(reason: :because) }.to raise_error(ArgumentError, /reason/)
  end

  it "refuses a record that names no package or call" do
    expect { record(name: "") }.to raise_error(ArgumentError, /name/)
    expect { record(call: nil) }.to raise_error(ArgumentError, /call/)
  end
end
