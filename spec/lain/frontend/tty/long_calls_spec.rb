# frozen_string_literal: true

RSpec.describe Lain::Frontend::TTY::LongCalls do
  let(:timers) { [] }
  let(:announced) { [] }
  let(:calls) do
    described_class.new(after: ->(delay, &fire) { timers << [delay, fire] }) { |event| announced << event }
  end

  def call_event(phase, id: "toolu_a", who: "")
    ended = phase == "end"
    Lain::Telemetry::ToolCalled.new(tool_use_id: id, tool: "bash", summary: "cargo test", phase:,
                                    outcome: ("ok" if ended), seconds: (0.4 if ended), who:)
  end

  def fire_all = timers.map(&:last).each(&:call)

  it "announces a call still open when its delay passes" do
    started = call_event("start")
    calls.start(started)
    fire_all

    expect(announced).to eq([started])
  end

  it "hands the delay to the scheduler" do
    calls.start(call_event("start"))

    expect(timers.map(&:first)).to eq([2])
  end

  it "announces nothing for a call that finished first" do
    calls.start(call_event("start"))
    calls.finish(call_event("end"))
    fire_all

    expect(announced).to be_empty
  end

  it "does not let a finished call's timer announce a later call that reuses its id" do
    calls.start(call_event("start"))
    calls.finish(call_event("end"))
    second = call_event("start")
    calls.start(second)
    fire_all

    expect(announced).to eq([second])
  end

  it "keeps 2 children's calls that share an id apart" do
    mine = call_event("start", who: "m0-review")
    other = call_event("start", who: "m1-audit")
    calls.start(mine)
    calls.start(other)
    calls.finish(call_event("end", who: "m0-review"))
    fire_all

    expect(announced).to eq([other])
  end

  it "announces nothing after it is cleared" do
    calls.start(call_event("start"))
    calls.clear
    fire_all

    expect(announced).to be_empty
  end

  it "holds a finish until an announcement in flight has been printed" do
    log = Queue.new
    entered = Queue.new
    release = Queue.new
    gate = Queue.new
    held = described_class.new(after: ->(_, &fire) { Thread.new { gate.pop && fire.call } }) do |_|
      entered << true
      release.pop
      log << :announced
    end
    held.start(call_event("start"))
    gate << true
    entered.pop
    finisher = Thread.new do
      held.finish(call_event("end"))
      log << :finished
    end
    Thread.pass while finisher.status == "run"
    release << true
    finisher.join

    expect([log.pop, log.pop]).to eq(%i[announced finished])
  end

  describe "Timer" do
    let(:log) { [] }
    let(:timer) { described_class::Timer.new(sleeper: ->(seconds) { log << [:slept, seconds] }) }

    it "sleeps the delay, then fires, on its own thread" do
      timer.call(2) { log << :fired }.join

      expect(log).to eq([[:slept, 2], :fired])
    end

    it "swallows a failure in the block, since nothing could handle it" do
      thread = timer.call(2) { raise IOError, "closed stream" }

      expect { thread.join }.not_to raise_error
    end

    it "does not report a failure on stderr" do
      expect(timer.call(2) { nil }.tap(&:join).report_on_exception).to be(false)
    end
  end
end
