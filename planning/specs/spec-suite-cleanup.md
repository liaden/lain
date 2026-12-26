# Spec suite cleanup after the sandbox-first run

status: done
base: 8c5684e9512c93af8cc7ba77d9957cf1aed26517
head: 9a68481227fb02dfe048a2e604ed7682324f852f
commit-mode: orchestrator-commits
language: ruby (T1 also edits the Rust crate `crates/lain-fence`)
panel: Linus Torvalds, Jeremy Evans, Sandi Metz, Richard Schneeman, Aaron Patterson (the Ruby roster in
`~/.claude/reference/rosters.md`)

Card ids T1 to T10 are the settled draft's C1 to C10, in the same order: T1 is C1, T2 is C2, and so on to T10,
which is C10.

## Intent

The sandbox-first plan grew the spec tree by about 69k net lines, and the older suite carries its own dead code,
scaffolding and copied setup. This plan shrinks the spec suite's code and complexity, the new specs and the old ones
alike, with no lost behavior coverage, and finishes the deletions the last run left behind. Speed is a guard, not a
goal: no card may make the suite slower, and no card exists only to make it faster. It follows the close-out of
`planning/specs/sandbox-first-boundary.md` and its `closeout-owed.md`.

## Grounding

- Date: 2026-12-25. SHA: `8c5684e95` (HEAD of `main`).
- Method: static reading, `git grep`, `git show HEAD:<path>` and `git cat-file -e HEAD:<path>` only. No spec, rake
  task, `exe/lain` or bwrap was run, so every premise about runtime behavior here was read, not probed. Each card's
  stop conditions name the premise its first failing run would contradict.
- Evidence read, all in the session scratchpad: `spec-audit-setup.md`, `spec-audit-matchers.md`,
  `spec-audit-value.md` and `fork-a.md`, `fork-b.md`, `fork-c.md`; `deletion-followthrough.md`;
  `older-audit-value.md` and `older-fork-a.md`, `older-fork-b.md`, `older-fork-c.md`, `older-audit-scanners.md`,
  `older-audit-tiers.md`, `older-audit-cost.md`; `rspec-gems-research.md`.
- Files checked at HEAD, besides every path under a card's Files (each rechecked with `git cat-file -e`):
  `CLAUDE.md`, `.rubocop.yml`, `.rspec`, `.pre-commit-config.yaml`, `Gemfile`, `bin/spec-census`,
  `bin/lint-gherkin-docs`, `lib/lain/gherkin.rb`, `lib/lain/agent.rb`, `lib/lain/agent/instrumentation.rb`,
  `lib/lain/agent/tool_runner.rb`, `lib/lain/agent/model_caller.rb`, `lib/lain/agent/accounting.rb`,
  `lib/lain/sandbox/argv.rb`, `lib/lain/sandbox/forwarded_socket.rb`, `lib/lain/confine/bwrap.rb`,
  `lib/lain/sandbox/pinning/words.rb`, `lib/lain/friction/report.rb`,
  `spec/support/shared_examples/provider_parity.rb`, `lib/lain/cli/wiring.rb` (`#backing`, `:655-674`),
  `crates/lain-fence/src/{main,linux_main,rules}.rs`,
  `crates/lain-fence/tests/{fence,forward,private_net,sockets}.rs`,
  `spec/support/{sandbox_gate,tags,seed_repo,home_swap,isolated_config_home,isolated_state_home}.rb`,
  `planning/specs/sandbox-first-boundary/cards-3-4.md` (Q7 and Q10).

Where the draft and the tree disagreed, the tree won:

| Draft text | At HEAD | What this plan does |
|---|---|---|
| `bwrap.rb:13`, `bwrap_spec.rb:138` | `lib/lain/confine/bwrap.rb:13`, `spec/lain/confine/bwrap_spec.rb:138-140`; there is no `lib/lain/sandbox/bwrap.rb` | uses the `confine/` paths |
| `rules.rs` Grants fields and rules | `rules.rs:27-28` fields, `:82-84` port rules, `:101-106` unix rule; also `crates/lain-fence/tests/fence.rs:170-208, 216, 511-530`, `tests/private_net.rs:221-229`, `tests/sockets.rs:414` | lists all of them under T1; the relay test moves to `tests/forward.rs`, and the unix-dir test is rewritten over `--write-dir` |
| `friction/claims/clean_no_claims.ndjson` is unread | it is read: `spec/lain/friction/claims_spec.rb:147` globs `claims/*.ndjson`, and `:157` checks every `clean_` file | the file stays; T1 does not touch it |
| stale `--confine reader`/`classes` doc text | stale: `docs/users/commands.md:1345`, `planning/qa/README.md:68`, the flake name at `docs/devs/toolchain-traps.md:214`. Correct already: `planning/qa/scenarios/bench-arms.md:248`, `session-and-window.md:618`, `shell-term-approval.md:934`, which say the values are refused | edits only the stale 3 |
| `.rubocop.yml` excludes of calibration_spec, guard.rb, bedrock_spec | `.rubocop.yml:588`, `:353`, `:494`; none of the 3 files exists | shared-file diffs in T1 |
| the inline skips "in the 30 files" | 26 files carry a bwrap, strace, lain-fence or namespace skip (list in T3); the other 6 matches of a loose grep are python or uv skips | T3 re-measures and moves the 26 |
| skip reasons the draft names no key for | `spec/lain/confine/bwrap_spec.rb:1389` (no private network), `spec/lain/isolation/host_box_spec.rb:1244` (unshare), `spec/lain/seams/egress_spec.rb:105` (python3 beside bwrap and strace) and `:111` (the box lacks a confine layer) | stay inline; T3 lists them |
| `Sandbox::Argv` and `Confine::Bwrap` hold the operand counts | they hold flag names only; the operand counts live in `Lain::Sandbox::Pinning::Words` (`lib/lain/sandbox/pinning/words.rb`: `PUTS`, `PASSED`, `REMOUNT`, `LOWER`, `OVERLAY`), which raises `Unreadable` on an unknown flag | T3's decoder is built on `Pinning::Words`, with no table of its own |
| deleted-stays-deleted pin at `command/review_spec.rb:18-24` | the `SCOPES` pin is `spec/lain/review_spec.rb:20-24` | uses that path |
| `neovim_spec`'s protocol-version scan | `spec/lain/frontend/neovim_spec.rb:925` | uses that line |
| `planning/qa/README.md:761` | `:761` in the user's working tree, `:755` at HEAD | names both |
| about 109 spec files call `Agent.new` | At HEAD, 91 spec files name `Agent.new` at HEAD; the rest reach it through the 4 support helpers | T10 re-measures |
| 8 of the 10 lib and bin call sites | The 10 lib sites: 8 pass individual keywords, 2 (`bench/cli/run_recorder.rb:199`, `bench/spawn_seam.rb:146`) already pass `instrumentation:`. The 2 `bin/demo-supervision` sites (`:94`, `:148`) pass only keywords that stay | T10 migrates the 8 |

## Compatibility

| Surface | Verdict | Evidence |
|---|---|---|
| lain-fence `--connect-port` and `--unix-dir` | free to break | No Ruby caller: `Confine::Bwrap#fence` (`lib/lain/confine/bwrap.rb:298-302`) passes only exec, read and write dirs and `--private-net`; `Sandbox::ForwardedSocket::OPEN` (`lib/lain/sandbox/forwarded_socket.rb:12`) is `--private-net` plus dirs; `spec/lain/confine/bwrap_spec.rb:138` pins that neither flag is passed. Only the crate's own tests pass them. |
| `closure_record` journal shape (`size`, `chunk_turn_digests`) and `Plan::Closure`'s `size` | free to break | No lib reader of either field (`git grep`). Old sessions are disposable by the 2026-10-28 ruling, so no rewrite command ships. `Plan::Step#size` stays. |
| `Agent.new` keywords | free to break (internal) | Callers: 10 lib sites (`bench/arm_sweep/recordings.rb:91`, `bench/cli/run_recorder.rb:199`, `bench/live_replay.rb:87`, `bench/planted_claims.rb:118`, `bench/spawn_seam.rb:146`, `bench/variance_fixtures.rb:121`, `cli/improve.rb:331`, `cli/wiring.rb:591`, `consolidation.rb:158`, `tools/subagent.rb:2355`), 2 bin sites (`bin/demo-supervision:94`, `:148`), the usage example in `lib/lain/prompt/templates/role/meta_harness.md:48` (still valid under the new signature), and 91 spec files plus `spec/support/{core_graph,mock_recording,recorded_spawn_session,role_session}.rb`. |
| `LAIN_SPIKE`, `LAIN_SERVICES`, `LAIN_LIVE` | free to break | No CI job, rake task, bin script or QA scenario sets them (`older-audit-tiers.md`). `LAIN_LIVE` blocks fold into `LAIN_INTEGRATION`, which `docs/users/configuration.md:66` and `CLAUDE.md` already document. |
| `rspec-parameterized` as a dev dependency | new, accepted by the draft | 2.0.1 loads and runs on Ruby 4.0.10 with Prism (`rspec-gems-research.md`). It adds 5 gems, 1 native (`binding_of_caller`). The hash form `where(:a, :b) { [[...]] }` only, because the `\|` table form warns under `ruby -w`. Test group of `Gemfile` only. |

Trade reports the user decided (2026-12-25, recorded in the draft):
- The tool-disclosure arms are deleted in this plan, in T4.
- Linux keeps `--boundary ladder` for now; a later follow-up decides (see Open decisions).
- Agent takes collaborators (provider, handler, instrumentation, accounting, retrying) and assembles its own parts, with
  no builder or factory. It runs as T10, the plan's last card, alone.

## Spike findings

| Question | Result | Evidence |
|---|---|---|
| none run yet | | |

T8's own spike is a step inside the run, described under Codemod gates. Its row goes here when it lands.

## Shared files

Only the main session edits these. Cards hand their edits back as diffs, listed under each card's Shared-file
wiring and never under its Files:

- `CLAUDE.md`
- `docs/devs/toolchain-traps.md`
- `docs/devs/architecture.md`
- `docs/devs/concurrency.md`
- `docs/users/configuration.md`
- `planning/qa/README.md`: it carries the user's uncommitted edits, so its diffs wait for them
- `.rubocop.yml`
- `Gemfile` and `Gemfile.lock`: the lock lands in the same commit as its first user (T2's first converted spec)
- `ROADMAP.md`

## Delete first

- Every card deletes before it rewrites: where a covering test exists, drop the example rather than convert it.
- T6 and T8 delete each local helper they replace in the same commit, with no aliases left.
- A review flag in a file the card already touches is fixed in that card. Any other flag goes to the collector card
  T9, which gets 1 review round, so the plan ends.
- The security-outcome report's simplifications are product calls and are out of scope here.

## Commit rules for this plan

- Commit subjects and bodies name the change in plain words. They never cite a card id, a finding id or a ticket.
- A new lib or support file and its spec land in the same commit (`CLAUDE.md`, Committing).
- Commit in dependency order; if a hook fails, `git reset` before the next `git add`.
- Stage by explicit path. The user keeps uncommitted work on `main` (the `git status` at HEAD shows planning files).
- Each card records in the Execution log the example count its deletions remove, so the close-out can check the
  suite's count against an expected number.

## Codemod gates (T6 and T8)

- The spike runs after T7 lands. It is a throwaway Prism classifier in a worktree, not committed, that counts the safe
  and unsafe sites for both T8 shapes over all of `spec/`, applies them to 1 subtree, and reports the counts. If fewer
  than half the sites are safe, T8 shrinks to the safe subset. Its worktree is removed before T8 starts, and its row
  goes in Spike findings.
- Before each batch: a clean tree for the batch's files, `pgrep -cf '[p]re[-_]commit (hook-impl|run)'` reads 0, and
  the suite lock (`$XDG_STATE_HOME/lain/locks/suite.lock`) is free.
- Batch by top-level subtree under `spec/lain/`, capped in files, about 20 to 30 commits.
- Every batch: the Prism re-parse shows only the intended replacements, the example count of each file is unchanged
  (`rspec --dry-run --format json` before and after), and each old full description maps 1:1 to a new one. For
  `in_tmpdir` the 2 lists are identical; for `where` the batch's commit body carries the old-to-new name list.
- `bin/runtime-census --record` runs after every 5 batches, and `--check` runs at the close-out.
- The spike and the first 2 batches also get a mutation sample, with mtimes stamped for bootsnap, an `ensure`
  restore and an exact-count score (`CLAUDE.md`, Known traps).
- Flake names in `docs/devs/toolchain-traps.md`, live and retired, still match, or are updated in the same commit. A
  loop whose example is on that list is not converted to `where`, since its name would change.

## Rejected options

- `OptInTier.register` for the tier files: about 60 lines saved, but it adds an abstraction where T5 already drops 3
  of the 9 tiers.
- A tool-call-policy Data for Agent's tool-runner keywords: 1 more value object with 1 user.
- A builder or factory for Agent: the user ruled that Agent assembles its own parts.
- test-prof `let_it_be` and `before_all`: no database to roll back, and per-example isolation is the point here.
- rspec-retry: it hides the flakes this repo records by name, and breaks the example-count check.
- fakefs: the suite drives real bwrap, git, sockets and fds, so a fake filesystem passes for the wrong reason.
- The speed-only work (the lib-text memo, the Ripper cache, the state-wait sleeps, python starts): speed is a guard
  in this plan, not a goal.
- Moving the scanner specs to cops: a speed and feedback change, not a size one, and out of scope.

## Open decisions

None blocks a card.

Deferred:
- The Linux `--boundary ladder` follow-up: whether the ladder means Docker and macOS only, which would delete the
  Confine workspace profile and about 3,000 to 4,000 spec lines (`older-audit-value.md`, C-O1). A later plan decides.
  No card here depends on it, and every ladder spec row stays.

## Out of scope

- The speed-only work: the lib-text memo and Ripper cache, the state-wait sleeps, python starts, moving scanner specs
  to cops.
- The 22 wall-clock thresholds outside `approved_spec`, which go on the deferred list.
- `have_size`, `have_mode` and `exist_on_disk`.
- Making strace required in CI.
- The security report's product calls: retiring Docker, the Linux `--boundary ladder` follow-up, the proxy admission
  rule.
- The native Mac ladder fallback, which is its own bug card before Q7.

## Dependency graph

```mermaid
flowchart LR
  T1 --> T4
  T2 --> T4
  T5 --> T4
  T1 --> T3
  T2 --> T3
  T4 --> T3
  T5 --> T3
  T3 --> T6
  T6 --> T7
  T7 --> T8
  T8 --> T9
  T9 --> T10
```

T1, T2 and T5 start at once. T4 waits for T1, T2 and T5. T2 is the panel review's ordering ruling; T1 and T5 are
there because the Files lists collide: T1 and T4 both edit
`spec/lain/telemetry/round_trip_spec.rb` (the ClosureRecord row at `:29`, the ShellArm rows at `:126` and
`:207-211`), and T4 and T5 both edit `spec/lain/cli/pane_command_spec.rb` (`:427` and `:441`). T3 waits for all of
the first step, as the draft's Order says: it edits `bwrap_spec` after T1, and its `withhold` sweep reaches files the
others hold. T8's spike runs between T7 and T8.

As run: T10 started after T4, beside T3, by the user's ruling, and T10n followed it. T8 ran as 4 parts in
parallel after T6, T7 and T10. F1 ran beside T9.

```mermaid
flowchart LR
  T1 --> T4
  T2 --> T4
  T5 --> T4
  T4 --> T3
  T4 --> T10
  T10 --> T10n
  T3 --> T6
  T6 --> T7
  T7 --> T8a & T8b & T8c & T8d
  T10 --> T8a
  T8a & T8b & T8c & T8d --> T9
  T8a & T8b & T8c & T8d --> F1
```

## Tasks

### T1: Finish the sandbox-first run's deletions          [risk: medium]

**Depends on:** none
**Files:**
- `bin/spec-census` (drop the dead `spec/lain/mode/posture_spec.rb:113,117` entry at `:526`)
- `docs/users/commands.md` (`:1345`, the `--confine classes` clause)
- `spec/fixtures/approval_replay/hazards.ndjson` (delete; no reader)
- `spec/fixtures/sessions/approval_replay/rules_b.rb` (delete; `ladder_session_fixtures.rb:80` writes only `rules_a.rb`)
- `lib/lain/telemetry/closure_record.rb` (drop `size` and `chunk_turn_digests` from the carrier, the Data and the
  docstring)
- `lib/lain/plan/closure.rb` (drop `size` from the Data, `.build`, `#initialize`, `#record` and `#canonical`)
- `spec/lain/plan/closure_spec.rb` (`:40-69`, `:150-155`, `:180-200`)
- `spec/lain/telemetry/closure_record_spec.rb`
- `spec/lain/telemetry/round_trip_spec.rb` (the ClosureRecord row at `:29` only)
- `spec/lain/rust/store_spec.rb` (`:55`, `Closure.new(... size: "M" ...)`)
- `crates/lain-fence/src/linux_main.rs` (`:63`, `:68`, `:82-84`)
- `crates/lain-fence/src/rules.rs` (`:27-28`, `:82-84`, `:101-106`, and the `NetPort` import at `:10`, which the cut
  leaves unused and `clippy -D warnings` refuses)
- `crates/lain-fence/src/main.rs` (the module docs at `:10-11`, `:19`, `:23`)
- `crates/lain-fence/tests/fence.rs` (delete `:170-208`, the connect-port test; drop the flag from the status call at
  `:216`; rewrite `:511-530`, the unix-dir test, over `--write-dir`: a Unix socket is refused outside the granted
  directory and reachable beneath it)
- `crates/lain-fence/tests/private_net.rs` (`:221-229`, the "takes no connect-port" test)
- `crates/lain-fence/tests/sockets.rs` (`:375-428`, the `THROUGH_THE_RELAY` script and the forward relay test, move
  out)
- `crates/lain-fence/tests/forward.rs` (the relay test lands here, run with `--no-unix-sockets` and `--forward` in a
  private network, beside the file's own `bwrap_prefix` and `forwarded_command` helpers)
- `lib/lain/confine/bwrap.rb` (`:13`, the comment sentence about `--connect-port`)
- `spec/lain/confine/bwrap_spec.rb` (`:138-140`, the example that pins neither flag is passed)

**Reuse:** `ForwardedSocket::OPEN` (`lib/lain/sandbox/forwarded_socket.rb:12`) is the production shape of a forward
relay, `--private-net` inside bwrap's `--unshare-net`; `forwarded_command` in `crates/lain-fence/tests/forward.rs:150`
already runs the fence that way. (`fenced_in_private_netns` in `tests/private_net.rs:73` is another test binary's,
and `tests/common/mod.rs` does not export it.) `Plan::Step#size` stays, and so does
`spec/fixtures/friction/claims/clean_no_claims.ndjson`, which `spec/lain/friction/claims_spec.rb:147` reads.
**Shared-file wiring:**
- `.rubocop.yml`: delete `:353` (`"lib/lain/guard.rb"`), `:494` (`"spec/lain/provider/bedrock_spec.rb"`) and `:588`
  (`"spec/lain/plan/calibration_spec.rb"`).
- `docs/devs/toolchain-traps.md`: move the FleetWindows entry at `:380` to the retired list (fixed by `bc676b7a3`),
  and retire the flake name at `:214`, whose example (`arms_report under --confine reader`) no longer exists.
- `planning/qa/README.md`: `:68`, say the default arms are `--confine off` and `--tripwire observe`, not
  `--confine reader`. Waits for the user's edits.
**Reachable from:** the fence argv is built by `Confine::Bwrap#fence` (`lib/lain/confine/bwrap.rb:298`) and by
`Sandbox::Argv.for` through each part's `fence_args` (`lib/lain/sandbox/forwarded_socket.rb:24`); the closure record
is written by `Plan::Runner` at `lib/lain/plan/runner.rb:141`, `closure.record(store:, plan_digest:, journal:)`.

**Acceptance criteria**

```gherkin
Scenario: the fence refuses the removed flags by name
  Given a lain-fence built by cargo
  When it is run with --connect-port 443 or with --unix-dir /tmp before a command
  Then it exits non-zero and its stderr says unknown argument and names the flag

Scenario: the forward relay still reaches its socket in a private network
  Given a Unix socket server and a fence run inside bwrap --unshare-net with --private-net and --forward
  When the command connects to the forward address with --no-unix-sockets set
  Then the relay answers and the command's own Unix socket is refused

Scenario: a write grant is what reaches a Unix socket
  Given a Unix socket bound in a directory
  When a fenced command connects to it with --write-dir naming that directory, and again without it
  Then the first connect succeeds and the second is refused with a permission error

Scenario: a closure record journals only what a reader uses
  Given a closed plan step recorded through Plan::Runner
  When the journal line for its closure_record is read
  Then it carries closure_digest, step_id and plan_digest and no size or chunk_turn_digests key
  And the closure's canonical bytes carry no size key
```
Spec files: `crates/lain-fence/tests/fence.rs`, `crates/lain-fence/tests/forward.rs`,
`spec/lain/plan/closure_spec.rb`, `spec/lain/telemetry/closure_record_spec.rb`

**Stop and report if:**
- Any Ruby file builds a fence argv with `--connect-port` or `--unix-dir` (`git grep` over `lib/` and `bin/`); the
  Compatibility verdict was wrong.
- The relay test cannot run inside a private netns on this box (bwrap refuses `--unshare-net`): report rather than
  delete the only test of the relay under `--no-unix-sockets`.
- `--write-dir` does not grant Unix connect beneath it (`rules.rs` builds write rights from `AccessFs::from_write`,
  which may not hold `ResolveUnix`): the rewritten test then shows a change in what the fence grants, so report it
  before landing.
- A pinned digest moves outside `spec/lain/plan/` and `spec/lain/telemetry/` when `Closure`'s canonical drops
  `size` (`git grep` the moved digest): a snapshot or store fixture depends on the closure's bytes, so report it.

### T2: Adopt rspec-parameterized for the tables the audits found          [risk: medium]

**Depends on:** none
**Files:**
- `spec/support/parameterized.rb` (new: requires `rspec-parameterized`)
- `spec/lain/sandbox/policy/secrets_spec.rb` (new: the mirrored spec of `lib/lain/sandbox/policy/secrets.rb`;
  `Secrets` is a private constant (`secrets.rb:175`), so the spec reaches it through
  `Lain::Sandbox::Policy.const_get(:Secrets)`)
- `spec/lain/sandbox/policy_spec.rb` (move out the `Policy::Secrets` examples of `:995-1372`, the
  `described_class.const_get(:Secrets)` sites at `:1030`, `:1154`, `:1164`, `:1213` among them; the Policy-level
  examples stay)
- `spec/lain/frontend/neovim/rpc_thread_spec.rb` (the 9 Listener refusals at `:46-89`, and the RenderQueue rail
  examples at `:620-800`: `:620`, `:633`, `:647`, `:665`, `:682`, `:748`, `:763`, `:776`, `:789`)

**Reuse:** the `sent(queue)` helper at `rpc_thread_spec.rb:577`; `lib/lain/sandbox/policy/secrets.rb`;
`rspec-gems-research.md` for the hash form.
**Shared-file wiring:**
- `Gemfile`, in the test group beside `rspec`: `gem "rspec-parameterized", "~> 2.0", require: false`
- `Gemfile.lock`: the result of `bundle install`, in the same commit as the first converted spec.
**Reachable from:** `spec/spec_helper.rb:48`, the `support/**/*.rb` glob, loads `spec/support/parameterized.rb`; the
subjects are built by their own production sites (`Sandbox::Policy#initialize` builds `Secrets`,
`Frontend::Neovim::RpcThread` drains the RenderQueue).

Convert by hand, hash form only (`where(:a, :b) { [[...]] }` with `with_them`), never the `|` table form. In the
Secrets move, fold the "the wrapped spelling answers as the direct spelling does" examples (about 16 at
`:1041-1260`) into 1 table over each direct command, each wrapper (`uv run`, `uv run --`, `frob`,
`bundle exec frob`) and the secret present or absent. Keep every command as a row: each is a spelling.

**Acceptance criteria**

```gherkin
Scenario: a wrapped command names the same secrets as its direct spelling
  Given a Sandbox::Policy::Secrets over a sensitivity with a secret path
  When each direct command and each of its wrapped spellings is asked for the secrets it names
  Then each wrapped spelling answers exactly what its direct spelling answers, row by row

Scenario: each render rail sends its own entry point and payload
  Given a RenderQueue over a doubled session
  When each rail in the table is posted and drained
  Then the session is notified with nvim_exec_lua, DISPATCH, and that row's entry and arguments
```
Spec files: `spec/lain/sandbox/policy/secrets_spec.rb`, `spec/lain/frontend/neovim/rpc_thread_spec.rb`

**Interface:** none in lib. The gem adds `where` and `with_them` to example groups.

Manual check, in the hand-back rather than a spec: break 1 row of a converted table on purpose, run the file, and
paste the output showing that the failure names that row's values and the other rows still report. Then restore it.

**Stop and report if:**
- `rspec-parameterized` or its `binding_of_caller` fails to install or load on the mise Ruby 4.0.10: stop before any
  conversion, since the Gemfile change cannot land alone.
- The suite runs with `-w` anywhere (`.rspec`, `Rakefile`, the pre-commit hook) and the hash form warns.
- The full-description diff of a converted file loses an example name: a row was merged, not tabled.
- A Secrets example in `policy_spec.rb` builds a `Policy` and asserts on its ruling, not on `Secrets`: it stays in
  `policy_spec.rb`.

### T3: Add loud-failure spec helpers and apply them across spec/          [risk: medium]

**Depends on:** T1, T2, T4, T5
**Files:**
- `spec/support/bwrap_argv.rb` (new: the decoder over `Lain::Sandbox::Pinning::Words`, and `include_bwrap_mount`)
- `spec/bwrap_argv_spec.rb` (new)
- `spec/support/matchers/withhold.rb` (new)
- `spec/withhold_spec.rb` (new)
- `spec/support/sandbox_gate.rb` (the `required:` flag and 3 new keys)
- `spec/lain/sandbox/sandbox_gate_spec.rb`
- The hand-rolled argv decoders, 34 spec files at HEAD that spell a mount flag, among them
  `spec/lain/sandbox/caches_spec.rb` (`targets`), `spec/lain/sandbox/git_dir_spec.rb` (`each_slice(3)`),
  `spec/lain/sandbox/git_layout_spec.rb` (`each_slice(3)`), `spec/lain/confine/bwrap_spec.rb` (`bound`, `binds_in`),
  `spec/lain/sandbox/hidden_spec.rb` (`each_cons(5)`), `spec/lain/isolation/host_box_spec.rb` (`words`),
  `spec/lain/seams/bwrap_pinning_spec.rb` (`words`), `spec/lain/sandbox/pinning_spec.rb` (`rw`, `ro`),
  `spec/lain/sandbox/granted_spec.rb`
- The `withhold` sites: `expect(x).not_to include(secret|token|api_key|password|key)`, 168 sites in 66 files at HEAD
  by a narrow grep and 185 in 85 by the audit's wider one; re-measure at the start
- The 26 files with inline sandbox skips: `spec/lain/cli/epic_driver/issue_actor_spec.rb`,
  `spec/lain/cli/epic_driver/tip_tests_spec.rb`, `spec/lain/cli/wiring_spec.rb`, `spec/lain/confine/bwrap_spec.rb`,
  `spec/lain/confine/mask_list_spec.rb`, `spec/lain/confine/probe_spec.rb`, `spec/lain/confine/sandbox_spec.rb`,
  `spec/lain/exec/sandboxed_spec.rb`, `spec/lain/grader/test_harness/adapter/cargo_spec.rb`,
  `spec/lain/grader/test_harness_spec.rb`, `spec/lain/isolation/host_box_spec.rb`,
  `spec/lain/isolation/verifier/command_spec.rb`, `spec/lain/isolation/worker_checks_spec.rb`,
  `spec/lain/seams/call_id_stamp_spec.rb`, `spec/lain/seams/contained_approval_spec.rb`,
  `spec/lain/seams/egress_spec.rb`, `spec/lain/seams/epic_home_read_spec.rb`, `spec/lain/seams/lent_read_spec.rb`,
  `spec/lain/seams/related_read_spec.rb`, `spec/lain/seams/runtime_socket_spec.rb`,
  `spec/lain/seams/snapshot_gate_spec.rb`, `spec/lain/seams/symlink_boundary_spec.rb`,
  `spec/lain/seams/vm_provider_key_spec.rb`, `spec/lain/seams/workspace_profile_spec.rb`,
  `spec/lain/tripwire/hit_spec.rb`, `spec/lain/workspace_run_spec.rb`

**Reuse:** `Lain::Sandbox::Pinning::Words` (`lib/lain/sandbox/pinning/words.rb`): its `PUTS` and `PASSED` tables
give each flag's operand count, `REMOUNT`, `LOWER` and `OVERLAY` its special cases, `#all` every mount as a
`Pinning::Mount` (`lib/lain/sandbox/pinning/mount.rb`), and it raises `Pinning::Unreadable` on a flag it cannot place;
`SandboxGate::Probe` and `SandboxGate.require!` (`spec/support/sandbox_gate.rb:19-97`);
`spec/support/matchers/not_include.rb` for the matcher shape.
**Shared-file wiring:** none
**Reachable from:** `spec/spec_helper.rb:48` loads the helpers; the argv each decodes is built by
`Sandbox::Argv.for` and `Confine::Bwrap#wrap`.

The decoder holds no flag table of its own: it reads the argv through `Pinning::Words`, the same reader production's
pinning check uses, so the spec and the lib cannot disagree on a flag's width. The skip keys: `:userns` and `:overlay`
fail under `LAIN_REQUIRE_SANDBOX=1`, as today; the new `:strace` (bwrap, strace and a built lain-fence), `:confined`
(`box.confined?`) and `:pidns` (a pid namespace with its own /proc) skip. `:strace` and `:pidns` are host-wide and
cached in the probe like `:userns`; `:confined` asks the example's own box (`require!(:confined, probe: box)`) and is
never cached host-wide. Where an inline skip's own argv differs from the probe's, the probe wins: it is the argv
production builds.

Skips that fit no key stay inline, listed here so the card does not grow a 6th key:
`spec/lain/confine/bwrap_spec.rb:1389` (no private network), `spec/lain/isolation/host_box_spec.rb:1244` (unshare),
`spec/lain/seams/egress_spec.rb:105` (python3 beside bwrap and strace) and `:111` (the box lacks a confine layer).

**Acceptance criteria**

```gherkin
Scenario: the decoder refuses a flag it does not know
  Given a bwrap argv with a flag Pinning::Words cannot place
  When BwrapArgv decodes it
  Then it raises Pinning::Unreadable naming the flag

Scenario: a mount after a flag with 1 operand is read in place
  Given an argv with --tmpfs /tmp before --ro-bind /h/.cargo /h/.cargo
  When include_bwrap_mount("--ro-bind", "/h/.cargo", "/h/.cargo") is matched against it
  Then it passes, and against an argv without that mount it fails naming the mounts at that destination

Scenario: withhold fails on output that is empty
  Given an empty capture
  When it is matched with withhold(secret)
  Then the match fails and says the output was empty

Scenario: withhold never prints the secret it caught
  Given output that contains the secret
  When it is matched with withhold(secret)
  Then the failure message shows the text around the hit with the secret replaced by a placeholder

Scenario: a required feature fails, an optional one skips
  Given LAIN_REQUIRE_SANDBOX=1 and a probe that answers no for every feature
  When SandboxGate.require! is asked for userns and then for strace
  Then userns raises its reason and strace skips the example with its reason

Scenario: a box that cannot confine skips only its own examples
  Given 2 examples, one whose box answers confined and one whose box does not
  When each asks SandboxGate.require! for confined with its own box as the probe
  Then the first runs and the second skips, and neither answer is reused by the other
```
Spec files: `spec/bwrap_argv_spec.rb`, `spec/withhold_spec.rb`, `spec/lain/sandbox/sandbox_gate_spec.rb`

**Interface**

```ruby
module BwrapArgv
  # @return [Array<Lain::Sandbox::Pinning::Mount>] every mount, in argv order
  # @raise [Lain::Sandbox::Pinning::Unreadable] on a flag Words cannot place
  def self.decode(argv) = Lain::Sandbox::Pinning::Words.new(argv, facts: Present).all
end

RSpec::Matchers.define :include_bwrap_mount do |flag, *operands| ... end

# An empty capture or a blank secret would pass a plain not_to include, so both fail here.
RSpec::Matchers.define :withhold do |*secrets| ... end

module SandboxGate
  Reason = Data.define(:text, :required)
  REASONS = {
    userns: Reason.new(text: "bwrap cannot make a user namespace on this host", required: true),
    overlay: Reason.new(text: "bwrap cannot make an overlay on this host", required: true),
    strace: Reason.new(text: "bwrap, strace or lain-fence is not installed", required: false),
    confined: Reason.new(text: "the box cannot confine a call here", required: false),
    pidns: Reason.new(text: "bwrap cannot build a pid namespace with its own /proc on this host", required: false)
  }.freeze

  class Probe
    # The host cannot change under a run, so its answers are kept for the run.
    def supports?(feature) = @answers.fetch(feature) { @answers[feature] = ask(feature) }

    private

    def ask(feature)
      case feature
      when :userns then attempt([])
      when :overlay then overlaid { attempt(_1) }
      when :strace then installed? && fence_built?
      when :pidns then attempt(PIDNS_PROC)
      else raise KeyError, "no probe for #{feature.inspect}"
      end
    end
  end

  # @param probe [#supports?, #confined?] PROBE, or for :confined the example's own box, never cached host-wide
  def self.require!(feature, probe: PROBE, example: RSpec.current_example.example_group_instance) = ...
end
```

**Stop and report if:**
- `Pinning::Words#all` asks its `facts:` about the disk for a mount the spec only reads: the decoder's `Present`
  stand-in must answer without touching the disk, or report.
- A site that today skips only on "lain-fence is not built" (`spec/lain/exec/sandboxed_spec.rb:1334`,
  `spec/lain/seams/snapshot_gate_spec.rb:101`) would also start skipping on a missing strace under `:strace`: report
  the site rather than widen its skip.
- A skip reason fits none of the 5 keys and is not in the list above: leave it inline and add it to the list,
  rather than add a 6th key.
- A converted inline userns skip now fails under `LAIN_REQUIRE_SANDBOX=1` on CI's box: that is the decided behavior,
  but report the example names before landing.
- `spec/lain/sandbox/sandbox_gate_spec.rb:65` pins the bare reason string as `skipped`; the Data must keep the text.

### T4: Delete dead code and implementation-phase scaffolding          [risk: medium]

**Depends on:** T1, T2, T5
**Files:**

The 19 scaffolding tests, each by its example, not its file:
1. `spec/lain/approval/escalation_spec.rb:801-809` (no removed rung named)
2. `spec/lain/approval/judge_spec.rb:366-367` (the 2 constant and member lines; keep the prompt assertion)
3. `spec/lain/approval/verdict_spec.rb:72-74`
4. `spec/lain/approval/reply_spec.rb:133-135`
5. `spec/lain/approval/disclosure_spec.rb:188` (the `not_to respond_to(:unnameable)` line)
6. `spec/lain/cli/arms_spec.rb:91-97` and `:109-115` (keep `:99`, the old-header tolerance)
7. `spec/lain/cli/tool_guard_spec.rb:510-515`
8. `spec/lain/llama_rdna/container_spec.rb:170-173`
9. `spec/lain/prompt/environment_spec.rb:164-168`
10. `spec/lain/cli_spec.rb:684-693` (the removed `--round-budget` and `--round-dedup`)
11. `spec/lain/sandbox/run_later_binds_spec.rb:59-61` and `spec/lain/sandbox/run_later_binds/census_spec.rb:81`
12. `spec/lain/approval/escalation_spec.rb:2150-2162` (the lib-and-spec scan)
13. `spec/lain/cli/chat_launch_spec.rb:2642-2648`
14. `spec/lain/isolation/host_box_spec.rb:210-215`
15. `spec/lain/journal/projection/call_lineage_spec.rb:336-346`
16. `spec/lain/sandbox/pinning_spec.rb:729-733`
17. `spec/lain/shell/executable/run_files_spec.rb:1496-1500`
18. `spec/lain/shell/executable_spec.rb:130-132` (the `trusted_class?` scan; keep `:134`, the live `run_files`
    restriction)
19. `spec/lain/bench/hot_paths_spec.rb:476-480`

The migration tombstones:
- `spec/lain/confine/profiles_spec.rb:55` and `:67` (the 2 "leaves no" scans; the `describe` at `:49` goes when empty)
- `spec/lain/frontend/neovim_spec.rb:925`
- `spec/lain/event_log/guards_spec.rb:42-48`
- `spec/approval_consumer_discipline_spec.rb` (whole file; the `Lain/ApprovalConsumer` cop covers it)

The deleted-stays-deleted pins:
- `spec/lain/cli_spec.rb:644-683` (the removed `--yolo` and `--auto-approve`; the sweep at `:793` and `:448` covers
  the refusal)
- `spec/lain/paths_spec.rb:679-685`, `spec/lain/review_spec.rb:20-24`, `spec/lain/cli/up_spec.rb:4248-4250`,
  `spec/lain/provider/anthropic_encoding_spec.rb:42-45`, `spec/lain/tool/round_budget_spec.rb:288-291`,
  `spec/lain/tool/contracts_spec.rb:84-86`, `spec/lain/cli/wiring_spec.rb:1485` and `:1489-1495`,
  `spec/lain/cli/pane_command_spec.rb:427`, `spec/lain/middleware/redact_secret_reads_spec.rb:200`,
  `spec/lain/requester_spec.rb:32-34`, `spec/lain/liveness_spec.rb:242-249`

The spec-only methods, with their examples:
- `lib/lain/sandbox/seen_hosts.rb:297` `#shown_by`; `spec/lain/sandbox/seen_hosts_spec.rb` (`:76`, `:203`, `:304`,
  `:514`, `:551`, `:560`), `spec/lain/cli/wiring/observers_spec.rb:783`
- `lib/lain/sandbox/packages/approved.rb:71` `#locked?` and its docstring at `:19`;
  `spec/lain/sandbox/packages/approved_spec.rb`, whose wall-clock bounds at `:261` (`took.between?(0.25, 1.5)`) and
  `:268` (`< 1.5`) go in the same commit, the assertion becoming `trouble == :locked`
- `lib/lain/journal/projection/agent_states.rb:63` `#done_unseen`; `spec/lain/journal/projection/agent_states_spec.rb`
- `lib/lain/question.rb:443` `#multi?`; `spec/lain/question/set_spec.rb`
- `lib/lain/epic/readiness.rb:67` `#placed_by_proposal` and the docstring at `:60`; `spec/lain/epic/readiness_spec.rb`
- `lib/lain/event_log/kinds.rb:13` `.normalize_kind`; `spec/lain/event_log/kinds_spec.rb`

The dead units:
- `lib/lain/telemetry/shell_arm.rb` and `spec/lain/telemetry/shell_arm_spec.rb` (delete)
- `lib/lain/display_path.rb` and `spec/lain/display_path_spec.rb` (delete)
- `spec/lain/telemetry/round_trip_spec.rb` (the ShellArm rows at `:126-127` and `:207-211`)
- `spec/gate_decision_fold_discipline_spec.rb:89`
- `lib/lain/shell/term.rb:85` `.from_journal`; `spec/lain/shell/term_spec.rb:107-117` (keep `:96`, since
  `tools/bash.rb` still writes `Term#to_journal`)
- `spec/lain/sandbox/grants_spec.rb:730`: tests a live revoke, so rewrite it over a plain journal record instead of a
  ShellArm, never delete it

The old-record tolerance branches, each example removed with its lib branch:
`spec/lain/telemetry/grade_record_spec.rb:14`, `spec/lain/telemetry/verdict_spec.rb:14` and `:28`,
`spec/lain/telemetry/turn_usage_spec.rb:135`, `spec/lain/telemetry/run_interrupted_spec.rb:98`,
`spec/lain/telemetry/handback_spec.rb:95`, `spec/lain/telemetry/writes_unread_spec.rb:24`,
`spec/lain/epic/review_result_spec.rb:295` and `:310`, `spec/lain/epic/review_pack_spec.rb:300` and `:330`,
`spec/lain/epic/submission_spec.rb:625`, `:659` and `:782`, `spec/lain/epic/gate_decision_spec.rb:161`,
`spec/lain/journal/projection/agent_states_spec.rb:125`, `spec/lain/cli/journal_verify_spec.rb:53`,
`spec/lain/frontend/decorators/provider_retry_spec.rb:20`, `spec/lain/prompt/slot_journal_spec.rb:71`,
`spec/lain/review/critique_spec.rb:250`, `spec/lain/session_record/scribe_spec.rb:84`,
`spec/lain/session_record/salvage_spec.rb:456`, `spec/lain/isolation/merge_coordinator/spool_spec.rb:151`,
`spec/lain/bench/session/lineages_spec.rb:50`, `spec/lain/status_feed/reading_spec.rb:191`,
`spec/lain/tripwire/ledger_spec.rb:73`, `spec/lain/shell/executable/fresh_spec.rb:612`, and the lib reader each one
names (found per example by reading the branch its record takes).

The disclosure arms:
- lib: `lib/lain/toolset/disclosure.rb`, `lib/lain/toolset/disclosure/deferred.rb`,
  `lib/lain/toolset/disclosure/upfront.rb`, `lib/lain/tools/tool_search.rb`, `lib/lain/bench/disclosure_sweep.rb`
  (delete); the comments at `lib/lain/bench/arm_tasks.rb:140`, `lib/lain/tool.rb:65-66`,
  `lib/lain/bench/decider_sweep.rb:10` and `lib/lain/agent/tool_runner.rb:477`
- spec: `spec/lain/bench/disclosure_sweep_spec.rb`, `spec/lain/tools/tool_search_spec.rb`,
  `spec/lain/toolset/disclosure_spec.rb`, `spec/lain/toolset/disclosure/deferred_spec.rb` and
  `spec/fixtures/bench/disclosure/` (delete); the 3 rows of `spec/lain/review/deletability_spec.rb` (`disclosure` at
  `:223`, `tool_search` at `:251`, `disclosure_sweep` at `:266`) and their entries in `KEYS` at `:298`, with the
  comments at `:239`, `:349` and `:685`; `spec/support/tool_registry.rb:133`;
  `spec/tool_bounds_discipline_spec.rb:353-360`; `spec/lain/tools/parallel_safety_spec.rb:50-51`, `:73`, `:78`;
  `spec/lain/tools/side_effects_spec.rb:40`; `spec/lain/bench/decider_sweep_spec.rb:7` and `:23`
- fixture comments: `spec/fixtures/bench/arm_sweep/unknown_prompt.yml:6`,
  `spec/fixtures/bench/decider/missing_arm_answer.yml:6`
- `Approval::Disclosure` (`lib/lain/approval/disclosure.rb`) is a different, live class and stays.
- Left alone on purpose: the knob text at `lib/lain/friction/report.rb:46` ("see the disclosure sweep") and the
  recorded reply that quotes it in `spec/fixtures/vcr_cassettes/e2e/improve_notice.yml:162`. Changing the string
  would force a cassette re-record, so the card logs the pair in the Execution log for T9 instead.

Kept on purpose, though they look like scaffolding (standing guards): `spec/lain/forge/gh/spawn_site_spec.rb`,
`spec/lain/cli/improvements_spec.rb:698`, every `*_discipline_spec.rb` but the one above,
`spec/lain/landing_calls_spec.rb`, `spec/lain/isolation/checkout_calls_spec.rb`, `spec/lain/tools/subagent_spec.rb:6077`,
`spec/lain/agent_spec.rb:3598`, `spec/lain/epic/signoff_queue_spec.rb:150`, `spec/lain/frontend/neovim_spec.rb:149`,
`spec/lain/journal_spec.rb:1232`, `spec/lain/sensitivity_spec.rb:1580-1600`, and the refusals that name the rewrite
command (`spec/lain/epic/signoff_queue_spec.rb:577`, `spec/lain/forge/local_landing_spec.rb:505`, the format-2
refusals in `spec/lain/bench/session/loader_spec.rb` and `spec/lain/cli/resume/selector_spec.rb`), plus
`spec/lain/memory/project_store_spec.rb:434` and `spec/lain/seams/memory_provenance_spec.rb:49`, since durable memory
rows are not session journals.

**Reuse:** `git grep -w <name> -- lib spec bin exe` as the dead-code test for each unit; ROADMAP item 24's own
"confirm each is still needed" line.
**Shared-file wiring:**
- `docs/devs/architecture.md:2086`: drop `disclosure_sweep.rb` from the sweep list and say 4 sweeps.
- `ROADMAP.md`, item 24 (around `:1386-1395`): record that the tool-disclosure arms were deleted on 2026-12-25, as
  chunk 13 had ruled.
- `planning/qa/README.md:761` (`:755` at HEAD): drop the `Toolset::Disclosure, both arms` entry. Waits for the
  user's edits.
- `docs/devs/toolchain-traps.md:270`: retire the flake name `the deletion map booting without a capability still
  loads with disclosure_sweep and everything it forces removed`.
**Reachable from:** none: the card only deletes. Each deleted unit has no production construction site at HEAD
(`git grep`), and each deleted example guards code already gone.

**Acceptance criteria**

```gherkin
Scenario: the deleted units are gone and nothing names them
  Given the tree after this card
  When git grep searches lib, spec, bin and exe for ShellArm, DisplayPath, ToolSearch, DisclosureSweep and Toolset::Disclosure
  Then only Approval::Disclosure and history documents match

Scenario: a revoke still bites whatever its line says
  Given a grants file whose last line is a plain journal record carrying a revoke of a held grant
  When the grant is asked for again
  Then it is not granted

Scenario: a locked approvals file says so without a wall clock
  Given an Approved list whose lock another process holds past its deadline
  When a change is approved
  Then its trouble is locked and the change is kept in memory

Scenario: the deletion map still loads without each remaining capability
  Given deletability_spec with the disclosure rows removed from its map and KEYS
  When it boots the tree without each remaining row
  Then every remaining row still loads, and the map and KEYS agree
```
Spec files: `spec/lain/sandbox/grants_spec.rb`, `spec/lain/sandbox/packages/approved_spec.rb`,
`spec/lain/review/deletability_spec.rb`

**Stop and report if:**
- An old-record field is also left out by a fresh record (the writer can omit it): that example is not about old
  records, so it stays, and the card says which.
- A lib branch serves a durable memory row or a refusal that names a rewrite command: keep it.
- `lib/lain/agent/tool_runner.rb:477`'s reason (per-runner name lookup because deferred disclosure adds tools
  mid-session) was the only reason for that lookup's shape: rewrite the comment with the reason that still holds, or
  report that none does; T10 later edits the same file.
- Any example in the 19 turns out to be the only test of a live behavior (its title says one thing, its body pins
  another): keep that half and say so.

### T5: Cut the opt-in tiers from 9 to 6          [risk: medium]

**Depends on:** none
**Files:**
- `spec/spikes/async_shellout_spike_spec.rb`, `spec/spikes/async_shellout_flood_spec.rb`,
  `spec/spikes/effects_fiber_spike_spec.rb` (delete; their answers are in `docs/devs/concurrency.md`)
- `spec/support/tags.rb` (the `:spike` block at `:117-126`, the `:services` block at `:187-204`, the `:live` block and
  `LIVE_ENABLED` at `:110-116` and `:238-248`, and the header lines `:14-15`, `:29`, `:167`)
- `spec/support/ollama_tag.rb` (the comments at `:63` and `:81` that name `:live`)
- `spec/lain/isolation/compose_spec.rb` (delete the `:services` block at `:406-`; edit the header at `:16`)
- `spec/lain/isolation/db_index_spec.rb` (delete the `:services` block at `:241-`; edit the header at `:10`)
- `spec/lain/cli/isolation_backend_spec.rb` (delete the `:services` block at `:511-`; edit the comment at `:416`)
- `spec/support/network_access.rb:6` and `spec/support/webmock_configuration.rb:10` (the comments that name `:live`)
- `spec/network_posture_spec.rb` (fold any `:live` permit example into the `:api_integration` one)
- `spec/lain/grader/rubric_spec.rb` (delete the `:live` block at `:73-` and the header at `:11`)
- `spec/lain/provider/anthropic_recorded_spec.rb` (retag the block at `:38` as `:api_integration`; comments `:8`, `:35`)
- `spec/lain/bench/live_record_spec.rb` (retag `:9`; comment `:7`)
- `spec/lain/bench/live_replay_spec.rb` (retag `:98`; comments `:8`, `:95`)
- `spec/lain/cli/pane_command_spec.rb:441` (drop `LAIN_LIVE` from the excluded list)
- `lib/lain/cli/pane_command.rb:222` (drop `LAIN_LIVE` from the comment)

**Reuse:** the `:api_integration` gate in `spec/support/tags.rb`, whose predicate is already the same
"env var and `ANTHROPIC_API_KEY`" test; the dated entries in `docs/devs/concurrency.md`.
**Shared-file wiring:**
- `CLAUDE.md:51`: "Six tiers are excluded by default (`:api_integration`, `:core`, `:slow`, `:ollama`,
  `:ollama_cloud`, `:llama_server`)".
- `docs/users/configuration.md:66`: drop `LAIN_SPIKE` from the row.
- `docs/devs/concurrency.md`: `:73`, `:197`, `:249`, `:369`, say the spikes were deleted on 2026-12-25 and the dated
  measurements stand.
- `.rubocop.yml:28-31`: the top-level `spike/` exclude stays, since it is a different directory; drop only the claim
  that `.rspec` filters a `spike: true` tag, which `.rspec` at HEAD does not do.
**Reachable from:** `spec/spec_helper.rb:48` loads `spec/support/tags.rb`, whose `filter_run_excluding` calls are
what every `bundle exec rspec` and `rake pspec` run obeys.

**Acceptance criteria**

```gherkin
Scenario: the old tier names are gone
  Given the tree after this card
  When git grep searches spec, lib, bin, docs and CLAUDE.md for LAIN_SPIKE, LAIN_SERVICES, LAIN_LIVE and the spike, services and live tags
  Then nothing matches outside history documents and the runtime census sample text

Scenario: the folded live blocks run only under the integration switch
  Given LAIN_INTEGRATION unset
  When bundle exec rspec runs the bench record, live replay and recorded Anthropic specs
  Then their real-API examples are excluded and the run's summary says how to opt in

Scenario: a default run's example count moves by the deleted examples only
  Given the dry-run example count before this card
  When the dry run is repeated after it
  Then the count is unchanged, since every deleted example was excluded by default
```
Spec files: `spec/network_posture_spec.rb`, `spec/lain/bench/live_record_spec.rb`, `spec/lain/cli/pane_command_spec.rb`

**Stop and report if:**
- `spec/network_posture_spec.rb` pins the `:live` permit by name: fold its example into the `:api_integration` one.
- `spec/lain/runtime_census_spec.rb:24` (`exclude {live: true}`) fails: it is fixture text for the census parser and
  stays, so report what read it as a live tag.
- `spec/lain/test_layout_spec.rb:47-50` uses `spec/spikes/**` only as sample data; if anything reads the real
  directory, report it.
- The excluded list at `pane_command_spec.rb:441` is checked against the names lib comments mention, and dropping
  `LAIN_LIVE` there makes it fail: the list mirrors comments, so fix both sides.

### T6: Add shared spec helpers and apply them across spec/          [risk: medium]

**Depends on:** T3
**Files:**
- `spec/support/in_tmpdir.rb` (new) and `spec/in_tmpdir_spec.rb` (new)
- `spec/support/offline_backend.rb` (new) and `spec/offline_backend_spec.rb` (new)
- `spec/support/seed_repo.rb` (add `SeedRepo.into`, new and public, built on the private `copy_into` at `:127`; add
  the git helper) and `spec/seed_repo_spec.rb`
- `spec/support/sandbox_chat.rb` (`backend_over` at `:44` goes, replaced by the stand-in)
- `spec/support/gap_share.rb` (delete; inline into `spec/lain/rust/bm25_spec.rb`)
- `spec/support/parked_approvals.rb` (delete; inline into `spec/lain/approval/parked/multi_pending_spec.rb`)
- `spec/support/role_session.rb` (delete; inline into `spec/lain/bench/session/lineages_spec.rb`)
- `spec/support/isolated_config_home.rb` and `spec/support/isolated_state_home.rb` (delete; merged into
  `spec/support/isolated_xdg_homes.rb`, new)
- `spec/support/home_swap.rb` (delete); `spec/lain/grader/test_harness_spec.rb` and
  `spec/lain/isolation/verifier/command_spec.rb` move from `with_home` to `with_env`. `with_home` also pins
  `MISE_DATA_DIR` to the real one, so each call passes both `HOME` and `MISE_DATA_DIR`, and the example asserts
  `Dir.home` is the spec's, as `home_swap.rb:10` does today
- `spec/isolated_home_spec.rb` (a criterion file: update it if it names the merged support files)
- The offline Backend sites, re-measured at HEAD as 39 files and 45 `Class.new(Lain::CLI::Backend)` sites (among them
  `spec/journal_routing_discipline_spec.rb:53`, `spec/lain/approval/judged_spec.rb:292`, `spec/lain/cli/repl_spec.rb:334`,
  `spec/lain/cli/wiring_spec.rb`, `spec/lain/cli/wiring/toolset_build_spec.rb`, `spec/lain/cli/chat_launch_spec.rb:1161`,
  `spec/lain/middleware/parsed_command_spec.rb:163`, `spec/lain/frontend/neovim_buffers_spec.rb:500`, 27 under
  `spec/lain/seams/`), and the `backend_over` users `spec/lain/isolation/worktree_spec.rb` and
  `spec/lain/seams/skill_spawn_inbox_spec.rb`
- The seed-repo git wrappers and `cp_r SeedRepo.at` sites, re-measured as 85 files (102 files define a `git` helper
  or wrap `SeedRepo.git`, 188 name `SeedRepo`)

**Reuse:** `spec/support/socket_tmpdir.rb` (the shape of a tmpdir helper and its cleanup), `spec/support/with_env.rb`,
`spec/support/spec_cleanup.rb`, `SeedRepo.git` (`spec/support/seed_repo.rb:116`), `SeedRepo.copy_into` (`:127`).
**Shared-file wiring:** none
**Reachable from:** `spec/spec_helper.rb:48` loads each helper; the stand-in subclasses `Lain::CLI::Backend`, whose
`#initialize` requires `root:` (`lib/lain/cli/backend.rb:202`).

The codemod gates above apply to every batch of this card.

**Acceptance criteria**

```gherkin
Scenario: a group's tmpdir is real-pathed and removed
  Given an example group that calls in_tmpdir(:@dir)
  When an example runs and finishes
  Then @dir was a real path to an empty directory during the example and does not exist after it

Scenario: the offline backend needs a root
  Given OfflineBackend.over a mock provider with no root
  When it is built
  Then it raises an ArgumentError naming root

Scenario: a seed repo is copied into a directory on main
  Given SeedRepo.into(dir, files)
  When git reads the copy's branch
  Then it is main and the files are committed

Scenario: the merged XDG isolation still holds
  Given the suite's support files loaded
  When a spec reads XDG_CONFIG_HOME and XDG_STATE_HOME
  Then each names a spec-owned temporary directory and neither is the developer's own
```
Spec files: `spec/in_tmpdir_spec.rb`, `spec/offline_backend_spec.rb`, `spec/seed_repo_spec.rb`,
`spec/isolated_home_spec.rb`

**Interface**

```ruby
module InTmpdir
  module Group
    # Always real-pathed, because macOS hands out /var paths that resolve under /private.
    def in_tmpdir(ivar = :@dir, prefix: "lain-spec") = ...
  end

  module Example
    # @yieldparam dir [String]
    def in_tmpdir(prefix: "lain-spec", &) = ...
  end
end

module OfflineBackend
  # root: has no default, because a Dir.pwd default reads the real checkout.
  # @return [Lain::CLI::Backend] whose provider is the one given
  def self.over(provider, root:, options: {}) = ...
end

module SeedRepo
  # @return [String] dir, a copy of the seed with files committed, on main
  def self.into(dir, files) = ...
end

module SeedGit
  # @return [String] stripped stdout
  def seed_git(dir, *args, input: nil) = ...
end
```

**Stop and report if:**
- A Backend site relied on the `root: Dir.pwd` default (`journal_routing_discipline_spec.rb`, `repl_spec.rb`,
  `child_read_scope`, `parsed_command_spec.rb`): it was reading the real checkout, so name each one before passing an
  explicit root.
- A `git` wrapper asserts on the commit message text (`"work on #{files.keys}"`, `"#{id} work"`) or returns the
  `Shell::Out`: leave it local.
- A spec reads `IsolatedConfigHome::DIR` or `IsolatedStateHome::DIR` by name (none at HEAD).
- `spec/lain/bench/session/lineages_spec.rb` inherits `RoleSession`'s Agent-splatting helper; T10 edits it there, so
  keep the helper's shape and note it for T10.
- `spec/isolated_home_spec.rb` or `spec/repo_as_fixture_spec.rb` goes red on the new support files.

### T7: Drop redundant coverage in the new and old specs          [risk: high]

**Depends on:** T6
**Files:**
- `spec/lain/cli/tool_guard_spec.rb`, `spec/lain/cli/switchboard_spec.rb`
- `spec/lain/seams/sandbox_egress_spec.rb`, `spec/lain/seams/first_contact_spec.rb`,
  `spec/lain/seams/leased_sandbox_spec.rb`, `spec/lain/seams/sandbox_threat_model_spec.rb`,
  `spec/lain/seams/sandbox_gate_spec.rb`, `spec/lain/seams/contained_approval_spec.rb`
- `spec/lain/sandbox/exec_spec.rb`, `spec/lain/sandbox/grants_spec.rb`, `spec/lain/sandbox/packages_spec.rb`,
  `spec/lain/sandbox/run_later_binds_spec.rb`, `spec/lain/sandbox/nested_repos_spec.rb`,
  `spec/lain/sandbox/caches_spec.rb`, `spec/lain/sandbox/caches/pre_commit_seed_spec.rb`
- `spec/lain/tools/bash_spec.rb`, `spec/lain/session_record_spec.rb`

**Reuse:** the covering examples named in the table; `lib/lain/cli/tool_guard.rb:632-657`, the one mapping from a
`WrittenRuns` result that the upper 2 levels of the written-code tests share.
**Shared-file wiring:** `docs/devs/toolchain-traps.md`: a dropped example named there as a flake, live or retired,
  has its name updated in the same commit.
**Reachable from:** none: the card only removes examples. Every guarded lib line keeps at least 1 example per path,
which the gate proves.

Rules:
- A drop is allowed only where it saves a spawn, bwrap, uv or Wiring run, or where its covering example sits in the
  same file. A candidate that passes neither stays, and the table marks it kept.
- The card holds the table below, completed with the guarded lib line of each row before any drop lands.
- The gate: unwire each guarded line (mtimes stamped, `ensure` restore, exact-count score), and at least 1 kept
  example per path must go red.
- Kept by name: `spec/lain/seams/leased_sandbox_spec.rb:225`, `:232` and `:284`;
  `spec/lain/shell/executable/run_files/python_builds_spec.rb:231`; the key-type rows of
  `spec/lain/sandbox/toolchains_spec.rb:452-470`.
- Opus review.
- Kept by the rule, before the card starts: the `status_feed_spec.rb`, `cli_spec.rb:88-142`, review and survey, and
  `python_builds_spec.rb` 203-311, 372 and 379 rows. Their covering examples sit in other files and they save no
  spawn, bwrap, uv or Wiring run. This narrows the draft's bullet for status_feed, cli_spec and review/survey, and the
  card records that in the Execution log. The `packages_spec.rb:647` and `nested_repos_spec.rb:896` rows stay
  candidates.

Candidate table (from `spec-audit-value.md` and `older-audit-value.md`; the guarded lib line is filled in by the card):

| Dropped | Covering | Rule it meets |
|---|---|---|
| `tool_guard_spec.rb` 2533, 2544, 2679, 2364, 2377, 2566, 2637, 2606 | `run_files_spec.rb` 998, 1044, 970, 1238, 1246, 1065, 1156; `git_environment_spec.rb:203` | saves a Wiring run, to confirm |
| `tool_guard_spec.rb:3199-3235` | same file, 2806, 2828, 2853, 2893, 2919 | same file |
| `tool_guard_spec.rb` 2026, 2043 (keep 2016, 2035) | `run_files_spec.rb` 99, 124, 140 | to confirm |
| `tool_guard_spec.rb:3010-3108`, all but 2 rows each way and 1 unreadable row (keep 3110) | `test_runner_spec.rb` 53 to 364 | to confirm |
| `tool_guard_spec.rb:3574` | same file, 3565 | same file, and a real `uv sync` |
| `switchboard_spec.rb` 2430-2455, 2553-2643, 1982, 2009, 2091 (keep 1 form per routing cell) | `tool_guard_spec.rb` 3225, 2828, 3002-3122, 2043, 3639 | Wiring run |
| `python_builds_spec.rb` 372, 379 | `python_builds/locations_spec.rb` 60, 53 | kept: other file, no spawn |
| `python_builds_spec.rb` 203, 247, 255, 262, 272, 304, 311 | `python_builds/workspace_spec.rb` 82, 61, 143, 91, 127 | kept: other file, no spawn |
| `seams/sandbox_egress_spec.rb:164-204` | `seams/first_contact_spec.rb` 144, 186, 113, 223 | bwrap and curl runs |
| `seams/first_contact_spec.rb` 131, 156, 173, 223 (keep 113, 144, 186, 196, 231) | `sandbox/first_contact_spec.rb` 196, 238, 246, 85 | Wiring run |
| `seams/sandbox_egress_spec.rb:109-137` (keep 1 row), `:157` | `sandbox/proxy/floor_spec.rb` 25, 32, 40; `proxy/server_spec.rb:642` | spawns |
| `seams/leased_sandbox_spec.rb` 79, 245, 252, 298 | `sandbox/exec_spec.rb` 105, 112, 116; `sandbox/units_spec.rb:288` | bwrap and worktree |
| `sandbox/exec_spec.rb:116` | same file, 38 | same file |
| `seams/sandbox_threat_model_spec.rb:155-168` (its 1 new line moves) | `sandbox/grants_spec.rb:69` | seam setup |
| `seams/sandbox_gate_spec.rb:193-209` (keep 1 row) | `sandbox/policy/secrets_spec.rb`, the rows T2 moved from `policy_spec.rb:1273` and `:1286` | Wiring builds |
| `sandbox/packages_spec.rb:647` | `packages/approved_spec.rb:279` | to confirm |
| `run_later_binds_spec.rb` 63 and 71 (merge) | each other | same file |
| `run_later_binds_spec.rb:162-178` | `nested_repos_spec.rb` 100, 759 | to confirm |
| `run_later_binds_spec.rb:1204` | same file, 1189 | same file, and sleeps |
| `caches_spec.rb:312-319` | `caches/cargo_seed_spec.rb` 59, 163, 47 | to confirm |
| `caches_spec.rb:289-296` (a call-sequence mock) | same file, 261-266 | same file |
| `caches/pre_commit_seed_spec.rb:489-516` | same file, 524-538 | same file |
| `nested_repos_spec.rb:896` | `run_later_binds_spec.rb:153` | to confirm |
| `status_feed_spec.rb` inbox 456, 467, 493, 505, 367, 375; fleet 288, 300, 324, 334; mode 1827, 1835, 1847, 1858, 1916, 1923; publishing 2260, 2311, 2284, 2210 | `status_feed/inbox_spec.rb`, `fleet_spec.rb`, `mode_state_spec.rb`, `publication_spec.rb` | kept: other files, no spawn |
| `cli_spec.rb:88-142` | `cli/backend_spec.rb` 48, 54, 73, 86, 1740, 1745, 1750 | kept: other file, no spawn |
| `command/review_spec.rb` 319-323, 356-360, 362-368; `command/survey_spec.rb` 289-294, 335-342 | `command/args_spec.rb` 55, 64, 70 | kept: other file, no spawn |
| `tools/bash_spec.rb` 587, 594 | same file, 601 | same file, 2 shell spawns |
| `tools/bash_spec.rb:639` (keep its encoding check) | same file, 843 | same file |
| `session_record_spec.rb:163` | same file, 99 | same file |
| `seams/contained_approval_spec.rb:154-164` | same file, 386-396 | same file, 1 bwrap run |

**Acceptance criteria**

```gherkin
Scenario: every guarded path still has a red example
  Given the table's guarded lib lines
  When each line is unwired in turn, with mtimes stamped and the tree restored after
  Then at least 1 kept example per path goes red, and the example count of each run equals the baseline

Scenario: the kept-by-name examples survive
  Given the card's commits
  When the 3 leased_sandbox examples, python_builds row 231 and the toolchains key rows are looked up by name
  Then each is still present and green
```
Spec files: `spec/lain/cli/tool_guard_spec.rb`, `spec/lain/seams/leased_sandbox_spec.rb`,
`spec/lain/sandbox/toolchains_spec.rb`

**Stop and report if:**
- An unwired guarded line turns no kept example red: restore the dropped example that did, and record the row as kept.
- `Isolation::Leases#holding`'s `ensure` (`lib/lain/isolation/leases.rb:344`) does not stop the unit when a block
  raises: `leased_sandbox_spec.rb:225` is then the only test of it, which is why it is kept.
- A dropped example is named in `docs/devs/toolchain-traps.md` as a live or retired flake: update the name in the same
  commit through a shared-file diff.
- `switchboard_spec.rb`'s routing loops at 2340-2660 hold a cell no `tool_guard_spec.rb` row reaches.

### T8: Run 1 codemod pass over all of spec/          [risk: medium]

**Depends on:** T7, and the spike under Codemod gates
**Files:** spec files under `spec/` only, batched by top-level subtree under `spec/lain/` (about 20 to 30 commits):
- `in_tmpdir` for the safe tmpdir shapes: 2,006 sites in 685 files by the audit's count;
- a hash-form `where` for literal row loops that sit outside an `it` and generate one `it` per row: of the audit's
  843 loops in 337 files, only that kind. A loop inside 1 `it` is excluded, since converting it would change the
  example count.
The codemod script itself lives in the scratchpad and is not committed.

**Reuse:** `InTmpdir` from T6, `rspec-parameterized` from T2, Prism for the parse and re-parse.
**Shared-file wiring:** `docs/devs/toolchain-traps.md`: any flake name a batch changes, in that batch's commit.
**Reachable from:** `spec/spec_helper.rb:48` loads `InTmpdir` and `parameterized.rb`; every rewritten site is an
example the suite already runs.

The pass leaves alone: row loops inside an `it`, loops whose generated example is a flake name on the
`docs/devs/toolchain-traps.md` list, blocks that set an ivar used elsewhere, `socket_tmpdir` sites, ENV or TMPDIR swaps, `ensure`
cleanups, `around` blocks whose nesting would move, and rows that read a `let`, `subject`, ENV, the disk or
`described_class`, or hold a path or a secret. If the spike finds fewer than half the sites safe, the card shrinks to
the safe subset.

**Acceptance criteria**

```gherkin
Scenario: a batch changes the shape and nothing else
  Given a batch's files before and after the codemod
  When Prism re-parses both and rspec lists every full description in a dry run
  Then the only parse differences are the intended replacements
  And each file's example count is unchanged and each old full description maps to exactly 1 new one

Scenario: a mutated subject still goes red in a converted file
  Given the spike's subtree and the first 2 batches
  When a sample of guarded lib lines is mutated with mtimes stamped
  Then the converted examples go red as the originals did, at the same example count
```
Spec files: the batch's own files; the gates are run by the card and recorded in the Execution log.

**Stop and report if:**
- The spike finds fewer than half the sites safe: shrink to the safe subset and record the counts in Spike findings.
- A batch's example count moves, or an old description maps to no new one or to 2: the codemod merged or split an
  example. The commit body's old-to-new name list must account for every renamed `where` example.
- A converted `where` row reads a `let` or `subject` the classifier missed (the row is evaluated at definition time
  and raises or freezes a stale value).
- `bin/runtime-census --record`, run after every 5 batches, shows a file over its ceiling: the shape cost time, so
  revert that file.

### T9: Collect the run's out-of-card flags          [risk: medium]

**Depends on:** T8
**Files:** decided by the run. Each flag raised during T1 to T8 in a file outside its card's Files is listed in the
Execution log with its file and line, and this card edits exactly those files. Also
`spec/lain/review/deletability_spec.rb` for the check below.
**Reuse:** the review notes in the Execution log.
**Shared-file wiring:** as each flag needs, listed in the card's handback.
**Reachable from:** per flag, the production site the flag names.

It gets 1 review round, so the plan ends. The logged items include T4's `lib/lain/friction/report.rb:46` knob text
and its cassette, `spec/fixtures/vcr_cassettes/e2e/improve_notice.yml`, which stay unless a re-record is cheap. It also checks that `deletability_spec`'s other capability rows (`thread`,
`docent`, `submit`, `github_pr`) are still true after T4.

**Acceptance criteria**

```gherkin
Scenario: the remaining deletion rows still describe the tree
  Given deletability_spec's thread, docent, submit and github_pr rows
  When the deletion map boots the tree without each of them
  Then each boot loads, and each row's files and edits still exist at their paths

Scenario: every logged flag is closed
  Given the Execution log's list of out-of-card flags
  When the card lands
  Then each flag is fixed or recorded as deferred with its reason
```
Spec files: `spec/lain/review/deletability_spec.rb`

**Stop and report if:**
- A flag is a product call (it changes what a user sees or what the boundary allows): defer it, do not fix it.
- A flag's file is in T10's Files: hand it to T10 instead of editing it here.
- A deletability row names a file T4 deleted.

### T10: Give Agent collaborators, not its own parts          [risk: high]

**Depends on:** T9
**Files:**
- `lib/lain/agent.rb` (the new `#initialize`; delete `model_caller:` and `tool_runner:`, `wire_callers`,
  `resolve_collaborators`, `written`, `refuse_double_wiring`, `refuse_clash`, `refuse_explicit_nil`, `labelled`, and
  the `INGREDIENTS`, `KEYWORDS`, `OMITTED` and `MISSING_PROVIDER` constants; `built_accounting` goes,
  since the `accounting:` default builds the same thing; `built_model_caller` and `built_tool_runner` become private
  builders over the injected values)
- `lib/lain/agent/instrumentation.rb` (delete `.resolve`, `.refuse_unknown`, `.collaborator_keywords`, `.labelled`,
  and `BOTH_STYLES`, `UNKNOWN` and `NO_VALUE`)
- `lib/lain/agent/tool_runner.rb` (delete `.refuse_foreign_toolset` and `.refuse_mute_runner`, and any reader left
  with no lib caller; refuse a nil `handler:`)
- The 8 lib call sites: `lib/lain/bench/arm_sweep/recordings.rb:91`, `lib/lain/bench/live_replay.rb:87`,
  `lib/lain/bench/planted_claims.rb:118`, `lib/lain/bench/variance_fixtures.rb:121`, `lib/lain/cli/improve.rb:331`,
  `lib/lain/cli/wiring.rb:591` (and the helpers it splats: `sourced`, `shown`, `snapshotting`, and `backing` at
  `:655-674`, which returns `spend: backend.attachment.spend` today and will return
  `accounting: Agent::Accounting.new(journal: telemetry.journal, spend: backend.attachment.spend)` instead),
  `lib/lain/consolidation.rb:158`, `lib/lain/tools/subagent.rb:2355`
- The splatting helpers: `spec/support/core_graph.rb`, `spec/support/mock_recording.rb`,
  `spec/support/recorded_spawn_session.rb`, `spec/support/shared_examples/provider_parity.rb:70` (`parity_agent`'s
  `**overrides`), and the helper T6 inlined from `role_session.rb` into `spec/lain/bench/session/lineages_spec.rb`
- Specs: `spec/lain/agent/instrumentation_spec.rb` (the `.resolve` group at `:114-`), `spec/lain/agent_spec.rb` (the
  2-style blocks at `:3193-3604`: the clash tables, the digest parity across styles, the instrumentation clashes and
  `wire_callers`; keep `:3598-3603`, which keeps the collaborators off the public surface, and rewrite `:3581-3590`
  over `provider:` and `accounting:`), `spec/lain/agent/tool_runner_spec.rb:708-736` (the `.refuse_foreign_toolset`
  group, deleted whole)
- The spec files that pass the removed keywords to `Agent.new` (91 name `Agent.new` at HEAD; the draft counted about
  109 with the helper callers), re-measured at the start

**Reuse:** `Agent::Instrumentation`'s all-Null defaults (`lib/lain/agent/instrumentation.rb:5-17`),
`Agent::Accounting` (`lib/lain/agent/accounting.rb:54`), `Agent::TransportRetry`, `Effect::Handler::Live`,
`Tools::Subagent#child_accounting`, the 2 bench sites that already pass `instrumentation:`
(`lib/lain/bench/cli/run_recorder.rb:199`, `lib/lain/bench/spawn_seam.rb:146`).
**Shared-file wiring:** `docs/devs/architecture.md`: the Agent construction paragraph, if it names the 2 styles or
`INGREDIENTS` (`git grep` it first).
**Reachable from:** `CLI::Wiring#agent_over` (`lib/lain/cli/wiring.rb:589`) builds the chat's Agent;
`Tools::Subagent`'s `spawn_agent` (`lib/lain/tools/subagent.rb:2353`) builds each child's, passing
`accounting: child_accounting(chain, spend)`.

The injected collaborators are `provider:` (now required), `handler:`, `instrumentation:`, `accounting:` and
`retrying:`. Agent builds `ModelCaller` and `ToolRunner` privately from them and its own state, so a foreign toolset
cannot happen. `instrumentation:` is the only way to pass the journal and the middleware; the `**instrumented` splat
goes, so Ruby's own unknown-keyword error returns. Plain defaults with Null Objects replace `OMITTED`.

**Acceptance criteria**

```gherkin
Scenario: a typo in a keyword is Ruby's own error
  Given Agent.new with a misspelt keyword such as providr
  When it is called
  Then Ruby raises ArgumentError naming the unknown keyword

Scenario: an Agent without a provider cannot be built
  Given Agent.new with a toolset and a context and no provider
  When it is called
  Then Ruby raises ArgumentError for the missing keyword provider

Scenario: a nil handler is refused by name
  Given Agent.new with handler nil
  When it is built
  Then it raises an ArgumentError that names handler, and no tool runs

Scenario: the chat's journal and middleware arrive through 1 value
  Given CLI::Wiring building the chat's Agent with an Instrumentation holding a journal and a tool middleware
  When the Agent runs 1 tool call
  Then the journal records the turn and the tool middleware saw the call

Scenario: a child's spend still counts against the chat's ceiling
  Given a chat built through CLI::Wiring with a spend ceiling, and a child spawned from it
  When the child spends tokens
  Then the chat's shared spend grows by the child's spend and the ceiling refuses past it

Scenario: every forwarded keyword is load-bearing
  Given each keyword Agent forwards into ModelCaller, ToolRunner or Accounting
  When its pass-through is removed with mtimes stamped and the tree restored after
  Then at least 1 example goes red, at the baseline example count

Scenario: the committed digests do not move
  Given the digest fixtures under spec/
  When the suite runs after the change
  Then every pinned digest is byte-identical to HEAD
```
Spec files: `spec/lain/agent_spec.rb`, `spec/lain/agent/tool_runner_spec.rb`, `spec/lain/cli/wiring_spec.rb`

**Interface**

```ruby
module Lain
  class Agent
    def initialize(provider:, toolset:, context:,
                   handler: Effect::Handler::Live.new,
                   instrumentation: Instrumentation.new,
                   accounting: Accounting.new(journal: instrumentation.journal),
                   retrying: TransportRetry.new(journal: instrumentation.journal),
                   round_budget: Tool::RoundBudget::NONE, before_effect: BeforeEffect::NONE,
                   judge_prefetch: Approval::JudgePrefetch::NONE, origin: CallContext::Origin::MAIN,
                   call_sources: CallContext::Sources::NULL,
                   timeline: nil, workspace: Workspace.empty, session: Session.new,
                   mailbox: Context::Mailbox::Null, budget: Budget.ceilings, progress: Progress::DEFAULT,
                   request_override: RequestOverride::None, snapshot_slot: SnapshotSlot.new, grace: 0,
                   context_window: ContextWindow.default, display: Channel::Null.instance, display_as: "lain",
                   line_mask: Sensitivity::LineMask.new, turn_landed: -> {}) = ...
  end
end
```

`spend:` goes: a caller that has one builds its `Accounting` with it, as `Tools::Subagent` already does.

`Instrumentation`'s own `refuse_explicit_nil` (`lib/lain/agent/instrumentation.rb:134`) calls `.labelled`: inline the
label there when `.labelled` goes, rather than keep the method.

**Stop and report if:**
- A lib or bin caller needs `spend:` without an `Accounting` of its own (`git grep 'spend:'` at the call sites).
- `CLI::Wiring#backing`'s `Accounting` journals somewhere other than the one the old `built_accounting` used
  (`@instrumentation.journal`, `lib/lain/agent.rb:638`): the chat's usage records would move, so report it.
- A pinned digest in `spec/` moves: the request or turn bytes changed, which this card must not do.
- `CLI::Wiring#agent_over`'s splatted helpers return a keyword the new signature no longer takes and no
  `Instrumentation` member names it.
- `bin/demo-supervision:94` or `:148`, or the example in `lib/lain/prompt/templates/role/meta_harness.md:48`, stops
  matching the new signature.
- A spec helper's splat (`spec/support/core_graph.rb`, `mock_recording.rb`, `recorded_spawn_session.rb`) mixes
  instrumentation members with collaborator keywords in one hash: split it at the helper, not at each caller.

## Integration checks

After T10 lands:
- `bundle exec rake pspec`, with nothing else running, and its example count checked against the expected count: the
  HEAD count less each card's logged deletions, plus T2's and T3's new examples.
- `bin/runtime-census --record`, then `--check`, so no file got slower than its ceiling.
- `bin/zeitwerk-census`.
- `bundle exec rubocop` (never `-A`).
- `bundle exec rake compile`, then `cargo test && cargo clippy --all-targets -- -D warnings`.
- `bin/spec-census`: it was already over its ceilings at HEAD (250 against 184, and 63 against 49). After T4 and T9,
  its ceilings are re-seeded to the measured counts in their own commit, saying why.
- `bin/lint-gherkin-docs planning/specs/spec-suite-cleanup.md` before the plan file is committed.
- The user's Q7 (Lima pass on the MacBook) and Q10 (final pass after the deletions) for
  `planning/specs/sandbox-first-boundary.md` are unaffected: no card touches `bin/lain-vm`, `bin/ci/check-vm`,
  `docs/users/lima.md` or any file under `planning/qa/scenarios/`; the removed fence flags have no Ruby caller, so the
  guest's sandbox argv is unchanged; and the only QA document edited is `planning/qa/README.md`, whose diffs wait for
  the user. Confirm with `git diff --stat 8c5684e95 -- bin/lain-vm bin/ci docs/users/lima.md planning/qa/scenarios`,
  which must be empty.

## Execution log

- Run started 2026-12-25. Base main at 8c5684e9512c93af8cc7ba77d9957cf1aed26517.
- Start state: nothing staged; the user's 13 modified tracked files and 79 untracked paths left alone; worktree nyotes/implement-readiness at ~/w/ir left alone. Snapshot in the session scratchpad, spc/start-state.md.
- Hook, checks, ratchet list, build outputs, locks and the wait-quiet pattern are unchanged from the sandbox-first run's log (planning/specs/sandbox-first-boundary.md, Execution log). Add to the ratchets: spec/lain/review/deletability_spec.rb is touched by T4.
- Landings run with LAIN_SPEC_WORKERS=8: at 6 the suite's memory cap killed it, and 12 leaves no desktop headroom.
- Worktree prefix: tmp/worktrees/spc-T<id>, branch card/spc-T<id>, TMPDIR=$HOME/tmp/lain/spc-T<id>.
- Memory 15 GB, about 8 available: at most 4 agents at once, landing counted as 1.
- No path needs user approval. planning/qa/README.md holds the user's uncommitted edits, so its diff waits.

### Events

- 10:51 | T1 | started | cut at d4f511d94
- 10:51 | T2 | started | cut at d4f511d94
- 10:51 | T5 | started | cut at d4f511d94
- T1 implementer: rust-implementer (sonnet). T2, T5: ruby-implementer (sonnet). Brief: spc/brief-common.md.
- T2 worktree: main added rspec-parameterized ~> 2.0 to Gemfile and ran bundle install there (2.0.1, binding_of_caller 2.0.0).
- 10:55 | T5 | handback | ruled: fix 3 stale :live comments in card
- 10:56 | T5 | review | wiring applied (CLAUDE.md, configuration.md, concurrency.md, .rubocop.yml); sonnet panel at medium
- 10:57 | T1 | review | wiring applied (.rubocop.yml 3 lines, toolchain-traps 2 names retired); qa/README.md:68 held for user; sonnet panel at medium
- Held for close-out: planning/qa/README.md:68 (T1) default arms are --confine off and --tripwire observe.
- 11:09 | spike | started | T8 codemod spike moved early, worktree spc-spike at d4f511d94; recount after T7
- Schedule ruling (user: parallelize where possible): explicit Files overlaps computed. After T4: T3 and T10 in parallel (no shared files). After T3: T6 and T7 in parallel (no shared files). T8 after T6, T7 and T10; T9 last. T10 lands before the codemod so T8 runs over the final tree.
- 11:26 | T5 | landed faf99b15d
- 11:28 | T1 | review | sonnet panel APPROVE-WITH-FIXES: 1 weak example to delete, 1 Rust wrapper to fold; sent to implementer
- 11:28 | T2 | handback | ruled: wrapper table over uv run and uv run -- only; frob is not transparent for known readers, its 13 lines stay as their own examples (all kept). Review next.
- 11:29 | spike | done | in_tmpdir 957/1992 safe (48%), where 326/724 (45%); bench subtree 1:1, counts unchanged, +30 lines net; findings in spc/spike/
- 11:34 | ruling | user: T8 runs both shapes on the safe subset; a little boilerplate is accepted where it reads better and in_tmpdir makes specs consistent. Note this in T8's commit bodies and Spike findings.
- 11:34 | ruling | user: T10 runs early, in parallel with T3 after T4 lands.
- 11:36 | T1 | hook red | 47504 examples, 1 failure: proxy server_spec 'leaves no descriptor and no thread of a call that spent its socket where a shutdown is refused' (wait_until 3s); green alone, 3 of 3 on base at seed 38976; REPEAT of the sandbox-first run's sighting -> F-card F1 at the end of this plan; relanding
- 11:36 | T2 | review | sonnet panel APPROVE, 2 NITs skipped (optional)
- 11:49 | T1 | landed d1cd852e2
- 11:49 | T2 | hook red | 47535 examples, 2 failures: (a) neovim/rpc_thread_spec 'attached to a live editor sends what was queued before a stop, never ending the stream under it, and reports no death' Lua Invalid buffer id -1, seed 9508; green 3 of 3 card and base; REPEAT of 2026-12-02 sighting -> F1. (b) seams/qa_sandbox_pane_resolution_spec 'starts a tmux server that holds no descriptor of the file its caller was handed' ENOENT readlink /proc fd (vanished fd race), seed 34003; green 3 of 3 base; first sighting, known fix shape -> F1. Relanding.
- F1 (owed, end of plan): fix 3 flakes: proxy server_spec 'spent its socket' (repeat), rpc_thread_spec 'sends what was queued before a stop' (repeat), qa_sandbox_pane_resolution 'holds no descriptor' (skip a vanished /proc fd entry).
- 11:54 | T2 | landed 58590ab54
- 11:54 | T4 | started | cut at 58590ab54
- 11:54 | schedule | T10 also touches the lineages_spec helper T6 inlines, so T10 starts after T4 beside T3, and its lineages_spec item waits for T6 (done in a fix round before review)
- 12:06 | T4 | handback | wiring applied (architecture.md, ROADMAP.md, toolchain-traps retire 1 name, cases.yml stale comment); qa/README.md:755 held for user; agent ran git checkout on its own 2 files (rule breach, harmless)
- Held for close-out: planning/qa/README.md:755 (T4) drop the Toolset::Disclosure, both arms bullet.
- 12:23 | T4 | hook red | 47409 examples, 114 failures: load 104.8 on 16 cores from another session's rake pspec (ruby 4.1.0, worktree tmp/worktrees/ruby-4.1, pid 716260) started after wait-quiet passed; 92 watchdog STARVED. 1 real T4 defect: question_spec still used be_multi after multi? was deleted (3 examples) -> fixed by main (arity eq MULTI), 56 green. Other 9 files untouched by T4; rerun alone once the other suite ends.
- 12:26 | T4 | rerun | 9 starved files + question_spec alone: 1238 examples, 0 failures; relanding
- 12:46 | T4 | hook red | 47386 examples, 26 failures, load up to 186: the ruby-4.1 session's back-to-back rake pspec again; all starved or timed out (cli_spec, host_box_spec subprocess waits) under load
- 12:46 | ruling | user: take turns by lock. land-queue.sh now holds ~/.local/state/lain/locks/suite.lock (the lock rake pspec takes) across the whole landing, with LAIN_SUITE_LOCK_HELD=1 only for the landing's own hook. Relanding T4.
- 12:47 | env | the ruby-4.1 session's suites always waited on the XDG suite lock; the load came from its unlocked builds (ruby 4.1 from source, nokogiri, cargo, full rubocop, zeitwerk-census). It now runs heavy steps under the same lock; its suite work is done.
- 12:54 | T4 | landed 961b999b9
- 12:54 | T3 | started | cut at 961b999b9
- 12:54 | T10 | started | cut at 961b999b9
- 13:03 | env | ruby-4.1 session asked to ff main to the Ruby 4.1.0 upgrade (user-approved there); replied go now, under gate + XDG suite lock. After it lands: switch land.sh and briefs to ruby@4.1.0, bundle install, rake compile in main.
- 13:04 | env | main fast-forwarded to Ruby 4.1.0 at c23e37e8d by the ruby-4.1 session; main bundle install + rake compile done under both locks; land.sh on ruby@4.1.0; brief reads the worktree's .ruby-version
- 13:12 | env | user: the ruby-4.1 session is closed
- 13:19 | T3 | handed back; no shared wiring; review spawned (sonnet, medium)
- 13:23 | T3 | review APPROVE-WITH-FIXES (substantive: include_bwrap_mount flag-blind; strace probe test cannot fail; caches growth; withhold context redaction; :pidns dropped as duplicate of :userns by ruling). Fix round 1 sent; 1 second review after
- 13:28 | T3 | fix round 1 done (5 items, 3 reds shown); second review by same reviewer, with a mount-order swap probe on caches
- 13:29 | T3 | second review APPROVE-WITH-FIXES: order guard lost at caches_spec:130 (other specs catch it); 1-line mechanical fix sent, main verifies
- 13:41 | base | T3 hook: suite green 47410/0, whole-tree rubocop red on Gemspec/RequiredRubyVersion from the Ruby 4.1 commit; target 4.0 probe = 7388 offenses; landing rv (cop off, reason in .rubocop.yml) then T3
- 13:49 | rv | landed 07d237a3c
- 13:49 | T3 | landed 510d5d447 (suite ran, runtime log 1586 files)
- 13:49 | T6 T7 | cut at 510d5d447
- 13:49 | T6 | started (sonnet), told to skip T10's 68 files and list overlaps
- 13:49 | T7 | started (opus, high), cover shown by mutant per drop; skip T10 files
- 13:50 | T7 | stopped on T6 conflict (11 of 17 files hold T6 sweep sites); plan already says Depends on T6, my parallel ruling read only explicit Files. Worktree removed; T7 re-cuts after T6 lands
- 13:51 | T10 | handed back (68 files, 11 lib); scope add: stale model_caller.rb comment; then Opus high review
- 13:52 | T10 | scope add done (ModelCaller#provider deleted, middleware reader comment rewritten); Opus high review spawned
- 13:59 | T6 | handed back (~100 files swept, 5 support files deleted, Dir.pwd stop: 14 sites named and made hermetic, accepted); asked for 1 clean re-run; toolchain-traps:422 wiring applied
- 14:00 | T6 | clean re-run 5893/0; vale on wiring (1 old warning at :345); sonnet medium review spawned
- 14:02 | T6 | review APPROVE-WITH-FIXES: realpath claim unpinned (symlinked TMPDIR spec), tombstone deleted, SeedRepo doc; scope add: 10 plain Backend root: Dir.pwd sites get spec roots (flagged junk not deferred). InTmpdir consumer is T8. Main verifies, re-check by reviewer only if diff grows
- 14:04 | T6 | fix round 1 verified by main (symlink red shown, 6118/0); 168 more Backend root: Dir.pwd sites in 51 files found by grep, moved to T8's codemod scope
- 14:37 | T6 | landing timed out in wait-quiet (1 matching process for 1800s; T10 reviewer's flock waiter was queued behind it, culprit not identified); wait-quiet now names blockers on timeout; relanding
- 14:43 | T6 | landed 434fbcca9
- 14:43 | T7 | cut at 434fbcca9
- 14:43 | T7 | started (opus, high)
- 14:49 | T10 | review APPROVE-WITH-FIXES, all mechanical (false nil-handler reason, WHAT comment, history docstring, 3 broken lambdas, record_run 2-style, accounted rename); rebased by patch onto 434fbcca9 as spc-T10b, clean; fix round 1 there also carries lineages_spec migration, role_session.rb delete, T6 overlap sites; main verifies
- 14:49 | F1 | adds Sandbox::Unit::None#for_lease missing (units.rb calls it; subagent spawn errors on a box without lain-fence), found by T10 review; tests first
- 14:58 | side | user asked for a lib/ survey of Agent-like construction patterns; read-only sonnet agent, report to scratchpad/lib-pattern-survey.md
- 14:58 | T10 | fix round 1 verified by main in spc-T10b (lineages red shown; 2893/0, 18189/0, ratchets 1264/0); accounted renamed books for ClassLength; offline_backend passes **backend; implementer's git rm --cached reset by main
- 15:00 | ruling | user: minimal nil guard in Agent#initialize over its collaborators, ArgumentError naming the nil ones; ToolRunner's own handler guard goes. Follow-up card T10n after T10 lands
- 15:01 | follow-up | user idea: later move Agent's nil guard to ActiveModel::Validations (validate! at end of initialize; presence uses blank?, so nil-only rule for collections). Goes in the plan's follow-ups at close-out
- 15:05 | T10 | landed 326462291 (suite ran, runtime log 15:05)
- 15:05 | T10n | cut at 326462291 (nil guard follow-up)
- 15:06 | T10n | started (sonnet): nil guard in Agent#initialize, ToolRunner handler guard deleted
- 15:10 | T10n | handed back; low risk, coordinator-verified (red 2 of 9, green 1305/0, ratchets 1264/0). instrumentation: nil still NoMethodErrors in a default expression when accounting/retrying are omitted; at construction, accepted for minimal
- 15:16 | T10n | landed dd8fecb9b (suite ran, runtime log 15:15)
- 15:29 | side | user asked: sent construction findings + survey path to the 'State machine candidates in lib/' session; asked it to keep off lib/lain/agent* and spec/ until close, heavy work under suite.lock
- 15:30 | ruling | user: the lib/ construction follow-up belongs to the state machine session now; no follow-up plan here. F1 keeps only the Unit::None for_lease bug fix, not widened
- 15:32 | T7 | handed back: 52 examples dropped in 15 files (+31 -449), 47 mutation runs; switchboard stop ruled by main: keeping 1 example per unreached cell matches the card's 'keep 1 form per routing cell'; Opus high review
- 15:43 | ruling | user: no recording timings in T8 (no pspec run every 5 batches); no regressions expected. T8 runs batch specs by path only, the landing hook's suite is the one full run. runtime-census --record stays a free copy of each landing's log
- 15:50 | T7 | review REQUEST-CHANGES: BLOCKER egress host-own row was the only cover of Floor's default own: source (mutant HOW); dead sandbox_chat keywords; 1-row loop; after-hook reasons. Agreed with main's switchboard ruling. Fix round 1 sent; reviewer re-checks HOW narrowly after (security path)
- 15:57 | T7 | re-check APPROVE-WITH-FIXES (HOW reds the restored row only); main applied the run_script ** nit (7/0, rubocop clean); T7 table kept in handback-T7.md for the log fold
- 16:02 | T7 | landed 66b22870b (suite ran, runtime log 16:02)
- 16:02 | T8 | split by subtree into T8a (cli, e2e, rubocop), T8b (top-level spec/*, spec/lain/*_spec.rb, seams), T8c (telemetry, frontend, sandbox, isolation, confine, exec), T8d (the rest); 1 landing each; cut at 66b22870b
- 16:03 | T8a T8b T8c T8d | started (sonnet x4), shared brief-T8.md
- 16:14 | T8b | handed back: 221 tmpdir + 30 where sites, 206 renames, 13 Dir.pwd sites; counts equal; last full run had 5 reds fixed after, so asked for 1 re-run + shorten names over 120. Codemod bug (:hook: symbol keys) relayed to T8a, T8c, T8d
- 16:16 | T8a | handed back: 155 tmpdir + 43 where, ~47 Dir.pwd sites, counts equal (cli 7096, e2e 76, rubocop 61), 4628/0; sonnet review spawned (review-T8.md shared brief)
- 16:17 | T8b | clean re-run 2860/0, mapping 1:1, 5 leaves shortened (19 full names over 120 from long parents, accepted); sonnet review spawned
- 16:20 | T8a | review APPROVE (mapping whole part, 3 mutants red, net +117 lines accepted boilerplate); queued
- 16:20 | T8b | review APPROVE-WITH-FIXES: report-only (106 names over 120, not 19; pairing positional, main spot-checked 6 pairs by row values, correct); @home root NIT left; queued after T8a
- 16:23 | T8c | handed back: 119 tmpdir + 76 where (4 reverts: 1 classifier miss define_method rebind, 3 name length), 332 renames, counts equal with LAIN_SLOW=1, 4452/0. Review waits until T8a/T8b landings release the locks
- 17:33 | env | box rebooted about 16:36 mid T8a hook; T8a and T8b not landed. Hook stash patch1798233807 held the user's 11 files (identical to the prior landing's stash); unwound T8a's staged paths and re-applied it; 13 user entries back. land.sh now drops .renames-* from a card's paths (T8a's had been staged)
- 17:33 | T8a T8b | relanding after reboot; T8d resumed by message
- 17:35 | T8c | reviewer stopped on a denial (rm -rf .git deny rule, step not needed: copies made without .git); told to continue without any rm, checking test ! -e .git instead. Not a laundering case: the denied action is not done by anyone
- 17:46 | T8b | hook red 47325/1: pane_listener_spec 'starts no program for a client that hangs up before it acknowledges the pid' (ESRCH reading /proc/<pid>/stat of an exited pid). Alone green, file 3/3 green at seed 3315 on base under exclusive locks. Repeat (file red in bottleneck F4 and sandbox-first T117): goes to F1. Relanding T8b
- 17:55 | T8a | landed 7c0ab3a5d
- 17:55 | T8b | landed 717ea4ecd (suite ran, runtime log 17:54)
- 17:59 | T8 | rename-pair check by row value: T8b's landed list 0 mispairs (206 lines); T8a's landed list (7c0ab3a5d body) has 4 mispaired HumanReplies EOF lines, the others flagged are escaped-quote false positives. Correction for the plan log: 'refuses the parked set when the read raises EOFError rather than returning nil' -> 'raised: "EOFError" refuses the parked set when the read raises that rather than returning nil'; same for Errno::EIO; 'lifts them and echoes the answer when a human typed "postgres"' -> 'what it says of the human line: "postgres" lifts them and echoes the answer when a human types that line'; same for "". T8c re-pairs by value before landing; T8d told the same; pair-check.rb runs on each list before its landing
- 17:59 | T8d | handed back: 461 tmpdir + 169 where, 19 Dir.pwd, 24019 before/after, 895 renames paired by value; 9571/0 changed set. It ran rm -f on an absent copy/.git earlier (now test ! -e)
- 18:00 | T8d | pair-check flags 36 of 895 (mostly escaped-quote false positives); sonnet review spawned with reboot-truncation check
- 18:00 | T8 | ruling: row labels that are inspect output (#<Encoding:... (autoload)>) drift between runs; SHOULD-FIX in T8c (sent) and T8d (told reviewer); checking landed T8a/T8b
- 18:01 | T8c | fixes verified by main (pair-check, no #< labels, 74 where); queued
- 18:06 | T8c | landed 8c0fe893d (suite ran, runtime log 18:06)
- 18:10 | T8d | review APPROVE-WITH-FIXES (lost row comments in 2 files, 2 Encoding inspect labels, 1 wrong word, 4 stiff names); fix round sent. Lost-comment check on landed T8a/T8b/T8c: 0 lines lost (script verified against T7's commit). arm_spec.rb:303 Dir.pwd Backend missed by T8b goes to T9
- 18:12 | T8d | fixes verified by main (0 lost comments over 160, no #< labels, pairing flags = reviewed false positives); queued
- 18:18 | T8d | landed 776c67bfb (suite ran, runtime log 18:17). T8 done
- 18:18 | T9 | started (sonnet): collect flags, list first, then main rules
- 18:19 | F1 | started (sonnet): 4 flakes (server_spec spent socket, rpc_thread queued-before-stop, qa_sandbox_pane fd vanish, pane_listener ESRCH) + Unit::None#for_lease
- 18:20 | T9 | flags listed (.flags-T9.md); ruled: fix census X509 + mock_recording Dir.pwd + add ollama.rb:531 cover (mutant red); defer friction/report.rb:46 stale user text (cassette re-record needs live ollama) and Agent instrumentation:nil (ActiveModel follow-up); no change tool_runner readers
- 18:26 | T9 | review APPROVE-WITH-FIXES (X508 near-miss; main added it: red 34/1 with X widened, green 34/0). Queued
- 18:32 | T9 | landed f9a8661d6 (suite ran, runtime log 18:31). The untracked .flags-T9.md rode in (landing had listed paths before main moved it); removed in d5b07049b, a docs-only commit with no suite. land.sh now drops .flags-* too
- 18:35 | F1 | handed back (5 items; proxy leak checks reshaped, cause inferred; units.rb equal?(Unit::NONE) check). Opus review spawned: leak cover strength, fixes at cause, Null Object shape
- 18:40 | F1 | Opus review APPROVE-WITH-FIXES: flakes 1-4 at cause, proxy leak cover stronger (4 leak mutants red). Item 5 is a wiring-order bug (toolset_build bash_inputs sets @units before @gap): ruled fix at cause, delete for_lease + equal? guard. Fix round sent; re-review by the same reviewer after (reliability)
- 18:49 | F1 | re-review APPROVE (gap probed once, boundary only on that path, 1093 ex compare HEAD vs fix: no new reds, for_lease crash gone); rename nit applied by main (188/0). Queued
- 18:55 | F1 | landed 170a0dcf9 (suite ran, runtime log 18:54). All cards landed

### T7: what each dropped example was covered by

#### The gate

Harness: `~/tmp/lain/spc-T7/w/mut.rb`. Each mutant swaps 1 unique text in 1 lib file, stamps the mtime, runs over a
fresh `LAIN_BOOTSNAP_CACHE`, restores bytes and mtime in an `ensure`, and compares the run's example count with a
dry run of the same arguments. All 47 mutant runs read EQUAL. `git diff -- lib` was empty after every batch.
Full log: `~/tmp/lain/spc-T7/w/gate.log`.

Lines are current (after the drops) unless marked "was". `tg` = `spec/lain/cli/tool_guard_spec.rb`,
`sb` = `spec/lain/cli/switchboard_spec.rb`.

| Dropped (line before the drop, description) | Covering example | Mutant, guarded lib line, and the kept red |
|---|---|---|
| tg 3192 "refuses running a written file fed on stdin or named by inline code" | tg 2799, 2912; `shell/named_spec.rb` 271, 277 | F1 `Fed#runs` returns NONE (`tool_guard.rb` Fed): red tg 2799, 2821, 2846, 2886, 2895. N1 `Named#stdin_script?` false: red named_spec 271, 277, 318, 161, 756. I1 drop `inline_named` (`tool_guard.rb:513`): red tg 2912. The policy-level examples stayed green under F1 and N1 alone: Named's opacity and Fed each refuse these forms, and each has its own red |
| tg 3205 "...fed on stdin by a redirect written before the interpreter" | tg 2846 | F1, N1 as above |
| tg 3218 "...through an explicit 0< or a duplicated descriptor" | tg 2821, 2886 | F1, N1; M3 `LEASED_FRESH` line to nil (`tool_guard.rb:657`): 33 red, tg 2009 among them; M4 drop the opaque refusal (`:649`): red tg 1952, 3846 |
| tg 3567 "passes uv run pytest unattended after uv sync built the venv" | tg 3520 "still credits a plain uv sync after calls that left nothing running" | U2 `Fresh#settle_built` stops crediting (`fresh.rb:366-367`): red tg 3520, 3553, 3773, 3798. (U1, the same change in `Fresh.built`, the journal fold, red nothing: that path is not this example's) |
| sb 1982 "refuses a script it wrote that a launcher hands on" | tg 2036; sb 1966 | L1 `uv_run` off (`resolver.rb:508`): red tg 2036 and 19 others; BP below for the routing |
| sb 2091 "refuses under bypass an interpreter handed a directory" | sb 1996 (was 2009, kept); sb 2064 (was 2077) | UT drop the untellable reason (`judgement.rb:95`): red sb 1996 only. BP `held = nil` (`switchboard.rb:1204`): 31 red, sb 2064 among them |
| sb 2430 0< block, 3 examples: "holds each form under unattended auto/bypass" and "does not hold 0< over a file the run did not write" | tg 2821, 2831; named_spec | F1, N1 as above; F2 `Fed` keeps unwritten paths: red tg 2807, 2831, 2856 |
| sb runner block, 8 examples: bypass x 5, auto "config loads a file", auto "config has an option it cannot read", auto "options it cannot read" | sb 2497 and 2513 (kept, auto); tg 3077, 3068 | CR drop the crowded reason (`judgement.rb:93`): red sb 2513 only. M3 red tg 3077; L1 red tg 3068; BP covers bypass routing |
| egress 116 rows "a metadata address", "an on-link IPv6 address", "a loopback address" | `sandbox/proxy/floor_spec.rb` 25; `address_class_spec.rb` 51 | MD remove the 169.254.169.254 row (`address_class.rb:24`): red floor 25, address_class 27, 51. LL fe80 to public: red floor 25, address_class 51. LO 127/8 to public: red address_class 51, 56, floor 68, 149 |
| egress 127 "refuses the host's own address ... as the host's own" | floor_spec 40 | HO drop `:host_own` (`floor.rb:80`): red floor 40, 95 |
| egress 157 "is refused outright for an IPv6 literal, with no park" | `proxy/server_spec.rb` 642 | V6 drop the literal refusal (`server.rb:197`): red server 642 |
| egress 167 "refuses the CONNECT while the park is unanswered" | first_contact seam 137 | UA park becomes admit (`first_contact.rb:134`): red seam 137, 124, 151, 161 |
| egress 175 "admits a host a human granted, and records who answered" | first_contact seam 151 (was 179) | HY human grant written by JUDGE (`first_contact.rb:213`): red seam 151 |
| egress 185 "admits a host the judge approved at auto" | first_contact seam 106 | JG judge route parks (`:134`): red seam 106, 191 |
| egress 194 "admits a lockfile's registry as a lockfile pre-grant" | egress 113 (LAN row, kept); `sandbox/first_contact_spec.rb` 85 | FL1 drop the lockfile admit (`first_contact.rb:104`): red unit 85, egress 113. FL2 wire no lockfile hosts (`parts.rb:132`): red egress 113 only |
| seam first_contact 149 "admits it for the call, journaled as bypass" | `sandbox/first_contact_spec.rb` 238 | FB bypass route parks (`first_contact.rb` `:grant_for_call`): red unit 238 |
| seam first_contact 166 "refuses the CONNECT and parks the named grant" (bypass, tool output) | seam 124 (kept); unit 246 | FS wire a seen-hosts fold that calls nothing foreign (`observers.rb:376`): red seam 124 only |
| seam first_contact 216 "admits it as a lockfile host" | unit 85; egress 113 | FL1, FL2 |
| leased 79 "runs in the lease's checkout, with the chat's checkout absent" | `sandbox/exec_spec.rb` 105 | EX1 `@units.for({})` (`exec.rb:53`): red exec 105, 112, 116, 121, 133 |
| leased 245 "keeps the unit's name out of the command's env" | exec 112, 121 | EX2 `plain = env` (`exec.rb:56`): red exec 121; EX1 red 112 |
| leased 252 "runs a call whose env names no unit in the chat's" | exec 38 | UN1 raise when no unit is named (`units.rb` `#for`): 70 red, exec 38 among them |
| leased 298 "adds no name and makes no unit under Units::NONE" | `sandbox/units_spec.rb` 288 | UN2 `None#holding` adds a name: red units 288 |
| exec 116 "runs in the chat's unit when the env names none" | exec 38 | UN1 |
| threat_model 159 "gives a child the grants its spawner holds..." | `sandbox/grants_spec.rb` 69, which gained the sibling line | GR siblings share grants (`grants/entry.rb:72`): red grants 69 at its new line 75 |
| sandbox_gate row "cat .env > out.txt" | gate row "cp .env out.txt" (195); `sandbox/policy_spec.rb` 1051 | SW drop WRITES (`policy/secrets.rb`): red gate cp row |
| packages 647 "writes the marker though the lock is held at the first start" | `packages/approved_spec.rb` 225, 229, 259, 279 | P1 drop `mark` in `save`: red approved 229. P2 marker only, no lock file: red 259, 279. P3 drop `mark` in `first_start?`: red 225, 229. Packages 647 stayed green under every one of them |
| run_later_binds 67 "names the refused file in the tool result" | merged into 59 | RN reword REFUSED_NOTE (`run_later_binds/notes.rb:8`): red rlb 59 |
| run_later_binds 158 "journals nothing vetted for a repository that was there before the call" | `nested_repos_spec.rb` 759 | NR1 drop `first >= at` (`nested_repos.rb` vetting): red nested 759 only |
| run_later_binds 167 "leaves a repository that was there before the call alone" | nested 695 (4 rows), 916 | NR2 check every config (`nested_repos.rb` `#checked`): red nested 695 x4, 916. Nested 100 stayed green: it reads a config the arm already saw |
| run_later_binds 1200 "puts the links back after a lain was hung up on" | rlb 1164 (was 1185) | KL no debt owed for a killed call (`census.rb:261`): red rlb 1164, 818, 835, 848, 930 |
| nested_repos 896 "still refuses a script that is the vetted config, run as a script" | rlb 145 (was 149) | VT `fresh?` answers false for a vetted path (`fresh.rb` `#fresh?`): red rlb 145 only |
| pre_commit_seed YAML rows "no repos", "a repo that is no table", "hooks that are no list", "a hook that is no table", "a top that is no table" | the Config table at 531 | PC1 to PC5, 1 per type check in `Config#rows`: each reds its Config row |
| bash 587 "refuses output over the ceiling, naming its size and the ceiling" | bash 584 | BZ size 0 (`bash.rb:190`): red bash 584, 621, 631, 642, 712 |
| bash 594 "keeps the exit status a refused command reported" | bash 584 | BS exit status 0 in the refusal (`bash.rb:189`): red bash 584, 621 |
| bash 639 "refuses byte-identically on either arm" | bash 810, which gained 639's encoding line | No mutant: both arms render through the same `render_output`, so the encoding line has no lib line of its own to unwire. It is moved, not dropped |
| session_record 163 "writes whose trust admitted the configured middleware..." | session_record 99 | SR middleware section emptied (`session_record/sections.rb:76`): red 99, 1149 |
| contained_approval 153 "runs an approved exfiltration under the workspace profile..." | contained_approval 373 (was 385) | CP judge allow leaves the workspace profile (`confine/profiles.rb` `workspace?`): red 373 and 5 others |

### Close-out, 2026-12-25

- All cards landed: T1 d1cd852e2, T2 58590ab54, T5 faf99b15d, T4 961b999b9, T3 510d5d447, T6 434fbcca9, T10
  326462291 (rebased by patch from its 4.0.10 cut), T10n dd8fecb9b (the nil guard, a user ruling), T7 66b22870b, T8 in
  4 parts (7c0ab3a5d, 717ea4ecd, 8c0fe893d, 776c67bfb), T9 f9a8661d6 (d5b07049b removed a notes file it carried
  in), F1 170a0dcf9. Close-out commits: a1d0bb38e (spec-census re-seeded at 256 and 56), 9a6848122 (flake list).
- Example count: 47,504 in T1's landing suite, 47,328 at 170a0dcf9 under rake pspec, 176 fewer. Every T8 file kept
  its count, checked per file by dry run in each part and by its reviewer. The net is the deletions of T4, T7 (51
  examples) and T10 less the new examples of T2, T3, T9, F1 and T10n; it was not reconciled card by card.
- T8a's commit body pairs 4 renamed names wrongly (positional pairing): `refuses the parked set when the read raises
  EOFError rather than returning nil` became `raised: "EOFError" refuses the parked set when the read raises that
  rather than returning nil`, and the same for `Errno::EIO`; `what it says of the human lifts them and echoes the
  answer when a human typed "postgres"` became `what it says of the human line: "postgres" lifts them and echoes the
  answer when a human types that line`, and the same for `""`. T8b, T8c and T8d were checked by row value.
- Integration checks: rake pspec 47,328 examples, 3 failures, each green alone and 3 of 3 by file, in files no card
  touched (lain_pane_spec SIGHUP fallback, lain_vm_spec groups 1 and 3), recorded in docs/devs/toolchain-traps.md;
  the hook of a1d0bb38e then ran the suite green. zeitwerk-census 0 on every tier. rubocop clean. rake compile,
  cargo test and cargo clippy clean. lint-gherkin-docs clean. The QA surfaces diff from 8c5684e95 is empty, so Q7
  and Q10 of the sandbox-first plan are unaffected.
- bin/runtime-census --check fails: input_pane_socket_spec, up_spec, deletability_spec, epic_driver/factory_spec and
  wiring_spec are over their ceilings. By the user's ruling no timing runs were recorded for this plan, so the 3 logs
  mix 8-worker landing suites with 1 run at 12 and say nothing about a regression. Left for the profiling pass.
- Still held for the user, whose uncommitted edits are in the file: planning/qa/README.md:68 (default arms are
  `--confine off` and `--tripwire observe`) and :755 (drop the `Toolset::Disclosure`, both arms bullet).
- Follow-ups, not cards here:
  - move Agent's nil guard onto ActiveModel validations, which also closes `instrumentation: nil` with a defaulted
    accounting failing in the default expression (deferred from T9);
  - lib/lain/friction/report.rb:46 still names the disclosure sweep; changing it re-records the improve_notice
    cassette against a live ollama (deferred from T9);
  - a Ruby 4.0 lint sweep (`_1` to `it`, 7,388 offenses in 964 files) would let TargetRubyVersion meet the gemspec
    floor and Gemspec/RequiredRubyVersion come back on, if the user wants it;
  - the lib/ construction survey went to the state machine session, which owns it.
- Friction log: ~/.claude/friction/lain-2026-12-25-spec-suite-cleanup.md.
