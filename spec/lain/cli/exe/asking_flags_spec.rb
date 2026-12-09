# frozen_string_literal: true

RSpec.describe Lain::CLI::Exe::AskingFlags do
  it "tells a headless run that its wrappers are read through and what it refuses" do
    expect(described_class::HEADLESS)
      .to include("env, timeout, nice, time, nohup, stdbuf, setsid and ionice are read through to the command they run")
      .and include("a bash call that runs a file this run wrote")
      .and include("sh -c, an interpreter's -c, -m or stdin")
    expect(described_class::HEADLESS).not_to include("drop the wrapper")
  end
end
