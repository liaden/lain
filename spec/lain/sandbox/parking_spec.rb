# frozen_string_literal: true

require "stringio"

RSpec.describe Lain::Sandbox::Parking do
  let(:queue) { Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: StringIO.new)) }
  let(:parking) { described_class.new }
  let(:requester) { Lain::Requester.of("agent") }
  let(:answers) { [] }

  def hold(on: queue, who: requester, &block)
    parking.hold(on, requester: who, kind: "grant", subject: "host:a.example", &block || lambda { |pending|
      answers << pending
    })
  end

  it "parks one decision no one awaits, however often it is asked while it waits" do
    expect(Array.new(3) { hold }).to all(eq(:held))

    expect(queue.to_a.sole).to have_attributes(kind: "grant", requester: "agent", tool_call?: false, decided?: false)
    expect(queue.to_a.sole.call_face).to include("host:a.example")
  end

  it "runs the block on the answer, and parks the subject again afterwards" do
    hold
    queue.to_a.sole.approve(surface: "tty", authority: :human)

    expect(answers.sole).to be_approved
    expect(hold).to eq(:held)
    expect(queue.to_a.size).to eq(1)
  end

  it "answers :refused to a subject the human refused, parking nothing, until it is a different requester" do
    hold
    queue.to_a.sole.deny(surface: "tty", authority: :human)

    expect(hold).to eq(:refused)
    expect(queue.to_a).to be_empty
    expect(hold(who: Lain::Requester.of("dev"))).to eq(:held)
  end

  it "asks again after a postponement or an answer that was no human's" do
    hold
    queue.to_a.sole.decide(Lain::Approval::Verdict::Hold.new, surface: "tty", authority: :human)

    expect(hold).to eq(:held)
  end

  it "withdraws a parked question, which closes it as abandoned and runs the block" do
    hold
    parking.withdraw(requester:, subject: "host:a.example")

    expect([queue.to_a, answers.sole.abandoned?, answers.sole.human?]).to eq([[], true, false])
    expect(hold).to eq(:held)
  end

  it "withdraws nothing for a subject that is not parked" do
    expect { parking.withdraw(requester:, subject: "host:none") }.not_to raise_error
  end

  it "answers :refused for a subject refused under another, by name" do
    parking.refuse(requester:, subject: "host:a.example")

    expect(hold).to eq(:refused)
  end

  it "answers :nobody for a queue that cannot hold a decision" do
    expect(hold(on: nil)).to eq(:nobody)
  end

  it "frees the subject when the queue refuses the park" do
    broken = instance_double(Lain::Approval::Parked::Queue)
    allow(broken).to receive(:hold_decision).and_raise(IOError)

    expect { hold(on: broken) }.to raise_error(IOError)
    expect(hold).to eq(:held)
  end
end
