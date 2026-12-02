# frozen_string_literal: true

RSpec.describe Lain::LlamaRdna::Runner do
  subject(:runner) { described_class.new }

  it "captures stdout, stderr and the exit status of a command" do
    out = runner.capture(["sh", "-c", "echo hello; echo oops >&2; exit 3"])

    expect([out.stdout, out.stderr, out.exitstatus]).to eq(["hello\n", "oops\n", 3])
  end

  it "never gives a command to a shell" do
    expect(runner.capture(["echo", "a; echo b"]).stdout).to eq("a; echo b\n")
  end

  it "reads no more than the limit from a command that writes without end, and reaps it" do
    out = runner.capture(["sh", "-c", "yes x"], limit: 100)

    expect(out.stdout.bytesize).to eq(100)
    expect(out.exitstatus).not_to eq(0)
  end

  it "kills a command that outlives its bound" do
    expect { runner.capture(%w[sleep 30], timeout: 0.2) }.to raise_error(Lain::Shell::Out::Timeout, /sleep 30/)
  end

  it "gives a command that reads its input an empty one, so it does not wait for the terminal" do
    expect(runner.capture(%w[cat], timeout: 5).stdout).to eq("")
  end

  it "kills a command that closed its output and went on running, once the grace is up" do
    out = described_class.new(grace: 0.1).capture(["sh", "-c", "exec 1>&- 2>&-; exec sleep 30"], timeout: 5)

    expect(out.exitstatus).to be_nil
  end

  it "raises for a program that is not there" do
    expect { runner.capture(["lain-no-such-program"]) }.to raise_error(Errno::ENOENT)
  end

  describe "a command that never exits" do
    let(:pidfile) { File.join(Dir.mktmpdir("llama-rdna-runner"), "pid") }
    let(:argv) { ["sh", "-c", "echo $$ > #{pidfile}; exec sleep 60"] }

    after do
      Process.kill("KILL", Integer(File.read(pidfile))) if File.size?(pidfile)
    rescue Errno::ESRCH
      nil
    ensure
      FileUtils.remove_entry(File.dirname(pidfile))
    end

    def child_pid = Integer(File.read(pidfile))

    def await_child
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
      Thread.pass until File.size?(pidfile) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      child_pid
    end

    def gone?(pid)
      Process.kill(0, pid)
      false
    rescue Errno::ESRCH
      true
    end

    it "is killed, not waited for, when it outlives its bound" do
      expect { runner.capture(argv, timeout: 1.5) }.to raise_error(Lain::Shell::Out::Timeout)

      expect(gone?(child_pid)).to be(true)
    end

    it "is killed, not waited for, when an exception reaches the capture while it waits" do
      worker = Thread.new { runner.capture(argv, timeout: 30) }
      worker.report_on_exception = false
      pid = await_child
      worker.raise(SignalException, "TERM")

      expect { worker.join }.to raise_error(SignalException)
      expect(gone?(pid)).to be(true)
    end
  end

  it "does not mind killing a command that is already gone" do
    pid = Process.spawn("true")
    Process.wait(pid)
    waiter = Struct.new(:pid) { def join = nil }.new(pid)

    expect { runner.send(:kill, waiter) }.not_to raise_error
  end

  describe "Result#success?" do
    it "is true for exit status 0 only, so a command killed by a signal is a failure" do
      result = described_class::Result

      expect([0, 3, nil].map { |status| result.new("", "", status).success? }).to eq([true, false, false])
    end
  end
end
