# frozen_string_literal: true

require "tmpdir"

RSpec.describe Lain::Epic::Digests do
  around do |example|
    Dir.mktmpdir do |tmp|
      @tmp = tmp
      example.run
    end
  end

  def paths = Lain::Paths.new(env: { "XDG_STATE_HOME" => @tmp, "HOME" => @tmp })
  def config = Lain::Config.new(epics: Lain::Config::Epics.new(home: :xdg, gates: {}))
  def home = Lain::Epic::Home.resolve(config:, paths:, root: @tmp, slug: "alpha")

  # A literal, because an approval already journaled is matched against this address.
  it "digests a research artifact to the same address its gates were approved at" do
    home.research.write("the research, pinned before a move\n")

    digest = described_class.new(config:, paths:, root: @tmp).digest("alpha", "research", nil)

    expect(digest).to eq("blake3:3e7f09cc6340a377643ecd8f188c70c9b194aee4a16f0171260e8301158261b5")
  end

  it "digests an issue-scoped stage as the named issue's artifact" do
    home.write_epic(Lain::Epic::Graph.new(issues: [Lain::Epic::Issue.new(id: "a", title: "the a issue")]))
    home.issue("a").write("the prose for a\n")
    view = Lain::Epic::IssueView.read(home, "a")

    digest = described_class.new(config:, paths:, root: @tmp).digest("alpha", "issue_plan", "a")

    expect(digest).to eq(Lain::Epic::Submission.issue_plan(view:, slug: "alpha", issue_id: "a").digest)
  end
end
