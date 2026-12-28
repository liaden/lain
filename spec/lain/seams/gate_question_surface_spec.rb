# frozen_string_literal: true

require "async"
require "stringio"
require "tmpdir"

# A gate's question crosses a real asker, the real queue and HumanReplies on
# its way to the chat pane. Each hop passes the value on, so a hop that rewraps
# it as a plain String would turn the cap and the told-once grammar off with
# nothing failing but this: the TTY units hand it a gate directly.
RSpec.describe "a gate's question at the chat pane", :seam do
  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      example.run
    end
  end

  let(:output) { StringIO.new }
  let(:tty) do
    Lain::Frontend::TTY.new(channel: Lain::Channel.new, output:, input: StringIO.new,
                            pastel: Pastel.new(enabled: false), history_path: File.join(@dir, "history"),
                            layers: -> { Lain::Mode::LayerSet.new([:quiet]) })
  end
  let(:parent) do
    Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store)
                      .commit(role: :user, content: [{ "type" => "text", "text" => "hi" }])
  end
  let(:conductor) { instance_double(Lain::CLI::Conductor) }
  let(:askers) do
    Lain::CLI::Wiring::Askers.new(human: Lain::Sandbox::Human.new(kind: :terminal),
                                  observer: Lain::EventLog::ChainWriter::Null.new)
  end
  let(:ask_human) { askers.enrol(parent, agent: "chat").asker }
  let(:replies) do
    Lain::CLI::HumanReplies.new(tty:, conductor:, ask_human: askers.directory, questions: askers.questions)
  end
  let(:gate) { Lain::Epic::Gate.new(journal: Lain::Journal.new(io: StringIO.new)) }
  let(:grammar) { Lain::Epic::GateReply::INSTRUCTION }

  def submission(steps)
    Lain::Epic::Submission.implementation(slug: "demo", issue_id: "c", digest: "a" * 40, manual_commands: [],
                                          procedure: (1..steps).map { "step #{_1}" })
  end

  def pumped_until(task, timeout: 3)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    task.sleep(0.005) until yield || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
  end

  def gated(task, artifact)
    run = task.async { gate.call(artifact, asker: Lain::CLI::EpicSubmit::Heard.over(ask_human), stage: "implementation", epic_slug: "demo") }
    pumped_until(task) { run.finished? }
    run.wait
  end

  def two_gates
    allow(conductor).to receive(:read_reply).and_return("approve")
    Sync do |task|
      surfaces = replies.session_surfaces(task) + replies.chat_surfaces(task)
      begin
        2.times { |n| gated(task, submission(20 + n)) }
      ensure
        surfaces.each(&:stop)
      end
    end
  end

  it "caps each gate, and says the reply grammar once" do
    two_gates

    aggregate_failures do
      expect(output.string.scan("full text in /inbox").size).to eq(2)
      expect(output.string).not_to include("step 20")
      expect(output.string.scan(grammar).size).to eq(1)
      expect(output.string).to include("reply y or n, or a reason")
    end
  end
end
