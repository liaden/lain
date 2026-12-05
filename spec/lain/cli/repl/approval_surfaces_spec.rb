# frozen_string_literal: true

require "async"

# Support kept out of the RSpec block (Lint/ConstantDefinitionInBlock).
module ApprovalSurfacesSpecSupport
  # The minimal effect a {Approval::Parked::Queue::Pending} reads -- a name, an input,
  # and the tool_use_id the park record correlates on.
  Effect = Struct.new(:name, :input, :tool_use_id)

  # A surface stand-in with the real surfaces' SHAPE: record the queue handed
  # to it, then park forever, exactly as `loop { decide(queue.dequeue) }` and
  # a surface's poll loop do. It OBSERVES without consuming (queue.rb's
  # two-surface discipline), so the sibling human surface still sees every
  # pending and this spy can never make the fan-out pass by stealing the work.
  # Parking rather than returning is deliberate: a stand-in that fell off the
  # end of its block would look identical whether it was given a fiber or
  # merely called, and "given a fiber" is the whole claim under test.
  class SpySurface
    # Long enough that the spy never busies the reactor, short enough that a
    # stopped task unwinds promptly.
    POLL = 0.01

    attr_reader :queues

    def initialize
      @queues = []
    end

    def watch(queue)
      @queues << queue
      loop { Async::Task.current.sleep(POLL) }
    end
  end

  # The remote surface reads the agenda it was built over, so it is handed no
  # queue: the spy records that it was started, then parks like the others.
  class SpyRemote
    attr_reader :starts

    def initialize
      @starts = 0
    end

    def watch
      @starts += 1
      loop { Async::Task.current.sleep(SpySurface::POLL) }
    end
  end
end

# The fan-out a conversation opens ({Lain::CLI::Repl::ConversationScope}): `watch(task)`
# spawns one fiber per LIVE surface over one queue, splats the opt-in
# surfaces in without leaving a nil hole, and spawns nothing at all when no
# queue was wired (an unattended run).
#
# Every example asserts on an effect a fiber HAD -- a pending approved by a
# sibling, a queue a spy was handed, a read the conductor served -- because
# "passes because nothing ran" is the easy failure in a three-fiber test. The
# queue's timeout is short on purpose: it is the counterfactual. A surface that
# never got a fiber leaves its pending to the fail-closed clock, which denies
# it and signs the denial `timeout`, so the absence is visible rather than
# quiet.
RSpec.describe Lain::CLI::Repl::ApprovalSurfaces do
  let(:journal_io) { StringIO.new }
  let(:journal) { Lain::Journal.new(io: journal_io) }
  # A REAL queue, not a double: the claim is that N surfaces watch ONE queue
  # and a SIBLING fiber wakes the parked gated call, and only the real
  # park/decide path can show that.
  let(:queue) { Lain::Approval::Parked::Queue.new(journal:, timeout: 0.1) }
  # A REAL terminal over a StringIO, because a cockpit's chat announces a parked
  # call through the frontend's own one-line note, and what it printed is half
  # of what these examples assert.
  let(:output) { StringIO.new }
  # The chat's mode layers as the terminal reads them, and every note the
  # `notify` layer handed to tmux.
  let(:raised) { [] }
  let(:displayed) { [] }
  let(:tty) do
    Lain::Frontend::TTY.new(channel: Lain::Channel.new, output:, input: StringIO.new,
                            history_path: File.join(@dir, "history"),
                            layers: -> { Lain::Mode::LayerSet.new(raised) }, tmux: ->(note) { displayed << note })
  end
  # The seam {#approval_surface}'s reader routes through. "y" is the ONLY way a
  # pending can end up approved at all, so an approval is proof this reader ran
  # -- on the TTY surface's own fiber, since the gated fiber is parked.
  let(:conductor) { instance_double(Lain::CLI::Conductor, read_reply: "y") }
  let(:editor) { ApprovalSurfacesSpecSupport::SpySurface.new }
  let(:secret_surface) { ApprovalSurfacesSpecSupport::SpySurface.new }

  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      example.run
    end
  end

  def surfaces(approvals: queue, attached: nil, secret: nil, remote: nil, **terminal)
    described_class.new(approvals:, secret_surface: secret, tty:, conductor:, remote:, **terminal)
                   .tap { |built| built.bind_editor(attached) }
  end

  def effect = ApprovalSurfacesSpecSupport::Effect.new("bash", { "command" => "ls" }, "tu_1")

  def decisions
    parks = journal_records(journal_io, "park").to_h { |record| [record["park_id"], record["subject"]] }
    journal_records(journal_io, "answer").map { |answer| answer.merge(parks.fetch(answer["park_id"]).except("type")) }
  end

  # Spawn the fan-out and drive ONE real gated call through it. Returns the
  # verdict the gated fiber received and the tasks `watch` handed back; the
  # spies, the conductor, and the journal carry the rest of the evidence.
  # `with_timeout` bounds the whole thing so a fan-out that spawned no
  # answerer AND no clock fails in words rather than hanging the suite.
  def fan_out(attached: nil, secret: nil, context: nil, remote: nil)
    Sync do |task|
      watched = surfaces(attached:, secret:, remote:).watch(task)
      gated = task.async { queue.call(effect, context) }
      { verdict: task.with_timeout(2) { gated.wait }, watched: }
    ensure
      watched&.each { |surface| surface&.stop }
    end
  end

  # The unattended shape: no queue was wired. `watch`'s return is handed back for
  # the example to assert on, and anything it DID spawn is stopped -- a fan-out
  # that ignored the guard would otherwise park its fibers forever and hang
  # this Sync instead of failing it.
  def watch_without_a_queue
    Sync do |task|
      watched = surfaces(approvals: nil, attached: editor, secret: secret_surface).watch(task)
      watched
    ensure
      watched&.each { |surface| surface&.stop }
    end
  end

  it "answers the parked call at the TTY surface it builds -- a sibling fiber, never the gated one" do
    expect(fan_out[:verdict]).to be(true)
  end

  it "routes that surface's read through the conductor, over THIS session's tty" do
    fan_out

    expect(conductor).to have_received(:read_reply).with(/approve bash/)
  end

  it "signs the decision with the TTY surface's own name, so a transcript names who approved" do
    fan_out

    expect(decisions.last.fetch("surface")).to eq(Lain::Frontend::ApprovalPolicy::SURFACE)
  end

  # The desktop notifier was a peer here until it was deleted, and the COUNT
  # plus WHO ANSWERED is what says so: a chat with nothing opt-in wired watches
  # the queue with exactly one surface, the terminal's, and the verdict carries
  # its name.
  it "watches with the terminal surface alone when nothing opt-in is wired" do
    result = fan_out

    expect(result[:watched].size).to eq(1)
    expect(decisions.last.fetch("surface")).to eq(Lain::Frontend::ApprovalPolicy::SURFACE)
  end

  # Opt-in behind --secret-oracle: a local model triaging the parked reads
  # that carry sensitive regions, ahead of the human.
  describe "--secret-oracle: the local-model triage surface" do
    it "hands it the SAME queue the TTY surface watches when one is wired" do
      fan_out(secret: secret_surface)

      expect(secret_surface.queues).to contain_exactly(be(queue))
    end

    it "spawns a fiber for it too, making two" do
      expect(fan_out(secret: secret_surface)[:watched].size).to eq(2)
    end

    # The size AND the class of every member, because that is what the splat's
    # comment claims and a size alone would survive an `Async::Task` gaining
    # `to_a` -- the exact upgrade this pin exists to catch.
    it "makes three with every opt-in surface up, one of them the chat's note rather than its read" do
      result = fan_out(attached: editor, secret: secret_surface)

      expect(result[:watched].size).to eq(3)
      expect(result[:watched]).to all(be_an_instance_of(Async::Task))
      expect(conductor).not_to have_received(:read_reply)
    end

    it "spawns nothing for it by default, which is every chat launched without the flag" do
      fan_out

      expect(secret_surface.queues).to be_empty
    end
  end

  # These examples and the one above are the closest anything came to
  # pinning the editor surface's ABSENCE as correct, and they did not: the
  # counts they assert are counts for the inputs they give, and an unattached
  # editor really is one. What was missing was any example giving the other
  # input at all -- which is the same shape as a capability with no reachable
  # construction, one step further out.
  #
  # With the editor attached the chat pane READS NOTHING for a parked call: the
  # human's ruling puts the answer in lain://approval, and a `[y/N]` beside it
  # is a second reader for a line typed ahead to land in. What the chat keeps is
  # one line saying where to look.
  describe "--nvim: the editor's own approval list answers, and the chat only announces" do
    def notes = output.string.split(/(?=^\d\d:\d\d:\d\d ! )/).grep(%r{lain://approval})

    it "spawns a fiber for it beside the chat's note, so a parked call is drawn where the human is looking" do
      expect(fan_out(attached: editor)[:watched].size).to eq(2)
    end

    it "hands it the SAME queue the TTY surface watches, never a copy" do
      fan_out(attached: editor)

      expect(editor.queues).to contain_exactly(be(queue))
    end

    it "opens no terminal read for the parked call, so nothing typed in the chat can decide it" do
      result = fan_out(attached: editor)

      expect(conductor).not_to have_received(:read_reply)
      expect(decisions.last.fetch("surface")).to eq(Lain::Approval::Parked::Queue::TIMEOUT_SURFACE)
      expect(result[:verdict]).to be(false)
    end

    it "announces the parked call in the chat as its command's lines, then where to answer it" do
      fan_out(attached: editor)

      expect(notes)
        .to contain_exactly(a_string_matching(%r{! agent asks to run \(bash\):\n    ls\n  -- answer in .*/approve}))
    end

    it "announces a decision by its kind and summary, not as a tool it asks to run" do
      decision = Lain::Approval::Parked::Queue::Decision.new(requester: "egress", kind: "egress",
                                                             summary: "send 12 bytes", digest: "b3_abc")
      Sync do |task|
        watched = surfaces(attached: editor).watch(task)
        task.with_timeout(2) { task.async { queue.ask_decision(decision) }.wait }
        pumped_until(task, reason: "the lapse was said") { output.string.include?("denied after") }
        watched.each(&:stop)
      end

      expect(output.string).to include('egress asks egress: "send 12 bytes"')
      expect(output.string).not_to include("asks to run egress")
      expect(notes.join).to include('asks egress: "send 12 bytes"')
    end

    it "names a skill child by its label in the announcement" do
      child = Lain::Requester.new(name: "dev", role: "dev", skill: "gherkin-tests")
      Lain::CallContext.within(a_child_call(requester: child)) { fan_out(attached: editor) }

      expect(notes).to contain_exactly(a_string_including("! dev (gherkin-tests) asks to run (bash"))
    end

    it "says in the announcement how long the call has before it auto-denies" do
      fan_out(attached: editor)

      expect(notes).to contain_exactly(a_string_including("auto-denies in 0:01"))
    end

    context "when the parked call reads secrets the box cannot contain" do
      let(:queue) do
        Lain::Approval::Parked::Queue.new(journal:, timeout: 0.1,
                                          containment: Lain::Confine::Sandbox::Containment.unable("no bwrap"))
      end

      it "says in the announcement why the call would not run contained" do
        reads_env = Lain::Approval::Disclosure.new(holdings: { ".env" => 1 }, unnameable: false)
        fan_out(attached: editor, context: Struct.new(:identity, :disclosure).new(Lain::Requester.main, reads_env))

        expect(notes).to contain_exactly(a_string_including("lain cannot contain it here (no bwrap)"))
      end
    end

    # Scenario: the prompts say what silence does
    context "when the project leaves silence unset" do
      let(:queue) do
        Lain::Approval::Parked::Queue.new(journal:, timeout: 0.1,
                                          silence: Lain::Approval::Silence.from(Lain::Config.empty))
      end

      it "says in the announcement the call postpones, not that it auto-denies" do
        fan_out(attached: editor)

        expect(notes).to contain_exactly(a_string_including("postpones in 0:01"))
        expect(notes.join).not_to include("auto-denies")
      end

      it "says in the lapse line that the call was postponed" do
        Sync do |task|
          watched = surfaces(attached: editor).watch(task)
          task.with_timeout(2) { task.async { queue.call(effect, nil) }.wait }
          pumped_until(task, reason: "the lapse was said") { output.string.include?("postponed after") }
          watched.each(&:stop)
        end

        expect(output.string).to include("postponed after 0:01 with no answer")
      end
    end

    it "adds the ladder's note to the announcement, inspected on one line" do
      Sync do |task|
        watched = surfaces(attached: editor).watch(task)
        context = Lain::Approval::Escalation::Noted.new(nil, "cat is /x/\e[2K\nforged")
        task.with_timeout(2) { task.async { queue.call(effect, context) }.wait }
        watched.each(&:stop)
      end

      expect(notes.sole).to include('; "cat is /x/\\e[2K\\nforged"')
      expect(output.string).not_to include("\e[2K")
    end

    it "names the judge's deferral in the announcement, once" do
      Sync do |task|
        watched = surfaces(attached: editor).watch(task)
        context = Lain::Approval::Judged::Deferred.new(Lain::Approval::Escalation::Noted.new(nil, "cat is /x/"))
        task.with_timeout(2) { task.async { queue.call(effect, context) }.wait }
        watched.each(&:stop)
      end

      expect(notes.sole.scan(Lain::Approval::Judged::DEFERRAL_NOTE).size).to eq(1)
      expect(notes.sole).to include('; "cat is /x/"; the judge deferred this')
    end

    it "does not claim a deferral for a call the judge never saw" do
      fan_out(attached: editor)

      expect(notes.sole).not_to include(Lain::Approval::Judged::DEFERRAL_NOTE)
    end

    it "says once, in the chat, that the clock denied a call nobody answered" do
      Sync do |task|
        watched = surfaces(attached: editor).watch(task)
        task.with_timeout(2) { task.async { queue.call(effect, nil) }.wait }
        pumped_until(task, reason: "the lapse was said") { output.string.include?("denied after") }
        watched.each(&:stop)
      end

      expect(output.string.scan("denied after 0:01 with no answer").size).to eq(1)
      expect(output.string).to include("asks to run (bash)")
    end

    it "rings once for a parked call and not again when the clock denies it" do
      Sync do |task|
        watched = surfaces(attached: editor).watch(task)
        task.with_timeout(2) { task.async { queue.call(effect, nil) }.wait }
        pumped_until(task, reason: "the lapse was said") { output.string.include?("denied after") }
        watched.each(&:stop)
      end

      expect(output.string.count("\a")).to eq(1)
    end

    it "rings again for a second call that parks" do
      Sync do |task|
        watched = surfaces(attached: editor).watch(task)
        2.times { task.with_timeout(2) { task.async { queue.call(effect, nil) }.wait } }
        pumped_until(task, reason: "both lapses were said") { output.string.scan("denied after").size == 2 }
        watched.each(&:stop)
      end

      expect(output.string.count("\a")).to eq(2)
    end

    it "names a skill child by its label when the clock denies its call" do
      child = Lain::Requester.new(name: "dev", role: "dev", skill: "gherkin-tests")
      Sync do |task|
        watched = surfaces(attached: editor).watch(task)
        asked = a_child_call(requester: child)
        task.with_timeout(2) { task.async { Lain::CallContext.within(asked) { queue.call(effect, nil) } }.wait }
        pumped_until(task, reason: "the lapse was said") { output.string.include?("denied after") }
        watched.each(&:stop)
      end

      expect(output.string).to include("! dev (gherkin-tests) asks to run (bash")
    end

    context "when the prompt draws before the clock" do
      let(:queue) { Lain::Approval::Parked::Queue.new(journal:, timeout: 0.3) }

      it "says nothing of the lapse for a call whose prompt drew, leaving that line to the prompt" do
        Sync do |task|
          watched = surfaces(attached: editor).watch(task)
          gated = task.async { queue.call(effect, nil) }
          pumped_until(task, reason: "the call was parked") { queue.reject(&:decided?).any? }
          queue.reject(&:decided?).each(&:drawn)
          task.with_timeout(2) { gated.wait }
          settle_for(task, 0.05)
          watched.each(&:stop)
        end

        expect(output.string.lines.grep(/denied after/)).to be_empty
      end
    end

    it "starts the announcement with the time it was made" do
      raised << :quiet
      fan_out(attached: editor)

      expect(notes).to contain_exactly(match(/\A\d\d:\d\d:\d\d ! agent asks to run/))
    end

    it "starts the lapse line with the time too" do
      raised << :quiet
      Sync do |task|
        watched = surfaces(attached: editor).watch(task)
        task.with_timeout(2) { task.async { queue.call(effect, nil) }.wait }
        pumped_until(task, reason: "the lapse was said") { output.string.include?("denied after") }
        watched.each(&:stop)
      end

      expect(output.string).to match(/^\d\d:\d\d:\d\d ! agent asks to run \(bash\):\n    .*\n  -- denied after/)
    end

    it "says a call closed because its requester was stopped, not that someone decided it" do
      raised << :quiet
      Sync do |task|
        watched = surfaces(attached: editor).watch(task)
        gated = task.async { queue.call(effect, nil) }
        pumped_until(task, reason: "the call was announced") { notes.any? }
        gated.stop
        pumped_until(task, reason: "the closure was said") { output.string.include?("requester was stopped") }
        watched.each(&:stop)
      end

      expect(output.string)
        .to match(/^\d\d:\d\d:\d\d ! agent asks to run \(bash\):\n    .*\n  -- closed: its requester/)
      expect(output.string).not_to include("abandoned")
    end

    # A watch stopped and started again over the same parked call -- a chat
    # whose conversation restarts its surfaces -- does not announce it twice:
    # "this just arrived" is false by then.
    it "announces a call once however many watches it stays parked through" do
      Sync do |task|
        built = surfaces(attached: editor)
        gated = task.async { queue.call(effect, nil) }
        2.times do
          watched = built.watch(task)
          settle_for(task, 0.05)
          watched.each(&:stop)
        end
        gated.stop
      end

      expect(notes.size).to eq(1)
    end

    it "tells the conversation's attention a call is outstanding while it is parked, and not after" do
      attention = Lain::CLI::Repl::ConversationScope::Attention.new

      readings = Sync do |task|
        watched = surfaces(attached: editor).watch(task, attention:)
        gated = task.async { queue.call(effect, nil) }
        parked = attention.outstanding?
        queue.first.approve(surface: Lain::Frontend::Neovim::ApprovalView::SURFACE)
        gated.wait
        [parked, attention.outstanding?].tap { watched.each(&:stop) }
      end

      expect(readings).to eq([true, false])
    end

    # The note's own write can fail -- the characteristic failure is the
    # terminal going away -- and the fiber announcing every later call must not
    # die of it, or leave Async's own warning in the chat pane instead.
    it "reports a note that failed to render once, and keeps announcing later calls" do
      notes = 0
      allow(tty).to receive(:render_wait).and_wrap_original do |original, *args|
        notes += 1
        raise Errno::EPIPE if notes == 1

        original.call(*args)
      end

      alive = Sync do |task|
        watched = surfaces(attached: editor).watch(task)
        first = task.async { queue.call(effect, nil) }
        pumped_until(task, reason: "the first note was attempted") { notes.positive? }
        second = task.async { queue.call(ApprovalSurfacesSpecSupport::Effect.new("bash", { "command" => "pwd" }, "tu_2"), nil) }
        pumped_until(task, reason: "the second call was announced") { output.string.include?("pwd") }
        watched.first.running?.tap { (watched + [first, second]).each(&:stop) }
      end

      expect(alive).to be(true)
      expect(output.string.lines.grep(/could not announce/).size).to eq(1)
    end

    # The note is a wait on the human, so it rings with no layer set and names
    # the call.
    it "rings the terminal with the note with no layer set" do
      Sync do |task|
        watched = surfaces(attached: editor).watch(task)
        gated = task.async { queue.call(effect, nil) }
        pumped_until(task, reason: "the note rang") { displayed.any? }
        queue.first.approve(surface: Lain::Frontend::Neovim::ApprovalView::SURFACE)
        task.with_timeout(2) { gated.wait }
        watched.each(&:stop)
      end

      expect(output.string.count("\a")).to eq(1)
      expect(displayed).to contain_exactly(a_string_including("asks to run (bash", "/approve"))
    end

    it "announces without ringing under quiet" do
      raised << :quiet
      fan_out(attached: editor)

      expect(notes.size).to eq(1)
      expect(output.string).not_to include("\a")
      expect(displayed).to be_empty
    end

    it "spawns nothing for an editor that is not attached, which is every headless chat" do
      watched = fan_out[:watched]

      expect(watched).to contain_exactly(an_instance_of(Async::Task))
      expect(editor.queues).to be_empty
    end
  end

  # A plain chat's parked call is the inline `[y/N]` itself, drawn where the
  # human is already typing -- an arrival line would be a second announcement
  # of the prompt in front of them, so a quiet human is not rung either.
  it "keeps the inline [y/N] silent under quiet" do
    raised << :quiet

    fan_out

    expect(conductor).to have_received(:read_reply).with(/approve bash/)
    expect(output.string).not_to include("\a")
    expect(displayed).to be_empty
  end

  it "compacts the absent opt-in surfaces away rather than leaving a nil hole in the set" do
    watched = fan_out[:watched]

    # Repl#respond's ensure walks this set to stop each surface, so a nil
    # member is a hole in the shutdown path, not a cosmetic detail.
    expect(watched).to contain_exactly(an_instance_of(Async::Task))
  end

  describe "remote relay: the phone's surface" do
    let(:remote) { ApprovalSurfacesSpecSupport::SpyRemote.new }

    it "returns the same surfaces it returns today when no relay is set" do
      expect(fan_out(remote: nil)[:watched]).to contain_exactly(an_instance_of(Async::Task))
    end

    it "spawns a fiber for the remote surface beside the terminal's when one is wired" do
      result = fan_out(remote:)

      expect(result[:watched]).to contain_exactly(an_instance_of(Async::Task), an_instance_of(Async::Task))
      expect(remote.starts).to eq(1)
    end

    # --human remote: the phone is the only one who answers, and a [y/N] on a
    # terminal nobody reads would be a second reader for a line nobody types.
    context "when nobody answers at the terminal" do
      def remote_only
        Sync do |task|
          watched = surfaces(remote:, terminal: false).watch(task)
          parked(task) { { watched:, decided: queue.any?(&:decided?), written: output.string } }
        ensure
          watched&.each { |surface| surface&.stop }
        end
      end

      # A short look after the call parks: a terminal surface would have answered it by then.
      def parked(task)
        gated = task.async { queue.call(effect, nil) }
        pumped_until(task, reason: "the call parked and the phone's surface started") do
          queue.any? && remote.starts.positive?
        end
        settle_for(task, 0.03)
        yield.tap { gated.stop }
      end

      it "starts the remote surface and no terminal surface" do
        expect([remote_only[:watched].size, remote.starts]).to eq([1, 1])
      end

      it "reads nothing at the terminal, so the parked call waits for the phone" do
        result = remote_only

        expect(conductor).not_to have_received(:read_reply)
        expect([result[:decided], result[:written]]).to eq([false, ""])
      end
    end

    it "starts no remote surface for an unattended run, which has no queue for it to answer" do
      Sync do |task|
        expect(surfaces(approvals: nil, remote:).watch(task)).to be_nil
      end

      expect(remote.starts).to eq(0)
    end
  end

  describe "unattended: no queue was wired" do
    it "spawns nothing at all, and says so by answering nil" do
      expect(watch_without_a_queue).to be_nil
    end

    it "hands no surface the queue it does not have" do
      watch_without_a_queue

      expect([editor.queues, secret_surface.queues]).to all(be_empty)
    end

    it "builds no approval policy either: an unwatched session pays for no surface" do
      expect(Lain::Frontend::ApprovalPolicy).not_to receive(:new)

      watch_without_a_queue
    end
  end

  # The secret surface is a REQUIRED keyword: a defaulted one turns "the
  # caller forgot to wire it" into a surface that is silently inert, which is
  # the flag-that-wires-nothing failure read from the other end.
  it "refuses to be built without being told about the secret surface" do
    expect { described_class.new(approvals: queue, tty:, conductor:) }
      .to raise_error(ArgumentError, /secret_surface/)
  end

  it "memoizes the policy it builds, so every watch of one session shares one surface" do
    built = surfaces

    expect(built.approval_surface).to be(built.approval_surface)
  end

  # This class builds the SECOND of the three Frontend::ApprovalPolicys a
  # process can hold (the switchboard's /approve prompt is the first, and
  # Command::Surface's fallback the third), and nothing coordinates them. So
  # "the watch surface shows what a read would release" is a claim about THIS
  # construction and has to be asserted here: an ApprovalPolicy that grew a
  # ledger or a renderer as a constructor collaborator would leave this one
  # wired differently from the drain prompt, and the two would disagree about
  # what has already been released with every object present and nothing to see.
  describe "a parked call carrying outstanding sensitive regions" do
    let(:secret) { "sk-ant-api03-QZ9vK2mR7xT4wL8nB3jH6yD1sA5fG0pE" }
    let(:regions) { Lain::Sensitivity::Regions.detect("API_KEY=#{secret}\n") }
    let(:outstanding) { Lain::Approval::Parked::Queue::Outstanding.new(path: "/repo/.env", regions:) }

    def fan_out_disclosing
      Sync do |task|
        watched = surfaces.watch(task)
        gated = task.async { queue.adjudicate(effect, nil, outstanding:) }
        task.with_timeout(2) { gated.wait }
      ensure
        watched&.each { |surface| surface&.stop }
      end
    end

    it "asks the human at this surface which file, and how many regions are outstanding" do
      fan_out_disclosing

      expect(conductor).to have_received(:read_reply)
        .with(a_string_starting_with('"/repo/.env": 1 sensitive region outstanding -- '))
    end

    it "puts none of the regions' bytes on the terminal" do
      fan_out_disclosing

      expect(conductor).not_to have_received(:read_reply).with(a_string_including(secret))
    end
  end
end
