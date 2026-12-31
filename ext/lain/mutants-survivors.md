# Mutation sweep: survivors and timeouts

`bundle exec rake rust:mutants` changes the Rust 1 small edit at a time and lists each edit that no
`cargo test` caught. It is run by hand; nothing gates on it. A missed mutant that is not explained
below is a test to write.

The sweep of 2026-12-31 made 524 mutants over 11 files: 406 caught, 4 timed out, 108 did not
compile, 6 missed. The `ffi` modules are left out: they are compiled only into the Ruby extension, so
`cargo test` never builds them and the Ruby specs are what hold them.

| File | Caught | Timeout | Unviable | Missed |
|---|---|---|---|---|
| `canonical.rs` | 20 | 1 | 3 | 0 |
| `event.rs` | 27 | 0 | 14 | 0 |
| `digest.rs` | 8 | 1 | 1 | 0 |
| `dag.rs` | 36 | 0 | 16 | 0 |
| `graph.rs` | 14 | 0 | 11 | 0 |
| `nogvl.rs` | 30 | 0 | 31 | 0 |
| `bm25.rs` | 37 | 0 | 1 | 0 |
| `toml_table.rs` | 1 | 0 | 3 | 0 |
| `entropy.rs` | 67 | 0 | 0 | 2 |
| `recurrences.rs` | 27 | 2 | 0 | 3 |
| `regions/decide.rs` | 139 | 0 | 28 | 1 |

CI compared these counts to a baseline file until 2026-12-31. No run that GitHub still listed had
passed: a mutant with endless memory use took the runner down, and the recorded counts were wrong.
They came from a sweep whose parallel jobs shared 1 `CARGO_TARGET_DIR`, so mutants that do not
compile were tested against another job's binary and scored as caught.

## Survivors

All 6 are equivalent: the changed code gives the same answer.

- `entropy.rs`: `byte_width` returning 0, and the ASCII arm of `utf8_width` deleted. A clamp or the
  fallback arm meets both.
- `recurrences.rs`: `AUTOMATON_FROM`'s `*` as `+` and as `/`, and `find`'s `>=` as `<`. They only move
  which strategy answers, and both answer alike.
- `regions/decide.rs`: `covered`'s empty-span guard with `<=`, since an empty value never qualifies by
  its shape.

## Timeouts

A timeout means the tests did not pass on the mutant, so it counts as caught. A mutated `dump`,
`digest` or `Digest` display fails the property tests on every generated case, and proptest then
shrinks each failure for minutes, so whether a run reports caught or timeout depends on machine load.
The 2 in `recurrences.rs` change the step that moves `scan` forward.

## Killed by a test added for the sweep

- `event.rs` `EventData::root -> bool` with `true`: `a_child_with_a_render_parent_is_not_a_root`.
- `regions/decide.rs` `Decider::identifier`, `<` as `<=` and `&&` as `||`: 2 tokens added to
  `a_run_with_a_random_piece_is_not_an_identifier`.

## Weakened property check

Run once by hand with a test marked `#[ignore]`, then restored.

- Removing `a_child_with_a_render_parent_is_not_a_root` lets `EventData::root -> bool` with `true`
  survive (1 missed, 2 caught); with the test restored it is caught.
- Removing the commutative, associative and below-both law properties (fixed and generated), then
  every law test in `algebra.rs`, left `dag.rs` and `graph.rs` at 48 caught, 25 unviable, 0 missed:
  their mutants are held by the named fixtures and the corpus, not by the laws. Ignoring 3 escape
  tests in `canonical.rs` also left 0 missed (21 caught, 3 unviable). The law properties kill no mutant that the
  fixtures and corpus miss. That is a finding about where the coverage lives, not a defect.
