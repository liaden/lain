# frozen_string_literal: true

# The record that the sandbox read a git config and took out what git would run, and the ctime it left on the file.
RSpec.describe Lain::Telemetry::ConfigVetted do
  subject(:record) { described_class.new(path: "/srv/project/sub/.git/config", ctime: 1_700_000_000_123_456_789) }

  it "journals byte for byte with every field set" do
    expect(JSON.generate(record.to_journal))
      .to eq('{"type":"config_vetted","path":"/srv/project/sub/.git/config","ctime":1700000000123456789}')
  end

  it "reads back as the record it was written from" do
    expect(Lain::Telemetry.read(JSON.parse(JSON.generate(record.to_journal)))).to eq(record)
  end

  it "is deeply frozen when built from mutable input" do
    expect(described_class.new(path: +"/srv/project/.git/config", ctime: 1)).to be_deeply_frozen
  end

  it "refuses a ctime that is not a whole number of nanoseconds" do
    expect { described_class.new(path: "/srv/project/.git/config", ctime: "soon") }
      .to raise_error(ArgumentError, /soon/)
  end
end
