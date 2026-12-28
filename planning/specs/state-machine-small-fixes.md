# Small fixes from the state-machine research

status: done
head: c12be3b3d1fc11dda5c8c49718bff4fbe2edb6da
base: 16ba7ddf60a265a3ec19fd6ebb36aa027ea84467
commit-mode: orchestrator-commits
language: ruby
panel: Linus Torvalds, Jeremy Evans, Sandi Metz, Richard Schneeman, Aaron Patterson (the Ruby roster in
`~/.claude/reference/rosters.md`)

## Intent

The state-machine research (`planning/state-machines-research-2026-12.md`, "Recommendation") found 3 defects, 2
pieces of dead code and 3 places where a state is guarded by hand or by a `nil` check. This plan fixes them as 9
independent cards, ahead of the lifecycle-table plan (`planning/specs/lifecycle-tables.md`), which builds on a clean
`SpawnLifecycle`. It starts only after `planning/specs/spec-suite-cleanup.md` closes, because that plan has staged
edits in most of the spec files named here. It runs before `planning/specs/cli-placement.md`, because both edit
`cli/chronicle.rb`, `cli/wiring.rb`, `cli/watch.rb`, `cli/backend.rb`, `cli/epic_driver/issue_actor.rb` and
`status_feed/spawn_lifecycle.rb`, and this plan's cards are the smaller diffs.

## Grounding

- Date: 2026-12-25. SHA: `66b22870b` (HEAD of `main`).
- Method: read-only, in 2 rounds of reading the code, with `git grep` over `lib/`, `spec/`, `bench/`, `docs/` and
  `planning/qa/`. No spec was run, because the spec-suite clean-up plan was running suites on the box. Every runtime
  premise below was read, not probed. Each card's first failing spec is its probe.
- Files checked: `cli/epic_driver/issue_actor.rb`, `cli/epic_driver/factory.rb`, `cli/watch.rb`,
  `status_feed/spawn_lifecycle.rb`, `provider/http/price_tier_guard.rb`, `cli/backend.rb`,
  `bench/compaction_sweep/live.rb`, `bench/cli/compaction_sweep_flags.rb`, `tools/subagent/progress.rb`,
  `tools/subagent.rb`, `status_feed/fleet.rb`, `compaction/cold.rb`, `effect.rb`, `sensitivity/policy.rb`,
  `cli/wiring.rb`, `cli/chronicle.rb`, `provider/spool/null.rb`, `chores/queue.rb`, `chores/outcome.rb`,
  `journal/projection/lineage.rb`, `journal/projection/agent_states.rb` (all under `lib/lain/`).
- Where the research and the code disagreed, the code won:
  - `Chronicle` can build its spool eagerly. `ResponseWal` creates a file only through its `writer`
    (`provider/response_wal.rb:404-405`), and `landed` and `retire` check `File.exist?`. A panel probe ran every
    spool method on an eager `RelocatableSpool` and left no files. Only the no-journal-path case needs a null.
  - `Policy.unwrapped` recurses until the effect isn't an `Effect::Approval`, and an `Approval` always wraps a tool
    call. So after `ModelCall` goes, no effect in `lib/` names no tool. The guard in `denial` stays for the next
    kind, and the specs build their own kind to reach it.
  - The `Wiring` guard must sit at the top of `wire_agent`, because `chronicle.start` (`cli/wiring.rb:359`) runs
    before the `@agent` assignment (`:378`).
  - Nothing identifies a `Hold` binding today, so the price-tier card adds a generation to `Hold`.
  - Removing `|| finished?` drops `spec/lain/journal/projection/agent_states_spec.rb:125`, which pins reading
    sessions written before the `lifecycle` mark. The "old sessions disposable" ruling (2026-10-28) lets it go.

## Compatibility

| Surface | Verdict | Evidence |
|---|---|---|
| `Effect::ModelCall` | free to break | No production constructor (`effect.rb:66-68`); the gem is unpublished (`CHANGELOG.md` has only 0.1.0, no consumer under `~/dev`) |
| `Compaction::Cold`'s `journal:` and the `cache_cold_confirmed` record | free to break | No lib reader; `compaction_decision` already carries `cold:`; 2 QA scenarios and 1 doc paragraph change |
| Reading a completion with a `result` and no `lifecycle` mark | free to break | Every real journal on the box carries the mark (354 of 354 spawns); old sessions are disposable by ruling |
| `PriceTierGuard::Hold#bind` | free to break | Internal; callers are `cli/backend.rb:445` and `bench/compaction_sweep/live.rb:202-205` |
| Briefing text from `EarlierAttempts` | free to break | Read only by the next attempt's prompt |

## Spike findings

None. Each card is a small change whose first failing spec answers its open premise.

## Shared files

- `docs/devs/architecture.md`: T4 drops `CacheColdConfirmed` from the class list at `:2601`. The counts in that
  paragraph stay, because the warning under it says the stale figures are left unedited on purpose. T5 drops `ModelCall` at `:603`. Cards hand these back as diffs.
- `planning/qa/scenarios/rails-blog.md:390` and `planning/qa/scenarios/session-and-window.md:383` (T4).

## Rejected options

- **A private "unopened" null held in `Chronicle`'s `@spool`.** The eager spool is simpler and creates no file
  until a frame is written.
- **Deleting the guard in `Sensitivity::Policy#denial` with `ModelCall`.** It's unreachable today, but it's what stops
  the next effect kind from raising on the dispatch path. A raise there invites a `rescue` that fails open.
- **Moving `PriceTierGuard`'s verdict memo into `Hold`.** The `Hold` is shared by every guard a backend builds
  (`cli/backend.rb:416`), so 1 provider's verdict would suppress another's record.
- **A `Body` constant shared from `Watch::View`.** It's `private_constant` there. A constructor on `SpawnLifecycle`
  that takes a body Hash serves both readers.

## Open decisions

None.

## Dependency graph

```mermaid
flowchart LR
  T1
  T2
  T3
  T4 --> T6
  T6 --> T7
  T5
  T8
  T1 --> T9
```

T6 follows T4 because both edit `spec/lain/cli/wiring_spec.rb`. T7 follows T6 because both edit
`lib/lain/cli/chronicle.rb` and `spec/lain/cli/chronicle_spec.rb`. T9 follows T1 because both edit
`lib/lain/status_feed/spawn_lifecycle.rb` and its spec: T1 adds `SpawnLifecycle.from_body`, and T9 removes `UNMARKED`.

## Tasks

### T1: Count only a terminal mark as the end of an earlier attempt          [risk: medium]

**Depends on:** none
**Files:** `lib/lain/status_feed/spawn_lifecycle.rb`, `lib/lain/cli/epic_driver/issue_actor.rb`,
`lib/lain/cli/watch.rb`, `spec/lain/status_feed/spawn_lifecycle_spec.rb`,
`spec/lain/cli/epic_driver/issue_actor_spec.rb`, `spec/lain/cli/watch_spec.rb`
**Reuse:** `StatusFeed::SpawnLifecycle#terminal?`; the `Watch::View::Body` wrapper at `cli/watch.rb:337-338,393`,
which this card replaces with `SpawnLifecycle.from_body`.
**Shared-file wiring:** none
**Reachable from:** `CLI::EpicDriver::Factory` (`cli/epic_driver/factory.rb:686`) builds
`IssueActor::EarlierAttempts.new(journals: method(:attempt_records))`, over records from `SessionJournals.of`
(`:751`).

**Acceptance criteria**

```gherkin
Scenario: a paused actor is briefed as waiting, not as ended
  Given an earlier attempt whose actor wrote a "paused" lifecycle note and a paused run_interrupted record
  When the next attempt is briefed
  Then the briefing says it is waiting out a usage limit, not "run ended (paused)"

Scenario: a settled actor that was never stopped has no recorded stop
  Given an earlier attempt whose actor wrote "settled" and nothing after it
  When the next attempt is briefed
  Then the briefing reads the NO_STOP wording and the text of the newest turn under the task

Scenario: a settled actor whose task root was recorded before its spawn still briefs its last text
  Given an earlier attempt relaunched on an identical task, so its task root was journaled before this spawn,
    and whose actor wrote "settled" naming its head
  When the next attempt is briefed
  Then the briefing carries the settled note's last text, todos and answers, read from the note's head

Scenario: stopped and failed still end an attempt
  Given an earlier attempt whose actor wrote "stopped", and another whose one-shot wrote "failed"
  When each is briefed
  Then each reads as ended, with the mark named

Scenario: the lifecycle reads a raw body
  Given a body Hash {"lifecycle" => "failed"}
  When SpawnLifecycle.from_body reads it
  Then it is terminal and failed
```
Spec files: `spec/lain/cli/epic_driver/issue_actor_spec.rb`, `spec/lain/status_feed/spawn_lifecycle_spec.rb`

The real records come through `Factory#attempt_records`. At least 1 example drives `EarlierAttempts` with records
read by `SessionJournals.of` from a journal file the spec writes.

**Interface**

```ruby
# lib/lain/status_feed/spawn_lifecycle.rb
def self.from_body(body) # => SpawnLifecycle, reading a body Hash directly (Watch::View::Body goes)
```

`where_it_stopped` falls back to the settled note's head when `newest_below_task` finds nothing, as the pause branch
does with `walked || pause["head"]` (`issue_actor.rb:453-463`). The 2nd scenario is the case `issue_actor_spec.rb:2085`
covers for a stop.

The production entry is the `/implement-epic` chat command: `cli/command/surface.rb:232` builds `ImplementEpic`,
which reaches `EpicDriver::Factory`, and `issue_actor.rb:854` calls `EarlierAttempts`.

**Stop and report if:**
- `issue_actor_spec.rb:2038` ("reads an actor's stopped note, and walks from the head it names") or `:2008` stops
  passing for a reason other than the settled note no longer counting.
- The helper `ending?` at `issue_actor_spec.rb:1903` is used by an example that needs a lone `settled` to count.

### T2: Ask each price-tier binding about its own crossings          [risk: high]

**Depends on:** none
**Files:** `lib/lain/provider/http/price_tier_guard.rb`, `spec/lain/provider/http/price_tier_guard_spec.rb`,
`spec/lain/bench/compaction_sweep/live_spec.rb`
**Reuse:** `Hold#bind`'s `carry:` flag; the guard's `remember`.
**Shared-file wiring:** none
**Reachable from:** `CLI::Backend#price_tier_entry` (`cli/backend.rb:830-854`) builds each guard with
`hold: price_tier_hold`; `Bench::CompactionSweep::Live` (`bench/compaction_sweep/live.rb:202-205`) rebinds the
hold per lane.

**Acceptance criteria**

```gherkin
Scenario: a lane is asked about a body an earlier lane already sent
  Given a hold bound for lane 1, which approves a crossing for body B
  When the hold is bound for lane 2 with carry: false and the same guard sends body B
  Then lane 2's backstop is asked, and a price_tier_crossed record is journaled for lane 2

Scenario: a Faraday retry of the same body under one binding is still answered once
  Given a binding that approved body B
  When the same body is sent again under the same binding
  Then nothing is asked and nothing new is journaled
```
Spec files: `spec/lain/provider/http/price_tier_guard_spec.rb`, `spec/lain/bench/compaction_sweep/live_spec.rb`

**Interface**

```ruby
class Hold
  attr_reader :generation # Integer, bumped by each #bind
end
# PriceTierGuard keys @verdicts by [hold.generation, digest]
```

**Stop and report if:**
- A rebind with `carry: true` happens anywhere in `lib/`. Today only the bench lanes rebind, with `carry: false`.
  If one does, say whether its verdicts should cross the rebind.
- A chat binds the hold more than once in a normal run. Today a 2nd board raises `Rebound`.

### T3: Show the child agent's own iteration count on the fleet row          [risk: low]

**Depends on:** none
**Files:** `lib/lain/tools/subagent/progress.rb`, `spec/lain/tools/subagent/progress_spec.rb`,
`spec/lain/tools/subagent_spec.rb`
**Reuse:** `Agent#iterations` (`agent.rb:70-71`), read the way `cli/repl/ask.rb:192` reads it; the `measuring`
thunk already held in `@child`.
**Shared-file wiring:** none
**Reachable from:** `Tools::Subagent#reporting` (`tools/subagent.rb:500-502`) builds `Progress`;
`ChildBuilder#build` (`:2227`) calls `progress.measuring { child }`.

**Acceptance criteria**

```gherkin
Scenario: a 2nd ask of the same child shows that ask's count
  Given a child agent asked once for 4 iterations, then asked again to shorten its answer
  When the 2nd ask has paid for 2 iterations
  Then the fleet row reads 2 of the ceiling, the agent's own count

Scenario: the dispatch row has no agent yet
  Given a child that has not been built
  When the dispatch row is published
  Then it reads 0 iterations taken

Scenario: a real child asked twice shows each ask's own count
  Given a subagent dispatched through Tools::Subagent, whose answer is too long, so it is asked to shorten it
  When the 2nd ask pays for its 1st iteration
  Then the child_progress row read off the tee carries 1 iteration
```
Spec files: `spec/lain/tools/subagent/progress_spec.rb`, `spec/lain/tools/subagent_spec.rb` (the real-child scenario)

The example "counts one iteration per payment" (`progress_spec.rb:26`) goes, and the `Payments` comment in
`progress.rb` that says the count can run 1 behind the agent is rewritten. `Payments` stays only as the trigger.

**Stop and report if:**
- The oversized-answer re-ask (`subagent.rb:1065`) reuses the same `Agent` without re-seeding its count.
- The change needs an edit under `lib/lain/agent.rb` or `lib/lain/agent/`.

### T4: Delete the cache_cold_confirmed record nothing reads          [risk: low]

**Depends on:** none
**Files:** `lib/lain/compaction/cold.rb`, `lib/lain/cli/backend.rb`, `spec/lain/compaction/cold_spec.rb`,
`spec/lain/cli/wiring_spec.rb`, `spec/lain/bench/cli_spec.rb`, `spec/lain/bench/session_spec.rb`,
`spec/lain/compaction/source_spec.rb`, `spec/lain/seams/compaction_laundering_spec.rb`,
`spec/lain/seams/handoff_hud_count_spec.rb`, `spec/lain/seams/handoff_spec.rb`,
`spec/lain/seams/idle_compaction_spec.rb`, `spec/lain/seams/inherit_child_compaction_spec.rb`,
`spec/lain/session_record/replay_spec.rb`, `spec/lain/session_record/salvage_spec.rb`,
`spec/lain/session_spec.rb`, `spec/lain/skill/role_spawn_spec.rb`
**Reuse:** `compaction_decision`'s `cold:` field (`compaction/source.rb:853`).
**Shared-file wiring:** `docs/devs/architecture.md:2601` (drop the class name from the list; leave the counts);
`planning/qa/scenarios/rails-blog.md:390` (check `compaction_decision.cold`);
`planning/qa/scenarios/session-and-window.md:383` (tell `cold` from `presumed_cold` by the evidence before it: a
`compaction_decision` with `cold: true`, or a `turn_usage` with 0 cache-read on this provider, which has no TTL).
**Reachable from:** `CLI::Backend#compaction_source` (`cli/backend.rb:958-963`), the only lib constructor of
`Compaction::Cold`.

**Acceptance criteria**

```gherkin
Scenario: a zero cache-read still marks the cache cold, with no extra record
  Given a chat whose turn_usage reports 0 cached tokens
  When the next compaction decision is journaled
  Then it carries cold: true, and the journal holds no cache_cold_confirmed record
```
Spec files: `spec/lain/compaction/cold_spec.rb`, `spec/lain/cli/wiring_spec.rb`

**Stop and report if:**
- `git grep -n cache_cold_confirmed -- lib bench crates` finds a reader.
- A seam spec in Files asserts on the record rather than only passing `journal:`.

### T5: Delete Effect::ModelCall          [risk: medium]

**Depends on:** none
**Files:** `lib/lain/effect.rb`, `lib/lain/sensitivity/policy.rb`, `spec/lain/effect_spec.rb`,
`spec/lain/effect/handler_spec.rb`, `spec/lain/middleware/gate_spec.rb`, `spec/lain/middleware/sensitivity_spec.rb`,
`spec/lain/middleware/refuse_unpermitted_spec.rb`, `spec/lain/middleware/valid_input_spec.rb`,
`spec/lain/sensitivity/policy_spec.rb`, new `spec/support/bare_effect.rb`
**Reuse:** `Effect::Kind`, which a spec-only kind includes.
**Shared-file wiring:** `docs/devs/architecture.md:603` (drop `ModelCall`).
**Reachable from:** deleted code. The guard it leaves stays on `Sensitivity::Policy#denial`, reached through
`Middleware::Sensitivity` in every agent's `Middleware::Stack`.

**Acceptance criteria**

```gherkin
Scenario: the boundary refuses nothing, without raising, for an effect that names no tool
  Given a spec-only effect kind that includes Effect::Kind and is neither a tool call nor an approval
  When Sensitivity::Policy#denial reads it
  Then it answers nil and raises nothing

Scenario: the handler still refuses loudly an effect that is not a tool call
  Given the same spec-only kind
  When Effect::Handler::Live is asked to run it
  Then it raises UnhandledEffect
```
Spec files: `spec/lain/sensitivity/policy_spec.rb`, `spec/lain/effect/handler_spec.rb`, and the 4 middleware specs
in Files, whose "passes an effect that is not a tool call" examples switch to the spec-only kind.

`spec/support/bare_effect.rb` defines it: `BareEffect = Data.define { include Lain::Effect::Kind }`. The guard's
comment at `sensitivity/policy.rb:846-850` is reworded to name "an effect kind that names no tool", keeping its
fail-open reason. This card removes code with no red test. Its specs pin that the guard still holds.

**Stop and report if:**
- `git grep -n "Effect::ModelCall"` finds a use outside the Files after the edit.
- A middleware in Files asks the policy about every effect, the way `Gate` does for an `Approval`
  (`middleware/gate.rb:278`), so that the spec-only kind reaches it differently from how `ModelCall` did.

### T6: Refuse a 2nd wire_agent and a 2nd Chronicle#start          [risk: medium]

**Depends on:** T4
**Files:** `lib/lain/cli/wiring.rb`, `lib/lain/cli/chronicle.rb`, `spec/lain/cli/wiring_spec.rb`,
`spec/lain/cli/chronicle_spec.rb`
**Reuse:** the guard the comment at `cli/wiring.rb:364-377` describes as owed.
**Shared-file wiring:** none
**Reachable from:** `CLI::ChatLaunch` (`cli/chat_launch.rb:671`) calls `@wiring.run`, which calls
`wire_agent` (`cli/wiring.rb:302`), which calls `chronicle.start` (`:359`).

**Acceptance criteria**

```gherkin
Scenario: a 2nd wire_agent on the same wiring raises before any header is written
  Given a wiring that has wired its agent
  When wire_agent is called again
  Then it raises an error naming the wiring, and the session file holds 1 header

Scenario: a 2nd Chronicle#start raises
  Given a chronicle that has started
  When start is called again
  Then it raises, and no 2nd header is written
```
Spec files: `spec/lain/cli/wiring_spec.rb`, `spec/lain/cli/chronicle_spec.rb`

The guard is `raise AlreadyWired unless @agent.nil?` at the top of `wire_agent`, before `chronicle.start`. The comment
at `cli/wiring.rb:364-377` says the guard pushes `wire_agent` over `Metrics/AbcSize`, so the card extracts the
header-and-start step into a private method in the same commit, and the comment goes. The errors are
`CLI::Wiring::AlreadyWired` and `CLI::Chronicle::AlreadyStarted`, both under `Lain::Error`. `Chronicle::Null#start`
stays a no-op.

**Stop and report if:**
- `lib/lain/bench/hot_paths.rb:401-409` or `spec/journal_routing_discipline_spec.rb:83` calls `wire_agent` twice on
  1 wiring.
- A resume path starts a chronicle a 2nd time on purpose.

### T7: Build Chronicle's spool when the chronicle is built          [risk: medium]

**Depends on:** T6
**Files:** `lib/lain/cli/chronicle.rb`, `lib/lain/provider/spool/null.rb`, `spec/lain/cli/chronicle_spec.rb`,
new `spec/lain/provider/spool/null_spec.rb`
**Reuse:** `Provider::Spool::Null`; `RelocatableSpool`; `Paths.wal_for`.
**Shared-file wiring:** none
**Reachable from:** `CLI::ChatLaunch` (`cli/chat_launch.rb:89,217`) builds the chronicle with `Chronicle.for`;
`cli/wiring.rb:752-753` passes its spool to `backend.provider(spool:)`.

**Acceptance criteria**

```gherkin
Scenario: a chat with no journal path closes, relocates and retires a null spool
  Given a chronicle built with --no-journal
  When the chat syncs, promotes, records turns and closes
  Then nothing raises, and no file exists

Scenario: a chat that never spools creates no response log (pinning)
  Given a chronicle with a journal path whose spool was never written
  When the chat syncs, promotes, records turns and closes
  Then no .wal file exists
```
Spec files: `spec/lain/cli/chronicle_spec.rb` (keeps `:170`, `:223`, `:236`, `:388`, `:790` and `:1380` green),
`spec/lain/provider/spool/null_spec.rb`

`Chronicle#initialize` sets `@spool` to `RelocatableSpool.new(Paths.wal_for(journal_path))` when there's a path, and
to `Provider::Spool::Null.new` otherwise. `#spool` becomes a reader, and the 8 `@spool&.` call sites become plain
sends. `Spool::Null` gains `close`, `retire` and `relocate`. The 1st scenario is red today, because `Spool::Null`
lacks those 3 methods. The rest of the card is a refactor pinned by the existing specs.

**Stop and report if:**
- Constructing `RelocatableSpool` or `ResponseWal` touches the filesystem, so that a chronicle that never spools
  leaves a file.
- `Chronicle::Null#spool` has to change.

### T8: Refuse a chore outcome that is not an end state          [risk: low]

**Depends on:** none
**Files:** `lib/lain/chores/queue.rb`, `spec/lain/chores/queue_spec.rb`
**Reuse:** `Chores::Outcome#finished` (`chores/outcome.rb:9`), which answers only `:failed` or `:done`.
**Shared-file wiring:** none
**Reachable from:** `exe/lain:204` (`todos drain`), then `CLI::Todos` (`cli/todos.rb:19,39`) builds the `Runner`
and `Queue.at`; `Chores::Runner` (`chores/runner.rb:225-226`) calls `finish`.

**Acceptance criteria**

```gherkin
Scenario: finishing with a state that is not an end raises
  Given a claimed chore item
  When finish is called with outcome: :claimed
  Then it raises an error naming the item and the state, and the file is unchanged

Scenario: a drain still finishes its items
  Given a queue with 1 item that the runner lands
  When todos drain runs
  Then the item reads done
```
Spec files: `spec/lain/chores/queue_spec.rb`, `spec/e2e/todos_drain_spec.rb` (unchanged, must stay green)

**Stop and report if:**
- `Chores::Item` has an end state other than `:done` and `:failed` that a caller passes.

### T9: Delete the result-only reading of a finished spawn          [risk: low]

**Depends on:** T1
**Files:** `lib/lain/journal/projection/lineage.rb`, `lib/lain/journal/projection/agent_states.rb`,
`lib/lain/status_feed/spawn_lifecycle.rb`, `spec/lain/journal/projection/agent_states_spec.rb`,
`spec/lain/journal/projection/lineage_spec.rb`, `spec/lain/status_feed/spawn_lifecycle_spec.rb`
**Reuse:** `SpawnLifecycle#terminal?`.
**Shared-file wiring:** none
**Reachable from:** `Journal::Projection::Lineage` through `cli/watch/lineage_filter.rb:27` and
`bench/session/lineages.rb:170`; `Journal::Projection::AgentStates` through `agent_states/tracker.rb` (built at
`cli/chat_launch.rb:244`).

**Acceptance criteria**

```gherkin
Scenario: a child ends on its terminal mark
  Given a spawn whose completion carries lifecycle "stopped" and a result
  When the Lineage and AgentStates projections fold it
  Then both read it ended

Scenario: a completion with a result and no lifecycle mark does not end a child
  Given a completion that carries a result and no lifecycle
  When the projections fold it
  Then neither reads the child ended
```
Spec files: `spec/lain/journal/projection/agent_states_spec.rb` (replace the example at `:125` with the 2nd
scenario), `spec/lain/journal/projection/lineage_spec.rb`

`UNMARKED`, the line that sets `@unrecognized` to it, and the `#unrecognized` reader go, because no file in `lib/`
reads it. The class comment at `spawn_lifecycle.rb:17-18,43-46` is updated to match. `SpawnLifecycle#finished?` stays, because
`status_feed/fleet.rb:203`, `cli/watch.rb:393`, `cli/fleet_windows.rb:546` and `bench/session/lineages.rb:194` use
it.

**Stop and report if:**
- `git grep -n "unrecognized" -- lib` finds a reader of `#unrecognized`.
- `spec/fixtures/waits/agent_states.ndjson` holds a completion with a result and no mark.

## Integration checks

- `bundle exec rake pspec` under the suite lock, with the example count compared against the count before T1, less
  the examples the cards delete.
- `bundle exec rubocop` (never `-A`), `bin/zeitwerk-census`, and `bin/comment-census --check-tickets`.
- `git grep -nE "Effect::ModelCall|cache_cold_confirmed|CacheColdConfirmed|SpawnLifecycle::UNMARKED|:unmarked" -- lib spec docs`
  answers nothing.
- Manual: the 2 QA scenarios edited in T4, at the next `/manual-qa` round.

## Execution log

- Run started 2026-12-26. Base main at 16ba7ddf60a265a3ec19fd6ebb36aa027ea84467. No `lib/` file the cards touch changed since the Grounding SHA; 15 of the cards' spec files moved by a few lines in the spec clean-up, and the cited lines were re-checked (`issue_actor_spec.rb:2038`, `:1903`, `progress_spec.rb:26`, `agent_states_spec.rb:125` still hold).
- Start state: nothing staged; the user's 13 modified tracked files and the untracked planning paths left alone; worktree nyotes/implement-readiness at ~/w/ir left alone. Snapshots in the session scratchpad, smf/start-*.txt.
- Hook, agent checks, ratchet list, build outputs, locks and the wait-quiet pattern are unchanged from the sandbox-first run's log (planning/specs/sandbox-first-boundary.md, Execution log). Ruby 4.1.0.
- Landings hold `~/.local/state/lain/locks/suite.lock`, then `tmp/gate.lock` and `tmp/suite.lock`, with `LAIN_SUITE_LOCK_HELD=1` only for the landing's own hook.
- Worktree prefix: tmp/worktrees/smf-T<id>, branch card/smf-T<id>, TMPDIR=$HOME/tmp/lain/smf-T<id>.
- Memory 15 GB, 13 available, load 0.4 on 16 cores: at most 6 agents at once, landing counted as 1.
- No path needs user approval.

### Events
- 03:31 | T1 | started | cut at ffa97f985
- 03:31 | T2 | started | cut at ffa97f985
- 03:31 | T3 | started | cut at ffa97f985
- 03:31 | T4 | started | cut at ffa97f985
- 03:31 | T5 | started | cut at ffa97f985
- 03:31 | T8 | started | cut at ffa97f985
- 03:33 | T8 | handback | no wiring; review spawned (sonnet, low)
- 03:36 | T2 | handback | no wiring; review spawned (opus, high)
- 03:36 | T8 | review APPROVE (low; mutants all red) | landing
- 03:36 | T3 T4 | handback | wiring applied (T3: child_progress.rb comment scope add; T4: 3 doc lines); reviews spawned (sonnet, low)
03:44 | T8 | landed | a82872ec6
- 03:44 | T8 | landed a82872ec6 (suite green, runtime log 1588 files at 03:44)
- 03:44 | T5 | handback | wiring applied (architecture.md 2 lines); review spawned (sonnet, medium)
- 03:45 | T1 | handback | no wiring; review spawned (sonnet, medium), asked to rule on the unpinned settled-vs-pause order
- 03:48 | T5 | review APPROVE-WITH-FIXES (2 mechanical NITs: weak frozen assert + dup example, WHAT comment); sent to implementer, main verifies. 1 surviving mutant (Sensitivity#mark_run_later tool_call? guard) predates the card
- 03:49 | T5 | fixes verified by main (13-line spec/comment diff) | landing
- 03:49 | T4 | review APPROVE-WITH-FIXES: both QA wiring lines (plan-prescribed) were false: the idle prepare's own compaction_decision always carries cold: true, and only the last turn_usage decides. Main rewrote both from the reviewer's probe. NIT on wiring_spec cache_ grep skipped (pins the plan's no-extra-record clause)
- 03:49 | T3 | review APPROVE, 2 NITs (WHAT comment, structure-pinning stub); sent to implementer, main verifies
- 03:49 | T2 | review APPROVE-WITH-FIXES (opus high; 4 mutants killed; real qa-lain sweep probe confirms the defect at HEAD and the fix): seam example re-shaped to 2 lanes in 1 sweep (red shown), 3 spec/comment NITs. Ruling: generation key stays uniform over all verdicts (1 extra count per lane accepted). Sent to implementer, main verifies
03:52 | T5 | landed | 22fdc2f77
- 03:52 | T5 | landed 22fdc2f77 (suite green, runtime log 03:52)
- 03:52 | T4 | landing
- 03:53 | T3 | NITs verified by main | queued to land after T4
03:56 | T4 | landed | dfd6989f3
- 03:57 | T4 | landed dfd6989f3 (suite green)
- 03:58 | T2 | fixes verified by main (red shown with HEAD's guard) | queued
04:01 | T3 | landed | aab59946d
- 04:01 | T3 | landed aab59946d (suite green)
04:05 | T2 | landed | 575e853a8
- 04:05 | T2 | landed 575e853a8 (suite green)
- 04:05 | T6 | started | cut at 575e853a8
- 04:08 | T1 | review APPROVE-WITH-FIXES: settled-vs-pause order right but unpinned (order mutant green); 2 order examples + pause-head example, rename heard -> last_interim; sent to implementer with mutant reds, main verifies
- 04:08 | T6 | stopped: Wiring ClassLength 317/313 after the guard + extraction; by-path run refused by a zsh parse check. Ruled: error class to its own file, then try dropping the extraction if AbcSize clears; no limit raise without report. Re-send the run as a plain bash script
- 04:12 | T6 | (a) own-file error class 317, (b) no extraction 314 + AbcSize 23.28/22. Ruled: keep extraction, pay 4 lines by turning 2+ existing 1-body-line private methods in wiring.rb into endless defs; by-path run 11169 examples, 1 failure FleetWindows real-tmux 'reports the death even when the check runs right behind the open', green alone 76/0 (watch at landing)
- 04:12 | T1 | fixes verified by main (order examples red under each mutant) | landing
04:15 | T1 | landed | e7118efb5
- 04:15 | T1 | landed e7118efb5 (suite green)
- 04:15 | T9 | started | cut at e7118efb5
- 04:16 | T6 | endless defs don't fit 120 cols / Style/EndlessMethod refuses 2-line form; still 317/313. Asking the user: raise Max vs extract a collaborator from Wiring
- 10:45 | ruling | user: raise ClassLength to 317 for T6, own commit (rv) | landing rv
- 10:45 | T9 | handback; ruled scope add: lineages.rb completions skip mark-less (terminal? && finished?), red spec first
10:45 | rv | landed | d61ea7bf2
- 10:45 | rv | landed d61ea7bf2 | T6 worktree ff'd to it; T6 review spawned (sonnet, medium)
- 10:46 | T9 | scope add done (red Corrupt shown); review spawned (sonnet, low)
- 10:54 | T6 | review APPROVE-WITH-FIXES: order switchboard-before-header unpinned (swap mutant green; gap predates card), stale #wire_agent names in #switchboard comment; sent, main verifies. FleetWindows failure judged unrelated; watch at landing
- 10:56 | T6 | fixes verified by main (order spec red on the swap) | landing
- 11:01 | T6 | landed d61ea7bf2 (suite green, FleetWindows did not recur)
- 11:01 | T6 | hook red: 47342 examples, 1 failure: frontend/input_pane_spec 'takes nothing back when nothing was ever drawn' (pane thread outlived its example); worktree re-cut from patch-T6.diff after main removed it too early
- 11:03 | T9 | review APPROVE-WITH-FIXES: finished? doc invites result-only reading back, answered? predicate, completion_record? gate still result-only (small substantive); sent with reds, narrow re-check by same reviewer after
- 11:03 | T6 flake | alone green 105/0; base 3 of 3 green at worker seed 53710; running 3 in the card's tree
- 11:04 | T6 flake | card tree 3 of 3 green at seed 53710: neither reproduces. Recorded by name at close-out (toolchain-traps known flakes): 'Lain::Frontend::InputPane when the chat says nothing is published takes nothing back when nothing was ever drawn' (pane thread outlived its example, load ~14 at the time). Relanding T6
11:08 | T6 | landed | 50c418726
- 11:08 | T6 | landed 50c418726 (suite green)
- 11:08 | T7 | started | cut at 50c418726
- 11:09 | T9 | re-check APPROVE (answered?=finished? mutant 3 red) | landing
11:12 | T9 | landed | a27d7a505
- 11:12 | T9 | landed a27d7a505 (suite green)
- 11:23 | T7 | handback | no wiring; review spawned (sonnet, medium)
- 11:29 | T7 | review APPROVE-WITH-FIXES (14 mutants red; real exe/lain chat probes: no .wal without a frame): delete the --no-journal example (Chronicle::Null never reaches the spool), 2 doc fixes, Null#relocate deleted as unreachable; sent, main verifies
- 11:29 | T7 | reviewer's real-chat probe ignored ANTHROPIC_BASE_URL and sent 2 requests with a fake key to api.anthropic.com (refused, invalid x-api-key); told to the user
- Deferred (outside this plan): exe/lain chat with no LANG crashes at lib/lain/skill/catalog.rb:96, invalid byte sequence in US-ASCII (found by the T7 reviewer)
- 11:29 | T7 | fixes verified by main | landing
11:33 | T7 | landed | c12be3b3d
- 11:33 | T7 | landed c12be3b3d (suite green)

### Close-out

- All 9 cards landed, plus 1 config commit by the user's ruling: T8 a82872ec6, T5 22fdc2f77, T4 dfd6989f3, T3 aab59946d, T2 575e853a8, T1 e7118efb5, ClassLength 317 d61ea7bf2, T6 50c418726, T9 a27d7a505, T7 c12be3b3d. Every landing ran the full suite in its hook, green.
- Integration checks on c12be3b3d: the absence grep finds nothing; `bundle exec rubocop` clean over 3327 files; `bin/zeitwerk-census` and `bin/comment-census --check-tickets` report 0. Example count (`LAIN_SLOW=1 rspec --dry-run`): 47348 on HEAD against 47328 on base, +20 net from the cards' new examples less the 3 they deleted.
- Scope adds, each ruled in the main session: T3 rewords the `child_progress.rb` comment; T9 skips a mark-less completion in `bench/session/lineages.rb` too, through `SpawnLifecycle#answered?`; T7 deletes `Spool::Null#relocate`, which nothing could reach.
- Plan gaps: both QA lines T4 prescribed were false (the idle prepare writes its own `cold: true`), rewritten from the reviewer's probe; T6 assumed the extraction paid for the guard, but `Wiring` sat at the limit, so `Metrics/ClassLength` went to 317 in its own commit.
- 1 flake, recorded by name in `docs/devs/toolchain-traps.md`: `Lain::Frontend::InputPane when the chat says nothing is published takes nothing back when nothing was ever drawn`.
- Deferred, outside this plan: `exe/lain chat` with no `LANG` set crashes at `lib/lain/skill/catalog.rb:96` (invalid byte sequence in US-ASCII).
- Manual pass owed: the 2 QA scenarios T4 edited, at the next `/manual-qa` round.
- Left behind and stopped: 5 `lain-daemon` processes from the T7 reviewer's real-chat probe. Worktrees and branches match the start of the run.
