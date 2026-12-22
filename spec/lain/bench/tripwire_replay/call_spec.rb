# frozen_string_literal: true

require "fileutils"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe Lain::Bench::TripwireReplay::Call do
  let(:fixtures) { TripwireReplayFixtures::DIR }

  def records(name) = Lain::Journal.records(File.foreach(File.join(fixtures, "#{name}.ndjson"))).to_a

  def joined(name) = described_class.joined(records(name), session: name)

  def by_id(calls) = calls.to_h { [_1.tool_use_id, _1] }

  # The id a runner mints for the block at `index` of the turn `digest`, as the journal stamps it.
  def call_id(digest, index = 0) = Lain::CallContext.mint(turn: digest, index:, tool_use_id: "x").call_id

  def turn(digest, *blocks, type: "turn")
    content = blocks.map { |id, input| { "type" => "tool_use", "id" => id, "name" => "bash", "input" => input } }
    if type == "turn"
      { "type" => "turn", "digest" => digest, "role" => "assistant",
        "content" => content }
    else
      child(digest, content)
    end
  end

  def child(digest, content) = { "type" => "child_turn", "digest" => digest, "payload" => { "content" => content } }

  def ruling(call, id: "x", rung: "surfaces", verdict: "ask", **more)
    { "type" => "escalation", "call_id" => call, "tool_use_id" => id, "tool" => "bash", "rung" => rung,
      "verdict" => verdict }.merge(more)
  end

  it "takes every call a rung ruled, once each, in the order the session ruled them" do
    expect(joined("ask").map(&:tool_use_id)).to eq(%w[tu_1 tu_2 tu_3 tu_4 tu_5 tu_6])
  end

  it "joins a call to its input in a main turn and in a child turn's payload" do
    calls = by_id(joined("ask"))

    expect(calls.fetch("tu_1")).to have_attributes(tool: "bash", input: { "command" => "pwd" },
                                                   requester: "agent", child: false)
    expect(calls.fetch("tu_5")).to have_attributes(tool: "bash", input: { "command" => "ls src" },
                                                   requester: "researcher", child: true)
  end

  it "keeps a ruled call with no tool_use block, reported as unjoined rather than dropped" do
    unjoined = by_id(joined("ask")).fetch("tu_6")

    expect(unjoined).not_to be_joined
    expect(unjoined).to have_attributes(tool: "bash", input: nil)
  end

  it "carries what the session recorded about the call" do
    calls = by_id(joined("ask"))

    expect(calls.fetch("tu_2").decisions).to eq(%w[approve deny])
    expect(calls.fetch("tu_3").decisions).to eq(["deny"])
    expect(calls.fetch("tu_1").landings).to eq("/usr/bin/pwd" => "/usr/lib/coreutils/pwd")
    expect(calls.fetch("tu_4").recorded).to include("rung" => "triage", "verdict" => "deny")
  end

  it "places a call where the session header says it ran" do
    expect(joined("ask").map(&:place).uniq)
      .to eq([Lain::Bench::TripwireReplay::Place.new(cwd: "/home/user/project", root: "/home/user/project",
                                                     home: "/home/user")])
  end

  it "leaves a call unplaced when the header recorded no place" do
    expect(joined("auto").map(&:place).uniq).to eq([nil])
  end

  it "names the judge's recorded ruling and the digest of what it read" do
    judged = by_id(joined("auto")).fetch("tu_1").judged

    expect(judged).to include("rung" => "auto", "verdict" => "allow")
    expect(judged.fetch("prompt_digest")).to start_with("blake3:")
  end

  it "takes the last ruling that did not abstain as the one that decided, wherever the first one sat" do
    id = call_id("t1")
    rulings = [ruling(id, rung: "surfaces", verdict: "allow"), ruling(id, rung: "rules", verdict: "abstain"),
               ruling(id, rung: "remembered", verdict: "deny")]

    expect(described_class.joined([turn("t1", ["x", { "command" => "ls" }]), *rulings], session: "s").first.recorded)
      .to include("rung" => "remembered", "verdict" => "deny")
  end

  describe "a tool_use id two calls share" do
    # The shape a provider that mints its own ids leaves, as Ollama's `ollama-tool-<index>` does each turn.
    let(:records) do
      [turn("t1", ["ollama-tool-0", { "command" => "pwd" }]),
       child("c1", [{ "type" => "tool_use", "id" => "ollama-tool-0", "name" => "bash",
                      "input" => { "command" => "ls src" } }]),
       ruling(call_id("t1"), id: "ollama-tool-0", rung: "rules", verdict: "allow", "requester" => "agent"),
       ruling(call_id("c1"), id: "ollama-tool-0", rung: "surfaces", "requester" => "researcher"),
       { "type" => "exec", "call_id" => call_id("t1"), "tool_use_id" => "ollama-tool-0",
         "plan" => { "stages" => [{ "resolved" => "/usr/bin/pwd", "realpath" => "/usr/lib/pwd" }] }, "observed" => {} },
       { "type" => "park", "park_id" => "p1", "kind" => "approval", "subject" => { "call_id" => call_id("c1") } },
       { "type" => "answer", "park_id" => "p1", "verdict" => "approve", "surface" => "line_editor" }]
    end

    it "keeps each call apart, joined to the block that made it" do
      calls = described_class.joined(records, session: "s")

      expect(calls.map { [_1.input, _1.child, _1.recorded["rung"]] })
        .to eq([[{ "command" => "pwd" }, false, "rules"], [{ "command" => "ls src" }, true, "surfaces"]])
    end

    it "carries each call's own resolution and answers" do
      calls = described_class.joined(records, session: "s")

      expect(calls.map { [_1.landings.keys, _1.decisions] }).to eq([[["/usr/bin/pwd"], []], [[], ["approve"]]])
    end
  end

  it "reads no record that names no call by its tool_use id alone" do
    records = [turn("t1", ["x", { "command" => "ls" }]), ruling(nil).except("call_id")]

    expect(described_class.joined(records, session: "s")).to be_empty
  end

  it "lands every program a stage ran, the wrappers it ran under included" do
    stages = [{ "name" => "ls", "resolved" => "/usr/bin/ls", "realpath" => "/usr/lib/ls",
                "wrappers" => [{ "name" => "env", "resolved" => "/usr/bin/env", "realpath" => "/usr/lib/env",
                                 "wrappers" => [] }] }]
    records = [{ "type" => "exec", "call_id" => "c", "plan" => { "stages" => stages }, "observed" => {} },
               ruling("c", rung: "rules", verdict: "allow")]

    expect(described_class.joined(records, session: "s").first.landings)
      .to eq("/usr/bin/env" => "/usr/lib/env", "/usr/bin/ls" => "/usr/lib/ls")
  end

  it "digests the tool, the input and the directory it ran in" do
    call = by_id(joined("ask")).fetch("tu_1")

    expect(call.digest).to eq(Lain::Canonical.digest(["bash", { "command" => "pwd" }, "/home/user/project"]))
  end

  describe "the scope a human's approval carried" do
    def decided(*extra)
      park = { "type" => "park", "park_id" => "p", "kind" => "approval", "subject" => { "call_id" => "c" } }
      answers = extra.map { { "type" => "answer", "park_id" => "p", "verdict" => "approve" }.merge(_1) }
      described_class.joined([ruling("c"), park, *answers], session: "s").first.decisions
    end

    it "reads a once approval as once, apart from a plain yes" do
      expect(decided({ "scope" => "once" }, {})).to eq(%w[once approve])
    end

    it "reads a record with no scope key as a plain yes" do
      expect(decided({})).to eq(["approve"])
    end

    it "leaves a denial a denial whatever scope the record names" do
      expect(decided({ "verdict" => "deny", "scope" => "once" })).to eq(["deny"])
    end

    it "does not read an answer the clock or a stopped requester gave" do
      expect([decided({ "surface" => "timeout" }), decided({ "surface" => "abandoned" })]).to eq([[], []])
    end

    it "reads the answer to no park as nobody's" do
      orphan = { "type" => "answer", "park_id" => "park-9", "verdict" => "approve", "surface" => "line_editor" }

      expect(described_class.joined([ruling("c"), orphan], session: "s").first.decisions).to eq([])
    end
  end

  # One session written by the real runner, queue, gate, sensitivity layer and bash tool, its turns committed to
  # real timelines, so the ids the writers stamp and the ids the join recomputes are the same ids or this reds.
  describe "a session recorded through today's writers", :seam do
    around do |example|
      Dir.mktmpdir("replay-call") do |dir|
        @root = File.realpath(dir)
        @home = File.join(@root, "home")
        FileUtils.mkdir_p(@home)
        example.run
      end
    end

    let(:io) { StringIO.new }
    let(:journal) { Lain::Journal.new(io:) }
    let(:queue) { Lain::Approval::Parked::Queue.new(journal:, timeout: 30) }
    let(:dangerous) do
      Class.new(Lain::Tool) do
        def name = "dangerous"
        def description = "the dangerous tool"
        def requires_approval? = true
        def input_schema = { type: :object, properties: { text: { type: :string } }, required: [] }
        def perform(_input, _invocation) = Lain::Tool::Result.ok("ran")
      end.new
    end
    let(:toolset) { Lain::Toolset.new([dangerous, Lain::Tools::ReadFile.new, Lain::Tools::Bash.new(journal:)]) }
    let(:policy) do
      Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: @home, cwd: @root, root: @root))
    end
    let(:session) { Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: @root, env: {})) }
    let(:store) { Lain::Dag::Factory.store }
    let(:recorded) do
      main = committed([use("ollama-tool-0", "dangerous", { "text" => "x" }),
                        use("ollama-tool-1", "read_file", { "path" => ".netrc" }),
                        use("ollama-tool-2", "bash", { "command" => "pwd" })])
      kid = committed([use("ollama-tool-0", "dangerous", { "text" => "y" })])
      [*main.to_a.map { Lain::SessionRecord.turn(_1) }, Lain::Telemetry::ChildTurn.from_event(kid.head)]
        .each { journal << _1 }
      play([main, Lain::CallContext::Origin::MAIN],
           [kid, Lain::CallContext::Origin.child(requester: "kid", spawn: "spawn-1")])
      { main: main.head.digest, child: kid.head.digest,
        records: Lain::Journal.records(io.string.lines).to_a }
    end

    def use(id, name, input) = { "type" => "tool_use", "id" => id, "name" => name, "input" => input }

    def committed(blocks) = Lain::Dag::Factory.timeline(store:).commit(role: :assistant, content: blocks)

    def runner(timeline, origin)
      layers = [Lain::Middleware::Sensitivity.new(sensitivity: policy, journal:),
                Lain::Middleware::Gate.new(policy: asking_ladder(queue, tools: toolset, journal:))]
      Lain::Agent::ToolRunner.new(handler: Lain::Effect::Handler::Live.new, toolset:, origin:, journal:,
                                  display: journal, head: -> { timeline.head.digest },
                                  middleware: Lain::Middleware::Stack.new(layers))
    end

    # One reactor for every call, with every memoized helper read before it: a `let` locks a mutex the reactor's
    # fibers cannot release.
    def play(*runs)
      waiting = queue
      steps = runs.map { |timeline, origin| [runner(timeline, origin), timeline.head.body.fetch("content"), session] }
      Sync do |task|
        human = task.async { loop { waiting.dequeue.approve(surface: "tty") } }
        steps.each do |run, blocks, context|
          run.run(Lain::Response.new(content: blocks, stop_reason: :tool_use), context:)
        end
      ensure
        human&.stop
      end
    end

    it "stamps every record the join reads with the id of the block that made the call" do
      by_call = recorded[:records].group_by { _1["call_id"] || _1.dig("subject", "call_id") }
      main = (0..2).map { call_id(recorded[:main], _1) }

      expect(by_call.keys).to include(*main, call_id(recorded[:child]))
      expect(by_call.fetch(main[0]).map { _1["type"] }).to include("escalation", "park")
      expect(by_call.fetch(main[1]).map { _1["type"] }).to include("read_refused")
      expect(by_call.fetch(main[2]).map { _1["type"] }).to include("exec")
    end

    it "carries a call id on each escalation, read refusal and exec record, whoever wrote it" do
      read = recorded[:records].select { %w[escalation read_refused exec].include?(_1["type"]) }

      expect(read).to all(include("call_id" => a_string_starting_with("blake3:")))
    end

    it "joins each call to its own block, the child's call apart from the main one that shares its id" do
      calls = described_class.joined(recorded[:records], session: "s")

      expect(calls.map { [_1.tool, _1.input, _1.child] })
        .to include(["dangerous", { "text" => "x" }, false], ["dangerous", { "text" => "y" }, true],
                    ["read_file", { "path" => ".netrc" }, false], ["bash", { "command" => "pwd" }, false])
      expect(calls.map(&:call_id).uniq.size).to eq(calls.size)
      expect(calls.find { _1.tool == "dangerous" && !_1.child }.decisions).to eq(%w[approve])
    end
  end
end
