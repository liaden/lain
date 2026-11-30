# frozen_string_literal: true

require "fileutils"
require "neovim"
require "socket"
require "timeout"
require "tmpdir"

# The changeset review as the EDITOR's two answering writes see it: the
# far side of {Lain::Frontend::Neovim#bind_changeset_review}, recording what
# reached it and answering whatever verdict an example asked for. The same duck
# {Lain::CLI::HumanReplies} binds for the acked gestures -- a wiring binds one
# object to both rails -- so this records only the two messages this rail sends.
class RecordingReviewWrites
  def initialize(refusal: nil)
    @refusal = refusal
    @wrote = []
  end

  attr_reader :wrote

  def wrote_annotation(note)
    @wrote << [:annotation, note]
    @refusal
  end

  def wrote_verdict(verdict)
    @wrote << [:verdict, verdict]
    @refusal
  end

  def wrote_close
    @wrote << [:close]
    @refusal
  end
end

# {RpcThread::Listener}'s own contract, plain Ruby -- no editor needed. The
# round trip that actually WIRES a listener into a live nvim session is the
# :nvim group's job (neovim_spec.rb, neovim_request_spec.rb,
# neovim_runtime_spec.rb); this file pins the abstract base's refusal and
# {Listener::Null}'s no-op answers on their own.
RSpec.describe Lain::Frontend::Neovim::RpcThread::Listener do
  subject(:listener) { described_class.new }

  describe "the abstract base" do
    it "refuses RPC-thread death" do
      expect { listener.died }.to raise_error(NotImplementedError, /must implement #died/)
    end

    it "refuses a resend" do
      expect { listener.resend(["line"]) }.to raise_error(NotImplementedError, /must implement #resend/)
    end

    it "refuses a compose write" do
      expect { listener.compose_written(["line"], 1) }
        .to raise_error(NotImplementedError, /must implement #compose_written/)
    end

    it "refuses a compose abandon" do
      expect { listener.compose_abandoned(1) }
        .to raise_error(NotImplementedError, /must implement #compose_abandoned/)
    end

    it "refuses a question write" do
      expect { listener.question_written(["line"], "blake3:x") }
        .to raise_error(NotImplementedError, /must implement #question_written/)
    end

    it "refuses a question abandon" do
      expect { listener.question_abandoned("blake3:x") }
        .to raise_error(NotImplementedError, /must implement #question_abandoned/)
    end

    it "refuses a review annotate write" do
      expect { listener.review_annotated({ "side" => "new" }) }
        .to raise_error(NotImplementedError, /must implement #review_annotated/)
    end

    it "refuses a review verdict write" do
      expect { listener.review_verdict_given("approve") }
        .to raise_error(NotImplementedError, /must implement #review_verdict_given/)
    end

    it "refuses a review close" do
      expect { listener.review_close_given }
        .to raise_error(NotImplementedError, /must implement #review_close_given/)
    end
  end
end

RSpec.describe Lain::Frontend::Neovim::RpcThread::Listener::Null do
  subject(:null) { described_class.new }

  it "answers every hand-off as a silent no-op" do
    expect(null.died).to be_nil
    expect(null.resend(["line"])).to be_nil
    expect(null.compose_written(["line"], 3)).to be_nil
    expect(null.compose_abandoned(3)).to be_nil
    expect(null.question_abandoned("blake3:x")).to be_nil
  end

  # The ONE hand-off a Null cannot answer with silence. `bufhidden = "hide"`
  # means a lain://question buffer OUTLIVES the attach that made it, so a write
  # really can arrive at a frontend wiring no view -- and nil there means "taken"
  # to the editor, which clears 'modified' and drops the human's text as saved.
  it "refuses a question write rather than claiming it was taken" do
    expect(null.question_written(["line"], "blake3:x")).to eq(described_class::UNANSWERABLE)
    expect(described_class::UNANSWERABLE).to include("no question")
  end

  # {UNANSWERABLE}'s reason, one surface over: both review writes ANSWER, so nil
  # from a Null would clear 'modified' and report the human's note recorded by a
  # frontend that has nowhere to put it.
  it "refuses both review writes rather than claiming they were recorded" do
    expect(null.review_annotated({ "side" => "new" })).to eq(described_class::UNREVIEWABLE)
    expect(null.review_verdict_given("approve")).to eq(described_class::UNREVIEWABLE)
    expect(null.review_close_given).to eq(described_class::UNREVIEWABLE)
    expect(described_class::UNREVIEWABLE).to include("no review surface")
  end

  it "is the RpcThread default, so a caller wiring none of the four gets a real duck" do
    rpc = Lain::Frontend::Neovim::RpcThread.new(socket_path: "/nonexistent")

    expect(rpc.instance_variable_get(:@listener)).to be_a(described_class)
  ensure
    rpc&.stop
  end
end

# The outbound door, on its own: queue-and-wake is one act, and what a refused
# post answers is one policy. Both were copied five times inside RpcThread
# before this object existed, and the three refusing copies had already drifted
# into two different answers for one fact.
RSpec.describe Lain::Frontend::Neovim::RenderInlet do
  let(:wakes) { [] }
  let(:waker) { -> { wakes << :woke } }

  # The three review entry points are the same door, one capability wider:
  # a queue push and a wake, answering nil when it landed.
  let(:revisions) { { "old" => "base0", "new" => "head1" } }

  it "wakes the loop for every post and answers that it landed" do
    inlet = described_class.new(waker:, capacity: 16)

    expect(inlet.post_render(["a"])).to be_nil
    expect(inlet.post_view("lain://timeline", ["b"])).to be_nil
    expect(inlet.open_compose(["draft"], 3)).to be_nil
    expect(inlet.open_question(["## `q` (choose one)"], "blake3:c0ffee")).to be_nil
    expect(inlet.open_review("/epics/alpha/epic.md", 7, "alpha")).to be_nil
    expect(inlet.review_refused("generation 7 is not open")).to be_nil
    expect(inlet.set_review(["  M lib/lain/agent.rb"], 3, %w[old new])).to be_nil
    expect(inlet.open_changeset("lib/lain/agent.rb", ["was"], 12, revisions)).to be_nil
    expect(inlet.set_thread("anchor-1", ["why this way?"])).to be_nil
    expect(inlet.set_epic_doc("lain://epic/a/research.md", ["# R"])).to be_nil
    expect(inlet.review_focus).to be_nil
    expect(inlet.review_settled).to be_nil
    expect(inlet.question_settled("blake3:c0ffee", "09:05")).to be_nil
    expect(wakes.size).to eq(13)
  end

  it "queues a notice without parking, answering nil when it landed" do
    inlet = described_class.new(waker:, capacity: 16)

    expect(inlet.notice("done in 12s, 3 turns")).to be_nil
    expect(wakes.size).to eq(1)
  end

  it "answers its own words for a notice when the queue is full" do
    inlet = described_class.new(waker:, capacity: 1)
    inlet.post_render(["fills the one slot"])

    expect(inlet.notice("done")).to eq(described_class::UNREPORTED)
  end

  # An editor that stopped draining and an editor that died are ONE fact from a
  # caller's side: nobody is taking this. What each open ANSWERS is not one
  # sentence, though -- a human trying to answer a question was being told
  # "composing needs an attached editor", and the same defect was one caller
  # over on the review open. The refusal is now the caller's own word, and there
  # is no default to inherit the wrong one from.
  def refusals(inlet)
    { compose: inlet.open_compose(["draft"], 1),
      question: inlet.open_question(["## `q` (choose one)"], "blake3:c0ffee"),
      review: inlet.open_review("/epics/alpha/epic.md", 1, "alpha"),
      refusal: inlet.review_refused("nobody will read this"),
      sidebar: inlet.set_review(["  M lib/lain/agent.rb"], 3, %w[old new]),
      changeset: inlet.open_changeset("lib/lain/agent.rb", ["was"], 12, revisions),
      thread: inlet.set_thread("anchor-1", ["why this way?"]),
      epic_doc: inlet.set_epic_doc("lain://epic/a/research.md", ["# R"]),
      focus: inlet.review_focus,
      settled: inlet.review_settled }
  end

  def own_words
    { compose: Lain::Frontend::Neovim::Compose::DETACHED,
      question: Lain::Frontend::Neovim::QuestionView::DETACHED,
      review: described_class::REVIEW_DETACHED,
      refusal: described_class::UNREPORTED,
      sidebar: described_class::SIDEBAR_DETACHED,
      changeset: described_class::CHANGESET_DETACHED,
      thread: described_class::THREAD_DETACHED,
      epic_doc: described_class::EPIC_DOC_DETACHED,
      focus: described_class::FOCUS_DETACHED,
      settled: described_class::SETTLE_UNREPORTED }
  end

  it "refuses every open in its own words when the queue is full" do
    inlet = described_class.new(waker:, capacity: 1)
    inlet.post_render(["fills the one slot"])

    expect(refusals(inlet)).to eq(own_words)
  end

  it "refuses every open in its own words once the loop is gone" do
    inlet = described_class.new(waker:, capacity: 8)
    inlet.close

    expect(refusals(inlet)).to eq(own_words)
  end

  # Each sentence names the surface the human was actually using, which is the
  # whole reason the refusal is a parameter rather than one shared default.
  #
  # Counted AGAINST THE TABLE rather than against a literal: a rail added here
  # joins the law by itself, where a hardcoded count is a number somebody has to
  # remember to bump -- and one that was not bumped reads as "still distinct"
  # while saying nothing about the sentence just added.
  it "gives every surface a distinct sentence" do
    expect(own_words.values.uniq.size).to eq(own_words.size)
  end

  it "refuses a question settle without blocking when the queue is full" do
    inlet = described_class.new(waker:, capacity: 1)
    inlet.post_render(["fills the one slot"])

    answered = Timeout.timeout(2) { inlet.question_settled("blake3:c0ffee", "09:05") }

    expect(answered).to eq(Lain::Frontend::Neovim::QuestionView::DETACHED)
  end

  # {QuestionView} posts from INSIDE its own lock, so a blocking push here
  # would hold that lock against a full queue -- and the same lock is what the
  # editor's write takes. A blocking `push` passes every end-to-end spec in the
  # repo, so the flag is pinned where it can actually be observed: a full queue
  # must ANSWER, in bounded time, rather than park this thread.
  it "refuses a question open without ever blocking on a full queue" do
    inlet = described_class.new(waker:, capacity: 1)
    inlet.post_render(["fills the one slot"])

    answered = Timeout.timeout(2) { inlet.open_question(["## `q` (choose one)"], "blake3:c0ffee") }

    expect(answered).to eq(Lain::Frontend::Neovim::QuestionView::DETACHED)
  end

  # The blocking posts keep raising: a background renderer meeting a dead
  # queue is {Neovim#post}'s to rescue, and swallowing it here would hide the
  # RPC thread's death from the one place that reports it.
  it "lets a render post meet the closed queue rather than answering a notice" do
    inlet = described_class.new(waker:, capacity: 8)
    inlet.close

    expect { inlet.post_render(["a"]) }.to raise_error(ClosedQueueError)
  end

  it "hands the loop everything queued, in order" do
    inlet = described_class.new(waker:, capacity: 8)
    session = instance_double(Neovim::Session)
    client = instance_double(Neovim::Client, session:)
    allow(session).to receive(:notify)
    inlet.open_review("/epics/alpha/epic.md", 7, "alpha")

    inlet.drain(client)

    expect(session).to have_received(:notify).with(
      "nvim_exec_lua", Lain::Frontend::Neovim::RenderQueue::DISPATCH,
      ["open_review", ["/epics/alpha/epic.md", 7, "alpha"]]
    )
  end
end

# THE SEAM BETWEEN THE TWO, which neither of their own describes can see. The
# block above builds a {RenderInlet} directly and never names {RpcThread}, so it
# is structurally incapable of observing the delegator list -- and every caller
# in `lib/` reaches these rails through the THREAD, never through the inlet
# (`Review::Surface::Neovim`, `ChangesetDiff`, `ThreadView`, the frontend's own
# views). A rail added to the inlet and forgotten there answers `NoMethodError`
# at the only place it is ever called.
#
# WHICH IS A SILENT REGRESSION AND NOT A LOUD ONE, and that is why this is a law
# rather than a convention. {Review::Surface.acknowledge} rescues `StandardError`
# and answers nil -- deliberately, and its own comment names the residual as a
# regression that cannot announce itself. Measured, once, on this card: the
# teardown rail was added to the inlet and left off the delegators, and the whole
# visible failure was one end-to-end example TIMING OUT with no error anywhere,
# while the round it was supposed to end went on handing stamps back. A missing
# delegator is therefore a regression of a BLOCKER wearing the face of a hang.
#
# DERIVED, never listed: the subject set is whatever the inlet publishes today,
# so a rail added tomorrow joins the law by itself. `close` and `drain` are
# excluded by name because they are the LOOP's lifecycle -- the thread owns them
# and answers them itself, which is a different relationship from handing a rail
# on.
RSpec.describe Lain::Frontend::Neovim::RpcThread, "the rails it hands on" do
  def rails
    (Lain::Frontend::Neovim::RenderInlet.public_instance_methods(false) - %i[close drain]).sort
  end

  it "delegates every rail the inlet publishes" do
    missing = rails.reject { |rail| described_class.public_method_defined?(rail) }

    expect(missing).to be_empty,
                       "RenderInlet rails missing from RpcThread's def_delegators: #{missing.inspect}. " \
                       "Every caller in lib/ reaches these through the thread, and " \
                       "Review::Surface.acknowledge swallows the NoMethodError."
  end
end

# `lain up` starts the editor and the chat side by side, and on a loaded box the chat can reach
# the socket before nvim listens on it.
RSpec.describe Lain::Frontend::Neovim::RpcThread, "attaching to an editor that is still starting" do
  let(:notices) { Thread::Queue.new }
  let(:socket) { HeadlessEditor.socket_path("lain-rpc-late-editor") }

  def waiting = "waiting for nvim to listen on #{socket}"

  def listen(path)
    HeadlessEditor::Session.new(path, spawn(HeadlessEditor.binary, *HeadlessEditor::FLAGS, "--listen", path,
                                            out: File::NULL, err: File::NULL))
  end

  def injected?(path = socket) = HeadlessEditor.connect(path).exec_lua("return type(_G.__lain) == 'table'", [])

  # The notice is the sign the attach has missed at least once, so the editor starts only after it.
  # True when the attach that started returned and injected the runtime.
  def attached_late?(rpc)
    attaching = Thread.new { rpc.start }
    expect(notices.pop).to eq(waiting)
    @editor = listen(socket)
    attaching.value.equal?(rpc) && injected?
  end

  after { @editor&.reap }

  it "attaches once an editor begins listening after the attach started, saying once that it waits", :nvim do
    rpc = described_class.new(socket_path: socket, notify: notices.method(:push))

    expect(attached_late?(rpc)).to be(true)
    expect(notices).to be_empty
  ensure
    rpc&.stop
  end

  it "waits out a stale socket file a dead editor left, which a starting nvim replaces", :nvim do
    UNIXServer.new(socket).close
    rpc = described_class.new(socket_path: socket, notify: notices.method(:push))

    expect(attached_late?(rpc)).to be(true)
  ensure
    rpc&.stop
  end

  it "says it waits through the chat's warning sink when built by the frontend", :nvim do
    frontend = Lain::Frontend::Neovim.new(forks: no_forks, channel: Lain::Channel.new, socket_path: socket,
                                          compose_notify: notices.method(:push))
    seen = Thread::Queue.new
    running = Thread.new { frontend.run { seen << injected? } }

    expect(notices.pop).to eq(waiting)
    @editor = listen(socket)
    running.join
    expect(seen.pop).to be(true)
  end

  # A wait that never gives up runs out of ticks or pauses and raises rather than spinning.
  def pause_into(pauses) = ->(seconds) { (pauses << seconds).size > 10 ? raise("still waiting") : nil }

  it "pauses one poll per miss and raises once its patience is spent, with no real waiting" do
    ticks = (0..10).each
    pauses = []
    rpc = described_class.new(socket_path: socket, patience: 3, clock: -> { ticks.next }, pause: pause_into(pauses),
                              notify: notices.method(:push))

    expect { rpc.start }.to raise_error(Errno::ENOENT)
    expect(pauses).to eq([described_class::ATTACH_POLL] * 3)
    expect(notices.size).to eq(1)
  ensure
    rpc&.stop
  end

  it "fails at once when the socket's directory does not exist, since no editor can listen there" do
    pauses = []
    missing = File.join(File.dirname(socket), "lain-rpc-no-dir-#{SecureRandom.hex(6)}", "nvim.sock")
    ticks = (0..10).each
    rpc = described_class.new(socket_path: missing, clock: -> { ticks.next }, pause: pause_into(pauses),
                              notify: notices.method(:push))

    expect { rpc.start }.to raise_error(Errno::ENOENT)
    expect(pauses).to be_empty
    expect(notices).to be_empty
  ensure
    rpc&.stop
  end

  # The clock never moves, so only the stop can end this wait.
  it "ends a wait when stopped, without spending its patience" do
    rpc = described_class.new(socket_path: socket, clock: -> { 0 }, notify: notices.method(:push))
    attaching = Thread.new { rpc.start }
    notices.pop

    rpc.stop

    expect { attaching.value }.to raise_error(Errno::ENOENT)
  end
end

# An editor that accepts the connection and never answers: the chat's attach is parked in its first
# request, so only a hangup or a stop can end it. Healthy nvim is never waited on by a clock here --
# the timeout only turns a hang into a failure.
RSpec.describe Lain::Frontend::Neovim::RpcThread, "attaching to an editor that never answers" do
  def ends_by_itself(seconds = 20, &) = Timeout.timeout(seconds, &)

  def stopped_editor
    home = Dir.mktmpdir("lain-rpc-stopped-home")
    @homes << home
    socket = HeadlessEditor.socket_path("lain-rpc-stopped")
    pid = spawn({ "HOME" => home }, HeadlessEditor.binary, *HeadlessEditor::FLAGS, "-u", "NONE", "--listen", socket,
                out: File::NULL, err: File::NULL)
    @editor = HeadlessEditor::Session.new(socket, pid)
    Timeout.timeout(HeadlessEditor::WAIT) { sleep 0.02 until File.exist?(socket) }
    HeadlessEditor.until_accepting(HeadlessEditor::WAIT) { Socket.unix(socket).close }
    Process.kill("STOP", pid)
    socket
  end

  before { @homes = [] }

  # The attach is parked once its first request sits in the gem waiting on an editor that will not answer.
  def parked? = Thread.list.any? { |thread| thread.backtrace&.any? { |line| line.include?("Neovim::Session#request") } }

  def await_parked = ends_by_itself { sleep 0.01 until parked? }

  after do
    Process.kill("CONT", @editor.pid) if @editor
    @editor&.reap
    @homes.each { |home| FileUtils.remove_entry(home) }
  end

  # The editor's socket channels other than the observer's own: what is left of an attach once it has let go.
  def attached_clients
    @watcher ||= HeadlessEditor.connect(@editor.socket_path)
    @watcher.exec_lua("return #vim.tbl_filter(function(chan) return chan.stream == 'socket' end, " \
                      "vim.api.nvim_list_chans())", []) - 1
  end

  it "lets a hangup end the start by itself, returning with no failure and the attach let go", :nvim do
    rpc = described_class.new(socket_path: stopped_editor)
    attaching = Thread.new { rpc.start }
    await_parked

    rpc.hangup

    expect(ends_by_itself { attaching.value }).to be(rpc)
    Process.kill("CONT", @editor.pid)
    ends_by_itself { sleep 0.02 until attached_clients.zero? }
    expect(rpc.failure).to be_nil
  ensure
    ends_by_itself { rpc&.stop }
  end

  it "lets go of a socket it only now connected when the hangup came first", :nvim do
    reached = Thread::Queue.new
    proceed = Thread::Queue.new
    held = false
    rpc = described_class.new(socket_path: stopped_editor)
    allow(Socket).to receive(:unix).and_wrap_original do |original, *args|
      original.call(*args).tap do
        gated = !held
        held = true
        (reached << :connected) && proceed.pop if gated
      end
    end
    attaching = Thread.new { rpc.start }
    ends_by_itself { reached.pop }

    rpc.hangup
    expect(ends_by_itself { attaching.value }).to be(rpc)
    proceed << :go

    Process.kill("CONT", @editor.pid)
    ends_by_itself { sleep 0.02 until attached_clients.zero? }
  ensure
    proceed << :go
    ends_by_itself { rpc&.stop }
  end

  it "ends a stop, with no hangup, that finds the attach parked, recording no failure", :nvim do
    rpc = described_class.new(socket_path: stopped_editor)
    attaching = Thread.new { rpc.start }
    await_parked

    stopping = Thread.new { rpc.stop }

    expect(ends_by_itself { stopping.value }).not_to be_nil
    expect { ends_by_itself { attaching.value } }.to raise_error(Neovim::Session::Disconnected)
    expect(rpc.failure).to be_nil
  end
end

# What a stop leaves alone and what a death reports, against an editor that DID answer.
RSpec.describe Lain::Frontend::Neovim::RpcThread, "attached to a live editor" do
  let(:deaths) { Thread::Queue.new }
  let(:listener) do
    deaths = self.deaths
    Class.new(Lain::Frontend::Neovim::RpcThread::Listener::Null) { define_method(:died) { deaths << :died } }.new
  end
  let(:sockets) { [] }

  before { @editor = HeadlessEditor.start("lain-rpc-attached") }

  after { @editor&.reap }

  def journal
    @editor.connect.exec_lua('return vim.api.nvim_buf_get_lines(vim.fn.bufnr("lain://journal"), 0, -1, false)', [])
  end

  def rpc
    @rpc ||= begin
      allow(Socket).to receive(:unix).and_wrap_original do |original, *args|
        original.call(*args).tap do |socket|
          sockets << socket
          allow(socket).to receive(:shutdown).and_call_original
        end
      end
      described_class.new(socket_path: @editor.socket_path, listener:).start
    end
  end

  it "sends what was queued before a stop, never ending the stream under it, and reports no death", :nvim do
    rpc.post_render(["queued before the stop"])
    Timeout.timeout(20) { sleep 0.02 until journal.include?("queued before the stop") }

    rpc.stop
    expect(sockets).to all(have_received(:shutdown).exactly(0).times)

    expect(rpc.failure).to be_nil
    expect(deaths).to be_empty
  end

  it "keeps a fault met while stopping an editor that had answered", :nvim do
    rpc.stop
    rpc.send(:record_death, IOError.new("late"))

    expect(rpc.failure).to have_attributes(message: "late")
  end

  it "still reports the editor exiting after the attach, whatever hangup came after it", :nvim do
    rpc.hangup

    @editor.reap

    expect(Timeout.timeout(20) { deaths.pop }).to eq(:died)
    expect(rpc.failure).not_to be_nil
  ensure
    rpc.stop
  end
end

RSpec.describe Lain::Frontend::Neovim::RenderQueue do
  # The lua-side `checked_lines` (47_diff, 51_thread) is the
  # convention this matches: `nvim_buf_set_lines` refuses an item containing a
  # newline, and every render here rides `nvim_exec_lua` as a NOTIFY, so the
  # refusal reaches nobody -- the buffer simply stops. A view that breaks the
  # one-line-per-record contract is therefore REFUSED BY NAME, on its own row,
  # rather than laundered into something that reads as the view's own work.
  describe "the one-line-per-record contract" do
    def sent(queue)
      session = instance_double(Neovim::Session)
      allow(session).to receive(:notify)
      queue.drain(instance_double(Neovim::Client, session:))
      session
    end

    it "refuses a multi-line item by name, on its own row, so the rest of the buffer still lands" do
      queue = described_class.new
      queue.post_view("lain://inbox", ["ok", "researcher  3s  which db?\nand why?"])

      expect(sent(queue)).to have_received(:notify).with(
        "nvim_exec_lua", described_class::DISPATCH,
        ["set_view",
         ["lain://inbox", ["ok", "[lain://inbox line 2: a rendering broke the one-line-per-record contract]"]]]
      )
    end

    # The repair may not be worse than the defect: these bytes reach the views
    # from disk (a manifest path, a reminder), `String#match?` and `String#split`
    # both RAISE on them, and a raise here reaches Neovim#drain's rescue and
    # takes every view dark -- at attach, when it is `prime` that raises.
    it "passes invalid UTF-8 through untouched rather than raising the drain thread down" do
      queue = described_class.new
      queue.post_view("lain://workspace", [(+"reminder caf\xE9 here").force_encoding(Encoding::UTF_8)])

      expect(sent(queue)).to have_received(:notify).with(
        "nvim_exec_lua", described_class::DISPATCH,
        ["set_view", ["lain://workspace", [(+"reminder caf\xE9 here").force_encoding(Encoding::UTF_8)]]]
      )
    end

    # Nothing produces nil lines today; the arity contract below relies on it
    # staying possible to send one, so the check must not be what breaks it.
    it "leaves a nil rendering alone, so the stamp's arity contract is undisturbed" do
      queue = described_class.new
      queue.post_view("lain://timeline", nil)

      expect(sent(queue)).to have_received(:notify).with("nvim_exec_lua", described_class::DISPATCH,
                                                         ["set_view", ["lain://timeline", nil]])
    end
  end

  it "sends a review-open render command down the sole RPC owner" do
    queue = described_class.new
    session = instance_double(Neovim::Session)
    client = instance_double(Neovim::Client, session:)
    allow(session).to receive(:notify)

    queue.post(:review, "/epics/alpha/epic.md", 7, "alpha")
    queue.drain(client)

    expect(session).to have_received(:notify).with("nvim_exec_lua", described_class::DISPATCH,
                                                   ["open_review", ["/epics/alpha/epic.md", 7, "alpha"]])
  end

  it "sends a question-settled command carrying the digest and the time" do
    queue = described_class.new
    session = instance_double(Neovim::Session)
    client = instance_double(Neovim::Client, session:)
    allow(session).to receive(:notify)

    queue.post(:question_settled, "blake3:c0ffee", "09:05")
    queue.drain(client)

    expect(session).to have_received(:notify).with(
      "nvim_exec_lua", described_class::DISPATCH, ["set_question_settled", ["blake3:c0ffee", "09:05"]]
    )
  end

  it "sends a question-open render command carrying the buffer, the document and the digest" do
    queue = described_class.new
    session = instance_double(Neovim::Session)
    client = instance_double(Neovim::Client, session:)
    allow(session).to receive(:notify)

    queue.post(:question, "lain://question", ["## `q` (choose one)"], "blake3:c0ffee")
    queue.drain(client)

    expect(session).to have_received(:notify).with(
      "nvim_exec_lua", described_class::DISPATCH,
      ["set_question", ["lain://question", ["## `q` (choose one)"], "blake3:c0ffee"]]
    )
  end

  # The sidebar is a SINGLETON in the review's own tabpage, so the lua half
  # names its own buffer and there is no `name` argument to disambiguate one
  # from another -- the difference from the view rail, which serves five.
  it "sends a review-sidebar render carrying the lines and the rendering's stamp" do
    queue = described_class.new
    session = instance_double(Neovim::Session)
    client = instance_double(Neovim::Client, session:)
    allow(session).to receive(:notify)

    queue.post(:review_sidebar, ["  M lib/lain/agent.rb"], 3, %w[old new])
    queue.drain(client)

    expect(session).to have_received(:notify).with("nvim_exec_lua", described_class::DISPATCH,
                                                   ["set_review", [["  M lib/lain/agent.rb"], 3, %w[old new]]])
  end

  # The sides ride THIS rail rather than the changeset open, and the reason is
  # ordering rather than taste: the editor builds its windows at first paint,
  # from the sidebar render, so a fact carried by the open arrives after the
  # window it would have prevented already exists.
  it "sends the sides the round presents, so a one-sided round says so before any row is opened" do
    queue = described_class.new
    session = instance_double(Neovim::Session)
    client = instance_double(Neovim::Client, session:)
    allow(session).to receive(:notify)

    queue.post(:review_sidebar, ["  A guide.md"], 1, ["new"])
    queue.drain(client)

    expect(session).to have_received(:notify).with("nvim_exec_lua", described_class::DISPATCH,
                                                   ["set_review", [["  A guide.md"], 1, ["new"]]])
  end

  # The lua half has to BIND what Ruby sends: an entry point taking two
  # arguments against a rail declaring three drops the third silently, which is
  # the one failure shape a payload assertion above cannot see.
  #
  # EVERY RAIL, and that is the change worth noticing. Each rail used to carry
  # its own `local a, b = ...` binding inside its own chunk, so the only thing
  # assertable was the text of one constant -- this was written for the sidebar
  # and the other twelve went unpinned. One dispatch makes the whole table
  # comparable against the declarations the shipped runtime really has.
  it "declares, for every rail, the entry point and parameter list the shipped runtime has" do
    source = Lain::Frontend::Neovim::RuntimeLoader.new.module_paths.map { |path| File.read(path) }.join

    undeclared = described_class::RAILS.reject do |_, rail|
      source.include?("function _G.__lain.#{rail.lua}(#{rail.params})")
    end

    expect(undeclared).to be_empty, lambda {
      listing = undeclared.map { |name, rail| "  #{name}: _G.__lain.#{rail.lua}(#{rail.params})" }.join("\n")
      "A rail names an entry point the shipped lua runtime does not declare with that parameter list. " \
        "The spelling is LUA's, and `runtime/01_dispatch.lua` binds positionally, so a renamed or " \
        "reordered parameter is silent on the wire:\n#{listing}\n"
    }
  end

  # A rail nobody declared is the one failure the lua half cannot report: past
  # the push the render is a notify, and nvim discards a notify's error.
  it "refuses a rail no row declares, at the push rather than on the wire" do
    expect { described_class.new.post(:no_such_view, ["a"]) }.to raise_error(KeyError)
  end

  # The `blocking` column is a real difference and not a label, and nothing else
  # in this file observes the PARKING half -- a blocking push passes every
  # end-to-end spec in the repo, which is exactly why it needs pinning where it
  # can be seen.
  it "parks a blocking rail on a full queue while a non-blocking one answers at once" do
    queue = described_class.new(capacity: 1)
    queue.post(:render, ["fills the one slot"])
    parked = Thread.new { queue.post(:render, ["waits for room"]) }
    Timeout.timeout(5) { Thread.pass until parked.status == "sleep" }

    expect { queue.post(:question, "lain://question", ["a"], "blake3:c0ffee") }.to raise_error(ThreadError)
    expect(parked).to be_alive

    session = instance_double(Neovim::Session)
    allow(session).to receive(:notify)
    queue.drain(instance_double(Neovim::Client, session:))

    expect(parked.join(5)).to be(parked)
  end

  # Ruby runs git, never the editor: the old side arrives as LINES this side
  # already read, and the revisions ride along because only Ruby knows which
  # two commits the pair is showing.
  it "sends a changeset open carrying the path, the old side's lines, the target line and both revisions" do
    queue = described_class.new
    session = instance_double(Neovim::Session)
    client = instance_double(Neovim::Client, session:)
    allow(session).to receive(:notify)

    queue.post(:changeset, "lib/lain/agent.rb", ["was"], 12, { "old" => "base0", "new" => "head1" })
    queue.drain(client)

    expect(session).to have_received(:notify).with(
      "nvim_exec_lua", described_class::DISPATCH,
      ["open_changeset", ["lib/lain/agent.rb", ["was"], 12, { "old" => "base0", "new" => "head1" }]]
    )
  end

  it "sends a thread render keyed by the anchor id rather than a line" do
    queue = described_class.new
    session = instance_double(Neovim::Session)
    client = instance_double(Neovim::Client, session:)
    allow(session).to receive(:notify)

    queue.post(:thread, "anchor-1", ["why this way?"])
    queue.drain(client)

    expect(session).to have_received(:notify).with("nvim_exec_lua", described_class::DISPATCH,
                                                   ["set_thread", ["anchor-1", ["why this way?"]]])
  end

  it "sends a notice as the sentence alone" do
    queue = described_class.new
    session = instance_double(Neovim::Session)
    client = instance_double(Neovim::Client, session:)
    allow(session).to receive(:notify)

    queue.post(:notice, "done in 12s, 3 turns")
    queue.drain(client)

    expect(session).to have_received(:notify).with("nvim_exec_lua", described_class::DISPATCH,
                                                   ["notice", ["done in 12s, 3 turns"]])
  end

  it "sends an epic document keyed by its lain://epic name" do
    queue = described_class.new
    session = instance_double(Neovim::Session)
    client = instance_double(Neovim::Client, session:)
    allow(session).to receive(:notify)

    queue.post(:epic_doc, "lain://epic/a/research.md", ["# R"])
    queue.drain(client)

    expect(session).to have_received(:notify).with("nvim_exec_lua", described_class::DISPATCH,
                                                   ["set_epic_doc", ["lain://epic/a/research.md", ["# R"]]])
  end

  # The flag itself, at the object that carries it: every OTHER producer here is
  # a background thread that can afford back-pressure, and this one is not.
  it "raises rather than parking a producer when the queue is full" do
    queue = described_class.new(capacity: 1)
    queue.post(:render, ["fills the one slot"])

    expect { Timeout.timeout(2) { queue.post(:question, "lain://question", ["a"], "blake3:c0ffee") } }
      .to raise_error(ThreadError)
  end
end

# The inbound half's ONE ordering rule, and the only place in the frontend
# where a Ruby exception can freeze the human's editor. Driven through the
# private #dispatch with a stub client, because what is being pinned is
# precisely what reaches the SESSION and in what order -- an attach would
# only put a real socket between the assertion and the thing asserted.
RSpec.describe Lain::Frontend::Neovim::RpcThread, "#dispatch" do
  subject(:rpc) { described_class.new(socket_path: "/nonexistent.sock", listener:) }

  let(:listener) { Lain::Frontend::Neovim::RpcThread::Listener::Null.new }
  let(:session) { instance_double(Neovim::Session, respond: nil) }
  let(:connection) { instance_double(Neovim::Connection, flush: nil) }
  let(:client) { instance_double(Neovim::Client, session:) }

  before do
    rpc.instance_variable_set(:@client, client)
    rpc.instance_variable_set(:@connection, connection)
  end

  def request(*arguments)
    instance_double(Neovim::Message::Request, id: 7, method_name: "lain_command", arguments:)
  end

  def dispatch(*arguments) = rpc.send(:dispatch, request(*arguments))

  # The ACKED shape, restated here as the contrast: the answer goes out before
  # the route runs, so no hand-off can delay -- or fail -- the editor.
  it "acks an ordinary command and only then routes it" do
    dispatch("reply", ["yes"])

    expect(session).to have_received(:respond).with(7, true, nil)
    expect(rpc.command_inbox.pop(true)).to eq(["reply", ["yes"]])
  end

  it "answers a question write with the verdict its listener returned" do
    allow(listener).to receive(:question_written).and_return(nil)

    dispatch("question", ["## `q` (choose one)"], "blake3:c0ffee")

    expect(listener).to have_received(:question_written).with(["## `q` (choose one)"], "blake3:c0ffee")
    expect(session).to have_received(:respond).with(7, true, nil)
  end

  it "fails the write with the refusal its listener returned, and keeps it out of the inbox" do
    allow(listener).to receive(:question_written).and_return("line 6: nothing here is an option line")

    dispatch("question", ["garbage"], "blake3:c0ffee")

    expect(session).to have_received(:respond).with(7, nil, "line 6: nothing here is an option line")
    expect { rpc.command_inbox.pop(true) }.to raise_error(ThreadError)
  end

  # The hole this rescue closes, measured: with the answer running BEFORE the
  # ack, a raising listener left nvim blocked in `vim.rpcrequest` for >20s --
  # main loop frozen, the human unable to type -- and it only unblocked when
  # the whole session tore down. The editor gets an answer first, ALWAYS. The
  # raise still goes on to kill the thread, because a swallowed bug on this
  # path is the other way to lose a session quietly.
  it "answers the editor before letting a raising listener kill the thread" do
    allow(listener).to receive(:question_written).and_raise(NoMethodError, "undefined method 'foo' for nil")

    expect { dispatch("question", ["## `q` (choose one)"], "blake3:c0ffee") }.to raise_error(NoMethodError)

    expect(session).to have_received(:respond).with(7, nil, a_string_matching(/NoMethodError.*nothing was submitted/m))
  end

  # The review rail's acked half. A mark is a hand-off nothing on this thread
  # answers, so it takes {#acknowledge}'s path exactly as `reply` does: the
  # editor has its answer before any consumer has looked at the command.
  it "acks a review mark and only then routes it" do
    dispatch("review_mark", [4, "reviewed", 3])

    expect(session).to have_received(:respond).with(7, true, nil)
    expect(rpc.command_inbox.pop(true)).to eq(["review_mark", [4, "reviewed", 3]])
  end

  it "acks a review open and a docent question the same way" do
    dispatch("review_open", [4, 3])
    dispatch("review_ask", ["anchor-1", "why this way?"])

    expect(rpc.command_inbox.pop(true)).to eq(["review_open", [4, 3]])
    expect(rpc.command_inbox.pop(true)).to eq(["review_ask", ["anchor-1", "why this way?"]])
  end

  # The review rail's answered half, and the reason it is answered: a note whose
  # side lain cannot read must fail the `:w`, so the buffer stays modified and
  # the human's words are still theirs to fix.
  it "fails an annotate write naming the side it could not read, and never records it" do
    allow(listener).to receive(:review_annotated)

    dispatch("review_annotate", [annotation("side" => "both")])

    expect(session).to have_received(:respond).with(7, nil, a_string_matching(%r{side must be one of old/new.*both}))
    expect(listener).not_to have_received(:review_annotated)
    expect { rpc.command_inbox.pop(true) }.to raise_error(ThreadError)
  end

  it "answers an annotate write with the verdict its listener returned" do
    allow(listener).to receive(:review_annotated).and_return(nil)

    dispatch("review_annotate", [annotation])

    expect(listener).to have_received(:review_annotated).with(annotation)
    expect(session).to have_received(:respond).with(7, true, nil)
  end

  def annotation(overrides = {})
    { "path" => "lib/lain/agent.rb", "side" => "new", "line" => 12,
      "anchor_text" => "  @store.write(input)", "text" => "why this way?",
      "kind" => "question", "revision" => "d4e5f6", "drifted" => false }.merge(overrides)
  end

  # `NotImplementedError` IS NOT A `StandardError` -- it is a `ScriptError`, and
  # `rescue StandardError` walks straight past it. On the answered path that
  # means the editor is never answered AT ALL, which is the >20s frozen nvim
  # this rescue was written to prevent, reached by the one exception class the
  # rescue could not see. This card widened that surface from one abstract
  # listener method to three, all three on the answered path.
  #
  # STARTING_WITH, NOT MATCHING, and the difference is the whole finding. An
  # answered verb's refusal leaves here as the rpcrequest's ERROR, the lua
  # caller hands it to `__lain.review_refused`, and that prepends `"lain: "`
  # itself -- so a prefix spelled on this side reached the human as
  # `lain: lain: NotImplementedError answering this write ...`. It survived a
  # whole card about the prefix because every assertion matched the SENTENCE and
  # none of them looked at what sat in front of it. Anchoring the match is what
  # makes the front of the string load-bearing.
  #
  # Measured on nvim 0.12 while restoring this: a peer's error string crosses
  # `vim.rpcrequest` BARE -- `pcall` answers `Invalid method: nvim_totally_bogus`
  # with no wrapper and no position -- so what this thread writes is verbatim
  # what the rail is handed, and `annotate_spec.rb`'s `error(msg, 0)` capture is
  # a faithful stand-in for the raise. What was NOT faithful was its content: it
  # only ever passed unprefixed sentences, so no example there could produce the
  # doubling. That is why the guard belongs here, at the producer.
  it "answers the editor even when the listener raises something that is not a StandardError" do
    expect(NotImplementedError.ancestors).not_to include(StandardError)
    allow(listener).to receive(:review_annotated).and_raise(NotImplementedError, "abstract")

    expect { dispatch("review_annotate", [annotation]) }.to raise_error(NotImplementedError)

    expect(session).to have_received(:respond)
      .with(7, nil, a_string_starting_with("NotImplementedError"))
    expect(session).to have_received(:respond).with(7, nil, a_string_matching(/NotImplementedError.*untouched/m))
  end

  it "does the same for a bare ScriptError, and still lets the death be loud" do
    allow(listener).to receive(:review_verdict_given).and_raise(ScriptError, "nope")

    expect { dispatch("review_verdict", ["approve"]) }.to raise_error(ScriptError)

    expect(session).to have_received(:respond).with(7, nil, a_string_matching(/ScriptError/))
  end

  it "refuses a request that is not a lain command at all" do
    other = instance_double(Neovim::Message::Request, id: 9, method_name: "nvim_buf_attach", arguments: [])

    rpc.send(:dispatch, other)

    expect(session).to have_received(:respond).with(9, nil, a_string_starting_with("unknown request nvim_buf_attach"))
  end
end

# The verb table, on its own: which commands are ACKED and which one ANSWERS.
RSpec.describe Lain::Frontend::Neovim::Router do
  subject(:router) { described_class.new(listener:) }

  let(:listener) { Lain::Frontend::Neovim::RpcThread::Listener::Null.new }

  # The changeset review's writes made it three; the settled note batch makes it
  # four. The split is wire semantics, not routing convenience: these are the
  # gestures lain can REFUSE, so their route's return value has to be the
  # response.
  it "names the writes whose route answers the editor" do
    %w[question review_annotate review_verdict review_notes].each { |verb| expect(router).to be_answers(verb) }
    %w[reply resend compose compose_abandon question_abandon review_done
       review_open review_mark review_ask].each do |verb|
      expect(router).not_to be_answers(verb)
    end
  end

  describe "an annotate write's wire shape" do
    def annotation(overrides = {})
      { "path" => "lib/lain/agent.rb", "side" => "new", "line" => 12,
        "anchor_text" => "  @store.write(input)", "text" => "why this way?",
        "kind" => "question", "revision" => "d4e5f6", "drifted" => false }.merge(overrides)
    end

    def answer(note) = router.answer(["review_annotate", [note]])

    it "hands a readable note to the listener and returns its verdict" do
      allow(listener).to receive(:review_annotated).and_return(nil)

      expect(answer(annotation)).to be_nil
      expect(listener).to have_received(:review_annotated).with(annotation)
    end

    it "refuses a kind outside the vocabulary, naming what arrived" do
      expect(answer(annotation("kind" => "nit"))).to match(%r{kind must be one of note/question/blocker.*"nit"})
    end

    # The failure this check exists for, and it is not hypothetical: a nil value
    # removes its key from a lua table entirely, and the hole reaching a
    # listener raises on the RPC thread -- which {RpcThread#answer} answers and
    # then RE-RAISES, killing the session over one bookkeeping slip.
    it "refuses a note the wire dropped a key from, rather than letting it raise on this thread" do
      allow(listener).to receive(:review_annotated)

      expect(answer(annotation.except("anchor_text", "text"))).to include("anchor_text, text")
      expect(listener).not_to have_received(:review_annotated)
    end

    # A blank line in a diff IS an anchorable position, so the key's PRESENCE is
    # what is checked; the human's own words are the part nobody can
    # reconstruct, so those are checked for content.
    it "keeps a blank anchor line and refuses a note with nothing in it" do
      allow(listener).to receive(:review_annotated).and_return(nil)

      expect(answer(annotation("anchor_text" => ""))).to be_nil
      expect(answer(annotation("text" => "    "))).to include("nothing in it")
    end

    it "refuses a payload that is not a table at all" do
      expect(router.answer(["review_annotate", ["just a string"]])).to include("must arrive as a table")
    end

    # THE FLAT-POSITIONAL SHAPE, which is what this guard is actually for.
    # `runtime/65_review.lua:75-79` records a verb sending flat positionals and
    # everything after the first being dropped on the floor; the sidebar, diff
    # and thread rails write their lua halves, so this is the mistake they are
    # most likely to make. A bare String or Integer where the one array belongs
    # used to raise NoMethodError INSIDE the guard whose whole purpose is that the
    # wire can never raise -- and {RpcThread#answer} answers that and re-raises,
    # ending the session over a lua typo.
    it "refuses flat positionals in every verb rather than raising inside the guard" do
      allow(listener).to receive(:review_annotated)
      allow(listener).to receive(:review_verdict_given)

      %w[review_annotate review_verdict review_notes].each do |verb|
        [annotation, "why this way?", 12, nil].each do |flat|
          expect(router.answer([verb, flat])).to include("ONE array"), "#{verb} with #{flat.inspect}"
        end
      end
      expect(listener).not_to have_received(:review_annotated)
      expect(listener).not_to have_received(:review_verdict_given)
    end

    # THE TWO MEMBERS THIS BOUNDARY USED TO DROP ON THE FLOOR. It hands on
    # exactly {KEYS} -- which is right, and is why a member the editor sends and
    # the list does not name vanishes with no refusal and no warning. `revision`
    # is the diff the human was LOOKING at, and it is the only thing that makes
    # "authored against one diff, submitted against another" detectable at all;
    # `drifted` is the editor's measurement, and only the editor holds the buffer
    # it compares against. Both were sent and both were silently stripped.
    it "carries the revision and the measurement through, rather than dropping them" do
      taken = nil
      allow(listener).to receive(:review_annotated) { |note| taken = note }

      answer(annotation("revision" => " d4e5f6 ", "drifted" => true))

      expect(taken).to include("revision" => "d4e5f6", "drifted" => true)
    end

    it "refuses a note that names no revision, so no note can name no diff" do
      expect(answer(annotation("revision" => "   "))).to include("names no revision")
    end

    # `drifted` is REFUSED, never coerced. {Review::AnnotationPlaced} gives it no
    # default precisely so a caller that never compared cannot journal "did not
    # drift", and a truthiness test here would hand that default straight back: a
    # dropped key is nil is false, which is the answer most notes give and so the
    # one nobody would question. `"false"` is the sharp case -- a wire that
    # stringified the boolean sends a value that is TRUE to anything loose.
    it "refuses a measurement that is not a measurement, and never coerces one" do
      allow(listener).to receive(:review_annotated)

      expect(answer(annotation.except("drifted"))).to include("drifted")
      ["false", "true", nil, 0, 1].each do |given|
        expect(answer(annotation("drifted" => given))).to include("must be true or false"), given.inspect
      end
      expect(answer(annotation("drifted" => true))).to be_nil
      expect(listener).to have_received(:review_annotated).once
    end

    # `line` is the one member with a DOMAIN rather than a vocabulary, and it
    # was checked only for its key's presence. Downstream `WireInteger.read`
    # RAISES on each of these, from inside a listener, which the RPC thread
    # answers and then re-raises -- so leaving it open moved the obligation
    # silently downstream -- to the review session, the Neovim surface and the
    # review CLI -- and turned it into a session death when they meet it. The
    # domain is {Review::Anchor}'s, asked here rather than restated.
    it "refuses a line that names no position, and never hands it on" do
      allow(listener).to receive(:review_annotated)

      ["abc", 0, -3, nil, 1.5].each do |line|
        expect(answer(annotation("line" => line))).to include("positive Integer"), line.inspect
      end
      expect(listener).not_to have_received(:review_annotated)
    end

    it "refuses a note naming no file, the same way it refuses one with no words" do
      expect(answer(annotation("path" => "   "))).to include("must name the file")
    end

    # The verdict verb has always handed on a `Wire.token`-normalized value
    # while the annotation handed on the RAW note, which worked only because
    # {Review::AnnotationPlaced} re-tokens everything. Normalizing at the ONE
    # boundary makes that record's normalization idempotent instead of the only
    # thing standing between a `" new "` off the wire and a side nothing
    # recognises.
    it "hands on the note normalized, stripping tokens and never the text" do
      taken = nil
      allow(listener).to receive(:review_annotated) { |note| taken = note }

      answer(annotation("side" => " new ", "path" => " lib/lain/agent.rb ",
                        "anchor_text" => "  @store.write(input)  "))

      expect(taken).to eq(annotation("anchor_text" => "  @store.write(input)  "))
    end

    # An extra key is either noise or a version skew, and passing one through
    # would let a later reader act on a field this boundary never judged.
    it "hands on exactly the declared keys, never a field it did not judge" do
      taken = nil
      allow(listener).to receive(:review_annotated) { |note| taken = note }

      answer(annotation("severity" => "blocker-ish"))

      expect(taken.keys).to eq(Lain::Frontend::Neovim::ReviewWrite::KEYS)
    end
  end

  # The note rail's `:LainNoteDone`: one settling gesture carrying every note
  # the human placed, answered once.
  describe "a settled review's wire shape" do
    def note(overrides = {})
      { "path" => "lib/lain/agent.rb", "side" => "new", "line" => 12,
        "anchor_text" => "  @store.write(input)", "text" => "why this way?",
        "kind" => "question", "revision" => "d4e5f6", "drifted" => false }.merge(overrides)
    end

    def answer(*notes) = router.answer(["review_notes", [notes]])

    # ORDER IS THE OUTPUT: the journal's order is the only record of which note
    # the human wrote first, so the deliveries happen in the order the payload
    # carried and 40/12/25 is chosen so any positional sort reads differently.
    it "hands every note on in placement order and answers once" do
      taken = []
      # The block must answer nil: a listener's return value IS the write's
      # verdict, so a stub leaking its accumulator would read as a refusal.
      allow(listener).to receive(:review_annotated) { |given| taken.push(given["line"]) && nil }

      expect(answer(note("line" => 40), note("line" => 12), note("line" => 25))).to be_nil
      expect(taken).to eq([40, 12, 25])
    end

    # A BATCH IS ONE GESTURE, so a refusal has to leave the whole gesture
    # untaken. Half a review recorded, with a refusal covering the rest, is the
    # one outcome a human cannot act on -- they cannot tell which half to
    # retype. The malformed note is LAST here, which is the ordering a loop over
    # the per-note guard would get wrong while passing every other example.
    it "judges every note before delivering any, so a late refusal takes nothing" do
      allow(listener).to receive(:review_annotated)

      expect(answer(note, note, note("kind" => "nit"))).to include("kind must be one of")
      expect(listener).not_to have_received(:review_annotated)
    end

    it "refuses a note the wire dropped its measurement from, however deep in the batch" do
      allow(listener).to receive(:review_annotated)

      expect(answer(note, note.except("drifted"))).to include("drifted")
      expect(listener).not_to have_received(:review_annotated)
    end

    # An empty settle is a real gesture -- a human who read the diff and had
    # nothing to say -- and is answered as taken rather than refused.
    it "takes an empty batch rather than refusing it" do
      expect(answer).to be_nil
    end

    # The shape a lua half gets by dropping ONE pair of braces: the arguments are
    # an array, but they hold a bare note where the batch belongs. It reads as a
    # single-note write, so it would be half-accepted rather than refused, and
    # `{flat}` cannot see it -- the arguments really are an array.
    it "refuses a bare note where the array of notes belongs" do
      allow(listener).to receive(:review_annotated)

      [note, "why this way?", 12, nil].each do |unbatched|
        expect(router.answer(["review_notes", [unbatched]])).to include("must be the ARRAY of notes"),
                                                                unbatched.inspect
      end
      expect(listener).not_to have_received(:review_annotated)
    end

    # The listener's own refusal is the write's verdict, and the FIRST one stops
    # the batch: a human is told one thing to go fix, not a list.
    it "answers the first refusal its listener gives" do
      allow(listener).to receive(:review_annotated).and_return(nil, "no review is open", "nor this one")

      expect(answer(note, note, note)).to eq("no review is open")
      expect(listener).to have_received(:review_annotated).twice
    end
  end

  describe "a verdict write's wire shape" do
    it "hands a known verdict to the listener and returns its answer" do
      allow(listener).to receive(:review_verdict_given).and_return("3 hunks are still unreviewed")

      expect(router.answer(["review_verdict", ["approve"]])).to eq("3 hunks are still unreviewed")
      expect(listener).to have_received(:review_verdict_given).with("approve")
    end

    # The vocabulary is one member wide on purpose ({Lain::Review::VERDICTS}),
    # and widening it is a decision taken there, not a string the editor can
    # start sending.
    it "refuses a verdict outside the vocabulary, naming what arrived" do
      allow(listener).to receive(:review_verdict_given)

      expect(router.answer(["review_verdict", ["request-changes"]])).to match(/must be approve.*request-changes/)
      expect(listener).not_to have_received(:review_verdict_given)
    end
  end

  # ANSWERED like a verdict, because a close can be refused -- a judged round,
  # or a review nothing wired a close to -- and the editor's command has to hear
  # that rather than an ack.
  describe "a close write's wire shape" do
    it "hands the close to the listener and returns its answer" do
      allow(listener).to receive(:review_close_given).and_return("this round was already judged")

      expect(router.answer(["review_close", []])).to eq("this round was already judged")
      expect(listener).to have_received(:review_close_given)
    end

    it "refuses flat arguments before the listener hears anything" do
      allow(listener).to receive(:review_close_given)

      expect(router.answer(%w[review_close now])).to include("ONE array")
      expect(listener).not_to have_received(:review_close_given)
    end
  end

  it "hands the write's verdict straight back from the listener" do
    allow(listener).to receive(:question_written).and_return("line 6: no")

    expect(router.answer(["question", ["garbage"], "blake3:c0ffee"])).to eq("line 6: no")
  end

  it "routes an abandon as an ordinary acked verb, carrying the digest" do
    allow(listener).to receive(:question_abandoned)

    router.call(["question_abandon", "blake3:c0ffee"])

    expect(listener).to have_received(:question_abandoned).with("blake3:c0ffee")
  end

  it "ignores a verb no route claims -- the editor's commands are not its to validate" do
    expect(router.call(["not_a_verb", []])).to be_nil
  end
end

# The FRONTEND's half of the answered pair, which is the half a live session
# actually wires. {Listener::Null} answers the duck above, but production builds
# {Neovim}'s own FrontendListener -- and a listener inheriting the abstract base's
# NotImplementedError would raise on the RPC thread, where {RpcThread#answer}
# answers the editor and then RE-RAISES, ending the session over one note. Both
# halves or neither: that is the seam this chunk's waves are built to keep in one
# card, and it is exercised here through a REAL {Neovim} rather than a double,
# because what is being pinned is the object production assembles.
#
# The frontend is never STARTED -- the socket does not exist -- so no editor is
# spawned and nothing here reaches lua. That is deliberate: the lua half of
# `set_review`/`open_changeset`/`set_thread` arrives in the sidebar, diff and
# thread rails, and a spec that needed it would be reaching into their scope.
RSpec.describe Lain::Frontend::Neovim, "the review write seam" do
  subject(:frontend) { described_class.new(forks: no_forks, channel: Lain::Channel.new, socket_path: "/nonexistent.sock") }

  let(:review) { RecordingReviewWrites.new }
  let(:session) { instance_double(Neovim::Session, respond: nil) }
  let(:connection) { instance_double(Neovim::Connection, flush: nil) }
  let(:client) { instance_double(Neovim::Client, session:) }
  let(:rpc) { frontend.instance_variable_get(:@rpc) }

  before do
    rpc.instance_variable_set(:@client, client)
    rpc.instance_variable_set(:@connection, connection)
  end

  def dispatch(*arguments)
    rpc.send(:dispatch,
             instance_double(Neovim::Message::Request, id: 7, method_name: "lain_command", arguments:))
  end

  def annotation(overrides = {})
    { "path" => "lib/lain/agent.rb", "side" => "new", "line" => 12,
      "anchor_text" => "  @store.write(input)", "text" => "why this way?",
      "kind" => "question", "revision" => "d4e5f6", "drifted" => false }.merge(overrides)
  end

  it "carries a note from the editor to the bound review and answers that it was taken" do
    frontend.bind_changeset_review(review)

    dispatch("review_annotate", [annotation])

    expect(review.wrote).to eq([[:annotation, annotation]])
    expect(session).to have_received(:respond).with(7, true, nil)
  end

  it "carries a verdict the same way" do
    frontend.bind_changeset_review(review)

    dispatch("review_verdict", ["approve"])

    expect(review.wrote).to eq([[:verdict, "approve"]])
    expect(session).to have_received(:respond).with(7, true, nil)
  end

  # The review's OWN refusal, not the wire's: the note is well-formed and this
  # review still cannot take it. That answer is the write's verdict, so the
  # buffer stays modified with the human's words in it.
  it "fails the write with the refusal the review itself gave" do
    frontend.bind_changeset_review(RecordingReviewWrites.new(refusal: "that hunk is not in this changeset"))

    dispatch("review_annotate", [annotation])

    expect(session).to have_received(:respond).with(7, nil, "that hunk is not in this changeset")
  end

  # THE HOLE THIS CARD CLOSED. Before the frontend answered these, an annotate
  # arriving at a real session hit the abstract base's NotImplementedError on the
  # RPC thread -- an editor answered and then a dead thread. A live editor with
  # no review open is the ORDINARY state of a session, not an error in it.
  it "refuses both writes when no review is open, rather than raising on the RPC thread" do
    expect { dispatch("review_annotate", [annotation]) }.not_to raise_error
    expect { dispatch("review_verdict", ["approve"]) }.not_to raise_error

    expect(session).to have_received(:respond)
      .with(7, nil, Lain::Frontend::Neovim::NoReviewWrites::UNOPENED).twice
  end

  it "carries a close to the bound review and answers that it was taken" do
    frontend.bind_changeset_review(review)

    dispatch("review_close", [])

    expect(review.wrote).to eq([[:close]])
    expect(session).to have_received(:respond).with(7, true, nil)
  end

  # What a verdict after a close meets: the close unbound the rails, so nothing
  # is open to take either write.
  it "refuses a close when no review is open, naming that none is" do
    dispatch("review_close", [])

    expect(session).to have_received(:respond).with(7, nil, Lain::Frontend::Neovim::NoReviewWrites::UNOPENED)
  end

  # Why the listener holds a bound ACCESSOR rather than the review itself: a
  # human opens a review mid-run, long after the frontend attached. A held
  # reference would be the Null for the life of the session and every note would
  # be refused with a sentence about a review that IS open.
  it "sees a review bound after the frontend was built, and unbound again" do
    dispatch("review_annotate", [annotation])
    frontend.bind_changeset_review(review)
    dispatch("review_annotate", [annotation])
    frontend.bind_changeset_review(nil)
    dispatch("review_annotate", [annotation])

    expect(review.wrote.size).to eq(1)
    expect(session).to have_received(:respond)
      .with(7, nil, Lain::Frontend::Neovim::NoReviewWrites::UNOPENED).twice
  end

  # The wire read runs BEFORE the listener, so a malformed note never reaches
  # the review at all -- the whole reason {Neovim::ReviewWrite} sits where it
  # does, restated at the seam a live session actually uses.
  it "never lets a malformed note reach the review" do
    frontend.bind_changeset_review(review)

    dispatch("review_annotate", [annotation("side" => "both")])

    expect(review.wrote).to be_empty
    expect(session).to have_received(:respond).with(7, nil, a_string_matching(/side must be one of/))
  end

  # The two Nulls say two different things, and the difference is what a human
  # would do about it: no review surface wired at all is a defect in the wiring;
  # no review open is Tuesday.
  it "distinguishes no review OPEN from no review surface wired at all" do
    expect(Lain::Frontend::Neovim::NoReviewWrites::UNOPENED)
      .not_to eq(Lain::Frontend::Neovim::RpcThread::Listener::Null::UNREVIEWABLE)
    expect(Lain::Frontend::Neovim::NoReviewWrites::UNOPENED).to include("no review is open")
  end

  # The same rail, with the object a production wiring actually binds to
  # it. Every example above proves the rail CARRIES a write; these prove what is
  # at the end of it, because until it was wired the answer was
  # {Lain::Frontend::Neovim::NoReviewWrites} in every process that ever ran --
  # `bind_changeset_review` had no caller anywhere in `lib/` or `exe/`.
  describe "with the real Review::Handover bound to it" do
    def diff
      <<~DIFF
        diff --git a/a.rb b/a.rb
        index 1111111..2222222 100644
        --- a/a.rb
        +++ b/a.rb
        @@ -1,3 +1,3 @@ def alpha
         one
        -two
        +TWO
      DIFF
    end

    def walk
      [Lain::Review::Source::Commit.new(
        sha: -("c" * 40), subject: -"the work", body: "",
        numstat: [Lain::Review::Source::FileStat.new(path: -"a.rb", added: 1, deleted: 1)].freeze
      )].freeze
    end

    # The head's bytes, because a note's evidence is read out of the revision.
    def changeset
      double = instance_double(Lain::Review::Source::LocalBranch, diff: diff.b, commits: walk, file_at: nil,
                                                                  base_ref: -("b" * 40), head_ref: -("h" * 40))
      allow(double).to receive(:file_at).with(-("h" * 40), "a.rb").and_return("one\nTWO\nTWO\n".b)
      Lain::Review::Changeset.new(source: DiffSource.over(double))
    end

    let(:io) { StringIO.new }
    let(:review_session) do
      Lain::Review::Session.open(changeset:, journal: Lain::Journal.new(io:), source: "local_branch",
                                 surface: Lain::Review::Surface::Null.new,
                                 policy: Lain::Review::Verdict::Policy::Permissive.new)
    end

    before { frontend.bind_changeset_review(Lain::Review::Handover.new(session: review_session)) }

    it "settles the session with the verdict the editor wrote, and tells it the write took" do
      dispatch("review_verdict", ["approve"])

      expect(review_session.verdict).to eq("approve")
      expect(session).to have_received(:respond).with(7, true, nil)
    end

    # The measurement crosses the wire and is journaled as it arrived. The
    # anchor text here is exactly what the diff's new side reads at that line,
    # so a handover measuring drift ITSELF would journal false; only a
    # forwarding one journals what the editor sent.
    it "journals a note with the editor's own drift measurement, not one computed here" do
      dispatch("review_annotate", [annotation("path" => "a.rb", "line" => 3, "anchor_text" => "TWO",
                                              "drifted" => true)])

      expect(journal_records(io, "annotation_placed").map { |record| record["drifted"] }).to eq([true])
      expect(session).to have_received(:respond).with(7, true, nil)
    end

    # The rail's rule, against the real object: a second verdict is refused in
    # WORDS, so the human's `:w` fails and their editor session survives it.
    it "fails a second verdict's write rather than raising on the RPC thread" do
      dispatch("review_verdict", ["approve"])

      expect { dispatch("review_verdict", ["approve"]) }.not_to raise_error
      expect(session).to have_received(:respond).with(7, nil, a_string_matching(/already judged/))
    end
  end
end

# The OTHER end of this rail, and the only one a live editor can answer: what
# `:w` in a thread pane costs the human when lain refuses it. Everything
# above pins the Ruby side of a write -- what the frontend answers, what the
# Router acks -- and none of it can see what round 7 actually found, which is
# that the editor then stopped answering at all.
#
# ITS OWN HARNESS, and a small one on purpose. `thread_view_spec.rb` holds the
# view half and `51_thread.lua`'s window bookkeeping; nothing here is about
# windows, so nothing here builds them beyond the one pair a thread pane has to
# be opposite of.
module ThreadWriteFixture
  PROJECT = Dir.mktmpdir("lain-rpc-thread-write-spec")
  FileUtils.mkdir_p(File.join(PROJECT, "docs"))
  File.write(File.join(PROJECT, "docs/counter.txt"), "#{(1..40).map { |i| "line #{i}" }.join("\n")}\n")

  # In a constant for `ThreadFixture::COUNTING_SHIM`'s reason -- long lua belongs
  # beside the fixture, not inside a helper.
  FOCUS_THREAD = <<~LUA
    local wanted = ...
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      local buf = vim.api.nvim_win_get_buf(win)
      if vim.b[buf].lain_thread_anchor == wanted then
        vim.api.nvim_set_current_win(win)
        return buf
      end
    end
    return nil
  LUA

  # Where a human stands to read the file, and the precondition `set_thread`
  # renders against. `open_changeset` draws the pair and then lands the human in
  # the SIDEBAR (`47_diff.lua`'s `landing`), which is a navigator and carries no
  # `lain_review_side` -- so `review_thread.refresh` bails on its first line and
  # the conversation is built into a buffer that is in no window. That is the
  # editor behaving correctly: the pane is cursor-driven and shows the thread for
  # the anchor the cursor is on, so a cursor in neither diff has no thread to
  # show. This spec is about the WRITE, not about where `<CR>` lands, so it walks
  # to the new side itself rather than inheriting whatever focus the open left --
  # the `<C-w>l<C-w>l` a human makes before typing into their file.
  #
  # Returns the cursor's LINE so the walk is checkable: landing in the right
  # window on the wrong line reproduces the very defect `open_counter` warns
  # about, and would do it silently.
  ENTER_NEW_SIDE = <<~LUA
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.b[vim.api.nvim_win_get_buf(win)].lain_review_side == "new" then
        vim.api.nvim_set_current_win(win)
        return vim.api.nvim_win_get_cursor(win)[1]
      end
    end
    return nil
  LUA

  SpecCleanup.remove_at_exit(PROJECT)
end

RSpec.describe Lain::Frontend::Neovim, "the thread pane's write refusal", :nvim do
  around do |example|
    headless_editor("lain-nvim-thread-write-spec", chdir: ThreadWriteFixture::PROJECT, runtime: true) { example.run }
  end

  def lua(source, args = []) = @editor.exec_lua(source, args)

  # Opened ON the anchor line AND STOOD ON, and neither half is a detail: the
  # pane is cursor-driven, so a cursor anywhere else -- the wrong line, or the
  # sidebar `open_changeset` now lands in -- leaves the thread buffer alive but
  # in no window, and `:w` would then be typed at whatever buffer happened to be
  # current. Both misses have been measured, and they fail differently, which is
  # why the guards below are separate: the wrong LINE leaves the real file on the
  # new side current, and `:w` writes it perfectly happily -- line 1 gave a green
  # run against a defect that was still there. The wrong WINDOW leaves the
  # sidebar current, and `:w` there is refused by nvim itself with E382 before
  # any lain autocommand runs -- a red run, but one that indicts the rail for a
  # refusal the rail never made.
  #
  # Returns the line the cursor actually ends on, so a caller can say so.
  def open_counter(line = 20)
    lua("_G.__lain.open_changeset(...)",
        ["docs/counter.txt", (1..40).map { |i| i == 20 ? "was line 20" : "line #{i}" }, line,
         { "old" => "base0ff", "new" => "head1ff" }])
    lua(ThreadWriteFixture::ENTER_NEW_SIDE, [])
  end

  def set_thread(id, line, lines)
    lua("_G.__lain.set_thread(...)",
        [{ "id" => id, "path" => "docs/counter.txt", "side" => "new", "line" => line }, lines])
  end

  # The pane the human would be typing in. `set_thread` renders without taking
  # focus -- a render must move nobody -- so a spec that means to run `:w` there
  # has to go there itself, exactly as `:LainThread` does for a human.
  def focus_thread(id) = lua(ThreadWriteFixture::FOCUS_THREAD, [id])

  # BOUNDED, unlike every other `messages` helper in this suite, because reading
  # the history is one of the requests the defect under test queues forever: an
  # unguarded read costs the watchdog's full 30s and buries the two-line mode
  # failure that already said everything. The bound is the finding, not tidiness.
  def messages(timeout: 2)
    Timeout.timeout(timeout) { lua("return vim.api.nvim_exec2('messages', { output = true }).output", []) }
  end

  # ⚠️ LOAD-BEARING, and `annotate_spec.rb` carries the measurement: with no UI
  # attached nvim never raises the hit-enter prompt at all, so a headless editor
  # cannot witness this defect and the assertion below would pass over nothing.
  def attach_ui(columns: 60, lines: 20)
    @editor.session.request(:nvim_ui_attach, columns, lines, { "rgb" => true, "ext_linegrid" => true })
  end

  # TYPED, because nothing else reproduces it: an error escaping an
  # `nvim_exec_lua` request comes back over RPC, and the same error from a notify
  # is dropped silently -- only keys fed to the main loop put it where a human
  # sees it. `annotate_spec.rb` records the measurement.
  def typed(keys) = @editor.session.request(:nvim_input, keys)

  # Sampled across a window and never exited early on a `false`, for
  # `neovim_runtime_spec.rb`'s reason: `nvim_get_mode` is answered WHILE nvim is
  # blocked, so it can answer before the keys queued ahead of it have run.
  def settled_mode(window: 0.5)
    deadline = Time.now + window
    modes = [@editor.session.request(:nvim_get_mode)]
    while Time.now < deadline
      sleep 0.02
      modes << @editor.session.request(:nvim_get_mode)
    end
    modes.find { |mode| mode["blocking"] } || modes.last
  end

  def round_trip(timeout: 2) = Timeout.timeout(timeout) { lua("return 1 + 1") }

  # `:w` with nothing typed is not a mistake a human makes once: the pane fires
  # `BufWriteCmd` whether or not it is modified, so the SECOND `:w` after a
  # question has been asked lands here too -- the watermark is what puts it
  # there. It has to be a refusal in words, and it has to leave the editor
  # answering, because while the traceback stood on screen every documented
  # recovery, `:messages` included, was queued behind it.
  #
  # The write's own verdict is NOT asserted here and that is deliberate: whether
  # `:w` reports failure is `thread_view_spec.rb`'s claim and it still makes it
  # for the leg that matters -- a question that reached nobody. This is about
  # what the human is told and whether the editor survives telling them.
  it "delivers a nothing-typed write refusal on the review rail" do
    # ASSERTED, not assumed, and BEFORE the render: `set_thread` renders from
    # wherever the cursor is, so standing off the anchor -- or outside the diff
    # entirely -- builds the conversation into a buffer no window holds. See
    # `open_counter` for both misses and how they fail apart.
    expect(open_counter).to eq(20)
    set_thread("a-20", 20, ["## you", "why this way?"])
    # ASSERTED, not assumed: `focus_thread` answering nil would leave `:w` typed
    # at the real file on the new side, which nvim writes without complaint --
    # a green run over a defect that is still there. Observed exactly that.
    expect(focus_thread("a-20")).to be_a(Integer)
    attach_ui

    typed(":w\r")
    mode = settled_mode

    expect(mode).to include("blocking" => false)
    expect(mode["mode"]).not_to start_with("r")
    expect(messages).to include("lain:").and include("nothing has been typed")
    expect(messages).not_to include("stack traceback")
    expect(messages).not_to include("lain: lain:")
    expect(round_trip).to eq(2)
  ensure
    typed("\r")
  end

  # The question pane's refusals used to be `error(...)` out of the autocmd,
  # which raised the hit-enter prompt and queued every later request. The
  # rpcrequest is replaced because the line-naming refusal is Ruby's, and what
  # is under test is how the editor reports it.
  describe "the question pane" do
    before do
      lua(<<~LUA, [])
        vim.rpcrequest = function() error("line 3 has no slot in this grammar", 0) end
        _G.__lain.set_question("lain://question", { "## Which?", "- [ ] `pg`" }, "blake3:c0ffee")
        vim.api.nvim_set_current_win(vim.fn.win_findbuf(vim.fn.bufnr("lain://question"))[1])
        vim.api.nvim_buf_set_lines(vim.fn.bufnr("lain://question"), 0, -1, false,
          { "## Which?", "- [ ] `pg`", "stray" })
      LUA
      attach_ui
    end

    it "refuses a write Ruby rejects on the rail, leaving nvim answering" do
      typed(":w\r")
      mode = settled_mode

      expect(mode).to include("blocking" => false)
      expect(messages).to include("lain: ").and include("line 3 has no slot")
      expect(messages).not_to include("stack traceback")
      expect(lua("return vim.bo[vim.fn.bufnr('lain://question')].modified", [])).to be(true)
      expect(round_trip).to eq(2)
    ensure
      typed("\r")
    end

    it "refuses an untouched write on the rail with :w! last" do
      lua(<<~LUA, [])
        local buf = vim.fn.bufnr("lain://question")
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.b[buf].lain_question_rendered)
      LUA
      typed(":w\r")
      mode = settled_mode

      expect(mode).to include("blocking" => false)
      expect(messages).to match(/:w!\s*\z/)
      expect(lua("return vim.bo[vim.fn.bufnr('lain://question')].modified", [])).to be(true)
      expect(round_trip).to eq(2)
    ensure
      typed("\r")
    end
  end
end
