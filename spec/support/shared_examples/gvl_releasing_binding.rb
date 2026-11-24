# frozen_string_literal: true

# What a binding owes once its call runs with the lock between threads released. Restart
# bounding, slot overflow, raise propagation and wakeup handling live in the one loop under
# ext/lain/src/nogvl, so a binding is held to them here only as far as its own call reaches
# that loop; what its answer should be stays in its own spec.
#
# The including group provides, as lets:
#   work        a lambda making a releasing call, long enough to interrupt (about 0.1 s or more)
#   complete    a lambda saying whether a value is the whole answer of `work`
# and may override:
#   crowd_work / crowd_complete  a cheaper releasing call, for the 80 at once
#   settle (how long a call runs before it is interrupted; a share of one_call, 1 measured
#   call of `work`, by default)
RSpec.shared_examples "a GVL-releasing binding" do
  let(:crowd_work) { work }
  let(:crowd_complete) { complete }
  # A share of one whole call, so a faster or slower machine scales the settle with the work.
  # It only places the interrupt mid-call; no assertion is timed against it.
  let(:one_call) do
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    work.call
    Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
  end
  let(:settle) { 0.15 * one_call }

  # `work` is read before the thread starts, so building its input never lands inside the call.
  # The worker reports on `events` only when an interrupt reaches it instead of the call returning.
  def working
    job = work
    @begun = Queue.new
    Thread.new do
      Thread.current.report_on_exception = false
      run_call(job)
    end
  end

  def run_call(job)
    @begun << true
    returned = false
    answer = job.call
    returned = true
    answer
  ensure
    @events << :interrupted unless returned
  end

  # A second call of the same work starts a settle earlier and reports :returned on `events` when it
  # comes back on its own, so the order of the two reports says where the interrupt landed: before
  # the call's natural end if the binding can be interrupted mid-call, after it if the interrupt
  # waited for the return. Ordering events needs no clock. A call holding the lock keeps this
  # thread's sleep from ending until the call is over, which the be_alive guard catches.
  def interrupted_after_settling
    pause = settle
    @events = Queue.new
    start_shadow
    sleep pause
    worker = working
    @begun.pop
    sleep pause
    expect(worker).to be_alive
    yield worker
  ensure
    @shadow&.join
  end

  def start_shadow
    job = work
    began = Queue.new
    @shadow = Thread.new do
      began << true
      job.call
      @events << :returned
    end
    began.pop
  end

  # Counts from a Ruby thread while 1 call runs. The worker reads the count as the call starts and
  # as it returns, so the count can only move in between if another thread ran during the call.
  it "lets another Ruby thread run during the call" do
    job = work
    ticks = 0
    counter = Thread.new do
      loop do
        ticks += 1
        sleep 0.001
      end
    end
    before = after = nil
    worker = Thread.new do
      before = ticks
      answer = job.call
      after = ticks
      answer
    end

    expect(worker.value).to satisfy("be the whole answer", &complete)
    expect(after - before).to be > 1
  ensure
    counter&.kill&.join
  end

  it "is killed before an uninterrupted call of the same work returns" do
    interrupted_after_settling { |worker| worker.kill.join }

    expect(@events.pop).to eq(:interrupted)
  end

  it "raises the interrupt's error before an uninterrupted call of the same work returns" do
    failure = nil
    interrupted_after_settling do |worker|
      worker.raise(IOError, "stopped")
      failure = begin
        worker.value
      rescue IOError => e
        e
      end
    end

    expect(failure).to have_attributes(class: IOError, message: "stopped")
    expect(@events.pop).to eq(:interrupted)
  end

  it "answers the whole call when an interrupt that raises nothing lands mid-call" do
    answer = nil
    interrupted_after_settling do |worker|
      worker.wakeup
      answer = worker.value
    end

    expect(answer).to satisfy("be the whole answer", &complete)
  end

  it "still finishes under a stream of interrupts that raise nothing, since its restarts are bounded" do
    worker = working
    waker = Thread.new do
      while worker.alive?
        sleep 0.001
        worker.wakeup
      end
    rescue ThreadError
      nil
    end

    expect(worker.join(30)).to eq(worker)
    expect(worker.value).to satisfy("be the whole answer", &complete)
  ensure
    waker&.kill&.join
  end

  it "answers every call when more run at once than it has slots for" do
    job = crowd_work
    answers = Array.new(80) { Thread.new { job.call } }.map(&:value)

    expect(answers.uniq.size).to eq(1)
    expect(answers.first).to satisfy("be the whole crowd answer", &crowd_complete)
  end
end
