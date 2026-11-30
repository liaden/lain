# frozen_string_literal: true

require "stringio"

# Names the host it is asked for, the way a page or a file a child reads would.
class SeenHostsProbe < Lain::Tool
  def name = "show"
  def description = "Shows a page."
  def input_schema = { type: :object, properties: { host: { type: :string } }, required: [:host] }

  def perform(input, _invocation) = Lain::Tool::Result.ok("see https://#{input.fetch("host")}/x")
end

# A child runs behind a bare Handler::Live, so its turns and its calls' starts are the only records of
# what it was shown. Every example drives a real Subagent, Scribe and Journal, and asks the live fold and
# the fold over the file the journal wrote.
RSpec.describe "the hosts a child was shown", :seam do
  let(:io) { StringIO.new }
  let(:live) { Lain::Sandbox::SeenHosts::Live.new }
  let(:journal) { Lain::Journal.new(io:).observe(live) }
  let(:context) { Lain::Context.new(model: "m", max_tokens: 256) }
  let(:scribe) do
    Lain::SessionRecord::Scribe.new(journal:, context:, toolset: Lain::Toolset.new([]),
                                    sections: SessionSections.complete)
  end
  let(:store) { Lain::Dag::Factory.store }
  let(:main) { Lain::Sandbox::SeenHosts::MAIN }

  def show(id, host) = tool_response([id, "show", { "host" => host }])

  def spawn_call(id, **input)
    tool_response([id, "subagent", { "prompt" => "go" }.merge(input.transform_keys(&:to_s))])
  end

  def subagent(responses, parent:, tools: [SeenHostsProbe.new], **)
    provider = responses.is_a?(Array) ? Lain::Provider::Mock.new(responses:) : responses
    Lain::Tools::Subagent.new(
      seam: Lain::Tools::Subagent::Seam.new(
        provider:, context_factory: -> { context }, parent:, journal:,
        telemetry: journal, observer: ->(event) { scribe.call(event) }, holder: Lain::Tools::Subagent::Holder.at(2),
        tool_middleware: ToolRegistry::UNGUARDED
      ),
      toolset: Lain::Toolset.new(tools), policy: Lain::Tool::SpawnPolicy.new(only: tools.map(&:name)), **
    )
  end

  def runner(toolset)
    Lain::Agent::ToolRunner.new(handler: Lain::Effect::Handler::Live.new, toolset:, display: journal)
  end

  def journaling(timeline)
    Lain::Middleware::Stack.new([Lain::Middleware::JournalTurns.new(scribe:, timeline:)])
  end

  def chat(responses)
    agent = nil
    tools = [SeenHostsProbe.new, yield(-> { agent.timeline })]
    toolset = Lain::Toolset.new(tools)
    agent = Lain::Agent.new(
      provider: Lain::Provider::Mock.new(responses:), context:, toolset:, tool_runner: runner(toolset),
      timeline: Lain::Dag::Factory.timeline(store:), turn_middleware: journaling(-> { agent.timeline })
    )
    agent.ask("look around")
    scribe.catch_up(agent.timeline)
  end

  def records = Lain::Journal.records(io.string.lines, typed: true).to_a

  def spawns = records.grep(Lain::Telemetry::Message).select { _1.kind == :spawn }.map(&:digest)

  def foreign(host)
    answers = [live.projection, Lain::Sandbox::SeenHosts.over(records)].map do |seen|
      [main, *spawns].map { seen.foreign?(host, lineage: _1) }
    end
    expect(answers.uniq.size).to eq(1), "the live fold and the file disagree: #{answers}"
    answers.first
  end

  it "keeps what 2 children of one label were shown apart, and gives the second what main was shown" do
    chat([spawn_call("m1"), show("m2", "main.example"), spawn_call("m3"), text_response("done")]) do |parent|
      subagent([show("c1", "one.example"), text_response("a"), show("c2", "two.example"), text_response("b")], parent:)
    end

    expect(%w[one.example two.example main.example].map { foreign(_1) })
      .to eq([[false, true, false], [false, false, true], [true, false, true]])
  end

  it "gives a grandchild what its parent child and main were shown, and keeps its own from them" do
    chat([show("m1", "main.example"), spawn_call("m2"), text_response("done")]) do |parent|
      deeper = [show("c1", "child.example"), spawn_call("c2"), show("g1", "grand.example"), text_response("g"),
                text_response("c")]
      provider = Lain::Provider::Mock.new(responses: deeper)
      inner = subagent(provider, parent:)
      subagent(provider, parent:, tools: [SeenHostsProbe.new, inner])
    end

    expect(%w[main.example child.example grand.example].map { foreign(_1) })
      .to eq([[true, true, true], [false, true, true], [false, false, true]])
  end

  it "gives an identical twin, whose turns the scribe writes once, what the first was shown" do
    chat([spawn_call("m1"), spawn_call("m2"), text_response("done")]) do |parent|
      same = [show("same", "one.example"), text_response("a")]
      subagent([*same, *same], parent:)
    end

    expect(records.grep(Lain::Telemetry::ChildTurn).count { _1.payload.to_s.include?("one.example/x") }).to eq(1)
    expect(foreign("one.example")).to eq([false, true, true])
  end

  it "keeps what a stopped child was shown for the spawn that resumes it" do
    chat([spawn_call("m1"), tool_response(["m2", "subagent", { "resume" => "kid", "iterations" => 3 }]),
          text_response("done")]) do |parent|
      stopped = [show("c1", "one.example"), show("c2", "two.example"), show("c3", "two.example")]
      budget = Lain::Budget.ceilings(iterations: 2)
      subagent([*stopped, show("c4", "three.example"), text_response("a")], parent:, announces_as: "kid", budget:)
    end

    expect(%w[one.example two.example three.example].map { foreign(_1) })
      .to eq([[false, true, true], [false, true, true], [false, false, true]])
  end
end
