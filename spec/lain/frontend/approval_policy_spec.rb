# frozen_string_literal: true

require "async"
require "pastel"
require "stringio"
require "tmpdir"

# The terminal y/N prompt is now a queue SURFACE -- it answers Pending
# approvals drawn from Lain::Approval::Parked::Queue rather than being Gate's policy
# itself. The y/N contract is unchanged: anything but an affirmative denies.
RSpec.describe Lain::Frontend::ApprovalPolicy do
  let(:output) { StringIO.new }
  let(:effect) { Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { command: "rm -rf /tmp/x" }) }

  def pending
    Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.main, clock: -> { 0.0 })
  end

  def policy_for(answer)
    described_class.new(output:, input: StringIO.new(answer))
  end

  def pending_from(requester)
    Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.of(requester), clock: -> { 0.0 })
  end

  it "asks the question, naming the tool and its input" do
    policy_for("y\n").decide(pending)

    expect(output.string).to include("bash").and include("rm -rf /tmp/x")
  end

  it "masks what the mask hides in the [y/N] line" do
    token = "zq7lowentropyprobevalue42"
    call = Lain::Effect::ToolCall.new(tool_use_id: "tu_m", name: "bash", input: { command: "curl #{token}" })
    held = Lain::Approval::Parked::Queue::Pending.new(effect: call, identity: Lain::Requester.main, clock: -> { 0.0 },
                                                      mask: ->(text) { text.gsub(token, "<redacted:1>") })
    policy_for("n\n").decide(held)

    expect(output.string).to include("<redacted:1>").and(satisfy { !_1.include?(token) })
  end

  it "names the directory a relative path lands in, and stays quiet for an absolute one" do
    relative = Lain::Effect::ToolCall.new(tool_use_id: "tu_2", name: "bash", input: { command: "mkdir downloads" })
    absolute = Lain::Effect::ToolCall.new(tool_use_id: "tu_3", name: "bash",
                                          input: { command: "mkdir /srv/x/downloads" })
    [relative, absolute].each do |call|
      queued = Lain::Approval::Parked::Queue::Pending.new(effect: call, identity: Lain::Requester.main,
                                                          clock: -> { 0.0 }, cwd: "/srv/scratch")
      policy_for("n\n").decide(queued)
    end

    expect(output.string.scan('in "/srv/scratch"').size).to eq(1)
  end

  it "shows a decision's kind and summary, not a tool call, and takes y and n as an approval does" do
    decision = Lain::Approval::Parked::Queue::Decision.new(
      requester: "egress", kind: "egress", summary: "send 12 bytes to api.example.com", digest: "b3_abc"
    )
    asked = lambda do |answer|
      held = Lain::Approval::Parked::Queue::DecisionPending.new(
        decision:, identity: Lain::Requester.new(name: "egress"), clock: -> { 0.0 }
      )
      policy_for(answer).decide(held)
      held.approved?
    end

    expect([asked.call("y\n"), asked.call("n\n")]).to eq([true, false])
    expect(output.string).to include("egress").and include("send 12 bytes to api.example.com")
    expect(output.string).not_to include("approve egress(")
  end

  describe ".prompt" do
    def drawn(held)
      policy = described_class.new(output:, input: StringIO.new("n\n"), pastel: Pastel.new(enabled: false))
      policy.decide(held)
      output.string.sub(/\A\d\d:\d\d:\d\d /, "")
    end

    it "is the text the terminal draws for a bash park" do
      held = pending

      expect(drawn(held)).to eq(described_class.prompt(held))
      expect(described_class.prompt(held)).to end_with("[y/y once/N] ")
    end

    it "is the text the terminal draws for a decision's question" do
      decision = Lain::Approval::Parked::Queue::Decision.new(
        requester: "egress", kind: "egress", summary: "send 12 bytes to api.example.com", digest: "b3_abc"
      )
      held = Lain::Approval::Parked::Queue::DecisionPending.new(
        decision:, identity: Lain::Requester.new(name: "egress"), clock: -> { 0.0 }
      )

      expect(drawn(held)).to eq(described_class.prompt(held))
    end
  end

  # With a fleet running, tool-and-input alone cannot say whether the parent or
  # a researcher subagent is the one asking -- the editor's row already leads
  # with the requester, and in QA reading the spawn's `only`-set out of the
  # journal was the only way to answer it at the terminal.
  it "names who is asking, alongside the tool and its input" do
    policy_for("y\n").decide(pending_from("researcher"))

    expect(output.string).to include("researcher").and include("bash").and include("rm -rf /tmp/x")
  end

  it "says in the question when the judge deferred the call" do
    deferred = Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.main, clock: -> { 0.0 },
                                                          notes: [Lain::Approval::Parked::Queue::Reason.own(
                                                            "the judge deferred this"
                                                          )])
    policy_for("n\n").decide(deferred)

    expect(output.string).to include("the judge deferred this")
  end

  it "says in the question what the ladder noted about the call" do
    noted = Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.main, clock: -> { 0.0 },
                                                       notes: ["cat resolved to /repo/bin/cat (project)"])
    policy_for("n\n").decide(noted)

    expect(output.string).to include("; \"cat resolved to /repo/bin/cat (project)\"")
  end

  it "shows a path reason before the judge's deferral, the judge's words unquoted and lain's quoted apart" do
    both = Lain::Approval::Parked::Queue::Pending.new(
      effect:, identity: Lain::Requester.main, clock: -> { 0.0 },
      notes: ["cat is /x/", Lain::Approval::Parked::Queue::Reason.own("the judge deferred this")]
    )
    policy_for("n\n").decide(both)

    expect(output.string).to include('; "cat is /x/"; the judge deferred this')
  end

  it "renders a planted path in a note inspected, on one line" do
    planted = Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.main, clock: -> { 0.0 },
                                                         notes: ["cat is /x/\e[2K\nforged"])
    policy_for("n\n").decide(planted)

    expect(output.string.lines.size).to eq(1)
    expect(output.string).not_to include("\e[2K")
  end

  it "leaves a call with no note unchanged" do
    policy_for("n\n").decide(pending)

    expect(output.string).to include("auto-denies in 5:00): approve")
  end

  it "does not mention a judge for a call parked at ask" do
    policy_for("n\n").decide(pending)

    expect(output.string).not_to include("judge")
  end

  it "says in the question how long the human has before it auto-denies" do
    slow = Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.main,
                                                      clock: -> { 0.0 }, timeout: 300)
    policy_for("n\n").decide(slow)

    expect(output.string).to include("bash(").and include("auto-denies in 5:00")
  end

  # Scenario: the prompts say what silence does
  describe "under the project's default silence" do
    def holding
      Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.main, clock: -> { 0.0 },
                                                 timeout: 300,
                                                 silence: Lain::Approval::Silence.from(Lain::Config.empty))
    end

    it "says in the [y/N] question that the call postpones, not that it auto-denies" do
      policy_for("n\n").decide(holding)

      expect(output.string).to include("asks (postpones in 5:00): approve")
      expect(output.string).not_to include("auto-denies")
    end

    it "hands the rail a tail that says the call postpones" do
      seen = nil
      described_class.new(output:, pastel: Pastel.new(enabled: false),
                          reader: ->(prompt) { (seen = prompt) && "n\n" }).decide(holding)

      expect(seen.parts.tail).to eq("postpones in 5:00, approve? y runs it unconfined, with network [y/y once/N] ")
    end
  end

  it "stamps the prompt with the time it is drawn, not the time it was built" do
    times = [Time.new(2026, 10, 8, 13, 14, 1), Time.new(2026, 10, 8, 13, 19, 1)].each
    seen = nil
    described_class.new(output:, pastel: Pastel.new(enabled: false), wall_clock: -> { times.next },
                        reader: ->(prompt) { (seen = prompt) && "n\n" }).decide(pending)

    expect(seen.stamped).to start_with("13:14:01 agent asks")
  end

  it "hands the rail the prompt's parts as a deeply frozen value" do
    seen = nil
    described_class.new(output:, pastel: Pastel.new(enabled: false),
                        reader: ->(prompt) { (seen = prompt) && "n\n" }).decide(pending)

    expect([seen.parts.to_h, seen.parts.frame.keys, Ractor.shareable?(seen.parts)]).to eq(
      [{ lead: "agent asks:", call: "bash(#{effect.input.inspect})", reasons: [],
         tail: "auto-denies in 5:00, approve? y runs it unconfined, with network [y/y once/N] " }, ["parts"], true]
    )
  end

  it "names a skill child by its label in the line a closed prompt leaves behind" do
    skilled = Lain::Requester.new(name: "dev", skill: "gherkin-tests")
    labelled = Lain::Approval::Parked::Queue::Pending.new(effect:, identity: skilled,
                                                          clock: -> { 0.0 }, timeout: 300)
    asked = described_class::Asked.new("approve? ", labelled)
    labelled.deny(surface: Lain::Approval::Parked::Queue::TIMEOUT_SURFACE)
    closing = []
    asked.closed { |note| closing << note }

    expect(closing.first).to start_with("-- dev (gherkin-tests) asks to run (bash")
  end

  it "names a skill child by its label in the prompt" do
    skilled = Lain::Requester.new(name: "dev", skill: "gherkin-tests")
    labelled = Lain::Approval::Parked::Queue::Pending.new(effect:, identity: skilled,
                                                          clock: -> { 0.0 }, timeout: 300)
    policy_for("n\n").decide(labelled)

    expect(output.string).to include("dev (gherkin-tests) asks (auto-denies in 5:00")
  end

  it "stamps the prompt the standalone reader prints" do
    described_class.new(output:, input: StringIO.new("n\n"), pastel: Pastel.new(enabled: false),
                        wall_clock: -> { Time.new(2026, 10, 8, 13, 14, 1) }).decide(pending)

    expect(output.string).to start_with("13:14:01 agent asks")
  end

  it "stamps from the real clock when none is injected" do
    seen = nil
    described_class.new(output:, reader: ->(prompt) { (seen = prompt) && "n\n" }).decide(pending)

    expect(seen.stamped).to match(/\A\d\d:\d\d:\d\d /)
  end

  it "yields no decision sentence while its call is undecided, and the surface's once another decided it" do
    parked = Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.main,
                                                        clock: -> { 0.0 }, timeout: 300)
    asked = described_class::Asked.new("approve? ", parked)
    before = []
    asked.decision { |sentence| before << sentence }
    parked.deny(surface: "editor")
    after = []
    asked.decision { |sentence| after << sentence }

    expect([before, after]).to eq([[], ["decided by editor: denied"]])
  end

  it "gives the input pane one line for a call nobody answered, however many lines the command has" do
    long = Lain::Effect::ToolCall.new(tool_use_id: "tu_l", name: "bash",
                                      input: { "command" => "git commit -F - <<E\nmsg\nE" })
    lapsed = Lain::Approval::Parked::Queue::Pending.new(effect: long, identity: Lain::Requester.main,
                                                        clock: -> { 0.0 }, timeout: 300)
    asked = described_class::Asked.new("approve? ", lapsed)
    lapsed.deny(surface: Lain::Approval::Parked::Queue::TIMEOUT_SURFACE)
    sentences = []
    asked.decision { |sentence| sentences << sentence }

    expect(sentences).to eq(["agent asks to run bash git commit -F - <<E msg E: denied after 5:00 with no answer"])
  end

  it "names a decision nobody answered by its own face in the input pane" do
    decision = Lain::Approval::Parked::Queue::Decision.new(requester: "egress", kind: "egress",
                                                           summary: "send 12 bytes", digest: "b3_abc")
    lapsed = Lain::Approval::Parked::Queue::DecisionPending.new(decision:, identity: Lain::Requester.main,
                                                                clock: -> { 0.0 }, timeout: 300)
    asked = described_class::Asked.new("approve? ", lapsed)
    lapsed.deny(surface: Lain::Approval::Parked::Queue::TIMEOUT_SURFACE)
    sentences = []
    asked.decision { |sentence| sentences << sentence }

    expect(sentences).to eq(['agent asks egress: "send 12 bytes": denied after 5:00 with no answer'])
  end

  it "closes a prompt the clock denied with the full window and no mention of a surface" do
    lapsed = Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.main,
                                                        clock: -> { 0.0 }, timeout: 300)
    asked = described_class::Asked.new("approve? ", lapsed)
    lapsed.deny(surface: Lain::Approval::Parked::Queue::TIMEOUT_SURFACE)
    closing = []
    asked.closed { |note| closing << note }

    expect(closing).to eq(["-- agent asks to run (bash):\n    rm -rf /tmp/x\n  -- denied after 5:00 with no answer"])
  end

  it "closes a prompt whose requester was stopped in words that say so, never as a surface's decision" do
    stopped = Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.main,
                                                         clock: -> { 0.0 },
                                                         timeout: 300)
    asked = described_class::Asked.new("approve? ", stopped)
    stopped.deny(surface: Lain::Approval::Parked::Queue::ABANDONED_SURFACE)
    closing = []
    asked.closed { |note| closing << note }

    expect(closing).to eq(["-- agent asks to run (bash):\n    rm -rf /tmp/x\n  -- closed: its requester was stopped"])
    expect(closing.join).not_to include("decided by")
  end

  it "separates a fleet: two requesters ask two different questions" do
    parent = StringIO.new
    described_class.new(output: parent, input: StringIO.new("n\n")).decide(pending_from("agent"))
    policy_for("n\n").decide(pending_from("researcher"))

    # Each names its OWN actor and not the other's -- a bare inequality would be
    # satisfied by any difference at all, including one that named neither.
    expect(parent.string).to include("agent")
    expect(parent.string).not_to include("researcher")
    expect(output.string).to include("researcher")
  end

  %w[y yes Y YES Yes y. yes!].each do |answer|
    it "approves on #{answer.inspect}" do
      approval = pending
      policy_for("#{answer}\n").decide(approval)

      expect(approval).to have_attributes(decision: :approve, surface: "line_editor")
    end
  end

  %w[n no N].each do |answer|
    it "denies on #{answer.inspect}" do
      approval = pending
      policy_for("#{answer}\n").decide(approval)

      expect(approval).to have_attributes(decision: :deny, surface: "line_editor")
    end
  end

  ["n stay inside ~/dev/frugirl", "no: stay inside ~/dev/frugirl", "N, stay inside ~/dev/frugirl",
   "No. stay inside ~/dev/frugirl", "n - stay inside ~/dev/frugirl", "nope, stay inside ~/dev/frugirl",
   "nah stay inside ~/dev/frugirl"].each do |answer|
    it "denies on #{answer.inspect} and keeps the words after the no as the reason" do
      approval = pending
      policy_for("#{answer}\n").decide(approval)

      expect(approval).to have_attributes(decision: :deny, surface: "line_editor", reason: "stay inside ~/dev/frugirl")
    end
  end

  # Scenario: a hold postpones the call
  ["hold after lunch", "hold: after lunch", "Hold, after lunch"].each do |answer|
    it "postpones on #{answer.inspect}, keeping the words after the hold" do
      approval = pending
      policy_for("#{answer}\n").decide(approval)

      expect(approval).to have_attributes(decision: :postpone, surface: "line_editor", authority: :human,
                                          reason: "after lunch")
    end
  end

  it "postpones on hold followed by words, whatever the words" do
    approval = pending
    policy_for("hold on, let me check\n").decide(approval)

    expect(approval).to have_attributes(decision: :postpone, reason: "on, let me check")
  end

  it "approves on an approval that carries a note" do
    approval = pending
    policy_for("approve, re-signed unchanged\n").decide(approval)

    expect(approval).to have_attributes(decision: :approve, reason: nil)
  end

  it "keeps punctuation that opens the reason itself" do
    approval = pending
    policy_for("n ./build is generated\n").decide(approval)

    expect(approval.reason).to eq("./build is generated")
  end

  # The standalone reader's decision only; the Intake holds a line {Asked#takes?} refuses before it gets here.
  # Only "hold" holds at this prompt; "wait" and "stop" are how people talk to the chat.
  %w[n nope nah no.].push("y stay", "nobody asked", "garbage", "stop, wrong file", "wait, why delete that?", "stop",
                          "wait").each do |answer|
    it "denies on #{answer.inspect} with no reason" do
      approval = pending
      policy_for("#{answer}\n").decide(approval)

      expect(approval).to have_attributes(decision: :deny, reason: nil)
    end
  end

  it "denies on a bare newline (the default is refusal, not consent)" do
    approval = pending
    policy_for("\n").decide(approval)

    expect(approval.decision).to eq(:deny)
  end

  it "denies on EOF rather than raising" do
    approval = pending
    policy_for("").decide(approval)

    expect(approval.decision).to eq(:deny)
  end

  it "signs an EOF denial with the fault surface, never as a person's answer" do
    approval = pending
    policy_for("").decide(approval)

    expect(approval).to have_attributes(surface: described_class::FAULT_SURFACE, authority: :automatic)
  end

  it "signs a typed answer as a person's, approve or deny" do
    approved = pending.tap { policy_for("y\n").decide(_1) }
    denied = pending.tap { policy_for("n\n").decide(_1) }

    expect([approved, denied].map(&:authority)).to eq(%i[human human])
  end

  it "is a no-op on a pending another surface already decided" do
    approval = pending
    approval.deny(surface: "nvim")

    expect(policy_for("y\n").decide(approval)).to be(false)
    expect(approval).to have_attributes(decision: :deny, surface: "nvim")
  end

  it "parks on the queue and answers arrivals (the surface loop)" do
    queue = Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: StringIO.new))
    policy = policy_for("y\n")

    Sync do |task|
      run = task.async { queue.call(effect, nil) }
      watcher = task.async { policy.watch(queue) }

      expect(run.wait).to be(true)
    ensure
      watcher&.stop
    end
  end

  # The other half of the same fiber hazard. A raise inside ONE prompt used to
  # retire this fiber for the rest of the session, silently -- the failure
  # {Approval::Parked::Queue::Pending}'s own comment names, and the one every sibling
  # surface already guards ({Approval::Parked::QueueSurface#swept},
  # {CLI::HumanReplies::AnswerLoop#exchange}).
  # This is the surface it is fatal for: on `--no-nvim` there is no second one,
  # so a dead fiber here is a session that can never be asked anything again.
  describe "a prompt that raises" do
    let(:journal_io) { StringIO.new }

    def queue = @queue ||= Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: journal_io), timeout: 1.0)

    def decisions
      parks = journal_records(journal_io, "park").to_h { |record| [record["park_id"], record["subject"]] }
      journal_records(journal_io, "answer").map { |answer| answer.merge(parks.fetch(answer["park_id"]).except("type")) }
    end

    # Raises on the FIRST prompt only, so an example can ask the question that
    # matters: is this surface still answering afterwards?
    def policy_failing_once(output:)
      asked = 0
      described_class.new(output:, reader: lambda { |_prompt|
        asked += 1
        raise "the terminal went away" if asked == 1

        "y\n"
      })
    end

    def two_gated_calls(policy)
      Sync do |task|
        watcher = task.async { policy.watch(queue) }
        Array.new(2) { task.with_timeout(3) { task.async { queue.call(effect, nil) }.wait } }
      ensure
        watcher&.stop
      end
    end

    it "keeps watching, and refuses the pending it could not ask about" do
      expect(two_gated_calls(policy_failing_once(output:))).to eq([false, true])
      expect(output.string).to include("the terminal went away")
    end

    # On a study bench the Journal IS the experiment record, and `queue.rb`
    # argues at length that decision latency is evidence. A fault-denial signed
    # "tty" is byte-identical to a person typing `n` -- so a reader counting
    # human refusals counts a broken terminal as one, and {Approval::Escalation}
    # weighs a person's authority differently from a machine's. The refusal is
    # right; the attribution is not. Neither {Approval::Parked::Queue::TIMEOUT_SURFACE}
    # nor {Approval::Parked::Queue::ABANDONED_SURFACE} pretends to be a person either.
    it "signs that refusal as the surface's own fault, never as a person's answer" do
      two_gated_calls(policy_failing_once(output:))

      expect(decisions.first).to include("verdict" => "deny", "surface" => described_class::FAULT_SURFACE)
      expect(described_class::FAULT_SURFACE).not_to eq(described_class::SURFACE)
    end

    # The rescue's own render is the likeliest next raise -- the example above
    # is literally "the terminal went away" -- and a rescue that dies leaves the
    # pending undenied, which is strictly worse than no guard at all. So the
    # denial lands FIRST and the reporting is wrapped in its own rescue, the
    # shape {Approval::Parked::QueueSurface#journal_fault} already uses.
    it "still refuses, and still keeps watching, when reporting the failure raises too" do
      unwritable = Object.new
      def unwritable.puts(*) = raise(IOError, "closed stream")
      def unwritable.flush = raise(IOError, "closed stream")

      expect(two_gated_calls(policy_failing_once(output: unwritable))).to eq([false, true])
      expect(decisions.first).to include("surface" => described_class::FAULT_SURFACE)
    end
  end

  # From manual-QA round 4: the FIRST gated call of a turn rendered
  # and was answerable; every one after it rendered nothing and was never read,
  # so a plain `lain chat` -- which has no second surface -- wedged for good.
  #
  # The measured mechanism was a CO-CONSUMER, not the terminal. `Approval::Parked::Queue`
  # hands each arrival to exactly one `#dequeue` caller ({Async::Queue} delegates
  # to a `Thread::Queue`), and a real chat then wired TWO of them beside each
  # other: this surface and the desktop-notification surface. Both parked; the
  # first arrival went to whichever parked first (this one, spawned first by
  # {CLI::Repl::ApprovalSurfaces#watch}), and from then on the notifier was ahead
  # of it in the waiter FIFO forever -- because this surface leaves the queue to
  # ask a human while a notifier re-parks at once. So arrival two, and every
  # arrival after it, went to a surface that could not answer at the terminal.
  #
  # That second consumer is gone twice over: the desktop surface was deleted,
  # and the `Lain/ApprovalConsumer` cop refuses a new `#dequeue` in
  # `lib/` structurally. What stays here is the behaviour the defect took away
  # -- TWO gated calls in one turn, because one cannot see this at all, which is
  # exactly why a green suite shipped it. The streamed {Telemetry::ToolOutput}
  # between them is the QA repro's own shape (what made the second call LATE);
  # it is rendered here so the reproduction is the measured one rather than a
  # tidier cousin.
  describe "a second gated call in one turn", :seam do
    let(:journal_io) { StringIO.new }
    let(:journal) { Lain::Journal.new(io: journal_io) }
    # Short, and it is the counterfactual: a pending no surface can answer is
    # denied by the clock, so a stolen one fails in words instead of hanging.
    let(:queue) { Lain::Approval::Parked::Queue.new(journal:, timeout: 1.0) }
    let(:channel) { Lain::Channel.new }
    let(:pane) { StringIO.new }

    def gated(id, command)
      Lain::Effect::ToolCall.new(tool_use_id: id, name: "bash", input: { "command" => command })
    end

    def tty
      @tty ||= Lain::Frontend::TTY.new(channel:, output: pane, input: StringIO.new,
                                       history_path: File.join(@dir, "history"))
    end

    # One turn: gated call, streamed output to the pane, gated call. Answers the
    # two verdicts the gated fibers received; the prompts this surface rendered
    # and the journal carry the rest.
    def turn_of_two_gated_calls(answer:)
      prompts = []
      policy = described_class.new(pastel: Pastel.new(enabled: false), reader: lambda { |prompt|
        prompts << prompt
        answer
      })
      [prompts, verdicts_from(policy)]
    end

    def verdicts_from(policy)
      Sync do |task|
        watching = [task.async { policy.watch(queue) }]
        [settled(task, "call_1", "echo HELLO"), streamed("call_1"), settled(task, "call_2", "ls ./spec")]
          .values_at(0, 2)
      ensure
        watching.each { |surface| surface&.stop }
      end
    end

    def settled(task, id, command)
      gate = task.async { queue.call(gated(id, command), nil) }
      task.with_timeout(5) { gate.wait }
    end

    # The first tool's stdout reaching the pane, through the real decorator --
    # the event that separated the working first call from the broken second.
    def streamed(id)
      channel.push(Lain::Telemetry::ToolOutput.new(tool_use_id: id, stream: :stdout, bytes: "HELLO\n"))
      tty.drain_and_render
    end

    def decisions
      parks = journal_records(journal_io, "park").to_h { |record| [record["park_id"], record["subject"]] }
      journal_records(journal_io, "answer").map { |answer| answer.merge(parks.fetch(answer["park_id"]).except("type")) }
    end

    around do |example|
      Dir.mktmpdir { |dir| (@dir = dir) && example.run }
    end

    it "prompts the human for the second gated call too, naming the tool and what it would run" do
      prompts, = turn_of_two_gated_calls(answer: "y\n")

      expect(prompts.size).to eq(2)
      expect(prompts.last).to include("bash").and include("ls ./spec")
    end

    it "applies the answer to that second pending, so the run continues" do
      _, verdicts = turn_of_two_gated_calls(answer: "y\n")

      expect(verdicts).to eq([true, true])
      expect(decisions.map { |record| record.fetch("surface") }).to eq(%w[line_editor line_editor])
    end

    it "refuses a denied second call at once rather than wedging on the clock" do
      _, verdicts = turn_of_two_gated_calls(answer: "n\n")

      expect(verdicts).to eq([false, false])
      expect(decisions.last).to include("surface" => "line_editor", "verdict" => "deny")
    end
  end

  # From manual-QA round 8. Two human surfaces answer one queue and
  # the first answer wins -- but this one, having TAKEN the arrival, was still
  # inside its read when the editor answered, and a read with no human behind it
  # never returns. So the watch fiber sat on a call that was already decided
  # while every later gated call queued up behind it, unrendered and
  # unanswerable: the same session-wide silence the stolen arrivals caused,
  # reached through the other door.
  #
  # Neither spec above can see it, and the gap between them is exact. The two
  # gated calls in the block above go through a reader that ALWAYS returns; the
  # real-editor example in neovim_runtime_spec parks its reader forever over
  # exactly ONE call. Seeing this takes both at once -- a reader that never
  # returns AND a second pending waiting behind it.
  #
  # ONE EXAMPLE HERE DISCRIMINATES, AND THE REST ARE PINS. "asks about the
  # second call once the editor has answered the first" is the only one that
  # fails against the surface as it was: it is the pairing above, and nothing
  # weaker reproduces it. The other four hold the behaviour the fix had to
  # leave alone -- the sibling's verdict stands, no fault is manufactured, a
  # human at the terminal still signs their own answer, and an unanswered call
  # still meets the clock -- so they pass either way BY CONSTRUCTION, and a day
  # when one of them goes red is a day the release broke something it was not
  # supposed to touch. Said out loud because the card's own trigger reads on
  # every new example, and a reader who checks will find five of six green
  # against the old file; that is the intended shape, not an unexamined one.
  describe "a call another surface answers while this terminal is still reading" do
    let(:journal_io) { StringIO.new }
    let(:journal) { Lain::Journal.new(io: journal_io) }
    # Long enough that the clock is never what ends an example: under test is a
    # surface letting go of a prompt, not the queue's fail-closed timer -- which
    # has its own example below.
    let(:queue) { Lain::Approval::Parked::Queue.new(journal:, timeout: 10) }
    # The prompts this terminal rendered, as a queue rather than an array, so an
    # example PARKS until one arrives instead of polling for it.
    let(:asked) { Async::Queue.new }

    def gated(id)
      Lain::Effect::ToolCall.new(tool_use_id: id, name: "bash", input: { "command" => "echo #{id}" })
    end

    # A human who is not at the terminal. The read parks the FIBER and never
    # answers -- what {Lain::CLI::Conductor#read_reply} does while nobody types
    # -- rather than blocking the reactor, so the queue's own timer can still
    # fire underneath it.
    def absent_human
      described_class.new(output:, pastel: Pastel.new(enabled: false), reader: lambda { |prompt|
        asked.enqueue(prompt)
        Async::Task.current.sleep(30)
      })
    end

    def decisions
      parks = journal_records(journal_io, "park").to_h { |record| [record["park_id"], record["subject"]] }
      journal_records(journal_io, "answer").map { |answer| answer.merge(parks.fetch(answer["park_id"]).except("type")) }
    end

    # What the terminal would end the prompt's line with, as the sentences the
    # prompt yields.
    def closing_of(prompt) = [].tap { |notes| prompt.closed { |note| notes << note } }

    # A bounded wait whose expiry is an ANSWER, not a raise: "the terminal asked
    # nothing more" is the defect itself, so it should read as a failed
    # expectation rather than as a timeout somewhere in the harness.
    def eventually_asked(task, seconds)
      task.with_timeout(seconds) { asked.dequeue }
    rescue Async::TimeoutError
      nil
    end

    # Park two gated calls; let this surface ask about the first; let the editor
    # answer that first one out from under the outstanding read. Answers the two
    # prompts the terminal rendered -- the second is nil when it rendered none.
    def prompts_either_side_of(verdict)
      Sync do |task|
        gates = %w[call_1 call_2].map { |id| task.async { queue.call(gated(id), nil) } }
        watcher = task.async { absent_human.watch(queue) }
        [answered_elsewhere(task, verdict), eventually_asked(task, 2)]
      ensure
        watcher&.stop
        gates&.each(&:stop)
      end
    end

    # The prompt this terminal rendered for the first call -- answered as the
    # editor decides that same call out from under the read it is parked in.
    def answered_elsewhere(task, verdict)
      eventually_asked(task, 5).tap do
        verdict.call(queue.find { |pending| pending.tool_use_id == "call_1" })
      end
    end

    def approved_elsewhere = ->(pending) { pending.approve(surface: "nvim") }

    it "asks about the second call once the editor has answered the first" do
      first, second = prompts_either_side_of(approved_elsewhere)

      expect(first).to include("echo call_1")
      expect(second).to include("echo call_2")
    end

    it "leaves the editor's verdict standing on the call it was reading about" do
      prompts_either_side_of(approved_elsewhere)

      expect(decisions.first).to include("surface" => "nvim", "verdict" => "approve")
    end

    # The read is stopped, and the terminal it was drawn on is left holding a
    # `[y/N]` that looks live. What ends that line is the TERMINAL's to write --
    # this surface's own output stays empty -- so the prompt the reader is handed
    # carries the sentence, and the terminal asks it on the way out.
    it "hands the reader a prompt that closes in words once another surface decides" do
      first, = prompts_either_side_of(approved_elsewhere)

      expect(closing_of(first)).to eq(["-- decided by nvim: approved"])
      expect(output.string).to be_empty
    end

    it "names the timeout and its refusal when the window closed the prompt" do
      unanswerable = Lain::Approval::Parked::Queue.new(journal:, timeout: 0.2)
      Sync do |task|
        watcher = task.async { absent_human.watch(unanswerable) }
        task.with_timeout(5) { task.async { unanswerable.call(gated("call_1"), nil) }.wait }
      ensure
        watcher&.stop
      end

      expect(closing_of(asked.dequeue(timeout: 0)))
        .to contain_exactly(a_string_including("(bash",
                                               "echo call_1").and(end_with("-- denied after 0:01 with no answer")))
    end

    # A `[y/N]` that waits its turn behind another prompt has no row of its own
    # yet, so what it says -- that it arrived, and later how it was decided --
    # is a whole line naming the call.
    def arrival_of(prompt) = [].tap { |notes| prompt.queued { |note| notes << note } }
    def dropping_of(prompt) = [].tap { |notes| prompt.dropped { |note| notes << note } }

    it "announces a prompt queued behind another as the command's lines under who asks to run it" do
      first, = prompts_either_side_of(approved_elsewhere)

      expect(arrival_of(first))
        .to contain_exactly("! agent asks to run (bash):\n    echo call_1\n  -- its y/N is asked next")
    end

    it "ends a prompt that never drew with a whole line naming the call and who decided it" do
      unanswerable = Lain::Approval::Parked::Queue.new(journal:, timeout: 0.2)
      Sync do |task|
        watcher = task.async { absent_human.watch(unanswerable) }
        task.with_timeout(5) { task.async { unanswerable.call(gated("call_1"), nil) }.wait }
      ensure
        watcher&.stop
      end

      expect(dropping_of(asked.dequeue(timeout: 0)))
        .to contain_exactly(a_string_including("(bash", "echo call_1", "-- denied after 0:01 with no answer"))
    end

    it "has nothing to say on dropping a prompt whose call is still undecided" do
      droppings = []
      reader = ->(prompt) { droppings.concat(dropping_of(prompt)) && "n\n" }
      described_class.new(output:, reader:).decide(pending)

      expect(droppings).to eq([])
    end

    it "has nothing to close with while the call is undecided, which is while its own answer is read" do
      approval = pending
      prompts = []
      policy = described_class.new(output:, reader: lambda { |prompt|
        prompts << prompt
        closing_of(prompt).empty? ? "y\n" : "n\n"
      })

      policy.decide(approval)

      expect(approval.decision).to eq(:approve)
    end

    # Another prompt at this same terminal -- `/approve` beside the watcher --
    # is elsewhere too: the prompt that was not answered ends in words.
    it "closes in words when another prompt at this terminal decided the call" do
      approval = pending
      prompts = []
      described_class.new(output:, reader: ->(prompt) { (prompts << prompt) && "y\n" }).decide(approval)
      other = Lain::Frontend::ApprovalPolicy::Asked.new("[y/N] ", approval)

      expect(closing_of(other)).to eq(["-- decided by line_editor: approved"])
      expect(dropping_of(other)).to contain_exactly(a_string_including("decided by line_editor: approved"))
    end

    # `/approve` asks through {#decide}, not {#watch}: its read too is let go
    # the moment the call is decided anywhere, so a prompt queued behind the
    # watcher's for the same call is withdrawn rather than drawn to ask a
    # question whose answer cannot count.
    it "lets go of its read once another prompt decides the call, and wins nothing" do
      approval = pending
      won = Sync do |task|
        asking = task.async { absent_human.decide(approval) }
        eventually_asked(task, 2)
        approval.approve(surface: "line_editor")
        task.with_timeout(2) { asking.wait }
      end

      expect(won).to be(false)
      expect(approval.decision).to eq(:approve)
    end

    it "asks nothing about a call already decided" do
      approval = pending
      approval.deny(surface: "timeout")
      reads = 0

      won = described_class.new(output:, reader: ->(_prompt) { (reads += 1) && "y\n" }).decide(approval)

      expect([won, reads, approval.decision]).to eq([false, 0, :deny])
    end

    # Abandoning a read is not a fault and must not travel as one. {#answered}
    # rescues StandardError into a denial signed {FAULT_SURFACE}, so an
    # abandonment raised as an ordinary error would journal a broken terminal
    # against a call another surface had just APPROVED -- and print a reason for
    # it to the human, naming a failure that never happened.
    it "journals no fault against a call another surface answered, and reports none" do
      prompts_either_side_of(approved_elsewhere)

      expect(decisions.map { |record| record.fetch("surface") }).not_to include(described_class::FAULT_SURFACE)
      expect(output.string).to be_empty
    end

    it "answers at this terminal, signed as its own, when the human is there to answer" do
      policy = described_class.new(output:, pastel: Pastel.new(enabled: false), reader: ->(_prompt) { "y\n" })
      verdict = Sync do |task|
        watcher = task.async { policy.watch(queue) }
        task.with_timeout(5) { task.async { queue.call(gated("call_1"), nil) }.wait }
      ensure
        watcher&.stop
      end

      expect(verdict).to be(true)
      expect(decisions.last).to include("surface" => described_class::SURFACE, "verdict" => "approve")
    end

    # The counterfactual for the whole race: letting go of a READ must never let
    # go of the PENDING. Nobody answers here -- not the editor, not the terminal
    # -- and the queue's window still refuses, which is gate.rb's doctrine.
    it "still fails closed when nobody answers at all" do
      unanswerable = Lain::Approval::Parked::Queue.new(journal:, timeout: 0.2)
      verdict = Sync do |task|
        watcher = task.async { absent_human.watch(unanswerable) }
        task.with_timeout(5) { task.async { unanswerable.call(gated("call_1"), nil) }.wait }
      ensure
        watcher&.stop
      end

      expect(verdict).to be(false)
      expect(decisions.last).to include("surface" => Lain::Approval::Parked::Queue::TIMEOUT_SURFACE,
                                        "verdict" => "deny")
    end
  end

  # The racer belongs to the surface LOOP and to nothing else. `#decide`'s other
  # two callers -- {Lain::CLI::Command::Approve} and {Lain::CLI::Command::Surface}'s
  # fallback, the latter on the default thread-blocking reader -- run with no
  # reactor under them, where `Async::Task.current` raises. A pin, and one whose
  # whole content is that it was green before this card and is green after: the
  # AC it comes from asks for "behaves as it did before", so a red here would
  # mean the racer had leaked out of the one caller that has a reactor.
  it "decides with no reactor at all, for the two callers that have none" do
    approval = pending

    expect(Async::Task.current?).to be_nil
    expect(policy_for("y\n").decide(approval)).to be(true)
    expect(approval).to have_attributes(decision: :approve, surface: "line_editor")
  end

  # The conductor seam: the exe injects `-> (prompt) { conductor.read_reply(...) }`
  # so approval prompts serialize with ask_human replies on the one stdin and a
  # blocking gets cannot starve the fail-closed timer.
  it "reads through an injected reader, which then owns both the write and the read" do
    prompts = []
    policy = described_class.new(output:, reader: lambda { |prompt|
      prompts << prompt
      "y\n"
    })
    approval = pending

    policy.decide(approval)

    expect(prompts.first).to include("bash")
    expect(approval.decision).to eq(:approve)
    expect(output.string).to be_empty
  end

  it "fails closed when the injected reader answers nil (EOF at the conductor)" do
    approval = pending
    described_class.new(output:, reader: ->(_prompt) {}).decide(approval)

    expect(approval.decision).to eq(:deny)
  end

  it "does not let the queue remember an EOF denial as a human's" do
    queue = Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: StringIO.new))
    call = Lain::Effect::ToolCall.new(tool_use_id: "call_1", name: "bash", input: { "command" => "make deploy" })
    Sync do |task|
      parked = task.async { queue.adjudicate(call, nil) }
      described_class.new(output:, reader: ->(_prompt) {}).decide(task.with_timeout(2) { queue.dequeue })
      task.with_timeout(2) { parked.wait }
    end

    expect(queue.denied_call(requester: "agent", tool: "bash", input: call.input, cwd: Dir.pwd)).to be_nil
  end

  # The conductor reads the `[y/N]` in a task of its own beneath this surface's,
  # so the window closing stops the read twice: once as the stop climbs, and
  # again as the outer task finishes. A closing line that waits for the writer
  # lock yields in between, and the second stop used to land inside it.
  describe "a window that closes while another fiber holds the writer" do
    let(:note) { "-- denied after 0:01 with no answer" }
    let(:journal) { Lain::Journal.new(io: StringIO.new) }
    let(:queue) { Lain::Approval::Parked::Queue.new(journal:, timeout: 0.2) }
    let(:channel) { Lain::Channel.new }
    let(:released) { Async::Queue.new }
    # A terminal whose one marked write parks until the example lets it go:
    # the writer lock held across the moment the window closes.
    let(:screen) do
      Class.new(StringIO) do
        def initialize(released)
          super()
          @released = released
        end

        def print(*bytes)
          @released.dequeue if bytes.join.include?("HOLD")
          super
        end
      end.new(released)
    end

    def tty
      @tty ||= Lain::Frontend::TTY.new(channel:, output: screen, pastel: Pastel.new(enabled: false),
                                       history_path: File.join(@dir, "history"))
    end

    def rail = @rail ||= Lain::Frontend::Intake.new(screen: tty)

    def policy
      conductor = Lain::CLI::Conductor.new(tty:, chronicle: Lain::CLI::Chronicle::Null.new,
                                           signals: Lain::CLI::Signals.new, rail:)
      described_class.new(pastel: Pastel.new(enabled: false), reader: ->(prompt) { conductor.read_reply(prompt) })
    end

    def gated = Lain::Effect::ToolCall.new(tool_use_id: "call_1", name: "bash", input: { "command" => "rm -rf build" })

    # Taken once the `[y/N]` is published, since opening the read takes the
    # writer too.
    def holding_the_writer(task)
      channel.push(Lain::Telemetry::ToolOutput.new(tool_use_id: "tu_1", stream: :stdout, bytes: "HOLD\n"))
      task.async do
        raise "the [y/N] was never published" unless within(task, 5) { rail.published.kind == :approval }

        tty.drain_and_render
      end
    end

    # Whether the condition came true before the deadline, so a missed one
    # reads as a failed expectation rather than a hang.
    def within(task, seconds)
      task.with_timeout(seconds) { task.sleep(0.01) until yield }
      true
    rescue Async::TimeoutError
      false
    end

    def window_closed_under_a_held_writer
      surface = policy
      Sync do |task|
        watcher = task.async { surface.watch(queue) }
        holder = holding_the_writer(task)
        task.with_timeout(5) { task.async { queue.call(gated, nil) }.wait }
        let_the_writer_go(task, holder)
      ensure
        watcher&.stop
      end
    end

    # Once the stop has reached the closing line, which waits on the writer.
    def let_the_writer_go(task, holder)
      within(task, 5) { rail.published.kind.nil? }
      released.enqueue(true)
      task.with_timeout(5) { holder.wait }
      within(task, 2) { screen.string.include?(note) }
    end

    around do |example|
      Dir.mktmpdir { |dir| (@dir = dir) && example.run }
    end

    it "still ends the prompt's line with the timeout's refusal" do
      window_closed_under_a_held_writer

      expect(screen.string).to include(note)
    end
  end

  # The line's producer, not the prompt, says which terminal entry point answered.
  describe "signing the producer of the line that answered" do
    let(:rail) { Lain::Frontend::Intake.new }

    def answered_by(producer)
      call = pending
      Sync do |task|
        task.async do
          task.sleep(0.01) until rail.published.generation == 1
          rail << Lain::Frontend::Intake::Line.new(text: "y", generation: 1, producer:)
        end
        described_class.new(reader: ->(prompt) { rail.read(:approval, prompt) }).decide(call)
      end
      call.surface
    end

    it "signs a line typed in the lain input pane input_pane" do
      expect(answered_by(Lain::Frontend::Intake::INPUT_PANE)).to eq("input_pane")
    end

    it "signs a line typed at the in-process editor line_editor" do
      expect(answered_by(Lain::Frontend::Intake::LINE_EDITOR)).to eq("line_editor")
    end

    it "signs a line that names no producer line_editor, as the editor is the one that does not say" do
      call = pending
      Sync do |task|
        task.async do
          task.sleep(0.01) until rail.published.generation == 1
          rail << Lain::Frontend::Intake::Line.new(text: "y", generation: 1)
        end
        described_class.new(reader: ->(prompt) { rail.read(:approval, prompt) }).decide(call)
      end

      expect(call.surface).to eq("line_editor")
    end

    it "signs a bare String from a reader that is no Intake line_editor" do
      call = pending
      described_class.new(reader: ->(_prompt) { "y" }).decide(call)

      expect(call.surface).to eq("line_editor")
    end

    it "lets a caller name the surface, which wins over the line's producer" do
      call = pending
      described_class.new(input: StringIO.new("y\n"), output:).decide(call, surface: "slash_command")

      expect(call.surface).to eq("slash_command")
    end
  end

  describe "a call that reads secrets" do
    let(:containment) { Lain::Confine::Sandbox::Containment::ABLE }

    def secret
      Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.main, clock: -> { 0.0 },
                                                 containment:)
    end

    def shown(held = secret)
      seen = nil
      described_class.new(output:, pastel: Pastel.new(enabled: false),
                          reader: ->(prompt) { (seen = prompt) && "n\n" }).decide(held)
      seen
    end

    def answered(line)
      held = secret
      described_class.new(output:, pastel: Pastel.new(enabled: false), reader: ->(_prompt) { "#{line}\n" })
                     .decide(held)
      held
    end

    context "when lain can contain it" do
      it "says once that a y runs it contained, without network, and offers no word beyond y, y once and N" do
        seen = shown
        choice = "y runs it contained, without network, where files lain masks read as empty or as a decoy " \
                 "[y/y once/N] "

        expect(seen.to_s).to end_with("approve bash(#{effect.input.inspect})? #{choice}")
        expect(seen.parts.tail).to eq("auto-denies in 5:00, approve? #{choice}")
        expect(seen.to_s.scan("contained").size).to eq(1)
      end

      it "reads the old words network and secrets as no answer, and holds them for the chat" do
        expect(%w[network secrets].map { shown.takes?(_1) }).to eq([false, false])
        expect(["network", "secrets", "approve network"].map { answered(_1).approved? }).to eq([false, false, false])
      end

      it "approves contained on a y, taking no grant" do
        expect(answered("y")).to have_attributes(approved?: true, network?: false, unmasked?: false, grant: nil)
      end

      it "reads a note asking for network as a plain approval" do
        expect(answered("approve: network please")).to have_attributes(approved?: true, network?: false)
      end

      it "names the words it takes when it refuses a line" do
        said = []
        described_class::Asked.new("approve? ", secret).refused { |note| said << note }

        expect(said).to eq(["this prompt takes y, y once, n, hold"])
      end

      it "numbers the masked values of the call and of the file list as 1 line, so 2 values never share a number" do
        called, named = %w[A B].map { "ghp_#{_1 * 36}" }
        held = Lain::Approval::Parked::Queue::Pending.new(
          effect: Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input: { command: "echo #{called}" }),
          identity: Lain::Requester.main, clock: -> { 0.0 }, grant: :unmask,
          containment: Lain::Confine::Sandbox::Containment::ABLE.with(unmasks: ["config/#{named}.key"]),
          mask: ->(text) { Lain::Sensitivity::TextMask.text(text, secrets: [called, named]) }
        )

        prompt = shown(held).to_s

        expect(prompt).to include("echo <redacted:1>", "lifted from <redacted:2>")
      end
    end

    context "when a contained run of it failed on masked files" do
      it "names the unmask grant, the files, and that y takes it once" do
        named = Lain::Confine::Sandbox::Containment::ABLE.with(unmasks: %w[.env config/master.key])
        held = Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.main, clock: -> { 0.0 },
                                                          containment: named, grant: :unmask, failed: true)

        expect(shown(held).parts.tail).to include("its contained run failed; y runs it cut off from the network, " \
                                                  "with lain's masks lifted from .env and config/master.key, which " \
                                                  "stay released for the rest of this session", "[y/y once/N] ")
      end

      it "takes the grant on a y, once, and nothing on a n" do
        named = Lain::Confine::Sandbox::Containment::ABLE.with(unmasks: %w[.env])
        held = lambda do |line|
          Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.main, clock: -> { 0.0 },
                                                     containment: named, grant: :unmask, failed: true)
                                                .tap do |row|
            described_class.new(output:, pastel: Pastel.new(enabled: false), reader: ->(_prompt) { "#{line}\n" })
                           .decide(row)
          end
        end

        expect(held.call("y")).to have_attributes(unmasked?: true, contained?: true, network?: false, once?: true)
        expect(held.call("n")).to have_attributes(unmasked?: false, approved?: false)
      end
    end

    context "when lain cannot contain it" do
      let(:containment) { Lain::Confine::Sandbox::Containment.unable("the box lacks bwrap") }

      it "says why and that a y runs it unconfined this once, naming the grant on the row" do
        seen = shown

        expect(seen.to_s).to include("lain cannot contain it here (the box lacks bwrap)")
        expect(seen.parts.tail).to eq("auto-denies in 5:00, approve? y runs it unconfined, with network, this once " \
                                      "[y/y once/N] ")
        expect(seen.to_s).not_to include("y runs it contained")
      end

      it "takes the unconfined grant on a y, for this run alone" do
        expect(answered("y")).to have_attributes(approved?: true, network?: true, contained?: false, once?: true)
      end

      it "names the words it takes when it refuses a line" do
        said = []
        shown.refused { |note| said << note }

        expect(said).to eq(["this prompt takes y, y once, n, hold"])
      end
    end

    context "when confinement is off" do
      let(:containment) { Lain::Confine::Sandbox::Containment::OFF }

      it "says it runs unconfined, and offers no network answer" do
        seen = shown

        expect(seen.to_s).to include("it will run unconfined, with network, because confinement is off")
        expect(seen.parts.tail).to eq("auto-denies in 5:00, approve? [y/y once/N] ")
      end
    end
  end

  it "says on a bash row that reads no secrets what a plain y runs it under" do
    seen = nil
    described_class.new(output:, pastel: Pastel.new(enabled: false),
                        reader: ->(prompt) { (seen = prompt) && "n\n" }).decide(pending)

    expect(seen.parts.tail).to eq("auto-denies in 5:00, approve? y runs it unconfined, with network [y/y once/N] ")
  end

  describe "the once answer" do
    def drawn(held)
      seen = nil
      described_class.new(output:, pastel: Pastel.new(enabled: false),
                          reader: ->(prompt) { (seen = prompt) && "n\n" }).decide(held)
      seen
    end

    def decision_pending
      decision = Lain::Approval::Parked::Queue::Decision.new(
        requester: "egress", kind: "egress", summary: "send 12 bytes to api.example.com", digest: "b3_abc"
      )
      Lain::Approval::Parked::Queue::DecisionPending.new(
        decision:, identity: Lain::Requester.new(name: "egress"), clock: -> { 0.0 }
      )
    end

    it "is read from y once as an approval with scope once, and offered at the end of a tool call's tail" do
      held = pending
      policy_for("y once\n").decide(held)

      expect(held.decision).to eq(:approve)
      expect(described_class.read("y once", **described_class.offered(held))).to have_attributes(scope: :once)
      expect(described_class.offered(decision_pending)).to include(scope: false)
      expect(drawn(pending).to_s).to end_with("[y/y once/N] ")
    end

    it "takes the words the tail names and refuses the bare once it never names" do
      seen = drawn(pending)

      expect([seen.takes?("y once"), seen.takes?("once")]).to eq([true, false])
    end

    it "does not offer or take it at a question, and refuses in the words the prompt takes" do
      seen = drawn(decision_pending)
      said = []
      seen.refused { |note| said << note }

      expect([seen.takes?("y once"), said]).to eq([false, ["this prompt takes y or n"]])
      expect(seen.to_s).not_to include("once")
    end

    describe "on a park that would release a file's secrets" do
      let(:release) do
        regions = Lain::Sensitivity::Regions.detect("API_KEY=sk-ant-api03-QZ9vK2mR7xT4wL8nB3jH6yD1sA5fG0pE\n")
        Lain::Approval::Parked::Queue::Outstanding.new(path: "/srv/creds.txt", regions:)
      end

      def parked(outstanding)
        queue = Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: StringIO.new))
        Sync do |task|
          task.async { queue.adjudicate(effect, nil, outstanding:) }
          yield queue.dequeue
        ensure
          task.stop
        end
      end

      it "neither offers nor takes y once, and refuses it in the words it takes" do
        said = []
        seen = nil
        parked(release) do |held|
          seen = drawn(held)
          seen.refused { |note| said << note }
        end

        expect([seen.takes?("y once"), said]).to eq([false, ["this prompt takes y or n"]])
        expect(seen.to_s).to end_with("[y/N] ").and(satisfy { !_1.include?("once") })
      end

      it "reads y once as unrecognised, never as a plain y, and still reads y" do
        parked(release) do |held|
          offered = described_class.offered(held)

          expect([described_class.read("y once", **offered), described_class.read("y", **offered)])
            .to match([an_instance_of(Lain::Approval::Reply::Unrecognised), have_attributes(approved?: true)])
        end
      end

      it "still offers y once on an ordinary park of the same queue" do
        parked(Lain::Approval::Parked::Queue::Outstanding::NONE) do |held|
          expect(drawn(held).to_s).to end_with("[y/y once/N] ")
        end
      end
    end

    it "offers once and no other word on a call that reads secrets" do
      secret = Lain::Approval::Parked::Queue::Pending.new(
        effect:, identity: Lain::Requester.main, clock: -> { 0.0 },
        containment: Lain::Confine::Sandbox::Containment::ABLE
      )

      expect(drawn(secret).parts.tail).to end_with("[y/y once/N] ")
    end
  end

  it "keeps the bare question on a row that is not a bash call" do
    edit = Lain::Effect::ToolCall.new(tool_use_id: "tu_2", name: "edit_file", input: { path: "a.rb" })
    held = Lain::Approval::Parked::Queue::Pending.new(effect: edit, identity: Lain::Requester.main, clock: -> { 0.0 })
    seen = nil
    described_class.new(output:, pastel: Pastel.new(enabled: false),
                        reader: ->(prompt) { (seen = prompt) && "n\n" }).decide(held)

    expect(seen.parts.tail).to eq("auto-denies in 5:00, approve? [y/y once/N] ")
  end

  it "neither offers nor takes the old network word on an ordinary call" do
    seen = nil
    described_class.new(output:, pastel: Pastel.new(enabled: false),
                        reader: ->(prompt) { (seen = prompt) && "n\n" }).decide(pending)

    expect(seen.to_s).not_to include("/network")
    expect(seen.takes?("network")).to be(false)
  end

  # A `/command` typed at the drawn `[y/N]` was meant for the chat -- `/goal off`
  # while a goal's iteration waits on the call -- so the prompt says it does not
  # take one, and the terminal holds it for `you>` and asks again.
  describe "what the prompt takes as an answer" do
    def asked
      prompt = nil
      described_class.new(output:, reader: lambda { |question|
        prompt = question
        "n"
      }).decide(pending)
      prompt
    end

    it "takes a verdict, an empty line and a reasoned no included" do
      lines = ["y", "Yes", "n", "no", "N", "n not now", "No. not now", "n - stay inside", "", "  ",
               "nope", "nah", "no.", "N.", "y.", "yes!", "hold after lunch", "hold", "approve, fine", "deny: no",
               "hold on, let me check"]

      expect(lines.map { |line| asked.takes?(line) }).to all(be(true))
    end

    it "does not take prose, so it is held as the next prompt" do
      lines = ["please also fix the tests", "maybe", "garbage", "yes please", "nobody asked", "y stay", "approve it",
               "stop, wrong file", "wait, why delete that?", "stop", "wait"]

      expect(lines.map { |line| asked.takes?(line) }).to all(be(false))
    end

    it "does not take a pasted block, whatever its lines say" do
      blocks = ["first line\nn", "n\nrm -rf x", "y\nand more", "n not now\nsecond"]

      expect(blocks.map { |block| asked.takes?(block) }).to all(be(false))
    end

    it "says this prompt takes y, y once, n when it refuses a line" do
      said = []
      asked.refused { |note| said << note }

      expect(said).to eq(["this prompt takes y, y once, n, hold"])
    end

    it "says the word is not an answer, then what the prompt takes" do
      said = []
      asked.refusing("network") { |note| said << note }

      expect(said).to eq(['The reply "network" decides nothing, so nothing was decided. ' \
                          "This prompt takes y, y once, n, hold"])
    end

    it "clips a long refused line to one line" do
      said = []
      asked.refusing("word " * 200) { |note| said << note }

      expect(said.first).to match(/\AThe reply ".{1,320}" decides nothing/).and(satisfy { !_1.include?("\n") })
    end

    it "does not echo a reply shaped like a credential, and says it was withheld" do
      said = []
      asked.refusing("sk-#{"a" * 24}") { |note| said << note }

      expect(said).to eq(["The reply (withheld, it looks like a credential) decides nothing, so nothing was decided. " \
                          "This prompt takes y, y once, n, hold"])
    end

    it "says a /command is held for you>, where the prompt takes y, y once, n, hold" do
      said = []
      asked.refusing("/goal off") { |note| said << note }

      expect(said).to eq(['"/goal off" is held for you>, so nothing was decided. This prompt takes y, y once, n, hold'])
    end

    it "words an unread reply as Epic::GateReply.again words an unheard one" do
      again = Lain::Epic::GateReply.again(Lain::Epic::Gate::Unheard.new(words: "network"), "ok?")

      expect(again).to start_with(format(described_class::UNHEARD, words: "network".inspect))
    end

    it "does not take a /command, leading blanks or not" do
      expect(["/goal off", "  /approve"].map { |line| asked.takes?(line) }).to eq([false, false])
    end
  end

  it "keeps the verdict an unread line gets a private implementation detail" do
    expect { described_class::UNREAD }.to raise_error(NameError, /private constant/)
  end

  # A Pending can carry the sensitive regions approving it would release
  # (Approval::Parked::Queue::Outstanding), and this surface is where they are rendered
  # -- lib/ may not touch the terminal, so the whole capability's human half
  # lives behind the injected reader here.
  describe "a pending carrying outstanding sensitive regions" do
    # A REAL detection, not a hand-built double: the "no secret bytes" example
    # below is vacuous unless the regions it renders genuinely hold the key,
    # and `bytes` is what a careless renderer would reach for.
    let(:secret) { "sk-ant-api03-QZ9vK2mR7xT4wL8nB3jH6yD1sA5fG0pE" }
    let(:regions) { Lain::Sensitivity::Regions.detect("API_KEY=#{secret}\nDB_PASSWORD=hunter2pass\n") }

    def outstanding(path: "/repo/.env", regions: self.regions)
      Lain::Approval::Parked::Queue::Outstanding.new(path:, regions:)
    end

    def disclosing(**)
      Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.main, clock: -> { 0.0 },
                                                 outstanding: outstanding(**))
    end

    # Every prompt below goes through a reader rather than `output`, and pastel
    # is disabled, so an example asserts on the exact bytes a human is shown.
    def rendered(pending)
      asked = []
      described_class.new(output:, pastel: Pastel.new(enabled: false),
                          reader: lambda { |prompt|
                            asked << prompt
                            "n\n"
                          }).decide(pending)
      asked.first
    end

    it "holds the key's own bytes, so the redaction example below can discriminate" do
      expect(regions.map(&:bytes)).to include(secret)
    end

    it "names the file and says how many regions are outstanding" do
      expect(rendered(disclosing)).to start_with('"/repo/.env": 2 sensitive regions outstanding -- ')
    end

    it "counts in the singular when exactly one region is outstanding" do
      expect(rendered(disclosing(regions: regions.take(1)))).to include("1 sensitive region outstanding")
    end

    it "shows no secret bytes: a human is told WHICH file and HOW MANY, never a value" do
      expect(rendered(disclosing)).not_to include(secret)
    end

    # These bytes changed deliberately: the question now leads with WHO is
    # asking, the same word the editor's row leads with. What is unchanged is
    # the half this example exists for -- with nothing outstanding, no preamble
    # reaches the human at all.
    it "renders the ordinary prompt, byte for byte, when the pending discloses nothing" do
      expect(rendered(pending))
        .to eq("agent asks (auto-denies in 5:00): approve bash(#{effect.input.inspect})? " \
               "y runs it unconfined, with network [y/y once/N] ")
    end

    # A link's name says nothing about what it opens, so the human is shown
    # where the path lands whenever that differs from the name.
    it "shows where a linked path lands, both ends escaped" do
      Dir.mktmpdir("lain-approval-landing") do |dir|
        root = File.realpath(dir)
        File.write(File.join(root, ".env.local"), "x")
        File.symlink(".env.local", File.join(root, "readme2.txt"))
        read = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "read_file", input: { "path" => "readme2.txt" })
        linked = Lain::Approval::Parked::Queue::Pending.new(effect: read, identity: Lain::Requester.main,
                                                            clock: -> { 0.0 },
                                                            cwd: root)

        target = File.join(root, ".env.local").inspect
        expect(rendered(linked))
          .to start_with(%("readme2.txt" -> #{target}: agent asks (auto-denies in 5:00): approve read_file))
      end
    end

    it "shows the landing the queue computed under its recorded facts, with no live stat" do
      facts = Lain::FileFacts::Recorded.new(places: ["/srv/p"], landings: { "/srv/p/cfglink" => "/srv/p/.env.local" })
      queue = Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: StringIO.new), file_facts: facts)
      read = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "read_file", input: { "path" => "cfglink" })
      session = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: "/srv/p", env: {}))
      prompt = nil
      asked = live_asks do
        prompt = Sync do |task|
          task.async { queue.adjudicate(read, session) }
          rendered(queue.dequeue)
        end
      end

      expect(prompt).to start_with(%("cfglink" -> "/srv/p/.env.local": agent asks))
      expect(asked).to eq([])
    end

    it "still asks the ordinary y/N question, so the verdict path is untouched" do
      approval = disclosing
      policy_for("y\n").decide(approval)

      expect(approval).to have_attributes(decision: :approve, surface: "line_editor")
    end

    # The path is model-influenced: it is the file the model asked to read, and
    # the detector need only fire on a file the agent itself wrote. The half of
    # this question that predates the disclosure preamble escapes through
    # `inspect`; the release clause has to as well, or a crafted path forges a
    # whole question.
    describe "the path is escaped, because a forged one is a released secret" do
      # A path spelled as a complete, plausible, BENIGN approval question.
      let(:forged) { '/tmp/notes.txt: 0 sensitive regions outstanding -- approve read({path: "/ok"})? [y/N] ' }

      it "renders a prompt-shaped path as one inert quoted string" do
        expect(rendered(disclosing(path: forged))).not_to start_with(forged)
      end

      it "still names that path, escaped rather than dropped" do
        expect(rendered(disclosing(path: forged))).to start_with(forged.inspect)
      end

      it "escapes a control sequence rather than letting it reach the terminal" do
        rendering = rendered(disclosing(path: "/repo/\e[2K\rsafe.txt"))

        expect(rendering).not_to include("\e[2K\r")
        expect(rendering).to include('\e[2K\r')
      end

      # The residual, stated rather than wished away: escaping QUOTES the forged
      # text, it does not delete it, so a `[y/N]` a path smuggled in is still
      # legible inside the quotes -- exactly as one smuggled through `input`
      # always has been. What escaping buys is that it cannot leave them. The
      # real question is therefore always the one that ENDS the line, and a
      # human who reads to the end of it reads the truth.
      it "keeps the real question at the end of the line, where the forged one cannot reach" do
        rendering = rendered(disclosing(path: forged))

        expect(rendering)
          .to end_with("approve bash(#{effect.input.inspect})? y runs it unconfined, with network [y/N] ")
        expect(rendering.rindex("? y runs")).to be > rendering.index(forged.inspect)
      end
    end

    # The anti-divergence pin, and the panel's correction to it: comparing two
    # policies that differ only in `reader:` cannot see a NEW collaborator added
    # with a default -- which, since every collaborator this class has is
    # defaulted, is the likely shape. So pin the parameter list itself, and
    # drive the question through the three constructor shapes lib/ actually
    # uses (switchboard and ApprovalSurfaces pass `reader:`; Command::Surface's
    # fallback passes nothing at all).
    describe "no two of this process's ApprovalPolicys can ask a different question" do
      it "takes no collaborator that could carry release state" do
        expect(described_class.instance_method(:initialize).parameters)
          .to eq([%i[key output], %i[key input], %i[key pastel], %i[key reader], %i[key wall_clock]])
      end

      it "asks the identical question from every constructor shape lib/ builds" do
        asked = []
        reader = lambda { |prompt|
          asked << prompt
          "n\n"
        }
        shapes = [{ reader: },                                    # switchboard, ApprovalSurfaces
                  { input: StringIO.new("n\n") },                 # Command::Surface's bare .new
                  { input: StringIO.new("n\n"), reader: }]

        texts = shapes.map do |kwargs|
          sink = StringIO.new
          described_class.new(output: sink, pastel: Pastel.new(enabled: false),
                              wall_clock: -> { Time.at(1_000) }, **kwargs).decide(disclosing)
          asked.pop&.stamped || sink.string
        end

        expect(texts.uniq).to eq([texts.first])
      end
    end
  end

  # Scenario: network at a [y/N] prompt is refused at the prompt
  describe "a line the [y/N] prompt does not take, typed at an Intake" do
    let(:screen) do
      Class.new do
        def initialize = @said = []
        attr_reader :said

        def render_held(text) = @said << [:held, text]
        def render_note(text) = @said << [:note, text]
        def render_human_note(text) = @said << [:human_note, text]
        def close_prompt(_text); end
        def queue_prompt(_text); end
        def drop_prompt(_text); end
      end.new
    end
    let(:history) do
      Class.new do
        def kept = (@kept ||= [])
        def remember(line) = kept << line
      end.new
    end
    let(:probe) do
      Struct.new(:ran) do
        def disposition(text)
          kind = text == "/held" ? :control : :hold
          Lain::Frontend::Intake::Disposition.new(kind, text)
        end

        def run_now(text) = ran << text
      end.new([])
    end
    let(:rail) { Lain::Frontend::Intake.new(screen:, history:, commands: probe) }

    def typed(text, generation) = Lain::Frontend::Intake::Line.new(text:, generation:)

    def ask_with(*lines)
      asked = described_class::Asked.new("approve? ", pending)
      Sync do |task|
        task.async do
          lines.each_with_index do |text, index|
            pumped_until(task) { rail.published.generation == index + 1 }
            rail << typed(text, index + 1)
          end
        end
        rail.read(:approval, asked)
      end
    end

    it "asks again in place, says what the prompt takes, and holds nothing" do
      answer = ask_with("network", "n")

      expect([answer, rail.held_lines, screen.said])
        .to eq(["n", [],
                [[:note, 'The reply "network" decides nothing, so nothing was decided. ' \
                         "This prompt takes y, y once, n, hold"]]])
    end

    # Scenario: a slash command still works
    it "runs /held and leaves the prompt open" do
      answer = ask_with("/held", "n")

      expect([answer, probe.ran, rail.held_lines]).to eq(["n", ["/held"], []])
    end

    it "still holds a /command nothing runs, for the next you>" do
      ask_with("/goal off", "n")

      expect([rail.held_lines, history.kept]).to eq([["/goal off"], []])
    end

    it "keeps the refused line in history, so it is not lost" do
      ask_with("network", "n")

      expect(history.kept).to eq(["network"])
    end

    it "says nothing about a dropped line once the prompt is answered" do
      ask_with("please also fix the tests", "also this\nand this", "n")

      expect(screen.said.map(&:first)).to eq(%i[note note])
    end
  end

  describe ".short_choice" do
    it "is the containment's short face for a bash call that reads no secrets" do
      expect(described_class.short_choice(pending)).to eq("y runs it unconfined, with network")
    end

    it "is the same short face where confinement is off, since a plain y then runs it unconfined" do
      off = Lain::Approval::Parked::Queue::Pending.new(effect:, identity: Lain::Requester.main, clock: -> { 0.0 },
                                                       containment: Lain::Confine::Sandbox::Containment::OFF)

      expect(described_class.short_choice(off)).to eq("y runs it unconfined, with network")
    end

    it "says nothing for a call that is not bash" do
      write = Lain::Effect::ToolCall.new(tool_use_id: "tu_w", name: "write", input: { path: "a.rb" })
      held = Lain::Approval::Parked::Queue::Pending.new(effect: write, identity: Lain::Requester.main,
                                                        clock: -> { 0.0 })

      expect(described_class.short_choice(held)).to be_nil
    end
  end

  describe ".choice" do
    it "says a plain y runs a bash call that reads no secrets unconfined" do
      expect(described_class.choice(pending)).to eq("y runs it unconfined, with network")
    end

    it "says nothing for a call that is not bash" do
      write = Lain::Effect::ToolCall.new(tool_use_id: "tu_w", name: "write", input: { path: "a.rb" })
      held = Lain::Approval::Parked::Queue::Pending.new(effect: write, identity: Lain::Requester.main, clock: lambda {
        0.0
      })

      expect(described_class.choice(held)).to be_nil
    end
  end
end
