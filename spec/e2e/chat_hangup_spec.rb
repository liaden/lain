# frozen_string_literal: true

require "json"
require "pty"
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
end
