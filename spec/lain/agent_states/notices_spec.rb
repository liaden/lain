# frozen_string_literal: true

require "async"

RSpec.describe Lain::AgentStates::Notices do
  telemetry = Lain::Telemetry
  digest = ->(letter) { "blake3:#{letter * 64}" }
  request = telemetry::RequestSent.new(digest: digest.call("e"), payload: {}, stream: true, extra: {},
                                       prefix_digests: nil, prefix_chain_version: nil, requester: nil)
  settled = telemetry::AskSettled.new(head: digest.call("f"), stop_reason: "end_turn", turns: 1, seconds: 1.0)

  let(:now) { [1000.0] }
  let(:clock) { class_double(Time).tap { |c| allow(c).to receive(:now) { now.first } } }
  let(:sent) { [] }
  let(:notifier) do
    log = sent
    Object.new.tap { |n| n.define_singleton_method(:notify) { |note| log << note } }
  end
  let(:layers) { Lain::Mode::LayerSet.new }
  let(:probes) { [] }
  let(:answer) { [false] }
  let(:window) do
    asked = probes
    reply = answer
    Object.new.tap do |f|
      f.define_singleton_method(:focused?) do
        asked << :asked
        reply.first
      end
    end
  end
  let(:run_clock) { instance_double(Lain::RunClock, elapsed: 0.0) }
  let(:tracker) { Lain::AgentStates::Tracker.new(clock: run_clock) }

  def notices(delay: 30, poll: 1)
    described_class.new(tracker:, notifier:, focus: window, delay:, layers: -> { layers }, clock:, poll:)
  end

  def change(tracker, agent)
    tracker.send(:tell, Lain::AgentStates::Tracker::Change.new(rollup: agent.state, agent:, since: 0.0))
  end

  def blocked(id = "main", what = "approve bash")
    Lain::Journal::Projection::AgentStates::Agent.new(id:, state: :blocked, what:)
  end

  def done(id = "main") = Lain::Journal::Projection::AgentStates::Agent.new(id:, state: :done, what: nil)

  def working(id = "main") = Lain::Journal::Projection::AgentStates::Agent.new(id:, state: :working, what: nil)

  def failed(why, id = "main")
    Lain::Journal::Projection::AgentStates::Agent.new(id:, state: :done, what: nil, failure: why)
  end

  it "says a failed ask failed, and why, where a finished one says done" do
    subject = notices
    change(tracker, failed("max_tokens"))
    now[0] += 31
    subject.tick

    expect(sent).to eq(["failed: main (max_tokens)"])
  end

  it "sends nothing while main waits out a usage limit" do
    subject = notices
    tracker << request
    tracker << telemetry::RunInterrupted.new(head: nil, reason: :quota, reset_at: "2026-11-01T10:00:00Z", paused: true)
    now[0] += 31
    subject.tick

    expect(sent).to eq([])
  end

  it "says a child stopped at a usage limit is stopped, names who and when it resumes" do
    subject = notices
    spawned = telemetry::Message.new(digest: digest.call("c"), kind: :spawn, from: "main", to: "test_engineer",
                                     payload: { "role" => "test_engineer" }, causal_parents: [], correlation: nil)
    tracker << spawned << telemetry::RunInterrupted.new(head: nil, reason: :quota, spawn: digest.call("c"),
                                                        reset_at: "2026-11-24T11:00:00Z")
    now[0] += 31
    with_env("TZ" => "UTC") { subject.tick }

    expect(sent).to eq(["stopped: test_engineer (quota, resumes 11:00)"])
  end

  it "says a stop with no known reset without a time" do
    subject = notices
    change(tracker, Lain::Journal::Projection::AgentStates::Agent.new(id: "c", state: :stopped, what: "reviewer",
                                                                      failure: "transport"))
    now[0] += 31
    subject.tick

    expect(sent).to eq(["stopped: reviewer (transport)"])
  end

  it "never names a finished child by its digest" do
    subject = notices
    bare = telemetry::Message.new(digest: digest.call("c"), kind: :spawn, from: "main", to: nil, payload: nil,
                                  causal_parents: [], correlation: nil)
    finished = telemetry::Message.new(digest: digest.call("9"), kind: :message, from: "x", to: "main",
                                      payload: { "lifecycle" => "stopped" }, causal_parents: [digest.call("c")],
                                      correlation: nil)
    tracker << bare << finished
    now[0] += 31
    subject.tick

    expect(sent).to eq(["done: subagent"])
  end

  it "does not tell again of the same wait parked again within the repeat window" do
    subject = notices
    3.times do
      change(tracker, blocked)
      now[0] += 31
      subject.tick
      change(tracker, working)
      now[0] += 900
    end

    expect(sent).to eq(["blocked: approve bash"])
  end

  it "tells again of a different wait by the same agent, once the first was answered" do
    subject = notices
    asked = lambda do |command|
      wait = Lain::Journal::Projection::Waits::Wait.new(ref: command, kind: "approval", agent: "main", summary: command,
                                                        requester: "orch", tool: "bash")
      Lain::Journal::Projection::AgentStates::Agent.new(id: "main", state: :blocked, what: command, waits: [wait])
    end
    [asked.call("ls"), asked.call("rm -rf x")].each do |agent|
      change(tracker, agent)
      now[0] += 31
      subject.tick
      change(tracker, working)
      now[0] += 120
    end

    expect(sent).to eq(["blocked: orch waits on approval (bash, 1 waiting)"] * 2)
  end

  it "tells again of a second stop after the child resumed" do
    subject = notices
    stopped = Lain::Journal::Projection::AgentStates::Agent.new(id: "c", state: :stopped, what: "rev",
                                                                failure: "quota")
    2.times do
      change(tracker, stopped)
      now[0] += 31
      subject.tick
      change(tracker, working("c"))
      now[0] += 600
    end

    expect(sent).to eq(["stopped: rev (quota)", "stopped: rev (quota)"])
  end

  it "names the tool only when every wait shares it" do
    subject = notices
    waits = [%w[a bash], %w[b edit_file]].map do |ref, tool|
      Lain::Journal::Projection::Waits::Wait.new(ref:, kind: "approval", agent: "main", summary: tool,
                                                 requester: "orch", tool:)
    end
    change(tracker, Lain::Journal::Projection::AgentStates::Agent.new(id: "main", state: :blocked, what: "x", waits:))
    now[0] += 31
    subject.tick

    expect(sent).to eq(["blocked: orch waits on approval (2 waiting)"])
  end

  it "leaves out a reset time it cannot read, and still sends the stop" do
    subject = notices
    change(tracker, Lain::Journal::Projection::AgentStates::Agent.new(id: "c", state: :stopped, what: "rev",
                                                                      failure: "quota", reset_at: "soon"))
    now[0] += 31
    subject.tick

    expect(sent).to eq(["stopped: rev (quota)"])
  end

  it "tells again of the same wait once the repeat window has passed" do
    subject = notices
    2.times do
      change(tracker, blocked)
      now[0] += 31
      subject.tick
      change(tracker, working)
      now[0] += 4000
    end

    expect(sent).to eq(["blocked: approve bash", "blocked: approve bash"])
  end

  it "notifies once about a wait that outlasts the delay" do
    subject = notices
    change(tracker, blocked)
    now[0] += 31
    2.times { subject.tick }

    expect(sent).to eq(["blocked: approve bash"])
  end

  it "names the parked command, masked, in the notice a journaled approval produces" do
    pending = Lain::Approval::Parked::Queue::Pending.new(
      effect: Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash",
                                         input: { "command" => "cargo test --release" }),
      identity: Lain::Requester.new(name: "main"), clock: -> { 0.0 }
    )
    subject = notices
    tracker << request << telemetry::AwaitingHuman.approval(pending)
    now[0] += 31
    subject.tick

    expect(sent).to eq(["blocked: main waits on approval (bash, 1 waiting)"])
  end

  it "counts the calls waiting on the same agent, and never prints their commands" do
    subject = notices
    2.times do |at|
      pending = Lain::Approval::Parked::Queue::Pending.new(
        effect: Lain::Effect::ToolCall.new(tool_use_id: "tu_#{at}", name: "bash", input: { "command" => "make #{at}" }),
        identity: Lain::Requester.new(name: "main"), clock: -> { 0.0 }
      )
      tracker << telemetry::AwaitingHuman.approval(pending)
    end
    now[0] += 31
    subject.tick

    expect(sent).to eq(["blocked: main waits on approval (bash, 2 waiting)"])
  end

  it "says a gate is held, names its epic and stage, and how to answer" do
    subject = notices
    tracker << telemetry::AwaitingHuman.new(kind: "gate", ref: digest.call("a"), summary: "Approve?",
                                            epic_slug: "m0-spike", stage: "implementation")
    now[0] += 31
    subject.tick

    expect(sent).to eq(["held: m0-spike implementation gate (answer with lain epic approve|deny)"])
  end

  it "says nothing about a wait settled within the delay, and never probes focus" do
    subject = notices
    change(tracker, blocked)
    now[0] += 10
    change(tracker, working)
    now[0] += 40
    subject.tick

    expect([sent, probes]).to eq([[], []])
  end

  it "does not probe focus while no notice is due" do
    subject = notices
    change(tracker, blocked)
    now[0] += 5
    3.times { subject.tick }

    expect(probes).to be_empty
  end

  it "notifies about a finished agent after the delay" do
    subject = notices
    change(tracker, done("child-c"))
    now[0] += 31
    subject.tick

    expect(sent).to eq(["done: child-c"])
  end

  it "marks a finished agent seen, and sends nothing, when the human is at the window" do
    answer[0] = true
    subject = notices
    tracker << request << settled
    now[0] += 31
    subject.tick

    expect([sent, tracker.projection.agents.map(&:state)]).to eq([[], [:idle]])
  end

  it "sends nothing while the quiet layer is up" do
    quiet = Lain::Mode::LayerSet.new.enable(:quiet)
    subject = described_class.new(tracker:, notifier:, focus: window, delay: 30, layers: -> { quiet }, clock:)
    change(tracker, blocked)
    now[0] += 31
    subject.tick

    expect(sent).to be_empty
  end

  it "spawns a fiber that ticks until stopped" do
    subject = notices(delay: 0, poll: 0.01)
    change(tracker, blocked)
    Sync do |task|
      fiber = subject.spawn(task)
      task.sleep(0.05)
      fiber.stop
      expect(sent).to eq(["blocked: approve bash"])
      expect(fiber).not_to be_running
    end
  end
end
