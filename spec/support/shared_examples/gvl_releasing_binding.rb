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
RSpec.shared_examples "a GVL-releasing binding" do
  let(:crowd_work) { work }
  let(:crowd_complete) { complete }

  # Ticks from a Ruby thread stand in for progress. Every comparison below is between 2 counts
  # taken in the same run, so no duration is sampled or bounded and a loaded box stretches both sides.
  before do
    @ticks = 0
    @counter = Thread.new do
      loop do
        @ticks += 1
        sleep 0.001
      end
    end
  end

  after { @counter.kill.join }

  # `work` is read before the thread starts, so building its input never lands inside the call.
  # The worker records the tick it was interrupted at, and nothing when the call returns on its own.
  def working
    job = work
    @begun = Queue.new
    @interrupted_at = nil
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
    @interrupted_at = @ticks unless returned
  end

  # Waits until another thread has ticked a few times since the worker began, and says whether the
  # call is still running by then. A call holding the lock never allows the ticks, and a starved
  # main thread can resume after a call that released it has already returned.
  def in_the_call?(worker)
    @begun.pop
    target = @ticks + 3
    sleep 0.001 until @ticks >= target || !worker.alive?
    worker.alive?
  end

  # A trial where the call was already over when this thread got to interrupt it proves nothing, so
  # it is run again; a binding that holds the lock is over every time and fails on the last try.
  def trial_in_the_call(attempts = 3)
    shadow = start_shadow
    worker = working
    over = !in_the_call?(worker)
    finish(shadow, worker) if over
    return trial_in_the_call(attempts - 1) if over && attempts > 1

    expect(worker).to be_alive, "the call was over before another thread ticked 3 times: the binding " \
                                "holds the lock, or its work is faster than 3 ticks, or the box is starved"
    [shadow, worker]
  end

  # The worker can also finish between the trial's check and the wakeup.
  def wakened_in_the_call(attempts = 3)
    shadow, worker = trial_in_the_call
    worker.wakeup
    [shadow, worker]
  rescue ThreadError
    finish(shadow, worker)
    raise if attempts == 1

    wakened_in_the_call(attempts - 1)
  end

  def finish(*threads)
    threads.compact.each do |thread|
      thread.join
    rescue StandardError
      nil
    end
  end

  # An uninterrupted call of the same work runs beside the worker from the same start, and its span
  # in ticks is the whole call under the same load. The share of that span gone when the interrupt
  # took effect is near 0 for a call stopped mid-way and near 1 for one that waited for its own
  # return, so the answer sits far from the 0.5 line either way. A trial whose call ended before
  # the interrupt landed, or whose counter was starved, is void and run again.
  def share_of_call_run_before_interrupt(attempts = 3, &interrupt)
    shadow, worker = trial_in_the_call
    yield(worker)
    first, last = shadow.value
    void = too_few_ticks?(first, last) || @interrupted_at.nil?
    return share_of_call_run_before_interrupt(attempts - 1, &interrupt) if void && attempts > 1

    expect(last - first).to be >= resolvable_span, "the counter thread was starved over the whole call"
    expect(@interrupted_at).not_to be_nil
    (@interrupted_at - first).fdiv(last - first)
  ensure
    finish(shadow, worker)
  end

  # Fewer ticks than this over a whole call cannot place an interrupt within a tenth of it, so a
  # starved counter thread makes the trial void rather than the binding wrong.
  def resolvable_span = 10

  def too_few_ticks?(first, last) = last - first < resolvable_span

  def start_shadow
    job = work
    began = Queue.new
    shadow = Thread.new do
      first = @ticks
      began << true
      job.call
      [first, @ticks]
    end
    began.pop
    shadow
  end

  # The worker reads the count as the call starts and as it returns, so the count can only move in
  # between if another thread ran during the call.
  it "lets another Ruby thread run during the call" do
    job = work
    before = after = nil
    worker = Thread.new do
      before = @ticks
      answer = job.call
      after = @ticks
      answer
    end

    expect(worker.value).to satisfy("be the whole answer", &complete)
    expect(after - before).to be > 1
  end

  it "is killed in the first half of the span an uninterrupted call takes" do
    share = share_of_call_run_before_interrupt { |worker| worker.kill.join }

    expect(share).to be < 0.5
  end

  it "raises the interrupt's error in the first half of the span an uninterrupted call takes" do
    failure = nil
    share = share_of_call_run_before_interrupt do |worker|
      worker.raise(IOError, "stopped")
      failure = begin
        worker.value
      rescue IOError => e
        e
      end
    end

    expect(failure).to have_attributes(class: IOError, message: "stopped")
    expect(share).to be < 0.5
  end

  it "answers the whole call when an interrupt that raises nothing lands mid-call" do
    shadow, worker = wakened_in_the_call

    expect(worker.value).to satisfy("be the whole answer", &complete)
  ensure
    finish(shadow, worker)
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
