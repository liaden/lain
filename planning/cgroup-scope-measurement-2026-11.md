# Suite under a cgroup scope: 2 rounds of 5 interleaved runs, 2026-12-07

## Round 1 (output not kept)

Command: `nice -n 19 bin/suite-redrate --card sfb-T63 --base sfb-T63-base --rounds 5`, 12 workers.
The card tree runs `rake pspec` inside one `systemd-run --user --scope` under `lain.slice`.
The base tree is the same commit with the Rakefile's `scoped_to_suite_slice` line commented out.
Each run is padded with a random-length env variable, and `bin/box-state --guard` gated each start.

## Result

| tree | runs | runs with a failure | examples per run | median wall |
|---|---|---|---|---|
| card (scoped) | 5 | 0 | 46824 | 197.4s |
| base (unscoped) | 5 | 5 | 46824 | 193.5s |

The example count is 46824 in all 10 runs, so no worker died.

Failing examples in the base tree, 5 of 5 runs each:

- `./spec/rakefile_spec.rb # Rakefile sizes the cap by the worker count`
- `./spec/rakefile_spec.rb # Rakefile runs the parallel command inside one lain.slice scope sized for its workers, lock still held`

These two are the control itself: they assert the Rakefile calls the scope, and the base tree has that line
commented out. They say nothing about load. Apart from them, neither tree had a failure.

## Limits and settings

- MemoryMax: `2048 + 768 * 12` = 11264M (`suite_memory_max` in the Rakefile at 12 workers).
- CPUWeight: none. The Rakefile builds `Lain::Limits::Scope` with `memory_max:` only.

## Did STARVED reds drop? (round 1)

Not measured, and I won't claim it. A starved example ends as pending with a STARVED line, never red, and
`bin/suite-redrate` does not keep the rspec output, so the STARVED count per tree is unknown.
What the runs do show: no red in either tree beyond the control artifact, so there was no red for the scope to remove.
The scope cost about 2% of wall (197.4s vs 193.5s), within what 5 runs can separate from noise.
To count STARVED, rerun with the runner output kept per run.

## Conditions

The guard passed at the first start (load 3.94, above the card's "under 2"; guard said quiet). Load read 11 to 12
during the suite, which is the suite itself.

## Round 2 (output kept per run)

Same command, with `SUITE_REDRATE_RUN` pointed at a wrapper that tees each run's full output to its own log, and
`SUITE_REDRATE_GUARD` at a script that waits for a 1-minute load under 2 plus `bin/box-state --guard`.
Every run started with 1-minute load between 1.36 and 1.85. The 5-minute load at start was 5.9 to 7.7, because
the previous suite run had just ended; the 1-minute figure is the one the card asks for.

| tree | runs | runs with a failure | examples per run | median wall | STARVED lines | pending examples |
|---|---|---|---|---|---|---|
| card (scoped) | 5 | 0 | 46824 | 194.9s | 0 in every run | 18 in every run |
| base (unscoped) | 5 | 5 | 46824 | 193.7s | 0 in every run | 18 in every run |

Start load (1-minute), in run order:

- card: 1.72, 1.85, 1.56, 1.85, 1.68
- base: 1.36, 1.53, 1.58, 1.79, 1.46

The base tree's 2 `rakefile_spec.rb` failures, in all 5 runs, are the control's own artifact: those examples
assert the Rakefile wraps the run in the scope, and the base tree has that line commented out. They are not load.

## Conclusion

STARVED reds did not drop under the scope, because there were none to drop: no STARVED line in any of the 10
round 2 runs, and no red in either tree apart from the control artifact. The 18 pending examples are the same in every run of both
trees, so they are not starvation. The scope costs about 1 to 2 percent of wall in both rounds (197.4 vs 193.5s,
194.9 vs 193.7s), within noise at 5 runs. The scope is safe to keep; this measurement shows no benefit from it on
a quiet box. Whether it helps under desktop load is untested here. Logs are in `$HOME/tmp/lain/sfb-T63/logs/`.
