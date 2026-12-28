# frozen_string_literal: true

RSpec.describe Lain::Journal::Projection::AgentStates do
  telemetry = Lain::Telemetry
  main = Lain::AgentStates::MAIN
  child = "blake3:#{"c" * 64}"
  other = "blake3:#{"d" * 64}"
  digest = ->(letter) { "blake3:#{letter * 64}" }

  spawn_of = lambda do |id|
    telemetry::Message.new(digest: id, kind: :spawn, from: "main", to: "reviewer",
                           payload: { "role" => "reviewer", "lifecycle" => "launched" },
                           causal_parents: [], correlation: nil)
  end
  completion = lambda do |id, lifecycle|
    telemetry::Message.new(digest: digest.call("9"), kind: :message, from: "reviewer", to: "main",
                           payload: { "lifecycle" => lifecycle }, causal_parents: [id], correlation: nil)
  end
  progress = ->(id) { telemetry::ChildProgress.new(spawn: id, turns: 1) }
  request = lambda do |requester = nil|
    telemetry::RequestSent.new(digest: digest.call("e"), payload: {}, stream: true, extra: {},
                               prefix_digests: nil, prefix_chain_version: nil, requester:)
  end
  settled = telemetry::AskSettled.new(head: digest.call("f"), stop_reason: "end_turn", turns: 1, seconds: 1.0)
  interrupted = telemetry::RunInterrupted.new(head: nil, reason: :interrupted)
  wait_of = lambda do |id, spawn, summary: "bash"|
    subject = { "type" => "call", "tool_use_id" => id, "tool" => "bash", "requester" => "reviewer" }
    telemetry::Park.new(park_id: "park-#{id}", kind: "approval", summary:, subject:, spawn:)
  end
  answer = lambda do |id|
    telemetry::Answer.new(park_id: "park-#{id}", verdict: "approve", surface: "line_editor", answered_by: "human",
                          latency: 0.0, scope: "project")
  end
  states = ->(*records) { described_class.over(records).agents.to_h { [_1.id, _1.state] } }

  it "starts with main idle" do
    expect(described_class.unit.agents.map(&:to_h)).to eq([{ id: main, state: :idle, what: nil, failure: nil,
                                                             reset_at: nil, waits: [], iterations: nil,
                                                             ceiling: nil }])
  end

  it "blocks the child a wait names and not main" do
    fold = described_class.over([spawn_of.call(child), wait_of.call("call_c1", child, summary: "rm -rf build")])

    expect([fold.agents.map(&:to_h), fold.rollup]).to eq(
      [
        [{ id: main, state: :idle, what: nil, failure: nil, reset_at: nil, waits: [], iterations: nil, ceiling: nil },
         { id: child, state: :blocked, what: "rm -rf build", failure: nil, reset_at: nil,
           waits: [Lain::Journal::Projection::Waits::Wait.new(ref: "call_c1", kind: "approval", agent: child,
                                                              summary: "rm -rf build", requester: "reviewer",
                                                              tool: "bash")],
           iterations: nil, ceiling: nil }], :blocked
      ]
    )
  end

  it "takes main from working to done to idle on the human's sight" do
    seen = Lain::AgentStates::Seen.new(agent: main)

    trail = [request.call, settled, seen]

    expect(trail.each_index.map { |at| states.call(*trail.first(at + 1))[main] })
      .to eq(%i[working done idle])
  end

  it "does not make main working for the judge or the summarizer" do
    expect(states.call(request.call("judge"), request.call("summarizer"))).to eq(main => :idle)
  end

  it "makes a child done on its terminal completion" do
    expect(states.call(spawn_of.call(child), progress.call(child),
                       completion.call(child, "stopped"))[child]).to eq(:done)
  end

  it "keeps a child working on a settled reply" do
    expect(states.call(spawn_of.call(child), completion.call(child, "settled"))[child]).to eq(:working)
  end

  it "names a finished child by its spawn's role, and no agent before or besides that" do
    working = described_class.over([spawn_of.call(child)])
    finished = described_class.over([spawn_of.call(child), completion.call(child, "stopped"), request.call, settled])

    expect([working, finished].map { |fold| fold.agents.map(&:what) }).to eq([[nil, nil], [nil, "reviewer"]])
  end

  it "reads a spawn whose payload is nil as a child with no role" do
    bare = telemetry::Message.new(digest: child, kind: :spawn, from: "main", to: nil, payload: nil,
                                  causal_parents: [], correlation: nil)
    fold = described_class.over([bare, completion.call(child, "stopped")])

    expect(fold.agents.map(&:to_h)).to include({ id: child, state: :done, what: nil, failure: nil, reset_at: nil,
                                                 waits: [], iterations: nil, ceiling: nil })
  end

  it "rolls up blocked over working and done" do
    fold = described_class.over([request.call, spawn_of.call(child), completion.call(child, "stopped"),
                                 spawn_of.call(other), wait_of.call("call_d1", other)])

    expect(fold.rollup).to eq(:blocked)
  end

  it "rolls up working over done and done over idle" do
    expect([states.call, described_class.over([spawn_of.call(child), completion.call(child, "stopped")]).rollup,
            described_class.over([spawn_of.call(child), completion.call(child, "stopped"), request.call]).rollup])
      .to eq([{ main => :idle }, :done, :working])
  end

  it "leaves main idle when the last record is an interrupt read back from a file" do
    line = JSON.parse(JSON.generate(interrupted.to_journal))
    untyped = telemetry.read(line, strict: false)

    expect(states.call(request.call, untyped)).to eq(main => :idle)
  end

  it "leaves a done child done when its spawn repeats" do
    expect(states.call(spawn_of.call(child), completion.call(child, "stopped"), spawn_of.call(child))[child])
      .to eq(:done)
  end

  it "keeps a child done when progress arrives after its completion" do
    expect(states.call(spawn_of.call(child), completion.call(child, "stopped"), progress.call(child))[child])
      .to eq(:done)
  end

  it "makes a child done on a completion with a result and a terminal mark" do
    answered = telemetry::Message.new(digest: digest.call("8"), kind: :message, from: "reviewer", to: "main",
                                      payload: { "result" => "ok", "lifecycle" => "stopped" },
                                      causal_parents: [child], correlation: nil)

    expect(states.call(spawn_of.call(child), answered)[child]).to eq(:done)
  end

  it "does not end a child on a completion with a result and no lifecycle mark" do
    bare = telemetry::Message.new(digest: digest.call("8"), kind: :message, from: "reviewer", to: "main",
                                  payload: { "result" => "ok" }, causal_parents: [child], correlation: nil)

    expect(states.call(spawn_of.call(child), bare)[child]).to eq(:working)
  end

  it "makes main done when the ask ended on a reply or provider failure, so the human away is told" do
    failures = %i[max_tokens transport stalled_stream quota].map do |reason|
      states.call(request.call, telemetry::RunInterrupted.new(head: nil, reason:))[main]
    end

    expect(failures).to all(eq(:done))
  end

  it "keeps main idle for each stop the human made" do
    human = %i[interrupted grace_expired stopped].map do |reason|
      states.call(request.call, telemetry::RunInterrupted.new(head: nil, reason:))[main]
    end

    expect(human).to all(eq(:idle))
  end

  it "makes main done for a failure read back from a file" do
    line = JSON.parse(JSON.generate(telemetry::RunInterrupted.new(head: nil, reason: :max_tokens).to_journal))

    expect(states.call(request.call, telemetry.read(line, strict: false))).to eq(main => :done)
  end

  describe "a child's pause at a usage limit" do
    pause = telemetry::RunInterrupted.new(head: nil, reason: :quota, spawn: child, paused: true)
    from_file = ->(record) { telemetry.read(JSON.parse(JSON.generate(record.to_journal)), strict: false) }

    it "keeps the child working and leaves main as it was" do
      expect(states.call(spawn_of.call(child), pause)).to eq(main => :idle, child => :working)
      expect(states.call(request.call, settled, spawn_of.call(child), pause)).to eq(main => :done, child => :working)
    end

    it "carries no failure onto main" do
      expect(described_class.over([request.call, spawn_of.call(child), pause]).agents.first.failure).to be_nil
    end

    it "leaves main's own failure as main's, not the child's limit" do
      failed = telemetry::RunInterrupted.new(head: nil, reason: :transport)

      expect(described_class.over([request.call, failed, spawn_of.call(child), pause]).agents.first.failure)
        .to eq("transport")
    end

    it "folds alike when read back from a file" do
      expect(states.call(spawn_of.call(child), from_file.call(pause))).to eq(main => :idle, child => :working)
    end

    it "still reads a quota stop with no spawn, the older shape, as main's" do
      old = from_file.call(telemetry::RunInterrupted.new(head: nil, reason: :quota))

      expect(states.call(request.call, spawn_of.call(child), old)).to eq(main => :done, child => :working)
    end
  end

  describe "a child's stop at a usage limit" do
    stop = telemetry::RunInterrupted.new(head: nil, reason: :quota, spawn: child, reset_at: "2026-11-24T11:00:00Z")
    from_file = ->(record) { telemetry.read(JSON.parse(JSON.generate(record.to_journal)), strict: false) }
    stopped_child = ->(*records) { described_class.over(records).agents.find { _1.id == child } }

    it "makes the child stopped, with what stopped it and when it resumes, and main as it was" do
      fold = described_class.over([spawn_of.call(child), stop])

      expect([states.call(spawn_of.call(child), stop), stopped_child.call(spawn_of.call(child), stop).to_h,
              fold.agents.first.failure])
        .to eq([{ main => :idle, child => :stopped },
                { id: child, state: :stopped, what: "reviewer", failure: "quota",
                  reset_at: "2026-11-24T11:00:00Z", waits: [], iterations: nil, ceiling: nil }, nil])
    end

    it "names only the reason when the provider's words name no window" do
      plain = telemetry::RunInterrupted.new(head: nil, reason: :transport, spawn: child)

      expect(stopped_child.call(spawn_of.call(child), plain).failure).to eq("transport")
    end

    it "folds alike when read back from a file" do
      expect(described_class.over([spawn_of.call(child), from_file.call(stop)]).agents)
        .to eq(described_class.over([spawn_of.call(child), stop]).agents)
    end

    it "works again on its next progress, and stays done once finished" do
      expect([states.call(spawn_of.call(child), stop, progress.call(child))[child],
              states.call(spawn_of.call(child), completion.call(child, "stopped"), stop)[child]])
        .to eq(%i[working done])
    end

    it "stays stopped when the failure that follows is told to the parent" do
      failed = completion.call(child, "failed")

      expect(states.call(spawn_of.call(child), stop, failed)[child]).to eq(:stopped)
    end

    it "is blocked while it waits on the human, whatever stopped it" do
      expect(states.call(spawn_of.call(child), stop, wait_of.call("call_c1", child))[child]).to eq(:blocked)
    end

    it "rolls up below blocked and above working" do
      expect([described_class.over([request.call, spawn_of.call(child), stop]).rollup,
              described_class.over([spawn_of.call(child), stop, spawn_of.call(other),
                                    wait_of.call("call_d1", other)]).rollup])
        .to eq(%i[stopped blocked])
    end

    it "is not a stop the human made, which leaves the child working" do
      human = telemetry::RunInterrupted.new(head: nil, reason: :interrupted, spawn: child)

      expect(states.call(spawn_of.call(child), human)[child]).to eq(:working)
    end
  end

  describe "main's pause at a usage limit" do
    pause = telemetry::RunInterrupted.new(head: nil, reason: :quota, reset_at: "2026-11-01T10:00:00Z", paused: true)
    stopped = telemetry::RunInterrupted.new(head: nil, reason: :stopped)
    from_file = ->(record) { telemetry.read(JSON.parse(JSON.generate(record.to_journal)), strict: false) }
    main_after = ->(*records) { described_class.over(records).agents.first.to_h.slice(:state, :failure) }

    it "keeps main working through the wait, and done with no failure once it resumes and settles" do
      expect(main_after.call(request.call, pause)).to eq(state: :working, failure: nil)
      expect(main_after.call(request.call, pause, request.call, settled)).to eq(state: :done, failure: nil)
    end

    it "ends idle, not failed, when the human stops the wait" do
      expect(main_after.call(request.call, pause, stopped)).to eq(state: :idle, failure: nil)
    end

    it "folds alike when read back from a file" do
      expect(main_after.call(request.call, from_file.call(pause))).to eq(state: :working, failure: nil)
    end

    it "still reads a final quota stop as main's failure" do
      final = telemetry::RunInterrupted.new(head: nil, reason: :quota, reset_at: "2026-11-01T10:00:00Z")

      expect(main_after.call(request.call, pause, final)).to eq(state: :done, failure: "quota")
    end
  end

  describe "why a failed ask failed" do
    failed = telemetry::RunInterrupted.new(head: nil, reason: :max_tokens)
    agent_after = ->(*records) { described_class.over(records).agents.first }
    read_back = lambda do |record|
      telemetry.read(JSON.parse(JSON.generate(record.to_journal)), strict: false)
    end

    it "is carried on the done agent" do
      expect(agent_after.call(request.call, failed).failure).to eq("max_tokens")
    end

    it "is dropped when the next ask settles" do
      expect(agent_after.call(request.call, failed, request.call, settled).failure).to be_nil
    end

    it "is replaced by a later stop the human made" do
      stopped = telemetry::RunInterrupted.new(head: nil, reason: :stopped)

      expect(agent_after.call(request.call, failed, request.call, stopped).failure).to be_nil
    end

    it "is carried when the failure is read back from a file" do
      expect(agent_after.call(request.call, read_back.call(failed)).failure).to eq("max_tokens")
    end

    it "is nothing for an ask that settled" do
      expect(agent_after.call(request.call, settled).failure).to be_nil
    end
  end

  it "reads a record with a null reason back as a failure without raising" do
    line = JSON.parse(JSON.generate(telemetry::RunInterrupted.new(head: nil).to_journal)).merge("reason" => nil)

    expect(states.call(request.call, telemetry.read(line, strict: false))).to eq(main => :done)
  end

  it "ends working on an interrupt" do
    expect(states.call(request.call, interrupted)).to eq(main => :idle)
  end

  it "unblocks an agent whose wait is decided" do
    expect(states.call(spawn_of.call(child), wait_of.call("call_c1", child), answer.call("call_c1"))[child])
      .to eq(:working)
  end

  it "clears one done agent on Seen and every done agent on a nil Seen" do
    done = [spawn_of.call(child), completion.call(child, "stopped"), spawn_of.call(other),
            completion.call(other, "failed")]
    one = described_class.over([*done, Lain::AgentStates::Seen.new(agent: child)])
    every = described_class.over([*done, Lain::AgentStates::Seen.new(agent: nil)])

    done_ids = ->(fold) { fold.agents.select { _1.state == :done }.map(&:id) }

    expect([one, every, described_class.over(done)].map(&done_ids)).to eq([[other], [], [child, other]])
  end

  describe "read back from a file" do
    t2 = File.join(__dir__, "../../../fixtures/waits/closing_records.ndjson")
    fixture = File.join(__dir__, "../../../fixtures/waits/agent_states.ndjson")
    read = lambda do |path|
      File.readlines(path).map { |line| telemetry.read(JSON.parse(line), strict: false) }
    end

    it "reads the child's completion as a Telemetry::Message" do
      expect(read.call(fixture).grep(telemetry::Message).map(&:kind)).to eq(%i[spawn message])
    end

    it "folds the same states as the live objects" do
      live = [spawn_of.call(child), progress.call(child), wait_of.call("call_c1", child),
              answer.call("call_c1"),
              completion.call(child, "stopped"), request.call, interrupted, request.call, settled]

      expect(described_class.over([*read.call(t2), *read.call(fixture)]).agents)
        .to eq(described_class.over([*read.call(t2), *live]).agents)
    end

    it "ends with main and the child done" do
      expect(described_class.over([*read.call(t2), *read.call(fixture)]).agents.map(&:state)).to eq(%i[done done])
    end
  end

  describe "how far a child got" do
    reading = ->(*records) { described_class.over(records).agents.find { _1.id == child } }
    ran = lambda do |iterations, ceiling|
      telemetry::ChildProgress.new(spawn: child, turns: iterations * 2, iterations:, ceiling:)
    end

    it "reports the iterations and the ceiling of the last row that knew them" do
      agent = reading.call(spawn_of.call(child), ran.call(0, 25), progress.call(child), ran.call(7, 25),
                           telemetry::ChildProgress.new(spawn: child, turns: 15, head: digest.call("1")))

      expect([agent.iterations, agent.ceiling]).to eq([7, 25])
    end

    it "keeps them on a child that has finished" do
      agent = reading.call(spawn_of.call(child), ran.call(7, 25), completion.call(child, "stopped"))

      expect([agent.state, agent.iterations, agent.ceiling]).to eq([:done, 7, 25])
    end

    it "keeps them beside what stopped a child" do
      stop = telemetry::RunInterrupted.new(head: nil, reason: :ceiling, spawn: child)
      agent = reading.call(spawn_of.call(child), ran.call(7, 25), stop)

      expect([agent.state, agent.failure, agent.iterations, agent.ceiling]).to eq([:stopped, "ceiling", 7, 25])
    end

    it "reads nothing where no row has told them, and main never has any" do
      fold = described_class.over([spawn_of.call(child), progress.call(child)]).agents

      expect(fold.map { [_1.iterations, _1.ceiling] }).to eq([[nil, nil], [nil, nil]])
    end

    it "folds alike read back from a file" do
      row = JSON.parse(JSON.generate(ran.call(7, 25).to_journal))
      from_file = telemetry.read(row, strict: false)

      expect(described_class.over([spawn_of.call(child), from_file]).agents.last.iterations).to eq(7)
    end
  end

  describe "the laws" do
    include_examples "an incremental fold", projection: described_class,
                                            population: -> { [[spawn_of.call(child), request.call, settled]] }
  end
end
