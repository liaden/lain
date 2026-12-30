# frozen_string_literal: true

require "fileutils"
require "pty"
require "tmpdir"

# A chat whose terminal goes away must still end. The real `lain chat` from this
# checkout's exe, on a real pseudo-terminal: closing the terminal's side is the
# hangup a killed tmux server delivers. A chat that outlived it once sat forever
# with no terminal and dropped every later HUP and TERM, and only SIGKILL ended
# it. Every child is reaped in an ensure, killed first if it is still there.
#
# Every chat talks to a local stand-in for ollama the spec owns, never to a real
# one: it answers the status polls and holds a chat request open, so a grace
# window can be opened on a run that is really in flight.
module TerminalGone
  EXE = File.expand_path("../../../exe/lain", __dir__)

  class Parking
    attr_reader :parked

    def initialize
      @parked = Thread::Queue.new
      @upstream = E2E::Upstream.start(method(:hold))
    end

    def api_base = @upstream.url

    def close = @upstream.stop

    private

    def hold(_request)
      @parked << true
      E2E::Upstream::Reply.new(lines: [], hold: true)
    end
  end

  # A `lain chat` booted ahead of its example, already on its way to `you>`
  # with a stand-in provider of its own, and the directory it runs in. What an
  # example decides, the flags, is the key it is taken by.
  class Warm
    attr_reader :dir, :ollama, :output, :input
    attr_accessor :pid

    def self.boot(flags)
      # The chat opens a sandbox unit under the state home, whose sockets need a short path.
      dir = File.realpath(Dir.mktmpdir("terminal-gone", SocketTmpdir::BASE))
      project = File.join(dir, "proj").tap { FileUtils.mkdir_p(_1) }
      ollama = Parking.new
      env = { "XDG_STATE_HOME" => File.join(dir, "state"), "HOME" => File.join(dir, "home"), "TERM" => "xterm" }
      output, input, pid = PTY.spawn(env, EXE, "chat", "--provider", "ollama", "--no-journal",
                                     "--api-base", ollama.api_base, *flags, chdir: project)
      new(dir, ollama, output, input, pid)
    end

    def initialize(dir, ollama, output, input, pid)
      @dir = dir
      @ollama = ollama
      @output = output
      @input = input
      @pid = pid
    end

    def reap
      [output, input].reject(&:closed?).each(&:close)
      kill if pid
      ollama.close
      FileUtils.rm_rf(dir)
    end

    private

    def kill
      Process.kill("KILL", pid)
      Process.wait(pid)
    rescue Errno::ESRCH, Errno::ECHILD
      nil
    end
  end
end

RSpec.describe "a chat whose terminal is gone", :seam,
               starvable: "waits on a booted ruby chat, which a loaded box starves" do
  warm_pool(:chats, expected: { [] => 2, %w[--grace 60] => 1 }) { |flags| TerminalGone::Warm.boot(flags) }

  let(:ollama) { @warm.ollama }

  def chat(*extra)
    @warm = chats.take(extra)
    @output = @warm.output
    @input = @warm.input
    @pid = @warm.pid
  end

  # The watchdog is the only clock, here and in {#await_exit}.
  def await_prompt
    seen = +""
    seen << @output.readpartial(4096) until seen.include?("you>")
  rescue Errno::EIO, EOFError
    raise "the chat ended before you>, having printed: #{(seen[-400..] || seen).inspect}"
  end

  def hang_up
    @output.close
    @input.close
  end

  # Reaps the chat; a chat that never ends is the watchdog's to report.
  def await_exit
    status = Process.wait2(@pid).last
    @warm.pid = @pid = nil
    status
  end

  # A signal sent while the chat is already ending can land once Ruby has put the default handler back.
  def have_died_of(signal) = have_attributes(termsig: Signal.list.fetch(signal))

  def running? = Process.waitpid(@pid, Process::WNOHANG).nil?

  after { @warm&.reap }

  it "ends at its prompt once the terminal is closed" do
    chat
    await_prompt
    hang_up

    expect(await_exit).to be_success
  end

  it "ends on a TERM that arrives after the terminal has gone" do
    chat
    await_prompt
    hang_up
    Process.kill("TERM", @pid)

    expect(await_exit).to be_success.or have_died_of("TERM")
  end

  context "with an ask in flight" do
    # Closing the terminal is itself a HUP, so the second signal is the hangup
    # a killed tmux server delivers, and the explicit one beside it is a spare.
    it "opens the grace window on the first signal and ends at once on a second" do
      chat("--grace", "60")
      await_prompt
      @input.write("hello\r")
      ollama.parked.pop
      Process.kill("TERM", @pid)

      sleep(1) # a negative window: a chat that ended on the first signal would be gone inside it
      expect(running?).to be(true)
      hang_up
      Process.kill("HUP", @pid)
      expect(await_exit).to be_success.or have_died_of("HUP")
    end
  end
end
