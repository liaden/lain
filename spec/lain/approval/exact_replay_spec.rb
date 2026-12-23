# frozen_string_literal: true

require "fileutils"
require "securerandom"
require "stringio"
require "tmpdir"

RSpec.describe Lain::Approval::ExactReplay do
  let(:journal) { Lain::Journal.new(io: StringIO.new) }
  let(:queue) { Lain::Approval::Parked::Queue.new(journal:) }
  let(:effect) { Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { "command" => "cargo test" }) }

  def in_dir(cwd) = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd:, env: {}))

  def as(requester, &) = Lain::CallContext.within(requester ? a_child_call(requester:) : a_call, &)

  def approved_by_human(context)
    Sync do |task|
      run = task.async { queue.adjudicate(effect, context) }
      task.with_timeout(1) { queue.dequeue }.approve(surface: "spec", authority: :human)
      run.wait
    end
  end

  it "replays the human's allow of the exact call as the human's" do
    approved_by_human(in_dir("/srv/p"))

    ruling = described_class.new(queue:).call(effect, in_dir("/srv/p"))

    expect([ruling.verdict, ruling.authority, ruling.contained?]).to eq([:allow, :human, false])
    expect(ruling.reason).to eq(described_class::REMEMBERED)
  end

  it "replays a plain allow of a call that reads secrets as contained, as the first ran" do
    contained = Lain::Approval::Parked::Queue.new(journal:, containment: Lain::Confine::Sandbox::Containment::ABLE)
    context = reading_secrets(in_dir("/srv/p"))
    Sync do |task|
      run = task.async { contained.adjudicate(effect, context) }
      task.with_timeout(1) { contained.dequeue }.approve(surface: "spec", authority: :human)
      run.wait
    end

    expect(described_class.new(queue: contained).call(effect, context))
      .to have_attributes(verdict: :allow, authority: :human, contained?: true)
  end

  it "answers nothing where the context bars a replay" do
    approved_by_human(in_dir("/srv/p"))
    barred = in_dir("/srv/p")
    def barred.replay_barred? = true

    expect(described_class.new(queue:).call(effect, barred)).to be_nil
  end

  describe "an answer typed at the chat's prompt, the judge deferring every call" do
    let(:journal_io) { StringIO.new }
    let(:journal) { Lain::Journal.new(io: journal_io) }
    let(:asked) { [] }
    let(:deferring) do
      provider = Object.new
      def provider.complete(*, **)
        Lain::Response.new(content: [{ "type" => "text", "text" => "defer" }], stop_reason: :end_turn)
      end
      Lain::Approval::Judge.new(provider:, model: "judge-model", slots: Lain::Prompt::Slots.new(fills: {}))
    end
    let(:policy) do
      sensitivity = Lain::Sensitivity.new(home: "/home/t", cwd: "/srv/p", root: "/srv/p")
      Lain::Sensitivity::Policy.new(sensitivity:, home: "/home/t", root: "/srv/p")
    end
    let(:auto) do
      Lain::Approval::Judged.new(judge: deferring, policy:, journal:, allows: described_class.new(queue:),
                                 asking: Lain::Approval::Escalation::Surfaces.new(queue))
    end

    def ruled_with(line)
      reader = lambda do |prompt|
        asked << prompt
        line
      end
      Sync do |task|
        watching = task.async do
          Lain::Frontend::ApprovalPolicy.new(output: StringIO.new, reader:).watch(queue)
        end
        auto.call(effect, in_dir("/srv/p")).tap { watching.stop }
      end
    end

    def scopes = journal_records(journal_io, "answer").map { _1["scope"] }.to_a

    it "replays a plain y for the exact call with no new park" do
      rulings = Array.new(2) { ruled_with("y") }

      expect(rulings.map { [_1.verdict, _1.authority] }).to eq([%i[allow human], %i[allow human]])
      expect(asked.size).to eq(1)
      expect(scopes).to eq(["project"])
    end

    it "parks the exact call again after y once, and asks the human each time" do
      rulings = ["y once", "y once", "n"].map { ruled_with(_1) }

      expect(rulings.map { [_1.verdict, _1.authority] }).to eq([%i[allow human], %i[allow human], %i[deny human]])
      expect(asked.size).to eq(3)
      expect(scopes).to eq(%w[once once project])
    end
  end

  it "answers nothing for the same call from another requester" do
    approved_by_human(in_dir("/srv/p"))

    answered = as("researcher") { described_class.new(queue:).call(effect, in_dir("/srv/p")) }

    expect(answered).to be_nil
  end

  it "answers nothing in another directory, or for a call nobody allowed" do
    approved_by_human(in_dir("/srv/p"))
    other = effect.with(input: { "command" => "cargo build" })

    expect([described_class.new(queue:).call(effect, in_dir("/srv/q")),
            described_class.new(queue:).call(other, in_dir("/srv/p"))]).to all(be_nil)
  end

  def reading_secrets(context, holdings: { ".env" => 1 })
    held = Lain::Approval::Disclosure.new(holdings:, unnameable: false)
    SimpleDelegator.new(context).tap { |reading| reading.define_singleton_method(:disclosure) { held } }
  end

  it "answers nothing once the call reads a secret file beyond those the human's yes was shown" do
    approved_by_human(reading_secrets(in_dir("/srv/p")))
    more = reading_secrets(in_dir("/srv/p"), holdings: { ".env" => 1, "config/master.key" => 1 })

    expect(described_class.new(queue:).call(effect, more)).to be_nil
  end

  it "answers nothing once the call reads secrets the human's yes was not shown" do
    approved_by_human(in_dir("/srv/p"))

    expect(described_class.new(queue:).call(effect, reading_secrets(in_dir("/srv/p")))).to be_nil
  end

  it "replays a yes the human gave while the call read secrets" do
    approved_by_human(reading_secrets(in_dir("/srv/p")))

    expect(described_class.new(queue:).call(effect, reading_secrets(in_dir("/srv/p"))))
      .to have_attributes(verdict: :allow, authority: :human)
  end

  it "answers nothing once the call reads a file lain did not scan whole, which the yes was not shown" do
    approved_by_human(in_dir("/srv/p"))
    unscanned = Lain::Approval::Disclosure.new(holdings: {}, unnameable: false, unscanned: ["big.log"])
    big = SimpleDelegator.new(in_dir("/srv/p")).tap { |held| held.define_singleton_method(:disclosure) { unscanned } }

    expect(described_class.new(queue:).call(effect, big)).to be_nil
  end

  it "does not replay a yes to an opaque awk given while .env held no secret, once it holds one" do
    Dir.mktmpdir("lain-replay") do |dir|
      dir = File.realpath(dir)
      scan = Lain::Approval::Disclosure::Scanner.new(Lain::Sensitivity.new(home: File.join(dir, "home"), cwd: dir))
      disclose = lambda do
        named = Lain::Shell::Named.from(Lain::Shell::Parse.new.call("awk 1 .env"), cwd: dir,
                                                                                   home: File.join(dir, "home"))
        held = Lain::Approval::Disclosure.of(named, cwd: dir, scan:)
        SimpleDelegator.new(in_dir(dir)).tap { |context| context.define_singleton_method(:disclosure) { held } }
      end
      File.write(File.join(dir, ".env"), "MODE=dev\n")
      approved_by_human(disclose.call)

      expect(described_class.new(queue:).call(effect, disclose.call)).to have_attributes(verdict: :allow)

      File.write(File.join(dir, ".env"), "API_TOKEN=ghp_#{"b2" * 18}\n")

      expect(described_class.new(queue:).call(effect, disclose.call)).to be_nil
    end
  end

  it "answers nothing for a call barred from automatic approval" do
    approved_by_human(in_dir("/srv/p"))
    barred = Lain::Middleware::WithholdAutomaticOutput::Carried.new(in_dir("/srv/p"), barred: true)

    expect(described_class.new(queue:).call(effect, barred)).to be_nil
  end

  it "has a null for a session with no queue, which replays nothing" do
    expect(described_class::None.call(effect, in_dir("/srv/p"))).to be_nil
  end
end
