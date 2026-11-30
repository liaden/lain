# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "pty"
require "securerandom"
require "socket"

# A real `lain chat` from this checkout's exe, its pty its controlling terminal and its input on a
# pane socket, the way a cockpit runs it: closing the pty's master is the hangup a killed tmux
# server delivers. A chat that outlived it kept its socket, and the next `lain up` was refused.
RSpec.describe "a plain chat whose terminal hangs up", :e2e do
  def exit_bound = 5

  def flags = %w[--provider ollama --model qwen3:4b --no-nvim --input socket:hangup]

  def holding
    line = JSON.generate({ "model" => "qwen3:4b", "message" => { "role" => "assistant", "content" => "held" },
                           "done" => true, "done_reason" => "stop", "prompt_eval_count" => 5, "eval_count" => 3 })
    E2E::Upstream::Reply.new(lines: ["#{line}\n"], hold: true)
  end

  let(:sandbox) { E2E::Sandbox.create }
  let(:session) { E2E::SessionFile.in(sandbox) }
  let(:socket_path) do
    Lain::CLI::InputSocket.path(cwd: sandbox.project.to_s, name: "hangup", paths: Lain::Paths.new(env: sandbox.env))
  end

  def journey(replies)
    @upstream = E2E::Upstream.start(E2E::Scripted.new(replies))
    @master, @writer, @pid = PTY.spawn(sandbox.env.merge("COLUMNS" => "200"), E2E::PlainChat::EXE, "chat",
                                       "--api-base", @upstream.url, *flags,
                                       chdir: sandbox.project.to_s, unsetenv_others: true)
    sandbox.track(@pid)
    yield
  ensure
    @pane&.close
    hang_up
    @upstream&.stop
  end

  def drain_screen
    loop { @master.read_nonblock(4096) }
  rescue IO::WaitReadable, IOError, Errno::EIO
    nil
  end

  def pane_bytes
    @pane_bytes ||= +""
    loop { @pane_bytes << @pane.read_nonblock(65_536) }
  rescue IO::WaitReadable, EOFError
    @pane_bytes
  end

  def you_prompt
    pane_bytes.lines.select { |line| line.end_with?("\n") }.map { |line| JSON.parse(line) }
              .reverse.find { |frame| frame["v"] == "prompt" && frame["kind"] == "you" }
  end

  def await_you
    wait_until(timeout: E2E::PlainChat::BOOT_SECONDS, reason: "the chat's socket") do
      drain_screen
      File.socket?(socket_path)
    end
    @pane = UNIXSocket.new(socket_path)
    wait_until(timeout: E2E::PlainChat::BOOT_SECONDS, reason: "you> published on the socket") do
      drain_screen
      you_prompt
    end
  end

  def ask(text)
    prompt = await_you
    @pane.write("#{JSON.generate({ "v" => "line", "text" => text, "generation" => prompt["generation"] })}\n")
    wait_until(timeout: 20, reason: "the ask at the stand-in") do
      drain_screen
      @upstream.requests.any? { |request| request[:path] == "/api/chat" }
    end
  end

  def hang_up
    [@master, @writer].compact.reject(&:closed?).each(&:close)
  end

  def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  def ends_within?(bound)
    deadline = monotonic + bound
    sleep(0.05) until (reaped = Process.waitpid(@pid, Process::WNOHANG)) || monotonic > deadline
    !reaped.nil?
  end

  def closed_cleanly
    expect(File.exist?(socket_path)).to be(false)
    expect(session.records.last).to include("type" => "session_closed")
  end

  it "exits at an idle you> when the pty master closes, its socket gone and its record closed" do
    journey([]) do
      await_you
      hang_up

      expect(ends_within?(exit_bound)).to be(true)
      closed_cleanly
    end
  end

  it "exits on hangup with a model reply in flight, marking the cut reply" do
    journey([holding]) do
      ask("Say anything")
      hang_up

      expect(ends_within?(exit_bound)).to be(true)
      closed_cleanly
      expect(session.records("run_interrupted").map { |record| record["reason"] }).to eq(["interrupted"])
    end
  end

  it "ends on a single HUP with a reply in flight, with no second signal to promote it" do
    journey([holding]) do
      ask("Say anything")
      Process.kill("HUP", @pid)

      expect(ends_within?(exit_bound)).to be(true)
      closed_cleanly
    end
  end

  # The editor answers nothing while it waits at its own startup prompt, and the chat waits on it with
  # no prompt drawn, so its terminal goes before any sink is routed. 2 tmux servers, because the chat's
  # goes first.
  describe "held behind an editor stopped at its own startup prompt" do
    before { skip "needs Linux's /proc" unless File.exist?("/proc/net/unix") }

    let(:run) { SecureRandom.hex(4) }
    let(:editor_socket) { sandbox.dir.join("run", "held.sock").to_s }

    def tmux(server, *)
      Open3.capture2e(sandbox.env, "tmux", "-L", "#{server}-#{run}", *, unsetenv_others: true).first.strip
    end

    def started(server, *command) = tmux(server, "new-session", "-d", "-x", "80", "-y", "24", *command)

    def held_editor
      config = sandbox.dir.join("held.lua")
      config.write("vim.api.nvim_echo({{string.rep('held\\n', 90)}}, true, {})\n")
      started("editor", "nvim", "-u", config.to_s, "--listen", editor_socket)
      wait_until(timeout: 20, reason: "the editor held at its prompt") do
        tmux("editor", "capture-pane", "-p").include?("-- More --")
      end
    end

    # The chat traps its signals before it connects, so a connection says a hangup reaches the trap.
    def chat_behind_it
      started("chat", E2E::PlainChat::EXE, "chat", "--api-base", @upstream.url, "--provider", "ollama",
              "--model", "qwen3:4b", "--nvim", editor_socket, "--input", "socket:hangup")
      wait_until(timeout: E2E::PlainChat::BOOT_SECONDS, reason: "the chat connected to the editor") do
        File.foreach("/proc/net/unix").count { |row| row.split.last == editor_socket } > 1
      end
      tmux("chat", "display-message", "-p", "\#{pane_pid}").to_i
    end

    def stat(pid)
      File.read("/proc/#{pid}/stat").split(") ").last.split
    rescue SystemCallError
      nil
    end

    # The kernel takes a hung-up session's terminal away as it sends the HUP.
    def terminal_killed(chat)
      tmux("chat", "kill-server")
      wait_until(timeout: exit_bound, reason: "the chat's terminal gone") { [nil, "0"].include?(stat(chat)&.at(4)) }
    end

    def gone?(pid) = [nil, "Z"].include?(stat(pid)&.first)

    def left
      Dir.glob("/proc/[0-9]*/cmdline").filter_map do |file|
        line = File.binread(file).tr("\0", " ")
        line if line.include?(run) || line.include?(sandbox.dir.to_s)
      rescue SystemCallError
        nil
      end
    end

    it "exits once the editor answers, its record closed and no process left", budget: 60 do
      @upstream = E2E::Upstream.start(E2E::Scripted.new([]))
      held_editor
      chat = chat_behind_it
      terminal_killed(chat)

      tmux("editor", "send-keys", "q")

      wait_until(timeout: exit_bound, reason: "the chat gone") { gone?(chat) }
      closed_cleanly
      tmux("editor", "kill-server")
      wait_until(timeout: exit_bound, reason: "every process gone") { left.empty? }
    ensure
      %w[chat editor].each { |server| tmux(server, "kill-server") }
      @upstream&.stop
    end

    # An editor of this example's own, by pid: a bare `-u NONE` over a made HOME, listening and then stopped, so its
    # connection is accepted by the kernel and never answered.
    def stopped_editor
      FileUtils.mkdir_p(File.dirname(editor_socket))
      @editor = spawn(sandbox.env, "nvim", "--headless", "-u", "NONE", "-n", "--listen", editor_socket,
                      out: File::NULL, err: File::NULL, unsetenv_others: true)
      wait_until(timeout: 20, reason: "the editor listening") { File.socket?(editor_socket) }
      Process.kill("STOP", @editor)
    end

    def editor_state = stat(@editor)&.first

    def release_editor
      return unless @editor

      Process.kill("CONT", @editor)
      Process.kill("TERM", @editor)
      Process.wait(@editor)
    rescue Errno::ESRCH, Errno::ECHILD
      nil
    end

    def hung_up_chat_ends(chat)
      terminal_killed(chat)
      wait_until(timeout: exit_bound, reason: "the chat gone") { gone?(chat) }
      closed_cleanly
    end

    def nothing_left
      release_editor
      tmux("chat", "kill-server")
      wait_until(timeout: exit_bound, reason: "every process gone") { left.empty? }
    end

    def waiting_for_editor?
      tmux("chat", "capture-pane", "-p").include?("waiting for nvim to listen")
    end

    context "with an editor that accepts and never answers" do
      before { @upstream = E2E::Upstream.start(E2E::Scripted.new([])) }

      after do
        release_editor
        %w[chat editor].each { |server| tmux(server, "kill-server") }
        wait_until(timeout: exit_bound, reason: "the chat gone") { gone?(@chat) } if @chat
        @upstream&.stop
      end

      it "ends on a closed terminal while the attach is parked, its editor still stopped", budget: 60 do
        stopped_editor
        hung_up_chat_ends(@chat = chat_behind_it)

        expect(editor_state).to eq("T")
        nothing_left
      end

      it "ends on a closed terminal while no editor has yet listened", budget: 60 do
        started("chat", E2E::PlainChat::EXE, "chat", "--api-base", @upstream.url, "--provider", "ollama",
                "--model", "qwen3:4b", "--nvim", editor_socket, "--input", "socket:hangup")
        wait_until(timeout: E2E::PlainChat::BOOT_SECONDS, reason: "the chat waiting for the editor") do
          waiting_for_editor?
        end
        hung_up_chat_ends(@chat = tmux("chat", "display-message", "-p", "\#{pane_pid}").to_i)
        nothing_left
      end

      it "still attaches to an editor that is only slow, stopped for 5 seconds and then continued", budget: 90 do
        stopped_editor
        @chat = chat_behind_it
        sleep 5
        Process.kill("CONT", @editor)

        wait_until(timeout: 30, reason: "the runtime injected") do
          HeadlessEditor.connect(editor_socket).exec_lua("return type(_G.__lain) == 'table'", [])
        end
        expect(gone?(@chat)).to be(false)
      end
    end
  end
end
