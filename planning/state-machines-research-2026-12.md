# State machines in lib/: research

| | |
|---|---|
| Date | 2026-12-25, revised twice the same day: after a panel critique, then after 6 follow-up investigations and a library survey |
| Git SHA | dd8fecb9b at the start, 66b22870b at the revision (another session was committing on main) |
| Branch | main, no worktree |
| Prior research | Included: `planning/human-in-the-loop-review-research-2026-08.md`, which mentions a state machine only for its unified-diff parser and has no bearing here. No other report covers the topic. mempalace "state machine state_machines gem lifecycle" (wing lain) returned only `docs/devs/agent-state-machine.md`. |
| Companion | `planning/cli-placement-research-2026-12.md`: what in `lib/lain/cli/` belongs elsewhere. It decides which lifecycles this report may touch. |

## Executive summary

Let a library declare each lifecycle, run it as a frozen table, and make its side effects values.

- **The declaration:** an open-source library, as the user prefers. No Ruby library tested does a pure, Ractor-shareable move over a frozen record at run time, so the library declares and a frozen table runs:
  - **`workflow` 3.1.1.** Its standalone `Workflow::Specification` is plain data, takes effects as `meta` on each event, and can be made Ractor-shareable as it is. It's the only library that met all 4 runtime requirements.
  - **`state_machines`, already a dependency.** Its public introspection can be turned into the frozen table at load time. Effects then sit in a separate Hash checked against it, because its DSL silently reads an `effects:` option as 2 more states.
- **The step:** a small pure `move(record, event)` answers `[record.with(...), effects]`, or raises `IllegalMove`. The record never holds a hook, a listener or a wrapper.
- **The shell:** the object that holds the state carries out the effects through a handler, and each effect's result is journaled.
- **Replay:** a fold reads the journaled results as events, so it reaches the same record and never carries out an effect a 2nd time.
- **Side-effect order:** each move lists its own before and after effects.

`workflow` declares: the user accepted a 2nd gem on 2026-12-25. `state_machines` stays on `Agent`, which may move onto `workflow` later so that 1 gem remains.

The first use is the spawn lifecycle:

- The spawn table is derived from the marks the code actually writes, and replaying the existing journals through it is the acceptance test. `Supervisor#farewell`'s reap stays a rule about a supervisor row, not an effect of the actor's `stop`.
- Each reader's words become a declared map onto the spawn table, checked by 1 law.

A functor-like route was explored and not taken, by the user's call on 2026-12-25: a transformer that takes a machine plus middleware and returns a new machine. It's recorded under "Explored, not taken".

Two panel critiques and the follow-up research cut the plan down. What survives as work to do now:

- **3 defects:**
  - `EarlierAttempts` treats an actor's `paused` and `settled` marks as the end of the run.
  - `PriceTierGuard`'s verdict memo is shared across bench lanes, so 1 lane can send an over-tier request without its own `price_tier_crossed` record.
  - The subagent iteration count is kept twice, and the 2 counts disagree through a resume and on a 2nd ask.
- **2 deletions:**
  - `CacheColdConfirmed`, a record nothing reads, whose fact every compaction decision already journals.
  - `Effect::ModelCall`, which nothing builds.
- **3 hardening items:**
  - `CLI::Wiring`'s owed guard.
  - `Chronicle`'s eager spool, which replaces 8 `@spool&.` checks.
  - A guard on `Chores::Queue#finish`, which can't misfire today.

Whether to build the lifecycle tables now, or only when the sandbox or `TODOS.md` card that needs one arrives, was the user's call, and the answer is now (answered question 13). No defect open today needs them.

## Context

The question was where `lib/` would gain from describing a lifecycle as a state machine, and whether any hidden state machines are built on ActiveModel. It grew during the research to cover these 6 things, each added by the user:

- ROADMAP work that will grow new lifecycles.
- How lifecycles report their changes.
- Decoupling a machine from frozen `Data` records, or inverting it when the frozen records and Ractors make a machine costly.
- Ruby 4.1.
- Injected collaborators that behave like state machines.
- A functor-like transformer from a machine plus middleware to a new machine (explored, not taken), `Effect`, and the algebra the codebase already holds its abstractions to.

Today 1 class declares a machine: `Agent`, through `Agent::LoopMachine` (`lib/lain/agent/loop_machine.rb`) on `state_machines` 0.301.2 (`Gemfile.lock:275`, `lain.gemspec:114`). `Arm::DualLedger::Planner` reuses that machine (`lib/lain/arm/dual_ledger.rb:235`). The declaration generates `docs/devs/agent-state-machine.md`, and a spec fails when the 2 drift.

`CLI::Switchboard` uses state objects (`@state = @home` or a `Held`, `lib/lain/cli/switchboard.rb:952`), and so does `CLI::Backend::EgressHold` (`Unbound`, `Headless` and `Bound(queue)`). That's the plain-Ruby form of the same idea.

Every other lifecycle is written by hand: symbol instance variables, groups of booleans, nil meaning "not yet", or a fold over journal records where the last record wins.

### Rulings that bound this report

- **Prefer an open-source state machine library over reimplementing one** (2026-12-25), unless none fits. A hand-written table has to be justified against the libraries. A 2nd gem is acceptable, so `workflow` declares.
- **Replay raises on an illegal move** (2026-12-25). It shouldn't happen, except when a newer version replays records an older one wrote. Paired with the "rewrite, not refuse" ruling, that means a version that changes a lifecycle's table ships a one-shot rewrite of old sessions.
- **The Rust daemon doesn't persist its runs,** for now (2026-12-25).
- **`CLI` stays simple** (2026-12-25). Most of `CLI` is boilerplate, and the user's workflow is to launch `lain` and use slash commands and skills.
  - A finding under `lib/lain/cli/` gets the smallest fix that removes the bug: a collaborator passed to the constructor, a deletion, or a guard.
  - Code that lives in `CLI` but isn't CLI code (see the companion report) is judged where it belongs, once it moves.
- **Frozen `Data` stays frozen.** Where a machine would complicate performance or the Ractor model, invert it, the way an iteratee inverts an iterator.
- **Injection over builders, delete replaced code, fail loudly.**
- **Old sessions are disposable.** A record-shape change over live sessions ships a one-shot rewrite.
- **No wall-clock thresholds in specs.** Speed is checked in `bin/hot-path-bench`.

### ActiveModel

Nothing uses ActiveModel, validations or callbacks as a state machine. `lib/` has no `ActiveSupport::Callbacks`, no `define_callbacks` or `run_callbacks`, no `ActiveModel::Dirty`, no validation callbacks, and no `*_changed?`, `*_was` or `previous_changes`. Only 3 files include ActiveModel. `Declarative::Carrier` and `Tool::Input` are the 2 bases, and both validate and then freeze.

The near-miss is narrower. In 4 contracts, an `inclusion:` validator stands where a rule about legal moves belongs. It checks the shape of a move, never its legality:

- `Epic::Contracts::IssueTransition` (`lib/lain/epic/contracts.rb:18`) checks `from_status` and `to_status` each against `STORED_STATUSES` (`lib/lain/epic.rb:34`). `abandoned -> in_flight` passes.
- `Epic::Contracts::StageTransition` checks `event` against `STAGE_EVENTS`. It never checks that `completed` follows `started`.
- `Telemetry::ModeSwitch` (`lib/lain/telemetry/mode_switch.rb:22`) checks only that its from and to pairs are present and well named.
- `ChangesetClosed.closed_by` and `ReviewVerdict.verdict` (`lib/lain/review.rb:76,81`) check membership only.

That's not misuse. Shape belongs to the contract, and legality belongs to the writer that knows the current state (see "Epic issues and stages").

Two hand-written lifecycles sit beside ActiveModel without using it:

- **`Plan::Step#status`.** `STATUSES = %w[pending active done failed]` (`lib/lain/plan/step.rb:6`). `with_status` takes any value, `Document#advance` (`plan/document.rb:89`) has no caller in `lib/`, and nothing writes `active`. `Plan::Runner` is run only by the bench (`lib/lain/bench/plan_sweep/driver.rb:123`).
- **`TodoWrite`'s list.** `Session#write_todos` (`session.rb:500`) counts each rise in the completed count, so a list that goes from completed back to pending and then completes again is counted twice.

## Findings

### The spawn lifecycle

A spawn's life is written by 2 owners and read by 5 readers. `Tools::Subagent::Actor` and the one-shot path in `Tools::Subagent::Lineage` write it. These read it:

| Reader | Through | Ends a spawn on |
|---|---|---|
| `StatusFeed::Fleet` (`status_feed/fleet.rb:115`) | `StatusFeed::SpawnLifecycle` | `terminal?`: stopped or failed |
| `Journal::Projection::Lineage` (`journal/projection/lineage.rb:41`) | `SpawnLifecycle` | `terminal? \|\| finished?` |
| `Journal::Projection::AgentStates` (`journal/projection/agent_states.rb:209`) | `SpawnLifecycle` | `terminal? \|\| finished?` |
| `CLI::Watch#lifecycle_of` (`cli/watch.rb:391-395`) | the raw mark | rewrites an answered `stopped` to `done` |
| `CLI::EpicDriver::IssueActor::EarlierAttempts#ended?` (`cli/epic_driver/issue_actor.rb:472-477`) | the raw mark | **any** `lifecycle` key |

`AgentStates::ORDER` (`lib/lain/agent_states.rb:11`) is the HUD's ranking by urgency, which covers the main agent too. It isn't a spawn vocabulary, and the first draft was wrong to count it as one.

What's checked against the code:

- **The `EarlierAttempts` reader is a real bug.**
  - An actor writes its `paused` and `settled` marks as lineage `:message`s whose causal parents start with the spawn digest (`actor.rb:100,248,276,299-301`). A one-shot writes paused notes too. So `ended?` takes the latest pause note as the end of the attempt.
  - `where_it_stopped` (`issue_actor.rb:453-463`) then never reaches its own pause logic, and `stop` (`:511-520`) words a paused orchestrator as "run ended (paused): ..." instead of "waiting out a usage limit until ...".
  - The cost is a wrong briefing for the next attempt (`EarlierAttempts` "only briefs").
  - **The fix has to wrap the record.** `EarlierAttempts` reads raw Hashes, and `SpawnLifecycle#read_body` answers nil for a Hash (`status_feed/spawn_lifecycle.rb:107-113`). So a bare `terminal?` call would always be false, and stopped and failed messages would stop counting too. Wrap the body the way `cli/watch.rb:393` does: `SpawnLifecycle.new(Body.new(body(record))).terminal?`.
  - **What changes for a settled actor:** one that was never stopped now falls through to `NO_STOP`, so its briefing says the run didn't stop. That's the truth for an actor waiting to be told again, and it needs a spec.
- **The `finished?` branch is dead code kept for old records.** `Lineage#message` (`tools/subagent/lineage.rb:112-117`) is the only writer of `"result"`, and it always writes `STOPPED` beside it. The 3 largest real journals (8,991, 2,842 and 2,034 records) hold no `"result"` without a `"lifecycle"`. Old sessions are disposable, so `|| lifecycle.finished?` and `SpawnLifecycle::UNMARKED` can be deleted.
- **`farewell`'s order is real, a spec pins it, and the reap is a rule about a supervisor row.** `Supervisor#farewell` (`supervisor.rb:273-277`) reaps only a crashed row: `reap if reapable?`, and `reapable?` needs `failed?` (`:320-324`). Then it stops and releases. The reap comes first because a stopped actor no longer reads `:failed`. `spec/lain/supervisor_spec.rb:1218` ("reads the crashed row's state BEFORE the farewell that would hide it") fails if the 2 lines swap. The first draft said no spec pins it, and that was wrong. Because the reap belongs to a failed row and not to a spawn's `stop`, it doesn't go in the spawn table.
- **A failed spawn must not later read as stopped.**
  - The actor enforces this with an `UNTOLD` sentinel and `@farewell ||=` (`actor.rb:146,195`).
  - `Fleet::Member#ended` would accept a stop after a fail, but no writer sends one.
  - `Stops.from_journal` (`tools/subagent/stops.rb:44`) ignores order, which can't matter, because a resume names a spawn that already exists. The first draft overstated this risk.
- **Actor and one-shot write different marks for the same event.** A one-shot that answers writes `stopped` with a result (`lineage.rb:115`), and an actor that answers writes `settled` (`actor.rb:248`). `watch.rb` turns the one-shot's answered `stopped` into `done`. So the one-shot isn't the actor's machine minus `told`. It has its own edges, which the table names by path.

**What the journals actually hold.** A throwaway fold over the 12 session journals on this box (`sm_mark_pairs.rb`) found 354 spawns, all one-shots:

- 327 went `launched -> stopped` with a result.
- 26 went `launched -> failed`.
- 1 has no ending.

No actor marks appear, so the actor's moves below come from reading the code, and the acceptance test needs journals from actor runs (epic issue orchestrators).

From the code, the marks the writers can produce are:

- **Both paths:** `launched` on the spawn record.
- **One-shot:**
  - `stopped` with a result, when it answers (`lineage.rb:112-117`).
  - `stopped` or `failed` without one, when it ends some other way (`lineage.rb:270-273`).
  - `paused` notes (`lineage.rb:327`).
- **Actor:**
  - `settled` when it answers (`actor.rb:248`).
  - `paused`, written again when the reset time moves (`told_paused`, `actor.rb:270-277`).
  - `failed` (`actor.rb:251,284`).
  - `stopped` on its farewell (`actor.rb:195`).
- **Nothing journals a `working`, `begin` or `resume` event.** A resumed spawn reads `paused`, then `settled` or `stopped`.
- **`told` never starts a turn.** The actor waits on `@park` (`actor.rb:223`), and nothing signals it. So `settled -> working` doesn't exist today.

```mermaid
stateDiagram-v2
  [*] --> launched
  launched --> settled : actor answered
  launched --> stopped : one-shot answered (with result), or stopped
  launched --> paused : usage limit
  launched --> failed : raised
  paused --> paused : reset time moved
  paused --> settled : actor answered after resume
  paused --> stopped : answered or stopped after resume
  paused --> failed : probes exhausted or raised
  settled --> stopped : farewell
  stopped --> [*]
  failed --> [*]
```

This is a proposal derived from the writers, with no edge out of `failed` or `stopped`. The plan must spell out the map from record to event, and replay every journal it can find through the table before it lands. A table that disagrees with a single real record raises on a normal run, because replay raises.

### Epic issues and stages

- **Issues.** `Epic::Progress#overlaid` (`lib/lain/epic/progress.rb:138`) reads only `to_status`, on purpose: `IssueTransition`'s own comment (`epic/issue_transition.rb:5-12`) says `from_status` is kept so "a later audit [can] notice two writers disagreeing". The writers already check the current state before they write:
  - `InFlight` checks `status == PENDING` (`epic/in_flight.rb:44`).
  - `QaGate` passes `checkpoint.status`.
  - `Forge::LocalLanding#settled_at` writes `from: IN_FLIGHT` only when `in_flight?(issue_id)` (`forge/local_landing.rb:230-232`). The critique said this one doesn't check, and it was wrong.

  So legality belongs at the writers, which already hold it, and the fold should stay as it is. The one gap left is that no single table names the legal moves the 3 writers each check by hand. `lib/lain/bench/epic_metrics.rb:55` reads `from_status == DONE`, which a disagreeing writer would mislead.
- **Stages.** The only writer, `Epic::Advance` (`epic/advance.rb:83`), writes `completed(stage)` and then `started(stage.next)`. The fold (`progress.rb:89`) takes the stage that started last. Only a journal edited by hand is at risk.

### Long-lived objects

**Real defects, outside `CLI`:**

1. **`Compaction::Cold`** (`lib/lain/compaction/cold.rb:68-110`).
   - `idle!` sets `@pending` without checking `@cold`, so a cache that's already cold is confirmed again.
   - Old trial journals hold 137 `cache_cold_confirmed` records against 264 `turn_usage`, 161 against 640, and 95 against 170. All 3 predate b32b2e68d (2026-11-19), which made ollama journal cache reads, so the rate today is unmeasured.
   - Nothing in `lib/`, `exe/` or `bin/` reads the record. It was added "so later analysis can attribute compaction decisions to it" (e39cf495a), and no program does that analysis. Idle compaction reads the in-memory `Cold#cold?`, not the record (`compaction/source.rb:767`).
   - Every `compaction_decision` already journals `cold:` (`source.rb:853`). Only 2 manual QA scenarios use the record, as a check (`planning/qa/scenarios/session-and-window.md:383`, `rails-blog.md:390`).
   - So delete it, with `Cold`'s `journal:` and `REASONS`, and point the 2 scenarios at `compaction_decision.cold`. Journaling only the change from warm to cold would keep a record nobody reads.
2. **`Agent::SnapshotSlot`** (`lib/lain/agent/snapshot_slot.rb:113-199`).
   - `@armed`, `@primed` and `@degraded` are unset until the first `arm`, and `write` clears only `@armed`.
   - `Unbound#rebind` doing nothing is deliberate and documented ("a flip moves nothing").
   - The slot sits under the spec-suite clean-up session's off-limits paths for now.
3. **`Frontend::Neovim::RpcThread`** (`rpc_thread.rb:1136-1260`). The 4 combinations of `@stopped` and `@announced` are decoded by hand, and calling `start` twice spawns a 2nd thread.
4. **`Middleware::WrapUp`** (`middleware/wrap_up.rb:30-66`).
   - `@warned` and `@closed` are 2 booleans for 3 states (quiet, warned, closed), reset by hand at iteration 0.
   - It's 1 of only 2 middleware that don't `freeze` in their constructor. `Inline` is the other.

**Smaller than the first draft said:**

- **`Approval::Parked::Pending`** (`approval/parked/queue.rb:280-410`). Deciding is a correct first-answer-wins latch. `Verdict.coerce` admits only the 3 verdict classes, so the `DECISIONS.fetch` raise the draft worried about needs a subclass. Its 8 instance variables, set only after a decision, would read better as 1 frozen decision object. That's a tidy-up, not a bug.
- **`Tools::Subagent::NO_ISOLATION`** (`subagent.rb:1343-1351`). It's a shared `Leases` holding state, and its comment gives the reason (seam equality, and `Isolation::Null` ignores ids). Only specs and the bench reach it, and nothing reads it from a Ractor.

**In `CLI`: the smallest fixes, under the ruling:**

| Object | Finding | Smallest fix |
|---|---|---|
| `CLI::Shutdown` (`cli/shutdown.rb:38`) | `@deadline` cleared by hand in 4 handlers; `on_transition:` unwired. Its comment at `:20` says `actors:` is unwired too, which is stale: `cli/conductor.rb:610` passes `@supervisor.drain(within: @grace)` | delete only `on_transition:`, fix the stale comment, and clear `@deadline` in `enter` |
| `CLI::Wiring` (`cli/wiring.rb:360-380`) | a 2nd `wire_agent` silently retargets the thunks; the guard is owed | `raise unless @agent.nil?`, with a method extracted so it passes `Metrics/AbcSize` |
| `CLI::Chronicle` (`cli/chronicle.rb:384-402`) | `instrumentation` copies the listener at the moment it's read; 1 of 8 readers (`wiring.rb:667`) uses it | pass `views:` and `transition_listener:` to the constructor, which removes `wrap_tee` and `listen` (see "Smaller findings from the follow-up") |
| `CLI::InputSocket` | `start` before `bind` reaches `nil.accept` | a guard |
| `CLI::HumanReplies` | `bind_review_editor` must come before `bind_changeset_review` | constructor injection, where the cycle allows |
| `CLI::Conductor`, `FleetWindows::Pump`, `GoalDriver::Run` | readable as they are | leave |

The companion report finds that `Shutdown`, `Signals`, `HumanNotes` and `InputSocket::Codec` are frontend code that `frontend/` calls. If `Shutdown` moves out of `CLI`, its 4 states (`running`, `grace`, `draining`, `closed`, plus `@retired`) become a fair candidate for a table. Until then, it gets the smallest fix.

**Leave as they are.** 3 groups:

- **1-way latches:** `@closed` in `Journal`, `Approval::Judge`, `Review::Session`, `Supervisor::Restart`, `Exec::Sandboxed` and `WrapUp`'s caller, plus `Sensitivity::MaskedSink`, `TTY::History` and `Herdr::Reporter`.
- **Already clean:** `Switchboard`, `EgressHold`, the streaming stall clock, `Tool::Spill::Pending`, and `Tripwire::Stops`. `Stops` is an exemplar: its tripped set only grows and `@all` is a latch, so it's a join semilattice (`tripwire/stops.rb:39-66`).
- **Correct replay rules already:** the sign-off ledger in `epic/signoff.rb`, `Epic::Review::Replay`, `Bench::Session::ChainFold`, and `Sandbox::Grants` (live, or revoked for good).

### Replayed state: 2 policies

The review replay ignores a bad record and never raises (`lib/lain/review/session/replay.rb:155`). `Epic::Progress` raises on an unknown issue id. Akka's data-integrity catalogue checks "every state transition on the entity is one of the explicitly allowed edges" at command time, and separately requires that replaying the log reproduces the state. Protean turns invariant checks off during replay. Both sources refuse an illegal move when it's written.

The user ruled on 2026-12-25 that a lifecycle replay **raises** on an illegal move, as `Epic::Progress` does today. Each illegal move is refused when it's written, so on replay one can only come from a journal written by another version, or edited by hand. Raising makes that loud, and the "rewrite, not refuse" ruling says what to do about it: a version that changes a lifecycle's table ships a one-shot rewrite, so live sessions never meet the raise.

What this leaves for the plan:

- **The raise names its record,** so the rewrite knows what to fix: the subject, the state, the event and the record's position.
- **The review replay keeps its own rule.** It isn't a lifecycle table, and its comment gives a reason specific to it: a refusal partway through would leave a review round that can never be rebuilt.

### Instrumentation

| Lifecycle | How a change is reported | Kept after exit? | Who reads it |
|---|---|---|---|
| `Agent` | `before_transition` calls `TransitionListener#on_transition(from:, to:, event:)` | no | `StatusFeed` (HUD), through 1 slot (`cli/live_views.rb:138`) |
| `DualLedger::Planner` | the same hook, sent to a journaled `LedgerTransition` | yes | `Compare` (bench) |
| spawn | a `lifecycle` mark on a lineage `:message` | yes | the 5 readers above |
| `Supervisor` rows | `WorkerReaped` records | yes | reports |
| epic issue and stage | `IssueTransition`, `StageTransition` through `Epic::Scribe` | yes | `Epic::Progress` |
| parked approval | `Telemetry::Park`, then decision records | yes | approval reports, the HUD |
| grants | `grants.ndjson` | yes | `Sandbox::Grants::Live` |
| chores | the checkbox mark in `TODOS.md` | yes, in the file | `Chores::Queue` |
| mode | `Telemetry::ModeSwitch` | yes | the HUD, reports |
| cold cache | `CacheColdConfirmed` | yes | nobody |
| snapshot slot, RPC thread, `WrapUp`, sockets | nothing | no | nobody |

What the table shows:

1. **Only `Agent` has a change hook in production, and it feeds the HUD alone.** `TransitionListener` says it exists "so the Journal can subscribe", and nothing does. The first draft proposed a fan-out listener. The critique found that it has 1 subscriber, and the user ruled on 2026-12-25 that the journal will not become the 2nd, and that it wouldn't lift `Bench::Harness::Confinement`'s refusal, which refuses the whole `instrumentation:` (`confinement.rb:79-83`). It's dropped.
2. **5 record shapes say "X moved from A to B":** `IssueTransition`, `StageTransition`, `LedgerTransition`, `ModeSwitch`, and a mark riding on a message.
3. **In the inverted design, reporting is the effect stream itself.** A move answers its effects, and journaling the move is 1 of them. Instrumentation stops being a listener interface. Instead, the shell maps over its effect stream (see "Effects").

### Readers held to the table by a law

The spawn has 5 readers with their own words. Each reader's vocabulary can be written down as a map from the spawn's states to the reader's, for example the HUD's `launched` to `working`, `settled` to `idle`, `paused` to `blocked`.

A law that only compares a hand-written map with a hand-declared machine can't catch a drifting reader, because it never runs the reader. The first spike derived the HUD machine from the spawn table, so it held by construction. The law that does work runs the real code:

- For every path through the table, build the records that path journals.
- Feed them to each real reader (`Fleet`, `Lineage`, `AgentStates`, `Watch`, `EarlierAttempts`).
- Check that each reader's answer is the map applied to the table's state.

Without that, a shared `terminal?` call on 1 wrapped body is enough, and the map is just documentation.

Splitting a state the other way (`stopped` into `answered` and `killed`) would be the same law in reverse. But adding an `answered` mark changes content-addressed bodies, so digests cascade through every later event. Its cost has to be measured before it's proposed, and this report drops it.

### Effects

`Effect` is the codebase's model of a side effect as a value: `Effect::ToolCall` is frozen and shareable when built (`lib/lain/effect.rb:34-45`), and an `Effect::Handler` (`Live`, `Mock`) carries it out behind a `Middleware::Stack`. It's used less than it could be:

- **Only tool calls are real effects.** `Effect::Approval` is a marker that wraps a `ToolCall`. `Effect::Handler#tool_call` raises `UnhandledEffect` on anything else (`effect/handler.rb`).
- **`Effect::ModelCall` is dead.** Nothing in `lib/` builds one. Only 6 spec sites construct it, as an example of a non-tool effect. Model calls go through `Agent::ModelCaller` instead (`agent/model_caller.rb`): a 2nd `Middleware::Stack` over a `{ request: }` env, where `Provider::Mock` plays the role of `Effect::Handler::Mock` with no effect value. So the codebase has 2 pipelines with the same Rack shape, and only 1 uses `Effect`.
- **Lifecycle owners carry out their side effects inline,** through injected collaborators, in an order kept in comments:
  - `Supervisor#farewell` reaps a crashed row, then stops and releases (`supervisor.rb:273-277`). That's a rule about a supervisor row, so if it becomes an effect, it belongs to a row lifecycle (running, failed, stopped), not to the spawn.
  - `Actor#reply` and `#noted` write marks straight to `@lineage` (`actor.rb:294-301`).
  - `Cold` writes `@journal << CacheColdConfirmed` (`cold.rb:105`).
  - `WrapUp` calls `@mailbox.post` (`wrap_up.rb:55,64`).

  These are the before and after effects the table declares in Option 1. The idea first came from the transformer spike (see "Explored, not taken").

**Effects and frozen `Data`.** The spike `sm_spike_effects_data.rb` tested the full inversion. A pure `move(issue, event)` answers `[issue.with(status:), effects]`, the shell carries the effects out, and journals each result:

- Live: `pending`, `start`, `land` reached `done`, and ran `provision` and then `journal_landed`.
- Replay folded only the journaled moves, reached an equal record, and carried out 0 effects.
- A worker Ractor folded its records and returned its effects to the main Ractor as shareable values, which the main Ractor carried out. This is the clean split Ractors need: the worker computes, and the main Ractor does fsync, git, tmux and the HUD.
- Cost, 200,000 moves of which half were legal and carried 1 effect: 0.87 µs and 4.5 allocations a move, against 0.54 µs and 2 allocations for a move that returns only the record. A move with no effect returns 1 frozen empty list. A replay fold ignores effects, so its speed doesn't change.

What this settles:

1. **A frozen record never needs a hook.** "What happens on this move" comes back as data beside the new record. That's "functional core, imperative shell", or Elm's `update : msg × model → model × cmd`. It removes the reason the gem, the decorator and the closure each failed.
2. **A move whose effect needs a result takes 2 steps.** The effect is carried out, its result is journaled (`WorkerReaped`, `IssueTransition`), and the fold reads that record as the next event. That's event sourcing done properly: command, then effect, then event. It also makes replay safe by construction.
3. **It shrinks dependency injection.** An object that keeps a late-bound collaborator only to cause side effects can return effect values instead. Then only the shell's handler needs the collaborator, injected once at the edge, and the binding lifecycle disappears instead of being declared. The first candidates are the actor's lineage writer and `Chronicle#listen`.

The limits:

- **Use a lifecycle handler, not the tool gate.** The gate would try to approve a reap.
- **Keep effects to lifecycle edges.** A synchronous caller deep in a stack that needs a result (`reap`'s Report, which "is the only place that state is ever named", `supervisor.rb:279`) is clumsy as 2 steps. Ruby has no syntax for sequencing effects, so this shouldn't become a general rewrite.
- **Effects need a failure story, and recording comes first.** The "fsync before side effects" ruling means the move is journaled before any irreversible effect runs, not after. So the shell's order is:
  1. Journal the move's intent.
  2. Run the before effects.
  3. Commit.
  4. Run the after effects, each journaling its own result.

  Each effect then needs a row in a table like this one, filled in per effect before a card lands:

  | Effect fails | Cancelled mid-effect (`Async::Stop`) | Process crashes |
  |---|---|---|
  | before: the move doesn't commit, and the intent record says why | before: no commit; the `ensure` journals the cancel | before: on restart the intent has no commit, so the owner asks again or gives up by rule |
  | after: the move stays committed; that effect's failure is journaled, and the next effect still runs | after: committed; the remaining effects are journaled as not run | after: committed; the replay sees the commit without the effect's result and reports it |

  A list such as `after: [mark, release]` must not skip `release` because `mark` raised. Each effect runs and records on its own.

### Algebra

The repo already holds abstractions to laws, in `spec/support/shared_examples/`: `monoid`, `meet_semilattice`, `monoid_homomorphism`, `incremental_fold` and `lawful_update`. `Approval::Ladder` is a monoid, `Budget::Ceilings` a meet semilattice and `Sensitivity::Verdict` a total order with a join (`planning/specs/algebra-and-flip.md`). Four models fit lifecycles:

1. **An event log acting on states.** Folding events over a table is a monoid action: folding xs and then ys equals folding xs followed by ys. That's the "chunked equals whole" law `incremental_fold.rb` already holds every projection to, so a lifecycle fold gets its main law from an existing shared example.
   - **Raising on an illegal move keeps the function partial,** by the user's ruling. The law is stated over legal logs only, and the PropCheck generator draws only legal ones. An absorbing state would have made the function total, at the price of hiding a record that a newer version should have rewritten.
   - The transition monoid, where each chunk of events becomes a function from state to state, would let a lifecycle fold declare `#combine`, which `Projection`'s comment says it can't today. It's correct, but nothing needs it, so it's noted and not proposed.
2. **A Mealy machine.** A move that returns a next state and an output is a Mealy machine. It can be mapped on both sides: records into events on the input side, which every projection already does, and moves into journal records or HUD lines on the output side.
3. **Homomorphisms between machines.** A reader's state map that respects every move is a homomorphism, which gives the reader law. The explored transformers would have formed a monoid acting on machines, with restrictions a meet semilattice. The spike checked both laws, but the route wasn't taken (see "Explored, not taken").
4. **A join semilattice for monotone facts.** A spawn's full life has back edges (`settled` back to `working`), but "has it ended" only goes from false to true. That's a join semilattice, so it's commutative and doesn't depend on record order. `Tripwire::Stops` is already built this way.

The 1 new law this suggests is a shared example, "a lawful lifecycle", sampled with PropCheck, which the repo already uses. It would check that:

- Every state is reachable from the initial state.
- Terminal states are absorbing.
- The table has no dead states.
- Folding a log in chunks equals folding it whole.
- A state map is a homomorphism.

It replaces the first draft's proposal of a `#mermaid` method plus a drift spec for every lifecycle, which the critique rightly called premature.

### Ruby 4.1

Ruby 4.1.0 was released on 2026-12-25, and the repo runs it. Six of its changes bear on this design.

- **Ractors are faster.** The release reports 8.6 times the throughput of 4.0 at 16 workers. GC now runs per Ractor. On this box, 4 independent lifecycle folds of 200,000 records ran 3.9 times faster on 4 Ractors than serially. `lib/` has no `Ractor.new` today, so this is headroom, not a need.
- **`Ractor.shareable_lambda` doesn't rescue a capturing closure.** A capturing listener still raised `Ractor::IsolationError`, so returning moves and effects as values remains the only shape that crosses Ractors.
- **A class can be modified only by the Ractor that created it.** A gem that defines methods lazily would break in a worker Ractor. `Agent` runs on fibers in the main Ractor, so it's unaffected.
- **Allocation is cheaper.** The default GC uses a bump allocator, and small hashes take 64 bytes instead of 160. An interned move cost 1 allocation and 0.6 µs, against 4 allocations and 1.2 µs for a fresh `Transition` per step.
- **A fold that copies its state at each step is quadratic in the number of subjects.** The cost is mostly `merge` copying the Hash, not `make_shareable`. At 16,000 subjects, `merge` alone costs 242 µs a step, and adding `make_shareable` brings it to 300 µs.

  | Records (subjects) | Copy and share each step | Copy and freeze each step | Fold mutably, share once |
  |---|---|---|---|
  | 2,000 (1,000) | 0.028 s | 0.015 s | 0.0018 s |
  | 8,000 (4,000) | 0.271 s | 0.101 s | 0.0082 s |
  | 32,000 (16,000) | 3.397 s | 1.244 s | 0.0279 s |

  The cost is latent. On the largest real journal, a whole-file `AgentStates` fold takes 0.054 s and `Lineage` 0.004 s. Both `AgentStates#with` and `Lineage#with` copy per record, so only a fold keyed by something numerous (tool calls, approvals, a bench fold over many sessions) would reach the slow rows.
- **Nothing in 4.1 changes `Data`.**

### Construction and binding lifecycles

The user handed this session the `lib/` construction follow-up (survey at `/home/tara/tmp/lain/claude-1000/-home-tara-dev-lain/dcef1cfd-4415-4c9a-84fc-90b9c1ecfc09/scratchpad/lib-pattern-survey.md`). The reference shape is 326462291 and dd8fecb9b: 1 constructor, collaborators passed as keywords, no builder, and a nil refused by name.

Injection does pass in state-like things, in 2 ways:

**1. An object that gets a collaborator after construction has a binding lifecycle.** The objects found, with what this report now proposes for each:

- **`CLI::Chronicle`.** It's 2-phase by its own account (`chronicle.rb:7-13`). `start` copies `@tee` and `@live` into the scribe (`:345-347`), and `instrumentation` copies the listener and the recorder (`:396-402`). Its Null lacks `promote!`, `scribe` and `resume_fields`, and 9 `@spool&.` checks stand in for "not created yet". The fix is the smallest one from the table above. The Null needs nothing: its 2 apparently missing methods are private on the real class, and its 3rd can't be reached (see "Smaller findings from the follow-up").
- **`CLI::Wiring`'s `@agent` and `@switchboard` thunks.** The owed guard.
- **`Agent::SnapshotSlot` and `Switchboard`'s scoping.** The slot has 2 owners, and `enter` calls `rescope` and then `rebind` with no rollback between them (`switchboard.rb:1018-1020`; this is inferred). This waits for the spec-suite clean-up plan.
- **`PriceTierGuard::Hold`** (`price_tier_guard.rb:36-77`). `bind` is last-writer-wins, once per bench lane, and `@approved` carries over a rebind. The follow-up found that this can't reach a lane, and that the real leak is the guard's verdict memo (see "Smaller findings from the follow-up").
- **`HumanReplies`.** It has a binding order, and 3 different "unbound" answers to the same message.

**The pattern to copy is `CLI::Backend::EgressHold`.** Its binding states are frozen `Data` values that all answer the same messages. A 2nd, different bind raises `Rebound`, and a call while unbound raises a named `Refused`. That's the state-object pattern (Option 4), not the inverted table, and the first draft was wrong to call it Option 1. Use it only where a cycle really forces late binding. Everywhere else, pass the collaborator to the constructor, or have the object return effects so it never needs the collaborator.

**2. Two construction cards are about who owns a stateful collaborator.**

- **`Provider::Ollama` and `LlamaServer` refuse `retries:` together with `spool:`,** because the tap "OWNS the spool" (`ollama.rb:89,237`). Dropping `retries:` leaves the spool with 1 owner. No `lib/` caller passes it.
- **`Bench::Harness::Confinement#apply` refuses an injected `instrumentation:`** (`confinement.rb:79-83`). The refusal covers the whole object, so a fan-out listener wouldn't lift it.

The survey's other cards are about shape only, with no lifecycle in them:

- `Seam.resolve`'s 2 shapes.
- The dead `Resume#call` and `#fork`.
- The held-line forwarders.
- `Bench::CLI`'s `**spawn_options`.
- `Sandbox::Unit`'s `parts:`.
- The rest of `Sandbox::Unit::None`, whose missing messages `ToolsetBuild`'s 5 `boundary_local?` checks stand in for.

### How the plans relate

There are 3 plans, and they don't depend on each other's code:

1. **`CLI` placement** (companion report). This moves domain code out of `CLI`. It runs first, because it decides which objects the ruling covers.
2. **Construction and binding.** The `CLI` guards and deletions above, the survey's shape cards, and the `EgressHold` pattern only where a cycle forces it.
3. **Lifecycles.** The table, `move`, effects, the reader law and the lawful-lifecycle law, applied to spawns first and epic issues 2nd.

The one point where plans 2 and 3 meet is a rule rather than shared code: where an object keeps a late-bound collaborator only to cause side effects, plan 3's effects remove the binding, and plan 2 doesn't add binding states for it.

### Libraries

The user's ruling is to prefer an open-source library over reimplementing a state machine. A subagent surveyed 8 Ruby libraries and spiked the strongest on Ruby 4.1, installing gems into a private directory in the scratchpad (`sm_libs/spikes/`). I re-ran the 2 results the recommendation rests on.

The requirements, from the findings above:

- **R1:** a pure move from state and event to the next state.
- **R2:** works with frozen `Data` records.
- **R3:** a definition that can be shared across Ractors.
- **R4:** effects declared as data on each move.
- **R5:** introspection, for diagrams and the law.
- **R6:** maintained, licensed, small.
- **R7:** cost per move.

| Library (release) | R1 | R2 | R3 | R4 | R5 | R6 | R7, µs a move |
|---|---|---|---|---|---|---|---|
| frozen Hash (baseline) | yes | yes | yes | yes | yes | n/a | 0.12; 0.65 with `Data#with` |
| **`workflow` 3.1.1** (2024-06) | by walking the spec | yes, through the spec; `include` in a `Data` raises `FrozenError` | **the spec is shareable** | **yes, as `meta`** | yes | slow upstream, 565 lines, no dependencies, MIT | 0.34 walking the spec; 0.12 from a derived table |
| `state_machines` 0.306.0 (2026-12) | only through a derived table | `FrozenError` | `IsolationError` | no: `effects:` becomes extra states | yes | very active, 8,558 lines | 39.7 (55.1 on the 0.301.2 in the lockfile) |
| `aasm` 6.0.0 (2026-07) | no | `FrozenError` | a `Monitor` can't be shared | yes, as transition options | yes | active, 3,311 lines | 83 through a decorator |
| `statesman` 13.4.0 (2026-10) | no | state lives in the machine | `successors` shareable | no | no events | active, 1,891 lines | 4.9 |
| `micromachine` 3.0.0 (2017) | the table is a Hash | through the table | a copied table yes | no | yes | dormant, 56 lines | 0.10 |
| `finite_machine` 0.14.1 (2023-10) | a private `move_to` | not tried | no | no | yes | stale | 18.8 |

Read through a derived table, `state_machines` passes R2 and R3 as well, because the table is what runs, not the gem object. So R4, effects declared on the move, is what really separates the 2. `workflow` supplies only the declaration syntax. Every runtime piece is ours either way.

What I re-ran (`sm_libs/spikes/verify_mine.rb`):

- A standalone `workflow` spec with `meta: { effects: [...] }` passed `Ractor.make_shareable`. A move read inside `Ractor.new` returned `[:in_flight, [:claim]]`.
- `state_machines` turned `transition pending: :in_flight, effects: [:claim]` into the states `[:pending, :in_flight, :effects, :claim]`. That trap would corrupt a machine silently.

What the subagent also found:

- **`workflow`'s limits.**
  - Any `on_entry` or action block makes its spec unshareable, so effects must stay data.
  - The spec must be built standalone and held in a frozen constant, because a class's `workflow_spec` can't be read from another Ractor.
  - It accepts a transition to a state that doesn't exist, and a misspelt `meta` key, without complaint.
  - Building `Specification.new` directly isn't documented in its README, so pin the version and cover it with a spec.
- **`state_machines` as the declaration.**
  - Its public `status_transitions` gives a frozen, shareable table in 0.38 ms at load time. A move from that table costs 0.146 µs (0.70 µs with `Data#with`), and it folds inside a Ractor.
  - `if` and `unless` guards don't survive the derivation, so they have to be refused at load. That refusal wasn't spiked.
- **Still hand-written either way:** the derivation (about 8 lines for `workflow`), `move`, `IllegalMove`, the effect handler, load-time checks, and the law. With `workflow`, a Mermaid renderer from the table is hand-written too, because `state_machines-mermaid` only reads `state_machines`.

Prior art for the same shape, all read 2026-12-25:

- **XState v5:** a pure `transition(machine, state, event)` returns the next state and the actions as unexecuted objects (https://stately.ai/docs/pure-transitions).
- **Elm:** `update : Msg -> Model -> (Model, Cmd Msg)` (https://guide.elm-lang.org/effects/http.html).
- **`rust-fsm` 0.8.0:** a pure `transition` plus `output`, the closest match for the Rust daemon (https://docs.rs/rust-fsm/latest/rust_fsm/trait.StateMachineImpl.html).

### Effect::ModelCall

The user asked which code `Effect::ModelCall` could simplify. A subagent mapped the model-call path, and I checked its main claims.

- **Inside the agent loop it's already clean.**
  - `Agent::ModelCaller` runs a `Middleware::Stack` over `{ request: }`: `RequestBudget`, `JournalRequests` and `ResolveAttachments` (`cli/wiring.rb:696-700`).
  - The streaming callback rides a method argument on purpose (`model_caller.rb:36-53`).
- **Outside the loop there's a 2nd stack built from decorators.**
  - The judge, the secret oracles, the eager summarizer and `Oracle::Model` all get their provider from `Backend::Tier#provider`, which is `Provider::Journaled` around `Tier::Paying` (`cli/backend/tier.rb:46`, `wiring/judge_source.rb:17`).
  - So those calls are journaled and paid for. The subagent's suspicion that the judge's aren't turned out to be wrong.
- **Raw callers left:**
  - `Grader::Rubric` (`grader/rubric.rb:72`), a bench path.
  - `Oracle::Model`'s own spend tally (`oracle/model.rb:89-96`), which counts tokens beside `Paying`.
  - The bench's pricing wrapper (`bench/compaction_sweep/live.rb:285`).
- **What `ModelCall` would buy:** the decorator stack written as middleware over a `ModelCall`, shared with the loop's middleware classes. That's a rename of 2 decorators that already work, plus 1 merged spend count.
  - It doesn't touch the hot path.
  - Unifying the loop as well would force a design for the streaming callback and the wider env, for no gain today.
- **The verdict:** delete `ModelCall`, under the "delete replaced implementations" ruling, and its 7 spec fixtures with it. Keep the guard in `Sensitivity::Policy#denial` (`sensitivity/policy.rb:846`). It stops a security check raising on any effect that isn't a tool call, and the lifecycle work adds new effect values. Only its comment changes.
  - If a 2nd out-of-loop caller ever needs the loop's budget or attachment middleware, adopt it then, for out-of-loop calls only.
  - `Oracle::Model`'s own tally isn't a double count of spend (open question 12).

### Sandbox leaves

The user asked where the sandbox plan's decline, lapse and release states live. All the relevant cards have landed. A subagent mapped them, and I checked the key lines.

- **The leave lifecycle is spread across 4 stores:**
  1. **Grants, live or revoked.** `sandbox/grants.rb`, durable, a clean fold.
  2. **A leave's scope, `:once` or `:session`.** `sandbox/leave.rb`. This is a classification, with no moves.
  3. **The parked queue's memories.** `approval/parked/queue.rb`: `@allows`, `@calls` and `@denials`, written by a `remember` method that is an `if`/`elsif` over 3 predicates (`:1064`).
  4. **In-process memories:**
     - `Sandbox::Parking`, which decides a refusal with a 3-way boolean check (`parking.rb:81-86`: human, not approved, not postponed).
     - `FirstContact`'s 2 grant-id maps.
     - `JudgeMemo`.
- **The plan's "decline, lapse and release" are a different lifecycle:** the secrets ledger, `sensitivity/ledger.rb`, which keeps released, human, declined and lapsed in 4 Hashes. The 2 vocabularies overlap, which is worth knowing.
- **The smells:**
  - "Refused" lives in 3 stores with no common reader, and "admitted" in 3 more.
  - "A once answer leaves an earlier plain y standing" holds only because a line is absent.
  - `Grants#revoked?` means "ever revoked", while `#revoked_id?` means "this id revoked" (`grants.rb:160,165`), so near-identical names ask different questions.
  - A refusal dies with the process, while a grant persists. That's intended (`first_contact.rb`), but it isn't declared anywhere.
- **The recommendation:** declare a table for the sandbox leave when the next card touches these states, folding `Parking` into it, and not before. No open card needs it today. Leave the secrets ledger as it is.
- **A naming fix worth doing now:** rename `revoked?` to say "ever revoked".

### The Rust daemon

The user asked for context on the daemon's run states. `crates/lain-daemon` holds 3 small lifecycles. The Rust is mostly sound.

- **The agenda item is a proper machine already.** `enum Phase { Waiting(JoinHandle), Announced, Closed }` with a generation counter (`agenda_watch.rs:139-147`). Leave it.
- **The registry is fine.** A session is in the map or not, and `Drop` cleans up.
- **The run is the weak spot.** `Run` is a record where an enum belongs: `ended: Option<i32>` plus `blocked: bool` (`supervisor.rs:248-256`), kept in step by hand in `ended()` (`:712-722`). It also has 2 exit-code sentinels, -1 for unknown and 128 plus the signal, which Ruby prints raw as "exited -1" (`cli/daemon_command.rb:31`).
  - `enum RunPhase { Starting, Running { blockers }, Ended(Exit) }`, with `Exit` one of a code, a signal or unknown, removes both sentinels and the duplicated `blocked` and `blockers`. A pure `step` beside it (as `rust-fsm` does) makes 2 small races testable without tokio. Those races, both plausible and unconfirmed:
    - A run can be marked blocked just after it ended.
    - A session that publishes in the short window before the run's start is read is never marked blocked.
- **The largest risk isn't a state machine at all, and the user ruled to leave it for now.** Nothing is persisted, so a daemon crash forgets its live runs, which keep running unlisted and unstoppable. The code says so (`supervisor.rs:~625`). The only guard is Ruby refusing to replace a busy daemon (`lib/lain/daemon.rb:~125`), and nothing guards a crash. A journal of run events is what would help, and that's the "replay reads journaled results" idea.
- **On the Ruby side,** `Daemon::Registration#call` is `@client&.call` (`registration.rb:91`). It answers nil for no daemon, reconnecting and closed alike, so a caller can't tell "the daemon said nil" from "there's no daemon". An explicit state or a typed null object fixes it.

Cheap wins: the `RunPhase` enum (`RunState` already names 2 Ruby classes) and the Ruby `Registration` state. Run persistence is its own decision.

### Smaller findings from the follow-up

- **`PriceTierGuard`.**
  - `Hold#bind` stays rebindable, as `planning/specs/simplify-16-october-patterns.md` decided, because refusing broke 5 specs. The bench binds each lane with `carry: false` (`bench/compaction_sweep/live.rb:200-204`), so a carried approval can't reach a lane.
  - The leak is elsewhere. The guard's `@verdicts` memo is keyed by body digest on the guard, not the `Hold` (`price_tier_guard.rb:170,195-206`), and 1 provider serves every lane, so a 2nd lane sending an identical over-tier body goes through on the 1st lane's verdict, without a `price_tier_crossed` record.
  - The fix is to keep `@verdicts` in the guard, keyed by the binding as well as the digest. Moving it into the `Hold` would be worse: the `Hold` is memoized once per backend (`cli/backend.rb:416`) and shared by every guard built there, so 1 provider's verdict would suppress another's record in a normal chat.
  - The harm is a missing `price_tier_crossed` record and an unplanned spend still under the lane's dollar ceiling. Whether lanes send identical bodies (most likely before their first compaction) is unconfirmed.
- **The subagent iteration count is kept twice.** The child `Agent` counts model calls in the current ask (`agent.rb:553-558`). `Subagent::Progress`'s `Payments` counts `TurnUsage` records and never resets (`tools/subagent/progress.rb:83-126`). They disagree in 2 cases:
  - After a usage-limit pause and resume, the `Agent` leads by 1 for each failed try.
  - When the same child is asked again (to shorten an oversized answer at `subagent.rb:1065`, or during self-sync), the `Agent` restarts at 0 while `Payments` keeps adding. The fleet row then shows a running total against a per-ask ceiling.

  The fix is for the fleet row to read the child `Agent`'s count, with `Payments` kept only as the trigger for the display. `progress_spec.rb:23-41` pins the current values, so it changes with the fix.
- **`Chronicle`'s late binds,** answering the earlier question on late binds. Only 2 are forced by a real cycle:
  - `start`: the scribe needs the finished toolset, and the tools need `chronicle.observer`.
  - `Wiring`'s `@agent` and `@switchboard`: `Agent.new` needs the toolset, which reads the agent.

  The rest are wiring order:
  - `wrap_tee`: the journal already exists when it's called, so `views:` can be a constructor argument.
  - `listen`: the status feed needs only the backend, so `transition_listener:` can be a constructor argument.
  - `wrap_memory`: the recorder needs the project store, not the chronicle.

  Smallest fixes, in order:
  1. Build the spool eagerly, with a null spool when there's no journal path. That removes the 8 `@spool&.` call sites (2 more matches are comments). The null spool has to answer `close`, `retire` and `relocate`. `Provider::Spool::Null` doesn't: the `append` and `close` at `provider/spool/null.rb:20-21` belong to its `Frame`, not to the spool, so `Chronicle#close` would raise on it today.
  2. Pass `views:` and `transition_listener:` at construction.
  3. Fold `wrap_memory` into `wrap_session`.
  4. Raise on a 2nd `start`, and give `Wiring` 1 small write-once slot that raises on an early read or a 2nd bind. That slot is the owed guard.

  `Chronicle::Null` lacking `scribe` and `resume_fields` isn't a gap: both are private on the real class. Its missing `promote!` can't be reached, because `/keep` refuses a nil journal path first (`command/keep.rb:55`).

### Agent and Subagent::Actor: what can be shared

The first 2 questions of this research were whether `Subagent::Actor` could reuse `Agent`'s machine, and whether the rest of `Tools::Subagent` could share code from `Agent::`.

**`Actor` can't reuse `Agent::LoopMachine`, because the 2 describe different things.**

- `LoopMachine` has 7 states (`awaiting_user`, `awaiting_model`, `awaiting_tools`, `awaiting_approval`, `stalled`, `done`, `failed`) and covers 1 `ask` loop.
- The actor's lifecycle covers a spawn's whole life: launch, a first turn, waiting across many of the parent's turns, then a stop or a failure.
- The actor already reuses `Agent` by holding a child `Agent` (`@agent.ask(prompt)`). The child's machine runs inside the actor's `working` state.
- The child's state can't stand in for the actor's:
  - `Agent#failed?` covers only bad stop reasons. Raised errors such as `Budget::Exceeded`, a usage limit or a provider error never reach the machine.
  - The child knows nothing about a stop.

What the actor does need is its own declared lifecycle:

- Its state is spread across `@task`, `@stopped`, `@failure` and `@task&.stopped?`.
- Its legal moves are guarded by hand: `NotLaunched` raised in 3 methods, `Stopped` on `tell`, `@farewell ||=`, and the `UNTOLD` sentinel.

Some of it has to stay outside any machine:

- `@ready` stays a promise that resolves in an `ensure`, because `Async::Stop` skips the `rescue`.
- Cancellation from outside skips every event, so the `ensure` in `#run` has to make the last move.
- `stop` must record the state before it cancels the task.

**`Tools::Subagent` already reuses what `Agent::` offers.**

- `Agent::QuotaWait` serves both the actor and the one-shot.
- `Agent::StopReason.transport?` and `.quota?` decide which errors a parent is offered a resume for (`subagent.rb:561`, `actor.rb:160`).
- `Agent::TransportRetry` runs inside every child's own `ask`.
- `Subagent::Progress` and `Agent::Progress` share a name and nothing else. One sends `ChildProgress` to the fleet display, and the other detects a stuck run.

Two findings are outside the lifecycle work:

- **Tool calls are read off a timeline by hand in many places.** `Subagent::Answer#reads`, `#lists`, `#failed_ids` and `#exited_clean` (`subagent.rb:972-1001`) and `Agent::Progress#blocks`, `#step` and `#answers?` both filter blocks for `tool_use` and `tool_result` and match them by id, and so do 26 files under `lib/`. `Grader::ToolCallIndex` pairs them correctly, by id, but it reads journal records, not a timeline. A single small object that pairs a run's calls with their results, kept beside the timeline, would serve all of them. That's its own clean-up plan.
- **The iteration count is kept twice.** See "Smaller findings from the follow-up" for the cases where the 2 counts disagree, and for the fix.

### Middleware as hidden machines

The question was whether middleware and state machines combined would simplify anything.

- **Only 1 middleware is a hidden machine.** 21 of the 23 call `freeze` in their constructor. `WrapUp` (3 states in 2 booleans, reset by hand) and `Inline` are the 2 that don't.
- **The stateful ones keep their state in an injected owner.** For example, `TripwireStop` reads `Tripwire::Stops`, which is already a clean join semilattice.
- **`settle(timeline)` is a lifecycle event in effect.** `Middleware.settles!` makes every turn middleware answer it, so a stateful middleware is a machine driven by `call` and `settle`.
- **A `Middleware::Stack` chains steps in series.** If each stateful member returned its moves as values, the stack could gather them, and the bench could compare 2 arms on when they warned or tripped, not only on their output.

What to do with this: `WrapUp` becomes 3 states with its mailbox posts as effects. A machine's own guard never goes in the tool stack, because the gate would try to approve it.

### Explored, not taken: machine and middleware transformers

The user's idea, raised mid-research, was a functor-like step: take a state machine and a middleware, and return a new state machine, the way a function that takes a function returns one to evaluate later. It's Rack's own shape, where a middleware takes an app and returns an app, applied to machines. It grew in 2 steps:

1. A transformer may do more than edit the table. It can add `before_transition` and `after_transition` behaviour.
2. Mapping states, not only moves, is more powerful than first thought.

On 2026-12-25 the user ruled not to go that route. It's recorded here with its evidence so the reasons stay readable.

**The algebra.** Strictly, it's a monoid acting on machines more than a functor:

- Transformers compose, and the empty transformer is the unit.
- Applying a chain equals applying each member in turn.
- The real functor is the Mealy machine itself, which can be mapped on its inputs (records into events) and its outputs (moves into journal records).

**The kinds of transformer considered:**

| Transformer | What it does | How it composes | Law |
|---|---|---|---|
| restrict | removes events or edges | commutes; applying it twice equals once | the moves only shrink |
| state map | renames or merges states; a move whose ends merge disappears | composes as functions do | homomorphism |
| before and after hooks | add an effect value to a move | order matters | the moves are unchanged and only effects are added |
| extend | adds moves | in sequence | every original move is kept |
| product | adds a small finite piece of state beside the machine | in sequence | the original moves are kept on each slice |

**What the spikes showed** (`sm_spike_transformer.rb`, `sm_spike_hooks_quotient.rb`):

- **A transformer has to rewrite the table, not wrap `move` in a closure.** A closure that journals raised `Ractor::IsolationError`. A table rewrite stayed shareable and ran inside a Ractor.
- **Restrict worked.** Restricting `told` from the actor's spawn machine gave the one-shot's machine. The unit and chain laws held, and 2 restrictions commuted and were idempotent.
- **A restriction can strand states.** Restricting `begin` left 1 of 6 states reachable.
- **Hooks worked as effect data.** A before hook on `stop` and an after hook on `stopped` ran in the declared order (`reap_checkout`, then `journal_stop`), and a refused before hook left the spawn in `working`.
- **State maps worked.** A HUD map held the homomorphism law, and a reader that dropped a move failed it.

**What made it attractive:**

- One spawn table could serve both the actor and the one-shot.
- Plan scope and modes could be restrictions, which is the tighten-only config ruling written as a law.
- The `TODOS.md` drain's new moves would be an extension.
- `Arm::DualLedger::Planner` reusing `LoopMachine` is already a hand-written case of deriving one machine from another.

**Why it isn't the route:**

- It's a new layer of abstraction for 1 first caller per transformer, and 4 of the 5 have no caller today.
- Hook order would depend on how transformers are chained, so the reader of a move would have to read the chain as well as the table.
- It can't share `Middleware::Base`, because that works on a tool call's env, which is a different carrier. So it would be a 2nd middleware system.
- It would add risks of its own: stranded states, larger tables from product, and laws to keep for each kind.

**What survives without it:**

- **Hooks as effect data.** Written directly on each move in the table instead of added by a transformer (see "Effects").
- **The reader law.** A frozen map checked against the table by a predicate (see "Readers held to the table by a law").
- **The one-shot.** Its own small table, or the actor's table with `told` left out by hand. A spec checks that its moves are a subset of the actor's.

## Options

### 1. A library declares, a frozen table runs, effects are values (recommended)

The lifecycle holds no state. An open-source library declares it, and a frozen table built from that declaration once, at load time, is what runs. Whoever holds the state drives it. Each move names its own effects.

The declaring library is 1a or 1b below. The sketch shows the table both produce, not production code:

```ruby
SPAWN = TransitionTable.new(initial: :launched, moves: {
  launched: { answered: Move[:settled, after: %i[mark]], one_shot_answered: Move[:stopped, after: %i[mark]],
              limited: Move[:paused, after: %i[mark]], raised: Move[:failed, after: %i[mark]],
              stopped: Move[:stopped, after: %i[mark]] },
  paused:   { limited: Move[:paused, after: %i[mark]], answered: Move[:settled, after: %i[mark]],
              one_shot_answered: Move[:stopped, after: %i[mark]], raised: Move[:failed, after: %i[mark]],
              stopped: Move[:stopped, after: %i[mark]] },
  settled:  { stopped: Move[:stopped, after: %i[mark]] }
})

record, effects = SPAWN.move(record, :stopped)   # => [record.with(state: :stopped), after: [Mark]]
```

- **The table** is a frozen nested Hash, `{ from => { event => Move } }`, derived from the library's declaration at load time and checked there: no guards, no transition to a state that doesn't exist, no unknown effect key. The nested lookup saves the key array that `[from, event]` costs.
- **`move`** answers the next record and the move's effects, or raises `IllegalMove`, which names the subject, the state and the event. That applies on write and on replay, by the user's ruling.
- **The shell** carries out the before effects, commits the move, then carries out the after effects, through a lifecycle handler, and journals each result. A refused before effect leaves the state unchanged.
  - A live object (`Actor`, `Supervisor`) keeps its state in 1 instance variable.
  - A writer (`Scribe`, `Chores::Queue`) reads the state it already holds.
- **The fold** is a `Journal::Projection` that maps records to events and ignores effects. It never declares `#combine`. The existing `incremental_fold` shared example holds it.
- **Readers** each declare a frozen state map, and the reader law checks it against the table.
- **The one-shot** is its own table, with a spec that its moves are a subset of the actor's.
- **Instrumentation** is the effect stream. Journaling a move is an effect, and so is notifying the HUD.

Costs:

- New code, all small: the derivation and its load-time checks, `move` and `IllegalMove`, a lifecycle handler, and 1 shared example ("a lawful lifecycle", with the reader law). The declaration itself is the library's.
- A 2nd model beside `Agent`'s gem machine.
- About 0.3 µs and 2.5 allocations more for each move that has an effect. A replay doesn't pay it.

Deferred, because nothing calls for them yet:

- A mutable whole-file `Projection.over`. That would also change the meaning of an existing method (`journal/projection.rb:23`).
- Interned moves.
- A `#mermaid` method with a drift spec per lifecycle.
- Parallel replay.
- The transition monoid's `#combine`.

```mermaid
flowchart LR
  T[frozen table: moves with their effects] --> M["move(record, event)"]
  M --> R["record.with(...)"]
  M --> E[before and after effects]
  E --> H[shell: lifecycle handler]
  H --> J[journal: results as events]
  J --> F[projection fold, effects ignored]
  F --> M
  T --> L[reader maps, checked by the law]
```

#### 1a. `workflow` declares (chosen)

```ruby
SPAWN = Ractor.make_shareable(Workflow::Specification.new do
  state(:settled) do
    event :stopped, transitions_to: :stopped, meta: { after: %i[mark] }
  end
  # ...
end)
```

- It's the only library tested that met R1 to R4. Its spec is already data, and effects sit on the move they belong to.
- It's small (565 lines, no dependencies, MIT). The derivation is about 8 lines.
- **Against it:**
  - A 2nd state-machine gem beside `state_machines`.
  - A slow upstream.
  - `Specification.new` isn't documented in the README.
  - It doesn't check targets or `meta` keys, so the load-time checks are ours.
  - Diagrams need a small renderer.
- If it's chosen, `Agent` could later move onto `workflow` too, which would leave 1 state-machine gem. That move isn't free. It has to replace `LoopMachine`'s `before_transition` hook and the `TransitionListener` it feeds, `Arm::DualLedger::Planner`'s reuse of the machine, and the `state_machines-mermaid` drift spec that generates `docs/devs/agent-state-machine.md`. Cost it in its own plan.

#### 1b. `state_machines` declares (fallback)

- It's already a dependency, very active, and `state_machines-mermaid` keeps drawing the diagrams. `Agent` stays as it is.
- The table comes from public introspection (`status_transitions`) at load time, at 0.38 ms, with `if`/`unless` guards refused there.
- **Against it:**
  - Effects can't go in its DSL, because `effects:` silently becomes 2 extra states.
  - So effects live in a Hash keyed by `[from, event]` beside the declaration, and the load-time check raises on an entry with no matching move. That's 2 places to edit for 1 move.
  - Its 0.306.0 release needs Ruby 4.0 or later, which this repo meets. The lockfile has 0.301.2.

#### 1c. A hand-written table (only if no library fits)

The same frozen constant, written by hand, with a `Lifecycles.move(table, state, event)` function. It's what the spikes used, and it's the smallest code. The user's ruling is to prefer a library, and 1a and 1b both fit, so 1c stays a fallback. If it's ever chosen, `Agent` may move onto it later.

### 2. Use an existing library everywhere: `state_machines` for every lifecycle

This was the recommendation for part of the research. The idea was to declare each lifecycle once with the gem and apply the declaration in 3 ways: included in live objects, as a decorator around frozen records on write, and as a table derived from the declaration for folds. The user's direction toward an iterator-and-iteratee inversion, and the Ruby 4.1 measurements, replaced it.

The spikes showed this costs more than it gives:

- It can't be included in a `Data` class: building the record raised `FrozenError`.
- A decorator costs about 57 to 61 µs a move, against about 1.4 µs for Option 1's step.
- A decorator can't be held in shareable state (`IsolationError`), and the attempt left it frozen and broken.
- The gem's hooks fire during the change, which is the shape that conflicts with Ractors and with replay safety.

### 3. Hybrid: the gem for live objects, tables for records

The spawn crosses both worlds (`Actor` is live and the marks are replayed), so it would need 2 declarations that agree. That's today's problem in a smaller form.

### 4. State objects only

The `Switchboard` and `EgressHold` pattern for every long-lived object. It handles state with data well, and it remains the right tool for binding states that a cycle forces. It does nothing for replay, the readers, or the side-effect order.

### 5. Do nothing

The confirmed bugs stay, and so do `farewell`'s comment-kept order, the record nobody reads, and 5 readers with no law between them. New lifecycles in the `TODOS.md` drain and the sandbox plan get written by hand.

## Comparison

| | 1a. `workflow` declares | 1b. `state_machines` declares | 1c. Hand-written table | 2. Gem everywhere | 3. Hybrid | 4. State objects | 5. Do nothing |
|---|---|---|---|---|---|---|---|
| Declared by open source | yes | yes | no | yes | yes | no | n/a |
| Effects on the move they belong to | yes, `meta` | no: a separate checked Hash | yes | no: callbacks | partly | by hand | comments |
| Refuses an illegal move | raises on write and on replay | the same | the same | yes | yes | live objects only | no |
| Frozen `Data` unchanged | yes | yes | yes | through a wrapper | yes | yes | yes |
| Cost of 1 move from the table | 0.12 µs; 0.68 with `Data#with` | 0.15 µs; 0.70 with `Data#with` | 0.12 µs | 40 to 61 µs | mixed | n/a | as today |
| Shareable, runs in a Ractor | yes | the table yes; the gem no | yes | no | in folds | n/a | n/a |
| Replay never re-runs a side effect | by construction | by construction | by construction | no: hooks fire | partly | by care | by care |
| Readers held to 1 machine | state map plus a law | the same | the same | no | no | no | no |
| New dependencies | `workflow` | none | none | none | none | none | none |
| Diagrams | a small renderer | `state_machines-mermaid` | a small renderer | `state_machines-mermaid` | both | no | `Agent` only |

## Spike findings

Eight throwaway scripts were run, in `/home/tara/tmp/lain/claude-1000/s/043649546737/scratchpad/`, plus 2 from the critique. Each was run once, under `nice`, so treat the timings as orders of magnitude.

| Question | Result | Evidence |
|---|---|---|
| Can the gem be included in a `Data` class? | No | `FrozenError: can't modify frozen Issue` (`sm_spike_frozen_data.rb`) |
| Can a separate gem class or a decorator move a frozen record? | Yes, at about 57 to 61 µs a move, and a decorator can't be shared | `sm_spike_decoupled.rb`, `sm_spike_decorator.rb`: `IsolationError`, wrapper left `frozen=true` |
| Can a table be derived from the gem's declaration? | Yes, with `make_shareable` | `sm_spike_derived_table.rb` |
| Does an inverted table fold inside a Ractor and report values? | Yes | `sm_spike_inverted.rb`: `Transition(...)`, `Anomaly(...)` in a lazy stream |
| Is copying the state at each step quadratic? | Yes, mostly from `merge` | `sm_spike_ruby41_costs.rb`; `sm_crit_ractor_claims.rb`: 242 µs of 300 µs at 16,000 subjects |
| How long do real folds take? | 0.054 s (`AgentStates`), 0.004 s (`Lineage`) on the largest journal | `sm_crit_real_fold.rb` |
| (explored route) Does a table-rewriting transformer keep the laws and stay shareable? | Yes: unit, composition, commuting, idempotent; ran in a Ractor | `sm_spike_transformer.rb` |
| (explored route) Does a closure-wrapping transformer work? | No | `Ractor::IsolationError` |
| (explored route) Can a restriction strand states? | Yes: 1 of 6 reachable after restricting `begin` | `sm_spike_transformer.rb` |
| Can hooks be effect data run by the shell? | Yes: declared order, a before veto keeps the state, readable in a Ractor | `sm_spike_hooks_quotient.rb` |
| Does a state map hold the homomorphism law, and catch a drifting reader? | Yes and yes | `sm_spike_hooks_quotient.rb` |
| Does `move(record, event) -> [record, effects]` replay without re-running effects? | Yes: equal record, 0 effects re-run | `sm_spike_effects_data.rb` |
| Can a worker Ractor return effects for the main Ractor to carry out? | Yes, as shareable values | `sm_spike_effects_data.rb` |
| What do effects cost? | 0.87 µs and 4.5 allocations a move, against 0.54 µs and 2 | `sm_spike_effects_data.rb`, 200,000 moves |
| Is a standalone `workflow` spec with effects as `meta` shareable, and usable in a Ractor? | Yes: a move in `Ractor.new` returned `[:in_flight, [:claim]]` | `sm_libs/spikes/verify_mine.rb`, `workflow.rb`, `workflow3.rb` |
| Can `state_machines` hold effects in its DSL? | No: `effects: [:claim]` became the states `:effects` and `:claim` | `sm_libs/spikes/verify_mine.rb` |
| What does a move from a table derived from each library cost? | `workflow` 0.123 µs, `state_machines` 0.146 µs; 0.68 and 0.70 with `Data#with` | `sm_libs/spikes/hybrid.rb` |
| Do the other libraries fit at run time? | No: `aasm` and `finite_machine` can't be shared; `statesman` keeps state in the machine; `micromachine` and `fmm` are dormant | `sm_libs/spikes/others.rb` |

## ROADMAP: lifecycles that are planned or growing

| Item | Lifecycle | Rating |
|---|---|---|
| Sandbox-first boundary, in progress (`planning/specs/sandbox-first-boundary.md`) | declined, lapsed and released leaves; "once" answers; revoke versus a remembered allow | All the relevant cards have landed, and the states are spread across 4 stores (see "Sandbox leaves"). Declare a table when the next card touches them. |
| `TODOS.md` drain, `ux-first-dogfood.md`, in progress | open, claimed, done, failed, plus `:abandoned` derived when read (`chores/item.rb:18-39`) | Add a 1-line guard on `Queue#finish`'s `outcome:` now. Declare the table, and extend it, when the lease, land and requeue cards arrive. |
| Spec-suite clean-up | changes `Agent`'s constructor only | No effect on the machine |
| Control flow as code (`ROADMAP.md:542`) | a bench arm, no cards | Later; it would reuse `LoopMachine` |
| lain-daemon run supervision (Rust) | park, unpark, pending restart | Out of scope. The inverted shape carries over as an enum plus a pure `step` that returns effects. |
| Review queue rows | opened, notified, offered, listed | Built; leave it as an append-only fold |

Two ROADMAP markers are stale. `ROADMAP.md:143,153` list the review queue and lain-daemon as `[planned]`, but both plan files read `status: done`.

## Recommendation

Option 1: a library declares, a frozen table runs, and effects are values. Run the `CLI` placement plan first (companion report), then the construction plan, then this one. Each change is its own commit and starts from a failing spec.

**The library:** 1a, `workflow`. The user accepted a 2nd gem on 2026-12-25. It's the only library whose declaration carries effects on the move, and it lets `Agent` later move onto 1 gem. Pin its version, and cover the standalone `Specification.new` with a spec, because the README doesn't document it.

**Small fixes, each an independent card that can land before the lifecycle work, after the spec-suite clean-up plan releases `spec/`:**

- **Defects:**
  1. `EarlierAttempts#ended?` wraps the record and asks `SpawnLifecycle.new(Body.new(body(record))).terminal?`, so a paused or settled actor isn't briefed as having ended. A settled, never-stopped actor then reads `NO_STOP`, which needs a spec.
  2. `PriceTierGuard` keys `@verdicts` by binding as well as digest, in the guard, not the `Hold`.
  3. The fleet row reads the child `Agent`'s iteration count. `Payments` stays only as the display's trigger, and `progress_spec.rb:23-41` changes with it.
- **Deletions:**
  1. `CacheColdConfirmed`, with `Cold`'s `journal:` and `REASONS`. The edit list:
     - `compaction/cold.rb` and `spec/lain/compaction/cold_spec.rb`.
     - `spec/lain/cli/wiring_spec.rb:3274`.
     - `docs/devs/architecture.md:2601`.
     - The 2 QA scenarios. They check `compaction_decision.cold` instead, and the idle scenario also needs `compaction_prepared.cache_state`.
  2. `Effect::ModelCall` and its 7 spec fixtures. The guard in `Sensitivity::Policy#denial` stays, with a reworded comment.
- **Hardening, with no failure possible today:**
  1. `CLI::Wiring`'s owed guard, as a write-once slot, and a raise on `Chronicle`'s 2nd `start`.
  2. `Chronicle`'s eager spool, with a null spool that answers `close`, `retire` and `relocate`, replacing the 8 `@spool&.` call sites.
  3. `Chores::Queue#finish` refuses an `outcome:` that isn't an end state. It can't misfire today, because `Outcome#finished` answers only `:failed` or `:done`. It earns its place only when the `TODOS.md` drain cards add moves.
- **Cleanup:** delete `|| lifecycle.finished?` in the 2 projections, `Lineage` and `AgentStates`. `SpawnLifecycle#finished?` itself stays: `fleet.rb:203`, `cli/watch.rb:393`, `cli/fleet_windows.rb:546` and `bench/session/lineages.rb:194` use it.

**Then the lifecycle plan,** which the user asked for now (answered question 13):

1. **The derivation from `workflow`, `move`, `IllegalMove`, and the "a lawful lifecycle" shared example.** Used by 2 lifecycles.
2. **The spawn lifecycle.**
   - Derive it from the marks the writers produce, with the map from record to event spelled out.
   - Replay every journal on hand through it as the acceptance test, including journals from actor runs.
   - The one-shot's edges are named by path.
   - Each reader is checked by the reader law that runs the real reader.
3. **Effects for the spawn shell.**
   - A lifecycle handler, separate from the tool gate.
   - The actor's marks as after effects, so the `UNTOLD` sentinel goes.
   - The intent is journaled before any irreversible effect, with the failure, cancel and crash table filled in for each effect.
   - `farewell`'s reap stays with the supervisor row.
4. **The epic issue lifecycle.** It names the legal moves the 3 writers check by hand, and each writer asks it. The fold stays as it is.
5. **`WrapUp`.** 3 states instead of 2 booleans, and its mailbox posts as effects.
6. **Planned work.** The chore-item table before the `TODOS.md` drain cards add their moves, and the sandbox-leave table when the next card touches those states.

**Which path raises.** The ruling covers replay: a whole-file rebuild raises `IllegalMove` with the record named. `Fleet` and `AgentStates` also run live, on `CLI::JournalTee`, where a raised sink loses a turn (`spawn_lifecycle.rb:104-106` says so). So a live reader reports an illegal record and keeps going, and only the replay raises. The user confirmed that reading on 2026-12-25.

**Outside `lib/`, as its own decision:** the Rust daemon's `RunPhase` enum, and the Ruby `Daemon::Registration` explicit state. Persisting runs is out for now, by the user's ruling.

How sure I am:

- High on the 3 defects and 2 deletions, each read in the code and checked by 2 reviews.
- High that a derived table and effects fit the frozen-record and Ractor model. Both libraries' tables ran inside a Ractor.
- Moderate on `workflow`'s long-term fit, given its slow upstream and the undocumented constructor.
- Moderate on whether 5 state maps earn their keep over 1 shared `terminal?` call. Only a law that runs the real readers makes them pay.

Things that would change it:

- If `workflow`'s undocumented constructor changes or the gem goes unmaintained, 1b (`state_machines` declaring) is the fallback.
- A change to a lifecycle's table needs its one-shot rewrite in the same plan, because replay raises.
- If the reader law doesn't earn its keep in the spawn work, a shared `terminal?` call is enough.

Sequencing with work in flight: the spec-suite clean-up plan holds `lib/lain/agent.rb`, `lib/lain/agent/*` and `spec/` until it closes, and heavy work runs under `suite.lock`. Every card here touches `spec/`, so the small fixes go first once that plan closes, each as its own card. "Small fixes" means small and independent, not "before the clean-up plan".

## Names

From the 2 naming passes, with the reason for each first choice:

- **`TransitionTable`, rather than `Lifecycle` or `Moves`.** `StatusFeed::SpawnLifecycle` reads 1 record, so it can't fold into a table, and `"lifecycle"` is already a journal field.
- **`move(state, event)` rather than `step`.** A projection's `step(record)` already means "answer the next projection". The record form is `move(record, event)`, which reads the state off the record.
- **`Move` for a table entry, and `IllegalMove` for the raise.** `Transition` collides with `Agent::Transition`, so a journaled record gets a lifecycle-specific name instead, such as `SpawnMoved`.
- **"Effects" for a move's side effects, if they're new `Lain::Effect` kinds.** That's the direction the user favoured when asking whether `Effect` is the better abstraction. The 2nd review prefers `actions`, because `Lain::Effect` is the tool-call word today. If the plan doesn't make them `Effect` kinds, use `actions`.
- **`RunPhase` for the Rust daemon's run state.** `RunState` already names 2 Ruby classes.
- **Keep `on_transition`, `NotBound` and `Rebound`.** All 3 already exist.
- **No `answered` mark.** It would change content-addressed bodies and cascade digests, and it hasn't been costed.

## Discarded options

- **AASM.** A 2nd state-machine gem with the same limits on frozen records.
- **Statesman.** It needs ActiveRecord.
- **enum_machine.** It's aimed at ActiveRecord.
- **`state_machines-activemodel`.** The ActiveModel classes here validate and then freeze.
- **Asking the gem's internals whether a move is legal.** The methods it would use aren't public API.
- **A `SimpleDelegator` decorator around frozen records.** It's about 40 times slower, can't be shared, and breaks when frozen.
- **Machine and middleware transformers,** the functor-like route. It was explored and spiked, and the user ruled against it on 2026-12-25. See "Explored, not taken".
- **Transformers that wrap `move` in a closure.** They can't be shared.
- **A fan-out `TransitionListener`.** It has 1 subscriber, and the effect stream replaces it.
- **Building transformers on `Middleware::Base`.** It's the wrong carrier.
- **Routing lifecycle effects through the tool `Middleware::Stack`.** The gate would try to approve a reap.

## Open questions

Answered on 2026-12-25:

1. **Should `Agent`'s transitions be journaled?** No, by the user.
2. **Should `Agent` move onto our model?** The user prefers an open-source library over reimplementing one. If a hand-written table were chosen, moving `Agent` onto it eventually would be acceptable. The library survey found 2 libraries that can declare, so a hand-written table isn't needed.
3. **Should `CacheColdConfirmed` exist?** No: nothing reads it, and `compaction_decision.cold` carries the same fact. Delete it.
4. **`Effect::ModelCall`?** Delete it. Its only plausible use is a shared middleware stack for out-of-loop calls, and `Backend::Tier` already provides that.
5. **Where do the sandbox leave states live?** In 4 stores (see "Sandbox leaves"). Declare a table when the next card touches them.
6. **The Rust daemon's run states?** See "The Rust daemon": a `RunPhase` enum is a cheap win, and run persistence is the real risk.
7. **Should `PriceTierGuard::Hold` keep its approval when rebound?** Its approval can't reach a bench lane (`carry: false`). The real leak is the shared verdict memo, with its fix in the recommendation.
8. **Which of `Chronicle`'s late binds are forced?** Only `start` and `Wiring`'s agent and switchboard slots.

9. **Which library declares?** `workflow`: the user accepted a 2nd gem.
10. **What should replay do with an illegal move?** Raise, by the user's ruling. A version that changes a table ships a one-shot rewrite of old sessions.
11. **Should the Rust daemon persist its runs?** Not now, by the user's ruling.
12. **Is `Oracle::Model`'s spend tally a double count beside `Tier::Paying`?** No. The budget is paid once per request, in `Tier::Paying#paid` (`cli/backend/tier.rb:80-86`), which also journals a `TurnUsage`. `Oracle::Model` sums the usage of the up to `ANSWER_ATTEMPTS` asks behind 1 answer (`oracle/model.rb:89-96`), and `Oracle::Recorded` stores that on `OracleAnswer` (`oracle/recorded.rb:121-124`). The same tokens are journaled at 2 grains, per request and per answer, and nothing pays twice. A reader must not add the 2. The bench's `decider_sweep/arms.rb:144-154` rebuilds `turn_usage` records from oracle answers, but only for its own fixtures.

13. **Build the lifecycle tables now, or when a card needs one?** Now, by the user's ruling: the lifecycle plan is written alongside the small fixes.
14. **Does "replay raises" cover the live readers?** No. Whole-file replay raises with the record named; a live reader on `JournalTee` reports the illegal record and keeps going.

Still open:

1. **Does the whole-file fold path change any projection's answer?** Deferred with that path.

## Sources

Files, at dd8fecb9b and 66b22870b:

- **Declared machine:** `lib/lain/agent/loop_machine.rb`, `lib/lain/agent/transition_listener.rb`, `lib/lain/agent.rb`, `docs/devs/agent-state-machine.md`.
- **Spawn:** `lib/lain/tools/subagent/actor.rb`, `lib/lain/tools/subagent/lineage.rb`, `lib/lain/tools/subagent/stops.rb`, `lib/lain/status_feed/spawn_lifecycle.rb`, `lib/lain/status_feed/fleet.rb`, `lib/lain/journal/projection/lineage.rb`, `lib/lain/journal/projection/agent_states.rb`, `lib/lain/agent_states.rb`, `lib/lain/supervisor.rb`, `lib/lain/cli/watch.rb`, `lib/lain/cli/epic_driver/issue_actor.rb`, `spec/lain/supervisor_spec.rb:1218`.
- **Effects and middleware:** `lib/lain/effect.rb`, `lib/lain/effect/handler.rb`, `lib/lain/effect/handler/{live,mock}.rb`, `lib/lain/agent/model_caller.rb`, `lib/lain/middleware.rb`, `lib/lain/middleware/wrap_up.rb`, `lib/lain/middleware/tripwire_stop.rb`, `lib/lain/tripwire/stops.rb`.
- **Algebra:** `lib/lain/approval/ladder.rb`, `spec/support/shared_examples/{monoid,meet_semilattice,monoid_homomorphism,incremental_fold,lawful_update}.rb`, `planning/specs/algebra-and-flip.md`.
- **Long-lived objects and construction:** `lib/lain/cli/{shutdown,conductor,switchboard,chronicle,wiring,human_replies}.rb`, `lib/lain/cli/backend/egress_hold.rb`, `lib/lain/compaction/cold.rb`, `lib/lain/approval/parked/queue.rb`, `lib/lain/agent/snapshot_slot.rb`, `lib/lain/provider/ollama.rb`, `lib/lain/bench/harness/confinement.rb`.
- **Epic:** `lib/lain/epic.rb`, `lib/lain/epic/{contracts,progress,scribe,advance,in_flight,issue_transition}.rb`, `lib/lain/forge/local_landing.rb`.
- **Records:** `lib/lain/review/session/replay.rb`, `lib/lain/plan/step.rb`, `lib/lain/plan/document.rb`, `lib/lain/session.rb:500`, `lib/lain/chores/{item,queue}.rb`, `lib/lain/sandbox/grants.rb`.
- **Plans:** `ROADMAP.md`, `planning/specs/{sandbox-first-boundary,ux-first-dogfood,review-queue-hud,lain-daemon,spec-suite-cleanup}.md`.

Web, read 2026-12-25:

- https://www.ruby-lang.org/en/news/2026/12/25/ruby-4-1-0-released/
- https://docs.ruby-lang.org/en/master/NEWS_md.html
- https://rubygems.org/gems/state_machines
- https://www.libhunt.com/compare-aasm-vs-state_machines
- https://dev.to/gsgermanok/understanding-state-machines-in-ruby-concepts-examples-the-best-gems-4gh9
- https://rubydoc.info/gems/enum_machine/file/README.md
- https://github.com/aasm/aasm
- https://doc.akka.io/reference/specify/catalog/data-integrity.html
- https://docs.proteanhq.com/concepts/internals/event-sourcing/
- https://hexdocs.pm/evoq/aggregates.html

Review: a panel critique (opus, read-only) on 2026-12-25. Its 4 blockers were checked in the code and folded in. Its claim about `forge/local_landing.rb:231` was checked and found wrong: that writer does check the current state.
