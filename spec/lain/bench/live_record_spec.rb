# frozen_string_literal: true

require "tmpdir"

# The end-to-end record path: `qa-lain bench record` against the REAL API, twice,
# into a tmpdir -- then the same variance path the fixtures exercise offline.
# Real money on every run, so it is :api_integration-gated (LAIN_INTEGRATION=1 + a key)
# exactly like the other live differentials; spec/support/tags.rb skips it otherwise.
RSpec.describe "qa-lain bench record, live", :api_integration do
  in_tmpdir(:@root)
  it "records two live sessions of a one-line echo task that load and report variance" do
    in_tmpdir do |tmp|
      taskfile = File.join(tmp, "task.txt")
      File.write(taskfile, "Reply with the single word: pong\n")
      out = File.join(tmp, "sessions")

      # No model: in the backend options -- the run exercises the anthropic
      # provider's own default, the same one the exe flag falls through to.
      cli = Lain::Bench::CLI.new
      backend = Lain::CLI::Backend.new({ provider: "anthropic", max_tokens: 64 }, root: @root)
      paths = cli.record(taskfile:, runs: 2, out:, backend:, system: "Reply with one word.")

      expect(paths.size).to eq(2)
      recordings = paths.map { |path| Lain::Bench::Session.load(path) }
      expect(recordings.map { |recording| recording.baseline.size }).to all(be >= 1)

      report = cli.variance_report([out])
      expect(report).to include("== Determinism", "== Divergence", "== Distribution ==")
    end
  end
end
