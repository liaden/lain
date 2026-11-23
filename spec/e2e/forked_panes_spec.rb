# frozen_string_literal: true

require "async"
require "fileutils"
require "json"

# A real `lain up` cockpit whose chat and input panes are forked by the warm spawner of a real
# lain-daemon, beside one that has no daemon and so execs its panes as before. A `lain` and a
# `lain-pane` first on the PATH prove the pane command names both by path, as production must.
RSpec.describe "cockpit panes forked from a warm spawner",
               :core, budget: 240, starvable: "3 cockpit boots, which a loaded box starves" do
  def flags = %w[--provider ollama --model qwen3:4b --seed 1 --temperature 0]

  def patience = 60

  def line(message, done: false)
    body = { "model" => "qwen3:4b", "message" => { "role" => "assistant", "content" => "" }.merge(message),
             "done" => done }
    body.merge!("done_reason" => "stop", "prompt_eval_count" => 5, "eval_count" => 3) if done
    "#{JSON.generate(body)}\n"
  end

  def saying(text) = E2E::Upstream::Reply.new(lines: [line({ "content" => text }, done: true)])

  def holding(text = "held") = E2E::Upstream::Reply.new(lines: saying(text).lines, hold: true)

  def chats(upstream) = upstream.requests.count { |request| request[:path] == "/api/chat" }

  def paths_of(sandbox) = Lain::Paths.new(env: SpecHome.env(sandbox.env))

  before do
    binary = Lain::Daemon::Launch.current(paths: Lain::Paths.new, env: ENV).binary
    absent_binary("lain-daemon not built at #{binary} -- run `bundle exec rake daemon:build`") unless
      File.executable?(binary)
  end

  # The daemon on, and decoys that leave a mark if a pane ever resolves them off its PATH.
  def decoyed(sandbox)
    decoys = sandbox.dir.join("decoys").tap(&:mkpath)
    marks = sandbox.dir.join("decoys-ran").to_s
    %w[lain lain-pane].each do |name|
      decoys.join(name).write("#!/bin/sh\necho \"$0\" >> #{marks}\nexit 97\n")
      decoys.join(name).chmod(0o755)
    end
    env = sandbox.env.except(Lain::Daemon::SWITCH).merge("PATH" => "#{decoys}:#{ENV.fetch("PATH")}")
    sandbox.define_singleton_method(:env) { env }
    marks
  end

  def warm_spawner(sandbox)
    paths = paths_of(sandbox)
    Sync { Lain::Daemon.ensure(paths:, env: sandbox.env).stop }
    wait_until(timeout: patience, reason: "the spawner listening for panes") do
      File.socket?(paths.spawner_socket)
    end
    spawner_of(Sync { LainDaemon.pid_at(paths) })
  end

  def spawner_of(daemon)
    children(daemon).find { |pid| cmdline(pid).last(2) == %w[daemon spawner] } || raise("no spawner under #{daemon}")
  end

  def stat(pid)
    File.read("/proc/#{pid}/stat").split(") ").last.split
  rescue SystemCallError
    nil
  end

  def parent(pid) = stat(pid)&.[](1).to_i

  def children(pid)
    Dir.glob("/proc/[0-9]*/stat").filter_map do |file|
      fields = File.read(file).split(") ").last.split
      file[/\d+/].to_i if fields[1].to_i == pid && fields[0] != "Z"
    rescue SystemCallError
      nil
    end
  end

  def cmdline(pid) = File.read("/proc/#{pid}/cmdline").split("\0")

  def fds(pid)
    Dir.children("/proc/#{pid}/fd").filter_map do |fd|
      File.readlink("/proc/#{pid}/fd/#{fd}")
    rescue SystemCallError
      nil
    end
  end

  def pane_of(cockpit, name)
    tty, pid = cockpit.send(:tmux, "display-message", "-p", "-t", cockpit.send(:pane, name),
                            "\#{pane_tty} \#{pane_pid}").split
    { tty:, pid: pid.to_i }
  end

  # The program on a pane's terminal whose waiter the spawner forked.
  def forked_program(pane, spawner)
    Dir.glob("/proc/[0-9]*/fd/0").filter_map do |link|
      pid = link[%r{/proc/(\d+)/}, 1].to_i
      pid if File.readlink(link) == pane[:tty] && pid != pane[:pid] && parent(parent(pid)) == spawner
    rescue SystemCallError
      nil
    end.first
  end

  def shared_ends(program, spawner)
    (fds(program) & fds(spawner)).grep(/\A(?:socket|pipe):/)
  end

  def rule_widths(cockpit)
    cockpit.capture(:chat, scrollback: true).lines.map(&:rstrip).grep(/\A─+\z/).map(&:size)
  end

  def chat_width(cockpit)
    cockpit.send(:tmux, "display-message", "-p", "-t", cockpit.send(:pane, :chat), "\#{pane_width}").to_i
  end

  def widened(cockpit, before)
    cockpit.send(:tmux, "resize-window", "-t", E2E::Cockpit::SESSION, "-x", (E2E::Cockpit::COLUMNS + 80).to_s)
    wait_until(timeout: patience, reason: "the chat pane wider") { chat_width(cockpit) > before }
  end

  def pong(cockpit)
    cockpit.type("ping")
    wait_until(timeout: patience, reason: "pong in the chat pane") { cockpit.capture(:chat).include?("pong") }
    wait_until(timeout: patience, reason: "you> back in the input pane") { cockpit.prompt_back? }
  end

  def quit_status(cockpit)
    chat = cockpit.send(:pane, :chat)
    cockpit.send(:tmux, "set-option", "-p", "-t", chat, "remain-on-exit", "on")
    cockpit.type("/quit")
    dead = nil
    wait_until(timeout: patience, reason: "the chat pane dead") do
      dead = cockpit.send(:tmux, "display-message", "-p", "-t", chat, "\#{pane_dead} \#{pane_dead_status}")
      dead.start_with?("1 ")
    end
    dead.split.last.to_i
  end

  # The spawner's own waiters and programs end with their panes; none may outlive the cockpit.
  def stopped(cockpit, sandbox, spawner)
    cockpit&.stop
    wait_until(timeout: patience, reason: "the spawner's panes gone") { spawner.nil? || children(spawner).empty? }
  ensure
    LainDaemon.reap(paths_of(sandbox)) if sandbox
  end

  def journey(replies, warm:)
    upstream = E2E::Upstream.start(E2E::Scripted.new(replies))
    sandbox = E2E::Sandbox.create
    marks = decoyed(sandbox)
    spawner = warm_spawner(sandbox) if warm
    cockpit = E2E::Cockpit.start(sandbox, upstream, *flags, boot_seconds: patience)
    yield cockpit, spawner, upstream, marks
  ensure
    stopped(cockpit, sandbox, spawner)
    upstream&.stop
  end

  once(:forked) do
    journey([saying("pong"), holding("after the resize"), holding], warm: true) do |cockpit, spawner, upstream, marks|
      panes = %i[chat input].to_h { |name| [name, pane_of(cockpit, name)] }
      programs = panes.transform_values { |pane| forked_program(pane, spawner) }
      fields = { clients: panes.values.map { |pane| cmdline(pane[:pid]) },
                 shared: programs.values.compact.flat_map { |program| shared_ends(program, spawner) } }
      pong(cockpit)
      cockpit.type("tell me more")
      wait_until(timeout: patience, reason: "the second ask at the stand-in") { chats(upstream) == 2 }
      before = chat_width(cockpit)
      widened(cockpit, before)
      width = chat_width(cockpit)
      upstream.release
      wait_until(timeout: patience, reason: "a rule drawn at the new width") { rule_widths(cockpit).include?(width) }
      rules = rule_widths(cockpit)
      cockpit.type("and more")
      wait_until(timeout: patience, reason: "the third ask at the stand-in") { chats(upstream) == 3 }
      2.times { cockpit.send(:tmux, "send-keys", "-t", cockpit.send(:pane, :chat), "C-c") }
      interrupted = cockpit.session.wait_for("run_interrupted", timeout: patience)
      fields.merge(programs:, widths: [before, width], rules:, interrupted:,
                   marks: File.exist?(marks) ? File.read(marks) : "")
    end
  end

  once(:forked_quit) do
    journey([saying("pong")], warm: true) do |cockpit, spawner, _upstream, marks|
      program = forked_program(pane_of(cockpit, :chat), spawner)
      pong(cockpit)
      { program:, status: quit_status(cockpit), marks: File.exist?(marks) ? File.read(marks) : "" }
    end
  end

  once(:execd) do
    journey([saying("pong")], warm: false) do |cockpit, _spawner, _upstream, marks|
      chat = cmdline(pane_of(cockpit, :chat)[:pid])
      pong(cockpit)
      { chat:, status: quit_status(cockpit), marks: File.exist?(marks) ? File.read(marks) : "" }
    end
  end

  describe "with a warm spawner" do
    it "forks the chat and input panes' programs from the spawner's waiters" do
      expect(forked.fetch(:programs)).to match(chat: an_instance_of(Integer), input: an_instance_of(Integer))
    end

    it "runs the pane client by its absolute path, never a PATH lookup" do
      client = File.join(Lain::Paths::Shipped::GEM_ROOT, "exe", "lain-pane")

      expect(forked.fetch(:clients)).to all(include(client))
      expect(forked.fetch(:marks)).to eq("")
    end

    it "leaves the forked programs none of the spawner's sockets or pipes" do
      expect(forked.fetch(:programs).values.compact).not_to be_empty
      expect(forked.fetch(:shared)).to eq([])
    end

    # Wider than any rule drawn before, so only a rule drawn after the resize can be that long.
    it "redraws the chat at the width it was resized to mid-reply" do
      before, after = forked.fetch(:widths)

      expect(after).to be > before
      expect(forked.fetch(:rules)).to include(after)
    end

    it "stops the reply on Ctrl-C" do
      expect(forked.fetch(:interrupted)).to include("reason" => "interrupted")
    end

    it "closes the pane with status 0 when the chat quits" do
      expect(forked_quit.fetch(:program)).to be_a(Integer)
      expect(forked_quit.fetch(:status)).to eq(0)
      expect(forked_quit.fetch(:marks)).to eq("")
    end
  end

  describe "with no spawner" do
    it "execs exe/lain in the pane, answers, and closes with status 0 on quit" do
      expect(execd.fetch(:chat)).to include(E2E::Cockpit::EXE, "chat")
      expect(execd.fetch(:chat).join(" ")).not_to include("lain-pane")
      expect(execd.fetch(:status)).to eq(0)
      expect(execd.fetch(:marks)).to eq("")
    end
  end
end
