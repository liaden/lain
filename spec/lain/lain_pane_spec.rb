# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "pty"
require "rbconfig"
require "socket"
require "tmpdir"
require "timeout"

RSpec.describe "exe/lain-pane", :seam do
  let(:client) { File.expand_path("../../exe/lain-pane", __dir__) }
  let(:patience) { 30 }

  around do |example|
    Dir.mktmpdir("pane") do |dir|
      @dir = dir
      @pids = []
      example.run
    ensure
      @pids.each { |pid| stopped(pid) }
    end
  end

  def stopped(pid)
    Process.kill(:KILL, pid)
    Process.wait(pid)
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  end

  def sock = File.join(@dir, "s.sock")

  def env = { "RUBYOPT" => nil, "RUBYLIB" => nil }

  # A stand-in spawner that takes the request and its terminal, then answers as told.
  def answering(*lines)
    server = UNIXServer.new(sock)
    Thread.new do
      conn = server.accept
      nil until conn.recvmsg(4096, scm_rights: true).drop(3).any?
      lines.each { |line| conn.write("#{line}\n") }
      conn.close
    end
  end

  # A fake spawner that takes the request and terminal, then runs the block on the connection.
  def serving
    server = UNIXServer.new(sock)
    Thread.new do
      conn = server.accept
      nil until conn.recvmsg(4096, scm_rights: true).drop(3).any?
      yield conn
    end
  end

  # lain-pane as a pane's session leader; returns what the fallback printed and its status.
  def drained(reader)
    reader.read_nonblock(65_536)
  rescue Errno::EIO, IO::EAGAINWaitReadable, EOFError
    ""
  end

  def in_pty(*fallback)
    reader, _writer, pid = PTY.spawn(env, RbConfig.ruby, client, sock, "--", *fallback)
    status = Timeout.timeout(patience) { Process.wait2(pid).last }
    out = drained(reader)
    [out, status.exitstatus]
  end

  it "keeps a controlling terminal for the fallback after giving it up" do
    serving { |conn| conn.write("{\"error\":\"no\"}\n") }
    code = 'puts((File.open("/dev/tty") { true } rescue false))'
    out, = in_pty(RbConfig.ruby, "-e", code)

    expect(out.strip).to eq("true")
  end

  it "execs the fallback with SIGHUP no longer ignored" do
    serving { |conn| conn.write("{\"error\":\"no\"}\n") }
    code = 'puts File.read("/proc/self/status")[/SigIgn:\s*(\h+)/, 1].hex.anybits?(1)'
    out, = in_pty(RbConfig.ruby, "-e", code)

    expect(out.strip).to eq("false")
  end

  it "runs the fallback when no pid comes within the wait" do
    hung_up = Queue.new
    # The spawner never answers and never closes; only the client giving up ends this read.
    serving do |conn|
      conn.read
      hung_up << true
    end
    out, = in_pty("echo", "fallback")

    expect([out.strip, hung_up.pop(timeout: patience)]).to eq(["fallback", true])
  end

  it "does not fall back once the program has started and the connection breaks" do
    serving { |conn| conn.write("{\"pid\":1}\n") && conn.close }
    out, status = in_pty("echo", "fallback")

    expect([out.strip, status]).to eq(["", 255])
  end

  it "does not fall back once the program has started and the status line is garbage" do
    serving { |conn| conn.write("{\"pid\":1}\nnot json\n") && conn.close }
    out, status = in_pty("echo", "fallback")

    expect([out.strip, status]).to eq(["", 255])
  end

  it "runs the fallback when no spawner listens" do
    out, status = Open3.capture2(env, RbConfig.ruby, client, sock, "--", "echo", "fallback")

    expect([out, status.exitstatus]).to eq(["fallback\n", 0])
  end

  it "runs the fallback when the spawner answers stale" do
    answering('{"stale":true}')
    out, = Open3.capture2(env, RbConfig.ruby, client, sock, "--", "echo", "fallback")

    expect(out).to eq("fallback\n")
  end

  it "runs the fallback when the spawner answers an error" do
    answering('{"error":"no"}')
    out, = Open3.capture2(env, RbConfig.ruby, client, sock, "--", "echo", "fallback")

    expect(out).to eq("fallback\n")
  end

  it "loads no file of lain" do
    answering('{"pid":1}', '{"pid":1,"status":0}')
    probe = "at_exit { puts $LOADED_FEATURES.grep(%r{/lib/lain}) }; load ARGV.shift"
    out, = Open3.capture2(env, RbConfig.ruby, "-e", probe, client, sock, "--", "echo", "x")

    expect(out).to eq("")
  end

  # An install whose exe/lain, run by exec, says so; forked, the spawner's starter runs instead.
  def install(name)
    File.join(@dir, name).tap do |root|
      FileUtils.mkdir_p(File.join(root, "lib"))
      FileUtils.mkdir_p(File.join(root, "exe"))
      File.write(File.join(root, "exe", "lain"), "#!/bin/sh\necho fallback \"$@\"\n")
      File.chmod(0o755, File.join(root, "exe", "lain"))
    end
  end

  def lain_of(root) = File.join(root, "exe", "lain")

  # A real spawner forked from this process, serving panes for `root`; returns its pid and the daemon's end.
  def real_spawner(root, starter, setup: -> {})
    ours, theirs = UNIXSocket.pair
    listener = Lain::Daemon::Spawner::PaneListener.listen(sock)
    @pids << fork do
      ours.close
      $stderr.reopen(spawner_log, "a")
      setup.call
      Lain::Daemon::Spawner.new(socket: theirs, starter:, root:, pane_listener: listener).call
    rescue StandardError => e
      warn e.full_message
    ensure
      exit!(0)
    end
    theirs.close
    listener.forget
    [@pids.last, ours]
  end

  def spawner_log = File.join(@dir, "spawner.err")

  # A reset says only that the spawner end closed; this says why, so a red under load explains itself.
  def run_answered_by(conn, spawner, pane_status)
    conn.puts(run_request([]))
    2.times { answered(conn) }
  rescue SystemCallError, IOError => e
    ended = Process.wait2(spawner, Process::WNOHANG)&.last
    raise "#{e.class}: #{e.message}; spawner #{ended ? ended.inspect : "still running"}; " \
          "pane client #{pane_status.inspect}; spawner stderr: #{spawner_said.inspect}"
  end

  def spawner_said = File.exist?(spawner_log) ? File.read(spawner_log) : "nothing written"

  def run_request(argv)
    JSON.generate("argv" => argv, "env" => { "PATH" => ENV.fetch("PATH") }, "cwd" => @dir,
                  "log" => File.join(@dir, "run.log"))
  end

  def answered(conn)
    raise "no answer came" unless conn.wait_readable(patience)

    JSON.parse(conn.gets)
  end

  # Children of `pid` still running; a zombie has ended.
  def live_children(pid)
    Dir.glob("/proc/[0-9]*/stat").filter_map do |file|
      fields = File.read(file).split(") ").last.split
      file[/\d+/].to_i if fields[1].to_i == pid && fields[0] != "Z"
    rescue SystemCallError
      nil
    end
  end

  it "exits with the status the spawner relays, under a pty, from a real spawner" do
    skip "this host cannot fork" unless Process.respond_to?(:fork)
    root = install("ours")
    real_spawner(root, ->(argv) { exit(argv.first.to_i) })

    reader, _writer, pid = PTY.spawn(env, RbConfig.ruby, client, sock, "--", lain_of(root), "3")
    status = Timeout.timeout(patience) { Process.wait2(pid).last }
    out = drained(reader)
    reader.close

    expect([status.exitstatus, out]).to eq([3, ""])
  end

  it "runs its own fallback when the spawner serves another install" do
    skip "this host cannot fork" unless Process.respond_to?(:fork)
    real_spawner(install("theirs"), ->(_argv) { exit 3 })

    out, status = in_pty(lain_of(install("ours")), "x")

    expect([out.strip, status]).to eq(["fallback x", 0])
  end

  it "names its program and its Ruby in the request" do
    asked = Queue.new
    server = UNIXServer.new(sock)
    Thread.new do
      conn = server.accept
      said = +""
      said << conn.recvmsg(4096, scm_rights: true).first until said.include?("\n")
      asked << JSON.parse(said.lines.first)
      conn.write("{\"stale\":true}\n")
      conn.close
    end

    in_pty("echo", "x")

    expect(asked.pop.slice("argv", "program", "ruby", "ruby_version"))
      .to eq("argv" => ["x"], "program" => "echo", "ruby" => RbConfig.ruby,
             "ruby_version" => "#{RUBY_VERSION} #{RUBY_REVISION}")
  end

  it "acknowledges the pid before it waits on the status" do
    serving do |conn|
      conn.write("{\"pid\":1}\n")
      acked = conn.wait_readable(patience) && conn.gets
      conn.write("{\"pid\":1,\"status\":#{acked ? 7 : 9}}\n")
      conn.close
    end

    _, status = in_pty("echo", "fallback")

    expect(status).to eq(7)
  end

  it "starts no program when the spawner answers only after the wait ran out, so only the fallback runs" do
    skip "this host cannot fork" unless Process.respond_to?(:fork)
    root = install("ours")
    ran = File.join(@dir, "ran")
    worker = Process.pid
    # A CONT handler another spec left in this worker, which the spawner's fork inherits; so the
    # spawner is held on a latch, never by STOP and CONT.
    left_behind = Signal.trap("CONT") { exit unless Process.pid == worker }
    held, release = IO.pipe
    # A program that outlives a hang-up, as a chat that closes gracefully does, so only never starting it holds.
    setup = lambda do
      Signal.trap("HUP", "IGNORE")
      held.read(1)
    end
    spawner, daemon = real_spawner(root, ->(argv) { File.write(ran, "") if argv == ["x"] }, setup:)
    held.close

    reader, _writer, pid = PTY.spawn(env, RbConfig.ruby, client, sock, "--", lain_of(root), "x")
    status = Timeout.timeout(patience) { Process.wait2(pid).last }
    out = drained(reader)
    release.write(".")
    2.times do
      run_answered_by(daemon, spawner, status)
    end
    Timeout.timeout(patience) { sleep 0.01 until live_children(spawner).empty? }
    reader.close

    expect([out.strip, status.exitstatus, File.exist?(ran)]).to eq(["fallback x", 0, false])
  ensure
    Signal.trap("CONT", left_behind) if left_behind
    release&.close
  end
end
