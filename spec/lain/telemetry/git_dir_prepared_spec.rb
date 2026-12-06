# frozen_string_literal: true

require "json"

RSpec.describe Lain::Telemetry::GitDirPrepared do
  subject(:record) { described_class.new(path: "/repo/.git/config.worktree") }

  it "journals byte for byte as a git_dir_prepared record" do
    expect(JSON.generate(record.to_journal)).to eq('{"type":"git_dir_prepared","path":"/repo/.git/config.worktree"}')
  end

  it "reads back as the value it was written from" do
    expect(Lain::Telemetry.read(JSON.parse(JSON.generate(record.to_journal)))).to eq(record)
  end

  it "is deeply frozen when built from mutable input" do
    expect(described_class.new(path: +"/repo/.git/config.worktree")).to be_deeply_frozen
  end

  it "refuses a missing path, naming it" do
    expect { described_class.new }.to raise_error(ArgumentError, /path/)
  end
end
