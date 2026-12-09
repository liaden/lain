# frozen_string_literal: true

# The record that a package manager's call built a virtualenv's bin entry, and the ctime it left there.
RSpec.describe Lain::Telemetry::VenvBuilt do
  subject(:record) do
    described_class.new(tool_use_id: "tu_sync", path: "/srv/project/.venv/bin/pytest", ctime: 1_700_000_000_123_456_789)
  end

  it "journals byte for byte with every field set" do
    expect(JSON.generate(record.to_journal))
      .to eq('{"type":"venv_built","tool_use_id":"tu_sync","path":"/srv/project/.venv/bin/pytest",' \
             '"ctime":1700000000123456789}')
  end

  it "reads back as the record it was written from" do
    expect(Lain::Telemetry.read(JSON.parse(JSON.generate(record.to_journal)))).to eq(record)
  end

  it "is deeply frozen when built from mutable input" do
    expect(described_class.new(tool_use_id: +"tu_sync", path: +"/srv/project/.venv/bin/pytest", ctime: 1))
      .to be_deeply_frozen
  end

  it "refuses a ctime that is not a whole number of nanoseconds" do
    expect { described_class.new(tool_use_id: "tu_sync", path: "/srv/project/.venv/bin/pytest", ctime: "soon") }
      .to raise_error(ArgumentError, /soon/)
  end
end
