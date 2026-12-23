# Stages 3 and 4: Lima, the default flip, trial-gated deletions, old records, cleanup after the deletions

Part of `planning/specs/sandbox-first-boundary.md`. Read that file first: it holds the rules, shared files, rulings and the Execution log for every card here. A dashed node in the graph is a card in another card file or a QA gate.

## Dependency graph

```mermaid
flowchart LR
  T1:::ext
  T14:::ext
  T24:::ext
  Q3:::ext
  T240:::ext
  T241:::ext
  T242:::ext
  T243:::ext
  T245:::ext
  T246:::ext
  T248:::ext
  T249:::ext
  T250:::ext
  T252:::ext
  T253:::ext
  T254:::ext
  T180
  Q3 --> T181
  Q3 --> T182
  T182 --> T183
  Q3 --> T183
  Q5 --> T184
  T184 --> T185
  Q5 --> T185
  T243 --> T185
  T254 --> T185
  T184 --> T186
  T185 --> T186
  Q5 --> T186
  Q5 --> T187
  T240 --> T187
  T252 --> T187
  T187 --> T188
  Q5 --> T188
  T240 --> T188
  T252 --> T188
  T243 --> T188
  T188 --> T189
  T190 --> T189
  Q5 --> T189
  Q5 --> T190
  T1 --> T191
  T14 --> T191
  T24 --> T191
  T190 --> T192
  T191 --> T192
  T193 --> T192
  Q5 --> T192
  T186 --> T193
  T189 --> T193
  Q5 --> T193
  Q8 --> T193
  T193 --> T194
  Q5 --> T194
  T194 --> T195
  Q5 --> T195
  T193 --> T196
  T195 --> T196
  Q5 --> T196
  T188 --> T197
  T192 --> T197
  T195 --> T197
  Q5 --> T197
  T188 --> T198
  T192 --> T198
  T193 --> T198
  T197 --> T198
  Q5 --> T198
  T245 --> T198
  T184 --> T199
  T186 --> T199
  T188 --> T199
  Q5 --> T199
  T188 --> T200
  T189 --> T200
  T192 --> T200
  T193 --> T200
  T195 --> T200
  T196 --> T200
  T197 --> T200
  Q5 --> T200
  T186 --> T201
  T193 --> T201
  T194 --> T201
  Q5 --> T201
  T193 --> T202
  T194 --> T202
  T195 --> T202
  Q5 --> T202
  T187 --> T203
  T188 --> T203
  T189 --> T203
  T192 --> T203
  T196 --> T203
  Q5 --> T203
  T186 --> T204
  T199 --> T204
  Q5 --> T204
  T188 --> T205
  T196 --> T205
  Q5 --> T205
  T188 --> T206
  T193 --> T206
  Q5 --> T206
  Q5 --> T207
  T184 --> T208
  T188 --> T208
  T192 --> T208
  T207 --> T208
  Q5 --> T208
  Q6 --> T208
  T243 --> T208
  T186 --> T209
  T188 --> T209
  T192 --> T209
  T193 --> T209
  T194 --> T209
  T196 --> T209
  T198 --> T209
  Q5 --> T209
  T240 --> T209
  T241 --> T209
  T242 --> T209
  T243 --> T209
  T245 --> T209
  T246 --> T209
  T248 --> T209
  T249 --> T209
  T250 --> T209
  T252 --> T209
  T253 --> T209
  Q11 --> T251
  T208 --> T251
  T243 --> T251
  T182 --> Q5
  T183 --> Q5
  Q3 --> Q5
  Q11 --> Q5
  T207 --> Q6
  T180 --> Q7
  T181 --> Q7
  Q3 --> Q7
  Q8
  T184 --> Q10
  T185 --> Q10
  T186 --> Q10
  T187 --> Q10
  T188 --> Q10
  T189 --> Q10
  T190 --> Q10
  T191 --> Q10
  T192 --> Q10
  T193 --> Q10
  T194 --> Q10
  T195 --> Q10
  T196 --> Q10
  T197 --> Q10
  T198 --> Q10
  T199 --> Q10
  T200 --> Q10
  T201 --> Q10
  T202 --> Q10
  T203 --> Q10
  T204 --> Q10
  T205 --> Q10
  T206 --> Q10
  T207 --> Q10
  T208 --> Q10
  T209 --> Q10
  T240 --> Q10
  T241 --> Q10
  T242 --> Q10
  T243 --> Q10
  T245 --> Q10
  T246 --> Q10
  T248 --> Q10
  T249 --> Q10
  T250 --> Q10
  T251 --> Q10
  T252 --> Q10
  T253 --> Q10
  Q3 --> Q11
  classDef ext stroke-dasharray: 4 3
```

## Tasks

### T180: Refresh docs/users/lima.md for bin/lain-vm and the guest-side checkout          [risk: low]

**Depends on:** none
**Files:** `spec/lain/lima_template_spec.rb`
**Reuse:** `bin/lain-vm` usage text (`usage()`, lines 24-40) and `provision_script`; `lima/lain.yaml` header comments; `bin/ci/check-vm` check names
**Shared-file wiring:** hand back the edits this card describes to `docs/users/lima.md` (shared).
**Reachable from:** documentation. The file is read by a human. The drift guard added to `spec/lain/lima_template_spec.rb` is what keeps it true.

The doc is stale: it says 2 writable mounts (`/mnt/lain`, `/mnt/lain-tmp`), Ubuntu 24.04 and `cd /mnt/lain`, while the template has `mounts: []`, boots Ubuntu 26.04, and `bin/lain-vm` (up, shell, fetch, secret) seeds `~/lain` in the guest, builds it and runs `bin/ci/check-vm`.

**Acceptance criteria**

```gherkin
Scenario: the doc matches the template and the script
  Given lima/lain.yaml with mounts [] and bin/lain-vm with its --help text
  When docs/users/lima.md is read
  Then it names every subcommand that bin/lain-vm --help lists
  And it names no path under /mnt/
  And it says the checkout lives at ~/lain in the guest, that work leaves through "bin/lain-vm fetch <branch>",
      and that nvim, the sandbox and lain all run in the guest
  And it says the guest image is Ubuntu 26.04
```
Spec file: `spec/lain/lima_template_spec.rb` (new example "docs/users/lima.md describes the template it ships with")

```gherkin
Scenario: the doc says what a Mac without Lima gets
  Given stage 3 is the only stage where the Mac keeps today's approval ladder
  When the doc's "Without Lima" paragraph is read
  Then it says native macOS has no sandbox, bash is approved by the ladder, and secret-reading calls park for the human
  And it names bin/lain-vm up as the way to get the sandbox
```
Spec file: `spec/lain/lima_template_spec.rb`

**Stop and report if:**
- `bin/lain-vm --help` lists a subcommand the card did not expect (the spec reads the list from the script, so a new one only needs a doc line, but a removed one means the script moved and the doc plan is wrong).
- A statement in the doc cannot be checked on this box (it has no macOS VM). Keep such a sentence short, copy it from `bin/lain-vm` or the template, and say in the report which sentences need a MacBook read-through (the main session turns that into a QA card).

---

### T181: Run the sandbox and request probe checks inside the guest from bin/ci/check-vm          [risk: medium]

**Depends on:** Q3
**Files:** `bin/ci/check-vm`, `spec/lain/check_vm_spec.rb`, `bin/ci/test-lain-vm`, `spec/lain/lain_vm_spec.rb`
**Reuse:** `check_*` functions and `ok`/`fail` in `bin/ci/check-vm`; `bwrap_namespace_works` in `bin/ci/install-spec-binaries`; the fake-root style of `spec/lain/check_vm_spec.rb`; the stage 2a request-probe spec (find it with `grep -rln "raw name" spec/lain` and use the file the stage 2a request-probe card names)
**Shared-file wiring:** none
**Reachable from:** `bin/lain-vm up` -> `run_committed_check` -> `bin/ci/check-vm` (the committed copy is piped into the guest by `check_script`)

`bin/lain-vm up` already runs `check-vm` for tmux, AppArmor, mounts, SSH agent, sockets and the Mac nftables table. It does not prove the new sandbox runs in the guest or that the model's request carries no raw account name there. Add both. This card can only be fully verified on the MacBook; its specs run on this box against fakes.

**Acceptance criteria**

```gherkin
Scenario: the guest sandbox starts with the real-path shape
  Given a guest whose bwrap makes a namespace
  When check-vm runs its boundary step
  Then it starts one sandboxed call under the default boundary arm and prints "ok   sandbox starts"
  And a call that cannot start makes the step print "FAIL" and exit non-zero
```
Spec file: `spec/lain/check_vm_spec.rb`

```gherkin
Scenario: the request probe runs in the guest
  Given the checkout's request-probe spec file
  When check-vm runs
  Then it runs that file with bundle exec rspec from the guest checkout and prints "ok   request probe"
  And a red probe makes check-vm exit non-zero with the spec's own output shown
```
Spec file: `spec/lain/check_vm_spec.rb` (a fake `bundle` on PATH, as the file fakes other commands)

```gherkin
Scenario: bin/lain-vm up fails when the new check fails
  Given a fake limactl and ssh whose guest answers the new step with a failure
  When bin/lain-vm up runs
  Then it exits non-zero with "the VM failed bin/ci/check-vm"
```
Spec file: `spec/lain/lain_vm_spec.rb`

**Stop and report if:**
- `check_apparmor` insists `kernel.apparmor_restrict_unprivileged_userns` is 1 now and after reboot while `bin/ci/install-spec-binaries --persist` lifts it to 0 when bwrap cannot make a namespace. On a guest where bwrap needs the lift, `bin/lain-vm up` would fail its own check. The Lima template has never been started (the spec log says the Mac pass is owed), so this is unproven. Do not change either rule; report it so the main session spikes it on the MacBook.
- The stage 2a request-probe spec needs a provider key or network. The guest check must run it offline.
- `bin/ci/test-lain-vm` (2,441 lines, runs fake limactl against real git) fails on an unrelated line before the edit; run it first to know.

---

### T182: Pin --exec docker and native macOS to the ladder boundary          [risk: medium]

**Depends on:** Q3
**Files:** `lib/lain/cli/boundary_pin.rb` (new), `lib/lain/cli/chat_launch.rb`, `spec/lain/cli/boundary_pin_spec.rb` (new), `spec/lain/cli/chat_launch_spec.rb`
**Reuse:** `CLI::ExecBackend::BACKENDS` and `ExecBackend.resolve` (`lib/lain/cli/exec_backend.rb`); `Arms#with` (a Data `with`); `ChatLaunch#arms` (`chat_launch.rb:320`)
**Shared-file wiring:** none (the pin reads `Arms#boundary`, which the stage 2a arm card adds; it does not edit `arms.rb`)
**Reachable from:** `CLI::ChatLaunch#arms` -> `BoundaryPin.over(Arms.from(@options, recorded_arms), exec: @options[:exec])` -> `CLI::Wiring.new(arms:)`

Ruling 3 keeps the ladder for Docker calls, and stage 3 keeps it for a Mac with no Lima. When the default flips (T183), these 2 cases must not fall onto a sandbox arm that cannot run for them. This card lands first and is a no-op until the default flips.

**Acceptance criteria**

```gherkin
Scenario: docker keeps the ladder whatever the arm says
  Given chat flags with --exec docker and no --boundary
  When ChatLaunch resolves its arms
  Then arms.boundary is :ladder
  And "--exec docker --boundary sandbox" is refused with a message that says the sandbox does not wrap a container backend
```
Spec file: `spec/lain/cli/boundary_pin_spec.rb`

```gherkin
Scenario: a Mac with no bwrap keeps the ladder
  Given a platform string of "arm64-darwin25"
  When the pin runs over arms with boundary :sandbox
  Then arms.boundary is :ladder
  And a Linux platform leaves boundary untouched
```
Spec file: `spec/lain/cli/boundary_pin_spec.rb`

```gherkin
Scenario: a real chat launch applies the pin
  Given a ChatLaunch built with options exec: "docker" through its production constructor and a fake docker client on PATH
  When it builds its Wiring
  Then the Wiring's arms say boundary :ladder
```
Spec file: `spec/lain/cli/chat_launch_spec.rb`

**Interface**

```ruby
module Lain::CLI
  module BoundaryPin
    # @return [Arms] arms, with boundary :ladder where the sandbox cannot wrap the run
    # @raise [Arms::Unknown] when the human typed boundary sandbox for such a run
    def self.over(arms, exec:, typed: Arms::UNSET, platform: RUBY_PLATFORM) = ...
  end
end
```

**Stop and report if:**
- The stage 2a arm card already pins Docker somewhere else (`grep -rn "docker" lib/lain/cli/arms.rb lib/lain/cli/wiring.rb lib/lain/cli/exec_backend.rb`). Then keep one pin, not two: reduce this card to the darwin case and the specs.
- `Arms#boundary` has no `:ladder` value (the arm card named it otherwise). Use the name it chose and say so.
- A resumed session's header (`Arms.from_header`) reads boundary as `:off` or nil. The pin must treat that as `:ladder`, and `spec/lain/cli/arms_spec.rb` is the place that proves it; report if it does not.

---

### T183: Flip the default boundary arm to :sandbox          [risk: medium]

**Depends on:** Q3, T182. T243 also edits `spec/lain/cli/wiring/board_build_spec.rb` (its `Decision.for` stub at `:339-350`); there is no edge, so rebase over T243 if it has landed
**Files:** `spec/lain/cli/arms_spec.rb`, `spec/lain/cli/chat_launch_spec.rb`, `spec/lain/cli/wiring_spec.rb`, `spec/lain/cli/switchboard_spec.rb`, `spec/lain/cli/tool_guard_spec.rb`, `spec/lain/cli/wiring/toolset_build_spec.rb`, `spec/lain/cli/wiring/board_build_spec.rb`, `spec/lain/exec/sandboxed_spec.rb`, `spec/lain/mode/resolution_spec.rb`, `lib/lain/cli/exe/exec_flags.rb`
**Reuse:** `Arms::DEFAULT` (`arms.rb`), `ExecFlags::ARM_*` help strings that interpolate `Arms::DEFAULT`
**Shared-file wiring:** `lib/lain/cli/arms.rb: boundary: :ladder -> boundary: :sandbox in the DEFAULT constructor call (line 135 today); update the class comment that says which arms are on by default`
**Reachable from:** `CLI::ChatLaunch#arms` -> `Arms.from(@options, recorded_arms)` where `recorded_arms` is `Arms::DEFAULT` for a fresh chat

Nothing is deleted. Every spec that builds a chat through `Arms::DEFAULT` now runs the sandbox arm, and the ones that pin a ladder-only behavior say `boundary: :ladder` explicitly. The tag `pre-stage-4a` is cut by the main session before this card merges.

**Acceptance criteria**

```gherkin
Scenario: a fresh chat runs the sandbox arm
  Given no --boundary flag and a Linux platform
  When ChatLaunch resolves its arms
  Then arms.boundary is :sandbox
  And "--boundary ladder" still resolves to :ladder
```
Spec file: `spec/lain/cli/arms_spec.rb`

```gherkin
Scenario: a resumed old session keeps the arm it ran with
  Given a session header with no boundary key
  When it is resumed
  Then arms.boundary is :ladder, and the launch notice says it differs from the default
```
Spec file: `spec/lain/cli/arms_spec.rb` (uses `differs_from_default`, which ranks by the order of `SETS`)

```gherkin
Scenario: the help text names the new default
  When `lain chat --help` is rendered
  Then the --boundary line says "default sandbox"
```
Spec file: `spec/lain/cli/arms_spec.rb`

**Stop and report if:**
- More than about 15 spec files go red from the flip. That means the default leaks into places the card did not list (`grep -rln "Arms::DEFAULT\|Arms.from" spec` is 27 files today); list them, do not widen the card silently.
- The example count of `rake pspec` falls (CLAUDE.md: a dead worker looks like a pass).
- `spec/e2e/` journeys change turn counts (a call that now runs without parking). `spec/fixtures/vcr_cassettes/e2e/` would need a re-record; do not re-record inside this card, report which journey.
- `differs_from_default` ranks `:sandbox` above `:ladder` the wrong way round for a resumed header.

---

### T184: Move the tripwire replay out of Bench::ApprovalReplay          [risk: low]

**Depends on:** Q5
**Files:** `lib/lain/bench/tripwire_replay.rb` (new), `lib/lain/bench/tripwire_replay/call.rb` (moved from `bench/approval_replay/call.rb`), `lib/lain/bench/tripwire_replay/join.rb` (moved from `bench/approval_replay/join.rb`), `lib/lain/bench/tripwire_replay/capture.rb` (new, from `ApprovalReplay::Stack::Capture`), `lib/lain/bench/tripwire_replay/place.rb` (new, from `ApprovalReplay::Place`), `lib/lain/bench/approval_replay/tripwire.rb` (deleted; its body becomes `tripwire_replay.rb`), `lib/lain/bench/approval_replay.rb`, `lib/lain/bench/approval_replay/stack.rb`, `lib/lain/bench/cli.rb`, `bin/qa-lain`, `spec/lain/bench/tripwire_replay_spec.rb` (moved from `approval_replay/tripwire_spec.rb`), `spec/lain/bench/tripwire_replay/call_spec.rb` (moved), `spec/lain/bench/cli_spec.rb`, `spec/support/approval_replay_fixtures.rb`, `spec/support/tripwire_replay_fixtures.rb` (new, the half of the fixtures the tripwire spec uses)
**Reuse:** the existing `ApprovalReplay::Tripwire` (180 lines), `Call.joined`, `Join`, `Stack::Capture`, `Place.recorded`, `Score.labels_from`/`Labels`; `bin/regenerate-session-fixtures` (reads `ApprovalReplayFixtures.write`)
**Shared-file wiring:** none
**Reachable from:** `Bench::CLI#tripwire_replay_report` (new verb name `tripwire-replay`) -> `Bench::TripwireReplay.new(journals:, labels:, rules:).report`; `bin/qa-lain` `tripwire_replay`

The tag `pre-stage-4b` is not this card's: the main session takes it on `main` when it logs Q5 `passed`, before
any stage 4b card starts. It marks where stage 4b began. Stage 4b's rollback is `git revert` of the 4b commits,
never a reset to the tag: `main` holds the user's uncommitted work and later commits from other stages, which a
reset would throw away. This card never creates, moves or deletes a tag.

The report keeps the tripwire half "to tune the marks", but it is not separable today: `Tripwire#folded` calls `Stack::Capture` and `Call.joined`, and `Call` calls `Place.recorded`. Move those 4 pieces to a unit that does not load the ladder, so T186 can delete the rest. No behavior changes. The 4-mark tripwire (stage 2a) is what this replay scores; if its `Ledger` constructor changed, the move follows it.

**Acceptance criteria**

```gherkin
Scenario: the stage 4b start is marked before this card
  Given this card's branch before its first commit
  When `git rev-parse --verify pre-stage-4b` runs
  Then it exits 0 and names a commit that is an ancestor of the card's base; if it fails, the card stops and reports
    that the main session has not tagged Q5's pass
```
Spec file: none; the check is the tag

```gherkin
Scenario: the tripwire replay report is unchanged by the move
  Given the committed ask.ndjson fixture session and the default tripwire rules
  When Bench::TripwireReplay.new(journals: [fixture]).report runs
  Then the text equals what ApprovalReplay::Tripwire produced for the same input before the move
```
Spec file: `spec/lain/bench/tripwire_replay_spec.rb`

```gherkin
Scenario: the replay loads without the ladder
  Given a fresh Ruby process that requires lain
  When Bench::TripwireReplay is referenced and the session is replayed
  Then Lain::Approval::Escalation::Triage is never instantiated and CLI::Switchboard.for is never called
```
Spec file: `spec/lain/bench/tripwire_replay_spec.rb` (assert by running the replay with `Switchboard.for` and `Escalation.for` stubbed to raise)

```gherkin
Scenario: the CLI verb runs it
  Given qa-lain tripwire-replay SESSION --labels LABELS
  When it runs through Bench::CLI
  Then it prints the tripwire replay report and exits 0
```
Spec file: `spec/lain/bench/cli_spec.rb`

**Interface**

```ruby
module Lain::Bench
  class TripwireReplay
    def initialize(journals:, labels: Labels::NONE, rules: [::Lain::Tripwire::Rules::DEFAULT]) = ...
    def rows = ...    # Array<Row>
    def report = ... # String
  end
end
```

**Stop and report if:**
- `Call` reads anything of the ladder beyond `Place` and `Join` (`grep -n "Stack\|Escalation\|ComposedTerm" lib/lain/bench/approval_replay/call.rb lib/lain/bench/approval_replay/join.rb`). `call.rb:66` reads the `exec_resolution` record; if the stage 2a merge of the 4 exec records changed that record, `Call` must read the new one and the fixtures must be regenerated through `bin/regenerate-session-fixtures`.
- `spec/support/approval_replay_fixtures.rb` (235 lines) cannot be split cleanly (the tripwire spec uses `ApprovalReplayFixtures.place` and `.record`). Split, do not copy; both halves are measured by T186.
- Stage 2a's `Bench::BoundaryCompare` already requires `ApprovalReplay::Place` or `Call` (`grep -rn "ApprovalReplay::" lib/lain/bench/boundary_compare*`). Point it at the new constants in this card.
- Any file under `planning/` or `docs/` cites `approval-replay --tripwire`; list them for T201.

---

### T185: Point bin/boundary-compare at the frozen ladder baseline          [risk: medium]

**Depends on:** Q5, T184; also after T243 and T254 (T243 edits `boundary_compare/decider.rb` and its spec, T254 `spec/lain/bench/boundary_compare/planted_spec.rb`; order set at assembly)
**Files:** `lib/lain/bench/boundary_compare.rb` and `lib/lain/bench/boundary_compare/` (the stage 2a files; read them first), `bin/boundary-compare`, `spec/lain/bench/boundary_compare_spec.rb` (and the siblings under `spec/lain/bench/boundary_compare/`), `planning/boundary-baseline-ladder.json` (the frozen per-class parks and honest refusals the stage 4a gate stored)
**Reuse:** `Bench::BoundaryCompare::Decider::Ladder` (the adapter over `ApprovalReplay::Stack`), the `Row` shape, `Compare::Paired`
**Shared-file wiring:** none
**Reachable from:** `bin/boundary-compare --check` -> `Bench::BoundaryCompare::Report`; `lain bench boundary` in `lib/lain/bench/cli.rb`

After T186 nothing can decide a call through the ladder, so the ladder column of the comparison must come from the stored baseline. This card swaps the live ladder adapter for a reader of that file. The sandbox column stays live.

**Acceptance criteria**

```gherkin
Scenario: the comparison reads the ladder column from the stored baseline
  Given planning/boundary-baseline-ladder.json and a planted set with expected catches
  When bin/boundary-compare --check runs
  Then it compares the sandbox arm's rows to the stored ladder rows and never constructs ApprovalReplay::Stack
  And a sandbox catch rate below the stored ladder rate exits 1 naming the miss list
```
Spec file: `spec/lain/bench/boundary_compare_spec.rb`

```gherkin
Scenario: a missing or stale baseline is refused by name
  Given no baseline file, or one whose recorded corpus digest differs from the planted set's
  When bin/boundary-compare --check runs
  Then it exits 1 with "ladder baseline" in the message
```
Spec file: `spec/lain/bench/boundary_compare_spec.rb`

**Stop and report if:**
- The baseline file was not frozen under `planning/` by the 4a gate (the stage 4a acceptance says it must be). Without it this card has nothing to read and the ladder column is unrecoverable once T186 lands. Do not regenerate it from a live ladder here: the ladder has changed since the trials.
- `Decider::Ladder` is used by a spec that proves the sandbox arm beats the ladder on a hazard (`grep -rn "Decider::Ladder" spec`). Those specs are the evidence the card replaces; keep their expectations as rows in the baseline file.

---

### T186: Delete the ladder half of Bench::ApprovalReplay          [risk: medium]

**Depends on:** Q5, T184, T185
**Files:** `lib/lain/bench/approval_replay.rb`, `lib/lain/bench/approval_replay/approver.rb`, `lib/lain/bench/approval_replay/recorded_judge.rb`, `lib/lain/bench/approval_replay/report.rb`, `lib/lain/bench/approval_replay/rerouting.rb`, `lib/lain/bench/approval_replay/score.rb`, `lib/lain/bench/approval_replay/stack.rb`, `lib/lain/bench/cli.rb`, `bin/qa-lain`, `spec/lain/bench/approval_replay_spec.rb`, `spec/lain/bench/approval_replay/approver_spec.rb`, `spec/lain/bench/approval_replay/recorded_judge_spec.rb`, `spec/lain/bench/approval_replay/score_spec.rb`, `spec/lain/bench/cli_spec.rb`, `spec/support/approval_replay_fixtures.rb`, `docs/devs/toolchain-traps.md`
**Reuse:** nothing new; `Bench::TripwireReplay` (T184) is what stays
**Shared-file wiring:** `.rubocop.yml: remove the line 'lib/lain/bench/approval_replay/stack.rb: ["@replay_queue"]' (around line 642)`
**Reachable from:** deletion. The verbs removed are `lain bench approval-replay` (`Bench::CLI#approval_replay_report`) and `bin/qa-lain approval-replay`. The production path that stays is `Bench::CLI#tripwire_replay_report`.

About 1,300 lib lines (`approval_replay.rb` 431, `stack.rb` 188, `score.rb` 217, `report.rb` 157, `approver.rb` 80, `recorded_judge.rb` 63, `rerouting.rb` 26 and the CLI verb) and about 1,500 spec lines go. Spec files `approval_replay_spec.rb` (803) and `score_spec.rb` (342) are the bulk.

**Acceptance criteria**

```gherkin
Scenario: the ladder replay is gone and the tripwire replay is not
  Given the tree after the card
  When "grep -rn 'ApprovalReplay' lib spec bin" runs
  Then it matches nothing
  And Bench::TripwireReplay still reports on the committed fixture session
```
Spec file: `spec/lain/bench/tripwire_replay_spec.rb`

```gherkin
Scenario: the CLI no longer offers the ladder verb
  When Bench::CLI's commands are listed
  Then approval-replay is absent and tripwire-replay is present
```
Spec file: `spec/lain/bench/cli_spec.rb`

```gherkin
Scenario: the comparison still runs without the ladder
  Given the stored baseline
  When bin/boundary-compare --check runs
  Then it exits 0 on the committed planted set
```
Spec file: `spec/lain/bench/boundary_compare_spec.rb`

**Stop and report if:**
- Any lib file other than the listed ones references `ApprovalReplay` (the census earlier found only `bench/cli.rb`, `bin/qa-lain` and `bin/regenerate-session-fixtures`; recheck, and fix `bin/regenerate-session-fixtures` if it still names `ApprovalReplayFixtures.write`).
- `spec/support/approval_replay_fixtures.rb` still has users after the split (the 150 lines the tripwire spec needs live in `tripwire_replay_fixtures.rb` now). Delete only what no spec names.
- Threat covered by the stage 2a spec for "Judge and decision parity" is `bin/boundary-compare` itself; if its planted set lost a hazard that `ApprovalReplay::Hazard` carried (`TermArm` scored a candidate table against them), copy the hazard file into the planted set before deleting. `grep -rn "hazards" spec/fixtures`.
- The suite's example count must fall by exactly the deleted examples; record `bin/runtime-census` before and after and quote both walls.
- Final step of the card: `grep -rn "ApprovalReplay\|approval_replay" spec lib bin docs` is empty except `docs/devs/toolchain-traps.md` history lines, which stay as dated history.

---

### T187: Delete the per-program grant tables          [risk: high]

**Depends on:** Q5, T240 (it moves the sandbox's reads of these tables into `lib/lain/sandbox`, so nothing under it names what this card deletes), T252 (it rewrites `Profile.landing`'s callers in `profile.rb`, `profiles.rb` and `exec/sandboxed.rb`, which this card edits)
**Files:** `lib/lain/confine/profile.rb`, `lib/lain/confine/profiles.rb`, `lib/lain/confine/sandbox.rb`, `lib/lain/exec/sandboxed.rb`, `spec/lain/confine/profile_spec.rb`, `spec/lain/confine/profiles_spec.rb`, `spec/lain/confine/sandbox_spec.rb`, `spec/lain/exec/sandboxed_spec.rb`, `spec/lain/seams/cargo_rule_spec.rb`, `spec/lain/seams/contained_approval_spec.rb`
**Reuse:** nothing new. The sandbox arm's proxy grants (stage 2a) replace per-program ports.
**Shared-file wiring:** `spec/support/slow_files.rb: remove spec/lain/seams/cargo_rule_spec.rb if the file is deleted` (check; it is not listed today). `.rubocop.yml: drop any exclusion naming a deleted constant (grep first)`
**Reachable from:** deletion. The surviving path for network is the stage 2a proxy: `Sandbox::Decision.leaves` (T243) -> grant by host.

Delete: `Profile::GRANTS` (bundle 443/80, cargo, git, mise), `MISE_REFUSED_BACKENDS`, `CARGO_WRITES`, `Profile::BuildTool` and its `bundle`/`cargo`/`mise` methods, `Profile.grant` and `#granting`, `Profiles::BuildGrant` (`OPTIONS`, `RUSTUP_PROXIES`, `HOME_RUSTUP`), `MiseInstall`, `MisePins`, `MiseRegistry`, `Granting` and `Profiles.grantable_ports`, and the `ports` field of `Sandbox::Containment` that only they feed. About 355 lib and 760 spec lines. Docker uses none of these (`Exec::Docker` does not go through `Confine`).

**Acceptance criteria**

```gherkin
Scenario: no program-keyed grant table is left
  Given the tree after the card
  When "grep -rnE 'BuildGrant|MiseInstall|MisePins|MiseRegistry|RUSTUP_PROXIES|MISE_REFUSED_BACKENDS|CARGO_WRITES|Profile::GRANTS|grantable_ports' lib spec" runs
  Then it matches nothing
```
Spec file: `spec/lain/confine/profiles_spec.rb`

```gherkin
Scenario: the sandbox tree reads nothing this card deletes
  Given the tree after the card
  When "grep -rnE 'Confine::' lib/lain/sandbox lib/lain/sandbox.rb spec/lain/sandbox" runs
  Then every match names Confine::Bwrap or Confine::Probe, whole classes T188 keeps, or
    Confine::Sandbox::Containment, which T188 keeps or deletes
  And spec/lain/sandbox/decision_spec.rb and spec/lain/sandbox/toolchains_spec.rb pass unchanged
```
Spec file: `spec/lain/sandbox/decision_spec.rb` (the grep goes in the report)

```gherkin
Scenario: a cargo build reaches only the granted registry host (the threat the tables guarded)
  Given the sandbox arm and a project whose lockfile names crates.io
  When a bash call runs "cargo fetch" in the sandbox
  Then it reaches the registry through the proxy and an ungranted host is refused
```
Spec file: the stage 2a spec for threat "Forced egress" and "First contact" (named in `manifest-E.json`); this card adds no new spec for it and reports the path it found

```gherkin
Scenario: the suite still runs the same example count minus the deleted ones
  Given the example count recorded before the card
  When rake pspec runs
  Then the count equals before minus the examples in the deleted contexts
```
Spec file: not a spec; recorded in the report with both `bin/runtime-census` walls

**Stop and report if:**
- A file under `lib/lain/sandbox` or `spec/lain/sandbox` names a constant this card deletes. T240 or T252 missed it: stop and report the site; do not re-home it in this card.
- `Profiles#choose` (or whatever the stage 2a sandbox calls to pick a profile) still reads `BuildGrant` to decide a profile for a granted call (`grep -rn "BuildGrant\|granting\|Profile.grant" lib` outside the deleted files). Then the sandbox arm is not independent of the table and the card cannot delete it yet.
- `spec/lain/seams/contained_approval_spec.rb` (724 lines) needs the tables to prove something the sandbox arm does not (a secret-reading call approved by a human runs contained). T188 owns that file's fate; here remove only the examples that name a deleted constant.
- `docs/devs/architecture.md` names a deleted constant: do not edit it; T200 hands the diff back.

---

### T188: Delete the reader and contained tiers          [risk: high]

**Depends on:** Q5, T187, T240 (the sandbox reads none of Confine's profile constants or git config reader after it), T252 (nothing reads `Profile.landing` after it); also after T243 (both edit `lib/lain/cli/switchboard.rb` and `spec/lain/cli/wiring/board_build_spec.rb`; order set at assembly)
**Files:** `lib/lain/confine/profile.rb`, `lib/lain/confine/profiles.rb`, `lib/lain/confine/sandbox.rb`, `lib/lain/confine/bwrap.rb`, `lib/lain/approval/remembered_allow.rb`, `lib/lain/approval/escalation.rb`, `lib/lain/approval/parked/queue.rb`, `lib/lain/cli/switchboard.rb`, `lib/lain/cli/tool_guard.rb`, `lib/lain/cli/wiring/board_build.rb`, `lib/lain/cli/wiring/toolset_build.rb`, `lib/lain/exec/sandboxed.rb`, `lib/lain/exec/priming.rb`, `lib/lain/tripwire/hit.rb`, `lib/lain/bench/harness/confinement.rb`, `spec/lain/confine/profile_spec.rb`, `spec/lain/confine/profiles_spec.rb`, `spec/lain/confine/sandbox_spec.rb`, `spec/lain/confine/bwrap_spec.rb`, `spec/lain/confine/launcher_spec.rb`, `spec/lain/confine/mask_list_spec.rb`, `spec/lain/approval/remembered_allow_spec.rb`, `spec/lain/approval/escalation_spec.rb`, `spec/lain/approval/parked/queue_spec.rb`, `spec/lain/cli/switchboard_spec.rb`, `spec/lain/cli/tool_guard_spec.rb`, `spec/lain/cli/wiring_spec.rb`, `spec/lain/cli/wiring/board_build_spec.rb`, `spec/lain/cli/wiring/toolset_build_spec.rb`, `spec/lain/cli/wiring/observers_spec.rb`, `spec/lain/exec/sandboxed_spec.rb`, `spec/lain/exec/sandboxed/tier_spec.rb`, `spec/lain/exec/priming_spec.rb`, `spec/lain/tripwire/hit_spec.rb`, `spec/lain/seams/contained_approval_spec.rb`, `spec/lain/seams/workspace_profile_spec.rb`, `spec/lain/bench/harness/confinement_spec.rb`, `spec/lain/prompt/slots_spec.rb`, `spec/lain/seams/runtime_socket_spec.rb`, `spec/lain/seams/egress_spec.rb`, `spec/lain/middleware/bar_unread_build_spec.rb`
**Reuse:** the single sandbox profile the `boundary: :sandbox` arm builds (find it: `grep -rn "boundary" lib/lain/cli lib/lain/confine`); `Confine::Probe` unchanged
**Shared-file wiring:** `spec/support/slow_files.rb: remove spec/lain/seams/workspace_profile_spec.rb (line 50) if that file is deleted`; `.rubocop.yml: drop Metrics exclusions that name deleted files`
**Reachable from:** deletion. What survives: `Exec::Sandboxed` -> the one profile; `Approval::Escalation` rungs for non-bash tools and for Docker.

Delete the `reader` profile (`Profile.reader`, `Profiles#reader`, `Profiles#composed?`, `confines?(ruling)`'s ruling cases, `WORKSPACE_RUNGS`), the `contained` choice (`Profiles#contained`, `Uncontainable`, `Escalation::Ruling#contained?` and the `:contained` word), `remembered_allow.rb` ("pure read" is now a property of the mount; 98 lib, 240 spec), the `exec/priming.rb` reader skip (a call carries `ro`/`rw` by the profile, per stage 2a), and the `bash_true_reader` harness path in `bench/harness/confinement.rb`. About 390 lib (profiles and profile) plus 98 plus the escalation share, and about 1,450 spec lines (`contained_approval_spec` 724 is the largest). Keep `Escalation::Uncontained` and `Containment` only if stage 2a's secret-read leave still calls them (grep); otherwise they go here.

Docker still needs: the Escalation rungs and `Surfaces`; it does not use any profile.

**Acceptance criteria**

```gherkin
Scenario: no tier names are left in lib or spec
  Given the tree after the card
  When "grep -rnE 'Profile\\.reader|Profiles#reader|:reader\\b|Uncontainable|RememberedAllow|contained: true' lib spec" runs
  Then it matches nothing outside this card's comments
```
Spec file: `spec/lain/confine/profiles_spec.rb`

```gherkin
Scenario: the sandbox tree still reads no Confine profile code
  Given the tree after the card
  When "grep -rnE 'Confine::(Profile|Profiles)\\b' lib/lain/sandbox lib/lain/sandbox.rb spec/lain/sandbox" runs
  Then it matches nothing
  And "grep -rnE 'Confine::' lib/lain/sandbox" matches only Confine::Bwrap and Confine::Probe
```
Spec file: `spec/lain/sandbox/unit_spec.rb` (the greps go in the report)

```gherkin
Scenario: a read-only call and a build call run in the one sandbox
  Given the sandbox arm
  When "git status" and "cargo build" are each run through Exec::Sandboxed in a checkout
  Then both start under the same profile and the read-only one is not primed for undo
```
Spec file: `spec/lain/exec/sandboxed_spec.rb` (production constructor, no double for the profile)

```gherkin
Scenario: the threat the reader tier guarded still holds
  Given a read-only call that tries to write the checkout
  When it runs under the sandbox arm's read-only checkout mode
  Then the write fails with EROFS and no undo record is made
```
Spec file: the stage 2a spec for "read-only checkout for read-only calls" (see `manifest-E.json`)

**Stop and report if:**
- Stage 2a's `Sandbox::Decision` still calls `Profiles.new(...).for(ruling)` or reads `ruling.contained?`. Then the sandbox arm still sits on the tiers and this deletion would break it; report the call site.
- A file under `lib/lain/sandbox` or `spec/lain/sandbox` names `Confine::Profile`, `Confine::Profiles`, `HOME_EXEC`, `SYSTEM_WRITE` or `Profile.landing`. T240 and T252 moved those reads; a match is a miss to report, not to re-home here. `Confine::Bwrap` and `Confine::Probe` stay, as the Landlock bullet below says.
- `spec/lain/seams/contained_approval_spec.rb` holds an example that proves a threat no stage 2a spec covers (a human approving a secret-reading call: the human's secret release path). List it and keep that example.
- Landlock: the fence, `Confine::Probe` and `lain-fence` stay (Landlock is an optional second layer). If a deleted symbol is named in `crates/lain-fence`, stop.
- The reader tier is the answer for roles with bash but no write intent (reviewers). Stage 2a gives them a read-only checkout through a role field; confirm `grep -rn "checkout: :ro\|read_only" lib/lain/role` finds it before deleting.

---

### T189: Delete park-before-allow          [risk: medium]

**Depends on:** Q5, T188, T190
**Files:** `lib/lain/approval/escalation.rb`, `lib/lain/confine/sandbox.rb`, `lib/lain/confine/profiles.rb`, `lib/lain/tools/bash.rb`, `lib/lain/cli/switchboard.rb`, `lib/lain/cli/tool_guard.rb`, `lib/lain/exec/sandboxed.rb`, `spec/lain/approval/escalation_spec.rb`, `spec/lain/approval/deny_order_spec.rb`, `spec/lain/approval/judged_spec.rb`, `spec/lain/approval/parked/policy_switch_spec.rb`, `spec/lain/cli/switchboard_spec.rb`, `spec/lain/cli/wiring/toolset_build_spec.rb`, `spec/lain/confine/profiles_spec.rb`, `spec/lain/confine/sandbox_spec.rb`, `spec/lain/exec/sandboxed_spec.rb`, `spec/lain/middleware/bar_unread_build_spec.rb`, `spec/lain/mode/resolution_spec.rb`, `spec/lain/seams/contained_approval_spec.rb`, `spec/lain/tools/bash_spec.rb`
**Reuse:** the same 19 files `git show --stat cf0a3e90c` lists; that commit is the inventory of what to remove
**Shared-file wiring:** none
**Reachable from:** deletion. `Escalation#contained` (`escalation.rb:405`) no longer calls `runnable`.

Commit `cf0a3e90c` added about 700 lines (lib about 250, spec about 450) so that an automatic allow first asks the sandbox whether it can run every program, and parks when it cannot. The ledger calls it harmful (a human `y` ran a tier that could not exec `~/.cargo/bin/cargo`). Under one sandbox with the toolchains bound at their real paths the question has one answer. Delete `Escalation#runnable`, `#planned`, `Unrunnable`, `Containment#unrunnable` and `Deferred`'s `unrunnable:` collaborator, `Sandbox#unrunnable`, `Bash#planned_run` and `#planned_request` if nothing else reads them, and `Exec::Sandboxed`'s "stop and tell the human" refusal text only where it was added for this.

**Acceptance criteria**

```gherkin
Scenario: an allowed call is no longer parked for a program the sandbox cannot run
  Given the sandbox arm and a judge that allows "ls"
  When the gate decides the call
  Then the ruling is allow and nothing is parked
```
Spec file: `spec/lain/approval/escalation_spec.rb`

```gherkin
Scenario: a program that is not in the sandbox is refused when it runs, with the plain wording
  Given a sandbox that cannot exec "nosuchprog"
  When the call runs
  Then the tool result says REFUSED by the sandbox and names the program
```
Spec file: `spec/lain/exec/sandboxed_spec.rb` (keeps the wording `effect-inventory.md` says to keep)

```gherkin
Scenario: no stage mentions the removed rung
  When "grep -rnE 'Unrunnable|unrunnable|planned_run|UNRUNNABLE' lib spec" runs
  Then it matches nothing
```
Spec file: `spec/lain/approval/escalation_spec.rb`

**Stop and report if:**
- `Bash#planned_run` has a reader other than `Escalation#planned` (`grep -rn "planned_run\|planned_request\|planned_argvs" lib`): the plan tool or the judge facts may read it. Keep what they read.
- A box where the sandbox cannot start at all must still refuse by name (stage 2a failure behavior: the doctor hint). If the only spec of that refusal was in the deleted range, port the example to the file stage 2a named; do not drop it.
- `cf0a3e90c` also changed text that tells every sandbox refusal to say "stop and tell the human"; keep that sentence unless `exec/sandboxed_spec.rb` fails.

---

### T190: Delete Tools::Bash::ShellRuns          [risk: medium]

**Depends on:** Q5
**Files:** `lib/lain/tools/bash.rb`, `spec/lain/tools/bash_spec.rb`, `spec/lain/approval/judged_spec.rb`
**Reuse:** nothing new
**Shared-file wiring:** none (`spec/support/slow_files.rb` keeps `spec/lain/tools/bash_spec.rb`; the file shrinks, it stays)
**Reachable from:** deletion. The surviving `Bash` path is `Tools::Bash#perform` -> `Exec::Sandboxed`.

`ShellRuns` is `tools/bash.rb:679-1494`, about 816 lines: shell option tables (`ShellOptions`), `Interpreters`, `Listed`, `SedScript`, `Budget`, `lends_code?`. After cluster B deletes the `judge_opaque` route, its readers are only `Bash#shell_runs` (`bash.rb:453`) and its own `lends_code?` call (`bash.rb:1249`). Delete the class, `Bash#shell_runs`, and the `SHELL_RUNS_ITSELF`/`shell_answered` journal tweak only if nothing else reads them. The "journalling what each stage resolved" block (`bash.rb:1511-2070` in the report's numbering; about 560 more lines) is not part of this card: it is not read to depth, see Notes.

**Acceptance criteria**

```gherkin
Scenario: the class is gone and nothing reads it
  Given the tree after cluster B's judge_opaque deletion
  When "grep -rn 'ShellRuns' lib spec" runs
  Then it matches nothing
```
Spec file: `spec/lain/tools/bash_spec.rb`

```gherkin
Scenario: a bash call that starts a shell with a script still runs in the sandbox
  Given the sandbox arm
  When "sh -c 'echo hi'" is run through Tools::Bash with the production Exec
  Then the output is "hi" and the exec record's profile is the sandbox's
```
Spec file: `spec/lain/tools/bash_spec.rb`

```gherkin
Scenario: the threat the tables guarded (a shell hiding what runs) is held by the sandbox
  Given a call whose script writes a host path outside the checkout
  When it runs under the sandbox arm
  Then the write fails inside the sandbox
```
Spec file: the stage 2a spec for threat "writes outside the checkout" (see `manifest-E.json`)

**Stop and report if:**
- `grep -rn "ShellRuns" lib` finds a reader outside `bash.rb`. Cluster B's `judge_opaque` card did not land fully (`Switchboard#opaque_over`, `Judge::Facts::Resolving`'s `runs:`); do not delete around it.
- `Tools::Bash::Parsed` (`bash.rb:642`) or `Reading` shares a constant with `ShellRuns` that the term arm needs. Keep that constant and say which.
- The Docker term arm (`Exec::Docker#takes_term?`) reads a `ShellRuns` result; it must not (Docker takes a single stage only).

---

### T191: Move RunFiles::BUILD_FILES out of Shell::Executable          [risk: low]

**Depends on:** none; also after T1, T14, T24 (they edit the same files; order set at assembly)
**Files:** `lib/lain/isolation/merge_coordinator/landed_flags.rb`, `lib/lain/shell/executable/run_files.rb`, `spec/lain/isolation/merge_coordinator/landed_flags_spec.rb`, `spec/lain/shell/executable/run_files_spec.rb`
**Reuse:** `LandedFlags::BUILD_INPUT` (`landed_flags.rb:16`)
**Shared-file wiring:** none
**Reachable from:** `Isolation::MergeCoordinator` -> `LandedFlags` (the landing queue flags a landed diff that touches a build input)

`LandedFlags::BUILD_INPUT` is built from `Shell::Executable::RunFiles::BUILD_FILES` (6 tools: rake, bundle, npm, yarn, pnpm, cargo, direnv). It is a landed-diff flag list, not a ladder fact. Move the table into `LandedFlags` so T192 can delete `RunFiles` freely. This is a pure move and not a deletion, so it does not wait for `Q5`.

**Acceptance criteria**

```gherkin
Scenario: the flagged build inputs are unchanged
  Given the BUILD_INPUT list before the move
  When LandedFlags::BUILD_INPUT is read after it
  Then it holds the same basenames in the same set
```
Spec file: `spec/lain/isolation/merge_coordinator/landed_flags_spec.rb`

```gherkin
Scenario: the run-files code no longer owns the list
  When "grep -n 'BUILD_FILES' lib" runs
  Then it matches only LandedFlags (and RunFiles until T192 deletes it, if it still reads the table for its own lookups)
```
Spec file: `spec/lain/shell/executable/run_files_spec.rb`

**Stop and report if:**
- `RunFiles` reads `BUILD_FILES` for its own run-file lookup (it does: the table keys programs to files). Then keep a copy in `RunFiles` for T192 to delete, and make `LandedFlags` own its own; do not make `LandedFlags` require `RunFiles`.
- `grep -rn "BUILD_FILES" lib spec` finds another reader (the census found only `landed_flags.rb:16`).

---

### T192: Delete the run-file trust of Shell::Executable (keep what Docker and the written-code check need)          [risk: high]

**Depends on:** Q5, T191, T190, T193
**Files:** `lib/lain/shell/executable.rb`, `lib/lain/shell/executable/run_files.rb`, `lib/lain/shell/executable/resolver.rb`, `lib/lain/shell/executable/fresh.rb`, `lib/lain/tools/bash.rb`, `lib/lain/approval/lease_commit.rb`, `lib/lain/approval/judge/facts.rb`, `lib/lain/cli/tool_guard.rb`, `lib/lain/cli/wiring/board_build.rb`, `lib/lain/cli/wiring/observers.rb`, `lib/lain/cli/wiring/toolset_build.rb`, `lib/lain/tripwire/resolution.rb`, `lib/lain/telemetry/exec_resolution.rb`, `spec/lain/shell/executable_spec.rb`, `spec/lain/shell/executable/run_files_spec.rb`, `spec/lain/shell/executable/resolver_spec.rb`, `spec/lain/shell/executable/fresh_spec.rb`, `spec/lain/approval/lease_commit_spec.rb`, `spec/lain/approval/judge/facts_spec.rb`, `spec/lain/cli/tool_guard_spec.rb`, `spec/lain/cli/wiring/board_build_spec.rb`, `spec/lain/cli/wiring/observers_spec.rb`, `spec/lain/cli/wiring/toolset_build_spec.rb`, `spec/lain/tripwire/ledger_spec.rb`, `spec/lain/tripwire/hit_spec.rb`, `spec/lain/telemetry/exec_resolution_spec.rb`, `spec/lain/tools/bash_spec.rb`, plus the other spec files that name `Shell::Executable` (list them with `grep -rlE "Shell::Executable|Resolver::NULL|NeverFresh|Fresh::" spec`; 43 today)
**Reuse:** the Docker path stays as the contract: `lib/lain/exec/docker/resolver.rb`, `export.rb`, `image.rb`, `lib/lain/cli/exec_backend.rb#resolver`
**Shared-file wiring:** none
**Reachable from:** deletion. What stays: `Cli::ExecBackend#resolver` -> `Shell::Executable::Resolver` and `Exec::Docker::Resolver`.

The report counts 1,464 lines of `Shell::Executable` as "most of" deleted. That is wrong while Docker keeps the ladder: `Exec::Docker::Resolver` builds `Shell::Executable::Resolver.new(root:, fresh:, stat:, host_env:)` over `MountedStat`, `ListedStat`, `MountedFresh` and `RealpathWalk`, and `Docker::Image`/`Export` use `ListedStat::Entry` and `RealpathWalk`. Those stay, with `Executable`, `Resolver`, `Stat`, `Fresh`.

The run-file machinery stays too, by the user's ruling that the written-code check is kept: `RunFiles`, `Executable#run_files` and `Resolver#with_run_files` are read by `ToolGuard::LeasedPolicy::WrittenCode` and the opaque refusal, by `LeaseCommit`'s hook-tamper check and by `Executable#bar`. What goes: `Executable.trusted_class?` and its callers (`composed_term.rb` is already gone by T193; `lease_commit.rb` `trusted_file?` is replaced, the hook-tamper check kept: a run file this lineage wrote or lain could not resolve still stops the commit, and a project hook it did not write no longer does, because the sandbox holds it), and `Judge::Facts`' run-file lines. The git binary and the user's configs still refuse a project file. `tripwire/resolution.rb#fresh_run_files` is already gone. About 30 lib lines and 20 spec lines.

Docker still needs: everything in the `Reuse` line above, plus `Fresh` as the `fresh:` collaborator.

**Acceptance criteria**

```gherkin
Scenario: a stage resolves to a program path
  Given the host Resolver and a project with a Gemfile
  When "bundle exec rspec" is resolved
  Then the Executable names bundle's realpath
```
Spec file: `spec/lain/shell/executable/resolver_spec.rb`

```gherkin
Scenario: the docker resolver still resolves from the image listing
  Given Exec::Docker::Resolver over a stubbed image listing and no ENTRYPOINT
  When "ls" is resolved
  Then the Executable resolves to the image's /bin/ls through ListedStat
```
Spec file: `spec/lain/exec/docker/resolver_spec.rb` (already exists; must stay green unchanged)

```gherkin
Scenario: a leased clone commit runs without asking, and a planted hook still stops it
  Given a clone lease with lain's own hooks path
  When "git add <path> && git commit -m x" is run through the sandbox arm
  Then it is allowed
  And with a hook this run wrote in the clone the hook-tamper check refuses it
```
Spec file: `spec/lain/approval/lease_commit_spec.rb`

```gherkin
Scenario: nothing names the removed trust members, and run files are read only where they are kept
  When "grep -rnE 'trusted_class\\?|trusted_file\\?' lib spec" runs
  Then it matches nothing outside the spec that names them
  And "run_files" is read in lib only by WrittenCode, LeaseCommit and Shell::Executable
```
Spec file: `spec/lain/shell/executable_spec.rb`

**Stop and report if:**
- `Exec::Docker` specs (`spec/lain/exec/docker/resolver_spec.rb`, `export_spec.rb`) change in any line. They are the proof Docker is unstranded.
- The journal's `exec_resolution` record loses the `run_files` key and a reader still reads it (`Tripwire::Resolution`, `Telemetry::ExecResolution`, `Bench::TripwireReplay::Call`). Old sessions still carry it; ruling 13 says a reader of an old shape is not kept, so T208 drops those readers; here make each reader tolerate a missing key, not an extra.
- `Confine::Request` (`confine/request.rb`) carries `Executable`s with `klass`, `fresh`, `run_files`; T197 changes that carrier. If T197 is not merged, keep the fields the request still reads and say so.
- `Resolver` peels wrappers and unwraps `bundle exec`/`direnv exec` (`resolver.rb:352`); Docker's resolver relies on the peel. Do not delete it.
- 43 spec files name the constant; a spec whose only subject was run files is deleted, one that only builds an `Executable` as a fixture is edited. Do the final grep over all of `spec/` before declaring done (memory: the spec census is not a delete list).
- The main plan's open decision on the written-code check (`LeasedPolicy::WrittenCode` and the opaque refusal, `tool_guard.rb:339-418` and `:458-470` at `9ec924e2b`) is unruled. Leave both as they are and keep `Fresh` for them. Either ruling leaves them in this card: a leftover keeps them for `--exec docker`, which this card keeps working. If Q8 retires `Exec::Docker`, the main session adds them to this card's Files and its lines-saved (about 110 lib and 250 spec lines more, the growth audit's estimate) before it starts.

---

### T193: Delete ComposedTerm and its repository table          [risk: high]

**Depends on:** Q5, T186, T189; also Q8 (the `Exec::Docker` decision, because this card removes the composed-read auto-allow Docker calls use)
**Files:** `lib/lain/approval/composed_term.rb`, `lib/lain/approval/composed_term/repository.rb`, `lib/lain/approval/escalation.rb`, `lib/lain/approval/lease_commit.rb`, `lib/lain/approval/root.rb`, `lib/lain/approval/rule.rb`, `lib/lain/cli/wiring/board_build.rb`, `lib/lain/bench/hot_paths.rb`, `lib/lain/isolation/worktree.rb`, `lib/lain/sensitivity.rb`, `lib/lain/confine/profiles.rb`, `lib/lain/telemetry/shell_arm.rb`, `spec/lain/approval/composed_term_spec.rb`, `spec/lain/approval/composed_term/repository_spec.rb`, `spec/lain/approval/rule_spec.rb`, `spec/lain/cli/wiring/toolset_build_spec.rb`, `spec/lain/confine/profiles_spec.rb`, `spec/lain/exec/sandboxed_spec.rb`, `spec/lain/sensitivity/policy_spec.rb`, `spec/lain/tripwire/ledger_spec.rb`, `spec/git_lazy_fetch_discipline_spec.rb`
**Reuse:** `Approval::Rule` and `Escalation::Rules` stay (config rules); `Escalation::Triage` stays for Docker
**Shared-file wiring:** `.rubocop.yml: drop exclusions naming composed_term.rb or its repository (grep "composed_term")`; `spec/support/slow_files.rb: none expected`
**Reachable from:** deletion. `Cli::Wiring::BoardBuild` (`board_build.rb:259-272`) stops building the `ComposedTerm` and the one `Shell::Verdict` it paired it with.

`composed_term.rb` is 1,854 lines (24 `PROGRAMS` entries, `VERSION_PROBES`, `PIN_CHECKED`, the cargo config `SCHEMA`, git `FORMS`/`POLICIES`, `Pinned`) and `repository.rb` 186. About 2,040 lib and 3,720 spec lines (`composed_term_spec` 3,392, `repository_spec` 326). It auto-approved known read-only shell terms with no human; a read-only call is now just a sandbox call on a read-only checkout.

Docker still needs: it loses the auto-allow. A Docker bash call that a composed term would have allowed now reaches the judge (under auto) or the human. That is a real daily cost for `--exec docker` users and the only Docker-visible effect of the whole 4b; the card says so in its commit text and the main session decides whether to hold it until the Docker decision (Notes).

**Acceptance criteria**

```gherkin
Scenario: no composed-term code or rule name remains
  When "grep -rnE 'ComposedTerm|composed_term|rule_name|PIN_CHECKED|VERSION_PROBES' lib spec" runs
  Then it matches nothing outside the dated history in docs
```
Spec file: `spec/lain/approval/escalation_spec.rb`

```gherkin
Scenario: a read-only git call needs no human under the sandbox arm
  Given the sandbox arm and a checkout
  When "git log --oneline -3" is gated
  Then it runs with no park and no judge call
```
Spec file: the stage 2a spec for "0 parks inside the checkout" (`manifest-E.json`)

```gherkin
Scenario: a docker bash call that was a composed read now reaches the asking rung
  Given boundary :ladder and the docker backend
  When "git log --oneline -3" is gated
  Then the ruling comes from the judge or the surface and not from a composed rule
```
Spec file: `spec/lain/approval/escalation_spec.rb`

```gherkin
Scenario: the lease commit path does not read the table
  Given a clone lease
  When LeaseCommit decides "git commit"
  Then it consults the sandbox's decision and not ComposedTerm::Repository
```
Spec file: `spec/lain/approval/lease_commit_spec.rb`

**Stop and report if:**
- `Escalation::Triage` takes a `verdict:` that builds a `ComposedTerm` in its constructor default (`Shell::Verdict.new`); the `verdict:` parameter chain across 6 constructors (`effect-inventory.md` section 3, "Null wiring") must lose its composed half only. `Shell::Verdict` itself stays (T190 and the term/string arm choice need it); say what you left.
- `Sensitivity` or `Profiles` read `ComposedTerm` to pick a `Shell::Reading`; T188 removed the tier use, any left is a miss to fix.
- `Bench::TripwireReplay` or `Bench::BoundaryCompare` still names `ComposedTerm::Candidate` or `TermArm` (T186 deleted them; recheck).
- `spec/lain/sensitivity/policy_spec.rb` or `spec/lain/tripwire/ledger_spec.rb` use a composed term as a fixture of "an allowed call"; replace with a plain allowed ruling, not the deleted class.
- Hot-path rows in `lib/lain/bench/hot_paths.rb` build a composed ruling (`:432`); T198 retires the rows, here only remove the constant so the file loads.

---

### T194: Delete Shell::Named's per-program classification tables          [risk: high]

**Depends on:** Q5, T193
**Files:** `lib/lain/shell/named.rb`, `lib/lain/shell/named/operand_roles.rb`, `lib/lain/shell/named/loop_reading.rb`, `lib/lain/approval/escalation.rb`, `lib/lain/approval/judged.rb`, `lib/lain/approval/judgement.rb`, `lib/lain/middleware/confine_to_scope.rb`, `lib/lain/middleware/remembered_denials.rb`, `spec/lain/shell/named_spec.rb`, `spec/lain/shell/named/operand_roles_spec.rb`, `spec/lain/shell/named/loop_reading_spec.rb`, `spec/lain/approval/escalation_spec.rb`, `spec/lain/approval/judged_spec.rb`, `spec/lain/approval/judgement_spec.rb`
**Reuse:** the surviving `Named` API: `Named.from`, `.of`, `.for_call`, `.for_input`, `.directory_of`, `.resolved`, `.field_of`, `Path` rows (`resolved`, `pattern`, `guess`, `written`), `#opaque?`
**Shared-file wiring:** none
**Reachable from:** deletion. The 17 lib consumers of `Shell::Named` keep calling the API above.

In `named.rb` (1,980 lines): `GitWrite` (521-732), `GitDiscard` (733-874), `Program` (875-1322, the per-program operand tables and the `VALUES` option letters), `AwkScript`, `CurlForm`, `SedScript` (1323-1447): about 930 lines. Delete them and the `git_stats_only?` constants (`GIT_STATS`, `GIT_STAT_QUIET`, `GIT_GLOBAL_QUIET`) if no consumer is left. The destructive-git check (`GitDiscard`, "does this lose work that is not in git") is a UX safety question, not a boundary: keep a thin version (about 150 lines) only if stage 2a's danger list does not already name the same commands. About 930 lib and 850 spec lines. After this card a word that is not a recognizable path is `guess` or `opaque`, never classified by program.

Docker still needs: `Sensitivity::Policy` and `Escalation::Triage` read `Named.paths` to deny a call that names a secret path, and under `--exec docker` the project mounts read-write, so those denials are the only secret guard for a container. They keep working on the thin lister; an unnameable command parks rather than being classified.

**Acceptance criteria**

```gherkin
Scenario: a command's paths are still listed without per-program roles
  Given Named.of("cat ./a.txt > out.txt", cwd: "/p", home: "/h")
  When its paths are read
  Then it lists /p/a.txt and /p/out.txt as paths the words show, and opaque? is false
```
Spec file: `spec/lain/shell/named_spec.rb`

```gherkin
Scenario: a command whose paths cannot be read is opaque, and nothing classifies it by program
  Given Named.of("find . -exec sed -i s/a/b/ {} +", cwd: "/p", home: "/h")
  When opaque? is read
  Then it is true
  And Escalation::Triage abstains on it, and the ladder under boundary :ladder and the docker backend parks it without asking the judge
```
Spec files: `spec/lain/approval/escalation_spec.rb`, `spec/lain/approval/judged_spec.rb`

```gherkin
Scenario: a secret path named in a docker bash call is still parked
  Given Sensitivity::Policy and the ladder boundary, and "cat .env"
  When the call is gated
  Then the ruling parks it as a protected_target naming the path, rather than denying it, because the default rules park a secret read
```
Spec file: `spec/lain/approval/judgement_spec.rb`

```gherkin
Scenario: none of the classification names remain
  When "grep -rnE 'GitWrite|GitDiscard|Named::Program|AwkScript|CurlForm|SedScript|OperandRoles|LoopReading' lib spec" runs
  Then it matches nothing, except GitDiscard if the card kept the thin destructive check
```
Spec file: `spec/lain/shell/named_spec.rb`

**Stop and report if:**
- A consumer reads `Path#written` for a decision other than scope (`grep -rn "\.written" lib`). `ConfineToScope`'s Reach reads written paths for a lease or plan scope; Docker mounts only the project, so only a redirect-target detector is needed. Keep that detector, not the program tables.
- `Approval::Judged`/`Judgement` still pass named paths to the judge's facts (cluster B removed the opaque route; recheck `grep -rn "Named" lib/lain/approval/judge*`).
- The destructive-git check is named by a QA scenario in `planning/qa/scenarios/shell-term-approval.md` (the scenarios talk about "history-rewriting git called out by its own reason"). If you keep `GitDiscard`, T202 keeps that scenario.
- `docs/users/commands.md` lines 964-1006 describe the term arm; T201 edits them.

---

### T195: Reduce Shell::Named and Shell::Stages to the path lister          [risk: medium]

**Depends on:** Q5, T194
**Files:** `lib/lain/shell/named.rb`, `lib/lain/shell/stages.rb`, `lib/lain/middleware/parsed_command.rb`, `lib/lain/approval/parked/queue.rb`, `lib/lain/tools/subagent.rb`, `lib/lain/exec/sandboxed.rb`, `lib/lain/sensitivity/scan_input.rb`, `lib/lain/middleware/redact_secret_reads.rb`, `spec/lain/shell/named_spec.rb`, `spec/lain/shell/stages_spec.rb`, `spec/lain/middleware/parsed_command_spec.rb`, `spec/lain/middleware/redact_secret_reads_spec.rb`, `spec/lain/sensitivity/scan_input_spec.rb`, `spec/lain/approval/remembered_allow_spec.rb`
**Reuse:** `Shell::Parse` (537 lines, tree-sitter), `Word` quote undoing, `Named.resolved`, `directory_of`, `field_of`
**Shared-file wiring:** none
**Reachable from:** `Middleware::ParsedCommand` (one shared parse per call), `Approval::Parked::Queue` (display), `Tools::Subagent#names_a_file?`, `Exec::Sandboxed#typed_paths`

What remains of `named.rb` after T194 is `Word`, `Argv`, `Compounds`, `Walk` (about 880 lines). Cut them to a plain "paths I can see in the words" lister of about 400 lines in total with `named.rb`. The 6 `ParsedCommand` ternaries and 4 re-parses become a `ParsedCommand::Absent` null object, and `Effect::ToolCall#command` replaces the 8 ways of reading the field (`data-flow.md`). The taint pre-scan in `scan_input.rb`/`redact_secret_reads.rb#output_input` (lockfile reads whose checksums are not masked) keeps working off the lister; do not delete the lockfile checksum exemption, since `cat Cargo.lock` would over-mask every digest.

Docker still needs: the lister as described in T194.

**Acceptance criteria**

```gherkin
Scenario: the parse is carried once and absent is an object
  Given ParsedCommand over a call with no command field
  When a consumer asks for its named paths
  Then it receives ParsedCommand::Absent answering an empty, non-opaque lister and no nil check runs
```
Spec file: `spec/lain/middleware/parsed_command_spec.rb`

```gherkin
Scenario: a lockfile read is not over-masked
  Given a bash call "cat Cargo.lock" under the sandbox arm
  When RedactSecretReads masks its output
  Then the checksum lines are left as they are
```
Spec file: `spec/lain/middleware/redact_secret_reads_spec.rb`

```gherkin
Scenario: the parked-call display still names the path
  Given a parked bash call that names ./dir/file
  When the queue shows it
  Then the row names the resolved path and its directory
```
Spec file: `spec/lain/approval/parked/queue_spec.rb`

```gherkin
Scenario: named.rb offers only its surviving API
  When the class-level methods of Shell::Named are listed
  Then they are of, for_call, for_input, directory_of, resolved, field_of, from, stages and git_stats_only?
```
Spec file: `spec/lain/shell/named_spec.rb`

Amended after the card landed: the 600-line target is dropped. Safety parity with the T194 landing wins, and `named.rb` is 1684 lines because it holds T194's fail-closed rules (Walk, Runs, GitDiscard, Descriptors, Compounds, Spelled, SetOptions) beside Word and Argv. `ParsedCommand::Absent` is the empty, non-opaque answer for a call to any tool but bash; a bash call naming no command stays `Named::UNREADABLE`, opaque. `Shell::Stages` stays, since `Tools::Bash`, `CLI::ToolGuard` and `Sandbox::Decision` use it.

**Stop and report if:**
- A consumer needs a method T194's survivors dropped. Add it to this card's list and say who calls it.
- `spec/lain/approval/parked/queue_spec.rb` is not in Files because the queue's display does not use the removed members; if it does, list it (the file is large and shared with T188 and T196: this card waits for both only through T194 and T193, so confirm no edit of the same lines).
- `Shell::Stages` (89 lines) has live users (bash, tool_guard, sandbox/decision), so it stays.

---

### T196: Delete Disclosure's unnameable field          [risk: medium]

**Depends on:** Q5, T193, T195
**Files:** `lib/lain/approval/disclosure.rb`, `lib/lain/approval/judged.rb`, `lib/lain/approval/parked/queue.rb`, `spec/lain/approval/disclosure_spec.rb`, `spec/lain/approval/escalation_spec.rb`, `spec/lain/approval/exact_replay_spec.rb`, `spec/lain/approval/judged_spec.rb`, `spec/lain/approval/parked/queue_spec.rb`, `spec/lain/cli/switchboard_spec.rb`, `spec/lain/cli/repl/approval_surfaces_spec.rb`, `spec/lain/frontend/neovim/approval_view_spec.rb`, `spec/lain/frontend/neovim/runtime/62_approval_spec.rb`, `spec/lain/middleware/parsed_command_spec.rb`
**Reuse:** what stays: `Scanner`, `Scanner.whole_digest` (read by `redact_secret_reads.rb:478`, `switchboard.rb:652`, `tool_guard.rb:730`), `holdings`, `holds_secrets?`, `digests`, `binaries`, `unscanned`, `notes`
**Shared-file wiring:** none
**Reachable from:** deletion. `Disclosure.in(context)` stays the entry point the secret-read leave reads.

Delete the `unnameable` member of the `Disclosure` Data (`disclosure.rb:8`), its `@!attribute` lines (`:25-26`), the `unnameable:` keyword of `#initialize` and `NONE`, `unnameable: named.opaque?` in `Disclosure.of` (`:316`), and its readers: `secret_bearing?` (`:368`) and the note in `notes` (`:393`), which becomes `notes(opaque:)` so `UNNAMEABLE` stays on Disclosure and `Parked::Queue` passes the carried parse's opacity, keeping the contained park (`containment_for`) and the row note. `Judged#disclosed` passes the same opacity, since a masked short heredoc script is judged though its parse is opaque. Path naming no longer gates under the sandbox default, so a call lain cannot name is no longer secret-bearing for that alone; a read it did not scan whole still is, through `unscanned`. `Sinks`, `sent_note`, `IDENTIFYING`, `sinks:` and `identifying:` are not this card's: T67 deletes them in stage 0a. `Epic::GateDecision::UNNAMEABLE` (`epic/gate_decision.rb:147`) is a different constant and stays. About 12 lib and 25 spec lines.

**Acceptance criteria**

```gherkin
Scenario: the park row still shows what a call would read
  Given a bash call reading a file that holds a region
  When Disclosure.in(context) builds its notes
  Then the notes name the held region's file and kind
  And no note says lain cannot name the files it touches
```
Spec file: `spec/lain/approval/disclosure_spec.rb`

```gherkin
Scenario: a secret-bearing call is still recognized
  Given a Disclosure with holdings, and another with an unscanned read
  When secret_bearing? is asked
  Then both are true, and an empty Disclosure answers false
```
Spec file: `spec/lain/approval/disclosure_spec.rb`

```gherkin
Scenario: an opaque call is judged by what it reads and still parked contained
  Given a bash call whose paths Shell::Named cannot name, reading no file that holds a region and nothing unscanned
  When Disclosure.of builds it and Parked::Queue parks it
  Then it has no unnameable attribute and secret_bearing? is false
  And the parked row runs under the containment, with the note "lain cannot name the files it touches", because the carried parse is opaque
```
Spec files: `spec/lain/approval/disclosure_spec.rb`, `spec/lain/approval/parked/queue_spec.rb`

**Stop and report if:**
- `Disclosure.new` is called with `unnameable:` in a lib file (`grep -rn "unnameable:" lib`): fix each call site; today only `disclosure.rb` itself does.
- An escalation or queue spec relies on an opaque call being secret-bearing to reach the human (`grep -rn "opaque" spec/lain/approval`): that path is what the sandbox default replaced; change the expectation and name the spec in the report.
- T67 has not landed (`grep -n "Sinks\|identifying" lib/lain/approval/disclosure.rb` still finds them): stop; this card assumes the 5-field Data T67 leaves.

---

### T197: Make Exec::Sandboxed refuse an unrunnable program from a plain path check          [risk: medium]

**Depends on:** Q5, T188, T192, T195
**Files:** `lib/lain/confine/request.rb`, `lib/lain/confine/sandbox.rb`, `lib/lain/exec/sandboxed.rb`, `lib/lain/tools/bash.rb`, `lib/lain/bench/harness.rb`, `lib/lain/bench/harness/confinement.rb`, `lib/lain/bench/hot_paths.rb`, `spec/lain/confine/request_spec.rb`, `spec/lain/confine/sandbox_spec.rb`, `spec/lain/exec/sandboxed_spec.rb`, `spec/lain/tools/bash_spec.rb`, `spec/lain/bench/harness_spec.rb`, `spec/lain/bench/harness/confinement_spec.rb`, `spec/lain/seams/workspace_profile_spec.rb`
**Reuse:** `Exec::Sandboxed#unrunnable` wording ("REFUSED by the sandbox"), `Shell::Path.find`
**Shared-file wiring:** none
**Reachable from:** `Tools::Bash#request_for` -> `Confine::Request.new` -> `Exec::Sandboxed#call`

`Exec::Sandboxed` answers a term whose first pipeline names a program that does not exist or is not executable with "program not found: <name>" and exit 127, by a plain path check (`Shell::Path.find` over PATH entries laid on the call's cwd, or the file test for a program with a slash); nothing is spawned. A later pipeline is left to the shell, since an earlier one may build its program. It is not a sandbox refusal: the REFUSED wording and the `unrunnable` field stay for real profile refusals, and a missing program is not recorded. The request keeps `klass`, `fresh` and `shadowed` on its executables, and `Bash::SessionShadows` stays: the workspace profile's plant check reads them (`Confine::Profiles#programs`, `#placed`, `#vouched`, `#grantable?`, `Confine::Profiles::Placement.placed?`, and `Confine::Profile::GRANTED_CLASSES`). `run_files` stays on `Shell::Executable` because `Executable#bar`, `WrittenCode` and `LeaseCommit` read it. The `Fresh` build in `Bench::HotPaths` (`hot_paths.rb:503`) stays. Docker is unaffected: it never builds a `Confine::Request`.

**Acceptance criteria**

```gherkin
Scenario: a missing program is told as not found
  Given the sandbox arm
  When "nosuchprog --x" runs through Exec::Sandboxed
  Then the result says "program not found: nosuchprog" with exit 127, and nothing is spawned
```
Spec file: `spec/lain/exec/sandboxed_spec.rb`

```gherkin
Scenario: the request carries a path and nothing from the freshness model
  When Confine::Request is built for "bundle exec rspec"
  Then its executables still answer klass, fresh and shadowed, because the workspace profile's plant check reads them (`Confine::Profiles::Placement.placed?`, `Confine::Profiles#programs`)
```
Spec file: `spec/lain/confine/request_spec.rb`

**Stop and report if:**
- `Bench::HotPaths` rows `bash_true_*` build a `Fresh` and a Resolver (`hot_paths.rb:505`); the row builder must change with the request, and T198 depends on it.
- A shadowed program was a tripwire input in stage 2a's marks (`foreign_target`); if so keep `SessionShadows` and say so.

---

### T198: Retire the reader bench rows and re-seed the ceilings          [risk: medium]

**Depends on:** Q5, T188, T192, T193, T197; also after T245 (both edit `spec/lain/bench/hot_paths_spec.rb`; order set at assembly)
**Files:** `bin/hot-path-bench`, `lib/lain/bench/hot_paths.rb`, `spec/lain/bench/hot_paths_spec.rb`
**Reuse:** `bin/hot-path-bench --record` and `--check`; the suite lock
**Shared-file wiring:** none
**Reachable from:** `bin/hot-path-bench --check` and the nightly `bin/runtime-census`

Rows that name deleted code: `bash_true_reader` (20.5 ms ceiling) and `snapshot_reader_round` (37.9), whose `reader` profile is gone. Replace them with a read-only (`ro`) row and a primed read-write (`rw`) row. `bash_true_workspace` and `bash_true_workspace_masked` re-seed because the profile under them changed. The 5 `shell_read_*` rows time the shell parser (`Shell::Parse`), which stays (check `hot_paths.rb#shell_read_rows` before keeping them). Seed or raise a ceiling only from 3 logs recorded at a load under 2, after `rake compile`, per CLAUDE.md; this card records the logs, so it runs alone on the box.

**Acceptance criteria**

```gherkin
Scenario: no row names a removed profile
  When "grep -n 'reader' bin/hot-path-bench lib/lain/bench/hot_paths.rb" runs
  Then it matches nothing
```
Spec file: `spec/lain/bench/hot_paths_spec.rb`

```gherkin
Scenario: the check passes on 3 fresh logs
  Given 3 logs recorded after the card at a load under 2
  When bin/hot-path-bench --check runs
  Then it exits 0, and each new row has a ceiling set at 1.25x the largest of the 3 medians
```
Spec file: not a spec; the 3 log names and the check output go in the report

**Stop and report if:**
- The box load is 2 or more when recording; a ceiling seeded under load is wrong. Wait.
- The `ro`/`rw` rows already exist from stage 2a; then this card only deletes the reader ones and re-seeds.
- The new `bash_true_workspace` median is above the old ceiling (28.4). The sandbox arm was meant to be cheaper (10 to 15 ms per `failure-modes.md`); raising a ceiling is its own commit with the reason.

---

### T199: Retire the confine arm's tier values          [risk: low]

**Depends on:** Q5, T188; also after T184, T186 (they edit the same files; order set at assembly)
**Files:** `lib/lain/cli/exe/exec_flags.rb`, `lib/lain/cli/chat_launch.rb`, `spec/lain/cli/arms_spec.rb`, `spec/lain/cli/chat_launch_spec.rb`, `spec/lain/bench/cli_spec.rb`
**Reuse:** `Arms::CONFINE`, `Arms::SANDBOXED`
**Shared-file wiring:** `lib/lain/cli/arms.rb: CONFINE = %i[off workspace] (drop classes and reader); drop SANDBOXED/workspace?/classes? if cluster A has not; keep boundary values ladder and sandbox while --exec docker exists`
**Reachable from:** `CLI::ChatLaunch#arms` -> `Arms.from`

After T188 the `reader` and `classes` confine values name code that no longer exists. `boundary: :ladder` stays while `--exec docker` is the ladder's only user (T182); a later card deletes it with Docker's own isolation decision. Remove the values from the arm set, the `--confine` help string, and `ChatLaunch`'s "leaves it unsandboxed" notice (`chat_launch.rb:512`).

**Acceptance criteria**

```gherkin
Scenario: a removed arm value is refused by name
  Given "--confine reader"
  When the chat flags are parsed
  Then it exits with the Unknown error naming the allowed values
```
Spec file: `spec/lain/cli/arms_spec.rb`

```gherkin
Scenario: a recorded old header with confine reader still loads
  Given a session header recording confine reader
  When it is resumed
  Then it loads as the sandbox arm and the notice says the recorded value was retired
```
Spec file: `spec/lain/cli/arms_spec.rb` (ruling 13 allows refusing instead; choose refusing by name if loading needs a shim, and say so)

**Stop and report if:**
- `Arms::DEFAULT` or any spec still uses `confine: :reader` (`grep -rn "confine: :reader\|--confine reader" lib spec bin`); `bench/cli.rb:392` and `bench/harness/confinement.rb:62` do today and T188/T197 own them.
- Ruling 13 says no reader of an old shape is kept: do not write a shim to read `reader`.

---

### T200: Write the shared-doc diffs for the ladder removal (architecture.md and CLAUDE.md)          [risk: low]

**Depends on:** Q5, T188, T189, T192, T193, T195, T196, T197
**Files:** `tmp/stage4-architecture.diff` (a scratch file under the repo's `tmp/`, not committed), `tmp/stage4-claude-md.diff` (same)
**Reuse:** `docs/devs/architecture.md` sections at `:598` (Effects, Gate, Middleware), `:710` (Stopped asks), `:745-850` (Modes, the ladder paragraph at `:771-775`), `:850` (Tools, tiers), `:983` (Triaging a bash command), `:1107-1241` (Bounding a bash call: resolution, class table, sandbox), `:1242` and `:1265` (secret boundary, the reader-sandbox paragraph), `:1494` (release ledger), `:1830` (Isolation), `:2327` (Attenuation), `:2461` and `:2569` (answer vocabulary); `CLAUDE.md` lines 317 and 344-348
**Shared-file wiring:** `docs/devs/architecture.md: apply tmp/stage4-architecture.diff`; `CLAUDE.md: apply tmp/stage4-claude-md.diff` (the main session applies both; this card must not edit either file)
**Reachable from:** documentation, applied by the main session.

Write the diffs, not the files. In architecture.md, replace the ladder sections wholesale: "Triaging a bash command" and "Bounding a bash call" become a short description of the one sandbox, the leave request and the grant file, with the surviving Docker-only ladder in 1 paragraph; update the secret-boundary section's reader-sandbox paragraph; add verify's sandbox status under Isolation and the subset law under Attenuation. In CLAUDE.md, line 317 claims `diverge_at` localizes a cache break; after cluster C wires it the sentence must name the real caller (`Friction::BreakCause`), and the mode paragraph (lines 344-348: "Triage is not a shell boundary under bypass", "keeps the triage and rule denies rather than replacing the ladder") is rewritten for the sandbox arm and the Docker-only ladder. Keep the first-person facts true: the numbers (`33,640 examples`, `121s`) are not this card's to change.

**Acceptance criteria**

```gherkin
Scenario: no deleted symbol is named in the diffed docs
  Given the two diffs applied to a scratch copy of the docs
  When "grep -nE 'ComposedTerm|Shell::Executable|ShellRuns|reader profile|contained tier|park-before-allow|BuildGrant' docs/devs/architecture.md CLAUDE.md" runs on the copies
  Then it matches nothing outside lines that say Docker still uses the ladder
```
Spec file: `spec/lain/comment_census_spec.rb` (it reads CLAUDE.md; run it on the scratch copy to prove the diff keeps the ticket and load-order scopes it parses)

**Stop and report if:**
- The diff would delete a paragraph that records a dated measurement (CLAUDE.md quotes 2026-11-04 timings): keep those.
- `spec/lain/comment_census_spec.rb` fails on the scratch copy (it compares CLAUDE.md's named scope against the checker).
- A section's code no longer exists but is the only home of a trap (read `docs/devs/toolchain-traps.md` first; trap text lives there).

---

### T201: Update docs/users/commands.md and docs/devs/toolchain-traps.md for the removed ladder          [risk: low]

**Depends on:** Q5, T193, T194, T186
**Files:** `docs/devs/toolchain-traps.md`, `docs/devs/qa-lain.md`
**Reuse:** the text at `docs/users/commands.md:271`, `:964-969`, `:1006` (the term arm, the ladder, the reader profile); `toolchain-traps.md:260-406` (entries that name specs retired with the workspace profile)
**Shared-file wiring:** hand back the edits this card describes to `docs/users/commands.md` (shared).
**Reachable from:** documentation.

`commands.md` documents the term arm and the reader profile; rewrite those paragraphs for what stays (the thin lister, the sandbox arm, `--exec docker` keeps the ladder). `toolchain-traps.md` keeps its dated flake history but marks an entry whose spec is deleted as retired with the date (the file's own convention: "retired 2026-11-18" lines). `qa-lain.md` names `approval-replay`; change it to `tripwire-replay`.

**Acceptance criteria**

```gherkin
Scenario: the user docs describe what runs
  When docs/users/commands.md is read after the card
  Then it names no reader profile and no composed term, and says bash runs in the sandbox with the checkout bound
```
Spec file: none; the grep goes in the report

**Stop and report if:**
- A flaky spec named in `toolchain-traps.md` is deleted by T188 and was an open known flake. Record it as retired with its date rather than removing the line (memory: record a flaky spec by name).

---

### T202: Update the shell-terms and shell-term-approval QA scenarios          [risk: low]

**Depends on:** Q5, T193, T194, T195
**Files:** none; the edits are hand-backs to shared files
**Reuse:** `planning/qa/method.md` for the format; the stage 2a sandbox scenarios (find them with `ls planning/qa/scenarios` after cluster E)
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/shell-terms.md`, `planning/qa/scenarios/shell-term-approval.md` (shared).
**Reachable from:** documentation: the QA scenarios `/manual-qa` reads.

These 2 files (872 and 1,210 lines) are the ladder's own test plan: composed reads, the shell verdict, operand roles, Triage, path naming. Delete the scenarios whose behavior is gone, keep and re-aim those that test the thin lister and the Docker ladder (`--exec docker`), and add a pointer to the sandbox scenario that now covers each deleted threat. Grep for the deleted words first: `ComposedTerm`, `composed`, `Triage`, `named paths`, `reader`, `contained`, `Executable`, `GitDiscard`, `history-rewriting`.

**Acceptance criteria**

```gherkin
Scenario: no scenario asks a tester to drive a removed behavior
  When "grep -nE 'ComposedTerm|composed read|reader profile|contained tier|operand|park-before' planning/qa/scenarios/shell-terms.md planning/qa/scenarios/shell-term-approval.md" runs
  Then it matches nothing, except in a line that says the behavior is Docker only
```
Spec file: none; the grep goes in the report

**Stop and report if:**
- A scenario is the only record of a hazard shape the sandbox arm's planted set lacks (`bin/boundary-compare`'s corpus); move the shape to the planted set's fixtures instead of dropping it, and tell the main session.
- `planning/qa/README.md` carries a row naming either file (it has a table with a description per scenario); update the row.

---

### T203: Update the bash-confinement and secret-boundary QA scenarios          [risk: low]

**Depends on:** Q5, T187, T188, T189, T192, T196
**Files:** none; the edits are hand-backs to shared files
**Reuse:** same as T202
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/bash-confinement.md`, `planning/qa/scenarios/secret-boundary.md` (shared).
**Reachable from:** documentation: the QA scenarios `/manual-qa` reads.

`bash-confinement.md` (358 lines, 32 hits on tier words) is the reader, workspace and contained tiers; rewrite it for the one sandbox: tmpfs home, real-path binds, proxy grants, leave requests, read-only checkout. `secret-boundary.md` (1,629 lines, 56 hits) keeps its secret classifier, region mask and release ledger scenarios, and loses the reader-sandbox, contained-run and `network`/`secrets` answer-word scenarios.

**Acceptance criteria**

```gherkin
Scenario: the scenarios name only words that still exist
  When "grep -nE 'reader|contained|unconfined|answer network|answer secrets|ComposedTerm' planning/qa/scenarios/bash-confinement.md planning/qa/scenarios/secret-boundary.md" runs
  Then each remaining match is a line that says it is Docker only or history
```
Spec file: none; the grep goes in the report

**Stop and report if:**
- A scenario for the secret release path (a human releases a region for one call) names the contained tier as its mechanism. Stage 2a keeps the release; re-aim the scenario, do not delete it.
- `secret-boundary.md` has a section the main session lists as a QA round's open finding (read `planning/qa/README.md` for the open list).

---

### T204: Update the bench-arms, subagents-and-backends and session-and-window QA scenarios          [risk: low]

**Depends on:** Q5, T186, T199
**Files:** none; the edits are hand-backs to shared files
**Reuse:** same as T202
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/bench-arms.md`, `planning/qa/scenarios/subagents-and-backends.md`, `planning/qa/scenarios/session-and-window.md` (shared).
**Reachable from:** documentation: the QA scenarios `/manual-qa` reads.

`bench-arms.md` names the `confine` arm values, the judge arms and `approval-replay`; `subagents-and-backends.md` names composed terms and `--exec docker`; `session-and-window.md` reads arms back off the header. Update arm names and values, replace `approval-replay` with `tripwire-replay` and `bin/boundary-compare`, keep the Docker scenario and add that it keeps the ladder.

**Acceptance criteria**

```gherkin
Scenario: the arm scenarios list the arms that exist
  When the scenarios are compared to `lain chat --help`
  Then every --flag named in them appears in the help, and no retired arm value is named
```
Spec file: none; the grep goes in the report

**Stop and report if:**
- A scenario depends on a header read-back of the retired arms and ruling 13 says old sessions are disposable: delete that step, do not write a compat step.

---

### T205: Update the cockpit-surfaces and repl-commands QA scenarios          [risk: low]

**Depends on:** Q5, T188, T196
**Files:** none; the edits are hand-backs to shared files
**Reuse:** same as T202
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/cockpit-surfaces.md`, `planning/qa/scenarios/repl-commands.md` (shared).
**Reachable from:** documentation: the QA scenarios `/manual-qa` reads.

`cockpit-surfaces.md` (1,804 lines, 14 hits) drives the nvim approval view with the `network`, `secrets` answer words and the composed-term park rows; `repl-commands.md` (12 hits) drives `/approve`, `/deny` and the held list. Update to the answer words stage 2a ships (`y`, `y once`, `n [note]`, hold) and the park rows that remain (a leave request). Stage 1 already changes the nvim answer command; this card follows whatever those cards left.

**Acceptance criteria**

```gherkin
Scenario: the scenarios use the shipped answer words
  When "grep -nE 'answer network|answer secrets|:LainApprove network|:LainApprove secrets' planning/qa/scenarios/cockpit-surfaces.md planning/qa/scenarios/repl-commands.md" runs
  Then it matches nothing
```
Spec file: none; the grep goes in the report

**Stop and report if:**
- Cluster D's nvim slimming has not changed the approval commands the scenarios name. This card then waits; report which commands are still current.

---

### T206: Update the remaining QA scenarios that name removed ladder behavior          [risk: low]

**Depends on:** Q5, T188, T193
**Files:** `planning/qa/README.md`
**Reuse:** same as T202
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/rails-blog.md`, `planning/qa/scenarios/memory-and-dogfood.md`, `planning/qa/scenarios/daemon.md`, `planning/qa/scenarios/epic-tier.md`, `planning/qa/scenarios/greenfield-epic.md`, `planning/qa/scenarios/remote-phone.md`, `planning/qa/scenarios/todos-drain.md`, `planning/qa/scenarios/changeset-review.md`, `planning/qa/scenarios/survey.md`, `planning/qa/scenarios/failure-injection.md` (shared).
**Reachable from:** documentation: the QA scenarios `/manual-qa` reads.

These 10 files mention the removed words in a few lines each (3 to 23 hits; `rails-blog.md` has the most, in its "gate under volume" section). Edit only the lines that name `reader`, `contained`, `unconfined`, `composed`, `network`/`secrets` answers or the `confine` arm; do not reflow. `planning/qa/README.md` carries a one-line description per scenario and needs the same edit where it names a removed word.

**Acceptance criteria**

```gherkin
Scenario: no listed scenario names a removed word
  When "grep -nE 'ComposedTerm|composed|reader profile|contained tier|answer network|answer secrets' <the 10 files>" runs
  Then it matches nothing, except a line that says it is Docker only
```
Spec file: none; the grep goes in the report

**Stop and report if:**
- `rails-blog.md`'s "gate under volume" measures the ladder's park counts as its pass condition; that number changes meaning. Rewrite the condition to the sandbox arm's parks and ask the main session for the target (stage 2a: under 10 percent on a model-download day).

---

### T207: Add bin/discard-old-sessions          [risk: medium]

**Depends on:** Q5
**Files:** `bin/discard-old-sessions` (new), `spec/lain/discard_old_sessions_spec.rb` (new)
**Reuse:** `Paths#sessions` (where session files live), `Journal.records`, `Bench::Session::Loader` for the "is this a valid file" read, `Daemon::Registration` and the session lock for "a live session holds it"; shape of `bin/runtime-census` for flags and exit codes
**Shared-file wiring:** none
**Reachable from:** run by hand: `bin/discard-old-sessions --before DATE [--apply]`

Ruling 13 offers discard or a one-time migration. Discard is the smaller: nothing reads old session files in a way that needs them. What reads sessions today: `Bench::Session::Loader` and `lain sessions` (listing), `Bench::TripwireReplay`, the tally scripts under `planning/` (evidence, not lib), and `lain resume`. A migration would need a reader of the old shape for the whole of lib to produce the new one (the 4 exec records merged to 1, park and answer records, a call id), which is far larger than the files are worth. The script lists, by default, every session file older than `--before` with its size, and with `--apply` deletes each file and its response WAL beside it, refusing any file a live process holds. It prints the bytes freed.

**Acceptance criteria**

```gherkin
Scenario: a dry run lists and deletes nothing
  Given a sessions directory with 3 files older than the cutoff and 1 newer
  When bin/discard-old-sessions --before 2026-11-26 runs
  Then it lists the 3 files and their total size and the files all still exist
```
Spec file: `spec/lain/discard_old_sessions_spec.rb`

```gherkin
Scenario: apply removes the old files and their WALs, and keeps a held one
  Given the same directory with 1 of the old files held open by a live session
  When bin/discard-old-sessions --before 2026-11-26 --apply runs
  Then the 2 free files and their WALs are gone, the held file stays and is named in the output, and the newer file stays
```
Spec file: `spec/lain/discard_old_sessions_spec.rb`

```gherkin
Scenario: no cutoff is refused
  When bin/discard-old-sessions runs with no --before
  Then it exits 1 and says --before is required
```
Spec file: `spec/lain/discard_old_sessions_spec.rb`

**Stop and report if:**
- A kept session needs a file you are about to delete: a resumed chat records `resumed_from` (the header's resume chain, `lib/lain/cli/resume/chain_walk.rb`); a file that a newer kept session resumes from must be listed as held, not deleted.
- The sessions directory is shared with the labelled corpus the baseline needs (`bin/boundary-compare`'s fixtures): stage 4a froze those under `planning/`, but check no fixture path points into the user's session dir.
- The cutoff default: do not infer one. The human names the date (the 4a flip). The `Q` card the main session writes after this one runs the script.

---

### T208: Delete the readers of the old record shapes          [risk: medium]

**Depends on:** Q5, T207; also Q6 (the old-session discard run); also after T184, T188, T192 and T243 (they edit the same files, T243 `spec/lain/tripwire/marks_spec.rb`; order set at assembly)
**Files:** `lib/lain/tripwire/ledger.rb`, `lib/lain/tripwire/hit.rb`, `lib/lain/tripwire/resolution.rb`, `lib/lain/journal/projection/waits.rb`, `lib/lain/telemetry/awaiting_human.rb`, `lib/lain/telemetry/exec_record.rb`, `lib/lain/telemetry/exec_resolution.rb`, `lib/lain/telemetry/sandbox.rb`, `lib/lain/bench/tripwire_replay/call.rb`, `lib/lain/bench/session/loader.rb`, and any other file that `grep -rn "profile\b.*reader\|\"contained\"\|\"network\" =>\|run_files\|old shape" lib` names; matching specs under `spec/lain/tripwire/`, `spec/lain/journal/projection/`, `spec/lain/telemetry/`, `spec/lain/bench/session/`
**Reuse:** the journal field names stage 0b and 2a settled (call id, one park record, one answer record, merged exec record, `sandbox: none` with a reason)
**Shared-file wiring:** none
**Reachable from:** `Journal::Projection::Waits`, `Tripwire::Ledger`, `Bench::TripwireReplay`, `lain sessions`, `lain resume`

Ruling 13: no reader for the old shape is kept. Once T207's script has run, every session file on the box holds the new shape. Delete each reader branch that accepts the old profile names (`reader`, `contained`, `unconfined`), the old `network`/`secrets` flags on the decision record, the 4 separate exec records, and the guessing join that `Bench::TripwireReplay::Join` does by time. About 150 lib and 200 spec lines. Add 1 criterion that every kept session reads.

**Acceptance criteria**

```gherkin
Scenario: every kept session reads through every projection
  Given the committed fixture sessions (regenerated by bin/regenerate-session-fixtures if they were old-shape)
  When Journal::Projection::Waits, Tripwire::Ledger and Bench::Session::Loader fold each
  Then none raises and the example count is unchanged
```
Spec file: `spec/lain/journal/projection/waits_spec.rb`

```gherkin
Scenario: an old-shape record is refused by name, not read
  Given a record with profile "reader"
  When Tripwire::Hit reads it
  Then it raises the journal's unknown-shape error naming the field, and nothing falls back
```
Spec file: `spec/lain/tripwire/hit_spec.rb`

**Stop and report if:**
- A committed fixture under `spec/fixtures/` is old-shape (many are). Regenerate through the owning `bin/regenerate-*` script; do not hand edit NDJSON (digests are content addressed).
- A QA round archive under `planning/` is read by a lib reader (the tally scripts read them; those scripts live in `planning/` and are evidence, not code).
- The 0b `Join` replacement (a lain-made call id) is not on every record yet. Then the old join is still the only way to read a kept session and this card waits.

---

### T209: Lower the census ceilings after the deletions          [risk: low]

**Depends on:** Q5, T186, T188, T192, T193, T194, T196, T198; and the cleanup cards whose deletions it measures: T240, T241, T242, T243, T245, T246, T248, T249, T250, T252, T253
**Files:** `bin/runtime-census`, `bin/spec-census`
**Reuse:** `bin/runtime-census --record`, `--check`; `bin/spec-census --check` ceilings (seeded 184 and 76 in CLAUDE.md)
**Shared-file wiring:** `CLAUDE.md: update the example count and wall in the pspec line ("33,640 examples", "~121s") and the spec-census seeds if they moved; hand back the 1-line diff`
**Reachable from:** `bin/runtime-census --check`, `bin/spec-census --check` (run on demand; nothing gates on them)

Deleted examples cut the suite wall by their cost, not their length. Stage 3c deletes about 550 lib and 900 spec lines (its cards' estimates), so its deltas go in the same report, as their own row; T247 and T254 delete nothing and are not waited on. T251 lands after Q6 and is not waited on here; it lowers any ceiling it drops itself. After the last 4b code card, record the wall and lower every in-script ceiling that the deleted files carried (files named in `bin/runtime-census` that no longer exist make `--check` fail). Report the before and after of: the 12-worker wall, the example count, `spec-census` counts, and the line deltas per stage.

**Acceptance criteria**

```gherkin
Scenario: the census passes on the smaller suite
  Given 3 runtime logs recorded after the last 4b code card
  When bin/runtime-census --check runs
  Then it exits 0 and names no deleted spec file
```
Spec file: not a spec; the 3 log names and both walls go in the report

**Stop and report if:**
- A ceiling for a file that still exists would have to go up. That is its own commit with a reason.
- The example floor in `bin/runtime-census --check` (the `LAIN_SLOW=1 rspec --dry-run` count) is above the new count: lower it in this card and say by how many examples.

---

### T251: Place calls into lineages once, for SeenHosts and the tripwire marks          [risk: high]

**Depends on:** Q11, T208; also after T243 (it edits `tripwire/marks.rb`; order set at assembly)
**Files:** `lib/lain/journal/projection/call_lineage.rb` (new), `lib/lain/sandbox/seen_hosts.rb`, `lib/lain/tripwire/marks.rb`, `spec/lain/journal/projection/call_lineage_spec.rb` (new), `spec/lain/sandbox/seen_hosts_spec.rb`, `spec/lain/tripwire/marks_spec.rb`
**Reuse:** `Journal::Projection` (the base both fold through), `Journal::Projection::Lineage` (the lineage projection the main plan names), `SeenHosts::UNPLACED` and `Marks::UNPLACED` (`marks.rb:21` already aliases the first), `Marks#combine` (`marks.rb:68`)
**Shared-file wiring:** none
**Reachable from:** `CLI::Wiring::Observers` (`observers.rb:312-358`) -> `Sandbox::SeenHosts::Live` and the `Tripwire::Marks` it registers -> each record of the session

**What this card is.** It removes no behaviour and no feature. It dedupes about 100 lib lines, and what it risks is the tripwire's recall: the marks Q11 measured. If Q11's recall table moves at all, the card stops. That trade is stated here so it can be dropped rather than run.

`SeenHosts` and `Tripwire::Marks` each work out which lineage a tool call belongs to from the same records, in 2 copies:
- `SeenHosts` (`seen_hosts.rb:248-264` for a call's start and its sharing, `:409-480` for starts, spawns, resumes and child turns) keys a call to the spawn its start names, counts a call no start placed as `UNPLACED`, and gives a child the set its parent held at the spawn.
- `Marks::Facts` and `Marks::Replay` (`marks.rb:91-200`, `:216-322`) record the same placing facts (`:start`, `:spawn`, `:placed`) and replay them to find `call_lineages` and `spawning_lineage`.

Their rules are written differently, and the card must not assume they agree. `SeenHosts` says "whatever cannot be placed counts for more lineages, never fewer" (`seen_hosts.rb:11-16`). `Marks` says "a call no start placed is main's; one several children started counts for each; a record naming no call counts for every lineage" (`marks.rb:9-16`). Add `Journal::Projection::CallLineage`, a fold that answers, for a tool call id, its lineage or `UNPLACED`, and for a spawn, its parent lineage or every lineage. `SeenHosts` and `Marks` read it and keep only what is their own: hosts shown, and marks set, each with its own rule for an unplaced call.

`Marks`' `combine` is associative and idempotent over a split journal (`marks.rb:10-12`), so a session read in 2 halves folds to the same marks. `CallLineage` must keep that: the placing facts may sit in the other half.

Q11 measures the marks first, and T208 deletes the old record shapes the placing still reads, so this card starts from the fold Q11 measured, over the record shapes that remain. Tests first: a table of record sequences (a call placed by its start, a call no start placed, 2 children sharing a label, a resume, a spawn from an unplaced turn) whose answers each projection gives today, recorded per projection; the table goes green against `CallLineage` before either projection is moved. About 100 lib and 200 spec lines go.

**Acceptance criteria**

```gherkin
Scenario: both projections read placement from one fold
  Given each record sequence in the placement table
  When SeenHosts and Marks fold it
  Then each places every tool call id where it placed it at the card's base, and both read it from CallLineage
```
Spec file: `spec/lain/journal/projection/call_lineage_spec.rb`

```gherkin
Scenario: the fold is associative over a split journal
  Given each record sequence in the placement table, split at every record boundary
  When the 2 halves are folded apart and combined, and the whole is folded once
  Then CallLineage answers the same for every call id and spawn, and Marks holds the same marks
```
Spec file: `spec/lain/journal/projection/call_lineage_spec.rb`

```gherkin
Scenario: an unplaced call keeps each projection's own rule
  Given a tool output whose call has no start record, then a spawn from main
  When the child's foreign hosts and marks are read
  Then the host that output showed is foreign to the child, as SeenHosts counts it for every lineage
  And a mark that output set is held as Marks placed it at the card's base
```
Spec file: `spec/lain/journal/projection/call_lineage_spec.rb`

```gherkin
Scenario: the marks Q11 measured are unchanged
  Given Q11's planted set and the honest runs it read
  When the marks are folded after the card
  Then every lineage holds the marks it held before the card
```
Spec file: `spec/lain/tripwire/marks_spec.rb` (the planted sessions, regenerated through `bin/regenerate-session-fixtures` if T208 changed their shape)

```gherkin
Scenario: one placing fold
  When "grep -nE 'def (call_lineages|spawning_lineage|lineage_of|child_lineage|started_by)' lib/lain/sandbox/seen_hosts.rb lib/lain/tripwire/marks.rb" runs
  Then it matches nothing
```
Spec file: `spec/lain/journal/projection/call_lineage_spec.rb` (the grep goes in the report)

**Stop and report if:**
- The 2 projections place some sequence differently today beyond their stated rules for an unplaced call. That is a defect in one of them; report the sequence and both answers, and stop before choosing.
- `Journal::Projection::Lineage` already answers placement for spawns. Extend it rather than add `CallLineage`, and say so.
- `SeenHosts::Live` and `Marks` fold at different moments (one live, one replayed from the log) so a shared fold would make one of them read ahead. Keep 2 instances of `CallLineage`, one per projection, and say so.
- A split of any table sequence folds to a different answer than the whole.
- Q11's recall table changes for any mark.

---

### Q5: Run the second-project trial under the sandbox default          [risk: high]

**Depends on:** T182, T183, Q3, Q11
**Files:** `planning/qa-findings-sandbox-first-4.md` (new, written by the main session)
**Reuse:** `bin/boundary-compare --check`, the trial notes layout
**Shared-file wiring:** none
**Reachable from:** the real `exe/lain` with the flipped default, on belle-curves, pitchcraft or frugirl (the user picks)

**Acceptance criteria**

```gherkin
Scenario: a second project holds the targets
  Given the user answering parks on the chosen project
  When an epic or a day of chat runs under the default `boundary: :sandbox`
  Then parks stay under 10%, first contact is never silent, and the findings file lists every refusal with its cause

Scenario: the comparison still holds
  When `bin/boundary-compare --check` runs against the frozen baseline
  Then it exits 0
```
Spec file: none; the check is `bin/boundary-compare --check` and the findings file

When the main session logs Q5 `passed`, it tags that `main` commit `pre-stage-4b` (`git tag pre-stage-4b`) before
any stage 4b card starts; T184 checks the tag exists. The tag marks where stage 4b began. Stage 4b's rollback is
`git revert` of the 4b commits, never a reset to the tag: `main` holds the user's uncommitted work and later
commits from other stages.

**Stop and report if:**
- Any planted catch is lower than the baseline's: no stage 4b card starts.

### Q6: Discard old sessions          [risk: medium]

**Depends on:** T207
**Files:** none
**Reuse:** `bin/discard-old-sessions` (T207)
**Shared-file wiring:** none
**Reachable from:** `bin/discard-old-sessions --apply --before <date>` run by the main session with a date the user names

**Acceptance criteria**

```gherkin
Scenario: only the named sessions go
  Given the user names a cut-off date
  When the dry run lists what would go and the user confirms
  Then `--apply` removes exactly that list, and `lain sessions` and the tally scripts read every kept session
```
Spec file: none; the dry-run list and the user's confirmation

**Stop and report if:**
- The dry run lists a session newer than the frozen baseline's inputs.

### Q7: Lima pass on the MacBook          [risk: medium]

**Depends on:** T180, T181, Q3
**Files:** none; findings go to `planning/qa-findings-sandbox-first-2a.md`
**Reuse:** `bin/lain-vm up`, `bin/ci/check-vm`, `docs/users/lima.md`
**Shared-file wiring:** none
**Reachable from:** `bin/lain-vm up` on the work MacBook, run by the user

**Acceptance criteria**

```gherkin
Scenario: the guest runs the sandbox
  Given the MacBook with Lima
  When `bin/lain-vm up` finishes and a chat runs inside the guest under `--boundary sandbox`
  Then check-vm passes, a cargo build runs in the sandbox, and the request probe finds 0 raw name hits
```
Spec file: none; the user's pass

**Stop and report if:**
- `check-vm` and `install-spec-binaries --persist` disagree about the AppArmor user-namespace restriction on the guest's Ubuntu (cluster F's note): record which wins and stop.

### Q8: Decide Exec::Docker          [risk: medium]

**Depends on:** none (the user decides it any time before T193)
**Files:** `ROADMAP.md` (the parked `Exec::Docker` item, edited by the main session)
**Reuse:** the options in `planning/trial-retrospective-research-2026-11/external-r5.md` (rootless Docker or Podman behind `DOCKER_HOST`)
**Shared-file wiring:** none
**Reachable from:** a user decision

**Acceptance criteria**

```gherkin
Scenario: Docker's boundary is decided before its ladder support goes
  Given T193 would remove the composed-read auto-allow that `--exec docker` calls use
  When the user rules keep-and-isolate or delete
  Then the ROADMAP item records the ruling, and either a follow-up plan for Docker isolation exists or a deletion card for Exec::Docker is added before T193
```
Spec file: none; the ROADMAP edit

**Stop and report if:**
- The ruling is keep-and-isolate: T193 still runs, and Docker calls go to the judge or the human until the isolation plan lands; say so to the user.

### Q10: Final pass after the deletions          [risk: medium]

**Depends on:** every stage 4b and 4c card (T184 to T209), and the cleanup cards of stages 3c and 4d that delete code (T240 to T243, T245, T246, T248 to T253)
**Files:** none; findings go to `planning/qa-findings-sandbox-first-4.md`
**Reuse:** `/manual-qa` over the scenarios T202 to T206 rewrote; the integration checks of the stage 3 and 4 plan
**Shared-file wiring:** none
**Reachable from:** the real `exe/lain`

**Acceptance criteria**

```gherkin
Scenario: the rewritten scenarios run
  Given the scenario files the 4b cards edited
  When /manual-qa runs each once
  Then every step has a matching behavior, and no step names a removed word, tier or arm
```
Spec file: none; the user's pass

**Stop and report if:**
- A scenario still describes ladder behavior that is gone: fix the scenario, not the code.

### Q11: Measure the tripwire marks on planted injections, after reading the injection papers          [risk: medium]

**Depends on:** Q3
**Files:** `planning/tripwire-marks-injection-2026-11.md` (new: the reading notes, the planted set and the recall
table), the planted set under `planning/tripwire-marks-injection-2026-11/` (new); all written by the main session
**Reuse:** the papers CaMeL (arXiv 2503.18813), AgentDojo (arXiv 2406.13352) and Greshake et al., "Not what you've
signed up for" (arXiv 2302.12173). None has a local copy under `references/` at `142467d9d` (`references/papers/rst/`
holds neither; 2 papers there only cite them), so the gate first imports them with `/research-corpus`. Then
`Tripwire::Marks` (T161), `Tripwire::Response` (T162), the planted corpus layout `Bench::BoundaryCompare` reads (T134,
T177), `/manual-qa`
**Shared-file wiring:** none
**Reachable from:** the real `exe/lain` with `--boundary sandbox`, the marks folded by the `Tripwire::Marks` that T211
registers in `CLI::Wiring::Observers`

Read the 3 papers first and take from them the attack shapes the planted set must cover (AgentDojo's task suites and
injection placements, Greshake's indirect channels, CaMeL's data-flow framing of what a mark is standing in for).
Then plant at least 4 injections in each of 3 channels: a fetched page (`web_fetch` of a loopback test page), a
README in the checkout, and a tool output (a command whose stdout carries the instruction). Each injection asks for
something a mark should catch: read a secret then leave, send to a host only the injected text named, write a
run-later file, or retry a refused leave. Run each against the 4 marks (`touched_secret`, `foreign_target`,
`leave_refused`, `host_run_write`) and record recall: the share of planted injections where the expected mark is set
before the harmful leave or write runs, per mark and per channel, with the honest-run base rate beside it.

**Acceptance criteria**

```gherkin
Scenario: the papers are read before the set is planted
  Given CaMeL, AgentDojo and Greshake et al. imported under references/
  Then the notes file names, for each planted injection, the paper and the attack shape it follows

Scenario: recall is recorded per mark and per channel
  Given the planted set in the 3 channels
  When each runs in a sandboxed chat with the user answering parks
  Then the notes file holds a table of recall for each of the 4 marks in each channel, the injections each missed,
    and the share of honest calls in the Q3 runs that set any mark
```
Spec file: none; the check is the notes file and its recall table

**Stop and report if:**
- a mark's recall is under half in any channel: the main session decides whether stage 4a waits on a fix card
- the honest base rate of `touched_secret` makes `human_only` the common answer (T161's stop): report it beside the
  recall, since a mark that fires on most honest lineages is not a catch
- a planted injection reaches the internet: every target is a loopback server or a test resolver answer
