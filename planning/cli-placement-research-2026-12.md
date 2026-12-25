# What in lib/lain/cli/ belongs elsewhere: research

| | |
|---|---|
| Date | 2026-12-25, revised the same day after a panel review from another session |
| Git SHA | 66b22870b |
| Branch | main, no worktree |
| Prior research | None on this topic. Companion to `planning/state-machines-research-2026-12.md`, which this report decides the scope of. |

## Executive summary

`lib/lain/cli/` is 196 files and 42,253 lines, and some of it isn't CLI code: the epic run engine, journal discovery, approval rules, and a few process objects the frontend calls.

The test is code outside `cli/` that resolves a `Lain::CLI` constant. That's 34 files, 12 in `bench/` (which drives the CLI on purpose) and 22 elsewhere. A first count of 40 also caught `Lain::Bench::CLI` references, which are false positives.

Recommendation: move from the leaves inward, so that no moved class still depends on `CLI`.

1. Move the leaves first: `IsolationBackend`, `SessionJournals`, `Said`, and the session-header read.
2. Then a small early slice that fixes the worst dependencies: `EpicDriver::Acceptance`, `PlanSubject` and `IssueTests::Unscripted`, which `Epic::Readiness` and `Arm::PlanOnly` reach into.
3. Then the domain parts of the epic verbs, and the driver last, or with them.

What stays in `CLI`:

- `EpicMount`.
- `EpicSubmit.from_options` and its terminal prompt.
- The rendering the verbs return.
- `Wiring` and the Thor classes.

The done test for the whole plan: no file outside `cli/` and `bench/` resolves a `Lain::CLI` constant.

## Context

Much of `CLI` grew while `/manual-qa` rounds ran and checked `lain`. The user's ruling (2026-12-25) is that `CLI` should stay simple: it's mostly boilerplate, and the daily workflow is to launch `lain` and use slash commands and skills. So domain logic in `CLI` is suspect, and the fix is to move it, not to add structure to `CLI`.

Method:

- A read-only subagent counted callers for each `CLI` class.
- I rechecked the counts against code lines only.
- A panel review from another session resolved constants the way Ruby does inside `module Bench`, read the candidates, and measured the cost of moving the specs.

Its findings are folded in here. Those I checked myself are marked as confirmed in the text.

## Findings

### Code outside CLI that depends on it

| Namespace | Files | What they reach into |
|---|---|---|
| `bench/` | 12 | `Backend`, `Human`, `ToolGuard`, and the compaction profiles; expected, since the bench drives the CLI. No bench file names `EpicDriver::Factory`. |
| `frontend/` | 6 | `Signals` (`input_pane.rb:61,126`, `intake.rb:190`), `InputSocket::Codec` (`input_pane.rb:267,557`), `Shutdown::Ingress` (`input_pane.rb:580`), `HumanNotes::Null` (`intake.rb`, `stdin_pump.rb`), and `Epic.unsubmitted_note` (`neovim/planning_view.rb:64`) |
| `tools/` | 3 | `Epic::BY_SLUG` (`epic_show.rb`, `epic_status.rb`), `JournalTee` (`subagent.rb`) |
| `sandbox/` | 2 | `Human` (`policy.rb`, `first_contact.rb`) |
| `herdr/` | 2 | `ChildArgv`, `Up::Panes::CHAT` |
| `epic/` | 1 | `EpicDriver::Acceptance` and `PlanSubject` (`readiness.rb:26-34`) |
| `remote/` | 1 | `EpicQueue`, `SessionJournals` (`agenda.rb:201,210,287,322`) |
| `session_record/` | 1 | `CompactionProfile::FLAGS` and `RunProfile::HEADER_FIELDS` (`sections.rb:17,53`) |
| `daemon/`, `config/`, `isolation/`, `approval/`, `mode/`, `arm/`, `consolidation.rb` | 1 each | `daemon/launch.rb`, `config/keys.rb`, `JournalTee.landed` (`approval/parked/policy_switch.rb`, `mode/switch.rb`), `EpicDriver::PlanSubject` (`arm/plan_only.rb`), `ToolGuard.detached` (`consolidation.rb`) |

### What belongs elsewhere

1. **The epic run engine.**
   - What it is: `CLI::EpicDriver::*`, 8 files and 3,749 lines.
   - It touches no Thor or argv, but it isn't free of `CLI` either. `factory.rb` takes `Wiring::ToolsetBuild`, and reads `SessionJournals` (`:243,746,751`), `IsolationBackend` (`:720`) and `EpicSubmit` (`:739`). So the driver moves last, after those leaves.
   - Destination: `Lain::Epic::Driver`.
   - The early slice of `Acceptance`, `PlanSubject` and `IssueTests::Unscripted` can move first. That fixes `Epic::Readiness` and `Arm::PlanOnly` on its own.
2. **The domain parts of the epic verbs.**
   - The files: `epic.rb` (1,010 lines), `epic_submit.rb` (1,357), `epic_queue.rb` (605), `epic_finish.rb` (328), `epic_mount.rb` (399), `epic_land.rb` (191).
   - Some of each is CLI code and stays:
     - `EpicSubmit` tests `tty?` and prompts (`:93`), builds `Backend.headless` and a `RunProfile` in `from_options` (`:801-804`), and uses `ToolGuard.detached` (`:927`).
     - `EpicMount` reads `options[:epic]` and builds chat tools (`:185`), which is wiring.
   - What moves is each verb's domain step, under its own name:

     | Today | Proposed name | Alternatives |
     |---|---|---|
     | `CLI::Epic` | `Epic::Desk` | `Workbench`, `Verbs` |
     | `EpicQueue` | `Epic::SignoffDesk` | `SignoffReview` |
     | `EpicSubmit` | `Epic::Submitter` | `StageSubmit` |
     | `EpicLand` | `Epic::IssueLanding` | `Land` |

     Each sits beside `Epic::Submission`, `SignoffQueue` and `Epic::Review`.
   - The verbs return rendered strings. The rendering stays in `CLI`, and each moved class answers values.
   - The Thor `desc` lines are in `exe/lain:59-130`, not in `cli/`.
3. **Journal discovery.**
   - What it is: `SessionJournals`, 451 lines. It's built at 14 sites in `cli/` plus 1 in `remote/agenda.rb`.
   - Destination: `Lain::Journal`.
   - `.of` already returns a new object each time. The instance caches its walk, and `epic.rb:820` memoizes it on purpose. So the "build it fresh" comments describe the real rule, and a "constructor that never caches" would change nothing.
   - If the rule should be simpler, the shape to consider is a query that answers a frozen snapshot.
4. **The objects `frontend/` reaches into.**
   - What they are: `Signals`, `InputSocket::Codec`, `HumanNotes`' Null, and `Shutdown::Ingress`.
   - Move those 4 into `Lain::Frontend`, extracting `Ingress` from `Shutdown`.
   - `Shutdown` itself coordinates the process and is only reached through its `Ingress`, so it stays outside `Frontend`.
   - `PromptBreaker` appears in `frontend/` only in comments, so it stays.
5. **Approval rules, and the analysis of which code a shell command writes.**
   - What they are: `Switchboard`'s rule classes (`DeniesOnly < Approval::Rule` at `switchboard.rb:1037`, `Unconfinable`, `RunLaterHold`, `WrittenInLease`, `WrittenHold`, `ReadingThrough`, `Unattended`), and `ToolGuard`'s `WrittenCode` (`tool_guard.rb:387-672`) and `WrittenRuns` (`:677-824`).
   - Destination: `Lain::Approval`.
   - `ToolGuard` and `Switchboard` reference each other, so their rules move together.
6. **The middleware stack's owner.**
   - `Wiring::ToolsetBuild` builds the `Toolset`. `ToolGuard` builds the middleware stack, and it's already that stack's 1 owner. `Improve`, `Consolidation`, `EpicSubmit` and the bench harness use `ToolGuard.detached`, and `bench/hot_paths.rb` uses the stack as a consumer.
   - So the change is to move `ToolGuard` out of `CLI` to `Approval`, and `Wiring::BaseTools`, which builds the toolset for `ToolsetBuild` and `bench/harness.rb:28`, beside `Lain::Toolset`. It isn't a matter of collapsing 3 builders.
7. **Profile values that `session_record/` reads.**
   - What they are: `CompactionProfile::FLAGS` and `RunProfile::HEADER_FIELDS`, read by `session_record/sections.rb:17,53`.
   - Destination: `SessionRecord::Sections`, or `Compaction` and `Context`.
   - Most of the rest of `Backend` (`WindowBook`, `Endpoint`, `Ceiling`, `Summarizer`, `Tier`, `NumCtx`) is reached only by the bench, so it can stay.
   - The `Arms` mentions in `approval/` are comments.

### Copies and redundancy

- **The session header is read in 5 places, each with different defaults:** `resume.rb:98`, `sessions/forks.rb:46`, `command/implement_epic.rb:63`, `resume/selector.rb:137` and `resume/chain_walk.rb:41`, with a variant at `grader/tool_steering.rb:123`. `Resume.header(path)` already exists. Move it to `SessionRecord.header_of(path)` (not `.header`, which is the writer), answer nil when there's no header, and use it in all 6 places.
- **The session selectors stay apart.** `session_file.rb:15-22` says the difference is intended: a report must not match a prefix, and `resume/selector.rb` does. The only thing to share is the filter for durable session names, for example `Paths.durable_session_names(dir)`.
- **`ImproveSchedule < GcSchedule`** (`improve_schedule.rb:15`) overrides 6 instance methods plus `self.for`. One daily-job object that takes its argv and a predicate would replace the inheritance. This isn't confirmed.
- **The `Grants` formatters.** The slash command calls `CLI::Grants.listing` and `.revoking` (`command/grants.rb:17-21`), which are formatters on a Thor class. Destination: `Sandbox::Grants::Listing`, with `Command::Grants` or methods on the store as alternatives.
- **Thin presentation wrappers:** `Survey`, `Review`, `Friction`, `Usage` and `JournalVerify`. They stay as string formatters, but nothing more.
- **No class was proven dead.** That rests on spec callers, so a class whose only caller is a spec would still count as live.

### Dropped from the first draft

- **Moving `EpicQueue`'s torn-line rule into `SignoffQueue`.** `SignoffQueue.from_journal` receives parsed entries and never sees a torn line. The rule already has an owner, `SessionJournals`' default `damage: Refuse`, and `epic_queue.rb:24-35` is only a comment about it.
- **Merging the session selectors.** Their difference is intended (see above).
- **"The tool stack is built in 3 places."** It has 1 owner already (item 6).

## Every inbound reference, with what happens to it

| Reached from outside `cli/` | Disposition |
|---|---|
| `EpicDriver::Acceptance`, `PlanSubject`, `IssueTests::Unscripted` | move first, as the early slice |
| `EpicDriver::*` (the rest) | move last, to `Epic::Driver` |
| `Epic`, `EpicQueue` (their domain steps) | move, as `Epic::Desk` and `Epic::SignoffDesk` |
| `SessionJournals`, `IsolationBackend`, `Said` | move first, as leaves |
| `Signals`, `InputSocket::Codec`, `HumanNotes::Null`, `Shutdown::Ingress` | move to `Frontend` |
| `Human` (from `sandbox/`) | move to `Sandbox` or `Approval` |
| `JournalTee.landed` (from `approval/`, `mode/`, `tools/`) | move the `landed` value to `Journal` |
| `ToolGuard.detached` | move to `Approval` with `Switchboard`'s rules |
| `Wiring::BaseTools` (from `bench/harness.rb:28`) | move beside `Lain::Toolset`, for example `Toolset::Base`; it builds the toolset, so it isn't an approval concern |
| `CompactionProfile::FLAGS`, `RunProfile::HEADER_FIELDS` | move to `SessionRecord::Sections` |
| `ChildArgv`, `Up::Panes::CHAT` (from `herdr/`) | move the constant, or keep the argv builder in `CLI` and pass it in |
| `daemon/launch.rb`, `config/keys.rb` references | not yet read; must get a disposition before the plan is cut |
| `GoalDriver`, `HumanReplies`, `Conductor`, `Chronicle`, `Resume`, `Backend` | stay in `CLI`; nothing outside `cli/` and `bench/` resolves them in code |

## Costs and hazards of the moves

- **Specs.** 21 mirrored spec files, 16,999 lines, move with their subjects. Epic is 16 of those files and 15,246 of those lines. In all, 91 spec files name a constant that moves.
- **Configuration keyed by path also changes:**
  - `spec/support/slow_files.rb:28`
  - `bin/runtime-census:43`
  - `.rubocop.yml:439-440`
  - `crates/lain-daemon/src/supervisor.rs:28`
- **Bare `Epic.new` changes meaning.** These sites call `Epic.new` without a namespace, which means `CLI::Epic` today and would mean the `Lain::Epic` module after the move:
  - `factory.rb:730`
  - `epic_finish.rb:107`
  - `epic_land.rb:36`
  - `epic_mount.rb:124,187`
  - `epic_queue.rb:188`
  - `epic_submit.rb:765`

  The code would boot clean and fail when called, so `bin/zeitwerk-census` won't show it. It needs its own named edit and its own grep. The failure is inferred, not reproduced.
- **Run `bin/zeitwerk-census` after each move** anyway, for the cycles it can show.

## Options

1. **Move from the leaves inward (recommended).**
   - Leaves first, then the early slice, then the domain steps, with the driver last.
   - Each move is a rename, the reference updates, the spec move and the path-keyed configuration, with the census run after each.
   - Cost: about 17,000 spec lines touched and 3,749 lines of driver moved, plus the smaller moves. Behaviour doesn't change.
2. **Move the epic code in 1 step.** This leaves `Lain::Epic` depending on `CLI` through the driver's inputs, which is the defect the move exists to remove.
3. **Remove the copies only.** Cheap, and it leaves the dependency inversions in place.
4. **Do nothing.** `Epic::Readiness`, the phone relay and `frontend/` keep depending on `CLI`.

There's no library option: this is a question of where code lives.

## Recommendation

Option 1, after the spec-suite clean-up plan closes, because every move also moves a spec. The order:

1. `SessionRecord.header_of(path)`: move `Resume.header` there, answer nil, and use it in the 6 places. The name `SessionRecord.header` is taken: it's the header writer (`session_record.rb:90`), called by `session_record/scribe.rb:160`.
2. The leaves: `SessionJournals` to `Journal`, plus `IsolationBackend` and `Said`.
3. The early slice: `Acceptance`, `PlanSubject` and `IssueTests::Unscripted`.
4. The 4 frontend objects, extracting `Shutdown::Ingress`.
5. `Human`, `JournalTee.landed` and the profile constants.
6. `ToolGuard` and `Switchboard`'s rules, together, to `Approval`, and `Wiring::BaseTools` beside `Lain::Toolset`.
7. The epic verbs' domain steps, under their new names, with the bare `Epic.new` edit.
8. `EpicDriver`, last.
9. `Grants::Listing`, and the shared durable-names filter.

The `EarlierAttempts` bug is fixed in its own card, independent of these moves, while the class is still in `CLI` (see the companion report).

How sure I am:

- High on the dependency map. The reviewer resolved it the way Ruby does, and I checked the false positives and the frontend references.
- High on the epic moves' order, which follows the driver's inputs.
- Moderate on the `ImproveSchedule` merge, which wasn't traced.

## Open questions

Answered on 2026-12-25:

1. **Should `Backend`, `Switchboard` and `HumanReplies` move too?** No. They stay in `CLI`; only `Switchboard`'s rules move, with `ToolGuard`.
2. **Should the bench keep building a whole `CLI::Wiring`?** Yes. The bench times the real CLI path, and the done test exempts `bench/`.

Still open:

1. **What do the `daemon/launch.rb` and `config/keys.rb` references reach?** Read during planning.

## Sources

- **Tools:** `bin/zeitwerk-census`. The subagent's caller counts, which include comment mentions, are at `/home/tara/tmp/lain/claude-1000/s/043649546737/scratchpad/callers.txt`. The reviewer's probe scripts are at `/home/tara/tmp/lain/claude-1000/s/415855922265/scratchpad/` (`clireview-*`).
- **Files:** `lib/lain/cli/**`, `exe/lain`, `lib/lain/epic/readiness.rb`, `lib/lain/remote/agenda.rb`, `lib/lain/frontend/{input_pane,intake,stdin_pump}.rb`, `lib/lain/sandbox/{policy,first_contact}.rb`, `lib/lain/tools/{epic_show,epic_status,subagent}.rb`, `lib/lain/session_record/sections.rb`, `lib/lain/consolidation.rb`, `lib/lain/arm/plan_only.rb`, `lib/lain/bench/**`.
