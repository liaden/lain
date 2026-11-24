# nyotes attempt 3 phase 6 fixes, and the linux-vm-dev merge

status: in-progress
base: 0e9362a73fefad21e4176f2b98994533366f1405
commit-mode: orchestrator-commits
language: ruby
panel: Ruby (Linus Torvalds, Jeremy Evans, Sandi Metz, Richard Schneeman, Aaron Patterson)

## Intent

Phase 6 of the nyotes trial (2026-11-23 to 2026-11-24, about 4 hours of driven run) landed 1 issue, a doc, for 2.75M output tokens and 89 human parks. The rest went to parks the judge never saw, roles that re-derived stopped work, reviews that ran out of iterations, and a chat process that spins a core while idle. This plan does 2 things:

- It verifies the MacBook's 44 commits on `origin/linux-vm-dev` on this x86_64 Arch box (suite, hot-path bench, a cockpit and sandbox smoke) and lands them with a merge commit, so the MacBook fast-forwards.
- It fixes the phase 6 findings: 1 stream for the idle spin, then parks, identity, the epic lifecycle, the chat pane and notices, and steps 1 to 3 of the herdr cockpit research.

Sources:
- `tmp/trials/nyotes-attempt3-notes.md`, from "Phase 6 resume, 2026-11-23" to the end. That covers the session review, the chat pane noise review, and the herdr and notices review.
- `planning/herdr-cockpit-research-2026-11.md`, Recommendation steps 1 to 3.
- User rulings of 2026-11-24 (memory `attempt3-phase6-fix-rulings-2026-11-24`):
  - linux-vm-dev lands by merge commit.
  - QA round 29's "heredoc fails closed" is reopened for short quoted bodies.
  - Child cost is handled by a per-role model in config, not by output caps.
  - herdr steps 1 to 3 are in scope, with the herdr host chosen automatically when `HERDR_ENV=1`.
  - A `spike` issue kind is in scope.

ROADMAP item 78.

**Commit order.**
- Stream M lands first, as 1 merge commit. Every later card branches from the merged `main`, because the branch rewrites `confine/bwrap.rb`, `confine/profile.rb` and `cli/up.rb`, which later cards read.
- Start stream P (the idle spin) first after the merge, as a scheduling choice rather than a dependency: the spin holds a core and the GVL the chat needs, and it confounds every timing taken after it.
- The other streams are independent, except where `Depends on` says otherwise.

## Grounding

- Date: 2026-11-24. Base: `main` at `f15d165a7`. Branch: `origin/linux-vm-dev` at `d0533d5f2`, fetched over HTTPS because the herdr SSH agent socket refuses the key. Merge-base `39481161a`: `main` is 19 commits ahead and the branch 44.
- Read-only sweeps covered 5 areas: the branch's impact on this box, the park reasons, the epic lifecycle, the chat pane with notices, herdr and identity, and the idle spin. I re-read the sites the main claims rest on.
- Probed, not read:
  - `git merge-tree --write-tree main origin/linux-vm-dev` gives exit 1, with 2 textual conflicts: `docs/devs/toolchain-traps.md` and `spec/lain/cli/daemon_command_spec.rb`. 6 more files are touched by both sides and merge clean: `lib/lain/cli/gateway.rb`, `spec/lain/approval/judged_spec.rb`, `spec/lain/cli/gateway_spec.rb`, `spec/lain/cli/wiring_spec.rb`, `spec/lain/daemon/spawner/pane_listener_spec.rb` and `spec/lain/sensitivity/taint_spec.rb`.
  - This box has tmux 3.7b, so it passes the branch's new 3.5 floor. It has bubblewrap 0.11.2, kernel 7.1.8 and Landlock ABI 9, from `syscall(444, NULL, 0, 1)`. The branch's ABI-9 socket-connect specs therefore run here and do not skip.
  - `LAIN_KNOWN_FAILURES` is unset and nothing in `.envrc` or the Rakefile sets it. The branch's ledger-wrapped hooks therefore run their original commands here. The ledger `spec/vm_known_failures.txt` holds only example-count floors.
  - `Daemon::Launch.current` read 148.3 MB in 20 calls, at 11.6 ms per call: it hashes the 7.4 MB `target/release/lain-daemon` each time. The trial's 260 MB/s at about 32,000 reads/s is about 35 such calls a second.
  - Trial journal `~/.local/state/lain/sessions/9d832bf6a4ad/20261124T031029-643473.ndjson`: the "paths cannot be named" loops have the shape `for i in 1 2 3; do f=/abs/run$i.err; ... $f ...; done`. That is a loop variable assigned into a 2nd variable, which `Shell::Named::LoopReading` does not unroll. The plain `for f in a b; do cat $f; done` is already handled (`spec/lain/shell/named_spec.rb`).
  - The `judge_opaque` arm is off by default (`lib/lain/cli/arms.rb:131-135`). The attempt 3 sweep's replay card stopped with it off, because the judge approved 1 unsafe row out of 44 (`planning/specs/attempt3-sweep-fixes.md`, execution log 06:08).
- Docs and code disagree in 4 places. The code won each time:
  - The trial notes say an `OBJECT_READS` table was widened. No such constant exists. The reason is `Judgement::Weighing#reached_store?`, through a whole-tree walk that finds a linked worktree's `.git` pointer.
  - The trial notes say the workspace tier has no exec grant for build output. It does have one: `ExecRules::PROJECT` includes `target/**`, through `Profiles#workspace`. So the EACCES has a narrower cause, and A6 finds it first.
  - Commit `f15d165a7`'s subject says every agent turn pauses on a quota. The main chat does not: `CLI::Repl::Ask#refuse` records the stop and returns. E16 adds the wait.
  - The trial notes say a `whoami` hands the model the account name. The egress guard aliases a whole-word `USER` in every request body, so it does not. The real cost is different. The model sees `/home/<lain:user>/...`, does not know that spelling works as a path in tool input (`Middleware::RestoreIdentity` restores it), and builds `$(whoami)` paths, which are opaque. I2 says so in the prompt.
- `bin/known-failures`, `bin/lain-vm`, `spec/vm_known_failures.txt` and `spec/lain/seams/runtime_socket_spec.rb` exist only on `origin/linux-vm-dev` until the merge.
- mempalace failed to connect, so prior rulings come from planning docs and memory.

## Compatibility

| Surface | Verdict | Evidence |
|---|---|---|
| `tool_called` journal record | free to break, additive `who` field | `lib/lain/telemetry/tool_called.rb`, pinned by `spec/lain/telemetry/round_trip_spec.rb`; old sessions are disposable (memory `old-sessions-disposable`) |
| `egress_flagged` record | free to break, additive `turn`, `part`, `shapes` | `lib/lain/telemetry/egress_refused.rb`; readers are specs only |
| Agent-state fold (`journal/projection/agent_states.rb`) | free to break, adds a `stopped` state | internal; consumers are notices, the herdr reporter and the status feed, all in this repo |
| Approval reply grammar | must keep the accepted words | users type them; A13 adds a reply to bad input and accepts no new word |
| `approval_decision` record `note` | must keep | already journaled; A16 adds delivery, not a field |
| Issue markdown (`issues/<id>.md`) | must keep | the nyotes epic is live. E15 reads an optional authored `## Kind` section the way `IssueView#allowed_paths` reads `## Allowed paths`, so `Issue.canonical` and every approval digest stay unchanged |
| User and project config (`.lain/config.rb`, `~/.config/lain/config.rb`) | must keep, additive | E6 adds a `roles` verb; H2 adds an `up host:` key. Unknown keys are refused today (`Config::Builder#method_missing`), so both are new verbs or keys, never renames |
| `lain up` flags | must keep | H2 adds `--host tmux|herdr`; no flag is renamed |
| tmux cockpit | must keep | tmux stays a supported host, and its specs stay unchanged in H1 |
| Prompt bytes (environment block, tool descriptions) | free to break | `spec/lain/prompt/slots_spec.rb` pins digests and is rebaselined in I2 and E5 |
| `Tool::Result` for `read_file` over 16 KiB, `write_file` into a missing directory | free to break | model contract only; tool descriptions change with them |
| Daemon wire protocol | untouched | P1 changes only the client's reconnect timing |
| linux-vm-dev's 44 SHAs | must keep | the MacBook holds them; the merge commit keeps them, so the MacBook fast-forwards |

No trade reports. No must-keep surface blocks a large simplification.

## Spike findings

| Question | Result | Evidence |
|---|---|---|
| Does `Daemon::Launch.current` re-read the daemon binary on each call? | Yes. 148.3 MB in 20 calls, 11.6 ms per call | `ruby -Ilib` loop over `Launch.current(paths: Paths.new)` with `/proc/self/io` rchar before and after, 2026-11-24 |
| Does the branch's tmux floor refuse this box? | No. tmux 3.7b | `tmux -V` |
| Does this kernel offer Landlock ABI 9 (the branch's socket-connect specs skip below it)? | Yes, 9 | `syscall(444, NULL, 0, LANDLOCK_CREATE_RULESET_VERSION)` |
| Which loop shape parked "cannot be named"? | `for i in ...; do f=/abs/run$i.err; ... $f; done` | the trial journal's `awaiting_human` summaries |

What has not been probed yet:
- What makes the daemon registration drop. P1 reproduces it before changing anything.
- Which of the 4 candidate causes makes the cargo test EACCES (a reader profile, a linked `target/`, output outside the root, or the root being the main checkout). A6 reproduces it first.
- Which rung let `bash cat .lain/config.rb` through (A14).

## Shared files

Only the main session edits these. Cards hand back 1-line diffs for them.
- `.rubocop.yml`. A raised limit goes in its own commit, with its reason.
- `spec/support/slow_files.rb`
- `ROADMAP.md`
- `docs/devs/toolchain-traps.md`, for the flake list.
- `planning/qa/scenarios/*.md`, updated at the end of each stream (memory `qa-scenarios-track-features`).
- `spec/fixtures/sessions/approval_replay/*`, regenerated inside A4's commit.
- `spec/lain/prompt/slots_spec.rb` digests, rebaselined inside I2's commit.

## Rejected options

- **A per-role output cap or reasoning level for children.** The user ruled for a per-role model only (E6).
- **Turning `judge_opaque` on.** The sweep's replay approved an unsafe `mv $(ls)`. A1, A2 and I2 instead remove the shapes that made calls opaque.
- **Evaluating `$(whoami)` inside a path.** Bash splits and globs a substitution's output. I2 removes the reason the model writes it.
- **Rewriting a tool line in place.** `Frontend::TTY#print_above` only appends. Printing the finish line, and a start line only for a call still running after 2 s (U2), gives the same pane at no new terminal code.
- **Gating children through 1 shared "approval memory for the issue".** Against the per-program grant rulings (memory `binary-identity-rulings-2026-10`). A5, A6 and A7 each widen 1 named grant.
- **herdr popups and the per-epic watch tab (research steps 4 and 5).** Later plan, per the user.
- **Rebasing linux-vm-dev.** The user chose a merge commit so the MacBook keeps its SHAs.

## Panel changes

The panel (Ruby roster, 2026-11-24) returned REQUEST-CHANGES with 2 blockers and 18 should-fixes. All were taken:
- A2: the call stays opaque in `Shell::Named`. The route is a narrow exception in `Judgement::Weighing`, with the masks on, and the switchboard builds the `Script` fact even with `judge_facts` off. `Walk` is no longer edited.
- U7: `ChildProgress` never reaches the display channel, so the card now emits a step change from `Session` onto it, labelled by U1's display.
- U1 stamps the label where the child's display is built (`subagent.rb:2251`), because `display_as` is not in scope at `Agent#built_tool_runner`. `Agent` is not touched.
- A7 split into A7 (a ranged bash read) and A17 (read_file), since they key releases differently.
- E15 now splits the branch at submission, so the gate shows the commit that lands.
- New P3 owns the "held as your next prompt" finding, with the spin as its hypothesis.
- H2 drops the config key, adds `exe/lain` and a single `Herdr::Api` socket client, and says the herdr plan's argv is nil.
- M3 runs under private `XDG_RUNTIME_DIR` and `XDG_STATE_HOME`, so the user's daemon is never replaced.
- Wall-clock criteria in P1, U2, U10 and H4 now use injected clocks, sleepers and stubbed runners.
- F3 names each of the shared example's 3 timing assertions and what replaces it.
- Files gained the specs and lib sites the panel found. Edges added: E10 to E1, E5 to E6, E6 to E15, E4 to U1, U4 to U11, A7 to A17, and U7 to U14.
- Class length stops were added where a class sits at its ceiling: `Config::Builder` 307, `InputPane` 308, `Walk` 309, `Agent` 309.
- `DisplayPath` moved out of `frontend/`, so domain code does not depend on the frontend.
- Rebaselines ride in the card's own commit (I2, A4).

## Open decisions

none

## Dependency graph

```mermaid
flowchart LR
  M1 --> M2 --> M3 --> MERGE((merge commit))
  MERGE --> M4
  MERGE --> P1 & P2 & F1 & F3
  P1 & P2 --> P3
  MERGE --> A2 & A5 & A7 & A8 & A11 & A12 & A13 & A15
  A2 --> A1 --> A3 --> A4 --> A14
  A5 --> A6 --> F2
  A7 --> A17
  A8 --> A9 --> A10
  A12 --> A16
  MERGE --> I1 & I2
  MERGE --> E3 & E4 & E5 & E7 & E8 & E9 & E10 & E11 & E12 & E13 & E14 & E16
  E10 --> E1 --> E2 --> E15
  E5 --> E6 --> E15
  MERGE --> U4 & U5 & U9
  U4 --> U1
  E4 --> U1
  U1 --> U2 & U7
  E11 --> U2
  U2 --> U6 & U8
  E13 --> U6
  U4 --> U3
  A16 --> U3
  A13 --> U3
  U4 --> U11
  U9 --> U12
  U11 --> U12
  U11 --> U13
  U12 --> U10 --> U14
  U7 --> U14
  U10 --> H1 --> H2
  U13 --> H2
  H2 --> H3 & H4
```

## Tasks

### Stream M: verify and merge linux-vm-dev

### M1: Merge linux-vm-dev in a worktree and run the full suite on this box          [risk: high]

**Depends on:** none
**Files:** `docs/devs/toolchain-traps.md` (conflict only), `spec/lain/cli/daemon_command_spec.rb` (conflict only)
**Reuse:** the resolutions below; `bin/known-failures` for nothing (leave `LAIN_KNOWN_FAILURES` unset)
**Shared-file wiring:** none
**Reachable from:** `git merge --no-ff origin/linux-vm-dev` in `tmp/worktrees/vm-merge`, a branch cut from `main`

Resolve the 2 conflicts:
- `toolchain-traps.md`: keep both blocks, `main`'s 2026-11-23 block first, then the branch's 2026-11-24 paragraph.
- `daemon_command_spec.rb`: take the branch's whole `after` structure (`stop_daemon`, `stragglers`, `state_users`, its 2 new examples) and drop `main`'s `ensure LainDaemon.reap` inside the old `after`. Leaving both reapers in place is wrong.

**Acceptance criteria**

```gherkin
Scenario: The merged tree passes everything the commit hook runs, on x86_64 Arch
  Given the merge resolved as above, with LAIN_KNOWN_FAILURES unset and TMPDIR=$HOME/tmp/lain
  When rake compile, rake daemon:build, rake pspec, cargo test, cargo clippy --all-targets -- -D warnings and pre-commit run --all-files run in the worktree
  Then every one exits 0
  And pspec's example count is at least main's count plus the examples the branch adds (count both trees with LAIN_SLOW=1 rspec --dry-run)

Scenario: A failure that reproduces only on the merge is reported, not ledgered
  Given a red example
  When it fails on the merge and passes on main at the same load
  Then the card stops and reports it, and no entry goes into spec/vm_known_failures.txt
```
Spec file: none new; the whole suite, with `spec/lain/seams/runtime_socket_spec.rb`, `spec/lain/seams/workspace_profile_spec.rb`, `spec/lain/confine/bwrap_spec.rb`, `spec/lain/confine/profile_spec.rb` and `spec/lain/exec/sandboxed_spec.rb` also run serially once (`LAIN_SLOW=1`), since they exercise the branch's bwrap masks.

**Stop and report if:**
- A red example also fails on `main` at the same SHA and load. That is a known flake (`docs/devs/toolchain-traps.md` list) and is not the branch's fault. Record it by name.
- `spec/lain/seams/workspace_profile_spec.rb`'s `cargo test -p lain-fence` fails under the new `$HOME` tmpfs. The re-bound `HOME_READ`/`HOME_EXEC` grants (`lib/lain/confine/profile.rb`) miss a path this box needs.
- `pgrep -cf '[p]re[-_]commit (hook-impl|run)'` is not 0 before the run.

### M2: Measure the merge's hot paths and suite wall against main          [risk: medium]

**Depends on:** M1
**Files:** none (measurement only; `tmp/runtime-census/` and the bench logs are untracked)
**Reuse:** `bin/hot-path-bench --record` / `--check`, `bin/runtime-census --record` / `--check`, memory `profiling-control-layout`
**Shared-file wiring:** none
**Reachable from:** `bin/hot-path-bench` rows `bash_true_reader`, `bash_true_workspace`, `bash_true_workspace_masked`, which run through `Exec::Sandboxed` and `Confine::Bwrap`

**Acceptance criteria**

```gherkin
Scenario: Confined bash calls stay under their ceilings on the merge
  Given 3 hot-path-bench logs recorded on main and 3 on the merge, interleaved, each at a load under 2, after rake compile
  When bin/hot-path-bench --check runs on the merge's logs
  Then it exits 0
  And the report lists each bash_true_* row's median on main and on the merge

Scenario: The suite wall does not regress
  Given 3 pspec runtime logs recorded on the merge
  When bin/runtime-census --check runs
  Then it exits 0
```
Spec file: none (bench and census)

**Stop and report if:**
- Any `bash_true_*` median on the merge is more than 10% over `main`'s, even under its ceiling. The branch agent estimated +1.5 to 3 ms per confined call from `refused_grant?` realpaths and `shown_binds` running twice. Report the per-row numbers and a `--profile` of 1 confined call. Do not raise a ceiling.
- The load cannot be held under 2. Say so, and record nothing.

### M3: Smoke the merged build in a live cockpit and confined calls          [risk: medium]

**Depends on:** M2
**Files:** `tmp/trials/vm-merge-smoke.sh` (new, untracked, numbered steps per memory `readable-scripts-over-one-liners`)
**Reuse:** `tmp/trials/a3r-peek.sh` for pane capture
**Shared-file wiring:** none
**Reachable from:** `exe/lain up` on its own tmux server (`-L vmsmoke`), launched with `HERDR_*` unset, plus `exe/lain` bash calls through `Exec::Sandboxed`

The smoke runs under a private `XDG_RUNTIME_DIR` and `XDG_STATE_HOME` (both under `~/tmp/lain/vmsmoke`). Its daemon is therefore its own, and the user's per-user daemon and live sessions are never replaced by a worktree build.

**Acceptance criteria**

```gherkin
Scenario: The cockpit starts and answers on the merged build
  Given the merge built (rake compile, rake daemon:build), with the private runtime and state dirs
  When the script launches lain up in a scratch git repo under ~/tmp/lain and sends "say hi"
  Then the chat answers, the nvim pane attaches, and the input pane shows the HUD

Scenario: Contained calls that this box's work needs still run
  Given a linked worktree of a scratch cargo crate
  When the chat runs, contained, cargo test, rustfmt --check, shellcheck on a script, and git status in that worktree
  Then each exits 0 with no park on a sandbox refusal

Scenario: The new masks hide what they promise
  When a contained call lists $XDG_RUNTIME_DIR, ~/.config/herdr and ~/.ssh
  Then each is empty or absent inside the call
```
Spec file: none (smoke script; its transcript goes in the plan's execution log)

**Stop and report if:**
- `cargo test` or `rustfmt` parks or fails on the rustup proxy. That would show A5's fault on top of the branch's new `$HOME` tmpfs. Report it, and do not fix it here.
- The chat process's `/proc/<pid>/io` rchar grows more than 10 MB in 10 s while idle. That is P1's spin, which already exists on `main`. Note it, and do not block the merge on it.
- `pgrep -f 'lain-daemon'` shows the user's daemon restarted during the smoke.

### M4: Trim the Ruby side of a confined call's bwrap argv          [risk: medium]

Added 2026-11-24 by the user's ruling on M2's stop.

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/confine/bwrap.rb` (`#wrap`, `refused_grant?`, `shown_binds`), `spec/lain/confine/bwrap_spec.rb`
**Reuse:** M2's split of 1 call (`tmp/worktrees/p6-M/.handback-M2.md`, copied to the run's scratchpad as `handback-M2.md`): about 1.4 ms in `Bwrap#wrap` from repeated realpaths in `refused_grant?` and `shown_binds` built twice
**Shared-file wiring:** none
**Reachable from:** `Exec::Sandboxed` -> `Confine::Bwrap#wrap`, timed by the `bin/hot-path-bench` rows `bash_true_reader`, `bash_true_workspace`, `bash_true_workspace_masked`

The trim must not change behaviour on the user's MacBook (memory `profiling-changes-safe-on-mbp`): the argv bwrap receives is byte-identical before and after, on this box and on the arm64 Ubuntu VM, where `/bin/sh` is dash. Specs stay shell- and arch-independent.

**Acceptance criteria**

```gherkin
Scenario: The argv is unchanged
  Given the reader, workspace and masked-workspace profiles over a fixture home
  When Bwrap#wrap builds the argv before and after the trim
  Then the 2 argv arrays are equal

Scenario: Each path is resolved once per call
  Given a spy on File.realpath
  When Bwrap#wrap builds 1 workspace argv
  Then no path is resolved more than once
```
Spec file: `spec/lain/confine/bwrap_spec.rb`

**Stop and report if:**
- Resolving a path once would cache it across calls. A grant can change between calls, so the memo lives for 1 `#wrap` only.
- The trim saves under 0.5 ms per call on `bin/hot-path-bench` at a load under 2. Report the numbers; the ceiling re-seed still follows.

After M4 lands, the main session re-seeds the `bash_true_reader` and `bash_true_workspace` ceilings from 3 logs at a load under 2, in their own commit, saying the rest is bwrap's home and /run masks. Ceilings are only raised (1 global table serves the MacBook too).

### Stream P: the idle spin

### P1: Back off a daemon registration that dies right after it succeeds          [risk: high]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/daemon/registration.rb`, `spec/lain/daemon/registration_spec.rb`
**Reuse:** `Registration::FIRST_DELAY`, `LONGEST_DELAY`, `attempted`'s backoff, and the injected `sleeper:` (`spec/lain/daemon/registration_spec.rb` near line 129 already injects one "so no example waits on a clock")
**Shared-file wiring:** none
**Reachable from:** `CLI::ChatLaunch#registration` (`lib/lain/cli/chat_launch.rb:401-405`) -> `CLI::Wiring` -> `CLI::Repl(registration:)` -> `Daemon::Registration#keep`

First reproduce it. Run a cockpit chat (under the private `XDG_RUNTIME_DIR` and `XDG_STATE_HOME` of M3) with a temporary counter on `Registration#reconnected`. Record the cause that `Core::Client#wait` returns with. Say what the cause is before changing code.

**Acceptance criteria**

```gherkin
Scenario: A connection that closes right after registering is retried with a growing delay
  Given a spec-owned Unix socket server that accepts session.register, replies ok, then closes
  And an injected clock and sleeper
  When the keeper has reconnected 5 times
  Then the sleeper was asked for 0.5, 1, 2 and 4 seconds, in that order

Scenario: A connection that lived past the first delay reconnects at once
  Given the injected clock reads FIRST_DELAY or more between register and close
  When the keeper sees the close
  Then it reconnects with no sleep, and the next short-lived close sleeps FIRST_DELAY again
```
Spec file: `spec/lain/daemon/registration_spec.rb`

**Interface**

```ruby
# Registration.new gains a clock; reconnected keeps its shape (no arguments, returns the pushes queue)
def initialize(..., sleeper: Kernel.method(:sleep), clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
# keep: a client that lived under FIRST_DELAY makes the next reconnect sleep, doubling up to LONGEST_DELAY
```

**Stop and report if:**
- The live counter shows fewer than 5 reconnects a second. Then the spin is elsewhere. Report `/proc/<pid>/io` and the counter, and stop.
- The cause is a daemon-side refusal (`Core::Client::Refused`) that should end the keeper. That is a daemon bug: report it with the daemon trace line.

### P2: Hash the daemon binary once per build, not once per launch check          [risk: medium]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/daemon/launch.rb`, `spec/lain/daemon/launch_spec.rb`
**Reuse:** `Launch.build_digest_of`; `File::Stat` (`dev`, `ino`, `size`, `mtime` with nanoseconds)
**Shared-file wiring:** none
**Reachable from:** `Daemon.ensure` (`lib/lain/daemon.rb:54`) -> `Launch.current`

The memo is process-wide, so it sits behind a `Mutex`, and its key is the stat tuple with `mtime.nsec`.

**Acceptance criteria**

```gherkin
Scenario: An unchanged binary is not re-read
  Given a daemon binary file
  When Launch.current runs 20 times
  Then the binary's bytes are read once (spy on File.binread for that path)

Scenario: A rebuilt binary is re-hashed
  Given the binary is replaced with different bytes (new inode or mtime)
  When Launch.current runs
  Then the digest is the new bytes' digest
```
Spec file: `spec/lain/daemon/launch_spec.rb`

**Stop and report if:**
- `spec/lain/daemon_spec.rb` or `spec/lain/daemon/launch_spec.rb` relies on a fresh digest per call for a same-stat rewrite. Name the example.

### P3: Find why a fresh idle chat holds its first prompt          [risk: low]

**Depends on:** P1, P2
**Files:** `spec/e2e/cockpit_question_spec.rb` (1 example added), plus the file the cause names
**Reuse:** `E2E::Cassette`, the trial note at 22:11 ("held as your next prompt" for 30 s on an idle chat)
**Shared-file wiring:** `spec/support/slow_files.rb` already lists the file
**Reachable from:** `exe/lain up` -> the input pane -> `Frontend::Intake`

The stated hypothesis is the P1 spin: the keeper held the GVL, so the chat looked busy. If the first prompt runs at once after P1 and P2, this card is closed by its new example alone.

**Acceptance criteria**

```gherkin
Scenario: A prompt to a fresh idle cockpit runs at once
  Given a fresh cockpit against the spec-owned ollama stand-in, idle after its launch notices
  When the human sends a prompt from the input pane
  Then the pane never shows "held as your next prompt" for it, and the chat's request reaches the stand-in
```
Spec file: `spec/e2e/cockpit_question_spec.rb`

**Stop and report if:**
- The prompt is still held after P1 and P2. Name what `Frontend::Intake` thought was running, from the journal, and stop before changing it.

### Stream A: parks the judge should settle

### A1: Unroll a loop whose body builds a path from the loop variable          [risk: high]

**Depends on:** A2
**Files:** `lib/lain/shell/named/loop_reading.rb`, `spec/lain/shell/named/loop_reading_spec.rb` (new), `spec/lain/shell/named_spec.rb`, `spec/lain/approval/judged_spec.rb`
**Reuse:** `LoopReading#agrees?`, `Word.read`
**Shared-file wiring:** none
**Reachable from:** `Shell::Named.from` (`lib/lain/shell/named.rb:143`), which `Approval::Judgement::Weighing#call` reads

The `f=...$i` substitution lives in `LoopReading`, which rewrites the body per word before `Named` reads it. `Shell::Named::Walk` (309 of 310 lines) is not edited.

**Acceptance criteria**

```gherkin
Scenario: A loop variable assigned into a 2nd variable names each file
  Given the command: for i in 1 2 3; do f=/p/logs/run$i.err; echo "== $f"; tail -5 "$f"; done
  When Named reads it
  Then it names /p/logs/run1.err, /p/logs/run2.err, /p/logs/run3.err and is not opaque

Scenario: A 2nd variable built from a substitution stays opaque
  Given the command: for i in 1 2; do f=$(ls /p | head -$i); cat $f; done
  When Named reads it
  Then it is opaque

Scenario: The judge sees the unrolled reads in the production ladder
  Given auto approval with the judge stubbed to allow
  When the 1st command runs through Approval::Judged
  Then it is not parked with the "paths cannot be named" reason
```
Spec file: `spec/lain/shell/named/loop_reading_spec.rb`, `spec/lain/approval/judged_spec.rb`

**Stop and report if:**
- `spec/lain/shell/named_spec.rb`'s existing loop examples change meaning.
- The rewrite cannot stay inside `LoopReading` and needs `Walk`. Report it, because `Walk` is at its class length ceiling.
- Unrolling needs to model `$((i+1))` or `${f%.err}`. Those stay opaque. Say how many trial summaries use them.

### A2: Show the judge a short quoted interpreter heredoc instead of parking it          [risk: high]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/approval/judgement.rb` (`Weighing#call`), `lib/lain/approval/judged.rb` (`judgement_of`), `lib/lain/cli/switchboard.rb` (facts builder choice, near lines 657-669), `lib/lain/approval/judge/facts.rb`, `lib/lain/approval/judge.rb` (`question`), `spec/lain/approval/judge/facts_spec.rb`, `spec/lain/approval/judged_spec.rb`, `spec/lain/approval/judgement_spec.rb`
**Reuse:** `Shell::Named::Walk#literal_heredoc?` (read only, not edited); the `INLINE` facts bar in `lib/lain/tools/bash.rb` (read only); `Middleware::RedactSecretReads`' mask for the body
**Shared-file wiring:** none
**Reachable from:** `CLI::Switchboard` -> `Approval::Judged#judgement_of` -> `Judgement::Weighing#call` -> `Judge#question`

This reopens the QA round 29 ruling, per the user on 2026-11-24. The call stays opaque in `Shell::Named`: a Python body reads files no word names, so the protected-path gate and the disclosure must keep seeing an opaque call. The route is a narrow exception in `Weighing#call`. It applies when the only opaque stage is `INTERP -` (python3, python, ruby, node, perl, sh, bash) fed by a quoted-delimiter heredoc whose body is 4,096 bytes or less, and when the workspace masks are on, as `judge_opaque?` requires. Such a call goes to the judge with a `Script` fact, built by the switchboard's facts builder even when `judge_facts` is off. Every other opaque call parks as today.

**Acceptance criteria**

```gherkin
Scenario: A short quoted heredoc goes to the judge with its body
  Given the command: python3 - <<'EOF' followed by a 6-line arithmetic body and EOF
  And auto approval with the workspace masks on and judge_facts off
  When it runs
  Then the judge's question carries the body verbatim under a "script" fact
  And the call is not parked before the judge is asked

Scenario: The judge still decides
  Given the judge answers defer for that call
  Then it parks with the judge's reason, not "paths cannot be named"

Scenario: Unquoted, long, or unmasked heredocs still park
  Given the command: python3 - <<EOF with $HOME in the body, or a quoted body of 5,000 bytes, or the masks off
  Then it parks before any judge call, as today
```
Spec file: `spec/lain/approval/judged_spec.rb`. Update the example near line 2104, "parks the heredoc form before any judge call", to cover the long, unquoted and unmasked cases.

**Interface**

```ruby
# Judge::Facts gains a script fact; body is frozen, so the fact stays Ractor-shareable
Facts::Script = Data.define(:interpreter, :body) # body.bytesize <= Facts::SCRIPT_BYTES (4096)
```

**Stop and report if:**
- The body holds a secret-shaped region and no masking path reaches the facts. Run the body through the same mask `Disclosure` uses. If none can be reached from `Weighing`, stop.
- The opaque replay corpus (`planning/binary-identity-research-2026-10/`) has a heredoc row the V0 judge refused, and the judge now allows it.
- `Approval::Judged` or `Judgement::Weighing` crosses its `Metrics/ClassLength` ceiling (`.rubocop.yml`). Extract the heredoc test into its own object.

### A3: Treat stat-only git diff and show as tree-free, and accept a reachable sha          [risk: high]

**Depends on:** A1
**Files:** `lib/lain/shell/named.rb` (`Program#git_tree?`), `lib/lain/approval/judgement.rb` (`OwnHistory#unreached?`), `spec/lain/shell/named_spec.rb`, `spec/lain/approval/judgement_spec.rb`
**Reuse:** `git_body?`, `GIT_PATCH`, `Sensitivity::HistoryLiterals` (reachable object set)
**Shared-file wiring:** none
**Reachable from:** `Approval::Judgement::Weighing#reached_store?` in the production ladder

**Acceptance criteria**

```gherkin
Scenario: Stat-only output in a leased worktree goes to the judge
  Given a linked worktree with masks on
  When the agent runs git status --short; git diff --stat; git show --stat <a sha on HEAD's history>
  Then the call is weighed by the judge, not parked as reading the object store

Scenario: A patch still walks the tree
  When the agent runs git diff or git show <sha> (with a patch body)
  Then it is weighed as reaching the store, as spec/lain/approval/judgement_spec.rb lines 82-90 pin

Scenario: An unreachable sha stays unreached
  When git show --stat deadbeef runs and deadbeef is not in the reachable set
  Then it parks as today
```
Spec file: `spec/lain/approval/judgement_spec.rb`

**Stop and report if:**
- `--stat` combined with `--format=%B` or `-p` lets a body through. List the flags that print content, and refuse each one.

### A4: Park a history-rewriting git call with its own reason          [risk: medium]

**Depends on:** A3
**Files:** `lib/lain/approval/judgement.rb` (`REASONS`), `lib/lain/approval/judged.rb` (`UNWEIGHED`), `spec/lain/approval/judgement_spec.rb`, `spec/lain/approval/judged_spec.rb`
**Reuse:** `GitWrite::READINGS` `rewrites: true` (`lib/lain/shell/named.rb:536`), `Path#written`
**Shared-file wiring:** the main session regenerates `spec/fixtures/sessions/approval_replay/*` inside this card's commit, so the hook sees them together
**Reachable from:** `Approval::Judged#show` via `Weighing#reached_store?`

**Acceptance criteria**

```gherkin
Scenario: git reset --hard reads as destructive at the park
  When the agent runs git reset --hard epic/nyotes
  Then the park reason says it discards the branch's commits or uncommitted changes, and names the ref
  And it is not the object-store read reason
```
Spec file: `spec/lain/approval/judged_spec.rb`

**Stop and report if:**
- `REPLAYABLE` would remember this reason across calls. A rewrite must never replay.

### A5: Run a rustup proxy when the named proxy is granted, even if PATH shadows it          [risk: high]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/confine/profiles.rb` (`BuildGrant.placed?`), `spec/lain/confine/profiles_spec.rb`, `spec/lain/seams/workspace_profile_spec.rb`
**Reuse:** `Profile.install_bin`, `Profile::HOME_EXEC`, `ComposedTerm::RUSTUP_PROXIES`
**Shared-file wiring:** none
**Reachable from:** `Confine::Sandbox#unrunnable` -> `Profiles#unrunnable`, via `Approval::Escalation#runnable`

**Acceptance criteria**

```gherkin
Scenario: cargo, rustfmt and cargo-clippy symlinked to ~/.cargo/bin/rustup run contained
  Given ~/.cargo/bin/{cargo,rustfmt,cargo-clippy} link to ~/.cargo/bin/rustup and /usr/bin/cargo also exists
  When the judge allows cargo --version; rustfmt --version
  Then the call runs contained, with no "sandbox cannot run" park

Scenario: A rustup that is fresh (written this session) is still refused
  Given ~/.cargo/bin/rustup was written after the lineage started
  Then it parks as unrunnable
```
Spec file: `spec/lain/confine/profiles_spec.rb`, plus a `:seam` example in `spec/lain/seams/workspace_profile_spec.rb` that runs `rustfmt --version` through the real bwrap launcher

**Stop and report if:**
- After the merge, `~/.cargo/bin` is read-granted but not exec-bound inside bwrap's `$HOME` tmpfs. Name the bind that is missing in `lib/lain/confine/bwrap.rb`. Touching bwrap.rb widens this card's files, so report first.

### A6: Let a workspace-tier cargo test exec its own build output in a leased worktree          [risk: high]

**Depends on:** A5
**Files:** `lib/lain/confine/profiles.rb`, `spec/lain/confine/profiles_spec.rb`, `spec/lain/seams/workspace_profile_spec.rb`
**Reuse:** `ExecRules::PROJECT`, `Profile#running`, `Profiles#built_by_cargo`
**Shared-file wiring:** none
**Reachable from:** `Tools::Bash` (`context.worker_env.checkout` as root) -> `Exec::Sandboxed` -> `Profiles#workspace` (or `#reader`)

First reproduce it. Run `cargo test` in a linked worktree of a scratch workspace crate (with a build script) through the production ladder. Record which profile ran it and what `target/` is: a dir, a link, or `CARGO_TARGET_DIR`.

**Acceptance criteria**

```gherkin
Scenario: cargo test runs its build-script output and test binaries
  Given a linked worktree holding a 2-crate workspace with a build.rs
  When the judge allows cargo test -p b
  Then the test binaries under target/debug/deps and the build-script binary under target/debug/build run, and the call exits 0
```
Spec file: `spec/lain/seams/workspace_profile_spec.rb`

**Stop and report if:**
- The cause is the `reader` profile running cargo. Adding exec rules to the reader changes what every read-only allow can run, so report it with the judge rung, and do not widen the reader silently.
- `target/` is a link lain did not make. `spec/lain/confine/profiles_spec.rb:438-444` pins that refusal, and it stays.

### A7: Cover a ranged bash read with a bash secrets release of the whole file          [risk: high]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/approval/remembered_allow.rb` (`#released`, `pure_read?`), `lib/lain/middleware/withhold_automatic_output.rb`, `spec/lain/approval/remembered_allow_spec.rb`, `spec/lain/middleware/withhold_automatic_output_spec.rb`
**Reuse:** `Sensitivity::Ledger#released_files?` (path, whole-file digest, requester), `Parked::Queue#released_files`
**Shared-file wiring:** none
**Reachable from:** `CLI::Switchboard#remembered_allows` (`lib/lain/cli/switchboard.rb:651`) -> `Approval::Judged(allows:)`

Today a bash release replays only for a pure read whose `Disclosure#whole_files` names whole files (`remembered_allow.rb:72-77`). A `sed -n` range over the same file has no whole-file entry, so it misses. The release key is the file's whole-file digest, computed when the ranged call is weighed.

**Acceptance criteria**

```gherkin
Scenario: A secrets answer on grep covers a following sed range of the same file
  Given the human answered secrets for grep over whisper.cpp (16 regions), and the file is unchanged
  When the same requester runs sed -n '5190,5260p' whisper.cpp
  Then it does not park, and its output is not withheld

Scenario: A changed file is asked again
  Given the file's bytes changed after the release
  When the sed range runs
  Then it parks as today

Scenario: Another requester is asked
  Given a different child runs the sed range
  Then it parks
```
Spec file: `spec/lain/approval/remembered_allow_spec.rb`, `spec/lain/middleware/withhold_automatic_output_spec.rb`

**Stop and report if:**
- Computing the whole-file digest for a ranged read would scan a file over the disclosure cap. Then the release stays whole-file only for files under the cap. Say how many trial files are over it.

### A17: Let read_file honour a whole-file secrets release          [risk: high]

**Depends on:** A7
**Files:** `lib/lain/middleware/redact_secret_reads.rb`, `spec/lain/middleware/redact_secret_reads_spec.rb`
**Reuse:** `Sensitivity::Ledger#released_files?`, `Ledger#release(path, regions)`
**Shared-file wiring:** none
**Reachable from:** `CLI::ToolGuard` (`lib/lain/cli/tool_guard.rb:690`), which builds `Middleware::RedactSecretReads` for every agent's stack

`read_file` masking keys its releases on region digests (`redact_secret_reads.rb:291`). A whole-file release that a bash secrets answer recorded therefore never reaches it today.

**Acceptance criteria**

```gherkin
Scenario: A bash secrets release covers a following read_file of the same file
  Given the human answered secrets for grep over whisper.cpp, and the file is unchanged
  When the same requester runs read_file whisper.cpp with offset 5190
  Then it does not park, and nothing in it is masked

Scenario: A changed file or another requester is asked again
  Then read_file parks as today
```
Spec file: `spec/lain/middleware/redact_secret_reads_spec.rb`

**Stop and report if:**
- Honouring the release means `RedactSecretReads` reads the queue's state directly. It must read the shared `Sensitivity::Ledger` instead. Name the seam.

### A8: Recognise a compiled binary before the scanner's size cap          [risk: medium]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/approval/disclosure.rb` (`Scanner#counted`), `spec/lain/approval/disclosure_spec.rb`
**Reuse:** `Binary.of?` / `Binary.magic?`
**Shared-file wiring:** none
**Reachable from:** `Approval::Disclosure.of` in the production ladder

**Acceptance criteria**

```gherkin
Scenario: A 2 MB ELF is scanned as a binary, not as raw bytes
  Given a 2 MB ELF with no embedded secret
  When a call names it
  Then the disclosure reports 0 regions, not "100 or more"

Scenario: A 2 MB ELF with an embedded token still reports it (near miss)
  Given a 2 MB ELF whose printable strings hold a github_pat_ shaped token in its first 256 KB
  Then the disclosure reports 1 region
```
Spec file: `spec/lain/approval/disclosure_spec.rb`

**Stop and report if:**
- The scanner's labelled corpora (`spec/fixtures/sensitivity/digest_corpus.yml`, `hinted_corpus.yml`) lose a true positive.

### A9: Do not scan a file that a call only lists          [risk: high]

**Depends on:** A8
**Files:** `lib/lain/shell/named/operand_roles.rb`, `lib/lain/approval/disclosure.rb`, `spec/lain/shell/named/operand_roles_spec.rb`, `spec/lain/approval/disclosure_spec.rb`
**Reuse:** `OperandRoles::ROLES`
**Shared-file wiring:** none
**Reachable from:** `Approval::Disclosure.of` over `Shell::Named` paths

**Acceptance criteria**

```gherkin
Scenario: ls, find, stat and file name a file without reading it
  When the agent runs find target/release -newer Cargo.toml -name 'm0*'; ls -la target/release/m0-spike; stat target/release/m0-spike
  Then the disclosure scans none of those paths

Scenario: find -exec cat still reads (near miss)
  When the agent runs find . -name x -exec cat {} \;
  Then the matched paths are scanned as reads
```
Spec file: `spec/lain/shell/named/operand_roles_spec.rb`, `spec/lain/approval/disclosure_spec.rb`

**Stop and report if:**
- `find` with `-exec`, `-execdir`, `-ok`, `-fprint` or `-delete` cannot be told apart from a plain listing by the operand model. Those stay reads or writes.

### A10: Read git grep, ag and ack patterns as patterns, not files          [risk: medium]

**Depends on:** A9
**Files:** `lib/lain/shell/named/operand_roles.rb`, `spec/lain/shell/named/operand_roles_spec.rb`
**Reuse:** `DISPLACING` (`-e`, `-f`)
**Shared-file wiring:** none
**Reachable from:** `Shell::Named.from`, then `Approval::Disclosure.unscanned`

**Acceptance criteria**

```gherkin
Scenario: The git grep alternation is not listed as a file
  When the agent runs git grep -n '885098\|2aa269' spike/m0
  Then the park's unscanned list does not name '885098\|2aa269'
```
Spec file: `spec/lain/shell/named/operand_roles_spec.rb`

**Stop and report if:**
- `git grep`'s `<rev>` operand and its pathspecs after `--` are read as files today. Keep them as they are, and change only the pattern.

### A11: Allow the toolchain listing and whisper.cpp tokens the scanner flagged          [risk: medium]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/sensitivity/entropy.rb`, `spec/lain/sensitivity/entropy_spec.rb`
**Reuse:** `Entropy::WORD_SEGMENT`, `CONTENT_ADDRESSED`; memory `scanner-allowlists-not-keyword-gate`
**Shared-file wiring:** none
**Reachable from:** `Sensitivity::Regions.detect` via `Middleware::WithholdAutomaticOutput`

First extract the flagged tokens. Run `Sensitivity::Regions.detect` over a live `ls ~/.rustup/toolchains/*/bin` and over `~/.cargo/registry/src/*/whisper-rs-sys-0.15.0/whisper.cpp/src/whisper.cpp`, and print the token shapes, never a value.

**Acceptance criteria**

```gherkin
Scenario: Each flagged public token shape passes, with a near miss kept
  Given each extracted shape as a fixture
  Then Regions.detect finds 0 regions in it
  And a near-miss token of the same length with a real secret's keyword still counts
```
Spec file: `spec/lain/sensitivity/entropy_spec.rb`

**Stop and report if:**
- A shape can only pass by lowering the entropy threshold. Allowlists only, per the ruling.
- The labelled corpora lose a true positive.

### A12: Answer an identical re-send of a postponed call at once with the postpone          [risk: medium]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/approval/parked/queue.rb` (`#remember`), `spec/lain/approval/parked/queue_spec.rb`, `spec/lain/middleware/remembered_denials_spec.rb`
**Reuse:** `Queue#remember_call`, `Middleware::RememberedDenials`, `Queue#forget_lapsed`
**Shared-file wiring:** none
**Reachable from:** `Approval::Escalation::Surfaces#waiting` (timeout under `silence: :hold`) -> `Queue#remember`

**Acceptance criteria**

```gherkin
Scenario: A re-sent postponed call does not park again until the human speaks
  Given a bash call postponed after the approval timeout with nobody there
  When the agent sends the identical call
  Then it returns at once with the postpone text, and no new park opens
  And when the human types any line, the next identical call parks again

Scenario: A different call still parks
  When the agent sends a different command
  Then it parks
```
Spec file: `spec/lain/approval/parked/queue_spec.rb`, `spec/lain/middleware/remembered_denials_spec.rb`

**Stop and report if:**
- `DenialBreaker` would count each replayed postpone as a denial and stop the agent. Replays must not count.

### A13: Say "not an answer" at the approval prompt and name the words it takes          [risk: low]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/frontend/approval_policy.rb`, `spec/lain/frontend/approval_policy_spec.rb`
**Reuse:** `Approval::Reply::Unrecognised`; the nvim `ApprovalView#unknown` wording
**Shared-file wiring:** none
**Reachable from:** `Frontend::ApprovalPolicy` in the input pane's prompt path

**Acceptance criteria**

```gherkin
Scenario: An unoffered word is refused visibly
  Given a [y/N] prompt for an unrunnable call
  When the human types network
  Then the pane prints "not an answer: network (this prompt takes y or n)" and the prompt stays open
```
Spec file: `spec/lain/frontend/approval_policy_spec.rb`

**Stop and report if:**
- An unrecognised answer at a gate (`Gate::Unheard`) prints differently. Match its text rather than add a 3rd wording.

### A14: Gate a read of a protected path the same way in bash and in read_file          [risk: high]

**Depends on:** A4
**Files:** `lib/lain/approval/judgement.rb`, `lib/lain/sensitivity/policy.rb`, `spec/lain/approval/judged_spec.rb`, `spec/lain/sensitivity/policy_spec.rb`. The reproduction picks 1 of the 2 lib files; the other stays untouched.
**Reuse:** `Sensitivity::PROJECT_RUBY`, `ORACLE_APPROVABLE`, `Policy#judge(within:)`
**Shared-file wiring:** none
**Reachable from:** `Approval::Judged` for bash, and `Sensitivity::Policy#gates?` for read_file, in a leased checkout

First reproduce it. In a leased worktree, run `read_file .lain/config.rb` and then `bash cat .lain/config.rb` through the production ladder, and record the rung that settles each.

**Acceptance criteria**

```gherkin
Scenario: Both tools park a protected read in a leased checkout
  Given a leased worktree whose .lain/config.rb exists
  When a child runs read_file .lain/config.rb, then bash cat .lain/config.rb
  Then both park with the protected reason, and neither is judge-approved

Scenario: A human approval of one is not replayed for the other tool
  Given the human approved the read_file
  When the child runs bash cat .lain/config.rb
  Then it parks
```
Spec file: `spec/lain/approval/judged_spec.rb`

**Stop and report if:**
- The free read at 07:53 came from `RememberedAllow#exact` replaying an earlier human allow. That is by design (QA round 30, "human allows remembered exactly under auto"). Narrow the card to the bash gap only, and report.

### A15: Ask the judge with thinking off when its model accepts that          [risk: medium]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/cli/wiring/judge_source.rb`, `spec/lain/cli/wiring/judge_source_spec.rb`
**Reuse:** `Provider::Ollama#thinking_levels`, `Provider::Ollama::Encoding::THINK_KEY`
**Shared-file wiring:** none
**Reachable from:** `CLI::Wiring` -> `JudgeSource.for` -> `Approval::Judge#ask`

This fixes a fault, not a cost: 5 of 88 judge calls ran out of their 4,096 output tokens before the verdict word and parked as "the judge could not be asked". The user's ruling against child caps is about roles, and the judge is not a role.

**Acceptance criteria**

```gherkin
Scenario: A thinking-capable ollama judge model is asked with think false
  Given the judge model reports thinking levels
  When the judge asks
  Then the request carries think: false

Scenario: A model with no thinking support gets no think field
  Then the request has no think key
```
Spec file: `spec/lain/cli/wiring/judge_source_spec.rb`

**Stop and report if:**
- glm-5.3 on ollama-cloud refuses `think: false` with a 400. Then send the lowest level it lists. Check against a recorded probe, never the live API.

### A16: Deliver a human's approval note to the requesting agent          [risk: medium]

**Depends on:** A12
**Files:** `lib/lain/approval/parked/queue.rb` (`Pending#approval_note`), `lib/lain/approval/escalation.rb` (`Ruling.allow` note), `lib/lain/middleware/gate.rb`, `spec/lain/middleware/gate_spec.rb`, `spec/lain/approval/parked/queue_spec.rb`
**Reuse:** the deny path, `Ruling.deny(said:)` -> `Middleware::Gate#refusal`
**Shared-file wiring:** none
**Reachable from:** `Middleware::Gate#call` in every agent's `Middleware::Stack`

**Acceptance criteria**

```gherkin
Scenario: "y, note from the human: keep spike/m0" reaches the agent
  When the human approves a parked bash call with that note
  Then the call runs, and its tool_result ends with a line "the human approved this, and said: keep spike/m0"

Scenario: A plain y adds nothing
  Then the tool_result is unchanged
```
Spec file: `spec/lain/middleware/gate_spec.rb`

**Stop and report if:**
- The note would ride a result that `WithholdAutomaticOutput` withholds. The note must survive a withheld result.

### Stream I: identity

### I1: Alias the provider account name in a provider's error text          [risk: medium]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/provider/http/error_middleware.rb`, `spec/lain/provider/http/error_middleware_spec.rb`
**Reuse:** `Sensitivity::Secrets::Identity` placeholder style
**Shared-file wiring:** none
**Reachable from:** `Provider::Ollama` Faraday stack -> `ErrorMiddleware`, including `Provider::Ollama::StreamedFailure#reraise`

**Acceptance criteria**

```gherkin
Scenario: The usage-limit text names no account
  Given the 429 body {"error":"you (someone) have reached your session usage limit ... (ref: x)"}
  When the error is raised on the streamed and the unstreamed path
  Then its message reads "you (<lain:account>) have reached your session usage limit ..."
  And StopReason.for still answers :quota
```
Spec file: `spec/lain/provider/http/error_middleware_spec.rb`

**Stop and report if:**
- The fixture would need the real account name. Use a placeholder name, per the quota brief.

### I2: Tell the model that placeholder paths work as written          [risk: low]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/prompt/environment.rb`, `spec/lain/prompt/environment_spec.rb`
**Reuse:** `Middleware::RestoreIdentity`
**Shared-file wiring:** the main session rebaselines the `spec/lain/prompt/slots_spec.rb` digests inside this card's commit, since `Slots#digests` covers the Environment bytes
**Reachable from:** `Prompt::Environment` in every system prompt render

**Acceptance criteria**

```gherkin
Scenario: The environment block says placeholders are usable
  When the system prompt renders
  Then it says that paths spelled /home/<lain:user>/... work as written in tool input, and that the agent should not rebuild them with $(whoami) or $HOME
```
Spec file: `spec/lain/prompt/environment_spec.rb`

**Stop and report if:**
- `RestoreIdentity` does not restore inside a bash `command` string. Then the sentence is false. Report instead.

### Stream E: the epic lifecycle

### E1: Carry the human's latest gate deny or hold reason into the issue's next brief          [risk: high]

**Depends on:** E10
**Files:** `lib/lain/cli/epic_driver/issue_actor.rb` (`Brief`, `#call`), `lib/lain/cli/epic_driver/factory.rb` (pass the signoff fold to `IssueActor`, near line 652), `spec/lain/cli/epic_driver/issue_actor_spec.rb`, `spec/lain/cli/epic_driver/factory_spec.rb`
**Reuse:** the `Signoff` / `GateView` fold over every session file (`SessionJournals.of(@paths, ...)`, `factory.rb:714`)
**Shared-file wiring:** none
**Reachable from:** `CLI::EpicDriver::Factory#actors` (`factory.rb:652`) -> `IssueActor#call` -> `#adopted(prompt: brief)`

**Acceptance criteria**

```gherkin
Scenario: A deny from the CLI reaches the relaunched orchestrator
  Given lain epic deny <digest> --reason="keep spike/ on spike/m0; land only docs/m0-findings.md" journaled in its own session file
  When /implement-epic relaunches and builds the m0-spike orchestrator
  Then its brief has a "the human's last gate ruling" section quoting the reason whole, with the stage and the sha it ruled on

Scenario: An approved gate adds nothing
  Then the brief has no such section
```
Spec file: `spec/lain/cli/epic_driver/issue_actor_spec.rb`

**Stop and report if:**
- The fold must read every session file on each brief. Count the files it opens for the nyotes state directory, and report it if the fold is built more than once per run.

### E2: Hand a relaunched role a summary of its stopped attempt          [risk: high]

**Depends on:** E1
**Files:** `lib/lain/cli/epic_driver/issue_actor.rb`, `lib/lain/cli/epic_driver/tip_tests.rb`, `lib/lain/cli/epic_driver/factory.rb` (pass the fold to `TipTests`, near line 576), `spec/lain/cli/epic_driver/issue_actor_spec.rb`, `spec/lain/cli/epic_driver/tip_tests_spec.rb`
**Reuse:** `Brief#standing`, `Brief#earlier_work`, the `RunInterrupted` and child `message` records
**Shared-file wiring:** none
**Reachable from:** `Factory#actors` -> `IssueActor#call`, and `Factory` (near line 576) -> the red step's `TipTests` prompt

**Acceptance criteria**

```gherkin
Scenario: The orchestrator learns where the stopped attempt was
  Given a kept branch with 3 commits over the epic tip, and a stopped attempt whose last text and todos are journaled
  When the issue relaunches
  Then the brief lists the branch's commits (subject and diffstat), the attempt's stop reason, its last open todos, and the last paragraph it wrote

Scenario: The test engineer learns what its last attempt found
  Given a test_engineer attempt stopped on quota after a toolchain probe
  When the red step relaunches
  Then its prompt carries the previous attempt's last text and its answered questions
```
Spec file: `spec/lain/cli/epic_driver/issue_actor_spec.rb`, `spec/lain/cli/epic_driver/tip_tests_spec.rb`

**Stop and report if:**
- The last text is a child's, and a child's words "stay in its own record" (`Agent::ToolDelivery#report_text`). Reading them for a brief is allowed, but say which record you read.

### E3: Give reviewers their own iteration row, and count a ceiling end apart from a failure          [risk: medium]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/budget/table.rb`, `lib/lain/review/critique.rb`, `lib/lain/epic/review_pack.rb`, `spec/lain/budget/table_spec.rb`, `spec/lain/review/critique_spec.rb`, `spec/lain/epic/review_pack_spec.rb`
**Reuse:** `Budget::Exceeded`
**Shared-file wiring:** none
**Reachable from:** `Role#budget` for spawned reviewers; `Tools::EpicReview` -> `Review::Critique#answer`

**Acceptance criteria**

```gherkin
Scenario: A reviewer row exists
  Then reviewer_code, reviewer_sre, reviewer_security and reviewer_dba get 40 iterations

Scenario: A ceiling end is its own outcome
  Given a critic stops on its ceiling with no verdict
  Then the review records outcome "ceiling", spends 1 attempt, and does not count toward FAILED_ROUNDS
```
Spec file: `spec/lain/review/critique_spec.rb`, `spec/lain/epic/review_pack_spec.rb`

**Stop and report if:**
- A caller's explicit `iterations:` (`Tools::Subagent#spawn_budget`) overrides the row for the epic's reviewer spawns. Name the caller.

### E4: Tell a reviewer which files are the change under review          [risk: medium]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/tools/subagent.rb` (reviewer spawns), `spec/lain/tools/subagent_spec.rb`
**Reuse:** `Subagent::Reviewing`, the cut's base sha
**Shared-file wiring:** none
**Reachable from:** `Tools::Subagent#spawn_one_shot` for a `reviewer_*` role

**Acceptance criteria**

```gherkin
Scenario: A reviewer's prompt lists the change
  Given an issue branch 2 commits over its base that changes docs/m0-findings.md and adds .spike-logs/run1.out
  When the orchestrator spawns reviewer_code
  Then the child's prompt ends with "files in the change under review" listing both paths with their line counts
```
Spec file: `spec/lain/tools/subagent_spec.rb`

**Stop and report if:**
- `lib/lain/tools/subagent.rb` is over its `Metrics/ClassLength` ceiling with this change. Extract the block builder to its own file.

### E5: Add a read-only git_show tool for reviewers          [risk: high]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/tools/git_show.rb` (new), `lib/lain/role/catalog.rb`, `lib/lain/cli/wiring/toolset_build.rb`, `spec/lain/tools/git_show_spec.rb` (new), `spec/lain/role/catalog_spec.rb`, `spec/lain/tools/side_effects_spec.rb` (AUDIT), `spec/lain/tools/tool_surface_spec.rb`, `spec/lain/tools/parallel_safety_spec.rb`, `spec/tool_bounds_discipline_spec.rb`, `spec/support/tool_registry.rb` (BUILDERS), `spec/lain/cli/wiring/toolset_build_spec.rb` (its "only the four read tools" example)
**Reuse:** `lib/lain/tools/read_file.rb` (window, bounds, masking), `Middleware::RedactSecretReads`, `Sensitivity::Policy`, `Tool::Bounds::CEILINGS`
**Shared-file wiring:** none
**Reachable from:** `CLI::Wiring::ToolsetBuild` registering it for `reviewer_code` from `Role::Catalog`

**Acceptance criteria**

```gherkin
Scenario: A reviewer reads a file on another ref
  Given spike/m0 holds .spike-logs/run8.out
  When reviewer_code calls git_show with ref spike/m0 and path .spike-logs/run8.out
  Then it gets the file's text, windowed like read_file

Scenario: A reviewer lists a ref's log
  When it calls git_show with ref spike/m0 and log 5
  Then it gets 5 lines of oneline log

Scenario: Secrets and protected paths are gated like read_file
  When the path is a denied or protected path, or holds a secret region
  Then it is refused or masked exactly as read_file would be
```
Spec file: `spec/lain/tools/git_show_spec.rb`

**Interface**

```ruby
class Lain::Tools::GitShow < Lain::Tool
  class Input < Lain::Tool::Input
    attribute :ref, :string            # a branch, tag or sha the repository reaches
    attribute :path, :string           # optional; with it, the blob; without it, the log
    attribute :log, :integer           # optional count, at most 50
  end
end
```

**Stop and report if:**
- A ref can name another repository's objects through `alternates` or a submodule. Refuse every ref outside the checkout's own object store.

### E6: Choose each role's model from config          [risk: medium]

**Depends on:** E5
**Files:** `lib/lain/config/builder.rb` (a `roles` verb), `lib/lain/config/roles.rb` (new), `lib/lain/config.rb` (a `roles` reader), `lib/lain/skill/role_spawn.rb`, `lib/lain/cli/wiring/toolset_build.rb` (pass roles to `RoleSpawn`, near line 554), `lib/lain/cli/epic_submit.rb` (pass roles to `RoleSpawn`, near line 1228), `spec/lain/config/roles_spec.rb` (new), `spec/lain/config/builder_spec.rb`, `spec/lain/skill/role_spawn_spec.rb`
**Reuse:** `Config::Builder#declare`, `RoleSpawn#build_subagent(model:)`, `Tools::Subagent::ModelChoice#bind`
**Shared-file wiring:** none
**Reachable from:** `CLI::Wiring::ToolsetBuild` (near line 554) and `CLI::EpicSubmit` (near line 1228), both constructing `Skill::RoleSpawn`

**Acceptance criteria**

```gherkin
Scenario: A configured reviewer model is used
  Given the user config: roles reviewer_code: { model: "qwen3:32b" }
  When the epic spawns reviewer_code
  Then the child's requests name qwen3:32b, and the chat's model is unchanged

Scenario: An unknown role or key is refused at load
  Given roles reviewr_code: { model: "x" } or roles reviewer_code: { max_tokens: 1 }
  Then config load raises a Refusal naming the line
```
Spec file: `spec/lain/config/roles_spec.rb`, `spec/lain/skill/role_spawn_spec.rb`

**Interface**

```ruby
# ~/.config/lain/config.rb or .lain/config.rb
roles reviewer_code: { model: "qwen3:32b" }, test_engineer: { model: "glm-5.3" }
```

**Stop and report if:**
- The role-named spawn resolves its model in `Tools::Subagent` rather than `RoleSpawn`. Then the change lands in `lib/lain/tools/subagent.rb`, which E4 and U1 edit, so stop and report.
- A skill's `model:` front matter and the role config disagree. The skill wins, as the more specific choice. Confirm `spec/lain/middleware/skill_dispatch_spec.rb` pins that order.
- `Config::Builder` (307 of 310 lines) would cross its `Metrics/ClassLength` ceiling. Keep the verb a 1-line `declare` and the table in `Config::Roles`.

### E7: Say at the gate when the gated commit is not the reviewed one          [risk: medium]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/epic/submission.rb` (`#reviewer_line`), `spec/lain/epic/submission_spec.rb`
**Reuse:** `Placement#diffstat`, `reviewer_reads.reads`
**Shared-file wiring:** none
**Reachable from:** `CLI::EpicSubmit#implementation` -> `Submission#gate_question`

**Acceptance criteria**

```gherkin
Scenario: An amend after review is shown
  Given the review read 6 files at c6cb913 and the gate is at 5451b22, which changes docs/m0-findings.md by 27+ and 25-
  Then the gate says "review read 6 files at c6cb913; the gate is at 5451b22, which changes 1 file the review read (docs/m0-findings.md)"
```
Spec file: `spec/lain/epic/submission_spec.rb`

**Stop and report if:**
- The reviewed sha is no longer in the repository. Say "not reachable", and never raise.

### E8: Show an in-flight issue with no live run as stopped          [risk: medium]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/epic/progress.rb`, `lib/lain/cli/epic.rb` (`Report#ready`), `spec/lain/epic/progress_spec.rb`, `spec/lain/cli/epic_spec.rb`
**Reuse:** the issue lease anchors, `RunInterrupted`
**Shared-file wiring:** none
**Reachable from:** `lain epic status` -> `CLI::Epic::Report`

**Acceptance criteria**

```gherkin
Scenario: Nothing runs after a stopped run
  Given 21 issues stored in_flight and no live lease for any of them
  When lain epic status runs
  Then it prints "4/25 done, 21 stopped (no run holds them)" and lists the issues /implement-epic would start next
```
Spec file: `spec/lain/cli/epic_spec.rb`

**Stop and report if:**
- Liveness cannot be read without the daemon. Fall back to the lease file's holder pid, and report which you used.

### E9: Recover a held live gate's question in the epic queue          [risk: low]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/cli/epic_queue.rb` (`Parks`, `Row#to_s`), `spec/lain/cli/epic_queue_spec.rb`
**Reuse:** `AwaitingHuman.lead`
**Shared-file wiring:** none
**Reachable from:** `lain epic queue` -> `CLI::EpicQueue`

**Acceptance criteria**

```gherkin
Scenario: The held gate's question is shown
  Given a live gate wrote awaiting_human (not deferred) and then went held on its timeout
  When lain epic queue runs
  Then the row shows the gate's question, and "evidence: none (no adjudication ran)"
```
Spec file: `spec/lain/cli/epic_queue_spec.rb`

**Stop and report if:**
- Two gates for the same issue and stage are open. Match on `ref`, never on order.

### E10: Read gate state when the run's end summary is printed          [risk: low]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/cli/epic_driver/factory.rb` (`Unopened`, `Run#reported_lines`), `spec/lain/cli/epic_driver/run_spec.rb`
**Reuse:** `GateView`
**Shared-file wiring:** none
**Reachable from:** `CLI::EpicDriver::Run` end of run

**Acceptance criteria**

```gherkin
Scenario: A gate denied from the CLI during the run reads as denied
  Given the gate went held at 23:53 and was denied from the CLI at 06:18
  When the run ends at 06:30
  Then the summary says denied, with the reason's first line
```
Spec file: `spec/lain/cli/epic_driver/run_spec.rb`

**Stop and report if:**
- `factory.rb` is over its class length ceiling. Extract the summary to its own file.

### E11: Name the question an inbox answer goes to, and list held gates          [risk: medium]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/cli/human_replies.rb` (`#drain_at_prompt`), `lib/lain/frontend/tty.rb` (`drain`, `accepted`), `spec/lain/cli/human_replies_spec.rb`, `spec/lain/frontend/tty_spec.rb`
**Reuse:** `InboxRow`, `asker`, `SignoffQueue#held_items`
**Shared-file wiring:** none
**Reachable from:** `/inbox` -> `CLI::Command::Inbox` -> `HumanReplies#drain_at_prompt`

**Acceptance criteria**

```gherkin
Scenario: The prompt says who it answers
  Given the oldest open question is the test_engineer's sandbox question
  When the human types /inbox
  Then the prompt reads "human> (answering test_engineer: The sandbox's workspace tier refuses ...) "

Scenario: A held gate is listed with how to answer it
  Given the m0-spike gate is held
  Then /inbox lists it as "held gate m0-spike implementation: lain epic approve|deny <digest>"
  And a typed line never answers it
```
Spec file: `spec/lain/cli/human_replies_spec.rb`, `spec/lain/frontend/tty_spec.rb`

**Stop and report if:**
- `spec/reply_surface_discipline_spec.rb` forbids a held gate in the inbox listing. Name the rule.

### E12: Create a written file's missing parent directories inside the agent's roots          [risk: medium]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/tools/write_file.rb`, `spec/lain/tools/write_file_spec.rb`
**Reuse:** `Tool::FileTarget`, `JournalsWrites`
**Shared-file wiring:** none
**Reachable from:** `Tools::WriteFile#perform` behind the gate

**Acceptance criteria**

```gherkin
Scenario: A new crate's files are written in 1 call each
  When write_file writes .spike/ws/crates/a/src/lib.rs where .spike/ws does not exist
  Then the directories are made and the file is written

Scenario: A parent outside the write roots is refused before any mkdir
  When the path's parent lies outside the gate's allowed roots
  Then nothing is created
```
Spec file: `spec/lain/tools/write_file_spec.rb`

**Stop and report if:**
- The gate checks the file but not its new parents. A `mkdir_p` through a symlinked ancestor must be refused.

### E13: Return the first window of an over-ceiling read instead of refusing          [risk: medium]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/tools/read_file.rb`, `spec/lain/tools/read_file_spec.rb`
**Reuse:** `WINDOWS`, `BOUND`
**Shared-file wiring:** none
**Reachable from:** `Tools::ReadFile#perform`

**Acceptance criteria**

```gherkin
Scenario: A 20 KB doc reads in 1 call plus continuations
  When read_file reads a 20,000-byte file with no offset
  Then it returns the lines that fit 16 KiB and ends with "N of M lines shown; continue with offset: N+1"
```
Spec file: `spec/lain/tools/read_file_spec.rb`

**Stop and report if:**
- A partial window breaks `RedactSecretReads`' whole-file accounting. Then the first window counts as a partial read, and partial reads must stay correct.

### E14: Show the expected shape in a tool input refusal          [risk: low]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/tool/input.rb`, `spec/lain/tool/input_spec.rb`
**Reuse:** the JSON Schema each `Tool::Input` already declares
**Shared-file wiring:** none
**Reachable from:** `Tool::Input` validation for every tool

**Acceptance criteria**

```gherkin
Scenario: ask_human's options shape error carries an example
  When ask_human is called with options: ["grant", "no"]
  Then the error names the field and shows 1 valid element: {"id": "grant", "label": "..."}
```
Spec file: `spec/lain/tool/input_spec.rb`

**Stop and report if:**
- The example would be built from a schema with `oneOf`. Show the first branch only.

### E15: Split a spike issue's branch before its gate, so only the deliverable lands          [risk: high]

**Depends on:** E2, E6
**Files:** `lib/lain/epic/issue_view.rb` (`#kind`), `lib/lain/epic/spike_split.rb` (new), `lib/lain/cli/epic_submit.rb` (call the split before the implementation gate), `lib/lain/cli/epic_driver/issue_actor.rb` (1 brief line naming the kind), `spec/lain/epic/issue_view_spec.rb`, `spec/lain/epic/spike_split_spec.rb` (new), `spec/lain/cli/epic_submit_spec.rb`
**Reuse:** `IssueView#allowed_paths`, `Placement#outside_scope`
**Shared-file wiring:** none
**Reachable from:** `CLI::EpicSubmit#implementation`, before `Submission#gate_question`

The shape is decided here. At submission, a `spike` issue's full tip is kept as `refs/heads/spike/<issue-id>`. The issue branch is then rewritten to 1 commit over its base holding only the allowed paths, at their tip contents. The gate, its diffstat and the landing all see that commit, so nothing lands that the gate did not show.

**Acceptance criteria**

```gherkin
Scenario: A spike is gated and lands with only its deliverable
  Given an issue with "## Kind" "spike" and "## Allowed paths" "docs/m0-findings.md", whose branch also adds spike/ and .spike-logs/
  When it is submitted for its implementation gate
  Then refs/heads/spike/<issue-id> points at the old tip
  And the gated commit changes only docs/m0-findings.md, with the old tip's contents for it

Scenario: An issue without a Kind section is submitted as today
  Then its branch, digest and gate are unchanged
```
Spec file: `spec/lain/epic/spike_split_spec.rb`, `spec/lain/cli/epic_submit_spec.rb`

**Stop and report if:**
- A spike issue has no `## Allowed paths` section. Refuse the split with a message naming the missing section; never land the whole branch.
- The rewrite needs a force-update of a branch another worktree has checked out. Name the lease that holds it.

### E16: Pause the main chat on a usage limit as children do          [risk: high]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/cli/repl/ask.rb` (`#refuse`), `spec/lain/cli/repl/ask_spec.rb`
**Reuse:** `Agent::QuotaWait`
**Shared-file wiring:** none
**Reachable from:** `CLI::Repl` -> `Repl::Ask`

**Acceptance criteria**

```gherkin
Scenario: A quota stop in the chat waits and resumes
  Given a provider stub that answers a quota error with a balance reset 2 minutes ahead, then succeeds
  When the human's prompt runs
  Then the chat prints "paused: session quota, resumes at HH:MM", waits on an injected clock, and then answers the same prompt

Scenario: /stop ends the wait
  When the human types /stop during the wait
  Then the wait ends, and the run is recorded as interrupted with reason quota
```
Spec file: `spec/lain/cli/repl/ask_spec.rb`

**Stop and report if:**
- `CLI::Conductor` (`lib/lain/cli/conductor.rb:356`) runs the same path without a TTY. Cover both, or report which one this card leaves out.

### Stream U: the chat pane, notices and the herdr guest

### U4: Show paths to the human relative to the agent's checkout, with identity restored          [risk: medium]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/display_path.rb` (new), `spec/lain/display_path_spec.rb` (new)
**Reuse:** `Prompt::Environment.tilde` (`lib/lain/prompt/environment.rb:44-49`), `Sensitivity::Secrets::Identity#restore`, `WorkerEnv#checkout`
**Shared-file wiring:** none
**Reachable from:** used by U3 (`approval/parked/queue.rb`), U11 (`agent_states/notices.rb`) and U1's decorator. It sits outside `frontend/`, so domain code does not depend on the frontend.

**Acceptance criteria**

```gherkin
Scenario: A path inside the checkout is relative
  Given checkout /home/u/.local/state/lain/worktrees/a/b
  Then /home/<lain:user>/.local/state/lain/worktrees/a/b/docs/x.md shows as docs/x.md

Scenario: A path outside the checkout is home-relative, in the real spelling
  Then /home/<lain:user>/.cargo/registry shows as ~/.cargo/registry
```
Spec file: `spec/lain/display_path_spec.rb`

**Interface**

```ruby
module Lain::DisplayPath
  def self.in(text, checkout:, identity:) # -> String with every absolute path shortened
end
```

**Stop and report if:**
- `spec/lain_spec.rb` refuses a new top-level `Lain::` constant. Then place it at `lib/lain/requester/display_path.rb`.
- A caller applies it after `TextMask`. A shortened path must never cut a mask's placeholder, so stop and name the caller.

### U1: Name the agent on each child's tool line          [risk: medium]

**Depends on:** U4, E4
**Files:** `lib/lain/tools/subagent.rb` (the child's display, line 2251), `lib/lain/tools/subagent/labelled_display.rb` (new), `lib/lain/telemetry/tool_called.rb` (`who`), `lib/lain/frontend/decorators/tool_called.rb`, `spec/lain/tools/subagent/labelled_display_spec.rb` (new), `spec/lain/frontend/decorators/tool_called_spec.rb`, `spec/lain/telemetry/tool_called_spec.rb`, `spec/lain/telemetry/round_trip_spec.rb`
**Reuse:** `CLI::JournalTee`, `Lain::DisplayPath`; `Telemetry::ToolCalled#with`
**Shared-file wiring:** none
**Reachable from:** `Tools::Subagent` building each child's `display:` (`subagent.rb:2251`), which wraps the parent's display channel

`display_as` is not in scope where `Agent#built_tool_runner` builds the announcer, so the label is stamped where the child's display is built. `Agent` (309 of 310 lines) is not touched.

**Acceptance criteria**

```gherkin
Scenario: A child's tool line carries its label
  Given the m0-review child runs grep
  Then its line reads "m0-review ▸ [7ntz] grep pattern in docs/m0-findings.md"

Scenario: The main chat's lines are unchanged
  Then main's lines carry no label
```
Spec file: `spec/lain/frontend/decorators/tool_called_spec.rb`, `spec/lain/tools/subagent/labelled_display_spec.rb`

**Stop and report if:**
- A grandchild's events pass through 2 labelled displays. The innermost label wins. Say how it is kept.

### U2: Print a tool line once, when it finishes          [risk: medium]

**Depends on:** U1, E11
**Files:** `lib/lain/frontend/decorators/tool_called.rb`, `lib/lain/frontend/tty.rb` (start-line timer only), `spec/lain/frontend/decorators/tool_called_spec.rb`, `spec/lain/frontend/tty_spec.rb`
**Reuse:** `Telemetry::ToolCalled` phases
**Shared-file wiring:** none
**Reachable from:** `Frontend::TTY#print_above` for `ToolCalled`

**Acceptance criteria**

```gherkin
Scenario: A call that ends before the start delay prints 1 line
  Given an injected clock, and a call whose end event arrives before the start delay passes
  Then the pane shows only "▸ [7ntz] grep ... ok 0.4s"

Scenario: A call still open at the start delay shows it is running
  Given the injected clock passes the start delay with the call still open
  Then a "▸ [7ntz] bash cargo test … running" line prints, and the finish line prints when the end event arrives
```
Spec file: `spec/lain/frontend/tty_spec.rb`

**Stop and report if:**
- The nvim journal view reads the start lines from the pane text. It must read the journal, so check `lib/lain/frontend/neovim/journal_view.rb`.

### U6: Show a failed tool's 1-line human summary, not the model's instructions          [risk: medium]

**Depends on:** U2, E13
**Files:** `lib/lain/tool.rb` (`Tool::Result` `human:`), `lib/lain/tools/read_file.rb` (refusal summary), `lib/lain/agent/tool_runner/announcer.rb`, `spec/lain/agent/tool_runner/announcer_spec.rb`, `spec/lain/tools/read_file_spec.rb`
**Reuse:** `Announcer#outcome`
**Shared-file wiring:** none
**Reachable from:** `Announcer#finish` for every failed tool

First find the path that put the 5-line read refusal in the trial's pane. `Announcer#outcome` keeps only the first line.

**Acceptance criteria**

```gherkin
Scenario: The judge-deny and over-ceiling texts show 1 line to the human
  Then the pane shows "read_file refused: 21 KB, over the 16 KB window" and "judge denied: <reason's first sentence>"
  And the model's tool_result is unchanged
```
Spec file: `spec/lain/agent/tool_runner/announcer_spec.rb`

**Stop and report if:**
- The multi-line text came from `JudgeRuled` or a park reason, not the announcer. Retarget the card to that decorator, and report.

### U3: Show a parked bash call as a command, not a Ruby hash          [risk: medium]

**Depends on:** U4, A16, A13
**Files:** `lib/lain/approval/parked/queue.rb` (`Pending` faces), `lib/lain/cli/repl/approval_surfaces.rb` (`NOTE`), `lib/lain/frontend/approval_policy.rb` (`CALL`), `spec/lain/approval/parked/queue_spec.rb`, `spec/lain/cli/repl/approval_surfaces_spec.rb`, `spec/lain/frontend/approval_policy_spec.rb`, `spec/lain/seams/plain_chat_prompt_guards_spec.rb`
**Reuse:** `Pending#summary_face`, `Lain::DisplayPath`; control characters stay escaped (queue.rb comments near 115 and 180)
**Shared-file wiring:** none
**Reachable from:** `Approval::Escalation::Surfaces` announce, and the input-pane prompt

**Acceptance criteria**

```gherkin
Scenario: A heredoc commit message reads as lines
  Given a parked bash call whose command has a quoted heredoc
  Then the chat pane shows "m0-spike orchestrator asks to run (bash, in the issue checkout):" then the command's lines indented, with no \n or \" escapes
  And cwd is shown only when it differs from the agent's checkout

Scenario: Model text cannot forge a line
  Given a command holding an ANSI escape or a carriage return
  Then those are shown escaped
```
Spec file: `spec/lain/approval/parked/queue_spec.rb`, `spec/lain/seams/plain_chat_prompt_guards_spec.rb`

**Stop and report if:**
- `lain://approval` (`ApprovalView`) reads `call_face`. It keeps the full form.

### U5: Drop the "judge approved" echo line          [risk: low]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/frontend/decorators/judge_ruled.rb`, `spec/lain/frontend/decorators/judge_ruled_spec.rb`, `spec/lain/seams/judged_approval_spec.rb` (its examples near lines 92 and 115)
**Reuse:** none
**Shared-file wiring:** none
**Reachable from:** `Frontend::Decorators::Table` for `Telemetry::JudgeRuled`

**Acceptance criteria**

```gherkin
Scenario: An allow prints nothing in the chat pane, and a deny or defer still prints
  Given the judge allows a call
  Then no "the judge approved" line prints
  And a judge deny still prints 1 line
```
Spec file: `spec/lain/frontend/decorators/judge_ruled_spec.rb`

**Stop and report if:**
- The QA scenarios (`planning/qa/scenarios/`) rely on the approve echo to show the judge ran. Hand back the scenario edit.

### U7: Show each agent's current step in the chat pane          [risk: medium]

**Depends on:** U1
**Files:** `lib/lain/session.rb` (emit a step change where `TodoSnapshot` is journaled, near line 507), `lib/lain/telemetry/step_changed.rb` (new), `lib/lain/frontend/decorators/step_changed.rb` (new), `lib/lain/frontend/decorators/table.rb`, `spec/lain/session_spec.rb`, `spec/lain/frontend/decorators/step_changed_spec.rb` (new), `spec/lain/telemetry/round_trip_spec.rb`
**Reuse:** `Telemetry::TodoSnapshot`; U1's labelled display, which stamps the child's label on events it forwards
**Shared-file wiring:** none
**Reachable from:** `Tools::TodoWrite` -> `Session` (the todo list on the workspace) -> the session's display channel, which for a child is U1's labelled display

`Telemetry::ChildProgress` goes to the journal only (`subagent.rb:500`), and its `task_line` is the spawn prompt, set once. So this card adds an event on the display channel, emitted when the `in_progress` item changes.

**Acceptance criteria**

```gherkin
Scenario: A child's step change prints 1 labelled line
  Given test_engineer marks "write the scaffold tests" in_progress
  Then the chat pane shows "test_engineer · write the scaffold tests"
  And a todo_write that leaves the in_progress item unchanged prints nothing
```
Spec file: `spec/lain/session_spec.rb`, `spec/lain/frontend/decorators/step_changed_spec.rb`

**Stop and report if:**
- `Session` holds no display channel. Name the nearest object that holds both the todo list and the display, and stop.

### U8: Print a gate or question once, compactly          [risk: low]

**Depends on:** U2
**Files:** `lib/lain/frontend/tty.rb`, `lib/lain/epic/gate.rb` (question lead), `spec/lain/frontend/tty_spec.rb`
**Reuse:** `Approval::Reply::GRAMMAR`
**Shared-file wiring:** none
**Reachable from:** `Frontend::TTY` inbox arrival

**Acceptance criteria**

```gherkin
Scenario: The reply grammar is not repeated per gate
  Given 2 gates arrive in 1 session
  Then the full grammar prints with the 1st only, and the 2nd ends with "reply y or n, or a reason"
  And the chat pane shows a gate's first 8 lines plus "full text in /inbox"
```
Spec file: `spec/lain/frontend/tty_spec.rb`

**Stop and report if:**
- The inbox and the chat pane share 1 renderer. Then change only the chat pane's call.

### U9: Quiet the launch notices that do not concern the human          [risk: low]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `lib/lain/cli/backend/ollama_tier.rb` (`width_notice`), `lib/lain/herdr/target.rb` (`Holder#note`), `lib/lain/cli/chat_launch.rb` (the `herdr_notes` sink, near lines 244 and 265), `lib/lain/cli/watch.rb` (near line 258), `spec/lain/cli/backend/ollama_tier_spec.rb`, `spec/lain/herdr/target_spec.rb`, `spec/lain/cli/wiring_spec.rb` (its "cloud requests at once" example near line 4983), `spec/lain/cli/chat_launch_spec.rb`
**Reuse:** `Herdr::HeldNotes`
**Shared-file wiring:** none
**Reachable from:** `CLI::Backend::StartupNotices`, `Herdr::Target::Resolver#free?` through `ChatLaunch`'s `herdr_notes`

**Acceptance criteria**

```gherkin
Scenario: Default width prints nothing
  Given ollama-cloud at its default concurrency
  Then no concurrency notice prints at launch

Scenario: A pane held by another agent is noted only in the journal
  Then "herdr: pane ... belongs to claude" is journaled, not printed
  And a daemon registration note that shares HeldNotes still prints
```
Spec file: `spec/lain/cli/backend/ollama_tier_spec.rb`, `spec/lain/cli/chat_launch_spec.rb`

**Stop and report if:**
- `spec/lain/herdr/held_notes_spec.rb` pins the printed note as a safety signal. Name the example.

### U11: Add a stopped state, and write notices for a human          [risk: medium]

**Depends on:** U4
**Files:** `lib/lain/agent_states.rb` (`ORDER`), `lib/lain/journal/projection/agent_states.rb`, `lib/lain/agent_states/notices.rb`, `lib/lain/agent_states/tracker.rb`, `lib/lain/herdr/reporter.rb` (1-line `stopped:` entry in `STATES`, so `next_report` cannot raise), `spec/lain/journal/projection/agent_states_spec.rb`, `spec/lain/agent_states/notices_spec.rb`, `spec/lain/agent_states/tracker_spec.rb`, `spec/lain/herdr/reporter_spec.rb`
**Reuse:** `Lain::DisplayPath`, `Requester.shown`, `Telemetry::RunInterrupted`
**Shared-file wiring:** none
**Reachable from:** `AgentStates::Tracker` -> `Notices#hear`, and `Herdr::Reporter#next_report`

**Acceptance criteria**

```gherkin
Scenario: A quota stop is not "done"
  Given a child stops with RunInterrupted reason quota
  Then its state is stopped, and the notice reads "stopped: workspace-scaffold test_engineer (session quota, resumes 11:00)"

Scenario: A finished reviewer is named, never a digest
  Then the notice reads "done: m0-spike reviewer_code", and never "blake3:"

Scenario: A blocked notice names the requester, not the raw command
  Then it reads "blocked: m0-spike orchestrator waits on approval (bash, 1 waiting)"

Scenario: A held gate notifies once
  Then "held: m0-spike implementation gate (answer with lain epic approve|deny)" is sent

Scenario: The same wait re-parked within the delay window does not re-notify
  Given 3 identical postponed calls journaled 15 minutes apart
  Then only 1 blocked notice is sent

Scenario: The herdr reporter accepts the new state
  When a rollup is stopped
  Then the reporter reports it as idle, and does not raise
```
Spec file: `spec/lain/agent_states/notices_spec.rb`, `spec/lain/journal/projection/agent_states_spec.rb`, `spec/lain/herdr/reporter_spec.rb`

**Stop and report if:**
- Another reader of `AgentStates::ORDER` fetches by state name with no default. Grep `lib/`, and add each one to this card's files before landing.

### U12: Record only a free herdr pane, and start tmux without HERDR_*          [risk: medium]

**Depends on:** U9, U11
**Files:** `lib/lain/cli/up.rb` (`#record_herdr_pane`, `#create_session`), `spec/lain/cli/up_spec.rb`
**Reuse:** `Herdr::Target::Resolver#free?`, `Holder.read`
**Shared-file wiring:** none
**Reachable from:** `CLI::Up#call`

**Acceptance criteria**

```gherkin
Scenario: An agent's pane is not recorded
  Given HERDR_PANE_ID names a pane that herdr reports held by claude
  When lain up runs
  Then @lain_herdr is not set, and the tmux server's global environment has no HERDR_* variable

Scenario: The human's own free pane is recorded
  Given the pane is free
  Then @lain_herdr names it
```
Spec file: `spec/lain/cli/up_spec.rb`

**Stop and report if:**
- `/fork` and `/btw` windows (`lib/lain/cli/window_surface.rb`) need `HERDR_*` to reach herdr. Then pass them explicitly from the recorded pane.

### U13: Report each agent to herdr with a label and state text          [risk: medium]

**Depends on:** U11
**Files:** `lib/lain/herdr/reporter.rb`, `spec/lain/herdr/reporter_spec.rb`
**Reuse:** the research's sidebar table (`planning/herdr-cockpit-research-2026-11.md`, "How the sidebar should show an epic run")
**Shared-file wiring:** none
**Reachable from:** `Herdr::Reporter`, for the chat and for each `lain watch` pane

**Acceptance criteria**

```gherkin
Scenario: A watch pane reports its issue and role
  Given a lain watch pane for the m0-spike reviewer
  Then herdr gets display_agent "m0-spike reviewer", state_labels for blocked, working and idle under 25 columns, and no --message
```
Spec file: `spec/lain/herdr/reporter_spec.rb`

**Stop and report if:**
- `herdr api schema` does not report `"protocol": 22` on this box. Pin the protocol it does report, and refuse a mismatch loudly.

### U10: Name the HUD's fields in words, and repaint it when approvals change          [risk: low]

**Depends on:** U12
**Files:** `lib/lain/status_feed/reading.rb`, `lib/lain/cli/up.rb` (HUD job), `plugin/tmux/README.md` (near line 82), `spec/lain/status_feed/reading_spec.rb`, `spec/lain/status_feed_spec.rb` (near line 245), `spec/lain/cli/up_spec.rb`
**Reuse:** `StatusFeed#publish_if_changed`
**Shared-file wiring:** none
**Reachable from:** `StatusFeed::Reading#hud` and the tmux status-right job

**Acceptance criteria**

```gherkin
Scenario: The HUD reads in words
  Then it reads like "❄ agents 1 · ctx max 9% · inbox 0 · approve 1 · tokens 20.9M · reviews 0"

Scenario: A change in approvals asks tmux to repaint
  Given a stubbed tmux runner
  When the published state's approvals_pending changes
  Then exactly 1 refresh-client -S is sent, and an unchanged publish sends none
```
Spec file: `spec/lain/status_feed/reading_spec.rb`, `spec/lain/cli/up_spec.rb`

**Stop and report if:**
- Under a busy epic, approvals change faster than once a second. Coalesce the repaints, and say how.

### U14: Say what an egress flag carried, and count flags in the HUD          [risk: low]

**Depends on:** U10, U7
**Files:** `lib/lain/provider/http/egress_guard.rb` (`#flag`), `lib/lain/telemetry/egress_refused.rb`, `lib/lain/status_feed/reading.rb`, `spec/lain/provider/http/egress_guard_spec.rb`, `spec/lain/telemetry/egress_refused_spec.rb`, `spec/lain/telemetry/round_trip_spec.rb` (near lines 45-46)
**Reuse:** `Scan#part`, `first_turn`, region shapes
**Shared-file wiring:** none
**Reachable from:** `Provider::HTTP::EgressGuard#admit`

**Acceptance criteria**

```gherkin
Scenario: A flag names where and what kind, never the value
  Then egress_flagged carries turn, part and the region shape names
  And the HUD shows "flagged 1" until the human runs /egress
```
Spec file: `spec/lain/provider/http/egress_guard_spec.rb`

**Stop and report if:**
- A shape name can encode a value (a custom user pattern's name). Show only built-in shape names.

### Stream H: a herdr host for lain up

### H1: Put the tmux cockpit behind a host seam, with no change in behaviour          [risk: high]

**Depends on:** U10
**Files:** `lib/lain/cli/up.rb`, `lib/lain/cli/up/host.rb` (new), `lib/lain/cli/up/tmux_host.rb` (new), `spec/lain/cli/up/tmux_host_spec.rb` (new)
**Reuse:** today's tmux-shaped code in `up.rb`, including the branch's `require_supported_version` (`up.rb:302`, called at `:1292`), which moves into the tmux host
**Shared-file wiring:** none
**Reachable from:** `exe/lain` `up` (`exe/lain:476-507`) -> `Up.from_options` -> `#launch_plan` -> `#call` -> `Up::Host.for(env, options)`

**Acceptance criteria**

```gherkin
Scenario: The tmux cockpit is unchanged
  When spec/lain/cli/up_spec.rb and the cockpit journeys spec/e2e/cockpit_approval_spec.rb, cockpit_question_spec.rb, two_cockpits_spec.rb and forked_panes_spec.rb run
  Then they pass with no edit to any of them
```
Spec file: `spec/lain/cli/up_spec.rb` (unchanged), `spec/lain/cli/up/tmux_host_spec.rb`

**Interface**

```ruby
module Lain::CLI::Up::Host
  # build(layout) -> panes; launch_plan -> LaunchPlan (argv or nil); reattach?(project, session); hud(text); focus(pane)
end
```

**Stop and report if:**
- A tmux spec needs an edit. Then the seam changed behaviour, so stop.

### H2: Build the cockpit as a herdr tab when lain up runs inside herdr          [risk: high]

**Depends on:** H1, U13
**Files:** `lib/lain/cli/up/herdr_host.rb` (new), `lib/lain/herdr/api.rb` (new: 1 socket client for herdr's JSON API, protocol pinned), `lib/lain/cli/up.rb` (host choice), `exe/lain` (`--host tmux|herdr` beside the `up` options near lines 477-492, and no `Kernel.exec` when the plan's argv is nil, near line 506), `spec/lain/cli/up/herdr_host_spec.rb` (new), `spec/lain/herdr/api_spec.rb` (new)
**Reuse:** `lib/lain/cli/herdr_surface.rb` and `Herdr::Target` (these drive the herdr CLI; `layout.apply` and `set_split_ratio` need the socket, hence `Herdr::Api`); the spike client in `planning/herdr-cockpit-research-2026-11/`
**Shared-file wiring:** none
**Reachable from:** `exe/lain` `up` -> `Up.from_options` -> `Up#call` -> `Up::Host.for`, which picks herdr when `HERDR_ENV=1` and `--host tmux` is not given

There is no config key: the user ruled that `HERDR_ENV=1` chooses herdr and `--host` overrides it. On the herdr host, `LaunchPlan#argv` is nil. `exe/lain` then prints the new tab's label and exits 0 instead of exec-ing a tmux attach.

**Acceptance criteria**

```gherkin
Scenario: One layout.apply builds the 3 panes in a new tab
  Given a spec-owned herdr API stand-in on a Unix socket reporting protocol 22
  When lain up runs with HERDR_ENV=1
  Then it sends 1 layout.apply for a tab "lain: <project>" with nvim, chat and lain input leaves as argv, and HERDR_PANE_ID set per leaf
  And it writes the pane ids to $XDG_RUNTIME_DIR/lain/up/<project>-<session>.json
  And it never asks tmux for its version

Scenario: --host tmux keeps the tmux cockpit inside herdr
  Then no herdr API call is made, and the tmux attach is exec'd as today

Scenario: A protocol mismatch refuses loudly
  Given the stand-in reports protocol 23
  Then lain up exits non-zero, naming both versions
```
Spec file: `spec/lain/cli/up/herdr_host_spec.rb`, `spec/lain/herdr/api_spec.rb`

**Stop and report if:**
- A spec would reach the user's herdr. Specs use the stand-in only, and `HERDR_SOCKET_PATH` points at it.
- `exe/lain`'s `up` command has no seam to test the nil-argv path without exec. Name the smallest one before adding it.

### H3: Hold a failed chat pane, and restart the chat in place on the herdr host          [risk: medium]

**Depends on:** H2
**Files:** `lib/lain/cli/up/herdr_host.rb`, `exe/lain-chat-hold` (new), `spec/lain/cli/up/herdr_host_spec.rb`
**Reuse:** the hold-on-failure wrapper in `plugin/herdr/herdr-plugin.toml`
**Shared-file wiring:** none
**Reachable from:** the chat leaf's argv built by `HerdrHost#build`

**Acceptance criteria**

```gherkin
Scenario: A crashed chat stays readable
  Given the chat exits 1
  Then the pane stays open showing the exit status

Scenario: /clear restarts in the same pane
  Given the chat exits with the restart status
  Then the wrapper starts a new chat in the same pane, and nvim and the input pane are untouched
```
Spec file: `spec/lain/cli/up/herdr_host_spec.rb`

**Stop and report if:**
- `CLI::ChatRestart`'s exit status is not a distinct code today. Name the code you add.

### H4: Keep lain input at 6 rows and show the HUD in its header on the herdr host          [risk: medium]

**Depends on:** H2
**Files:** `lib/lain/frontend/input_pane.rb`, `lib/lain/frontend/input_pane/reseat.rb` (new, the resize handler), `lib/lain/cli/input_socket.rb` (header HUD), `spec/lain/frontend/input_pane/reseat_spec.rb` (new), `spec/lain/cli/input_socket_spec.rb`
**Reuse:** `Herdr::Api` (H2), `InputPane::HeaderRows#rewrite`, `StatusFeed::Reading#hud`
**Shared-file wiring:** none
**Reachable from:** `lain input`, started by `HerdrHost` with `LAIN_UP_HOST=herdr` in its env

**Acceptance criteria**

```gherkin
Scenario: A resize re-seats the input pane
  Given the herdr host env and an API stand-in
  When the pane receives SIGWINCH with the client at 30 rows
  Then lain input sends 1 layout.set_split_ratio whose ratio gives 6 rows at 30

Scenario: The HUD shows in the header
  Then the header's top row shows the HUD text, and changes when the feed publishes a new one

Scenario: The tmux host gets no resize handler
  Given LAIN_UP_HOST is unset
  Then no SIGWINCH handler is installed
```
Spec file: `spec/lain/frontend/input_pane/reseat_spec.rb`, `spec/lain/cli/input_socket_spec.rb`

**Stop and report if:**
- `Frontend::InputPane` (308 of 310 lines) would cross its `Metrics/ClassLength` ceiling. The handler lives in `InputPane::Reseat`, and `InputPane` gains 1 line to install it.

### Stream F: repeat flakes seen on this box

### F1: Make the approval view's relative-path example independent of the checkout's path length          [risk: low]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `spec/lain/frontend/neovim/approval_view_spec.rb`
**Reuse:** a fixed short root under `Dir.mktmpdir`
**Shared-file wiring:** remove its entry from `docs/devs/toolchain-traps.md` if listed
**Reachable from:** spec only

**Acceptance criteria**

```gherkin
Scenario: "names the directory a relative path lands in" passes in a deep worktree
  When it runs from a checkout under tmp/worktrees/a-very-long-name-of-60-characters
  Then it passes
```
Spec file: `spec/lain/frontend/neovim/approval_view_spec.rb`

**Stop and report if:**
- The width cut is in `ApprovalView` itself, not the spec. Then it is a product bug, so report it.

### F2: Keep the fence socket test's socket path under the Unix path limit          [risk: low]

**Depends on:** A6
**Files:** `spec/lain/seams/workspace_profile_spec.rb`
**Reuse:** a socket dir under `/tmp` made by the spec, the way the daemon specs keep theirs short
**Shared-file wiring:** remove its entry from `docs/devs/toolchain-traps.md`
**Reachable from:** spec only

**Acceptance criteria**

```gherkin
Scenario: The socket example passes under a long TMPDIR
  Given TMPDIR is 90 characters long
  Then the socket example passes
```
Spec file: `spec/lain/seams/workspace_profile_spec.rb`

**Stop and report if:**
- The socket must live under the profile's write roots. Then the root itself must be short: say how.

### F3: Assert the GVL-release property without a wall-clock share          [risk: low]

**Depends on:** M1, M2 and M3 (merged)
**Files:** `spec/support/shared_examples/gvl_releasing_binding.rb`
**Reuse:** memory `no-wall-clock-thresholds-in-specs`
**Shared-file wiring:** the main session drops the matching entries from the `docs/devs/toolchain-traps.md` flake list
**Reachable from:** spec only

The shared example has 3 wall-clock assertions. Each is replaced:
- The gap share (`max_gap_share`): a Ruby thread counts while 1 call runs, and the count must advance during the call. It would stay 0 if the GVL were held.
- `stop_bound` on kill and on raise (the trap entries near `toolchain-traps.md` lines 224 and 270): a latch the binding's thread sets when it sees the interrupt, and the example asserts the latch is set before the call would have returned on its own. That is event order, not elapsed time.
- `per_call < 0.01`: dropped from the spec. Per-call cost belongs to `bin/hot-path-bench`, and this card hands back a note if no row covers it.

**Acceptance criteria**

```gherkin
Scenario: The shared example proves release by progress, not by timing
  Given a Ruby thread counting while the binding runs
  Then the count advances during the call, at any load

Scenario: An interrupt is seen before the call ends on its own
  Given a latch set by the binding's thread on kill or raise
  Then the latch is set before the call's natural completion
```
Spec file: `spec/support/shared_examples/gvl_releasing_binding.rb`, through its including specs

**Stop and report if:**
- A binding's call is too short for the counter to tick at all. Then loop the call, and say for how many iterations.


## Integration checks

After the last card lands:
- `bundle exec rake pspec` green, with the example count at least the merge's count plus the cards' added examples. Check the count, not only the failures.
- `cargo test && cargo clippy --all-targets -- -D warnings`, `bundle exec rubocop`, `pre-commit run --all-files`.
- `bin/hot-path-bench --check` (3 logs at a load under 2), `bin/runtime-census --check`, `bin/zeitwerk-census --check`, `bin/comment-census --check-tickets`.
- The idle cockpit: a fresh `lain up` sits idle for 60 s with the chat process's `/proc/<pid>/io` rchar under 1 MB and CPU under 5%. Also check that a prompt sent to the fresh chat is not "held as your next prompt" (the 22:11 finding).
- Manual pass owed by the user:
  1. Relaunch the nyotes trial (`/implement-epic --width 1`) on the fixed build, and drive `workspace-scaffold` to red. Record parks per minute against the phase 6 rate of 1.0, and output tokens per reviewer call with the configured reviewer model.
  2. `lain up` from a shell in the user's own herdr pane builds the herdr tab. Check the sidebar text, the 6-row input across a resize, `/clear`, and a crashed chat held. Linking lain's herdr plugin is the user's step.
  3. On the MacBook: `git pull` fast-forwards `linux-vm-dev` and `main`, and `bin/lain-vm` still builds the VM.
- `planning/qa/scenarios/*.md` updated per stream.

## Execution log

- Run started 2026-11-24. Base main at 0e9362a73 (the plan commit over the Grounding base f15d165a7; nothing else between them, so Grounding holds). origin/linux-vm-dev still at d0533d5f2, merge-base 39481161a, 44 commits ahead.
- Start state: worktree nyotes/implement-readiness at ~/w/ir left alone. Snapshots in the session scratchpad p6-run/ (start-status.txt, start-worktrees.txt, start-branches.txt, start-submodules.txt).
- Pre-staged user work unstaged for the run. Re-stage at close-out: `git add .gitmodules && git update-index --add --cacheinfo 160000,b48d660ae3c1f6037094d6cfc6b5d9f5938a7957,references/repos/cliffcompaction --cacheinfo 160000,36be9c612e64082a4f0d4d0a94706c38ecbc20a1,references/repos/pi`.
- Hook: pre-commit hygiene hooks, gitleaks, lychee and vale (docs), shellcheck, cargo fmt/clippy/test (rust files), `bundle exec rake compile daemon:build check` (rubocop whole repo + pspec, about 121s), daemon-tier (`rspec --tag core --tag daemon`, for daemon paths), yard-lint --staged, bin/lint-gherkin-docs (planning/specs), bin/lint-commit-msg (commit-msg), bin/lint-price-freshness. The suite cannot run beside another. Example count: the hook log's first pass or tmp/parallel_runtime_rspec.log.
- Agent checks on own paths: bundle exec rubocop <paths>; bundle exec yard-lint <ruby paths>; shellcheck on shell files; Rust: cargo fmt --check, cargo clippy, cargo test with CARGO_TARGET_DIR=$HOME/tmp/lain/p6-cargo.
- Ratchet specs: spec/*_spec.rb, spec/lain/rust/binding_coverage_spec.rb, spec/lain/telemetry/round_trip_spec.rb, spec/lain/review/journal_discriminators_spec.rb, spec/lain/sensitivity_spec.rb, spec/lain/comment_census_spec.rb, spec/lain/zeitwerk_census_spec.rb, spec/lain/cli_spec.rb, spec/lain/project/root_defaults_spec.rb, spec/lain/cli/pane_command_spec.rb, spec/lain/cli/wiring_spec.rb, spec/lain/cli/tool_guard_spec.rb, spec/lain/tools/parallel_safety_spec.rb, spec/lain/tools/parallel_commutation_spec.rb, spec/lain/run_clock_spec.rb.
- Build outputs a worktree needs: lib/lain/lain.so and target/release/lain-daemon (Nov 24 11:31, after the last ext and crate change), target/release/lain-fence, tmp/parallel_runtime_rspec.log. The branch changes only crates/lain-fence tests, so the outputs hold for the merge.
- Locks: tmp/gate.lock and tmp/suite.lock. Landing wait: wait-runners.sh (counts ruby, rspec, cargo, rustc, llama-server, lain-daemon processes) on 'rspec|parallel_rspec|cargo (test|build|clippy)|rake (pspec|check|compile|daemon)|llama-server'.
- Landings run with the terminal identity unset (KITTY_*, TERM_PROGRAM) and LAIN_SPEC_WORKERS=10.
- Worktree prefix: tmp/worktrees/p6-<id>, branch card/p6-<id>. Each worktree TMPDIR=$HOME/tmp/lain/p6-<id>.
- Memory 15 GB (12 available at start), load 1.1 on 16 cores. Go wide (memory go-wide-on-plan-runs), watching free memory and swap.
- Implementer model: opus for high risk, sonnet otherwise. No path needs user approval.
- Stream M: the main session makes the merge in tmp/worktrees/p6-M (branch card/p6-M); M1, M2 and M3 run there in turn; the merge commit lands on main by ff-only, then a full suite on main.

### Run log
- 13:45 M merge made in tmp/worktrees/p6-M (2 conflicts resolved per the card, staged, uncommitted); build caches copied in. M1 (opus) started.
- 13:57 M1 stopped: 3 merge-only reds (bwrap_spec x2, sandbox shared-clone) from dash-only ENOENT wording behind the branch's $HOME tmpfs; /bin/sh is bash here. 38668 examples (main 38382 + 286). Ruling: spec-only regex fix rides in the merge resolution, with a back-out per example. cargo deny (lain-remote) red on main too (2 RUSTSEC advisories), only runs on apps/lain-remote Cargo files.
- 14:01 M1 done: 3 regexes accept bash's ENOENT wording beside dash's (bwrap_spec, sandbox_spec), staged in the merge; back-outs red for 2, the linked target/ example reds only with both the exec rule and the home mask removed (layered on this box, accepted). Serial 5-file run 492/0. M2 started.
- 14:19 M2 stopped on the 10% condition: bash_true_reader +40% (11.99 to 16.77 ms), workspace +32%, workspace_masked +24%, loads 0.83 to 1.98; about 1.4 ms Ruby Bwrap#wrap (refused_grant? realpaths, shown_binds), 3.5 to 4.8 ms inside bwrap (argv 67 to 122 tokens, home and /run tmpfs, 13 re-binds). --check exits 1 on reader and workspace (request_1000000, request_guarded_1000000, wire_ready already red on main). Suite wall not run. Asked the user; M3 started meanwhile.
- 14:25 User ruling on M2: land the merge; new card M4 trims the Ruby-side Bwrap#wrap cost (refused_grant? realpaths, shown_binds built twice); after M4, re-seed the bash_true_reader and bash_true_workspace ceilings from 3 idle-box logs in their own commit saying why (bwrap's home and /run masks). M2 step 3 (suite wall) runs after M3.
- 14:26 User ruling: profiling changes must not cause issues on the MBP (macOS native, arm64 Ubuntu VM with dash). M4 constraints: identical behaviour on both, shell- and arch-independent specs, ceilings only raised; reviewer checks it.
- 14:38 M3 done: cockpit answered, contained cargo test/rustfmt/shellcheck/git status ran in a linked worktree with no park, masks hid XDG_RUNTIME_DIR, /run/user/1000, ~/.config/herdr and ~/.ssh; idle rchar 72 to 229 KB per 10 s; user daemon pids unchanged. Findings routed: (1) nvim hit-enter prompt (user's lsp.lua:117 conflict markers) holds every chat prompt -> P3 brief; (2) tripwire strong unresolved_exec on cargo's test binary in target/debug -> A6 brief; (3) list_files /home returned the real account name to the model -> I2 brief, check egress aliasing; (4) a dying chat restarted the private daemon at teardown -> smoke only; (5) fresh state dir makes $XDG_STATE_HOME/lain/history a directory, chat warns "history unavailable" -> note for close-out, candidate card. M2 resumed for the suite wall.
- 14:47 M2 done: 3 pspec runs green, 38668/0/13 pending, walls 162/152/148 s. runtime-census --check 1: up_spec 28.2/26.2/24.8 over 24 (merge touches up.rb), factory_spec 23.0/23.9/25.1 over 22 (already over on main). Ceilings kept (memory profiling-pass-after-round30); handed to the profiling pass. Landing the merge.
- 15:02 M landing attempt 1 red, log hook-M-1.log
- 15:10 M landed 5d02dbf6b (merge commit in main; attempt 2; hook passed, log hook-M-2.log)
