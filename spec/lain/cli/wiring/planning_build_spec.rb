# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::CLI::Wiring::PlanningBuild, :seam do
  around do |example|
    Dir.mktmpdir("planning-build") do |dir|
      @home = File.realpath(dir)
      example.run
    end
  end

  let(:root) { File.join(@home, "project").tap { FileUtils.mkdir_p(_1) } }
  let(:paths) { Lain::Paths.new(env: { "XDG_STATE_HOME" => File.join(@home, "state"), "HOME" => @home }) }
  let(:config) { Lain::Config.new(epics: Lain::Config::Epics.new(home: :xdg)) }

  def journal_in_another_session(*records)
    FileUtils.mkdir_p(paths.filing_dir(root:))
    File.open(File.join(paths.filing_dir(root:), "other.ndjson"), "w") do |io|
      journal = Lain::Journal.new(io:)
      records.each { journal.record(_1) }
    end
  end

  it "reads a gate parked in another session's journal as waiting on the planning buffer" do
    graph = Lain::Epic::Graph.new(issues: [Lain::Epic::Issue.new(id: "a", title: "the a issue")])
    Lain::Epic::Home.resolve(config:, paths:, root:, slug: "demo").write_epic(graph)
    journal_in_another_session(Lain::Telemetry::Park.gate(ref: "blake3:a", summary: "ok?", epic_slug: "demo",
                                                          stage: "issue_plan", issue_id: "a"))
    mounted = described_class.mounted(slug: "demo", root:, paths:,
                                      status: Lain::CLI::Epic.new(root:, paths:, config:))

    rows = Lain::Frontend::Neovim::PlanningView.new(epic: mounted).initial

    expect(rows).to include(a_string_matching(/`a`.*waiting/))
  end

  it "leaves out another epic's park" do
    journal_in_another_session(Lain::Telemetry::Park.gate(ref: "blake3:a", summary: "ok?", epic_slug: "other",
                                                          stage: "issue_plan", issue_id: "a"))
    mounted = described_class.mounted(slug: "demo", root:, paths:, status: nil)

    expect(mounted.instance_variable_get(:@records).call("demo")).to be_empty
  end
end
