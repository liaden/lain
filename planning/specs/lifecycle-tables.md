# Lifecycle tables: declared with workflow, run as frozen tables

status: done
head: 1a826e534a87f8797c015d43eae5454f7ffb5400
base: ecef2d97f565173be485e76da483ae453c385879
commit-mode: orchestrator-commits
language: ruby
panel: Linus Torvalds, Jeremy Evans, Sandi Metz, Richard Schneeman, Aaron Patterson (the Ruby roster), with Philip
Wadler and Conal Elliott from the category-theory roster for T3 (`~/.claude/reference/rosters.md`)

## Intent

Lifecycles in `lib/` keep their legal moves as hand-written guards: sentinels, `||=`, and a status check before each
write. Each lifecycle's readers also keep their own vocabulary. This plan declares 3 lifecycles (the spawn, the epic
issue and the chore item) with the `workflow` gem, and runs each as a frozen, Ractor-shareable table with a pure
`move`. The writers ask the table, a whole-file rebuild raises on a move the table refuses, and a spec checks the
real spawn readers against the table. The user asked for this now rather than when a card needs it (2026-12-25). The
design and its rulings are in `planning/state-machines-research-2026-12.md`, "Option 1a" and "Recommendation".

Order against the other 2 plans from the same research:
1. `planning/specs/state-machine-small-fixes.md` closes first. Its T1 adds `SpawnLifecycle.from_body`, its T9
   removes the result-only reading of a finished spawn, and its T8 adds the chore guard that T8 here replaces.
2. Then `planning/specs/cli-placement.md`.
3. Then this plan, because T5 and T6 here edit files that plan moves or rewrites.

## Rulings that bound this plan (2026-12-25)

- An open-source library declares the tables, and a 2nd gem is fine, so it's `workflow`. `state_machines` stays on
  `Agent`.
- A whole-file rebuild raises `IllegalMove` on an illegal move, with the record named. A live reader reports the
  record and keeps going. In this plan the only whole-file rebuild is `Bench::Session::Lineages` (T4), and the only
  live reader that folds through a table is `lain watch` (T5). `Fleet` and `AgentStates` aren't routed through the
  table. Every caller of `Epic::Progress.fold` is live, so epics get the write-side check only (T7). A version that changes a table ships a one-shot rewrite of old sessions in the same plan.
- `Agent`'s transitions are not journaled.
- No new journal mark. The spawn table's `answered` state is a table state read from records that exist today, so
  record bodies and digests don't change.

## Grounding

- Date: 2026-12-25. SHA: `66b22870b` (HEAD of `main`).
- Method: read-only: 1 subagent pass, a panel review that ran plain-ruby probes against `lib/`
  (`/home/tara/tmp/lain/claude-1000/s/043649546737/scratchpad/lifeplan-review-marks.rb`), and a throwaway fold over
  the 12 session journals on this box (`sm_mark_pairs.rb` in the same scratchpad). The fold found 354 spawns: 327 went
  `launched` to `stopped` with a result, 26 to `failed`, and 1 actor spawn was `launched` with no later mark. No
  journal here holds `settled` or `paused`, so the actor's edges come from the code, and T2 runs the real `Actor` in
  its spec to produce them.
- Spike, re-run: a standalone `Workflow::Specification.new` with `meta:` can be made shareable and read inside a
  Ractor, at `workflow` 3.1.1 (`sm_libs/spikes/verify_mine.rb`). Events read as `spec.states[from].events[name].first`.
- What the code does, which shaped the cards:
  - A one-shot spawn record carries no `launched` mark. Only the actor passes it (`tools/subagent.rb:249` against
    `:465`).
  - `Actor#run` (`tools/subagent/actor.rb:220-223`) processes 1 prompt and parks. Nothing signals `@park`, and `tell`
    only posts a note. So an actor answers at most once, after any number of pauses.
  - `EndingNotRecorded` (`tools/subagent/lineage.rb:158`, written by `OneShot#lost` at `:381-396`) is its own
    journal type, `ending_not_recorded`. It carries the ending that was being written (`failed` or `stopped`), and it
    can follow a completion that did land (when `questions_consumed` refused). The rebuild never sees it, because
    `Projection::Lineage#step` takes only `Telemetry::Message`. A live reader on the tee sees it as `kind :message`.
  - `Bench::Session::Lineages.from` (`bench/session/lineages.rb:135-138`) folds nothing unless some record carries a
    one-shot `result`. Actor-only sessions are never rebuilt there.
  - `Epic::InFlight` is at-least-once by design (`epic/in_flight.rb:15-18`): 2 processes can both write pending to
    in_flight. `Epic::Progress` starts from the document's statuses, not from the journal (`epic/progress.rb:136-142`).
  - `Graph#ready` selects only `pending` issues (`epic/graph.rb:126-131`), so `QaGate`'s release moves pending to done.
  - `AgentStates#ended_as` (`journal/projection/agent_states.rb:203-205`) reads the previous state as well as the
    record.
  - `causal_parents` is a sorted, deduplicated set (`ext/lain/src/event.rs:409-412`), not an ordered list. A rule
    keyed on its 1st member drops 169 of the box's 353 marks. The right rule is `include?`, as `Followed#with` does
    (`journal/projection/lineage.rb:33`). Under it, the box folds to 327 answered, 26 failed and 1 launched.
  - The spawn readers really do differ by writer shape. A 2nd-round probe ran the real readers: an actor's stop is
    `done` in `FleetWindows` and `stopped` in `Fleet`, and `AgentStates` reads any ending as `done` or `stopped` by
    whether a non-paused `run_interrupted` record came first. What every reader agrees on, on every probed path, is
    whether the spawn has ended.
  - `EndingNotRecorded` has no digest, no reader folds it on the rebuild path, and `OneShot#finished` closes before
    its write, so nothing is lost after an answer (`lineage.rb:335-339,361-366`). `Fleet` sees it live and reads the
    spawn failed, while `Lineage` and `AgentStates` read it unended. That divergence is real, but out of this plan:
    see "Known divergences".
  - Every caller of `Epic::Progress.fold` is live: `epic/in_flight.rb:44`, `forge/local_landing.rb:164,249`,
    `cli/epic_driver/factory.rb:227,576`, `epic/advance.rb:94`, `frontend/neovim/status_view.rb:64` and
    `cli/epic.rb:278`. At `local_landing.rb:249` a raise would come after the merge landed, and lose the `done`
    transition.
  - `Bench::EpicMetrics` counts a transition from `done` as rework (`bench/epic_metrics.rb:40-58`), and
    `spec/lain/arm/epic_spec.rb:210,224` builds `done` to `pending`. The box's epic journals hold only `pending` to
    `in_flight` (44 records).
  - `workflow` 3.1.1 accepts an event naming an undeclared state, and silently replaces the events of a state declared
    twice (`lifeplan2-workflow.rb`).
  - `Chores::Queue#finish` raises `Taken` when an item's line changed under it (`chores/queue.rb:14,71-77`), which is
    also what a human editing `TODOS.md` mid-run produces.

## Compatibility

| Surface | Verdict | Evidence |
|---|---|---|
| Spawn, issue and chore record bodies | must keep | Live session files; no card changes a body |
| Rebuilding old sessions | must keep, with the one-shot rewrite rule | T2's acceptance and the integration replay fold every journal on hand |
| `lain.gemspec` dependencies | free to break | Unpublished gem; adding `workflow` is the user's ruling |
| `Tools::Subagent::Actor`, `Epic::Scribe`, `Chores::Queue` internals | free to break | Internal |

## Spike findings

| Question | Result | Evidence |
|---|---|---|
| Can a `workflow` spec carry per-event data and be read inside a Ractor? | Yes, at 3.1.1 | `verify_mine.rb` prints `workflow spec shareable: true` |
| Does `state_machines` carry per-event data? | No: an `effects:` option becomes extra states | the same script |
| Does a one-shot whose `questions_consumed` write fails journal a 2nd ending? | Yes: `message failed`, then `ending_not_recorded(failed)` | `lifeplan-review-marks.rb` |
| Does `Lineages` rebuild a file with no one-shot result? | No: 0 lineages | the same script |
| Does a rule on the 1st causal parent find each spawn's marks? | No: 184 of 353 | `lifeplan2-journals.rb` |
| Do the real readers agree on more than "has it ended"? | No | `lifeplan2-readers.rb` |

## Shared files

- `lain.gemspec` and `Gemfile.lock` (T1).
- `docs/devs/architecture.md`: T1 adds a short "Lifecycle tables" section, and T2, T7 and T8 each add 1 line naming
  their table.

## Rejected options

- **Effects or actions on each move.** Every spawn edge would carry the same `[:mark]`, and nothing would read it.
  Add them with the 1st card that reads them.
- **A lifecycle handler interpreting effects.** The spawn's only effect is writing its mark, and `farewell`'s reap is
  a rule about a supervisor row.
- **The "a lawful lifecycle" shared example.** A generator drawn from the table and checked against the same table
  can't fail, and "whole equals 2 parts" holds for any fold. Each table's spec pins its edges as a literal list
  instead, and the law that can fail is T2's replay of the real writers' output plus T3's run of the real readers.
- **A `WrapUp` table.** Its 2 booleans have no reader and no journal record.
- **A sandbox-leave table.** Declare it when the next card touches those states; none is planned.
- **Moving `Agent` onto `workflow`.** Needs its own plan: `LoopMachine`'s hooks, the `TransitionListener`,
  `Arm::DualLedger::Planner` and the `state_machines-mermaid` drift spec.
- **Routing `Fleet` and `AgentStates` through the table on the live path.** T3's law keeps them in agreement with the
  table on whether a spawn has ended. On the live path, only `lain watch` folds through the table (T5).
- **A law that maps each reader's whole vocabulary onto the table's states.** The readers differ by writer shape on
  purpose (see Grounding), so such a map can't be written. T3 checks the 1 thing they all agree on.
- **Raising on an illegal epic transition during `Progress.fold`.** Every caller is live, and 1 runs after a merge.
  The write-side check stops new illegal records instead.
- **`lost_failed` and `lost_stopped` events.** No reader on the rebuild path folds `ending_not_recorded`.
- **The functor-style machine transformers.** Explored and not taken, by the user's call.

## Known divergences, out of scope

- A one-shot whose completion message failed to write leaves only an `ending_not_recorded` record. `Fleet` reads the
  spawn failed, and `Lineage` and `AgentStates` read it unended. Making them agree means teaching the rebuild path a
  record type it doesn't read today, which is its own decision.

## Open decisions

None.

## Dependency graph

```mermaid
flowchart LR
  T1 --> T2
  T2 --> T3
  T2 --> T4
  T4 --> T5
  T2 --> T6
  T1 --> T7
  T1 --> T8
```

T3, T4 and T6 all follow T2, which declares the spawn table, and edit different files: T3 a new spec, T4
`journal/projection/lineage.rb` and `bench/session/lineages.rb`, T6 `actor.rb`. T5 follows T4 because it reads the
illegal moves T4's projection records.

## Tasks

### T1: Add the workflow gem and a frozen TransitionTable read from it          [risk: high]

**Depends on:** none
**Files:** `lain.gemspec`, `Gemfile.lock`, new `lib/lain/transition_table.rb`, new `spec/lain/transition_table_spec.rb`
**Reuse:** the spike's `Workflow::Specification.new` block; `Lain::Error`.
**Shared-file wiring:** `docs/devs/architecture.md` (a short "Lifecycle tables" section)
**Reachable from:** `exe/lain consolidate`, then `cli/consolidate.rb:177`, then `Bench::Session::Lineages.read`,
then `Journal::Projection::Lineage.over`, then `SpawnMoves::TABLE.move` (T2 declares it, T4 calls it). The card lands
before its callers, and its spec drives it directly.

**Acceptance criteria**

```gherkin
Scenario: a legal move answers the next state
  Given a table declared with pending --start--> in_flight
  When move(:pending, :start) is asked
  Then it answers :in_flight

Scenario: an illegal move raises and names what it was given
  Given the same table
  When move(:done, :start, subject: "issue 3", at: "blake3:ab12") is asked
  Then it raises IllegalMove naming "issue 3", :done, :start and "blake3:ab12"

Scenario: an edge is found by its 2 ends
  Given the same table
  When event_for(:pending, :in_flight) is asked
  Then it answers :start, and event_for(:done, :in_flight) raises IllegalMove naming :done and :in_flight

Scenario: a table is fully frozen and shareable
  Given any table built from a spec
  Then Ractor.shareable?(table) is true

Scenario: a spec whose event names an undeclared state is refused
  Given a spec whose event transitions_to a state it never declares
  When TransitionTable.declare is called
  Then it raises, naming the event

Scenario: a state declared twice is refused
  Given a spec that declares the same state in 2 blocks
  When TransitionTable.declare is called
  Then it raises, naming the state, rather than keeping only the 2nd block's events

Scenario: a state with no way in is allowed, and initial must be declared
  Given a spec that declares abandoned with no event into it, and initial: :pending
  When TransitionTable.declare is called
  Then it builds, and declaring it with initial: :nowhere raises

Scenario: the gem's undocumented standalone constructor still reads as expected
  Given a Workflow::Specification built standalone
  When its states and events are read
  Then each event's transitions_to is the declared state
```
Spec file: `spec/lain/transition_table_spec.rb`

`spec.add_dependency "workflow", "~> 3.1.1"` goes in the gemspec, with a reason comment like its neighbours'. The
standalone constructor is undocumented, so a minor release may change it, and the last scenario is what catches that.
`declare` wraps the block so that a 2nd `state` call for the same name raises, because `workflow` itself replaces the
events silently. The `Workflow::Specification` is a local inside `declare` and isn't kept. `initial:` names the
initial state explicitly and must be a declared state; the order of declaration doesn't matter.

**Interface**

```ruby
module Lain
  class TransitionTable
    class IllegalMove < Lain::Error
      attr_reader :subject, :state, :event, :to, :at # event is nil for an edge check, to is nil for a move
    end

    def self.declare(initial:, &block) = ...
    def initial = ...
    def states = ...                          # frozen Array of Symbols
    def edges = ...                           # frozen Array of [from, event, to], for each table's pinning spec
    def legal?(state, event) = ...
    def move(state, event, subject: nil, at: nil) = ...         # => Symbol, or raises IllegalMove
    def event_for(from, to, subject: nil, at: nil) = ...        # => Symbol, or raises IllegalMove
  end
end
```

**Stop and report if:**
- `bundle install` resolves a version other than 3.1.x, or `workflow` pulls in a runtime dependency.
- Requiring `workflow` defines a top-level constant other than `Workflow`.
- `Lain::Error` is not the base that `spec/error_taxonomy_discipline_spec.rb` expects for a new error.

### T2: Declare the spawn table from the records the writers write          [risk: high]

**Depends on:** T1
**Files:** new `lib/lain/tools/subagent/spawn_moves.rb`, `lib/lain/status_feed/spawn_lifecycle.rb`,
new `spec/lain/tools/subagent/spawn_moves_spec.rb`, `spec/lain/status_feed/spawn_lifecycle_spec.rb`,
new `spec/support/spawn_records.rb`, new `spec/fixtures/spawn_marks/one_shot_paths.ndjson`
**Reuse:** `StatusFeed::SpawnLifecycle.from_body`, from the small-fixes plan; `TransitionTable.declare`; the actor
fixtures in `spec/lain/tools/subagent/actor_spec.rb`.
**Shared-file wiring:** `docs/devs/architecture.md` (1 line naming the table)
**Reachable from:** `SpawnMoves::TABLE` is built when its file loads. Its production callers are T4's
`Journal::Projection::Lineage` and T6's `Tools::Subagent::Actor`.

Which record moves which spawn: a `:message` record whose `causal_parents` include the spawn's digest, applied once
per record digest. `Followed#with` already uses `include?` (`journal/projection/lineage.rb:33`), but doesn't dedupe: a
redelivered record is appended again. T4 adds the dedupe, as a set of seen digests on `Followed`, because `moves?` is
stateless. The spawn record
itself sets the initial state. A resume's `:spawn` that cites an earlier spawn, a nested spawn's marks, an
`ending_not_recorded` record, and a note with no `lifecycle` move nothing.

| Record | Event |
|---|---|
| `settled` note (`actor.rb:248`) | `settled` |
| `stopped` with a `result` (`lineage.rb:112-117`) | `answered` |
| `stopped` without a result (`actor.rb:195`; `lineage.rb:270-273,335,374`) | `stopped` |
| `paused` note (`actor.rb:270-277`; `lineage.rb:320-328`) | `limited` |
| `failed` (`actor.rb:251,284`; `lineage.rb:267-273,335,374`) | `raised` |
| anything else | no event |

```ruby
TABLE = TransitionTable.declare(initial: :launched) do
  [:launched, :paused].each do |from|
    state(from) do
      event :settled, transitions_to: :settled
      event :answered, transitions_to: :answered
      event :stopped, transitions_to: :stopped
      event :limited, transitions_to: :paused
      event :raised, transitions_to: :failed
    end
  end
  state(:settled) do
    event :stopped, transitions_to: :stopped
    event :raised, transitions_to: :failed   # the settled note's own write raised
  end
  state(:answered)
  state(:stopped)
  state(:failed)
end
```

**Acceptance criteria**

```gherkin
Scenario: every recorded one-shot path folds without raising
  Given spec/fixtures/spawn_marks/one_shot_paths.ndjson, the lifecycle records of real one-shot spawns
  When each spawn's records are mapped to events and folded through SpawnMoves::TABLE
  Then none raises, and each ends answered, stopped or failed

Scenario: a real actor's paths fold without raising
  Given a Tools::Subagent::Actor run in the spec 3 ways: paused twice, resumed, answered, then stopped;
    paused, then its probes exhausted; and paused, then stopped
  When the records each run journaled are folded through SpawnMoves::TABLE
  Then none raises, and they end stopped, failed and stopped

Scenario: a mark is found whichever way the digests sort
  Given a spawn whose digest sorts after its child's head in the mark's causal_parents
  When the mark is folded
  Then it moves the spawn

Scenario: an ending_not_recorded record moves nothing
  Given a spawn, a failed message, then an ending_not_recorded carrying failed
  When they are folded
  Then the spawn ends failed, moved only by the message

Scenario: a mark after a terminal one raises
  Given a spawn whose records are failed, then stopped
  When they are folded
  Then it raises IllegalMove naming the spawn digest, :failed, :stopped and the stopped record's digest

Scenario: the table's edges are the ones declared
  Given SpawnMoves::TABLE
  When its edges are listed
  Then they equal the literal list in the spec
```
Spec file: `spec/lain/tools/subagent/spawn_moves_spec.rb`

`SpawnLifecycle` gains a `mark` reader that answers the record's lifecycle mark as a Symbol, or nil, so `event_of`
can tell `settled`, `paused` and `launched` apart. `spec/support/spawn_records.rb` builds each path's records through the
real writer methods (`Lineage#spawn`, `#message`, `#ended`, `#note` and `OneShot#recording`) into a capturing journal,
so no record shape is written by hand. T3 uses it too.

The fixture keeps the journal's own shape (`type`, `kind`, `digest`, `from`, `to`, `correlation`, `causal_parents`,
and `payload` holding only `lifecycle` and, where present, `result: "x"`). `Telemetry.read` needs `from`, `to` and
`correlation` to rebuild a message, and doesn't re-verify the digest, so trimming `payload` is safe, copied from 1 spawn of each path in the box's journals. It's read
through `Telemetry.read`, so `event_of` is tested on the same values the readers get. It has no message text, no task
and no tool output.

**Interface**

```ruby
module Lain::Tools::Subagent::SpawnMoves
  TABLE = TransitionTable.declare(initial: :launched) { ... }
  def self.event_of(record) = ... # record: a Telemetry::Message or an Ext::Event; => Symbol, or nil
  def self.moves?(record, spawn_digest) = ... # the "which record moves which spawn" rule above
end
```

**Stop and report if:**
- Any record in the box's journals (`~/.local/state/lain/**/sessions/*.ndjson`) folds to an `IllegalMove`. Report its
  shape. The ruling then requires a one-shot rewrite card, which this plan doesn't have.
- An actor can write a `paused` note after its `stopped` farewell, for example when a quota wait resumes after stop.
  The table then needs an edge, and the card reports which.

### T3: Check that every spawn reader agrees with the table on whether a spawn has ended          [risk: medium]

**Depends on:** T2
**Files:** new `spec/lain/tools/subagent/spawn_readers_law_spec.rb`
**Reuse:** `spec/support/spawn_records.rb` (T2); `SpawnMoves::TABLE`; the readers' public entry points:
`StatusFeed::Fleet#completed` (`status_feed/fleet.rb:113-120`), `Journal::Projection::Lineage.over`,
`Journal::Projection::AgentStates.over`, `CLI::Watch::View#lines`, `CLI::EpicDriver::IssueActor::EarlierAttempts#call`
and `CLI::FleetWindows#observe_close`. The 2nd-round probe `lifeplan2-readers.rb` drives 4 of them.
**Shared-file wiring:** none
**Reachable from:** the spec suite. Each reader is built the way its production caller builds it.

**Acceptance criteria**

```gherkin
Scenario: every reader agrees with the table on whether the spawn has ended
  Given every path through SpawnMoves::TABLE with at most 2 pauses, written in each writer shape the path allows
    (actor or one-shot; with or without a non-paused run_interrupted before the ending)
  When each real reader reads those records
  Then each reader reads the spawn ended exactly when the table's state is answered, stopped or failed

Scenario: the readers that name failure agree with the table on it
  Given the same paths
  When Fleet, FleetWindows, EarlierAttempts and Watch::View read them
  Then each reads the spawn failed exactly when the table's state is failed

Scenario: a reader that disagrees fails and says where
  Given a reader that reads paused as ended
  Then the law fails, naming the reader, the path, the writer shape and the 2 answers
```
Spec file: `spec/lain/tools/subagent/spawn_readers_law_spec.rb`

What each reader calls an ended spawn (`done`, `stopped`, `failed`, or `complete?` true) is its own vocabulary, and
the law doesn't pin it. `AgentStates` reads any ending as `done` or `stopped`, so it's in the 1st scenario and not the
2nd.

**Stop and report if:**
- A reader disagrees with the table on whether a spawn ended, on a path the writers produce. That's a bug: report it,
  and don't encode it.

### T4: Raise IllegalMove when a whole-file rebuild meets an illegal spawn move          [risk: high]

**Depends on:** T2
**Files:** `lib/lain/journal/projection/lineage.rb`, `lib/lain/bench/session/lineages.rb`,
`spec/lain/journal/projection/lineage_spec.rb`, `spec/lain/bench/session/lineages_spec.rb`,
`spec/lain/friction/report_spec.rb`, `spec/lain/grader/tool_call_index_spec.rb`
**Reuse:** `SpawnMoves.moves?`, `.event_of` and `TABLE.move`; `Lineages.read`'s existing path prefix for `Corrupt`.
**Shared-file wiring:** none
**Reachable from:** `exe/lain` (`consolidate`, `improve`, `friction`), then `cli/consolidate.rb:177` (or
`cli/friction.rb:30`, `cli/improve.rb:76,310`), then `Bench::Session::Lineages.read`, then `Lineages#initialize`
(`bench/session/lineages.rb:170`), then `Journal::Projection::Lineage.over`.

**Acceptance criteria**

```gherkin
Scenario: a rebuild from a whole file raises on an illegal move, naming the file
  Given a closed session file with a one-shot answer, and a 2nd spawn whose records go failed, then stopped
  When Bench::Session::Lineages.read folds it
  Then it raises IllegalMove naming the file's path, the spawn digest, :failed, :stopped and the record digest

Scenario: the live fold keeps the last legal state and records the illegal move
  Given the same records stepped one at a time through Journal::Projection::Lineage#step
  When the stopped record arrives
  Then the spawn stays failed, and the projection lists that record as an illegal move

Scenario: a redelivered record moves nothing
  Given a spawn's stopped record stepped twice
  Then the 2nd step changes nothing and records no illegal move
```
Spec files: `spec/lain/bench/session/lineages_spec.rb`, `spec/lain/journal/projection/lineage_spec.rb`

`Followed` gains a `state` member, moved by `TABLE.move` for each record that `SpawnMoves.moves?` admits. `.over(...,
strict: true)` raises. `#step` stays lenient: it keeps the last legal state and adds the `IllegalMove` it would have
raised (subject, state, event, at) to an `illegal` list. `Lineages.read` rescues `IllegalMove` and re-raises it with
the file path, as it does for `Corrupt`. `Lineages.recorded_in` (`friction/report.rb:131`,
`grader/tool_call_index.rb:44`) reaches the same `initialize`, so it raises too, and its spec says so.

**Interface**

```ruby
class Journal::Projection::Lineage
  def self.over(records, strict: false) = ... # strict: true raises IllegalMove on a refused move
  def illegal = ...                           # => frozen Array of TransitionTable::IllegalMove, in arrival order
  Followed = Data.define(..., :state, :seen)  # state: the table state; seen: frozen Set of record digests applied
end
```

**Stop and report if:**
- Another whole-file caller of `Journal::Projection::Lineage.over` exists besides `bench/session/lineages.rb`. List
  it, because the ruling says it raises too.
- `tripwire/marks.rb:142`'s use of `Followed#with` changes outcome.

### T5: Have lain watch report an illegal spawn move and keep following          [risk: medium]

**Depends on:** T4
**Files:** `lib/lain/cli/watch/lineage_filter.rb`, `lib/lain/cli/watch.rb`, `spec/lain/cli/watch/lineage_filter_spec.rb`,
`spec/lain/cli/watch_spec.rb`
**Reuse:** the `illegal` list T4 adds to the lineage projection; `LineageFilter`'s `on_shadowed` callback, the
existing way it reports.
**Shared-file wiring:** none
**Reachable from:** `CLI::Watch#initialize` (`cli/watch.rb:61`) builds the `LineageFilter`
(`cli/watch/lineage_filter.rb:27`).

**Acceptance criteria**

```gherkin
Scenario: lain watch reports an illegal move once and keeps following
  Given lain watch following a session file
  When the watched spawn's records go failed, then stopped, then a later message of the same spawn arrives
  Then the watch prints 1 line naming the spawn, :failed and :stopped, and goes on to show the later message
```
Spec files: `spec/lain/cli/watch/lineage_filter_spec.rb`, `spec/lain/cli/watch_spec.rb`

The filter takes an `on_illegal` callback beside `on_shadowed`, and `Watch` prints it as a notice line, read from the
`IllegalMove` values T4 keeps. An illegal move is reported exactly when `admit?` is true for its record, so
resumed and grandchild spawns under the anchor are reported with their own subject, and a spawn the watch isn't showing
stays silent. This is the
live-reader half of the ruling. `Fleet` and `AgentStates` aren't routed through the table (see "Rejected options").

**Stop and report if:**
- `LineageFilter` follows more than 1 anchor, so that 1 illegal move would be reported more than once.

### T6: Let the actor ask the spawn table instead of its sentinels          [risk: high]

**Depends on:** T2
**Files:** `lib/lain/tools/subagent/actor.rb`, `spec/lain/tools/subagent/actor_spec.rb`
**Reuse:** `SpawnMoves::TABLE.move`.
**Shared-file wiring:** none
**Reachable from:** `Tools::Subagent` builds an `Actor` for a role with `actor: true` (`Actor.new` at
`tools/subagent.rb:383`).

**Acceptance criteria**

```gherkin
Scenario: an actor whose failed farewell write raised does not later say stopped
  Given an actor whose turn hits its ceiling, and whose failed note's write raises
  When it is stopped
  Then it journals no stopped mark

Scenario: an actor whose told_failed write raised does not later say stopped (pinning)
  Given an actor whose told_failed write raises
  When it is stopped
  Then it journals no stopped mark, and the supervisor still reads it failed

Scenario: a pause that arrives after stop writes nothing
  Given a stopped actor whose quota wait then resumes and would note a pause
  When the pause note is due
  Then nothing is journaled

Scenario: a settled actor whose settled write raised is failed (pinning)
  Given an actor whose settled note's write raises
  When the actor handles the failure
  Then the parent is told of the failure, and a later stop journals nothing

Scenario: stopping twice writes 1 farewell, and a tell after stop raises Stopped (pinning)
  Given a settled actor
  When it is stopped twice, then told something
  Then 1 stopped mark is journaled, and the tell raises Stopped
```
Spec file: `spec/lain/tools/subagent/actor_spec.rb`

The 1st scenario is red today: in the `Response::Failed` and `Budget::Exceeded` clause (`actor.rb:249-252`), a raising
`failed` write leaves `@farewell` nil, and `stop` then journals `stopped` for a failed child (probe
`lifeplan3-actor.rb`: `launched, stopped`). The pause-after-stop scenario changes behavior too. The 2nd and 4th
scenarios already pass, pinned by `actor_spec.rb:763-808` ("never sends a stopped note for a child that failed") and
the `told_failed` path. The last is pinned by `actor_spec.rb:802` and the stop specs.

Order: the actor asks the table and moves its state first, then writes the mark. If the write raises, the state has
already moved, so a failed write can't leave room for a later `stopped`. The `UNTOLD` sentinel (`actor.rb:146`) and
`@farewell ||=` (`:195`) go. `@stopped` stays, meaning "stop was called", because `supervisor_spec.rb:1227` expects a
crashed row to read `[:stopped]` after stop while its state stays failed. A move the table refuses for a live actor
is a no-op, not a raise. `NotLaunched` and `Stopped` stay as the errors `tell` and `ask` raise.

**Stop and report if:**
- `spec/lain/supervisor_spec.rb:1218` or `:1227` changes outcome.
- The 2nd scenario can't occur, because nothing can note a pause after stop. Then drop it, and say why in the report.

### T7: Check each epic issue move against an issue table when it's written          [risk: high]

**Depends on:** T1
**Files:** new `lib/lain/epic/issue_moves.rb`, `lib/lain/epic/scribe.rb`, new `spec/lain/epic/issue_moves_spec.rb`,
`spec/lain/epic/scribe_spec.rb`
**Reuse:** `Epic::IssueTransition`; `Epic::Scribe#issue_moved` (`epic/scribe.rb:56-57`); the status constants
(`epic.rb:34`); `TransitionTable#event_for`.
**Shared-file wiring:** `docs/devs/architecture.md` (1 line)
**Reachable from:** the 3 writers, all through `Epic::Scribe#issue_moved`: `Epic::InFlight` (`epic/in_flight.rb:44-48`),
`Forge::LocalLanding` (`forge/local_landing.rb:229-231`) and `CLI::EpicDriver::QaGate` (`qa_gate.rb:200-201`).

`issue_moved(from:, to:)` builds the `IssueTransition` first, which checks the record's shape (so
`spec/lain/epic/scribe_spec.rb:49-53`'s `ArgumentError, /to_status/` still fires), then asks
`IssueMoves::TABLE.event_for(from, to)`, then writes. The edges:

| From | Event | To |
|---|---|---|
| pending | `start` | in_flight |
| in_flight | `land` | done |
| pending | `release` | done (the QA gate) |
| done | `reopen` | pending (counted as rework by `Bench::EpicMetrics`) |

`abandoned` is declared with no edge into it, because it comes from the epic document. A duplicate start from 2
processes journals `pending` to `in_flight` twice, so it needs no edge of its own.

**Acceptance criteria**

```gherkin
Scenario: writing a move the table does not have raises, and nothing is journaled
  Given a scribe
  When it is asked to move an issue from done to in_flight
  Then it raises IllegalMove naming the issue id, :done and :in_flight, and the journal is unchanged

Scenario: 2 processes that both start the same issue each journal their move (pinning)
  Given 2 scribes that both move the same issue from pending to in_flight
  Then both moves are journaled, and Epic::Progress reads the issue in_flight

Scenario: the issue table's edges are the 4 above (pinning)
  Given IssueMoves::TABLE
  When its edges are listed
  Then they equal the 4 in the table above
```
Spec files: `spec/lain/epic/issue_moves_spec.rb`, `spec/lain/epic/scribe_spec.rb`; `spec/lain/arm/epic_spec.rb`
(`:210,224`, unchanged, must stay green)

`Epic::Progress.fold` doesn't raise on an edge outside the table. Every caller is live (see Grounding), so it is the
live-reader half of the ruling, and the write-side check is what keeps new records legal. `in_flight.rb`'s and
`local_landing.rb`'s own checks stay, as their callers' early answers ("nothing moved", `NotInFlight`).

**Stop and report if:**
- A writer in `lib/` passes a `from:` and `to:` pair outside the 4, for example a reopen with a different target.
- `Bench::EpicMetrics` reads a transition the table refuses at write, so that its input can no longer be produced.

### T8: Check chore claims and finishes against an item table          [risk: medium]

**Depends on:** T1
**Files:** new `lib/lain/chores/item_moves.rb`, `lib/lain/chores/queue.rb`, new `spec/lain/chores/item_moves_spec.rb`,
`spec/lain/chores/queue_spec.rb`
**Reuse:** `Chores::Outcome#finished`; the outcome guard the small-fixes plan adds to `Chores::Queue#finish`, which
this table replaces; `Taken`, which stays.
**Shared-file wiring:** none
**Reachable from:** `exe/lain:204` (`todos drain`), then `CLI::Todos` (`cli/todos.rb:19,39`), then `Chores::Runner`
(`chores/runner.rb:225-226`), then `Chores::Queue`.

| From | Event | To |
|---|---|---|
| open | `claim` | claimed |
| abandoned | `claim` | claimed |
| claimed | `done` | done |
| claimed | `failed` | failed |

**Acceptance criteria**

```gherkin
Scenario: finishing with an outcome the table has no edge for raises
  Given a claimed item
  When finish is called with outcome: :claimed
  Then it raises IllegalMove naming the item, :claimed and :claimed, and the file is unchanged

Scenario: an item whose line changed under the run still raises Taken (pinning)
  Given a claimed item whose TODOS.md line a human edited
  When finish is called
  Then it raises Taken, as today

Scenario: the item table's edges are the 4 above (pinning)
  Given ItemMoves::TABLE
  When its edges are listed
  Then they equal the 4 in the table above
```
Spec files: `spec/lain/chores/item_moves_spec.rb`, `spec/lain/chores/queue_spec.rb`, `spec/e2e/todos_drain_spec.rb`
(unchanged, must stay green)

The events are named after the outcomes `Chores::Outcome#finished` answers (`:done`, `:failed`), so `finish` asks
`TABLE.move(item.state, outcome)` with no map. `live?` and `Taken` keep guarding "is this still my line". The table
guards which state the line may move to, and `takeable?` becomes `TABLE.legal?(state, :claim)`, so the claim edges
aren't kept twice.

**Stop and report if:**
- `Chores::Queue` has a move besides claim and finish, for example releasing a stale claim. Read `chores/queue.rb`
  in full before declaring the table.

### F1: Wait for the chat's stderr before the never-binds stall is asserted          [risk: low]

**Depends on:** none (added during the run: a repeat flake in T4's landing hook)
**Files:** `spec/lain/seams/input_pane_socket_spec.rb`, `docs/devs/toolchain-traps.md` (retire the name)
**Shared-file wiring:** none
**Reachable from:** the spec suite.

"a chat fed by an input pane fails a chat that never binds with the stage it was in and the chat's stderr, not the
watchdog" gives the chat 0.5 s, then expects the `Stalled` message to carry the chat's stderr. Under suite load the chat
has not yet written "no socket yet" when the 0.5 s ends, so the message holds an empty stderr. It went red in a CLI
placement landing hook (recorded 2026-12-28) and again in T4's, at seed 4096, green alone each time.

```gherkin
Scenario: the stall is asserted only once the chat has said why
  Given a chat that writes "no socket yet" to stderr and never binds
  When the spec waits until the chat's stderr holds that line, then awaits the bound stage briefly
  Then it raises Stalled naming "bound" and carrying "no socket yet", whatever the load
```
Spec file: `spec/lain/seams/input_pane_socket_spec.rb`

No wall-clock threshold is loosened: the wait that can lose the race becomes a wait on the chat's own output. The
example moves from the known-flake list to the retired list in `docs/devs/toolchain-traps.md`, with the fix.

## Integration checks

- `bundle exec rake pspec` under the suite lock, with the example count compared against the count before T1.
- `bundle exec rubocop`, `bin/zeitwerk-census`, and `bin/comment-census --check-tickets`.
- `bin/hot-path-bench --record` 3 times at a load under 2, then `--check`, because T6 sits on the subagent path.
- A replay of every session journal on the box through `SpawnMoves`, using a throwaway script over the raw records
  and not `Lineages`, because `Lineages` skips files with no one-shot result. None may raise, and the end states must
  match the counts in Grounding (327 answered, 26 failed, 1 launched on 2026-12-25, plus any spawns since). A raise
  means a one-shot rewrite is owed before this plan closes.
- `Ractor.shareable?` holds for `SpawnMoves::TABLE`, `IssueMoves::TABLE` and `ItemMoves::TABLE`, each in its card's
  spec.
- Manual: an epic run with 1 orchestrator actor that's paused by a usage limit and resumed, with `lain watch` over its
  session.

## Execution log

- Run started 2026-12-29. Base main at ecef2d97f565173be485e76da483ae453c385879, after the state-machine small fixes
  and CLI placement runs closed. Since the Grounding SHA 66b22870b, 5 of the cards' `lib/` files changed by a few lines
  (`bench/session/lineages.rb`, `chores/queue.rb`, `cli/watch.rb`, `journal/projection/lineage.rb`,
  `status_feed/spawn_lifecycle.rb`); `actor.rb`, `epic/scribe.rb` and `lain.gemspec` did not. `SpawnLifecycle.from_body`
  and the chore outcome guard are in. Cited line numbers are leads; find code by name.
- Start state: nothing staged; the user's 13 modified tracked files and untracked planning paths left alone; worktree
  nyotes/implement-readiness at ~/w/ir left alone. Snapshots in the session scratchpad, lct/start-*.txt.
- Hook, agent checks, ratchet list, build outputs, locks and the wait-quiet pattern are unchanged from the sandbox-first
  run's log (`planning/specs/sandbox-first-boundary.md`, Execution log). Ruby 4.1.0. Landings hold
  `~/.local/state/lain/locks/suite.lock`, then `tmp/gate.lock` and `tmp/suite.lock`.
- `workflow` is not installed on the box; T1's `bundle install` fetches it.
- Worktree prefix: tmp/worktrees/lct-T<id>, branch card/lct-T<id>, TMPDIR=$HOME/tmp/lain/lct-T<id>.
- Memory 15 GB, 13 available, load 1.0 on 16 cores: at most 6 agents at once, landing counted as 1.
- No path needs user approval.

### Events
- 08:03 | T1 | started | cut at 9bdf8511e (opus)
- 08:10 | T1 | implemented (load-error red / 12 green, ratchets 1267 green); doc wiring applied; review started (opus, high)
- 08:15 | T1 | review APPROVE-WITH-FIXES (DSL drops dup events, if:, hooks silently -> ruled refuse; 5 mutants survive; error classes; gemspec reason); fix round 1 sent
- 08:18 | T1 | fix round 1 done (28 ex, 13 red -> 0); doc wiring revised; second review started
- 08:20 | T1 | second review APPROVE-WITH-FIXES, mechanical only (state meta, event option allowlist, scope-reset pin, event_for pin, nested state, doc list); fix round 2 sent
- 08:25 | T1 | fix round 2 verified by main (R7 and M7 mutants now red, 11 and 1); landing
- 08:28 | T1 | landed | e241fa2b5
- 08:29 | T1 | landed e241fa2b5 (suite green)
- 08:29 | T2 | started | cut at e241fa2b5
- 08:29 | T7 | started | cut at e241fa2b5
- 08:29 | T8 | started | cut at e241fa2b5
- 08:32 | T8 | implemented (queue_spec 36 red 2, item_moves load error / 1440 green, e2e 3 green); doc wiring applied; review started (medium)
- 08:35 | T7 | implemented (scribe_spec 16 red 1, issue_moves load error / 4143 green); doc wiring applied; review started (opus, high)
- 08:36 | T8 | review APPROVE (departure to found.state ruled correct); nits 1-3 sent; nit 4 (IllegalMove names nil event as an edge check, T1 file) deferred
- 08:38 | T8 | fix round verified by main (live? and initial mutants red); landing
- 08:40 | T2 | implemented (spawn_moves load error, spawn_lifecycle 31 red 1 / 2170 green; box replay 327/26/1, 0 illegal); doc wiring applied; review held until T8 landing ends
- 08:48 | T8 | landed | a3237abf7
- 08:48 | T8 | landed a3237abf7 (suite green)
- 08:48 | T2 | review started (opus, high)
- 08:49 | T7 | review APPROVE-WITH-FIXES (QaGate in-flight release is the land edge, comment it; real-scribe QaGate example added to qa_gate_spec, scope addition ruled by main); fix round sent
- 08:54 | T7 | fix round 1 done (qa_gate example red under no-land mutant 22/1); doc line wired at landing; landing
- 08:59 | T7 | landed | 44db2b016
- 08:59 | T7 | landed 44db2b016 (suite green)
- 09:02 | T2 | review APPROVE-WITH-FIXES (one_shot swallows writer errors, kind guard unpinned, WHAT comments, note shape, BY_MARK name); stop 2 ruled: no edge, T6 uses rev_pause_race after_landing as its red; finding 5 (double event_of) deferred to T4; fix round sent
- 09:06 | T2 | fix round 1 done (3 new examples red then green, 2173 green); landing with main-side doc wiring
- 09:10 | T2 | landed | 8507486b9
- 09:10 | T2 | landed 8507486b9 (suite green)
- 09:10 | T3 | started | cut at 8507486b9
- 09:10 | T4 | started | cut at 8507486b9
- 09:10 | T6 | started | cut at 8507486b9
- 09:18 | T3 | implemented (law red under stubbed helper 5/1, reader mutant 5/2; 1287 green); review started (medium)
- 09:19 | T4 | implemented (4 specs 132 red 7 / 2297 green; box 12 files 0 illegal; appended pair raises with path); review started (opus, high)
- 09:20 | T6 | implemented (actor_spec 45 red 2: ceiling launched,stopped; pause race stopped,paused / 3386 green); review started (opus, high)
- 09:22 | T3 | review APPROVE-WITH-FIXES (SHAPES name inverted, 2 WHAT comments, written/stopped names); 17 reader mutants all red; no red-before-code possible for a spec-only card, ruled acceptable; fix round sent
- 09:23 | T3 | fix round verified (renames, 5 green); landing
- 09:30 | T3 | landed | 6cd470776
- 09:30 | T3 | landed 6cd470776 (suite green)
- 09:37 | T6 | review APPROVE-WITH-FIXES; ruled: stop re-writes an unlanded failed mark (no table move), actor internals private; turn-after-stop ordering pinned; comments; fix round 1 sent (second review owed)
- 09:38 | T4 | review APPROVE (11 mutants killed; real CLI exits 1 naming the file; box 0 illegal); ruled: drop seen for owners, derive ENDED, rename helper; strict kept; fix round sent
- 09:40 | T4 | fix round verified (seen dropped, ENDED derived; mutants red 21/1 and 21/3); landing
- 09:48 | T4 | landing hook red: input_pane_socket_spec 'fails a chat that never binds...' (seed 4096; 47466 ex, 1 failure); repeat of the known flake (toolchain-traps.md); green alone at seed; F1 queued (0.5s wall-clock wait, against the no-wall-clock ruling); re-landing
- 09:56 | T4 | 2nd landing hook red: 62_approval_spec 'does not let the first empty's clock close the window...' (seed 32448); green alone; 3/3 green on base and on card tree; new name, recorded; re-landing
- 09:59 | T4 | landed | a20d6090f
- 09:59 | T4 | landed a20d6090f (suite green)
- 10:00 | T5 | started | cut at b3cff48e9
- 10:00 | F1 | started | cut at b3cff48e9
- 10:00 | T6 | fix round 1 done (failed-mark rewrite red 46/2, turn-after-stop red; 3386 green); second review started
- 10:04 | T5 | implemented (77 red 4 / 2250 green; real watch drive shows notice then later message; 1 anchor); review started (medium)
- 10:04 | F1 | implemented (delayed-stderr copy red 1/1, fixed 0; file 3x 26 green); review started (low)
- 10:08 | T5 | review APPROVE-WITH-FIXES (8 mutants red; synthetic grandchild example replaced by a real resumed spawn); fix round sent
- 10:08 | F1 | review APPROVE; WHY comment added by main; landing
- 10:12 | T6 | second review APPROVE-WITH-FIXES, 1 substantive (stop during an in-flight failed write journals the failed mark twice); ruled: re-write after @task.stop/wait, accept landed-then-raised duplicate (rebuild dedupes), accept 0 marks when both writes raise; fix round 2 sent, third review owed
- 10:13 | F1 | landed | bdb3fd7b9
- - 10:13 | F1 | landed bdb3fd7b9 (suite green)
- 10:14 | F1 | landed bdb3fd7b9
- 10:14 | T6 | fix round 2 stopped (reorder fixes 2 of 4 in-flight cases; after_landing pair cannot be told from never-landed); ruled: accept the pair, pin it against the strict rebuild's dedupe; continued
- 10:15 | T5 | fix round verified (resumed-spawn example red under anchor-only mutant 14/1); landing
- 10:19 | T5 | landed | 81931a31e
- - 10:19 | T5 | landed 81931a31e (suite green)
- 10:29 | T5 | landed 81931a31e
- 10:29 | T6 | fix round 2 done; worktree predated T4 (strict: missing), so re-cut as lct-T6b at 81931a31e with the 2 files copied (unchanged on main); 166 green there; third review started
- 10:38 | T6 | third review APPROVE-WITH-FIXES (landed-then-raised is a 2nd duplicate shape; ruling extended to raised or cancelled, 1 pinning spec; 12 mutants red); fix round 3 sent
- 10:39 | T6 | fix round 3 done (pinning example, 167 green); landing from lct-T6b
- 10:43 | T6b | landed | 1a826e534
- - 10:43 | T6b | landed 1a826e534 (suite green)

### Close-out, 2026-12-29

- Landed: all 8 cards, plus 1 fix card. F1 made the input pane's never-binds example wait on the chat's own stderr,
  after it went red in a 2nd landing hook; no threshold moved.
- Integration checks at 1a826e534, on a quiet box:
  - `rake pspec`: 47,480 examples, 0 failures, 11 pending, against 47,392 before T1.
  - `bin/zeitwerk-census`: 0 in every tier. `rubocop`: 3,355 files, no offenses. `bin/comment-census --check-tickets`:
    0 unclassified.
  - The box replay through `SpawnMoves` (`~/.local/state/lain/**/sessions/**/*.ndjson`, 12 files; the plan's
    `**/sessions/*.ndjson` misses 3 files that hold no spawns): 327 answered, 26 failed, 1 launched, 0 illegal. No
    one-shot rewrite is owed.
  - `Ractor.shareable?` holds for `SpawnMoves::TABLE`, `IssueMoves::TABLE` and `ItemMoves::TABLE`, each in its spec.
  - `bin/hot-path-bench`, 3 records at a load under 2 and `--check`: every row in. The 2 rows that fail,
    `request_guarded_1000000` (about 8.7 ms against 5.49) and `wire_ready` (about 73 ms against 17.1), fail on the CLI
    placement run's base too and predate this run. No ceiling was raised.
- Where the landed code differs from the cards' text, by review ruling:
  - T1's `declare` also refuses every DSL shape the gem would keep or drop in silence: guards, meta, action blocks,
    callbacks, unknown event options, and nested or doubled states and events.
  - T4 dedupes a redelivered record through the projection's existing owners index; `Followed` has no `seen` set.
  - T6: a failed mark whose write never landed is sent again once the task has stopped, so the spawn reads failed
    and not running. A mark that landed and then raised or was cancelled can land twice with 1 digest, which the
    rebuild dedupes. The actor's internals are private, and the 2nd `process` example went with them.
  - T7: the QA gate also releases an in-flight checkpoint, through the `land` edge.
  - T8: `finish` asks the table about the line as read under the lock, not the caller's item.
- Flakes: 1 recorded by name in `docs/devs/toolchain-traps.md` (the nvim approval window's first-empty clock), and
  1 retired with F1.
- Deferred, not cards:
- IllegalMove#refused reads a nil event as an edge check ("no edge from :claimed to nil"); no production path reaches it (T8 review nit 4).
- Plan T8 prose says TABLE.move(item.state, outcome); the landed code asks the line as read under the lock (found.state), ruled correct in review.
- Plan's session glob **/sessions/*.ndjson misses sessions/<project-hash>/*.ndjson; use **/sessions/**/*.ndjson in T4 and the Integration replay (T2 hand-back).
- IssueMoves reopen edge has no writer in lib/; only the literal edge list pins it (T7 review nit 4). Plan T7 prose names release as the QA gate's only edge; it also uses land from in_flight.
- SpawnMoves.moves? and event_of read each moving record twice; a single event_for(record, spawn) would fold it (T2 review finding 5, offer to T4).
- Archived QA state dirs under ~/tmp (Sep to Oct 2026) hold ~26 spawns with illegal sequences (duplicate spawn digests, pre-Twins); disposable by ruling; keep T4 and the Integration replay off them.
- Actor#stop: when the stopped write raises, @task.stop is never reached and the fiber stays live; a 2nd stop returns nil (pre-existing, T6 review NIT 4). Fix: cancel the task in an ensure around the farewell write.
- 3 copies of the failed-then-stopped session builder in report_spec, tool_call_index_spec and lineages_spec; spec/support/spawn_records.rb is the home (T4 review NIT 4).
- With LANG unset, consolidate, improve and friction die in Journal.parse with Encoding::InvalidByteSequenceError (pre-existing, seen in T4 review).
- improve --if-friction turns any Lain::Error, now IllegalMove too, into false and exits 0 silently (existing design, T4 review).
- lain watch never admits a real grandchild spawn (Lineage#spawn writes from: the child's root turn, which Journal::Projection::Lineage#joined does not follow), so nested spawns under a watched child are not shown; lineage_filter_spec.rb ~line 80 uses the same synthetic from (pre-existing, T5 review).
- T5 notice names table events (:raised, :limited) beside record lines that show marks (failed, paused) (T5 review NIT 2).
- actor_spec.rb reader_states and its 4 helpers restate SpawnReadersLaw's helpers in spawn_readers_law_spec.rb; 1 copy belongs in spec/support (T6 second review NIT 2).
- An actor whose failed mark's write raises twice journals no ending; readers read it running while the supervisor reads failed (accepted in T6 fix round 2).
- A stop that cancels an actor after its failed record landed but before told returns journals the failed record twice, same digest; rebuild dedupes it, lain watch's View prints it twice (accepted in T6 fix round 2).
- For a duplicate failed pair, Subagent::Log appends the note twice and the parent's Projection#pending lists it twice until 1 commit consumes both by digest (accepted cost of the pair, T6 third review).
- Owed to the user: the manual pass, an epic run with 1 orchestrator actor paused by a usage limit and resumed,
  with `lain watch` over its session.
