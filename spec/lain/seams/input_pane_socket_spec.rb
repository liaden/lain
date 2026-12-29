# frozen_string_literal: true

require "fileutils"
require "json"

# The split cockpit, end to end: a chat process that reads NO stdin and a
# separate `lain input` pane in a real PTY, joined by a real Unix socket. Two
# processes and a file in the filesystem is the whole subject -- a doubled
# socket, or a pane driven in this process, would test neither the pid-free path
# a restarted chat rebinds nor the line editor a human actually types into.
#
# The pane runs THE REPOSITORY'S `exe/lain`, never one the spec runner happens
# to have on PATH: an installed gem's binary is a different program, and a pane
# spec that passed against it would say nothing about this checkout. It comes
# booted from the file's pool, so its load overlaps the example before.
module InputPaneSocket
  # The chat: a real Intake, InputSocket, Conductor and TTY, with its stdin
  # closed so nothing on this side can read a line at all. `lines` reads `you>`
  # until the stream ends; `approval` parks one gated call through a real
  # Approval::Parked::Queue and answers it through the real terminal surface;
  # `countdown` supervises an ask a Ctrl-C can open a grace window on;
  # `running` supervises one until told it is done, then reads `you>` again.
  CHILD = <<~RUBY
    require "lain"
    require "json"

    dir, shape, path = ARGV.values_at(0, 1, 2)
    $stdin.close

    log = File.open(File.join(dir, "heard.ndjson"), "a").tap { |io| io.sync = true }
    out = File.open(File.join(dir, "chat.out"), "w").tap { |io| io.sync = true }
    hud = File.join(dir, "hud")
    tty = Lain::Frontend::TTY.new(channel: Lain::Channel.new, output: out, pastel: Pastel.new(enabled: false),
                                  history_path: File.join(dir, "history"),
                                  state_path: File.join(dir, "state.json"))
    rail = Lain::Frontend::Intake.new(screen: tty)
    # The real composition, not a canned line: the chat's own `hud_line` is
    # `Reading#hud` over the published struct, so the file holds the STRUCT
    # and the header is derived here exactly as `CLI::Wiring` derives it.
    header = lambda do
      File.exist?(hud) ? Lain::StatusFeed::Reading.new(JSON.parse(File.read(hud))).hud(now: Time.now) : ""
    end
    socket = Lain::CLI::InputSocket.new(rail:, path:, commands: -> { %w[approve inbox research research-epic] }, header:, tick: 0.05)
    # Under :daemon the chat registers with the spec's daemon and takes the review queue's offers from it.
    registration = Lain::Daemon::Registration::Null.new
    producer = socket
    if (runtime = ENV["LAIN_SPEC_DAEMON_RUNTIME"])
      daemon_env = ENV.to_h.merge("XDG_RUNTIME_DIR" => runtime)
      writer = Lain::Liveness::Writer.current
      record = Lain::LiveSessions::Record.new(session_id: "pane-chat", pid: Process.pid, start: writer.start,
                                              host: writer.host, root: dir, cwd: dir, input_socket: path, journal: nil,
                                              attended: true, started_at: "2026-11-17T10:00:00Z")
      registration = Lain::Daemon::Registration.new(record:, notes: $stderr, daemon: lambda { |pushes:, replace:|
        Lain::Daemon.ensure(paths: Lain::Paths.new(env: SpecHome.env(daemon_env)), env: daemon_env, pushes:, replace:)
      })
      producer = Lain::CLI::Wiring::InputProducer::QueueOffers.new(
        socket, registration:, rail:, notice: ->(_) {},
        log: Lain::Review::Queue::Log.new(paths: Lain::Paths.new(env: SpecHome.env({ "XDG_STATE_HOME" => dir })))
      )
    end
    begin
      socket.bind
    rescue Lain::CLI::InputSocket::InUse => e
      File.write(File.join(dir, "refused"), e.message)
      exit 3
    end
    conductor = Lain::CLI::Conductor.new(tty:, chronicle: Lain::CLI::Chronicle::Null.new,
                                         signals: Lain::Frontend::Signals.new, rail:, grace: 30,
                                         countdown: Lain::CLI::Conductor::RailCountdown.new(rail:), tick: 0.05)

    lines = lambda do |_task|
      Enumerator.produce { conductor.read_prompt("you> ") }.lazy
                .take_while { |line| !line.nil? }.each { |line| log.puts(JSON.generate({ "heard" => line })) }
    end

    approval = lambda do |task, command = "rm -rf build", elsewhere: false|
      queue = Lain::Approval::Parked::Queue.new(journal: Lain::Journal.new(io: out), timeout: 30)
      policy = Lain::Frontend::ApprovalPolicy.new(reader: ->(asked) { conductor.read_reply(asked) },
                                                 output: out, pastel: Pastel.new(enabled: false))
      watching = task.async { policy.watch(queue) }
      if elsewhere
        task.async do
          Async::Task.current.sleep(0.05) until File.exist?(File.join(dir, "decide"))
          queue.each { |pending| pending.deny(surface: "editor") }
        end
      end
      call = Lain::Effect::ToolCall.new(tool_use_id: "c1", name: "bash", input: { "command" => command })
      settled = queue.adjudicate(call, nil)
      log.puts(JSON.generate({ "approved" => settled.approved?, "surface" => settled.surface }))
      watching.stop
      # The pane is told the withdrawal only if the chat outlives it by a tick.
      Async::Task.current.sleep(0.05) until !elsewhere || File.exist?(File.join(dir, "done"))
    end

    countdown = lambda do |task|
      conductor.read_prompt("you> ")
      done = File.join(dir, "done")
      outcome = conductor.supervise(task, -> { Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store) }) do
        File.write(File.join(dir, "asking"), "")
        # The cancel key is still crossing the pane's socket when the spec writes done.
        Async::Task.current.sleep(0.05) until File.exist?(done) && !conductor.counting_down?
        "answered"
      end
      log.puts(JSON.generate({ "response" => outcome.response, "closed" => outcome.closed? }))
    end

    parked = lambda do |task|
      conductor.read_prompt("you> ")
      outcome = conductor.supervise(task, -> { Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store) }) do
        File.write(File.join(dir, "asking"), "")
        log.puts(JSON.generate({ "reply" => conductor.read_reply("apply this edit? [y/N] ") }))
        "answered"
      end
      log.puts(JSON.generate({ "response" => outcome.response, "closed" => outcome.closed? }))
    end

    running = lambda do |task|
      conductor.read_prompt("you> ")
      conductor.supervise(task, -> { Lain::Dag::Factory.timeline(store: Lain::Dag::Factory.store) }) do
        File.write(File.join(dir, "asking"), "")
        Async::Task.current.sleep(0.05) until File.exist?(File.join(dir, "done"))
        "answered"
      end
      log.puts(JSON.generate({ "heard" => conductor.read_prompt("you> ") }))
    end

    File.write(File.join(dir, "bound"), "yes")
    conductor.guard do
      Sync do |task|
        producer.start(task)
        registration.open(task)
        File.write(File.join(dir, "registered"), "")
        { "lines" => lines, "approval" => approval,
          "decided_elsewhere" => ->(inner) { approval.call(inner, elsewhere: true) }, "countdown" => countdown,
          "parked" => parked, "running" => running,
          "offers_then_lines" => lambda do |inner|
            Async::Task.current.sleep(0.05) until File.exist?(File.join(dir, "go"))
            lines.call(inner)
          end,
          "offer_then_approval" => lambda do |inner|
            Async::Task.current.sleep(0.05) until File.exist?(File.join(dir, "approve"))
            approval.call(inner)
            lines.call(inner)
          end,
          "long_approval" => ->(inner) { approval.call(inner, "FIRSTWORD " + ("x" * 2600) + " LASTWORD") } }.fetch(shape).call(task)
      ensure
        registration.close
        rail.end_offer
      end
    end
    producer.stop
    File.write(File.join(dir, "exited"), "")
  RUBY

  # The signalled endings arrive before the script installs any trap, so only
  # what the fork reset decides how they end.
  ENDINGS = {
    "finishes" => ["nil", nil], "exits 3" => ["exit 3", nil],
    "overflows its stack" => ["def deeper = deeper; deeper", nil],
    "runs out of memory" => ["raise NoMemoryError", nil],
    "TERM" => ["File.write(File.join(ARGV[0], ARGV[1]), ''); sleep 10", "TERM"],
    "INT" => ["File.write(File.join(ARGV[0], ARGV[1]), ''); sleep 10", "INT"],
    "raises where its error cannot be written" =>
      ["File.delete(File.join(ARGV[0], 'chat.err')); Dir.mkdir(File.join(ARGV[0], 'chat.err')); raise 'boom'", nil]
  }.freeze

  # Opens pipes on the numbers the worker's dropped IOs held, then collects
  # those IOs: a finalizer that still owned its number would close a pipe.
  PIPES = <<~RUBY
    pipes = Array.new(20) { IO.pipe }
    GC.start
    intact = begin
      pipes.all? { |reader, writer| writer.write("x") && reader.read_nonblock(1) == "x" }
    rescue SystemCallError, IOError
      false
    end
    File.write(File.join(ARGV[0], "pipes"), intact.to_s)
  RUBY

  # One cockpit's two processes and the directory they meet in.
  class Cockpit
    include CursorReport

    attr_reader :dir, :path, :chats

    # @param warm [WarmCockpit::Booted] a pane already spawned on `warm.dir`'s socket
    def initialize(warm)
      @warm = warm
      @dir = warm.dir
      @path = File.join(dir, "input.sock")
      @screen = +""
      @lock = Mutex.new
      @chats = []
      @spent = []
      @budget = StagedWait::Budget.new(evidence: lambda {
        "the chat said:\n#{chat_err}\nthe pane showed:\n#{screen[-800..] || screen}"
      })
    end

    def env = WarmCockpit.env(@dir, "LAIN_SPEC_GRACE" => "30")

    # A chat process. Returns its pid; `bound` appears once it owns the socket.
    def chat(shape, script: CHILD)
      pid = ForkedChild.start(File.join(@dir, "chat.err")) { run_chat(shape, script) }
      @chats << pid
      pid
    end

    def watch_screen
      @drain ||= Thread.new { drain(@warm.reader) }
      self
    end

    def pane = @warm.pid

    # How a human gets their keyboard back after closing a pane.
    def respawn_pane
      @drain&.kill&.join(1)
      @spent << @warm
      @warm = WarmCockpit::Booted.new(@dir, nil, *WarmCockpit.pane_in(@dir, env))
      @drain = Thread.new { drain(@warm.reader) }
      self
    end

    def type(text) = @warm.writer.write(text)

    # What tmux's `resize-pane` does to a pane, as the pane can see it: the
    # master's winsize, which the slave reads back by ioctl.
    def resize(rows, cols = 80) = @warm.reader.winsize = [rows, cols]

    def screen = @lock.synchronize { @screen.dup.force_encoding(Encoding::UTF_8) }

    def heard
      path = File.join(@dir, "heard.ndjson")
      File.exist?(path) ? File.readlines(path).filter_map { |line| parsed(line) } : []
    end

    def close
      @drain&.kill&.join(1)
      @chats.each { |pid| reap(pid) }
      [*@spent, @warm].each(&:reap)
    end

    # A chat that died first answers false at once, so the example fails with
    # its stderr rather than at the watchdog.
    def await_bound(chat, within: 20)
      bound = settles("bound", within:) { File.exist?(File.join(@dir, "bound")) || (Process.waitpid(chat, Process::WNOHANG) && false) }
      raise StagedWait::Stalled, "\"bound\": the chat died first\n#{chat_err}" unless bound
    end

    def chat_err = File.exist?(File.join(@dir, "chat.err")) ? File.read(File.join(@dir, "chat.err")) : ""

    # Whatever the block answers once it stops answering nil: two processes and a PTY settle on their own
    # clock, and one that never does fails as `stage`.
    def settles(stage = nil, within: 20, &block) = @budget.settle(stage, within:, &block)

    # What the block reads once it has held still for `ticks` publish ticks: whatever the last change drew has
    # drawn by then. The whole screen is no such measure, since a clock moving under a fleet keeps writing to it.
    def quiet(stage = nil, ticks: 4, within: 20, &block) = @budget.hold(stage, step: 0.05 * ticks, within:, &block)

    private

    # Forked from the worker, which already holds `lain`: the chat stands in for
    # the far end of the socket and the pane is the subject, so a second boot of
    # the library buys no fidelity.
    def run_chat(shape, script)
      $stdin.reopen(File::NULL)
      $stdout.reopen(File.join(@dir, "chat.err"), "w")
      $stderr.reopen($stdout)
      ForkedChild.close_inherited
      ENV.update(env)
      ARGV.replace([@dir, shape, @path])
      ForkedChild.evaluate(script, "chat_child")
    end

    def parsed(line)
      JSON.parse(line)
    rescue JSON::ParserError
      nil
    end

    def drain(reader, writer = @warm.writer)
      Enumerator.produce { reader.readpartial(4096) }.each do |bytes|
        @lock.synchronize { @screen << answered(writer, bytes) }
      end
    rescue Errno::EIO, IOError
      nil
    end

    def reap(pid)
      return if pid.nil?

      Process.kill("KILL", pid)
      Process.wait(pid)
    rescue Errno::ESRCH, Errno::ECHILD
      nil
    end
  end
end

RSpec.describe "a chat fed by an input pane", :seam do
  warm_pool(:panes) { WarmCockpit.pane(prefix: "lain-pane", "LAIN_SPEC_GRACE" => "30") }

  subject(:cockpit) { InputPaneSocket::Cockpit.new(panes.take) }

  let(:dir) { cockpit.dir }

  after { cockpit.close }

  # The chat is up and the pane has drawn its first prompt.
  def approval_tail = Lain::Frontend::ApprovalPolicy.tail(scope: true).strip

  def cockpit_at(shape, prompt: "you> ")
    cockpit.watch_screen
    expect_bound(cockpit.chat(shape))
    cockpit.settles { cockpit.screen.include?(prompt) || nil }
  end

  def expect_bound(chat)
    cockpit.await_bound(chat)
  end

  # Anonymous inodes are skipped: the chat keeps the VM's own eventfd and
  # epoll, which IO.for_fd refuses to close, and every anonymous inode reads
  # back as the same link, so it cannot say whose it is.
  def descriptors(pid)
    Dir.children("/proc/#{pid}/fd").map(&:to_i).select { |fd| fd > 2 }.filter_map do |fd|
      target = File.readlink("/proc/#{pid}/fd/#{fd}")
      target unless target.start_with?("anon_inode:")
    rescue Errno::ENOENT
      nil
    end
  end

  # A chat started under :daemon registers with this example's daemon.
  around(:each, :daemon) do |example|
    with_env("LAIN_SPEC_DAEMON_RUNTIME" => daemon_env.fetch("XDG_RUNTIME_DIR")) { example.run }
  end

  it "boots the pane before the chat, and forks the chat holding none of the worker's descriptors" do
    cockpit.watch_screen
    waited = cockpit.settles { cockpit.screen.include?("waiting for a lain chat") || nil }
    File.open(__FILE__) do
      cockpit_at("lines")
      chat = cockpit.chats.first

      forked = File.binread("/proc/#{chat}/cmdline") == File.binread("/proc/self/cmdline")

      expect([waited, forked, descriptors(chat) & descriptors(Process.pid)]).to eq([true, true, []])
    end
  end

  def ended(name, (script, signal))
    chat = cockpit.chat(name, script:)
    if signal
      cockpit.settles(within: 5) { File.exist?(File.join(dir, name)) || nil }
      Process.kill(signal, chat)
    end
    _, status = Process.wait2(chat)
    [status.exitstatus, status.termsig]
  end

  it "ends a forked chat with its own status however it ends, running none of the worker's at_exit hooks" do
    statuses, ran = ForkedChild.in_a_worker_with_hooks(dir) do
      InputPaneSocket::ENDINGS.to_h { |name, ending| [name, ended(name, ending)] }
    end

    expect([statuses, ran]).to eq(
      [{ "finishes" => [0, nil], "exits 3" => [3, nil], "overflows its stack" => [1, nil],
         "runs out of memory" => [1, nil], "TERM" => [nil, 15], "INT" => [nil, 2],
         "raises where its error cannot be written" => [1, nil] }, false]
    )
  end

  it "keeps the chat's own descriptors working across a GC of the worker's dropped IOs" do
    20.times { IO.pipe }

    _, status = Process.wait2(cockpit.chat("pipes", script: InputPaneSocket::PIPES))

    expect([status.exitstatus, File.read(File.join(dir, "pipes"))]).to eq([0, "true"])
  end

  it "answers a line typed in the pane, with the chat reading no stdin of its own" do
    cockpit_at("lines")

    cockpit.type("hello\r")

    expect(cockpit.settles { cockpit.heard.find { |record| record["heard"] == "hello" } })
      .to eq({ "heard" => "hello" })
  end

  it "completes a skill named in the chat's context frame when Tab is pressed in the pane" do
    cockpit_at("lines")

    cockpit.type("/resea\t")

    plain = -> { cockpit.screen.gsub(/\e\[[0-9;?<>]*[A-Za-z]|\e[78]/, "") }

    expect(cockpit.settles { plain.call.include?("/research-epic") || nil }).to be(true)
    expect(plain.call).to include("/research\r\r\n/research-epic").and end_with("/research")
  end

  # A published struct, as the chat's own header thunk composes one.
  def publish(**state)
    struct = { "fleet" => [], "inbox_count" => 0 }.merge(state.transform_keys(&:to_s))
    File.write(File.join(dir, "hud"), JSON.generate(struct))
  end

  it "shows the chat's header above the prompt, refreshed with no keypress" do
    cockpit_at("lines")

    publish(fleet: %w[a b], inbox_count: 1)

    expect(cockpit.settles { cockpit.screen.include?("agents 2 · inbox 1") || nil }).to be(true)
  end

  # A child starting or ending moves only the fleet count, so the header
  # stays 1 row and the pane rewrites it in place, never taking the whole
  # block back and reprinting it.
  it "rewrites the header in place when the fleet count moves, never reprinting it whole" do
    cockpit_at("lines")
    publish(fleet: %w[a], inbox_count: 1)
    cockpit.settles(within: 5) { cockpit.screen.include?("agents 1 · inbox 1") || nil }

    grown = (2..9).any? do |size|
      publish(fleet: Array.new(size, "a"), inbox_count: 1)
      cockpit.settles(within: 3) { cockpit.screen.include?("agents #{size} · inbox 1") || nil }
    end

    expect([grown, cockpit.screen]).to match([true, satisfy { |screen| !screen.include?("\e[1A\r\e[J") }])
  end

  # While an ask runs the pane is idle, and its terminal holds no line the pane cannot see.
  it "keeps a draft while an ask runs when the fleet count moves, and Enter then sends it" do
    cockpit_at("running")
    cockpit.type("go\r")
    cockpit.settles { File.exist?(File.join(dir, "asking")) || nil }
    publish(fleet: %w[a], inbox_count: 1)
    cockpit.settles(within: 5) { cockpit.screen.include?("agents 1 · inbox 1") || nil }
    cockpit.type("abc")
    cockpit.settles { cockpit.screen.end_with?("abc") || nil }

    publish(fleet: %w[a b], inbox_count: 1)
    redrawn = cockpit.settles { cockpit.screen.include?("agents 2 · inbox 1") || nil }
    cockpit.type("\r")
    FileUtils.touch(File.join(dir, "done"))

    expect([redrawn, cockpit.settles { cockpit.heard.find { |record| record.key?("heard") } }])
      .to eq([true, { "heard" => "abc" }])
  end

  it "redraws nothing while only the clock moves under a running fleet" do
    cockpit_at("lines")
    publish(fleet: %w[a])
    cockpit.settles { cockpit.screen.include?("agents 1 · inbox 0") || nil }
    # The count is taken over a quiet window rather than across the change itself.
    prompts = -> { cockpit.screen.scan("you> ").size }
    settled = cockpit.quiet(&prompts)

    cockpit.quiet(ticks: 8, &prompts)

    expect(cockpit.screen.scan("you> ").size).to eq(settled)
  end

  # Squeeze a cockpit window below the pane's row floor and tmux's
  # `window-layout-changed` hook resizes it back -- a bare `resize-pane`, which
  # tells nothing to repaint. Measured in a real cockpit: the HUD header was
  # gone from the restored pane until the next ask completed, while the status
  # feed carried the right string throughout. Nothing on the wire saw it, so
  # the pane's own tty is what has to.
  it "draws the HUD again after its own pane is resized, with no keypress" do
    cockpit_at("lines")
    publish(fleet: %w[a])
    cockpit.settles { cockpit.screen.include?("agents 1 · inbox 0") || nil }
    # The count is taken over a quiet window rather than across the change itself.
    shown = cockpit.quiet { cockpit.screen.scan("agents 1 · inbox 0").size }

    cockpit.resize(6)

    expect(cockpit.settles { cockpit.screen.scan("agents 1 · inbox 0").size > shown || nil }).to be(true)
  end

  # A repaint is a fresh read and a fresh read starts from nothing, which is why
  # a changed header waits for the next prompt under a half-typed line. A resize
  # is held to the same rule: the human's words outrank the HUD, and the next
  # prompt draws the header anyway.
  it "leaves a half-typed line alone when the pane is resized" do
    cockpit_at("lines")
    publish(fleet: %w[a])
    cockpit.settles { cockpit.screen.include?("agents 1 · inbox 0") || nil }
    cockpit.type("half a line")
    cockpit.settles { cockpit.screen.include?("half a line") || nil }
    shown = cockpit.quiet { cockpit.screen.scan("agents 1 · inbox 0").size }

    cockpit.resize(6)
    cockpit.quiet(ticks: 8) { cockpit.screen.scan("agents 1 · inbox 0").size }

    expect(cockpit.screen.scan("agents 1 · inbox 0").size).to eq(shown)
  end

  # And the suppression above is BOUNDED. A human who resizes mid-line and then
  # throws the line away has nothing left to protect, so waiting for an ask to
  # end would cost them the HUD for no one's benefit -- which is the defect this
  # whole path exists to kill, merely postponed. Nothing republishes on a
  # discard: the chat's frame does not carry whether a pane is mid-edit, so its
  # own latch suppresses an identical one either way. Ctrl-U, and no Enter.
  it "draws the HUD again once a half-typed line is discarded, with no submit" do
    cockpit_at("lines")
    publish(fleet: %w[a])
    cockpit.settles { cockpit.screen.include?("agents 1 · inbox 0") || nil }
    cockpit.type("half a line")
    cockpit.settles { cockpit.screen.include?("half a line") || nil }
    shown = cockpit.quiet { cockpit.screen.scan("agents 1 · inbox 0").size }
    cockpit.resize(6)
    cockpit.quiet { cockpit.screen.scan("agents 1 · inbox 0").size }

    cockpit.type("\x15")

    expect(cockpit.settles { cockpit.screen.scan("agents 1 · inbox 0").size > shown || nil }).to be(true)
  end

  # The queue offers a review through the daemon, as `lain queue open` does,
  # once the chat has registered. The socket it answers is a 2nd pane on the
  # chat's own input socket, which hears the offer's prompt as the pane does;
  # left open, since a peer gone before the chat greets it is dropped unread.
  def offer(url)
    cockpit.settles { File.exist?(File.join(dir, "registered")) || nil }
    UNIXSocket.new(cockpit.path).tap do
      row = { "id" => "pr:fuze/api#12", "head_sha" => "c" * 40 }
      Sync do
        client = Lain::Daemon.ensure(paths: daemon_paths, env: daemon_env)
        client.call("offer.send", [{ "root" => dir, "request" => { "kind" => "pr", "url" => url }, "row" => row }])
      ensure
        client&.stop
      end
    end
  end

  it "fails a chat that never binds with the stage it was in and the chat's stderr, not the watchdog" do
    cockpit.watch_screen
    chat = cockpit.chat("lines", script: "$stderr.puts('no socket yet'); $stderr.flush; sleep 30")
    # Under suite load the chat can take longer than the 0.5 s stall to write this, and the message reads it then.
    cockpit.settles { cockpit.chat_err.include?("no socket yet") || nil }

    expect { cockpit.await_bound(chat, within: 0.5) }
      .to raise_error(StagedWait::Stalled, /"bound".*no socket yet/m)
  end

  it "keeps text typed at a queued review offer as the pane's unsent draft when it is dropped", :daemon do
    cockpit_at("lines")
    queue = offer("https://github.com/fuze/api/pull/12")
    offered = cockpit.settles { cockpit.screen.include?("(Enter opens, x drops)") || nil }
    drawn = cockpit.quiet { cockpit.screen.scan("(Enter opens, x drops)").size }
    cockpit.type("maybe\r")
    cockpit.settles { cockpit.screen.scan("(Enter opens, x drops)").size > drawn || nil }
    cockpit.quiet { cockpit.screen }
    cockpit.type("x\r")
    drafted = cockpit.settles { cockpit.screen.split("you> ").last.to_s.include?("maybe") || nil }
    unsent = cockpit.quiet { cockpit.heard }
    cockpit.type("\r")

    expect([offered, drafted, unsent, cockpit.settles { cockpit.heard.first }])
      .to eq([true, true, [], { "heard" => "maybe" }])
  ensure
    queue&.close
  end

  def offers_drawn = cockpit.screen.scan("(Enter opens, x drops)").size

  # The offer at a chat with nothing published, dropped with words typed at it;
  # those words wait for `you>`, wherever the next prompt is.
  def dropped_offer_with(words)
    queue, drawn = offer_drawn
    cockpit.type("#{words}\r")
    redrawn_after(drawn)
    cockpit.type("x\r")
    cockpit.quiet { cockpit.screen }
    queue
  end

  # An offer drawn in the pane, and how many offers the screen has drawn so far.
  def offer_drawn
    before = offers_drawn
    queue = offer("https://github.com/fuze/api/pull/12")
    queue.timeout = 5
    cockpit.settles { offers_drawn > before || nil }
    [queue, cockpit.quiet { offers_drawn }]
  end

  def redrawn_after(drawn)
    cockpit.settles { offers_drawn > drawn || nil }
    cockpit.quiet { cockpit.screen }
  end

  # The `you>` the chat draws once told to go, once it holds `draft`, or the whole screen when it never
  # does. The pane types a draft back as keys that Reline reads after it draws the prompt, so a
  # screen gone quiet can still lack it.
  def you_after_go(draft = "")
    FileUtils.touch(File.join(dir, "go"))
    drawn = cockpit.settles do
      screen = cockpit.screen
      tail = screen.split("you> ", -1).last
      tail if screen.include?("you> ") && tail.include?(draft)
    end
    drawn || cockpit.screen
  end

  it "joins the drafts of 2 dropped offers with 1 space at the next you>", :daemon do
    cockpit.watch_screen
    expect_bound(cockpit.chat("offers_then_lines"))
    queues = [dropped_offer_with("alpha"), dropped_offer_with("beta")]

    expect(you_after_go("alpha beta")).to include("alpha beta")
    expect(cockpit.quiet { cockpit.heard }).to eq([])
  ensure
    queues&.each(&:close)
  end

  # Any same-uid process can answer at the offer, with bytes no keyboard sends.
  it "types a raw answer's line ends and controls back as text, so none of it reaches the model", :daemon do
    cockpit.watch_screen
    expect_bound(cockpit.chat("offers_then_lines"))
    queue, drawn = offer_drawn
    asked = Enumerator.produce { JSON.parse(queue.gets) }.find { |frame| frame["kind"] == "human" }
    answer = { "v" => "line", "text" => "one\ntwo\rthree", "generation" => asked["generation"] }
    queue.write("#{JSON.generate(answer)}\n")
    redrawn_after(drawn)
    cockpit.type("x\r")
    cockpit.quiet { cockpit.screen }
    you_after_go

    expect(cockpit.quiet(ticks: 8) { cockpit.heard }).to eq([])
  ensure
    queue&.close
  end

  it "keeps a dropped offer's draft out of the approval that follows, and puts it at the next you>", :daemon do
    cockpit.watch_screen
    expect_bound(cockpit.chat("offer_then_approval"))
    queue = dropped_offer_with("maybe")
    cockpit.quiet { cockpit.screen }
    FileUtils.touch(File.join(dir, "approve"))
    cockpit.settles { cockpit.screen.include?("[y/y once/N]") || nil }
    cockpit.quiet { cockpit.screen }
    cockpit.type("y\r")
    approved = cockpit.settles { cockpit.heard.find { |record| record.key?("approved") } }
    drafted = cockpit.settles { cockpit.screen.split("you> ").last.to_s.include?("maybe") || nil }
    unsent = cockpit.quiet { cockpit.heard.count { |record| record.key?("heard") } }

    expect([approved&.fetch("approved"), drafted, unsent]).to eq([true, true, 0])
  ensure
    queue&.close
  end

  it "decides a gated call from the pane, and the pane's surface signs the verdict" do
    cockpit_at("approval", prompt: approval_tail)

    cockpit.type("y\r")

    expect(cockpit.settles { cockpit.heard.find { |record| record.key?("approved") } })
      .to include({ "approved" => true })
  end

  it "retracts a prompt another surface decided and says who" do
    cockpit_at("decided_elsewhere", prompt: approval_tail)
    File.write(File.join(dir, "decide"), "")

    said = cockpit.settles { cockpit.screen[/#{Regexp.escape(approval_tail)}.*\r\e\[J.*decided by editor: denied/m] }
    File.write(File.join(dir, "done"), "")

    expect(said).to be_a(String)
  end

  it "leaves a prompt answered in the pane as typed" do
    cockpit_at("approval", prompt: approval_tail)
    cockpit.type("y\r")
    cockpit.settles { cockpit.heard.find { |record| record.key?("approved") } }

    expect(cockpit.quiet { cockpit.screen.include?("decided by") }).to be(false)
  end

  it "keeps the y/N and the deadline on the last row of a 2600-character call at 26 rows, and says what is hidden" do
    cockpit.resize(26)
    cockpit_at("long_approval", prompt: approval_tail)

    plain = cockpit.screen.gsub(/\e\[[0-9;?<>]*[A-Za-z]|\e[78]/, "").tr("\r", "")
    rows = plain.lines.map(&:chomp)
    note = rows.rindex { |row| row.include?("bytes of the call are hidden") }

    expect([rows[note].include?("lain://approval"), rows[note + 1].include?(approval_tail),
            rows[note + 1].include?("auto-denies in 0:30"), plain.include?("FIRSTWORD"), plain.include?("LASTWORD")])
      .to eq([true, true, true, true, true])
  end

  it "draws the countdown in the pane on Ctrl-C, and cancels it from there" do
    cockpit_at("countdown")
    cockpit.type("go\r")
    cockpit.settles { File.exist?(File.join(dir, "asking")) || nil }

    cockpit.type("\x03")
    drawn = cockpit.settles { cockpit.screen.include?("[c] cancel") || nil }
    cockpit.type("c")
    File.write(File.join(dir, "done"), "")

    expect([drawn, cockpit.settles { cockpit.heard.find { |record| record.key?("response") } }])
      .to eq([true, { "response" => "answered", "closed" => false }])
  end

  # The race this pins: a countdown published while the pane's line editor is
  # mid-read, which is what a Ctrl-C at a parked approval is. The editor's own
  # finalize puts the terminal's mode back as that read unwinds, and it unwinds
  # on the pump's fiber -- so a countdown that claimed raw mode the instant its
  # frame arrived had the mode taken back out from under it, and every offered
  # key then waited for an Enter the countdown has no way to ask for.
  it "takes a countdown key pressed at a countdown that opened under an open read" do
    cockpit_at("parked")
    cockpit.type("go\r")
    cockpit.settles { cockpit.screen.include?("[y/N]") || nil }

    cockpit.type("\x03")
    drawn = cockpit.settles { cockpit.screen.include?("[c] cancel") || nil }
    cockpit.type("c")
    cockpit.settles { cockpit.screen.scan("[y/N]").size > 1 || nil }
    cockpit.type("y\r")

    expect([drawn, cockpit.settles { cockpit.heard.find { |record| record.key?("reply") } }])
      .to eq([true, { "reply" => "y" }])
  end

  it "rebinds the path a killed chat left behind, and the pane's next line reaches the new chat" do
    cockpit_at("lines")
    killed = cockpit.chats.first
    Process.kill("KILL", killed)
    Process.wait(killed)
    FileUtils.rm_f(File.join(dir, "bound"))

    expect_bound(cockpit.chat("lines"))
    cockpit.settles { cockpit.screen.scan("you> ").size > 1 || nil }
    cockpit.type("after the restart\r")

    expect(cockpit.settles { cockpit.heard.find { |record| record["heard"] == "after the restart" } })
      .to eq({ "heard" => "after the restart" })
  end

  # HUP is what tmux sends a pane it kills, and the chat is not the pane's to end.
  it "ends only the pane on HUP, and the chat answers a line from a respawned pane" do
    cockpit_at("lines")
    chat = cockpit.chats.first

    Process.kill("HUP", cockpit.pane)
    ended = cockpit.settles(within: 5) { Process.wait2(cockpit.pane, Process::WNOHANG)&.last }
    running = Process.waitpid(chat, Process::WNOHANG).nil?
    drawn = cockpit.screen.scan("you> ").size
    cockpit.respawn_pane.settles(within: 10) { cockpit.screen.scan("you> ").size > drawn || nil }
    cockpit.type("from the new pane\r")
    heard = cockpit.settles(within: 10) { cockpit.heard.find { |record| record["heard"] == "from the new pane" } }

    expect([ended&.exitstatus, running, heard]).to eq([0, true, { "heard" => "from the new pane" }])
  end

  it "refuses a second chat on one path, naming it" do
    expect_bound(cockpit.chat("lines"))

    second = cockpit.chat("lines")
    _, status = Process.wait2(second)

    expect(cockpit.settles { File.exist?(File.join(dir, "refused")) || nil }).to be(true)
    expect(File.read(File.join(dir, "refused"))).to include(cockpit.path)
    expect(status.exitstatus).to eq(3)
  end
end
