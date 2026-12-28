# frozen_string_literal: true

require "fileutils"
require "stringio"
require "tmpdir"

RSpec.describe Lain::Epic::Artifacts do
  around do |example|
    Dir.mktmpdir do |tmp|
      @tmp = tmp
      FileUtils.mkdir_p(root)
      example.run
    end
  end

  def root = File.join(@tmp, "project")
  def paths = Lain::Paths.new(env: { "XDG_STATE_HOME" => @tmp, "HOME" => @tmp })
  def config = Lain::Config.new(epics: Lain::Config::Epics.new(home: :xdg, gates: {}))

  def home
    Lain::Epic::Home.resolve(config:, paths:, root:, slug: "alpha").tap do |home|
      issue = Lain::Epic::Issue.new(id: "a", title: "the a issue", subject: "scripts/x.sh", level: "manual")
      home.write_epic(Lain::Epic::Graph.new(issues: [issue]))
      home.issue("a").write("the prose for a\n")
    end
  end

  def commit_sha
    SeedRepo.git(root, "init", "-q")
    SeedRepo.git(root, "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false",
                 "commit", "-q", "--allow-empty", "-m", "work")
    SeedRepo.git(root, "rev-parse", "HEAD").stdout.strip
  end

  def reviewed(*reviews)
    io = StringIO.new
    journal = Lain::Journal.new(io:, clock: -> { "2026-01-01T00:00:00Z" })
    reviews.each do |sha, reads|
      journal.record(Lain::Telemetry::ReviewerReads.new(epic_slug: "alpha", issue_id: "a", sha:, reads:))
    end
    Lain::Journal.records(io.string.each_line).to_a
  end

  it "reads the newer of two journaled reviews into an implementation submission", :seam do
    records = reviewed(["0ld5ha", []], ["c0ffee", %w[x.sh y.sh]])
    artifacts = described_class.new(home:, root:, issue: "a", digest: commit_sha, reviews: -> { records })

    submission = artifacts.submission(Lain::Epic::Stage.new("implementation"))

    expect(submission.reviewer_reads.sha).to eq("c0ffee")
  end
end
