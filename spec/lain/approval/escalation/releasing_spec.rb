# frozen_string_literal: true

RSpec.describe Lain::Approval::Escalation::Releasing do
  let(:ledger) { Lain::Sensitivity::Ledger.new }
  let(:files) { [["/srv/p/whisper.h", "blake3:#{"c" * 64}"]] }
  let(:queue) { Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: StringIO.new)) }
  let(:effect) { Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => "grep x whisper.h" }) }
  let(:ruling_class) { Lain::Approval::Escalation::Ruling }

  def asking(ruling)
    Struct.new(:ruling, :queue) do
      def name = "surfaces"
      def call(_effect, _context) = ruling
    end.new(ruling, queue)
  end

  def reading(requester: nil)
    held = Lain::Approval::Disclosure.new(holdings: { "whisper.h" => 7 }, sinks: [], unnameable: false,
                                          digests: files.to_h)
    session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: "/srv/p", env: {}))
    asked = requester ? Lain::Approval::Parked::PolicySwitch::Requested.new(session, requester) : session
    SimpleDelegator.new(asked).tap { |context| context.define_singleton_method(:disclosure) { held } }
  end

  def unmasked = ruling_class.allow(rung: "surfaces", because: "x", authority: :human, contained: true, unmasked: true)

  it "writes a human's secrets answer into the ledger under the requester, and returns the ruling unchanged" do
    answer = unmasked

    ruled = described_class.new(asking(answer), ledger:).call(effect, reading(requester: "researcher"))

    expect(ruled).to be(answer)
    expect([ledger.released_files?(files, requester: "researcher"), ledger.released_files?(files, requester: "agent")])
      .to eq([true, false])
  end

  it "writes nothing for a plain yes or a no" do
    [ruling_class.allow(rung: "surfaces", because: "x", authority: :human),
     ruling_class.deny(rung: "surfaces", because: "x", authority: :human)].each do |answer|
      described_class.new(asking(answer), ledger:).call(effect, reading)
    end

    expect(ledger.released_files?(files, requester: "agent")).to be(false)
  end

  it "answers the wrapped rung's name and queue, which a ladder and its checks read" do
    released = described_class.new(asking(unmasked), ledger:)

    expect([released.name, released.queue]).to eq(["surfaces", queue])
  end
end
