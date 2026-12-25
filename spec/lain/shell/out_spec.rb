# frozen_string_literal: true

require "async"

# Drives real subprocesses, because every property here IS a property of the
# spawn: what the child inherits, what it does not, and what happens when it
# refuses to die. A double would be asserting this file's own beliefs about
# `Process.spawn`, which is the thing under test.
RSpec.describe Lain::Shell::Out do
  describe ".ok?" do
    it "is true for exit status 0" do
      expect(described_class.ok?(Struct.new(:exitstatus).new(0))).to be(true)
    end

    it "is false for a non-zero exit status" do
      expect(described_class.ok?(Struct.new(:exitstatus).new(3))).to be(false)
    end

    it "is false, not a NoMethodError, when a signal killed the child" do
      expect(described_class.ok?(Struct.new(:exitstatus).new(nil))).to be(false)
    end

    it "reads a real run" do
      expect(described_class.ok?(described_class.new("true").run_command)).to be(true)
    end
  end

  describe "the three values a caller reads back" do
    it "captures stdout, stderr and the exit status of a real command" do
      shell = described_class.new("sh", "-c", "printf out; printf err >&2; exit 3").run_command

      expect(shell.stdout).to eq("out")
      expect(shell.stderr).to eq("err")
      expect(shell.exitstatus).to eq(3)
    end

    it "reports a nonzero exit rather than raising, as the seam's callers require" do
      expect { described_class.new("false").run_command }.not_to raise_error
      expect(described_class.new("false").run_command.exitstatus).to eq(1)
    end

    it "answers itself, so `run_command.stdout` chains" do
      shell = described_class.new("true")

      expect(shell.run_command).to be(shell)
    end

    it "reads back exactly what a command with a distinct exit status wrote" do
      shell = described_class.new("sh", "-c", "printf hello; printf oops >&2; exit 7").run_command

      expect([shell.stdout, shell.stderr, shell.exitstatus]).to eq(["hello", "oops", 7])
    end

    # A payload past one CHUNK is where a naive read-then-wait deadlocks: the
    # child blocks writing into a full pipe while the parent blocks on waitpid.
    it "captures output larger than one read, on both streams at once" do
      size = (Lain::Shell::Out::CHUNK * 3) + 17
      shell = described_class.new("sh", "-c", "yes x | head -c #{size}; yes y | head -c #{size} >&2").run_command

      expect(shell.stdout.bytesize).to eq(size)
      expect(shell.stderr.bytesize).to eq(size)
    end

    it "keeps binary output byte-identical to what the child wrote" do
      shell = described_class.new("printf", '\376\377\000\001').run_command

      expect(shell.stdout.bytes).to eq([0xfe, 0xff, 0x00, 0x01])
    end
  end

  describe "the environment the child gets" do
    it "adds a variable to the parent's environment rather than replacing it" do
      shell = described_class.new("sh", "-c", 'printf "$LAIN_OUT_SPEC/$PATH"',
                                  environment: { "LAIN_OUT_SPEC" => "set" }).run_command

      expect(shell.stdout).to eq("set/#{ENV.fetch("PATH")}")
    end

    # The semantics GitEnv::SCRUB is built on: a nil value DELETES.
    it "deletes an inherited variable mapped to nil" do
      with_env("LAIN_OUT_SPEC" => "inherited") do
        shell = described_class.new("sh", "-c", 'printf "[$LAIN_OUT_SPEC]"',
                                    environment: { "LAIN_OUT_SPEC" => nil }).run_command

        expect(shell.stdout).to eq("[]")
      end
    end

    it "scrubs the git context the isolation callers hand it" do
      with_env("GIT_DIR" => "/nowhere/.git") do
        shell = described_class.new("sh", "-c", 'printf "[$GIT_DIR]"',
                                    environment: Lain::GitEnv::SCRUB).run_command

        expect(shell.stdout).to eq("[]")
      end
    end
  end

  describe "no shell ever sees the command" do
    it "runs a one-word command as a program, not as a line to re-split" do
      shell = described_class.new("echo").run_command

      expect(shell.exitstatus).to eq(0)
      expect(shell.stdout).to eq("\n")
    end

    # The wrong neighbour: `Process.spawn(String)` shells out on a metacharacter,
    # so this would have written the file.
    it "looks for a program named with the metacharacters rather than obeying them" do
      in_tmpdir(prefix: "lain-out") do |dir|
        target = File.join(dir, "pwned")

        expect { described_class.new("echo hi > #{target}").run_command }.to raise_error(Errno::ENOENT)
        expect(File.exist?(target)).to be(false)
      end
    end

    it "does not re-split a one-word command holding a space" do
      expect { described_class.new("no such program").run_command }.to raise_error(Errno::ENOENT)
    end

    it "raises Errno::ENOENT for a program that is not there" do
      expect { described_class.new("lain-no-such-binary", "--version").run_command }
        .to raise_error(Errno::ENOENT)
    end
  end

  describe "stdin" do
    # Inheriting lain's stdin would have the child read the human's keystrokes.
    it "hands the child no input, so a reader sees EOF instead of the terminal" do
      shell = described_class.new("cat").run_command

      expect(shell.stdout).to eq("")
      expect(shell.exitstatus).to eq(0)
    end
  end

  describe "a child that outlives its bound" do
    it "raises Timeout rather than waiting" do
      expect { described_class.new("sleep", "30", timeout: 0.2).run_command }
        .to raise_error(described_class::Timeout, /timed out after 0.2s: sleep 30/)
    end

    # A fiber scheduler waits through pidfd_open, which answers a pid already reaped with ESRCH, not ECHILD.
    it "raises Timeout inside a fiber scheduler too" do
      outcome = Async do
        described_class.new("sleep", "30", timeout: 0.2).run_command
      rescue StandardError => e
        e
      end.wait

      expect(outcome).to be_a(described_class::Timeout)
    end

    # An interrupt can land after the child is reaped and before its pid is forgotten, so the cleanup waits on a
    # pid already gone; inside a fiber scheduler that wait answers ESRCH.
    it "answers nil for a child already reaped, inside a fiber scheduler" do
      pid = Process.spawn("true", pgroup: true)
      Process.wait(pid)
      bounded = described_class::Bounded.new(timeout: 5, clock: Lain::RunClock::MONOTONIC, command: ["true"])

      expect(Async { bounded.call({}) { pid } }.wait).to be_nil
    end

    # Asked of the waits made, since the harm, a pid reused by another child before a second wait, cannot be forced.
    it "never waits again on a leader collected while its group was stopped" do
      allow(Process).to receive(:waitpid2).and_call_original

      expect { described_class.new("sleep", "30", timeout: 0.2).run_command }.to raise_error(described_class::Timeout)
      expect(Process).not_to have_received(:waitpid2).with(Integer)
    end

    # The point of `pgroup: true`: a shell that has forked its own child is the
    # normal case, and killing only the shell leaves the sleep running.
    it "kills the command's own descendants, not only the command" do
      in_tmpdir(prefix: "lain-out") do |dir|
        marker = File.join(dir, "pid")
        script = "sh -c 'echo $$ > #{marker}; sleep 30' & wait"

        expect { described_class.new("sh", "-c", script, timeout: 0.5).run_command }
          .to raise_error(described_class::Timeout)

        grandchild = File.read(marker).strip.to_i
        expect(grandchild).to be_positive
        wait_until { !alive?(grandchild) }
        expect(alive?(grandchild)).to be(false)
      end
    end

    it "kills a descendant that ignores TERM, so nothing of the group outlives the timeout" do
      in_tmpdir(prefix: "lain-out") do |dir|
        marker = File.join(dir, "pid")
        script = "sh -c 'trap \"\" TERM; echo $$ > #{marker}; sleep 30' & wait"

        expect { described_class.new("sh", "-c", script, timeout: 0.5).run_command }
          .to raise_error(described_class::Timeout)

        grandchild = Integer(File.read(marker))
        expect(wait_until(reason: "the TERM-ignoring descendant to die") { !alive?(grandchild) }).to be(true)
      end
    end

    it "gives a descendant that handles TERM its grace period to finish" do
      in_tmpdir(prefix: "lain-out") do |dir|
        marker = File.join(dir, "cleaned")
        handler = "sleep 0.5; echo done > #{marker}; exit"
        script = "sh -c 'trap \"#{handler}\" TERM; while :; do sleep 0.1; done' & wait"

        expect { described_class.new("sh", "-c", script, timeout: 0.5).run_command }
          .to raise_error(described_class::Timeout)

        expect(File.exist?(marker)).to be(true)
      end
    end

    # A killed child still has to be REAPED. Without it the raise leaves a
    # zombie per timeout, which a long-lived agent accumulates until it cannot
    # fork at all -- and nothing else here would notice.
    #
    # Asked of the pid the SUBJECT spawned, never of `waitpid(-1)`. The global
    # form answers for every child in the process, so it is not this subject's
    # property at all -- it fails whenever anything ELSE in the suite has a reap
    # still outstanding, an Open3 wait thread {Shell::Pipeline} left pending past
    # its join grace being the one that bit. That can only overlap when the whole
    # suite shares one process, which is the CI shape and not the local one
    # (`spec_workers` is `physical_cores - 1`, and the runner has two), so it read
    # green on every dev box and red in CI. ECHILD is the whole assertion: the
    # child is GONE rather than waiting to be collected.
    it "leaves no zombie behind" do
      spawned = nil
      allow(Process).to receive(:spawn).and_wrap_original do |spawn, *argv, **options|
        spawned = spawn.call(*argv, **options)
      end

      expect { described_class.new("sleep", "30", timeout: 0.2).run_command }
        .to raise_error(described_class::Timeout)

      expect(spawned).to be_positive
      expect { Process.waitpid(spawned, Process::WNOHANG) }.to raise_error(Errno::ECHILD)
    end

    # The bound is measured against the injected clock, which is what lets an
    # example assert a 10s timeout without waiting 10s -- and what keeps the
    # monotonic primitive named once in lib/, in {Lain::RunClock::MONOTONIC}.
    it "measures its bound against the clock it was given, not the wall" do
      elapsed = 0.0
      jumping = -> { elapsed += 50.0 }

      expect { described_class.new("sleep", "30", timeout: 10, clock: jumping).run_command }
        .to raise_error(described_class::Timeout, /timed out after 10s/)
    end

    it "runs to completion when the child finishes inside its bound" do
      expect(described_class.new("sleep", "0.01", timeout: 30).run_command.exitstatus).to eq(0)
    end
  end

  # A killed thread runs ensure blocks and no rescue, so the Timeout path alone
  # would leave the child running and then a zombie nobody reaps.
  describe "a run that finished" do
    def kill_quietly(pid)
      Process.kill("KILL", pid) if pid&.positive?
    rescue Errno::ESRCH
      nil
    end

    # A finished run signals nothing: the group it would kill can hold a
    # process the command deliberately left running.
    it "leaves alone what a finished command left running in its group" do
      shell = described_class.new("sh", "-c", "sleep 5 >/dev/null 2>&1 & echo $!").run_command
      background = shell.stdout.to_i
      sleep 0.1 # a stray TERM sent as the run ended has landed by now

      # The state, not `Process.kill(0)`, which also answers for a zombie.
      expect(File.read("/proc/#{background}/stat")[/\) (\S)/, 1]).to eq("S")
    ensure
      kill_quietly(background)
    end
  end

  describe "a run interrupted while the child is still running" do
    it "kills and reaps the child, leaving neither a live process nor a zombie" do
      spawned = Queue.new
      allow(Process).to receive(:spawn).and_wrap_original do |spawn, *argv, **options|
        spawn.call(*argv, **options).tap { spawned << _1 }
      end

      runner = Thread.new { described_class.new("sleep", "30").run_command }
      pid = spawned.pop
      runner.kill.join

      expect { Process.waitpid(pid, Process::WNOHANG) }.to raise_error(Errno::ECHILD)
    end

    # The pause widens the moment between the child existing and the run
    # holding its pid, where a kill once left the child running.
    it "kills and reaps a child whose run was interrupted as it was spawned" do
      spawned = Queue.new
      allow(Process).to receive(:spawn).and_wrap_original do |spawn, *argv, **options|
        spawn.call(*argv, **options).tap do |pid|
          spawned << pid
          sleep 0.3
        end
      end

      runner = Thread.new { described_class.new("sleep", "30").run_command }
      pid = spawned.pop
      runner.kill.join

      expect { Process.waitpid(pid, Process::WNOHANG) }.to raise_error(Errno::ECHILD)
    end
  end

  describe "on_spawn" do
    it "hands the callback the pid of the group leader, once, while the child still runs" do
      seen = []
      described_class.new("sh", "-c", "sleep 0.2").run_command(on_spawn: lambda { |pid|
        seen << [pid, Process.getpgid(pid)]
      })

      expect(seen.size).to eq(1)
      expect(seen.first.first).to eq(seen.first.last)
    end

    it "still waits for the command and answers itself" do
      shell = described_class.new("sh", "-c", "printf out; exit 2")

      expect(shell.run_command(on_spawn: ->(_pid) {})).to be(shell)
      expect([shell.stdout, shell.exitstatus]).to eq(["out", 2])
    end
  end

  describe "a child killed by a signal" do
    it "reports a nil exit status" do
      expect(described_class.new("sh", "-c", "kill -TERM $$").run_command.exitstatus).to be_nil
    end
  end

  describe "the directory the child runs in" do
    it "runs the child in the directory named" do
      in_tmpdir(prefix: "lain-out") do |dir|
        shell = described_class.new("pwd", cwd: dir).run_command

        expect(shell.stdout.chomp).to eq(File.realpath(dir))
      end
    end
  end

  describe "input on stdin" do
    # A pipe on stdin changes what some tools do: rg searches the pipe instead
    # of the directory. So without input the child gets /dev/null, not a pipe.
    it "gives the child /dev/null rather than a pipe when no input is given" do
      shell = described_class.new("sh", "-c", "if test -p /dev/stdin; then echo pipe; else echo other; fi").run_command

      expect(shell.stdout).to eq("other\n")
    end

    it "rejects input that is not a String rather than converting it" do
      expect { described_class.new("cat", input: 42) }.to raise_error(TypeError)
    end

    # A runner that writes all input before reading deadlocks once the input
    # outgrows what the stdin pipe, the stdout pipe and cat's own buffer absorb
    # together; 200KB fits in them, 1MB does not. The outer bound is there
    # because such a runner blocks in write(2), where Out's own timeout never runs.
    it "feeds input larger than the pipes can hold and reads it back without deadlocking" do
      input = Random.new(26).bytes(1024 * 1024)
      shell = Timeout.timeout(10) { described_class.new("cat", input:, timeout: 30).run_command }

      expect(shell.stdout.b).to eq(input.b)
      expect(shell.exitstatus).to eq(0)
    end

    it "reads back what the child made of its input" do
      shell = described_class.new("sh", "-c", "tr a-z A-Z; exit 5", input: "hello\n").run_command

      expect([shell.stdout, shell.exitstatus]).to eq(["HELLO\n", 5])
    end

    it "reports the exit status of a child that exits without reading its input" do
      shell = described_class.new("sh", "-c", "exit 4", input: "x" * (200 * 1024), timeout: 30).run_command

      expect(shell.exitstatus).to eq(4)
    end
  end

  describe "how the child is started" do
    def forks_during
      count = 0
      allow(Process).to receive(:_fork).and_wrap_original do |original|
        count += 1
        original.call
      end
      yield
      count
    end

    # The hook is only evidence if it sees a fork when one happens. Its limit:
    # it counts Ruby-level forks, so a fallback from vfork to fork(2) inside
    # Process.spawn's C code would not show here.
    it "has a fork counter that sees a fork" do
      expect(forks_during { Process.wait(fork { exit!(0) }) }).to eq(1)
    end

    it "never forks the parent, with a directory and input given" do
      in_tmpdir(prefix: "lain-out") do |dir|
        expect(forks_during { described_class.new("cat", cwd: dir, input: "hi").run_command }).to eq(0)
      end
    end
  end

  describe "options it does not implement" do
    it "refuses a keyword it lacks rather than ignoring it" do
      expect { described_class.new("true", user: "root") }.to raise_error(ArgumentError)
    end
  end

  def alive?(pid)
    Process.kill(0, pid)
    true
  rescue Errno::ESRCH, Errno::EPERM
    false
  end
end
