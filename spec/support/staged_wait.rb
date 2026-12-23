# frozen_string_literal: true

# Waits on a forked child or a PTY, for a spec whose example sits under the 30s watchdog. Every wait is
# named and every wait shares one budget below that watchdog, so a slow child fails at the stage it
# was in, with that stage's evidence, instead of as a STUCK at whichever wait happened to be running.
module StagedWait
  class Stalled < StandardError; end

  # Below SpecWatchdog::BUDGET, so the wait's own message always lands first.
  EXAMPLE = 24

  class Budget
    # @param total [Numeric] seconds every wait of one example shares
    # @param evidence [#call] what a failure shows beside the stage name
    def initialize(total: EXAMPLE, evidence: -> {})
      @ends = now + total
      @evidence = evidence
    end

    # The first answer the block gives that is not nil, or Stalled at the earlier of `within` and the budget.
    # With no stage, the wait is named by the source text of its block.
    def settle(stage = nil, within: 20, &block)
      deadline = [now + within, @ends].min
      answer = Enumerator.produce { sleep(0.02) && yield }
                         .find { |value| !value.nil? || now > deadline }
      answer.nil? ? stalled(stage || name_of(block), within) : answer
    end

    # What the block reads once two reads a `step` apart agree.
    def hold(stage = nil, step: 0.2, within: 20, &block)
      deadline = [now + within, @ends].min
      samples = Enumerator.produce(yield) do
        sleep(step)
        yield
      end
      held = samples.each_cons(2).find { |was, current| was == current || now > deadline }
      held && held.first == held.last ? held.last : stalled(stage || name_of(block), within)
    end

    # A queue's next item under the same budget.
    def take(stage, queue, within: 10)
      queue.pop(timeout: (@ends - now).clamp(0, within)) || stalled(stage, within)
    end

    # The source text of the block's first line: a wait nobody named is still named by what it waits on.
    def name_of(block)
      file, line = block.source_location
      File.readlines(file)[line - 1].strip
    end

    private

    def stalled(stage, within)
      raise Stalled, "#{stage.inspect} not reached within #{within}s (#{[@ends - now, 0].max.round(1)}s of the " \
                     "example's budget left)\n#{@evidence.call}"
    end

    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
