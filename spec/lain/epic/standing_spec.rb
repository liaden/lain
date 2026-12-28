# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Epic::Standing do
  around do |example|
    Dir.mktmpdir do |tmp|
      @tmp = tmp
      example.run
    end
  end

  def state_home = File.join(@tmp, "state")
  def paths = Lain::Paths.new(env: { "XDG_STATE_HOME" => state_home, "HOME" => state_home })

  def project_at(name, stage)
    File.join(@tmp, name).tap do |root|
      FileUtils.mkdir_p(root)
      File.open(File.join(paths.filing_dir(root:), "one.ndjson"), "w") do |io|
        journal = Lain::Journal.new(io:, clock: -> { "2026-01-01T00:00:00Z" })
        journal.record(Lain::Epic::StageTransition.new(epic_slug: "e", stage:, event: "started"))
      end
    end
  end

  it "reads the stage from the journals of the project it was given" do
    project_at("a", "epic_plan")
    root = project_at("b", "issue_plan")

    standing = described_class.new(paths:, root:, config: Lain::Config.load(root:, paths:))

    expect(standing.stage("e").name).to eq("issue_plan")
  end

  it "reads progress over the epic.md the given config places, here in a trusted repo-mode home" do
    root = File.join(@tmp, "repo")
    FileUtils.mkdir_p(File.join(root, ".lain"))
    File.write(File.join(root, ".lain", "config.rb"), "epics home: :repo\n")
    Lain::Project::Trust.for(project_dir: Lain::ProjectDir.new(root:, paths:), paths:).grant!
    config = Lain::Config.load(root:, paths:)
    graph = Lain::Epic::Graph.new(issues: [Lain::Epic::Issue.new(id: "a", title: "the a issue")])
    Lain::Epic::Home.resolve(config:, paths:, root:, slug: "e").write_epic(graph)

    progress = described_class.new(paths:, root:, config:).progress("e")

    expect(progress.ready.map(&:id)).to eq(["a"])
    expect(File).to exist(File.join(root, ".lain", "epics", "e", "epic.md"))
  end
end
