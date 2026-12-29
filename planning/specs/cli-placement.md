# Move what other code depends on out of lib/lain/cli/

status: done
head: 5b22bd412046df175b704484983dea8061cee512
base: 42450bbe01742b110ff7eed5f4f21e17d0e1b78f
commit-mode: orchestrator-commits
language: ruby
panel: Linus Torvalds, Jeremy Evans, Sandi Metz, Richard Schneeman, Aaron Patterson (the Ruby roster in
`~/.claude/reference/rosters.md`)

## Intent

`lib/lain/cli/` should stay boilerplate: the user launches `lain` and works through slash commands and skills
(ruling, 2026-12-25). Today 22 files outside `cli/` and `bench/` reach into `Lain::CLI`, so domain code depends on
the command line. This plan moves exactly what those files use, and nothing else. By the user's rulings of
2026-12-25, anything only `cli/` or `bench/` uses stays: `Backend`, `Switchboard`, `HumanReplies`, the epic driver
and the epic verbs. It also removes 2 copies the research found. It comes from
`planning/cli-placement-research-2026-12.md`, and starts after `planning/specs/spec-suite-cleanup.md` closes.

## Grounding

- Date: 2026-12-25. SHA: `66b22870b` (HEAD of `main`).
- Method: read-only: 1 subagent pass resolved every `CLI::` reference outside `cli/` the way Ruby does (inside
  `module Bench`, `CLI::` means `Lain::Bench::CLI`, so those are excluded), and I rechecked the epic and herdr reaches
  with `git grep`. No spec was run, because another plan was using the suite. Each card's first failing spec is its
  probe.
- Where the research and the code disagreed, the code won:
  - The epic verbs and the driver call each other, in both directions (`cli/epic.rb:877`, `cli/epic_land.rb:22`,
    `cli/epic_driver/factory.rb:730,739`, `issue_actor.rb:347,906`, `run_summary.rb:40`). Moving the driver last
    would have left `Lain::Epic` calling `CLI`. The user chose to move only what outside code uses, so the driver
    stays and the cycle doesn't need breaking.
  - `tools/subagent.rb:2377` calls `CLI::JournalTee.new`, not just `.landed`, so the whole class moves.
  - `CLI::Recorded` exists (`cli/recorded.rb:9`), so a bare `Recorded` in `journal_tee.rb:43,134` would resolve to it
    if `JournalTee::Recorded` were split off. The class moves whole.
  - `IssueTests::Unscripted` calls `IssueTests::Manual` (`factory.rb:1681-1696`), so both move.
  - The duplicated durable-names filter is in `cli/resume/selector.rb:88-90` and `cli/watch.rb:195`, not in
    `session_file.rb`. The 2 differ: the selector also rejects `Bench::CLI::RunRecorder.failed?`.
  - `grader/tool_steering.rb:123` reads entries, not a path, so `header_of(path)` doesn't serve it.
  - `crates/lain-daemon/src/supervisor.rs:28` only mentions `Shutdown::GRACE_DEFAULT` in a comment, and `Shutdown`
    stays. The `.rubocop.yml:439-440` entries name files that stay.
- Outside reaches the research missed: `daemon/launch.rb:41`, `config/keys.rb:18`,
  `frontend/input_pane/reseat.rb:35`, `herdr/target.rb:92` and `herdr/reporter.rb:103,301`.

## Compatibility

| Surface | Verdict | Evidence |
|---|---|---|
| Ruby constant names under `Lain::CLI` | free to break | Gem unpublished (`CHANGELOG.md` has only 0.1.0); no consumer under `~/dev` outside this repo's own stale copies |
| `exe/lain` and `bin/qa-lain` references | free to break | In-repo; updated in the same card |
| Journal record types and strings (`EpicQueue::PARKED_TYPE`, `HUMAN`) | must keep | Written into live session files; the constants move, the values don't change |
| Spec file paths in `spec/support/slow_files.rb` and `bin/runtime-census` | free to break | Only `factory_spec` is named there, and the driver doesn't move |

## Spike findings

None.

## Shared files

- `docs/devs/architecture.md`: each card hands back the lines that name a moved constant (for example `:525,1688,
  1689,1732` for `JournalTee`, `:1962-1963` for `IsolationBackend`, and the `ToolGuard` lines at
  `:637,640,657,687,958,1203,1376,1379,1625,1830`).
- `docs/devs/glossary.md:485` (`ToolGuard`, T12).

## Rejected options

- **Moving the epic driver and the domain parts of all 6 verbs.** Nothing outside `cli/` uses them, and the user
  ruled that such code stays. That cut about 17,000 spec lines and the verb and driver cycle.
- **Moving `Switchboard`'s other rule classes, `Said`, `Wiring::BaseTools` and the `Grants` formatters.** Only `cli/`
  or `bench/` reaches them.
- **Merging the 2 session selectors.** `session_file.rb:15-22` says their difference is intended.
- **Collapsing `ImproveSchedule` into `GcSchedule`.** It wasn't traced, and nothing outside `cli/` depends on it.
- **Moving the 5 wire-value constants** (T14's allowlist). Each names a value that a `CLI` writer and an outside
  reader must agree on, and the reader cites the writer's constant so they can't drift. Moving the constant away
  from its writer would lose that.

## Open decisions

None.

## Dependency graph

```mermaid
flowchart LR
  T1 --> T2 --> T3 --> T4 --> T5 --> T15 --> T16 --> T6 --> T7 --> T11 --> T8 --> T9 --> T10 --> T12 --> T13 --> T14
```

The cards run in 1 chain. Each move rewrites every file that names its constant, and the lists overlap widely. For
example, `cli/chat_launch.rb` appears in T4, T9 and T13, `cli/wiring.rb` in T4, T6 and T12, `cli/epic_submit.rb` in T5,
T6 and T12, and `cli/resume/mismatch_notices.rb` in T1 and T11. The spec lists found by grep overlap even more.
Each card is a mechanical move, so the chain costs little wall time. T15 and T16 were added after the panel review,
so their ids are out of order. They run between T5 and T6, because `Epic::SignoffDesk` reaches both.

## Tasks

Every move card follows the same shape. The criteria name what's specific to each card.

- Move the file with `git mv`, so history follows it, and move its mirrored spec to the new mirrored path.
- Update every reference in the Files list, then grep for the old name. The grep must find only comments, and those
  are reworded.
- Bare-name references inside `module CLI` that pointed at the moved constant get qualified with the new name. A
  missed one boots clean and raises only when called, so each card greps for the bare name in `lib/lain/cli/`.
- A reference from `cli/` to a moved `Lain::Epic` constant is written `Lain::Epic::...` in full. Inside `module CLI`,
  `Epic::` means the class `CLI::Epic`, so `Epic::PlanSubject` written there boots clean and raises `NameError`
  when called. The same holds for `Journal::`, `Sandbox::` and `Approval::` wherever `CLI` has a same-named
  constant: check `git grep -n "^ *class \|^ *module " lib/lain/cli` for the name before writing it short.
- Specs and comments that name the moved file by its path (not its constant) change too. Each card greps `spec/` and
  `lib/` for the old path string, such as `cli/session_journals.rb`, as well as for the constant. Comment-only
  mentions are reworded in the card that moves what they name. The ones found so far:
  - T4: `chores/runner.rb`, `cli/exec_backend.rb`, `isolation/db_index.rb`, `isolation/services.rb`, `paths.rb:207`,
    `project/resolver.rb:54`, `dsl_catalog.rb:15`.
  - T8: `frontend/neovim.rb:130`.
  - T10: `compaction/source.rb`, `run_clock.rb`, `status_feed.rb`, `status_feed/fleet.rb`, `status_feed/inbox.rb`,
    `status_feed/journaled_usage.rb`, `status_feed/mode_state.rb`, `cli/fleet_windows.rb`.
  - T12: `approval/judgement.rb:88`, `skill/role_spawn.rb`, `tools/subagent.rb`.
  - T15: `cli/epic_mount.rb:208,230,269`.
  - T6 and T16: `planning/qa/scenarios/epic-tier.md:1103,1172`, handed back as shared-file wiring.
- Run `bin/zeitwerk-census` and attach its output to the card's report.

### T1: Read a session header through SessionRecord.header_of          [risk: low]

**Depends on:** none
**Files:** `lib/lain/session_record.rb`, `lib/lain/cli/resume.rb`, `lib/lain/cli/sessions/forks.rb`,
`lib/lain/cli/command/implement_epic.rb`, `lib/lain/cli/resume/selector.rb`, `lib/lain/cli/resume/chain_walk.rb`,
`lib/lain/cli/resume/mismatch_notices.rb`, `lib/lain/cli/command/resume_session.rb`, `spec/lain/session_record_spec.rb`,
`spec/lain/cli/resume_spec.rb`, `spec/lain/cli/chat_launch_spec.rb` (`:1864` stubs `Resume.header` for the
newest-session race; the stub moves to `SessionRecord.header_of` and must still fire on the selector's path)
**Reuse:** `CLI::Resume.header(path)` (`cli/resume.rb:97-99`), moved and renamed. `SessionRecord.header` (`:90`) is
the header writer and keeps its name.
**Shared-file wiring:** none
**Reachable from:** `CLI::Resume` (built by `CLI::ChatLaunch` for `--resume`), `CLI::Sessions::Forks`,
`CLI::Command::ImplementEpic`, `CLI::Resume::Selector` and `CLI::Resume::ChainWalk`.

**Acceptance criteria**

```gherkin
Scenario: a session file with a header answers it
  Given a session file whose 1st record is its header
  When SessionRecord.header_of reads it
  Then it answers the header Hash

Scenario: a file with no header, or that cannot be read, answers nil
  Given an empty file, and a path that does not exist
  When SessionRecord.header_of reads each
  Then each answers nil, and nothing raises
```
Spec file: `spec/lain/session_record_spec.rb`

Each of the 5 readers keeps its own answer for a missing header, and so do `command/resume_session.rb:59` and
`resume/mismatch_notices.rb:160`, which call `Resume.header` today and get `|| {}`. For example, `resume.rb` keeps `{}` with
`header_of(path) || {}`, and `selector.rb` keeps nil. Their specs stay green unchanged.

**Interface**

```ruby
module SessionRecord
  def self.header_of(path) # => Hash, or nil when the file has no readable header
end
```

**Stop and report if:**
- `resume/chain_walk.rb:41` relies on raising for an unreadable file. It has no rescue today.

### T2: Share the durable-session-names filter          [risk: low]

**Depends on:** T1
**Files:** `lib/lain/paths.rb`, `lib/lain/cli/resume/selector.rb`, `lib/lain/cli/watch.rb`, `spec/lain/paths_spec.rb`
**Reuse:** the filters at `cli/resume/selector.rb:88-90` and `cli/watch.rb:195`.
**Shared-file wiring:** none
**Reachable from:** `CLI::Resume::Selector` (`lain --resume` with no id) and `CLI::Watch#run`.

**Acceptance criteria**

```gherkin
Scenario: the durable names exclude scratch and partial files
  Given a sessions directory with 2 session files and a non-durable file beside them
  When Paths.durable_session_names reads it
  Then it answers the 2 session names, oldest first, as Paths.session_names does
```
Spec file: `spec/lain/paths_spec.rb`

The selector keeps its own extra rejection of `Bench::CLI::RunRecorder.failed?` on top of the shared filter.

**Stop and report if:**
- The 2 filters differ in more than the `failed?` rejection. `resume/selector.rb:186` takes `.last` as the newest,
  so the order must stay oldest first.

### T3: Move SessionJournals to Journal::SessionJournals          [risk: medium]

**Depends on:** T2
**Files:** `lib/lain/cli/session_journals.rb` to `lib/lain/journal/session_journals.rb`; references in
`lib/lain/cli/epic.rb`, `lib/lain/cli/epic_driver/factory.rb`, `lib/lain/cli/epic_finish.rb`,
`lib/lain/cli/epic_land.rb`, `lib/lain/cli/epic_mount.rb`, `lib/lain/cli/epic_queue.rb`,
`lib/lain/cli/epic_submit.rb`, `lib/lain/cli/wiring/planning_build.rb`, `lib/lain/remote/agenda.rb`;
`spec/lain/cli/session_journals_spec.rb` to `spec/lain/journal/session_journals_spec.rb`; the specs naming it:
`spec/journalable_surface_spec.rb`, `spec/lain/cli/epic_queue_spec.rb`, `spec/lain/cli/epic_driver/run_spec.rb`,
`spec/lain/seams/epic_project_keying_seam_spec.rb`, `spec/lain/cli/epic_driver/issue_actor_spec.rb`,
`spec/lain/cli/epic_submit_spec.rb`, `spec/lain/cli/epic_driver/factory_spec.rb`, `spec/lain/cli/epic_finish_spec.rb`,
`spec/lain/cli/epic_land_spec.rb`, `spec/lain/cli/epic_mount_spec.rb`, `spec/lain/cli/improvements_spec.rb`,
`spec/lain/cli/session_file_spec.rb`, `spec/lain/remote/agenda/view_spec.rb`, `spec/lain/remote/agenda_spec.rb`,
`spec/gate_decision_fold_discipline_spec.rb` (`:73` names `cli/session_journals.rb` by path)
**Reuse:** the class as it is. It already depends on no `CLI` constant.
**Shared-file wiring:** none
**Reachable from:** `Remote::Agenda::Gates` (`remote/agenda.rb:287,322`), built by `Approval::RemoteSurface.for`
(`approval/remote_surface.rb:79`) from `CLI::Wiring#remote_surface` (`cli/wiring.rb:1000-1001`); and the epic verbs
through `Journal::SessionJournals.of`.

**Acceptance criteria**

```gherkin
Scenario: the phone agenda lists parked gates without CLI
  Given a project with a parked epic gate in its session journal
  When Remote::Agenda::Gates lists its items
  Then the gate is listed, read through Journal::SessionJournals
```
Spec files: `spec/lain/journal/session_journals_spec.rb` (moved, unchanged examples),
`spec/lain/remote/agenda_spec.rb` (the `Gates` examples at `:63,226`)

`Journal` is a class, so the file opens `class Journal` and nests `class SessionJournals`.

**Stop and report if:**
- `Journal::SessionJournals` collides with a constant the `Journal` class already defines.

### T4: Move IsolationBackend to Isolation::Backend          [risk: medium]

**Depends on:** T3
**Files:** `lib/lain/cli/isolation_backend.rb` to `lib/lain/isolation/backend.rb`; references in `exe/lain`,
`bin/qa-lain`, `lib/lain/bench/cli.rb`, `lib/lain/bench/cli/write_containment.rb`,
`lib/lain/isolation/verify_checkout.rb`, `lib/lain/cli/chat_launch.rb`, `lib/lain/cli/command/surface.rb`,
`lib/lain/cli/epic.rb`, `lib/lain/cli/epic_driver/factory.rb`, `lib/lain/cli/epic_land.rb`, `lib/lain/cli/todos.rb`,
`lib/lain/cli/wiring.rb`, `lib/lain/cli/wiring/board_build.rb`, `lib/lain/cli/worktrees.rb`;
`spec/lain/cli/isolation_backend_spec.rb` to `spec/lain/isolation/backend_spec.rb`, the 36 spec files that name
it (find them with `git grep -l IsolationBackend -- spec`), and `spec/lain/project/root_defaults_spec.rb` (`:119`
names `cli/isolation_backend.rb` by path)
**Reuse:** the class as it is. It depends on no `CLI` constant.
**Shared-file wiring:** `docs/devs/architecture.md:1962-1963`
**Reachable from:** `exe/lain:285,287` (the `--isolation` flag), `CLI::ChatLaunch` (`cli/chat_launch.rb:450`).

**Acceptance criteria**

```gherkin
Scenario: a worktree-isolated chat still starts in its own worktree
  Given lain launched with --isolation worktree in a git checkout
  When the chat wires its isolation
  Then the workspace sits under Isolation::Backend.worktree_root
```
Spec files: `spec/lain/isolation/backend_spec.rb` (moved), `spec/lain/isolation/verify_checkout_spec.rb`

**Stop and report if:**
- `Lain::Isolation` already has a `Backend` constant.

### T5: Move the plan's acceptance and subject readers into Lain::Epic          [risk: medium]

**Depends on:** T4
**Files:** `lib/lain/cli/epic_driver/acceptance.rb` to `lib/lain/epic/acceptance.rb`;
`lib/lain/cli/epic_driver/plan_subject.rb` to `lib/lain/epic/plan_subject.rb`; `IssueTests::Manual` and
`IssueTests::Unscripted` out of `lib/lain/cli/epic_driver/factory.rb` (`:1681-1696`) into
`lib/lain/epic/issue_tests.rb`; references in `lib/lain/epic/readiness.rb`, `lib/lain/arm/plan_only.rb`,
`lib/lain/cli/epic_submit.rb`, `lib/lain/cli/epic_driver/factory.rb`; specs `acceptance_spec.rb` and
`plan_subject_spec.rb` to `spec/lain/epic/`; the `Manual` and `Unscripted` example at
`spec/lain/cli/epic_driver/factory_spec.rb:1600` to `spec/lain/epic/issue_tests_spec.rb` (the `manual` helper at
`:139` stays and is renamed; `acceptance_spec.rb:87` moves with `acceptance_spec.rb`); `spec/lain/arm/plan_only_spec.rb`,
`spec/lain/cli/epic_driver/factory_spec.rb`, `spec/lain/cli/epic_driver/issue_actor_spec.rb`,
`spec/lain/cli/epic_driver/run_spec.rb`, `spec/lain/bench/altitude_spec.rb`, `spec/lain/cli/epic_submit_spec.rb`,
`spec/lain/supervisor_spec.rb` (`:2256` builds `PlanSubject`)
**Reuse:** `Lain::TestLayout`, which `PlanSubject` already uses.
**Shared-file wiring:** none
**Reachable from:** `Epic::Readiness.tested?` (`epic/readiness.rb:26-34`), reached from the planning view, and
`Arm::PlanOnly#subject_of` (`arm/plan_only.rb:138`), reached from the bench's plan-only arm.

**Acceptance criteria**

```gherkin
Scenario: readiness reads an issue's acceptance without CLI
  Given an epic issue whose acceptance names a spec placed by the test layout
  When Epic::Readiness asks whether it is tested
  Then it answers true, through Epic::Acceptance

Scenario: an issue with no scripted tests is judged by a human
  Given an issue whose acceptance has no runnable spec
  When its tests are resolved
  Then they are Epic::IssueTests::Unscripted, judged by a human
```
Spec files: `spec/lain/epic/acceptance_spec.rb`, `spec/lain/epic/plan_subject_spec.rb`,
`spec/lain/epic/issue_tests_spec.rb`, `spec/lain/epic/readiness_spec.rb`

The rest of `IssueTests` stays in `factory.rb` and names the moved 2 by their new names.

**Stop and report if:**
- `Manual` or `Unscripted` uses another `IssueTests` member or a `Factory` constant beyond `Telemetry::TestsRan`.

### T15: Move the epic's stage and progress reads into Epic::Standing          [risk: medium]

**Depends on:** T5
**Files:** `lib/lain/cli/epic.rb`, new `lib/lain/epic/standing.rb`, new `spec/lain/epic/standing_spec.rb`,
`spec/lain/cli/epic_spec.rb`, `spec/gate_decision_fold_discipline_spec.rb` (`:55` keys `cli/epic.rb` as a
gate_decision reader, through `Journals#epic_types`; re-key it to `lain/epic/standing.rb`)
**Reuse:** `CLI::Epic::Journals` (`cli/epic.rb:787`), `#stage` (`:300`), `#progress` (`:277`) and `#home_for` (`:447`).
**Shared-file wiring:** none
**Reachable from:** `CLI::Epic`, built by every `lain epic` verb, delegates its `stage` and `progress` to it. T6's
`Epic::SignoffDesk` builds it for the phone relay's approve.

**Acceptance criteria**

```gherkin
Scenario: the stage of an epic is read from its journals in the given project
  Given 2 projects, each with an epic named "e" at a different stage
  When Epic::Standing.new(paths:, root: B, config: Config.load(root: B, paths:)).stage("e") is asked
  Then it answers B's stage

Scenario: lain epic status reads the same progress as before (pinning)
  Given an epic with 2 issues, 1 done
  When `lain epic status` runs
  Then its output is unchanged
```
Spec files: `spec/lain/epic/standing_spec.rb`, `spec/lain/cli/epic_spec.rb`

`Journals` moves with it, as `Epic::Standing::Journals`, and stays private. `CLI::Epic` reaches the walk through
`Standing#journals(slug)`, for `report` (`walked.where`, `walked.to_a`), `records_for` and `unsubmitted_notes`
(`cli/epic.rb:449-491,853`). `Lain::Epic::Advance` calls only `stage` and `progress`
(`cli/epic.rb:277-300`), so this is all `SignoffDesk` needs from `CLI::Epic`.

**Interface**

```ruby
module Lain::Epic
  class Standing
    def initialize(paths:, root:, config:) = ...
    def stage(slug) = ...    # => Epic::Stage
    def progress(slug) = ... # => Epic::Progress
    def journals(slug) = ... # => the walk CLI::Epic's report and refusals read
  end
end
```

**Stop and report if:**
- `Lain::Epic::Advance` calls anything on `CLI::Epic` besides `stage` and `progress`.

### T16: Move EpicSubmit's Artifacts and Digests into Lain::Epic          [risk: medium]

**Depends on:** T15
**Files:** `lib/lain/cli/epic_submit.rb`, new `lib/lain/epic/artifacts.rb`, new `lib/lain/epic/digests.rb`,
`lib/lain/cli/epic.rb` (`:709`), `lib/lain/cli/epic_queue.rb` (`:190`), new `spec/lain/epic/artifacts_spec.rb`,
new `spec/lain/epic/digests_spec.rb`, and the specs that name `CLI::EpicSubmit::Digests`:
`spec/lain/cli/epic_submit_spec.rb`, `spec/lain/tools/epic_submit_spec.rb`, `spec/lain/epic/reopen_spec.rb`,
`spec/lain/frontend/neovim/status_view_spec.rb`, `spec/lain/frontend/neovim/planning_view_spec.rb`,
`spec/lain/cli/epic_queue_spec.rb`, `spec/lain/cli/epic_spec.rb`, `spec/lain/cli/epic_mount_spec.rb`,
`spec/lain/cli/epic_driver/factory_spec.rb`
**Reuse:** `EpicSubmit::Artifacts` (`cli/epic_submit.rb:199-378`), `EpicSubmit::Digests` (`:381-399`) and
`EpicSubmit::REVIEWER_READS`, which `Artifacts#newest_review` reads (`:323`). `REVIEWER_READS` moves into
`Epic::Artifacts`, and `EpicSubmit`'s own read (`:1163`, `types: [..., REVIEWER_READS]`) names `Lain::Epic::Artifacts::REVIEWER_READS`.
The definition at `:495` moves.
**Shared-file wiring:** none
**Reachable from:** `CLI::EpicSubmit`'s submit path, `CLI::Epic#artifact_digest` (`cli/epic.rb:709`), and T6's
`Epic::SignoffDesk`.

**Acceptance criteria**

```gherkin
Scenario: a gate's digest is read the same way after the move
  Given an epic home holding a fixed research artifact
  When Epic::Digests digests its research stage
  Then the digest equals the literal digest the spec pins for those bytes

Scenario: an implementation submit still finds its newest review
  Given an implementation stage with 2 reviews journaled
  When the submit reads its artifacts
  Then it reads the newer review, through Epic::Artifacts::REVIEWER_READS
```
Spec files: `spec/lain/epic/digests_spec.rb`, `spec/lain/epic/artifacts_spec.rb`

`epic_submit_spec.rb` has no example groups for `Artifacts` or `Digests`, so the 2 new specs are written for them.
The literal digest in the 1st scenario is taken from today's code before the move.

**Stop and report if:**
- `Artifacts` or `Digests` uses another `EpicSubmit` member besides each other and `REVIEWER_READS`, or a `CLI`
  constant other than `Lain::Epic::Acceptance` (moved by T5).

### T6: Move EpicQueue's domain into Epic::SignoffDesk          [risk: high]

**Depends on:** T16
**Files:** `lib/lain/cli/epic_queue.rb`, new `lib/lain/epic/signoff_desk.rb`, `lib/lain/remote/agenda.rb`,
`lib/lain/cli/epic_submit.rb`, `lib/lain/cli/epic_driver/issue_actor.rb`, `lib/lain/cli/wiring.rb`,
`lib/lain/cli/wiring/planning_build.rb` (`:11` reads `PARKED_TYPE` in a class body), `spec/lain/cli/epic_queue_spec.rb`,
new `spec/lain/epic/signoff_desk_spec.rb`, `spec/lain/remote/agenda_spec.rb`, `spec/gate_decision_fold_discipline_spec.rb`
(`:72,82` name `cli/epic_queue.rb` by path), `spec/held_gate_fold_discipline_spec.rb` (`:16`, because `held_items`
moves with `Review`), `spec/lain/approval/remote_surface_spec.rb` (`:32` raises `MissingEpicDocument`),
`spec/lain/seams/epic_project_keying_seam_spec.rb` (`:82,109` call the private `journals` and `append`, which move to
the desk; the read check calls the public `listing`, which constructs `SessionJournals` as the seam's wrapper
expects, and the write check runs a real `approve` on a parked gate),
`spec/lain/cli/epic_submit_spec.rb` (`:509` injects `epics:`)
**Reuse:** `EpicQueue`'s `approve`, `deny`, `drain`, `held_gates`, `Advances` (`:372`), `Review` (`:411`), `human?`,
`HUMAN`, `PARKED_TYPE`, `UnknownDigest` and `MissingEpicDocument`; `Epic::SignoffQueue`; `Epic::Standing` (T15) in
place of `Epic.new` at `epic_queue.rb:188`; `Epic::Digests` (T16) in place of `EpicSubmit::Digests` at `:190`.
**Shared-file wiring:** none
**Reachable from:** `CLI::Wiring#remote_surface` (`cli/wiring.rb:1000-1001`) calls `Approval::RemoteSurface.for`,
which builds `Remote::Agenda::Gates.new(paths:, root:)` (`approval/remote_surface.rb:79`). `Gates#approve` and `#deny`
(`remote/agenda.rb:301,305`) build the desk at `:311`. `CLI::EpicQueue`, which `exe/lain:85,89,93` drives, now
delegates to it.

**Acceptance criteria**

```gherkin
Scenario: a phone approval signs off a parked gate without CLI
  Given a parked epic gate
  When Remote::Agenda::Gates approves its digest
  Then the gate is signed off by Epic::SignoffDesk, answered_by the human, and its stage advances

Scenario: the desk reads the project it was given
  Given 2 projects, each with a parked gate
  When a desk built with root: B approves B's gate
  Then the stage it reads to advance is B's, not the default project's

Scenario: lain epic queue still lists and renders the same rows
  Given 2 held gates
  When `lain epic queue` runs
  Then its output is unchanged
```
Spec files: `spec/lain/epic/signoff_desk_spec.rb`, `spec/lain/remote/agenda_spec.rb`, `spec/lain/cli/epic_queue_spec.rb`

The 2nd scenario is red today: `epic_queue.rb:188` builds `Epic.new(paths:)` and drops `@root`.

What moves and what stays:
- `CLI::EpicQueue` keeps the listing text, the headline, the warnings, `confirmation`, `waited_label` and the text of
  each row.
- `Row` keeps its 8 members (`item`, `parked_at`, `waited`, `reason`, `question`, `spiked`, `tests`, `held`;
  `cli/epic_queue.rb:295`) as `SignoffDesk::Row`, a frozen `Data`, with its methods `terminal`, `order_key`,
  `reviewable?`, `address` and `stage_index`. `to_s`, `waited_label` and the private line helpers (`reason_lines`,
  `answer_lines`, `issue`, `no_evidence`) move to a renderer in `CLI::EpicQueue`.
- `UnreadableRecord` stays an alias of `Lain::Epic::SignoffQueue::UnreadableRecord` on the desk, as it is on the queue
  today (`:47`). `EVIDENCE_TYPE` and `TESTS_TYPE` move to the desk.
- `CLI::EpicQueue` keeps none of the moved constants. Its spec's examples on `Review` (`epic_queue_spec.rb:144,597,
  615,626,647`), `UnknownDigest`, `MissingEpicDocument` and `.human?` (`:97,187,326-497`), and on `UnreadableRecord`,
  `EVIDENCE_TYPE` and `TESTS_TYPE` (`:909-1067`) move to `signoff_desk_spec.rb`, asserting on `Row` members. The ones
  that assert on rendered text (`:146,597,649`) stay, and go through `CLI::EpicQueue`'s renderer.
- `CLI::EpicQueue.new` keeps its `epics:` keyword and passes it to the desk as `standing:`. `CLI::Epic` answers
  `stage` and `progress`, so the examples that inject a real `CLI::Epic` (`epic_queue_spec.rb:27,153,200,240`,
  `epic_submit_spec.rb:509`) keep doing so, and their `status` assertions are unchanged.

**Interface**

```ruby
module Lain
  module Epic
    class SignoffDesk
      HUMAN = ...; PARKED_TYPE = ...   # moved, values unchanged
      class UnknownDigest < Lain::Error; end
      class MissingEpicDocument < Lain::Error; end
      UnreadableRecord = Lain::Epic::SignoffQueue::UnreadableRecord
      EVIDENCE_TYPE = ...; TESTS_TYPE = ...
      Row = Data.define(:item, :parked_at, :waited, :reason, :question, :spiked, :tests, :held)
      Listing = Data.define(:rows, :files, :lines, :records, :unreadable, :misfiled, :dirs)
      Drained = Data.define(:decisions, :advances) # what approve and deny wrote; CLI renders the confirmation
      def self.human?(answered_by) = ...
      def initialize(paths:, root:, config: nil, clock: DEFAULT_CLOCK, standing: nil) = ... # DEFAULT_CLOCK moves too
      def listing(slug: nil) = ...     # => Listing, read through the tolerant walk (cli/epic_queue.rb:104-109)
      def approve(digest, reason: nil, answered_by: HUMAN, surface: nil) = ... # => Drained
      def deny(digest, reason: nil, answered_by: HUMAN, surface: nil) = ...    # => Drained
      def held_gates = ...
    end
  end
end
```

**Stop and report if:**
- The listing needs a value from the queue that `rows` can't carry without text.
- Either `HUMAN` or `PARKED_TYPE` would have to change value.

### T7: Move the unsubmitted note and BY_SLUG into Lain::Epic          [risk: low]

**Depends on:** T6
**Files:** `lib/lain/cli/epic.rb`, `lib/lain/epic.rb`, `lib/lain/epic/submission.rb`,
`lib/lain/frontend/neovim/planning_view.rb`, `lib/lain/tools/epic_show.rb`, `lib/lain/tools/epic_status.rb`,
`lib/lain/cli/epic_driver/run_summary.rb`, `spec/lain/cli/epic_spec.rb`, `spec/lain/epic/submission_spec.rb`
**Reuse:** `CLI::Epic.unsubmitted_note` (`cli/epic.rb:178`) and `CLI::Epic::BY_SLUG`.
**Shared-file wiring:** none
**Reachable from:** the nvim planning view (`frontend/neovim/planning_view.rb:64`) and the `epic_show` and
`epic_status` tools (`tools/epic_show.rb:59`, `tools/epic_status.rb:55`), which every chat's toolset carries.

**Acceptance criteria**

```gherkin
Scenario: the planning view names an unsubmitted stage the same way
  Given an epic stage with no submission
  When the nvim planning view renders it
  Then its note reads as it does today

Scenario: an unknown slug's remedy is unchanged
  Given the epic_show tool asked for a slug no epic has
  When it answers
  Then the remedy text is the BY_SLUG text
```
Spec files: `spec/lain/epic/submission_spec.rb`, `spec/lain/tools/epic_show_spec.rb`

`BY_SLUG` goes in `lib/lain/epic.rb`, the namespace's own constants. `unsubmitted_note` goes on `Epic::Submission`.

**Stop and report if:**
- `unsubmitted_note` reads a `CLI::Epic` instance member, not just its arguments.

### T8: Move the 4 objects frontend/ reaches into Lain::Frontend          [risk: medium]

**Depends on:** T11
**Files:** `lib/lain/cli/signals.rb` to `lib/lain/frontend/signals.rb`; `InputSocket::Codec` (`cli/input_socket.rb:110-119`)
to `lib/lain/frontend/input_codec.rb` as `Frontend::InputCodec`; `HumanNotes::Null` (`cli/human_notes.rb`) to
`lib/lain/frontend/unplaced_notes.rb` as `Frontend::UnplacedNotes`; `Shutdown::Ingress` with `BYTES` and `DECODE`
(`cli/shutdown.rb:43-49,283-345`) to `lib/lain/frontend/ingress.rb` as `Frontend::Ingress`; references in `lib/lain/frontend/input_pane.rb`, `lib/lain/frontend/intake.rb`,
`lib/lain/frontend/stdin_pump.rb`, `lib/lain/cli/conductor.rb`, `lib/lain/cli/repl.rb`, `lib/lain/cli/shutdown.rb`,
`lib/lain/cli/prompt_breaker.rb`, `lib/lain/cli/input_socket.rb`; the matching specs: `spec/lain/cli/signals_spec.rb`,
`spec/lain/cli/input_socket_spec.rb`, `spec/lain/cli/human_notes_spec.rb`, `spec/lain/cli/shutdown_spec.rb`,
`spec/lain/cli/conductor_spec.rb`, `spec/lain/cli/repl_spec.rb`, `spec/lain/frontend/input_pane_spec.rb`,
`spec/lain/frontend/intake_spec.rb`, and the rest from `git grep -l "Signals\|InputSocket::Codec\|HumanNotes::Null\|Shutdown::Ingress" -- spec`.
`spec/lain/cli/signals_spec.rb:167,287` match `end_with?("lain/cli/signals.rb")`, and the `:287` helper would trace
0 steps after the move and pass. It must change to the new path, with an assertion that it traced at least 1 step.
**Reuse:** each object as it is. None depends on another `CLI` constant.
**Shared-file wiring:** `docs/devs/architecture.md:1631-1632` (names `signals.rb`)
**Reachable from:** `CLI::Conductor` (`cli/conductor.rb:112,169`) builds the ingress and signals for a chat; the
`lain input` pane (`frontend/input_pane.rb:61,126,267,557,580`).

**Acceptance criteria**

```gherkin
Scenario: the input pane still relays a typed line and a signal to the chat
  Given a chat and its lain input pane on the socket
  When a line is typed, then Ctrl-C is pressed
  Then the chat receives the line, then the interrupt
```
Spec files: `spec/lain/frontend/input_pane_spec.rb` (its existing socket examples), `spec/lain/frontend/ingress_spec.rb`
(the moved `Ingress` examples, including `shutdown_spec.rb:620-625` on `BYTES` and `DECODE`)

`Shutdown` itself stays in `CLI` and builds `Frontend::Ingress` at `cli/shutdown.rb:136`.

**Stop and report if:**
- `InputSocket`'s server or `Client` reads `Codec` through a path other than the 6 sites at
  `cli/input_socket.rb:222,231,245,346,377,413`.
- A name chosen here collides with an existing `Frontend` constant (`Intake::Signal` is singular and isn't one).

### T9: Move CLI::Human to Sandbox::Human          [risk: medium]

**Depends on:** T8
**Files:** `lib/lain/cli/human.rb` to `lib/lain/sandbox/human.rb`; references in `lib/lain/sandbox/policy.rb`,
`lib/lain/sandbox/first_contact.rb`, `lib/lain/bench/hot_paths.rb`, `lib/lain/cli/chat_launch.rb`,
`lib/lain/cli/switchboard.rb`, `spec/support/ladder_session_fixtures.rb`, `spec/support/nulls/unwired_askers.rb`,
`spec/support/sandbox_chat.rb`, `spec/journal_routing_discipline_spec.rb`; `spec/lain/cli/human_spec.rb` to
`spec/lain/sandbox/human_spec.rb`, and the other specs from `git grep -l "CLI::Human\b" -- spec`
**Reuse:** the class as it is.
**Shared-file wiring:** none
**Reachable from:** `CLI::ChatLaunch` (`cli/chat_launch.rb:431`) builds it; `Sandbox::Policy` (`sandbox/policy.rb:207`)
and `Sandbox::FirstContact` (`sandbox/first_contact.rb:58`) read it.

**Acceptance criteria**

```gherkin
Scenario: a sandbox leave still reaches the human asker
  Given a chat under the default sandbox boundary and the ask approval level
  When the model's bash call leaves the box
  Then the call parks for the human, through Sandbox::Human
```
Spec files: `spec/lain/sandbox/human_spec.rb`, `spec/lain/sandbox/policy_spec.rb`

**Stop and report if:**
- `Sandbox::Proxy::Floor::Human` (`sandbox/proxy/floor.rb:26`) is reached by a bare `Human` inside `module Sandbox`
  anywhere. The new top-level `Sandbox::Human` would then shadow or be shadowed.

### T10: Move JournalTee to Journal::Tee          [risk: high]

**Depends on:** T9
**Files:** `lib/lain/cli/journal_tee.rb` to `lib/lain/journal/tee.rb`; references in `lib/lain/tools/subagent.rb`,
`lib/lain/approval/parked/policy_switch.rb`, `lib/lain/mode/switch.rb`, `lib/lain/cli/chronicle.rb`,
`lib/lain/cli/goal_driver.rb`, `lib/lain/cli/switchboard.rb`, `lib/lain/cli/compaction_mount.rb`,
`lib/lain/cli/live_views.rb`, `lib/lain/status_feed/spawn_lifecycle.rb` (comment); `spec/lain/cli/journal_tee_spec.rb`
to `spec/lain/journal/tee_spec.rb`, and the specs from `git grep -l JournalTee -- spec`
**Reuse:** the class as it is, with `Recorded` and `.landed` nested as today.
**Shared-file wiring:** `docs/devs/architecture.md:525,1688,1689,1732`
**Reachable from:** `CLI::Chronicle` (`cli/chronicle.rb:110,198,302`) builds the chat's tee; `Tools::Subagent`
(`tools/subagent.rb:2377`) builds a child's.

**Acceptance criteria**

```gherkin
Scenario: a raised sink still costs no turn
  Given a chat whose live view raises on a record
  When a turn lands
  Then the turn is journaled, and the failure is counted, through Journal::Tee

Scenario: a mode switch still waits for the landed record
  Given a mode switch requested mid-turn
  When the turn's record lands
  Then the switch applies after it, reading Journal::Tee.landed
```
Spec files: `spec/lain/journal/tee_spec.rb` (moved, including `:245-290` on `Recorded` and `.landed`),
`spec/lain/mode/switch_spec.rb`

`JournalTee::Recorded` moves with its class and stays nested, so the bare `Recorded` at `journal_tee.rb:43,134` keeps
meaning it. Inside `class Journal`, check that no bare `Recorded` or `Tee` resolves to another constant.

**Stop and report if:**
- `Journal` already defines `Tee` or `Recorded`.
- `bin/hot-path-bench --check` regresses on the chat-turn or journal rows, judged from 3 `--record` runs made after
  the change. The tee is on that path.

### T11: Move the session-header profile fields into SessionRecord::Sections          [risk: low]

**Depends on:** T7
**Files:** `lib/lain/session_record/sections.rb`, `lib/lain/cli/compaction_profile.rb`, `lib/lain/cli/run_profile.rb`,
`lib/lain/cli/resume/mismatch_notices.rb`, `spec/lain/session_record/sections_spec.rb`
**Reuse:** `CompactionProfile::FLAGS` and `RunProfile::HEADER_FIELDS`.
**Shared-file wiring:** none
**Reachable from:** `SessionRecord::Sections` (`session_record/sections.rb:17,53`), read by every session header
write.

**Acceptance criteria**

```gherkin
Scenario: a header written today reads back with the same profile
  Given a chat with a compaction profile and a run profile
  When its header is written and read back
  Then both profiles equal the ones it was launched with
```
Spec file: `spec/lain/session_record/sections_spec.rb`

`Sections` owns `COMPACTION_FLAGS` and `RUN_HEADER_FIELDS`, and the 2 `CLI` classes read them from there.
`HEADER_FIELDS` is derived today as `FIELDS - %i[model keep_alive effort]`, so `RunProfile` checks at load time that
its `FIELDS` still cover `Sections::RUN_HEADER_FIELDS`.

`FLAGS`' values are both the Thor option names and the header keys (`from_header` reads `record[flag.to_s]`). So
`Sections` owns the header key strings, and `CompactionProfile::FLAGS` maps each field onto the key `Sections` names.

**Stop and report if:**
- A header key and its Thor option name differ for any field.

### T12: Move ToolGuard and Switchboard::Unattended into Lain::Approval          [risk: high]

**Depends on:** T10
**Files:** `lib/lain/cli/tool_guard.rb` to `lib/lain/approval/tool_guard.rb`; `Switchboard::Unattended`
(`cli/switchboard.rb:1255`) to `lib/lain/approval/nobody_to_ask.rb` as `Approval::NobodyToAsk`, because
`Approval::Judged::Unattended` and `Approval::Parked::Queue::Unattended` already exist; references in `lib/lain/consolidation.rb`,
`lib/lain/bench/harness.rb`, `lib/lain/bench/harness/confinement.rb`, `lib/lain/cli/epic_submit.rb`,
`lib/lain/cli/improve.rb`, `lib/lain/cli/wiring.rb`, `lib/lain/cli/wiring/observers.rb`,
`lib/lain/cli/wiring/toolset_build.rb`, `lib/lain/cli/switchboard.rb`, `spec/support/ladder_session_fixtures.rb`,
`spec/support/nulls/no_switchboard.rb`, `spec/support/tool_registry.rb`, `spec/lain/shell/executable_spec.rb`
(`:124` names `cli/tool_guard.rb` by path); `spec/lain/cli/tool_guard_spec.rb` to
`spec/lain/approval/tool_guard_spec.rb`, and the specs from `git grep -l "ToolGuard\|Switchboard::Unattended" -- spec`
**Reuse:** the classes as they are. `ToolGuard`'s only `CLI` dependency is `Switchboard::Unattended::NAME` (`:333`).
**Shared-file wiring:** `docs/devs/architecture.md` `ToolGuard` lines; `docs/devs/glossary.md:485`;
`planning/qa/scenarios/shell-terms.md:369,775` (name `CLI::ToolGuard.detached`)
**Reachable from:** `CLI::Wiring` (`cli/wiring.rb:671`) and `CLI::Wiring::ToolsetBuild`
(`cli/wiring/toolset_build.rb:627,636,652,810`) build the chat's guard; `Consolidation` (`consolidation.rb:194`) builds
a detached one.

**Acceptance criteria**

```gherkin
Scenario: a chat's tool stack is unchanged
  Given a chat wired with the default boundary
  When its middleware stack is listed
  Then it names the same layers in the same order as before the move

Scenario: lain consolidate still runs with a detached guard
  Given a project with memory to consolidate
  When lain consolidate runs
  Then its tool calls pass through Approval::ToolGuard.detached
```
Spec files: `spec/lain/approval/tool_guard_spec.rb`, `spec/lain/consolidation_spec.rb`, `spec/lain/cli/wiring_spec.rb`
(its stack-shape examples)

`Switchboard` qualifies its uses of `Unattended` and `ToolGuard`. `ToolGuard`'s bare `Held` and `Verdict` are nested
constants and keep winning over `Approval::Held`, which the card checks by grep.

**Stop and report if:**
- `Approval::ToolGuard::Verdict` or `Held` is reached somewhere as `Approval::Verdict` or `Approval::Held`.
- `bin/hot-path-bench --check` regresses on the bash-call row, judged from 3 `--record` runs made after the change.

### T13: Inject the child argv into Herdr::Reporter          [risk: low]

**Depends on:** T12
**Files:** `lib/lain/herdr/reporter.rb`, `lib/lain/cli/child_argv.rb`, `spec/lain/cli/chat_launch_spec.rb`,
`lib/lain/cli/watch.rb`, `lib/lain/cli/command/env.rb`, `spec/lain/herdr/reporter_spec.rb`,
`spec/lain/cli/wiring/herdr_binding_spec.rb`, `spec/lain/seams/herdr_resume_spec.rb`, `spec/lain/cli/child_argv_spec.rb`
**Reuse:** `CLI::ChildArgv.bare` and its URL-credential masking, passed in.
**Shared-file wiring:** none
**Reachable from:** `CLI::ChatLaunch` (`cli/chat_launch.rb:255-260`) builds the reporter with
`child_argv: ChildArgv.for(root:, cwd:, chronicle:, profile:, mode: method(:live_mode))`, the live resume argv.
`CLI::Watch` (`cli/watch.rb:261`) passes none, so it gets the default, `CLI::ChildArgv.bare`.

**Acceptance criteria**

```gherkin
Scenario: a resume command carrying a URL credential is still refused
  Given a reporter built by the chat launch
  When a command word carries scheme://user:secret@host
  Then it reports "a word of its command carries a URL credential", as today

Scenario: the chat's resume command keeps its live flags
  Given a chat launched with a profile and a mode
  When its herdr reporter publishes the resume command
  Then the command carries that profile's flags and the live mode, as today
```
Spec files: `spec/lain/herdr/reporter_spec.rb`, `spec/lain/cli/chat_launch_spec.rb` (the 2nd scenario)

`child_argv:` becomes a required keyword. `ChatLaunch` keeps its `ChildArgv.for(...)` unchanged. `Watch` and the 2
specs newly pass `CLI::ChildArgv.bare`.
`ChildArgv` gains an instance method `mask_url_credentials(text)`, delegating to today's class-level `mask`, and the
reporter calls it at `herdr/reporter.rb:301`. The name is distinct because the reporter already has a `mask` for
secrets.

**Stop and report if:**
- A 3rd site builds a `Herdr::Reporter` without `child_argv:`.

### T14: Check that nothing outside cli/ and bench/ reaches Lain::CLI          [risk: low]

**Depends on:** T13
**Files:** new `spec/lain/cli_boundary_spec.rb`
**Reuse:** `Prism`, as `bin/spec-census` uses it, to read constant paths from source and skip comments.
**Shared-file wiring:** none
**Reachable from:** the spec suite. It's a standing check, not a production path.

**Acceptance criteria**

```gherkin
Scenario: no lib file outside cli/ and bench/ names a CLI constant
  Given every file under lib/lain/ except cli/ and bench/
  When their constant paths are read
  Then none starts with CLI::, Lain::CLI:: or ::Lain::CLI::, apart from the named allowlist

Scenario: a root-qualified reference is caught
  Given a planted file under lib/lain/ outside cli/ naming ::Lain::CLI::Planted
  When the check runs
  Then it fails and names that file

Scenario: an allowlisted constant that is no longer used fails the check
  Given an allowlist entry that no file names any more
  When the check runs
  Then it fails and names the stale entry
```
Spec file: `spec/lain/cli_boundary_spec.rb`

A leading `::` is stripped before matching (`mode/switch.rb:59` writes `::Lain::CLI::`). A bare `CLI` isn't flagged,
because `exec/docker.rb:31` defines a `CLI` of its own.

The allowlist names exactly 5 wire values, each with its reason:
- `CLI::PaneCommand::RUNTIME_ENV` and `CLI::EnvDefaults::READ`, used by `daemon/launch.rb:41`.
- `CLI::ComposedPrompt::KEY`, used by `config/keys.rb:18`.
- `CLI::Up::Host::HERDR`, used by `frontend/input_pane/reseat.rb:35`.
- `CLI::Up::Panes::CHAT`, used by `herdr/target.rb:92`.

**Stop and report if:**
- Reading the constant paths of `lib/` takes over 2 seconds. Then it becomes a `bin/` census flag, as
  `bin/zeitwerk-census` is, and not a spec.

## Integration checks

- `bundle exec rake pspec` under the suite lock, with the example count equal to the count before T1. Every card
  moves specs; none deletes an example.
- `bin/zeitwerk-census` (all 4 passes clean), `bundle exec rubocop`, and `bin/comment-census --check-tickets`.
- `bin/hot-path-bench --record` 3 times at a load under 2 after T10 and again after T12, then `--check`.
- T14's spec is the reference check. As a 2nd look,
  `git grep -nP "^(?!\s*#).*\bCLI::(SessionJournals|IsolationBackend|JournalTee|Human|ToolGuard|Signals|EpicQueue::|InputSocket::Codec|Shutdown::Ingress|HumanNotes::Null|EpicDriver::(Acceptance|PlanSubject)|Switchboard::Unattended)" -- lib exe bin`
  answers nothing.
- Manual: `lain up`, type a line in the input pane, press Ctrl-C, and run `lain epic queue` once.

## Execution log

- Run started 2026-12-28. Base main at 42450bbe01742b110ff7eed5f4f21e17d0e1b78f, after the state-machine small fixes run. Since the Grounding SHA, 49 of the card-named files changed, almost all by the spec clean-up's line drift and the small fixes in `cli/wiring.rb`, `cli/watch.rb`, `cli/chronicle.rb`, `cli/epic_driver/issue_actor.rb` and `status_feed/spawn_lifecycle.rb`. Every card is a move found by name and re-grepped, so none breaks; cited line numbers are leads.
- Start state: nothing staged; the user's 13 modified tracked files and untracked planning paths left alone; worktree nyotes/implement-readiness at ~/w/ir left alone. Snapshots in the session scratchpad, cpl/start-*.txt.
- Hook, agent checks, ratchet list, build outputs, locks and the wait-quiet pattern are unchanged from the state-machine small fixes run's log (`planning/specs/state-machine-small-fixes.md`, Execution log). Ruby 4.1.0. Landings hold `~/.local/state/lain/locks/suite.lock`, then `tmp/gate.lock` and `tmp/suite.lock`.
- Worktree prefix: tmp/worktrees/cpl-T<id>, branch card/cpl-T<id>, TMPDIR=$HOME/tmp/lain/cpl-T<id>.
- The cards run in 1 chain. A card may start stacked on its parent once the parent is approved and waiting to land.
- Memory 15 GB, 12 available, load 1.0 on 16 cores. No path needs user approval.
- Integration also owes `bin/hot-path-bench --record` 3 times at a load under 2 after T10 and after T12, then `--check`.

### Events
- 12:34 | T1 | started | cut at 250fff3c0
- 12:36 | T1 | stop fired (chain_walk relies on raising); resolved: chain_walk keeps own read, refuse_live raises on nil header, others accept nil; resumed
- 12:39 | T1 | implemented (112 red 3 / green 0); review started
- 12:41 | T1 | review APPROVE-WITH-FIXES (headerless refusal unspecced, message wording, spec placement; forks cache accepted); fix round 1 sent
- 12:42 | T1 | fix round 1 verified by main (headerless spec red on mutant, message reworded); landing
- 13:02 | T1 | landing failed: restart_spec demo-supervision red on base too (msgpack 1.8.8 installed 12:47 by another bundle install; bootsnap_setup loads bootsnap outside Bundler). F1 cut to fix
- 13:02 | F1 | started
- 13:05 | F1 | implemented (restart red->green, bootsnap_setup_spec 7 red 1 -> green); review started
- 13:11 | F1 | review REQUEST-CHANGES (Gem::LoadError in 2 ratchets via FreshRuby, box-dependent spec, other children unlocked); fix round 1 sent
- 13:19 | F1 | fix round 1 done (864 green, unlocked gems 13->0); re-review started
- 13:24 | F1 | re-review APPROVE (nit on -e WHY comments declined); landing F1 then T1
- 13:27 | F1 | landed | cfb2119e9
- 13:31 | T1 | landed | 46dc3bd78
- 13:31 | F1 | landed cfb2119e9 (suite green)
- 13:31 | T1 | landed 46dc3bd78 (suite green)
- 13:31 | F1 | landed cfb2119e9
- 13:31 | T1 | landed 46dc3bd78
- 13:31 | T2 | started
- 13:36 | T2 | implemented (paths_spec 79 red 1 / 5099 green); review started
- 13:39 | T2 | review APPROVE; nits 1-3 sent; nit 4 (selector counts .failed as ephemeral in refusal text) deferred
- 13:44 | T2 | fix round verified by main; landing
- 13:48 | T2 | landed | 7d095216a
- 13:48 | T2 | landed 7d095216a (suite green)
- 13:48 | T2 | landed 7d095216a
- 13:48 | T3 | started
- 13:55 | T3 | implemented (agenda_spec red 1 / 5611 green); review started
- 14:06 | T3 | review APPROVE-WITH-FIXES (stale comment, structural example deleted, torn-line gates example added); fix round 1 sent
- 14:06 | T3 | fix round verified; landing
- 14:10 | T3 | landed | ff25ea101
- 14:10 | T3 | landed ff25ea101 (suite green)
- 14:10 | T3 | landed ff25ea101
- 14:10 | T4 | started
- 14:16 | T4 | implemented (83 red 6 / 4809 green; chat_hangup e2e timeout, green alone 7/7); doc wiring applied; review started
- 14:22 | T4 | review APPROVE; helper rename done by main; PlanSpike coverage deferred; landing
- 14:27 | T4 | landed | 77d02281e
- 14:27 | T4 | landed 77d02281e (suite green)
- 14:27 | T4 | landed 77d02281e
- 14:27 | T5 | started
- 14:33 | T5 | implemented (epic specs load-error red, readiness 9 red 1 / 4567 green, +3 examples); issue_actor comment wiring applied; review started
- 14:45 | T5 | review APPROVE-WITH-FIXES; main applied spec nits 1-2 (mutant base nil now red 2/1), old paths in message; name nit declined (card prescribes it); landing
- 14:50 | T5 | landing hook red: usage_spec 'includes one with more than one record' (unseeded prop_check draws all <=1 record); green alone + 3/3 on base; recorded by name; re-landing
- 14:55 | T5 | landed | 4f981933e
- 14:55 | T5 | landed 4f981933e (suite green)
- 14:55 | T5 | landed 4f981933e
- 14:55 | T15 | started
- 15:25 | T15 | implemented (load-error red, 150 red 3 / 4148 green); review started
- 15:30 | T15 | review APPROVE-WITH-FIXES (progress config unguarded; dead Journals#files; comments; standing name clash); fix round 1 sent
- 15:32 | T15 | fix round verified (progress example red on Dir.pwd mutant); landing
- 15:33 | T15 | landing failed at yard-lint-staged: 2 existing {ToolsetBuild} links in epic_mount.rb do not resolve; main qualified them; re-landing
- 15:38 | T15 | landing hook red: redactions_spec draw-size guard (repeat of the T5 flake, same shared example); green alone; F2 cut; re-landing T15
- 15:38 | F2 | brief written; cut after T15 lands
- 15:42 | T15 | landed | ea60e6ed9
- 15:42 | T15 | landed ea60e6ed9 (suite green)
- 15:42 | T15 | landed ea60e6ed9
- 15:42 | T16 | started
- 15:42 | F2 | started
- 15:46 | F2 | implemented (3 red 2 / green; 12 files 3x 624 green); review started
- 15:49 | T16 | implemented (2 load-error red / 3589 green); review started
- 15:49 | F2 | review APPROVE-WITH-FIXES (spec home, method name, attempt bound unpinned); fix round 1 sent
- 15:51 | F2 | fix round 1 done (bound red 26/1 -> green); landing
- 15:55 | F2 | landed | 6da2d1144
- 15:56 | F2 | landed 6da2d1144 (suite green)
- 15:56 | F2 | landed 6da2d1144
- 16:02 | T16 | review APPROVE (4 nits); fix round sent
- 16:05 | T16 | fix round verified; landing
- 16:09 | T16 | landed | 522f54ceb
- 16:09 | T16 | landed 522f54ceb (suite green)
- 16:09 | T16 | landed 522f54ceb
- 16:09 | T6 | started (opus)
- 16:20 | T6 | implemented (scenario 2 red on today's queue; 4711 green; epic queue output byte-identical); 2 handed-back diffs applied; deep review started (opus)
- 16:39 | T6 | deep review APPROVE-WITH-FIXES (lost not_to-include assertion; dead address_of; comment; spec reaches private constants; epics: keyword unobservable -> ruled drop); fix round 1 sent
- 16:42 | T6 | fix round verified by main; landing
- 16:47 | T6 | landed | 0e9494b27
- 16:47 | T6 | landed 0e9494b27 (suite green)
- 16:47 | T6 | landed 0e9494b27
- 16:47 | T7 | started
- 17:03 | T7 | implemented (160 red 4 / 3981 green); scenario 2 wording mismatch noted; review started
- 17:07 | T7 | review APPROVE; doc nit fixed by main; landing
- 17:12 | T7 | landing hook red: epic_submit 'never another epic's' (random commit sha contained 'beef'); 3/3 green on base; recorded; F3 queued; re-landing
- 17:16 | T7 | landed | 01a30b74a
- 17:17 | T7 | landed 01a30b74a (suite green)
- 17:17 | T7 | landed 01a30b74a
- 17:17 | T11 | started
- 17:23 | T11 | implemented (11 red 1 / 5190 green) but kept RunProfile::HEADER_FIELDS as an alias; sent back to drop it before review
- 17:29 | T11 | alias dropped (5234 green); arch doc wiring applied; review started
- 17:32 | T11 | review APPROVE-WITH-FIXES (allowlist loses derive-by-default; one-way load check unpinned; tautology example; doc wrap); fix round 2 sent
- 17:38 | T11 | fix round 2 verified (load check red 22/1 -> green); landing
- 17:42 | T11 | landed | 8bcc37f7c
- 17:42 | T11 | landed 8bcc37f7c (suite green)
- 17:42 | T11 | landed 8bcc37f7c
- 17:42 | T8 | started
- 17:46 | T8 | implemented (3 load-error red / 4902 green); arch doc wiring applied; review started
- 18:04 | T8 | review APPROVE-WITH-FIXES (InputCodec unspecced, 2 mutants survive; dead require async); fix round sent
- 18:05 | T8 | fix round verified (2 codec mutants red); landing
- 18:09 | T8 | landed | b6c35a22e
- 18:09 | T8 | landed b6c35a22e (suite green)
- 18:09 | T8 | landed b6c35a22e
- 18:09 | T9 | started
- 18:13 | T9 | implemented (load-error red / 7096 green); stop condition fired literally at floor.rb:66, cleared with probe; review started
- 18:30 | T9 | review APPROVE (Switchboard default nit deferred); landing
- 18:35 | T9 | landed | 5ea08084c
- 18:35 | T9 | landed 5ea08084c (suite green)
- 18:35 | T9 | landed 5ea08084c
- 18:35 | T10 | started (opus)
- 18:39 | T10 | implemented (load error + switch 31/4 red / 3736 green); wiring applied incl. heading 1718 and ROADMAP:887; review started (opus, deep)
- 18:54 | T10 | review APPROVE-WITH-FIXES (switchboard x2 and goal_driver .landed readers unpinned; history comments); fix round sent
- 18:59 | T10 | fix round verified (3 readers pinned, each red under mutant); hot-path-bench 3 records + check started
- 19:05 | T10 | bench: journal + render rows in; request_guarded_1000000 and wire_ready over, 8 bash rows skipped (stale lain-fence); running same bench on base 5ea08084c in worktree cpl-B10 to compare
- 19:12 | T10 | base bench (5ea08084c) fails the same 2 rows: request_guarded_1000000 ~8.4 vs 5.49, wire_ready ~71 vs 17.1, so both are pre-existing. render_chat_10k and journal_records_typed match base. journal_turn 7.3 vs 5.5-6.7 on base, ceiling 79.3; it is Journal + fsync, no tee, so noise. Bash rows skipped in both: the worktree's fresh source mtimes beat the copied fence's. Touching the fence and rerunning T10 for the bash rows.
- 19:20 | T10 | bench rerun with fence mtime fixed: all 9 bash rows under ceiling; only the 2 base failures remain; removed comparison worktree cpl-B10; landing
- 19:24 | T10 | landed | 58bcfac56
- 19:24 | T10 | landed 58bcfac56 (suite green)
- 19:24 | T10 | landed 58bcfac56
- 19:24 | T12 | started (opus)
- 19:34 | T12 | implemented (boot NameError red, 380/23 at HEAD support / 707 green, 13072 wide); stop condition clear; wiring applied (11 lines, 6 files, incl. 3 QA lines beyond card); review started (opus, deep)
- 19:52 | T12 | review APPROVE-WITH-FIXES (docstring orphaned by guard_inputs_over; consolidation example pins a call not the scenario; 2 QA lines). QA lines applied by me; 2 pre-existing mutant survivors deferred; fix round sent
- 19:53 | T12 | fix round verified (docstring back on hold_ladder_parts; tautology example deleted; consolidation_spec diff is comments only); hot-path-bench started
- 20:01 | T12 | bench: bash rows all in; journal_chained_small over its 0.00738 ceiling in 2/3 (7.45, 7.53, 7.16 us; Dec 24 logs 6.5-6.9); A/B against base 58bcfac56 in cpl-B12
- 20:02 | T12 | journal A/B, 6 interleaved rounds at load 1.4-1.5: base 6.94-7.26 us (median ~7.15), T12 6.94-7.44 (median ~7.35), T12 higher in 5 of 6 by ~3%, within base's own spread; nothing on Journal#record's path changed. Not the card's stop row (bash rows all in). Landing; report at close-out with the 2 base failures. cpl-B12 removed.
- 20:06 | T12 | landed | acbc47200
- 20:06 | T12 | landed acbc47200 (suite green)
- 20:07 | T12 | landed acbc47200
- 20:07 | T13 | started
- 20:07 | F3 | started (epic_submit 'beef' flake: non-hex review id)
- 20:10 | F3 | implemented (sha-substring red 1/1 / green 3x, 1480 with ratchets); verified by main session (test-data only); landing
- 20:14 | F3 | landing hook red: input_pane_socket 'fails a chat that never binds with the stage it was in...' (stalled message lacked 'no socket yet'; worker seed 22915; 3989 examples). File is on toolchain-traps' red-once list (4 examples), this name is not. Running alone + 3x base
- 20:16 | F3 | input_pane_socket red: green alone, 3/3 base seed 22915; F3 touches only epic_submit_spec test data, so recorded by name as a first sighting; re-landing
- 20:19 | F3 | landed | 8eaaa62f5
- 20:20 | F3 | landed 8eaaa62f5 (suite green)
- 20:20 | F3 | landed 8eaaa62f5
- 20:20 | T13 | implementer hung 12m in a bare cat on stdin (2nd time this run, despite the brief line); stopped pid 1403642; nudged
- 20:30 | T13 | implemented (260/2 red / 2943 green); stop condition looked fired (spec herdr_resume_spec), cleared: 2 lib sites, spec sites all on the card; verified by grep; review started
- 20:33 | T13 | review APPROVE; nit (bare ChildArgv in watch.rb) applied by main session, rubocop clean, watch_spec 62/0; landing
- 20:39 | T13 | landing hook red: isolation/clone/guard_spec 'a tampered clone's refusal is one sentence...' STUCK 30.1s, STARVED (1% CPU, load 38/16); worker seed 10091; 47389 examples. Box load from the user's screensaver (marbling --root, 380% CPU, began ~20:30). Running alone + 3x base
- 20:41 | T13 | guard_spec: green alone, 3/3 base seed 10091; STARVED first sighting, recorded by name; screensaver gone; re-landing
- 20:44 | T13 | landed | 25d7253ec
- 20:44 | T13 | landed 25d7253ec (suite green)
- 20:44 | T13 | landed 25d7253ec
- 20:44 | T14 | started
- 20:47 | T14 | implemented (3/3 red / 3/3 green; 37 findings at base 42450bbe0, 0 now); review started
- 20:52 | T14 | review APPROVE-WITH-FIXES (alias tripped spec-census lib_reach 57>56; wrong bench/ reason; stale-entry example scanned real tree); all 3 applied by main session, 3/0, spec-census back to 56; landing
- 20:56 | T14 | landed | 5b22bd412
- 20:56 | T14 | landed 5b22bd412 (suite green)
- 20:56 | T14 | landed 5b22bd412
- 20:56 | close-out | integration checks started

### Close-out, 2026-12-28

- Landed: all 16 cards, plus 3 fix cards. F1 activated the locked bootsnap and msgpack in the spec boot after another
  project's `bundle install` put msgpack 1.8.8 on the box. F2 made the shared incremental-fold example draw a list of
  more than 1 record, after it went red in 2 landing hooks. F3 gave the epic-submit spec a review id no hex sha can hold.
- Integration checks at 5b22bd412, on a quiet box:
  - `rake pspec`: 47,392 examples, 0 failures, 11 pending. Each card moved specs and added a few; none removed an
    example except the 2 tautologies its review asked to delete.
  - `bin/zeitwerk-census`: 0 in every tier. `rubocop`: 3,345 files, no offenses. `bin/comment-census --check-tickets`:
    0 unclassified.
  - `spec/lain/cli_boundary_spec.rb` passes; on the base's `lib/` the same check reports 37 reaches. The plan's 2nd-look
    grep matches only `CLI::HumanNotes` and `CLI::HumanReplies` (kept in `CLI` by ruling; the pattern's `CLI::Human`
    has no word boundary) and 1 Lua comment.
  - `bin/hot-path-bench`, 3 records and `--check` after T10 and after T12: every chat-render, journal-turn and bash row
    in. 2 rows fail on the base too and predate this run: `request_guarded_1000000` (about 8.4 ms against 5.49) and
    `wire_ready` (about 71 ms against 17.1). After T12, `journal_chained_small` read 7.45 and 7.53 us against its 7.38
    ceiling; a 6-round interleaved A/B gave base about 7.15 and T12 about 7.35, inside the base's own spread, with
    nothing on `Journal#record`'s path changed. No ceiling was raised.
- Flakes: 2 recorded by name in `docs/devs/toolchain-traps.md` (input pane bind wait, a starved clone guard), and 3
  names retired with F2 and F3.
- Deferred, not cards: the selector's `ephemeral_phrase` counts a `.failed` run as ephemeral; `board_build.rb`'s
  `PlanSpike` has no spec; `Switchboard#initialize`'s default `human:` is unpinned; the plan ladders'
  `NobodyToAsk.new` and `guard_inputs_over`'s `readable:` each survive a mutant in their specs.
- Owed to the user: the manual pass, `lain up`, a line typed in the input pane, Ctrl-C, and `lain epic queue` once.
