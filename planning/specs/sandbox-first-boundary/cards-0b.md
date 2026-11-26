# Stage 0b: recording, orchestration, critique rule, diverge_at, friction agent

Part of `planning/specs/sandbox-first-boundary.md`. Read that file first: it holds the rules, shared files, rulings and the Execution log for every card here. A dashed node in the graph is a card in another card file or a QA gate.

## Dependency graph

```mermaid
flowchart LR
  T1:::ext
  T5:::ext
  T26:::ext
  T28:::ext
  T44:::ext
  T51:::ext
  T54:::ext
  T65:::ext
  T67:::ext
  T68:::ext
  T69:::ext
  T125:::ext
  T70
  T26 --> T71
  T70 --> T71
  T67 --> T72
  T71 --> T72
  T78 --> T72
  T1 --> T73
  T51 --> T73
  T69 --> T73
  T71 --> T73
  T72 --> T73
  T75 --> T73
  T77 --> T73
  T78 --> T73
  T26 --> T74
  T51 --> T75
  T71 --> T75
  T76
  T77
  T67 --> T78
  T79
  T74 --> T80
  T81
  T82
  T83
  T44 --> T84
  T54 --> T84
  T5 --> T85
  T84 --> T85
  T87 --> T85
  T65 --> T86
  T87
  T88
  T88 --> T89
  T89 --> T90
  T93 --> T90
  T90 --> T91
  T90 --> T92
  T91 --> T92
  T96 --> T92
  T99 --> T92
  T93
  T94
  T93 --> T95
  T94 --> T95
  T93 --> T96
  T95 --> T96
  T26 --> T97
  T68 --> T97
  T94 --> T97
  T95 --> T97
  T26 --> T98
  T28 --> T98
  T94 --> T98
  T96 --> T99
  T97 --> T99
  T98 --> T99
  T70 --> Q4
  T71 --> Q4
  T72 --> Q4
  T73 --> Q4
  T74 --> Q4
  T75 --> Q4
  T76 --> Q4
  T77 --> Q4
  T78 --> Q4
  T79 --> Q4
  T80 --> Q4
  T81 --> Q4
  T82 --> Q4
  T83 --> Q4
  T84 --> Q4
  T85 --> Q4
  T86 --> Q4
  T87 --> Q4
  T88 --> Q4
  T89 --> Q4
  T90 --> Q4
  T91 --> Q4
  T92 --> Q4
  T93 --> Q4
  T94 --> Q4
  T95 --> Q4
  T96 --> Q4
  T97 --> Q4
  T98 --> Q4
  T99 --> Q4
  T82 --> Q9
  T87 --> Q9
  T95 --> Q9
  T96 --> Q9
  T97 --> Q9
  T98 --> Q9
  T125 --> Q9
  Q4 --> Q9
  classDef ext stroke-dasharray: 4 3
```

## Tasks

### T70: Add the CallContext value with its Origin, a NONE null object and lawful updates          [risk: medium]

**Depends on:** none
**Files:**
- create `lib/lain/call_context.rb`, `lib/lain/call_context/origin.rb`
- create `spec/lain/call_context_spec.rb`, `spec/lain/call_context/origin_spec.rb`
- create `spec/support/shared_examples/lawful_update.rb`, `spec/support/call_contexts.rb` (the `a_call` and `a_child_call` builders from `call-context.md` 3.4)
**Reuse:** `Requester` and `Requester.main` (`lib/lain/requester.rb`), `Canonical.digest`, the Fiber-storage pattern of `Provider::Admission::Listener.with` (`lib/lain/provider/admission/listener.rb:30-40`), the shared-example style of `spec/support/shared_examples/incremental_fold.rb`. `spec/value_object_shareability_spec.rb` already sweeps every Data class, so it holds both new values to `Ractor.shareable?` with no edit.
**Shared-file wiring:** none (`spec/spec_helper.rb` already loads `spec/support/**`; if it does not glob `shared_examples/`, hand back the 1-line require)
**Reachable from:** `Agent::ToolRunner#answer` (T71 constructs it there), reached from `Agent#built_tool_runner` (`lib/lain/agent.rb:607`) and from `Tools::Subagent#spawn_agent` (`lib/lain/tools/subagent.rb:2315`). T71 is in this plan, so nothing waits in Open decisions.

**Acceptance criteria**

```gherkin
Scenario: a call id is fixed by the turn and the block position
  Given a turn digest "blake3:aa" and a tool_use at index 2
  When CallContext.mint is called twice with the same turn and index and different provider tool_use ids
  Then both values carry the same call_id
  And a mint at index 3 of the same turn carries a different call_id

Scenario: two children with the same role are told apart
  Given 2 child origins with requester role "test_engineer" and spawn digests "blake3:s1" and "blake3:s2"
  When each mints a call for the same turn and index
  Then their spawn fields differ and their journal_fields differ

Scenario: nil coerces to the null object at the seam
  When CallContext.of(nil) is called
  Then it returns CallContext::NONE, whose origin is Origin::MAIN and whose spawn is nil
  And CallContext.of(a CallContext) returns that same value
  And CallContext.of("a string") raises TypeError naming the class

Scenario: updates are lawful
  Given any CallContext
  Then the lawful_update shared examples hold: with(k: v).k == v, an empty with returns an equal value,
    and 2 withs on different keys commute

Scenario: the ambient call is scoped
  Given CallContext.current is NONE
  When CallContext.within(call) runs a block that reads CallContext.current
  Then the block sees call, and after the block CallContext.current is NONE again, also when the block raises
```
Spec file: `spec/lain/call_context_spec.rb`, `spec/lain/call_context/origin_spec.rb`

**Interface**

```ruby
module Lain
  # Every member a later stage adds takes a default in #initialize, and NONE names its null,
  # so stage 1 (parsed) and stage 2a (checkout, grants, marks, intent) each add one member, one default, one NONE value.
  CallContext = Data.define(:call_id, :tool_use_id, :origin)

  class CallContext                      # the reopen carries the one YARD docstring and every constant
    KEY = :lain_call_context             # Fiber storage key
    NONE_ID = "call-none"
    NONE = new(call_id: NONE_ID, tool_use_id: "", origin: Origin::MAIN)

    def self.mint(turn:, index:, tool_use_id:, origin: Origin::MAIN) = ...  # call_id: Canonical.digest(["call", turn, index])
    def self.of(value) = ...             # nil -> NONE; a CallContext -> itself; else TypeError
    def self.current = ...               # Fiber[KEY] || NONE
    def self.within(call, &) = ...       # sets Fiber[KEY], restores the previous value in ensure

    def initialize(call_id:, tool_use_id:, origin: Origin::MAIN) = super
    def spawn = origin.spawn             # String or nil
    def none? = call_id == NONE_ID
    def journal_fields = ...             # {"call_id" => ..., "spawn" => ...}; "spawn" omitted when nil
  end

  class CallContext
    Origin = Data.define(:requester, :task, :spawn)   # requester: Requester; task, spawn: frozen String or nil
    class Origin
      MAIN = new(requester: Requester.main, task: nil, spawn: nil)
      def self.child(requester:, task: nil, spawn: nil) = ...  # Requester.of(requester), strings frozen with -""
      def main? = spawn.nil?
      def name = requester.name
    end
  end
end
```

**Stop and report if:**
- `Requester` (`lib/lain/requester.rb:4`) is not `Ractor.shareable?` once frozen: `spec/value_object_shareability_spec.rb` would then fail on `Origin`, and the requester has to be held by its fields instead.
- `NONE` cannot be built inside `call_context.rb` because Zeitwerk has not loaded `Origin` at that point under `bin/zeitwerk-census`'s reversed or shuffled order: report the census seed.
- `Canonical.digest` refuses an Integer inside an Array, which would force a different call id recipe than `data-model.md` 3.1.

---

### T71: Mint the CallContext at dispatch and carry it in the tool env          [risk: high]

**Depends on:** T70, T26 (both edit `spec/lain/agent/tool_runner_spec.rb`)
**Files:**
- `lib/lain/agent/tool_runner.rb` (an `origin:` keyword; mint in `#answer` from `@head.call` and the use's index in `answers.uses`; `env[:call_context]`; run the call inside `CallContext.within`)
- `lib/lain/agent.rb` (`built_tool_runner` passes `origin: given.fetch(:origin) { CallContext::Origin::MAIN }`)
- `lib/lain/tools/subagent.rb` (`spawn_agent` passes `origin: CallContext::Origin.child(requester:, task:, spawn: chain.spawn)`)
- `lib/lain/middleware/env.rb` (a `call_context` reader that returns `CallContext.of(self[:call_context])`)
- `lib/lain/approval/judge_prefetch.rb` (the prefetched judge asks inside `CallContext.within` of the same minted value)
- specs: `spec/lain/agent/tool_runner_spec.rb`, `spec/lain/agent_spec.rb`, `spec/lain/tools/subagent_spec.rb`, `spec/lain/middleware/env_spec.rb`, `spec/lain/approval/judge_prefetch_spec.rb`
**Reuse:** `ToolRunner`'s existing `head: -> { @timeline.head_digest }` (`tool_runner.rb:228`, wired at `agent.rb:616`), which is the assistant turn holding the calls while its round runs (`agent.rb:619-621`); `Answers#uses`; the requester the child seam already carries (`cli/tool_guard.rb:227-235`).
**Shared-file wiring:** none
**Reachable from:** `Agent#built_tool_runner` (`lib/lain/agent.rb:607`) for the main chat, and `Tools::Subagent#spawn_agent` (`lib/lain/tools/subagent.rb:2315-2326`) for every child, both reached from `CLI::Wiring`'s chat build.

**Spike result** (`planning/trial-retrospective-research-2026-11/spike-fiber-stamp.md`): `gather` is `Sync` plus `task.async`, and each child inherits a Fiber storage value set before it starts, while a value set in one child is invisible to its siblings. So set the CallContext per call inside `answer`, never once before `gather`.

**Acceptance criteria**

```gherkin
Scenario: every middleware layer and the tool see one call value
  Given a real Agent over Provider::Mock whose turn holds 2 tool_use blocks
  When the round runs
  Then a probe middleware sees env.call_context with call_id equal to CallContext.mint(turn: the head digest, index: 0)
    for the first block and index: 1 for the second
  And CallContext.current inside the handler equals the env value

Scenario: gathered siblings each see their own call
  Given 2 concurrency-safe calls dispatched together through gather
  When each records CallContext.current
  Then the 2 recorded call ids differ and each matches its own block index

Scenario: a child's calls carry its spawn
  Given a Subagent spawn through Tools::Subagent#spawn_agent with spawn digest S and requester role "reviewer_code"
  When the child makes a tool call
  Then that call's CallContext origin has spawn S and requester name "reviewer_code"
  And a main-chat call in the same session has Origin::MAIN

Scenario: the judge prefetch reads the same call
  Given a gated bash call the JudgePrefetch asks about ahead of the run
  Then CallContext.current inside the prefetched ask has the same call_id the gate later sees
```
Spec file: `spec/lain/agent/tool_runner_spec.rb`, `spec/lain/tools/subagent_spec.rb`, `spec/lain/approval/judge_prefetch_spec.rb`

**Interface**

```ruby
class Lain::Agent::ToolRunner
  def initialize(handler:, ..., origin: CallContext::Origin::MAIN)   # every other keyword unchanged
end
class Lain::Middleware::Env
  def call_context = CallContext.of(self[:call_context])
end
```

**Stop and report if:**
- `Agent.new` refuses an unknown `origin:` keyword or forwards `given` somewhere that does (`lib/lain/agent.rb`): report where the keyword set is closed rather than widening it.
- Fiber storage set in `#answer` is not seen inside the handler on Ruby 4.0.10 under `Sync`/`task.async` (`tool_runner.rb:459-465`); a spec proves it, so report the failing example rather than switching to a thread-local.
- `@head.call` is not the assistant turn holding the uses at `#answer` time on the torn or cancelled path (`ToolDelivery#cancel`, `agent/tool_delivery.rb`), so two rounds could mint the same id.
- `JudgePrefetch#start` (`tool_runner.rb:319`) runs before the uses are known by index, so the minted value cannot be shared without minting twice.

---

### T72: Stamp the call id and spawn onto every journal record about the call          [risk: high]

**Depends on:** T71, T78 (both edit `lib/lain/approval/parked/queue.rb`); also after T67 (they edit the same files; order set at assembly)
**Files:** `lib/lain/journal.rb` (`record_hash` merges `CallContext.current.journal_fields` into a record whose `tool_use_id` equals the current call's, never overwriting a field the record set), `lib/lain/approval/parked/queue.rb` (`Pending#bind` at `queue.rb:300` captures `CallContext.current`; `#to_journal` at `:654` merges its `call_id`), `lib/lain/approval/parked/secret_surface.rb` (`#journal_deferred` at `secret_surface.rb:188` merges the captured `call_id`), `spec/lain/journal_spec.rb`, `spec/lain/approval/parked/queue_spec.rb`, `spec/lain/approval/parked/secret_surface_spec.rb`, a seam spec `spec/lain/seams/call_id_stamp_spec.rb` (`:seam`)
**Reuse:** `Journal#record_hash` (`lib/lain/journal.rb:459-462`), `CallContext.current` (T70).
**Shared-file wiring:** none
**Reachable from:** `CLI::Chronicle` opens the session journal (`lib/lain/cli/chronicle.rb:246`, `Journal.open(path, fsync: :on_sync, chain: true)`), and every record a call writes passes `Journal#record` through it.

**Spike result** (`planning/trial-retrospective-research-2026-11/spike-fiber-stamp.md`): the ambient stamp misses the records the answering surface writes from its own fiber: `approval_decision` (the `record_decision` callback in `Pending#decide`) and `approval_deferred` (`SecretSurface#journal_deferred`). Capture the CallContext on `Pending` in `bind` (it runs in the requester's fiber via `moor`), merge `call_id` explicitly in `to_journal` and in `journal_deferred`, and have `Journal#record` stamp ambiently only when `call_id` is absent. Do not move the write into the waiting fiber: the queue journals before it wakes the requester on purpose. `read_released` is written nowhere in `lib/`. Add a criterion that a decision answered from another fiber carries the call's id.

**Acceptance criteria**

```gherkin
Scenario: the 13 records of one parked call share one key
  Given a real chat stack over Provider::Mock and a bash call that parks and is approved
  When the session file is read back
  Then every record carrying that call's tool_use_id (tool_called, escalation, awaiting_human, approval_decision,
    sandbox, exec_resolution, shell_arm, exec_record) carries the same call_id
  And none carries a spawn

Scenario: repeated provider ids do not collide
  Given a parent call and a child call that both carry tool_use_id "ollama-tool-0"
  When both are journaled
  Then the parent's records and the child's records carry different call_ids, and only the child's carry its spawn

Scenario: a decision answered from another fiber carries the call's id
  Given a bash call that parks, and a human answer and a deferred secret read written from the surface's own fiber
  When the session file is read back
  Then the approval_decision and the approval_deferred records carry the parked call's call_id
```
Spec file: `spec/lain/journal_spec.rb`, `spec/lain/approval/parked/queue_spec.rb`,
`spec/lain/approval/parked/secret_surface_spec.rb`, `spec/lain/seams/call_id_stamp_spec.rb`

```gherkin
Scenario: a record outside any call is untouched
  Given a session header and a turn_usage record written outside a tool call
  Then neither carries call_id
```
Spec file: `spec/lain/journal_spec.rb`

**Stop and report if:**
- a record about the call reaches the journal through a writer the explicit capture does not cover (neither `Pending#to_journal` nor `SecretSurface#journal_deferred`, and written from a fiber other than the call's): name the writer, and report the count of record types that miss the stamp.
- A record reaches the journal through a `Channel` or tee that hops fibers before `Journal#record` (`CLI::JournalTee`), so the ambient value is the writer's.
- The stamp moves a `turn` or `child_turn` digest (`spec/lain/session_record_spec.rb`): those records must not carry `tool_use_id` at the top level; if one does, exclude event records by type.
- `bin/hot-path-bench --check`'s journal row goes over its ceiling (the merge runs on every record).

---

### T73: Replace the requester and cell rails with the CallContext origin          [risk: high]

**Depends on:** T71, T75, T77, T78; also after T1, T51, T69, T72 (they edit the same files; order set at assembly)
**Files:**
- delete `Approval::Parked::PolicySwitch::Requested` (`lib/lain/approval/parked/policy_switch.rb:37-61`), `CLI::ToolGuard::Celled` and `Celling` (`lib/lain/cli/tool_guard.rb:187-207`)
- `lib/lain/cli/tool_guard.rb` (`Asking` becomes `Data.define(:policy)`; the 13 signatures in `call-context.md` 1.4 drop `requester:`, `task:`, `spawn:`, `cell:` for the origin and cell the call carries)
- the 5 middleware lose `requester:`: `lib/lain/middleware/gate.rb`, `tripwire_stop.rb`, `redact_secret_reads.rb`, `sensitivity.rb`, `remembered_denials.rb` (each reads `env.call_context.origin`; `bar_unread_build.rb` is gone, T69 deletes it)
- readers: `lib/lain/approval/parked/queue.rb` (`identity_for`, the `spawn` probe at `:912`), `lib/lain/approval/judge.rb` (`task_of`, `:122`), `lib/lain/approval/judged.rb`, `lib/lain/approval/escalation.rb`, `lib/lain/telemetry/escalation.rb` (`requester_of` loses `given`), `lib/lain/sensitivity/policy.rb` (`bounds_cell` probe, `:588`), `lib/lain/cli/switchboard.rb`
- specs: `spec/lain/cli/tool_guard_spec.rb`, `spec/lain/approval/parked/policy_switch_spec.rb`, `spec/lain/middleware/{gate,tripwire_stop,redact_secret_reads,sensitivity,remembered_denials}_spec.rb`, `spec/lain/approval/{judged,judge,escalation,remembered_allow}_spec.rb`, `spec/lain/approval/escalation/releasing_spec.rb`, `spec/lain/approval/parked/queue_spec.rb`, `spec/lain/telemetry/escalation_spec.rb`, `spec/lain/frontend/neovim/approval_view_spec.rb`, `spec/lain/cli/repl/approval_surfaces_spec.rb`, `spec/lain/sensitivity/policy_spec.rb` (the 12 specs that build `Requested.new` move to `a_child_call`)
**Reuse:** `CallContext.current` and `Origin` (T70); `env.call_context` (T71); `spec/support/call_contexts.rb` (T70).
**Shared-file wiring:** none
**Reachable from:** `CLI::ToolGuard.child_stack` (`tool_guard.rb:572`) and `ToolGuard.named`/`.layered` build the stacks `CLI::Switchboard` (`lib/lain/cli/switchboard.rb:547,621`) hands each agent; the policy seam is reached from `Middleware::Gate#call`.

**Acceptance criteria**

```gherkin
Scenario: a child's park names the child, with no wrapper
  Given a real child stack built by ToolGuard.child_stack for role "test_engineer" with spawn S
  When its bash call parks
  Then the awaiting_human record names requester "test_engineer" and spawn S, and the escalation records name the same requester

Scenario: the judge reads the child's task
  Given a child spawned with task "write the red test"
  When the judge is asked about its gated call
  Then the judge request text is the task, marked model-written

Scenario: whose bounds a path is judged against
  Given an agent holding a lease cell over checkout C
  When it writes a path inside C through the real stack
  Then the write is judged against C's bounds, exactly as through Celled today

Scenario: the rails are gone
  Then lib/ defines no Requested, Celled or Celling, and no middleware constructor takes requester:
```
Spec file: `spec/lain/cli/tool_guard_spec.rb`, `spec/lain/approval/parked/queue_spec.rb`, `spec/lain/approval/judge_spec.rb`

**Stop and report if:**
- A rung reads the requester outside a tool call (the judge prefetch, a phone answer, `Remote::Agenda`), where `CallContext.current` is NONE and would name the main chat: report each such site.
- The cell is grown between dispatch and the rung that reads it (`Sensitivity::Bounds::Cell`, `lib/lain/sensitivity/bounds/cell.rb`), so the cell must stay a live reference rather than a snapshot. Keep the cell on the stack in that case and say so.
- `tool_guard.rb` or `switchboard.rb` would exceed their `Metrics/*` limits after the change: extract, never raise the limit in this card.

---

### T74: Record the project root in the session header          [risk: low]

**Depends on:** none; also after T26 (they edit the same files; order set at assembly)
**Files:** `lib/lain/session_record.rb` (`fixed_fields` gains `"root"`), `lib/lain/session_record/scribe.rb`, `lib/lain/cli/chronicle.rb` (passes the root it already holds, `:107`, into `Scribe.new` at `:335`), specs `spec/lain/session_record_spec.rb`, `spec/lain/session_record/scribe_spec.rb`, `spec/lain/cli/chronicle_spec.rb`
**Reuse:** `SessionRecord.header` (`lib/lain/session_record.rb:91-107`); the root `Chronicle` passes to `Journal.open` (`chronicle.rb:107`).
**Shared-file wiring:** none
**Reachable from:** `CLI::Chronicle#start` builds `SessionRecord::Scribe.new(...)` (`lib/lain/cli/chronicle.rb:335`), which writes the header (`scribe.rb:159`).

**Acceptance criteria**

```gherkin
Scenario: a session maps back to its project
  Given a chat started through CLI::Chronicle with project root R
  When the session file's first record is read
  Then it carries "root" equal to R, resolved
  And Bench::Session::Loader still loads the file
```
Spec file: `spec/lain/cli/chronicle_spec.rb`, `spec/lain/session_record_spec.rb`

**Stop and report if:**
- Adding a header key changes the header's `format` check (`SessionRecord` format test, `session_record.rb:110-115`) or a header-bytes fixture, which would mean the key is not free as `data-model.md` 4 claims.
- The root is under the account's home and a spec probe for raw name hits in what the model is sent (stage 2a) would now see it: the header is not sent to the model, so confirm with `grep -rn '"root"' lib/lain/context` that no renderer reads the header.

---

### T75: Record the judge's latency and model on its ruling          [risk: low]

**Depends on:** T71 (both edit `approval/judge_prefetch.rb`); also after T51 (they edit the same files; order set at assembly)
**Files:** `lib/lain/approval/judged.rb` (the record at `:602-604` gains `latency_ms` and `model`), `lib/lain/approval/judge.rb` (exposes the model it asked), `lib/lain/approval/judge_prefetch.rb` (a prefetched answer records the wait the call actually spent, and the judge's own time), specs `spec/lain/approval/judged_spec.rb`, `spec/lain/approval/judge_spec.rb`, `spec/lain/approval/judge_prefetch_spec.rb`
**Reuse:** `RunClock::MONOTONIC` (as `ToolRunner` takes it); `Telemetry::Escalation.write`'s `**extra` (`lib/lain/telemetry/escalation.rb:24-28`).
**Shared-file wiring:** none
**Reachable from:** `CLI::Switchboard` builds the `auto` ladder with the `Judged` rung (`lib/lain/cli/switchboard.rb:621`).

**Acceptance criteria**

```gherkin
Scenario: the judge's cost is a column, not a timestamp guess
  Given an auto ladder whose judge is a Provider::Mock model "glm-5.3" answering after a stubbed 40 ms clock
  When a gated call is ruled
  Then the escalation record of rung "auto" carries latency_ms 40 and model "glm-5.3"

Scenario: a prefetched answer
  Given the judge was asked ahead and had answered before the gate reached it
  Then the record carries the judge's latency_ms and a prefetched: true field
```
Spec file: `spec/lain/approval/judged_spec.rb`, `spec/lain/approval/judge_prefetch_spec.rb`

**Stop and report if:**
- The judge's model is not knowable at the rung (the judge provider is built behind a lambda in `switchboard.rb`); cluster D's `judge_model:` card (stage 1) changes the same construction, so report the overlap rather than adding a second model source.
- The tripwire or `Bench::ApprovalReplay` compares escalation records byte for byte (`spec/lain/bench/approval_replay*`), so 2 new fields fail a fixture.

---

### T76: Record which surface answered every park          [risk: medium]

**Depends on:** none
**Files:** `lib/lain/frontend/approval_policy.rb` (`SURFACE = "tty"` splits into `line_editor` and `input_pane`, chosen by where the line came from), `lib/lain/cli/command/approve.rb` and `lib/lain/cli/command/deny.rb` (`slash_command`), `lib/lain/frontend/intake.rb` (a line keeps its producer), `lib/lain/epic/gate_decision.rb` and `lib/lain/telemetry/question_answered.rb` (each gains `surface`), specs `spec/lain/frontend/approval_policy_spec.rb`, `spec/lain/cli/command/approve_spec.rb`, `spec/lain/cli/command/deny_spec.rb`, `spec/lain/frontend/intake_spec.rb`, `spec/lain/epic/gate_decision_spec.rb`, `spec/lain/telemetry/question_answered_spec.rb`, `spec/gate_decision_fold_discipline_spec.rb`
**Reuse:** the existing surface names (`nvim`, `remote`, `timeout`, `unattended`, `abandoned`, `secret_oracle`); `Frontend::Intake#<<` and its producers (`intake.rb:193,261`).
**Shared-file wiring:** none
**Reachable from:** `CLI::Switchboard` builds `Frontend::ApprovalPolicy.new(reader: ...)` (`lib/lain/cli/switchboard.rb:716`); `CLI::Repl::ApprovalSurfaces` (`lib/lain/cli/repl/approval_surfaces.rb:50`); the epic gate's answer path and `Tools::AskHuman` write the other two.

**Acceptance criteria**

```gherkin
Scenario: the 3 terminal entry points are told apart
  Given a parked call
  When it is approved by a line typed in the lain input pane, then another by the in-process line editor,
    then another by /approve
  Then their approval_decision records carry surface "input_pane", "line_editor" and "slash_command"

Scenario: gate and question answers say where they came from
  Given a deferred epic gate approved from the phone, and an ask_human question answered in the input pane
  Then the gate_decision carries surface "remote" and the question_answered carries surface "input_pane"
```
Spec file: `spec/lain/frontend/approval_policy_spec.rb`, `spec/lain/epic/gate_decision_spec.rb`

**Stop and report if:**
- `Frontend::Intake` does not keep which producer a line came from, and adding it would change the one generation rule (`intake.rb`, CLAUDE.md "Every human line arrives at one Frontend::Intake"): report before restructuring it.
- `Approval::Escalation` weighs `"tty"` by name anywhere (grep `"tty"` in `lib/lain/approval`): a rename would change authority.
- Cluster D's answer-word card (`once` and verdict scope, ruling 9) edits `approval_policy.rb` at the same time: one of the two must wait; report which landed first.
- `cli/command/model.rb:14` and `mode.rb:48` sign mode flips `"tty"`: they are not answers, so leave them, unless a reader pairs them with answers.

---

### T77: Record which detector arm made every redaction          [risk: low]

**Depends on:** none
**Files:** `lib/lain/sensitivity/regions.rb` (one `Regions.arm_of(region)` naming `prefix`, `shape`, `entropy` or `over_masked` from the region's reason, `ENTROPY_REASON` at `:46`, `OVER_MASKED_REASON` at `:49`), the redaction records `lib/lain/telemetry/command_redacted.rb`, `source_masked.rb`, `search_redacted.rb`, `over_masked.rb`, `egress_refused.rb` (`Flagged`), and the withheld-output record wherever `Middleware::WithholdAutomaticOutput` journals it (`lib/lain/middleware/withhold_automatic_output.rb`), plus `lib/lain/journal/projection/redactions.rb` (folds the new field), specs `spec/lain/sensitivity/regions_spec.rb`, `spec/lain/telemetry/{command_redacted,source_masked,search_redacted,over_masked,egress_refused}_spec.rb`, `spec/lain/journal/projection/redactions_spec.rb`
**Reuse:** each region's existing reason; the `shapes` attribute of `Carriers::EgressFlagged` (`telemetry/egress_refused.rb:21`).
**Shared-file wiring:** none
**Reachable from:** the masking middleware in every agent stack, built by `CLI::ToolGuard` and `CLI::Switchboard`; the egress guard in the provider path.

**Acceptance criteria**

```gherkin
Scenario: an entropy-only flag is visible as one
  Given a request whose added text holds 1 high-entropy token and no issuer prefix
  When the egress guard flags it
  Then the egress_flagged record carries arms ["entropy"] and its shapes stay empty

Scenario: every masking record names its arms
  Given a command holding an "sk-ant-" key and a high-entropy token
  When it is redacted
  Then the command_redacted record carries arms ["prefix", "entropy"] in region order, deduplicated
  And Journal::Projection::Redactions counts per arm
```
Spec file: `spec/lain/telemetry/egress_refused_spec.rb`, `spec/lain/journal/projection/redactions_spec.rb`

**Stop and report if:**
- A region's reason does not distinguish an issuer-prefix match from an assignment shape (`regions.rb:223-236`): report the 2 arms as one `shape` rather than guessing.
- Cluster D's `hinted?`-to-Rust card (ruling 5) moves the region reason into Rust at the same time: the arm must come from the Rust decision then; report the overlap.
- The detect corpus spec (the 1,097-record corpus behind the masking decision) compares records byte for byte and fails on the new field.

---

### T78: Record the prompt the human saw on every park          [risk: low]

**Depends on:** none; also after T67 (they edit the same files; order set at assembly)
**Files:** `lib/lain/telemetry/awaiting_human.rb` (a `prompt` attribute), `lib/lain/approval/parked/queue.rb` (the park writer fills it from the one rendering every human surface shares, `queue.rb:175-178`), the gate and question park writers in `lib/lain/epic/gate.rb` and `lib/lain/tools/ask_human.rb` (or its unattended twin, whichever writes `awaiting_human` today), specs `spec/lain/telemetry/awaiting_human_spec.rb`, `spec/lain/approval/parked/queue_spec.rb`, `spec/lain/journal/projection/waits_spec.rb`
**Reuse:** the shared prompt sentence and `Frontend::ApprovalPolicy`'s rendering of an `Outstanding` as a function of the pending alone (`frontend/approval_policy.rb:13-22`).
**Shared-file wiring:** none
**Reachable from:** `Approval::Parked::Queue`, built by `CLI::Switchboard` and parked on by the asking rung of every ladder.

**Acceptance criteria**

```gherkin
Scenario: the journal shows what the human was asked
  Given a bash call that parks with a masked command
  When the awaiting_human record is read
  Then its prompt equals the text the terminal surface printed for that park, masking included

Scenario: no secret enters the record
  Given a park whose command held a credential
  Then the prompt carries the placeholder, never the value
```
Spec file: `spec/lain/approval/parked/queue_spec.rb`, `spec/lain/telemetry/awaiting_human_spec.rb`

**Stop and report if:**
- Surfaces render different texts for one park (nvim, phone, terminal), so there is no single "prompt seen": record the shared rendering and say in the card's commit which surfaces differ.
- The prompt is rendered only after the park record is written, so filling it reorders `awaiting_human` before its rendering.

---

### T79: Record a child's iterations and ceiling on every progress row          [risk: low]

**Depends on:** none
**Files:** `lib/lain/tools/subagent/progress.rb` (`dispatched` and `watching` carry the ceiling; every row carries the iteration count it knows), `lib/lain/journal/projection/agent_states.rb` (folds iterations, ceiling and the end cause), specs `spec/lain/tools/subagent/progress_spec.rb`, `spec/lain/telemetry/child_progress_spec.rb`, `spec/lain/journal/projection/agent_states_spec.rb`, `spec/lain/status_feed_spec.rb`
**Reuse:** `Progress#measuring(ceiling:)` (set at `lib/lain/tools/subagent.rb:2189`) and the `paid` row that already carries both (`progress.rb:70-74`); the incremental fold battery (`spec/support/shared_examples/incremental_fold.rb`).
**Shared-file wiring:** none
**Reachable from:** `Tools::Subagent` builds `Progress.new(spawn:, tee:)` (`lib/lain/tools/subagent.rb:502`) for every spawned child.

**Acceptance criteria**

```gherkin
Scenario: how close a child came to its ceiling
  Given a child spawned with a ceiling of 25 that ran 7 iterations
  When its child_progress rows are read
  Then the dispatch row carries ceiling 25, and no row carries iterations: null and ceiling: null together
  And Journal::Projection::AgentStates reports iterations 7 and ceiling 25 for its spawn
```
Spec file: `spec/lain/tools/subagent/progress_spec.rb`, `spec/lain/journal/projection/agent_states_spec.rb`

**Stop and report if:**
- The trial records' nulls came from the actor path (`lib/lain/tools/subagent/actor.rb`) rather than the dispatch and turn rows: read one attempt 4 journal's `child_progress` rows under `nice -n 19` and report which writer produced them.
- `Progress::Null` (`progress.rb:28-38`) is what an epic child gets, so it reports nothing at all.

---

### T80: Delete the response WAL at a clean close, and compress any remainder          [risk: medium]

**Depends on:** T74
**Files:** `lib/lain/cli/chronicle.rb` (`close` with reason `:exit`, after the closer synced), `lib/lain/provider/response_wal.rb` (a `retire` that removes an empty log and gzips a non-empty one to `<stem>.wal.gz`), `lib/lain/cli/resume/salvager.rb` (reads `.wal.gz` when no `.wal` exists), `lib/lain/paths.rb` (`wal_for` stays the one naming authority; a `wal_gz_for` beside it), specs `spec/lain/cli/chronicle_spec.rb`, `spec/lain/provider/response_wal_spec.rb`, `spec/lain/cli/resume/salvager_spec.rb`, `spec/lain/paths_spec.rb`
**Reuse:** `ResponseWal#landed` truncates the log once the main agent's turn is durable (`response_wal.rb:234-240`); `Chronicle#close` (`chronicle.rb:496-503`); stdlib `Zlib::GzipWriter`.
**Shared-file wiring:** none
**Reachable from:** `CLI::Chronicle#close`, called by `CLI::Conductor`'s close path and chat's ensure.

**Acceptance criteria**

```gherkin
Scenario: a clean close leaves no empty log
  Given a chat whose every turn landed
  When it closes with reason :exit
  Then no .wal file sits beside the session NDJSON

Scenario: a remainder is kept, smaller
  Given a clean close while a child's frame was never recorded
  Then a .wal.gz holds those frames and Resume::Salvager reads the same salvageable frames from it

Scenario: a crash keeps the raw log
  Given a session that ends without session_closed
  Then the .wal stays uncompressed for salvage, as today
```
Spec file: `spec/lain/cli/chronicle_spec.rb`, `spec/lain/cli/resume/salvager_spec.rb`

**Stop and report if:**
- Measuring first, `find ~/.local/state/lain/sessions -name '*.wal' -size +0` (under `nice -n 19 ionice -c3`) beside a `session_closed` shows no non-empty remainder after 2026-11-23 (the bottleneck plan's truncation): then drop the compression half, delete only, and say so. Write the paths with `<user>` scrubbed.
- An ephemeral `.btw` session's reap (`chronicle.rb:502`, `reap_ephemeral`) already removes the pair: the new step must not run twice.
- Removing the file races a child fiber still holding a frame (`ResponseWal#unheld?`).

---

### T81: Fold held gates in one projection stepped by the agenda and the inbox          [risk: medium]

**Depends on:** none
**Files:**
- create `lib/lain/epic/held_gates.rb` (a `Journal::Projection` over `Epic::SignoffQueue` and `Epic::Signoff` records), `spec/lain/epic/held_gates_spec.rb`
- `lib/lain/remote/agenda.rb` (`Agenda::Gates#each` steps the projection over the records the memo has not seen, `:284-293`, instead of refolding `SignoffQueue.from_journal` and `Signoff.from_journal`)
- `lib/lain/cli/epic_queue.rb` (`#held_gates`, `:130`, reads the projection; the second fold goes)
- specs `spec/lain/remote/agenda_spec.rb`, `spec/lain/cli/epic_queue_spec.rb`, `spec/lain/cli/human_replies_spec.rb`, and a discipline spec `spec/held_gate_fold_discipline_spec.rb` in the shape of `spec/gate_decision_fold_discipline_spec.rb` (no reader outside the projection calls `Signoff.from_journal(...).held_items`)
**Reuse:** `Journal::Projection` (`lib/lain/journal/projection.rb`), `Epic::Signoff` (already a projection, `lib/lain/epic/signoff.rb:14`), `CLI::SessionJournals::Memo`, the `incremental_fold` shared examples.
**Shared-file wiring:** none
**Reachable from:** `Approval::RemoteSurface` builds `Remote::Agenda::Gates.new(paths:, root:)` (`lib/lain/approval/remote_surface.rb:79`); `CLI::Wiring` passes `EpicQueue.new(...).method(:held_gates)` to the inbox (`lib/lain/cli/wiring.rb:951`).

**Acceptance criteria**

```gherkin
Scenario: chunked folding equals whole folding
  Given the journal records of an epic with a parked gate, a held gate and a settled gate
  Then the incremental_fold shared examples hold for Epic::HeldGates

Scenario: the phone and the inbox agree
  Given the same session journals
  When Remote::Agenda::Gates lists rows and CLI::EpicQueue#held_gates lists items
  Then both name the same held artifact digests

Scenario: a sweep reads only what is new
  Given an agenda that already swept a closed journal
  When it sweeps again with no new records
  Then the projection is not refolded from the first record (counted by a spy on step)
```
Spec file: `spec/lain/epic/held_gates_spec.rb`, `spec/lain/remote/agenda_spec.rb`

**Stop and report if:**
- `Epic::SignoffQueue` cannot step one record at a time (`signoff_queue.rb:347-405` folds a whole list), so the projection would hide a refold: report the shape needed rather than wrapping `from_journal`.
- The agenda memo (142467d9d) keys by file and would need to hand the projection a record offset it does not keep.
- `planning/qa/scenarios/epic-tier.md` section 15e or `remote-phone.md` names a listing order this changes: update the scenario in this card.

---

### T82: Give every spawned role a ceiling row, test_engineer included          [risk: low]

**Depends on:** none
**Files:** `lib/lain/budget/table.rb` (`ROWS` gains `test_engineer`), `lib/lain/skill/role_spawn.rb` (`build_subagent` passes the configured table, `:160`, instead of `role.budget` over the default `Table.new`), specs `spec/lain/budget/table_spec.rb`, `spec/lain/skill/role_spawn_spec.rb` (`spec/lain/role_spec.rb:111,117` builds its own `Table.new(rows:)`, so it stays green)
**Reuse:** `Budget::Table#iterations(role:)` (`table.rb:44`); `role_budget` in `lib/lain/cli/wiring/toolset_build.rb:683`, which already reads the configured table.
**Shared-file wiring:** none
**Reachable from:** `Skill::RoleSpawn#build_subagent` (`lib/lain/skill/role_spawn.rb:157`), reached from the epic factory's test generation (`lib/lain/cli/epic_driver/factory.rb:1752`).

**Acceptance criteria**

```gherkin
Scenario: test_engineer is sized to its job
  Then Budget::Table's default rows give test_engineer 60 iterations, the researcher's row

Scenario: every catalog role that spawns has a row
  Then for every name in Role::Catalog that a skill or the epic driver spawns, Budget::Table names it

Scenario: a configured row reaches a role spawn
  Given a project config "budget test_engineer: 80"
  When the epic test generation spawns test_engineer through Skill::RoleSpawn
  Then the child's ceiling is 80
```
Spec file: `spec/lain/budget/table_spec.rb`, `spec/lain/skill/role_spawn_spec.rb`

**Stop and report if:**
- The `budget` verb's key shape (`config/builder.rb`) does not take a role name as above: use its real shape and say so.
- A role's ceiling feeds a hot-path or runtime ceiling (`bin/runtime-census`) through an e2e cassette.
- `RoleSpawn` is built before the config is read, so no table is in reach at `:157`.

---

### T83: Give a child one grace turn at its iteration ceiling          [risk: medium]

**Depends on:** none
**Files:** `lib/lain/budget.rb` (`Allowance#check_iterations!` lets one iteration past the ceiling when built with `grace: 1`; the message names both, "loop ran 26 iterations, ceiling is 25 plus 1 grace turn"), `lib/lain/middleware/wrap_up.rb` (at the grace iteration it posts a final note: no new work, write the handoff), specs `spec/lain/budget_spec.rb`, `spec/lain/middleware/wrap_up_spec.rb`, `spec/lain/tools/subagent/stops_spec.rb`; QA section 2b
**Reuse:** `Middleware::WrapUp` and its note seam (`wrap_up.rb:8-47`, wired for children at `lib/lain/tools/subagent.rb:2425`); `Budget::Exceeded kind: :iterations`.
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/subagents-and-backends.md` (shared).
**Reachable from:** `Tools::Subagent` builds each child's budget and WrapUp (`lib/lain/tools/subagent.rb:2189,2425`); the main chat and the bench keep `grace: 0`.

**Acceptance criteria**

```gherkin
Scenario: the last turn writes the handoff
  Given a child with a ceiling of 3 over a Provider::Mock that keeps calling tools
  When it reaches iteration 3
  Then it runs 1 more iteration whose request carries the final note, and then stops with Budget::Exceeded
  And the parent's tool result holds the text that grace turn wrote

Scenario: the main chat has no grace
  Given the main agent with a ceiling of 3
  Then it stops at 3 exactly as today, with "loop ran 3 iterations, ceiling is 3"
```
Spec file: `spec/lain/budget_spec.rb`, `spec/lain/middleware/wrap_up_spec.rb`

**Stop and report if:**
- The child's `Budget::Allowance` is shared with its parent (`Budget::Shared`, `lib/lain/budget/shared.rb`), so a grace on the child also widens the parent's room.
- `bowling-ruby.md:76` or `bench-arms.md:106-124` pins the exact ceiling string for a non-child agent: leave those scenarios alone only if the main agent's string is unchanged.
- The grace turn's request is refused by the provider because the turn before it left a dangling `tool_use` (`EventLog::Guards`).

---

### T84: Park the issue when a role child ends at its ceiling          [risk: medium]

**Depends on:** none; also after T44, T54 (they edit the same files; order set at assembly)
**Files:** `lib/lain/cli/epic_driver/factory.rb` (the test generation and issue actor results), `lib/lain/cli/epic_driver/issue_actor.rb` (a ceiling stop becomes a park asking "relaunch <role> on <issue>, or stop", instead of ending the run), specs `spec/lain/cli/epic_driver/issue_tests_spec.rb`, `spec/lain/cli/epic_driver/issue_actor_spec.rb`, `spec/lain/cli/epic_driver/factory_spec.rb`; QA section 15c
**Reuse:** the run's existing park machinery (`awaiting_human` kind `question`), `IssueActor::Attempt` (`issue_actor.rb:291`) for the stop reason, `Budget::Exceeded#kind`.
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/epic-tier.md` (shared).
**Reachable from:** the epic driver factory (`lib/lain/cli/epic_driver/factory.rb:508`, the epic supervisor), reached from `lain epic run`.

**Acceptance criteria**

```gherkin
Scenario: a ceiling no longer ends the run
  Given an epic run whose test_engineer child ends with Budget::Exceeded kind :iterations
  When the driver handles the result
  Then the issue is parked with a question naming the role, the ceiling and the 2 answers relaunch and stop
  And other ready issues keep running
  And the run result does not read "0 landed, 1 left for you" for that issue alone

Scenario: the human says stop
  When the park is answered stop
  Then the issue is left as today's stopped issue, with its retained tree
```
Spec file: `spec/lain/cli/epic_driver/issue_tests_spec.rb`, `spec/lain/cli/epic_driver/issue_actor_spec.rb`

**Stop and report if:**
- The ceiling stop is not seen by the driver at all because `Tools::Subagent` turns it into a partial answer (`lib/lain/tools/subagent.rb:559-574`) the driver cannot tell from a finished one: report what the result carries.
- An unattended run has no human to park on: it must keep today's end, and the card must say so in a criterion.
- The relaunch answer needs T85's retained-file hand-off to be useful; this card offers the relaunch through the existing relaunch path only.

---

### T85: Relaunch a parked role with the files its last attempt left          [risk: medium]

**Depends on:** T84 (both edit `lib/lain/cli/epic_driver/issue_actor.rb` and its spec), T87 (both hand back `planning/qa/scenarios/epic-tier.md`); also after T5 (they edit the same files; order set at assembly)
**Files:** `lib/lain/cli/epic_driver/issue_actor.rb` (`Attempt` gains the retained tree's changed paths; `Brief` names them), `lib/lain/gherkin/test_generation.rb` (`previous_section`, `:119-128`, names them), `lib/lain/isolation/worktree.rb` (the new lease reads the retained tree through `hold_earlier_work`), specs `spec/lain/cli/epic_driver/issue_actor_spec.rb`, `spec/lain/gherkin/test_generation_spec.rb`, `spec/lain/isolation/worktree_spec.rb`
**Reuse:** `Isolation::Worktree#hold_earlier_work` and the retained-tree move (`worktree.rb:43-53`), `Isolation::Worktree::Release` (`release.rb:32-46`), the E2 previous-attempt section.
**Shared-file wiring:** hand back to `planning/qa/scenarios/epic-tier.md` (shared): section 15c (`epic-tier.md:1208`, "a relaunched issue's brief carries what happened before") gains the step that the relaunched child's checkout holds the earlier attempt's uncommitted files and its brief names them.
**Reachable from:** the epic driver factory's test generation (`lib/lain/cli/epic_driver/factory.rb:1692-1753`) and the issue actor's brief, on the relaunch answer T84 adds.

**Acceptance criteria**

```gherkin
Scenario: the relaunched role starts from its draft
  Given a test_engineer attempt that left an uncommitted spec file in its retained tree
  When the human answers relaunch
  Then the new child's checkout holds that file with the same bytes
  And its prompt's "Your previous attempt" section names the file as the earlier attempt's, unreviewed
```
Spec file: `spec/lain/cli/epic_driver/issue_actor_spec.rb`, `spec/lain/gherkin/test_generation_spec.rb`

**Stop and report if:**
- `hold_earlier_work` already lends the retained tree's files to the next lease, so only the brief is missing: shrink the card to the brief and say so.
- The retained tree's changes include files outside the issue's allowed paths (the test layout guard, `Gherkin::TestGeneration`'s `@guard`): they must not be copied in.
- A clone lease (not a worktree) is the epic's backend, so `worktree.rb` is not on the path.

---

### T86: Hand every role child a toolchain card at launch and relaunch          [risk: medium]

**Depends on:** none; also after T65 (they edit the same files; order set at assembly)
**Files:** create `lib/lain/prompt/toolchain.rb` (reads only files: `mise.toml`, `.tool-versions`, `.ruby-version`, `rust-toolchain*`, `Cargo.toml`, `Gemfile`, `package.json`, and the project's `tests` config verb; runs no command) and `spec/lain/prompt/toolchain_spec.rb`; `lib/lain/role.rb` (`prelude_segments` appends the card for role children), `spec/lain/role_spec.rb`, `spec/lain/prompt/slots_spec.rb`
**Reuse:** `Prompt::Environment` (`lib/lain/prompt/environment.rb:7`) for the root and cwd; `Role#prelude`; the `tests` verb in `Config::Builder::VERBS` (`lib/lain/config/builder.rb:30`).
**Shared-file wiring:** none
**Reachable from:** `Role::Persona` in `Skill::RoleSpawn#build_subagent` (`lib/lain/skill/role_spawn.rb:157`) and the role spawners in `lib/lain/cli/wiring/toolset_build.rb:614,666`.

**Acceptance criteria**

```gherkin
Scenario: a child does not re-probe the toolchain
  Given a project with .ruby-version "4.0.10", a Cargo.toml and a tests verb "bundle exec rspec"
  When a test_engineer child is launched, and again when it is relaunched
  Then both system prompts carry the same toolchain card naming ruby 4.0.10, cargo, and the test command

Scenario: the card is pure
  Given the same files
  Then 2 renders give the same bytes, and no process is spawned (pinned by a spawn spy)
```
Spec file: `spec/lain/prompt/toolchain_spec.rb`, `spec/lain/role_spec.rb`

**Stop and report if:**
- Adding the card to the prelude changes a recorded e2e cassette's request bytes (`spec/fixtures/vcr_cassettes/e2e/`): the card must then go only to role children, never the main chat, and the re-record goes to the main session.
- A file the card reads is one the sensitivity policy withholds from the model (`Sensitivity::Policy`), such as a `.tool-versions` beside a credential: the card must not route around the secret boundary.
- The prelude is part of a cache-stable prefix shared across children of different roles, so a per-project card breaks a cache the bench measures (`Bench::Rewrites`).

---

### T87: Stop epic review once a round finds only nits          [risk: medium]

**Depends on:** none
**Files:** `lib/lain/tools/epic_review.rb` (`ROUNDS = 4` at `:15`; its comment gives the new reason), `lib/lain/epic/review_pack.rb` (`spent`, `:160`, counts a scope spent only when its newest parsed round in `since` still holds a must-fix and the count is at least the limit), `lib/lain/prompt/templates/skill/create-plan/skill.md` (`:126-130`), `lib/lain/prompt/templates/skill/execute-plan/skill.md` (`:76-81`), `lib/lain/prompt/templates/skill/critique/skill.md` (`:33-37`), specs `spec/lain/tools/epic_review_spec.rb`, `spec/lain/epic/review_pack_spec.rb`, `spec/lain/skill/renderer_spec.rb`; QA lines 345-352
**Reuse:** `ReviewResult#must_fix` (`lib/lain/epic/review_result.rb:5`), `ReviewPack.after_verdict` (the reset on a human verdict, `review_pack.rb:96`), the proposed text in `rulings-surfaces.md` section 5.
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/epic-tier.md` (shared).
**Reachable from:** `CLI::EpicMount` registers `Lain::Tools::EpicReview.new(homes:, critique:)` (`lib/lain/cli/epic_mount.rb:244`); the templates render through `Skill::Renderer`.

**Acceptance criteria**

```gherkin
Scenario: a nits-only round stops the loop
  Given a scope whose round 2 parsed with 0 must-fix and 3 minor
  When a third round is asked
  Then epic_review refuses it, listing the 3 minor findings as not to be fixed

Scenario: substantive findings keep the loop going to 4
  Given rounds 1 to 3 each held a must-fix
  When a fourth round is asked
  Then it runs
  And a fifth is refused only because round 4 still held a must-fix, offering land and file the rest

Scenario: a human verdict resets the count
  Given 4 rounds with must-fix, then a human gate verdict on the partition
  When a round is asked
  Then it runs

Scenario: the lain skills carry the rule
  Then the rendered create-plan and execute-plan skills say to stop on a round with only nits, cap at 4,
    and reset on a user message, and the critique skill says it reviews once per call
```
Spec file: `spec/lain/tools/epic_review_spec.rb`, `spec/lain/epic/review_pack_spec.rb`, `spec/lain/skill/renderer_spec.rb`

**Stop and report if:**
- `spent` is read by anything besides `refuse_spent!` (grep `\.spent(` in `lib/`), whose meaning would silently change.
- `ATTEMPTS = 2 * ROUNDS` (`:19`) now allows 8 unparsed rounds, which costs more than the rule intends: report rather than decoupling it.
- A spec pins the template text "reviewer re-reviews once" (grep `spec/`): update it in this card.

---

### T88: Spike: is a request's timeline anchor always a journaled turn          [risk: low]

**Depends on:** none
**Files:** none kept (a script in the spike's scratch dir, run under `nice -n 19`)
**Reuse:** `Bench::Session::Loader#store` (`lib/lain/bench/session/loader.rb:129`), `EventLog::Guards.stands_on` (`lib/lain/event_log/guards.rb:18-22`), `Ext::Store#checkout`.
**Shared-file wiring:** none
**Reachable from:** deferred: a spike, no production path. Its answer decides T89's field.

**Acceptance criteria**

```gherkin
Scenario: the anchor resolves
  Given 3 recorded sessions (1 main chat with a rewind, 1 epic session with children, 1 resumed session)
  When for each request the value Agent#attempt passes as stands_on (agent.rb:801) and the timeline head at send
    are looked up in the Loader's store
  Then the spike reports, per session, how many of each resolve to a journaled turn
```
Spec file: none (spike report in the plan's run log)

**Stop and report if:**
- Fewer than all `stands_on` values resolve on a main chat: T89 must then journal the head turn first, or fall back to the record-order join (`rulings-diverge-friction.md` A8).
- Child requests share the session's `request_sent` stream and their anchors live in `child_turn` records the main store does not hold.

---

### T89: Journal the timeline anchor on every request_sent          [risk: low]

**Depends on:** T88
**Files:** `lib/lain/telemetry/request_sent.rb` (an optional `stands_on` digest), `lib/lain/middleware/journal_requests.rb` (`:30-34` reads `env[:stands_on]`), specs `spec/lain/telemetry/request_sent_spec.rb`, `spec/lain/middleware/journal_requests_spec.rb`
**Reuse:** `stands_on`, which `Agent#attempt` already passes into the model env (`lib/lain/agent.rb:801,832`; `Agent::ModelCaller#call` spreads it into the env, `model_caller.rb:42-43`), so `agent.rb` needs no edit.
**Shared-file wiring:** none
**Reachable from:** `Middleware::JournalRequests` in the model middleware the chat wiring builds (`Instrumentation#model_middleware`).

**Acceptance criteria**

```gherkin
Scenario: a request names the turn it stands on
  Given a real Agent over Provider::Mock after 2 turns
  When the third request is sent
  Then its request_sent record carries stands_on equal to the last assistant turn's digest

Scenario: a record without it still reads
  Given a request_sent record with no stands_on
  Then Telemetry::RequestSent reads it with stands_on nil
```
Spec file: `spec/lain/middleware/journal_requests_spec.rb`, `spec/lain/telemetry/request_sent_spec.rb`

**Stop and report if:**
- T88 found `stands_on` does not resolve: journal the head instead, which needs a 1-line `head:` in `Agent#attempt` (`agent.rb:832`), and say so.
- `Provider::Journaled` (`:76`) writes a second `request_sent` path that does not see the env.

---

### T90: Split history_edited into render_changed and rewound with the order algebra          [risk: medium]

**Depends on:** T89, T93
**Files:** `lib/lain/friction/break_cause.rb` (`CAUSES`, `LABELS`, `between` takes the 2 anchors and a store), `lib/lain/friction/cache_waste.rb` (`Call` carries the anchor; `rebill_between`, `:469-477`, passes both and the store), `lib/lain/friction/cache_waste/simulated.rb`, `lib/lain/friction/report.rb` (a `store:` keyword defaulting to an empty `Ext::Store`), `lib/lain/cli/friction.rb` (`:39` passes the Loader's store), specs `spec/lain/friction/break_cause_spec.rb`, `spec/lain/friction/cache_waste_spec.rb`, `spec/lain/friction/report_spec.rb`, `spec/lain/cli/friction_spec.rb`, and a seam spec `spec/lain/seams/break_cause_store_spec.rb` (`:seam`, a real `Ext::Store`)
**Reuse:** `Ext::Timeline#ancestor_of?` and `#diverge_at` (Rust, `ext/lain/src/lib.rs:2359`), `Store#checkout`, `Bench::Session::Loader#store`.
**Shared-file wiring:** none
**Reachable from:** `CLI::Friction` (`lib/lain/cli/friction.rb:39`), reached from `lain friction <session>`.

**Acceptance criteria**

```gherkin
Scenario: history only grew, yet the prefix broke
  Given 2 consecutive requests whose anchors A and B satisfy A ancestor_of B, with a changed wire prefix
  When the cache waste section is rendered
  Then the rebill's cause is render_changed, labelled "the render changed (compaction, recall or workspace)"

Scenario: the session was rewound
  Given anchors A and B where A is not an ancestor of B and diverge_at returns event X at turn 4
  Then the cause is rewound, and the row names "rewound to <X short digest>, turn 4"

Scenario: nothing to go on
  Given records with no stands_on, or a report built with the default empty store
  Then the cause is history_edited, as today
```
Spec file: `spec/lain/friction/break_cause_spec.rb`, `spec/lain/seams/break_cause_store_spec.rb`

**Stop and report if:**
- The 2 anchors live in different stores (a child's request against the main chain): report rather than loading a second store.
- `Report#render` changes for a clean session: the improve cassette replays that render byte for byte (`spec/lain/cli/improve_spec.rb`).
- `Store#checkout` raises rather than answers nil for a digest it does not hold.

---

### T91: Feed causal_meets into FrustrationRepair's caused_by          [risk: low]

**Depends on:** T90
**Files:** `lib/lain/grader/frustration_repair.rb` (`caused_by`, `:30-38`, asks `Timeline#causal_meets` when a store holds the turns; the stale comment saying turn records carry no `causal_parents` goes), `lib/lain/grader/tool_call_index.rb`, `lib/lain/friction/report.rb` (passes its store to `FrustrationRepair.new`, `:147`), specs `spec/lain/grader/frustration_repair_spec.rb`, `spec/lain/friction/report_spec.rb`
**Reuse:** `Ext::Timeline#causal_meets` (`lib.rs:2327`); `causal_parents` on turn records (`lib/lain/session_record.rb:148-157`).
**Shared-file wiring:** none
**Reachable from:** `Friction::Report` builds `Grader::FrustrationRepair.new(oracle:)` (`lib/lain/friction/report.rb:147`), reached from `lain friction` and `lain improve`.

**Acceptance criteria**

```gherkin
Scenario: a fan-in has more than 1 cause
  Given a criss-cross of 2 subagent results folded into one turn, journaled with causal_parents, in a real Ext::Store
  When FrustrationRepair grades the frustration on that turn
  Then caused_by holds both maximal common ancestors

Scenario: no store, today's answer
  Given the default empty store
  Then caused_by is the single ToolCallIndex lineage cause, as today
```
Spec file: `spec/lain/grader/frustration_repair_spec.rb`

**Stop and report if:**
- No real session in `~/.local/state/lain/sessions` (sampled under `nice -n 19`, 20 files) has a turn whose `causal_meets` set has more than 1 element: the card still lands under ruling 14, but report the count so QA can tell code that never fires from code that works.

---

### T92: Say what diverge_at does in the report, the docs and CLAUDE.md          [risk: low]

**Depends on:** T90, T91, T96, T99
**Files:** `lib/lain/friction/report.rb` (`KNOBS[:cache_waste]`, `:49`, points at render sources when `render_changed` dominates), `lib/lain/cli/improve.rb` (the scaffold's report gets the Loader's store), (the `lain friction` section), (`:86`), `docs/devs/rust-bindings.md` (`:69`), specs `spec/lain/friction/report_spec.rb`, `spec/lain/cli/improve_spec.rb`
**Reuse:** the corrected sentence in `rulings-diverge-friction.md` A6.
**Shared-file wiring:** hand back the edits this card describes to `docs/users/commands.md`, `docs/devs/design.md` (shared).
- `CLAUDE.md:317`: replace "`diverge_at` localizes a cache break;" with "`Timeline#diverge_at` names the event where 2 chains part, which `Friction::BreakCause` uses to tell a rewind from a render change when a prefix breaks (the byte position of a break is `Bench::Rewrites`', over request digests);"
- `docs/devs/architecture.md:246`: replace "Nothing in `lib/` calls `.meet` or `.diverge_at` yet" with "`Friction::BreakCause` calls `ancestor_of?` and `diverge_at`, and `Grader::FrustrationRepair` calls `causal_meets`; `meet` and `dominator_meet` have specs and no caller"
**Reachable from:** `CLI::Friction` and `CLI::Improve` (`lib/lain/cli/improve.rb:100`).

**Acceptance criteria**

```gherkin
Scenario: the knob follows the cause
  Given a session whose rebills are mostly render_changed
  When lain friction renders the cache waste knob
  Then it names compaction, recall and the workspace tail, not "earlier messages edited"

Scenario: the improver sees the same causes
  Given lain improve --dry-run over that session
  Then the scaffold's friction section carries render_changed
```
Spec file: `spec/lain/friction/report_spec.rb`, `spec/lain/cli/improve_spec.rb`

**Stop and report if:**
- Cluster F's docs card also edits `CLAUDE.md:317` (its stage list names it): hand back one diff, not two.
- The improve cassette's request bytes change because the scaffold now carries a new cause on a recorded session: the re-record goes to the main session.

---

### T93: Expose Friction::Report's signals as typed values          [risk: low]

**Depends on:** none
**Files:** `lib/lain/friction/report.rb` (a public `signals` returning `Friction::Signal` values; `signal_lines`, `:135-137`, built from them), create `lib/lain/friction/signal.rb` and `spec/lain/friction/signal_spec.rb`, `spec/lain/friction/report_spec.rb`
**Reuse:** the 5 signal builders today (`rephrase_lines`, `steering_lines`, `rewrite_lines`, `cache_waste_lines`, `claim_lines`, `report.rb:149-195`).
**Shared-file wiring:** none
**Reachable from:** `CLI::Friction` (`lib/lain/cli/friction.rb:39`) and `CLI::Improve::Scaffold#friction` (`lib/lain/cli/improve.rb:100`).

**Acceptance criteria**

```gherkin
Scenario: a signal is a key, not a sentence
  Given a session with a rephrase loop on "bash" and 4 cache rewrites
  When Report#signals is read
  Then it holds Signal(kind: :rephrase_loop, subject: "bash") and Signal(kind: :cache_rewrites, subject: nil)
  And each signal's key reads "rephrase_loop:bash" and "cache_rewrites"

Scenario: the render does not move
  Given any recorded session in spec/fixtures
  Then Report#render returns the same bytes as before this card
```
Spec file: `spec/lain/friction/report_spec.rb`, `spec/lain/friction/signal_spec.rb`

**Interface**

```ruby
Lain::Friction::Signal = Data.define(:kind, :subject, :evidence)   # kind in KINDS; subject String or nil; evidence frozen Array of digests
class Lain::Friction::Signal
  KINDS = %i[rephrase_loop tool_steering cache_rewrites cache_waste unbacked_claim].freeze
  def key = subject ? "#{kind}:#{subject}" : kind.to_s
end
class Lain::Friction::Report
  def signals = ...   # Array<Signal>, in render order
end
```

**Stop and report if:**
- A builder's line carries no digest to put in `evidence` (the cache lines, `report.rb:195`): say which kinds have empty evidence, because T95 refuses a note with no evidence digest.

---

### T94: Parse one config verb line without evaluating Ruby          [risk: high]

**Depends on:** none
**Files:** create `lib/lain/config/verb_line.rb` and `spec/lain/config/verb_line_spec.rb`; `lib/lain/config/builder.rb` (one public entry that validates a parsed verb call against `VERBS` or `USER_VERBS` and the same readers `declare` uses, `:272-284`, without `instance_eval`), `spec/lain/config/builder_spec.rb`
**Reuse:** Prism (Ruby 4 stdlib) to parse; `Builder::VERBS` and `USER_VERBS` (`builder.rb:30,54`), `refuse_project_only`, `unknown_verb` (`:121`), `Refusal`; the block `Collector` (`:59-79`) as the shape of a recorded call.
**Shared-file wiring:** none
**Reachable from:** `Tools::ImprovementWrite` (`lib/lain/tools/improvement_write.rb:13`, wired by T95) and `CLI::Improvements#accept` (`lib/lain/cli/improvements.rb:14`, wired by T97).

**Acceptance criteria**

```gherkin
Scenario: a valid line for its file
  When VerbLine.check("approval judge_timeout: 60", target: :project) is called
  Then it returns the parsed call with no refusal

Scenario: placement is enforced
  When the same line is checked with target: :user
  Then it is refused with "approval belongs in the project file"

Scenario: nothing executes
  When VerbLine.check("roles reviewer_code: { model: `touch /tmp/x` }", target: :user) is called
  Then it is refused as not a literal, and no process is spawned (pinned by a spawn spy)
  And a line holding 2 statements, a method call inside an argument, or an interpolated string is refused the same way

Scenario: an unknown verb
  When "approvals timeout: 5" is checked
  Then the refusal lists the known verbs for the target file
```
Spec file: `spec/lain/config/verb_line_spec.rb`

**Interface**

```ruby
module Lain::Config::VerbLine
  Call = Data.define(:verb, :args, :kwargs)     # literals only: String, Symbol, Integer, Float, true, false, nil, Array, Hash
  Checked = Data.define(:call, :refusal)        # refusal: Config::Builder::Refusal or nil
  def self.check(line, target:) = ...           # target :user or :project; never evaluates the line
end
```

**Stop and report if:**
- A verb's reader needs the block form (`approval do allow ... end`, `answers.rb:26-27`) to express an allow row: support the block only through the literal `Collector` shape, or report that `allow` rows cannot be a one-line `change`.
- A reader runs side effects while validating (reads a file, resolves a path against the cwd), which a dry check must not do.

---

### T95: Retarget the improvement record and improvement_write at the lain user's config          [risk: high]

**Depends on:** T93, T94
**Files:** `lib/lain/improvement.rb` (`Improvement` gains `target`, `change`, `signal` and a content `id` of `Canonical.digest([kind, target, change || note])`; `KINDS` at `:78` become `config slot skill`; `Sink`, `:130-149`, dedupes by id across passes by reading the file; an `improvement_status` record type), `lib/lain/tools/improvement_write.rb` (fields `note` at most 600 bytes, `kind`, `target` and `change` required for `config`, `signal` required and one of the report's keys, `evidence_digests` required and non-empty; `change` checked by `Config::VerbLine`; the "for lain's own maintainers" text at `:5-12,41-44` goes), specs `spec/lain/improvement_spec.rb`, `spec/lain/tools/improvement_write_spec.rb`, `spec/tool_bounds_discipline_spec.rb`, `spec/support/tool_registry.rb`, `spec/lain/middleware/refuse_secret_writes_spec.rb`; QA `planning/qa/scenarios/secret-boundary.md:868` (a credential-shaped `change` is refused before the sink)
**Reuse:** `Config::VerbLine.check` (T94), `Friction::Signal#key` (T93), `Middleware::RefuseSecretWrites` (already scans every input field, `refuse_secret_writes.rb:27,140-148`), `Tool::Input`.
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/secret-boundary.md` (shared).
**Reachable from:** `CLI::Improve` builds the improver's toolset in `improver_union` (`lib/lain/cli/improve.rb:300-303`), reached from `lain improve <session>`.

**Acceptance criteria**

```gherkin
Scenario: a config note the reader accepts
  Given the improver called improvement_write with kind config, target project,
    change "approval judge_timeout: 60", signal "rephrase_loop:bash" and 1 evidence digest
  Then 1 improvement record is appended with an id, and the tool result names the id

Scenario: refusals the model can act on
  When change is "approvals timeout: 5", or evidence_digests is empty, or signal is not in the report
  Then the call is refused naming the reason, and nothing is appended

Scenario: a repeat across passes is stored once
  Given 2 improve passes over 2 sessions that write the same kind, target and change
  Then improvements.ndjson holds 1 improvement record for that id

Scenario: a credential in change is refused before the sink
  When change carries an "sk-ant-" key
  Then RefuseSecretWrites refuses it and the file is untouched
```
Spec file: `spec/lain/tools/improvement_write_spec.rb`, `spec/lain/improvement_spec.rb`

**Stop and report if:**
- The tool cannot see the session's report signals at call time (the tool is built before the report), so `signal` cannot be checked against them: check the closed `Friction::Signal::KINDS` prefix instead and say so.
- Reading the whole `improvements.ndjson` for dedupe costs more than a pass can carry (the file is cross-project, `paths.rb:355`): report its size on a QA state dir.
- `Sensitivity::OWN_RECORDS` (`lib/lain/sensitivity.rb:946`) must keep the model away from the file; nothing here weakens it.

---

### T96: Rewrite the harness_improver role and scaffold for the lain user's own setup          [risk: medium]

**Depends on:** T93, T95
**Files:** `lib/lain/prompt/templates/role/harness_improver.md` (`:1-24`, the new intent in `rulings-diverge-friction.md` B2), `lib/lain/cli/improve.rb` (`Scaffold#render`, `:78-92`, lists the report's signal keys the model must cite; the class comment at `:14-19`), `lib/lain/friction.rb` (`:4-8`, the audience sentence), specs `spec/lain/cli/improve_spec.rb` (`spec/lain/role_spec.rb` names the role but not its prompt text, so it stays green)
**Reuse:** `Friction::Report#signals` (T93), the `KNOBS` table (`report.rb:41-51`) as the starting vocabulary.
**Shared-file wiring:** hand back to `planning/qa/scenarios/memory-and-dogfood.md` (shared): lines 1-8 (the "What it exercises" list) name `lain improve` as notes on the user's own lain setup; lines 224-228 (the "`lain improve` says the same" paragraph) add that a refused write is not counted in `stored N notes`.
**Reachable from:** `CLI::Improve.from_options` (`lib/lain/cli/improve.rb:168-178`), reached from `lain improve <session>`.

**Acceptance criteria**

```gherkin
Scenario: the dry run shows what the model will be asked
  Given a recorded session with 2 signals
  When lain improve --dry-run runs over it
  Then the scaffold names both signal keys, says notes are changes to the user's own lain setup,
    and says lain bugs are not its output
```
Spec file: `spec/lain/cli/improve_spec.rb`

**Stop and report if:**
- `spec/e2e/session_passes_spec.rb` replays a recorded improve request whose bytes this changes: the cassette re-record goes to the main session (CLAUDE.md "Re-record a journey").
- `planning/qa/scenarios/prompt-slots-and-roles.md:120` names the role list in an error message this changes.

---

### T97: Accept or dismiss an improvement with a diff and a yes          [risk: high]

**Depends on:** T94, T95; also after T26, T68 (they edit the same files; order set at assembly)
**Files:** `lib/lain/cli/improvements.rb` (list with id, target, change, signal and evidence, newest first, hiding settled notes; `accept <id>` and `dismiss <id>`; `--kind` takes `config slot skill`; the developer-facing text at `:11` goes), `exe/lain` (the 2 subcommands), `lib/lain/cli/trust.rb` (reused for the trust prompt that follows), specs `spec/lain/cli/improvements_spec.rb`, `spec/lain/cli/trust_spec.rb`, `spec/lain/cli_spec.rb`
**Reuse:** `Config::VerbLine.check` (T94) to re-check against the file as it is now; `CLI::Trust` (`lib/lain/cli/trust.rb:14-78`) for the prompt shape and the trust step; `Project::Trust` (`lib/lain/project/trust.rb`), whose mark is keyed on the file's bytes, so an edit loses its mark and is never forged.
**Shared-file wiring:** none
**Reachable from:** `exe/lain`'s `improvements` command constructs `CLI::Improvements`.

**Acceptance criteria**

```gherkin
Scenario: accept shows the diff and asks
  Given a stored config note for the user file
  When lain improvements accept <id> runs and the human types y
  Then a unified diff of ~/.config/lain/config.rb is printed with "this tightens or leaves access unchanged"
  And the file gains the line, an improvement_status record says accepted
  And the user trust prompt follows, showing the whole file

Scenario: a loosening change needs the word
  Given a note whose change adds an approval allow row to the project file
  When the human types y
  Then nothing is written; only the typed word yes applies it

Scenario: decline writes nothing
  When the human answers N
  Then neither the config file nor improvements.ndjson changes

Scenario: a slot or skill note is advisory
  When a slot note is accepted
  Then its text is printed, no file is written, and it is marked accepted
```
Spec file: `spec/lain/cli/improvements_spec.rb`

**Stop and report if:**
- The research's "refuse loosening for `target: project`" (`rulings-diverge-friction.md` B4) would refuse every loosening row, because all of them (`approval allow`, `sensitivity`, `env pass`, `isolation`) are project-only verbs (`config/builder.rb:30,54`): this card implements typed `yes` for project loosening and refuses none. If the main session rules otherwise, stop.
- `accept` of a `target: project` note must edit the project that wrote it, not the cwd: the note keeps `project_hash` only, which is one-way (`data-model.md` 1.1). Report whether T74's header root can resolve it, or store the root on the note.
- Writing the config file through a model-reachable path: this runs only in the human's CLI process, never as a tool; a spec pins that no tool name reaches it.

---

### T98: Run the improve pass detached at launch when the last session showed friction          [risk: medium]

**Depends on:** T94; also after T26, T28 (they edit the same files; order set at assembly)
**Files:** create `lib/lain/cli/improve_schedule.rb` and `spec/lain/cli/improve_schedule_spec.rb`; `lib/lain/config/builder.rb` (a user-only `improve auto:` verb: `USER_VERBS`, a `Built` member, a `declare`), `lib/lain/config.rb` (the reader), `lib/lain/cli/chat_launch.rb` (beside `schedule_gc`, `:137,651`), `lib/lain/cli/up.rb` (beside `@gc_schedule.call`, `:1321`), specs `spec/lain/config/builder_spec.rb`, `spec/lain/config_spec.rb`, `spec/lain/cli/chat_launch_spec.rb`, `spec/lain/cli/up_spec.rb`, `spec/docs_config_examples_spec.rb`
**Reuse:** `CLI::GcSchedule` whole (`lib/lain/cli/gc_schedule.rb:25-121`: the stamp, the `flock`, the detached spawn under the launching binary, `NONE`); `Friction::Report#signals` count; `Bench::Session::Lineages`.
**Shared-file wiring:** none
**Reachable from:** `CLI::ChatLaunch#call` (`lib/lain/cli/chat_launch.rb:129-140`) and `CLI::Up#call` (`lib/lain/cli/up.rb:1321`).

**Acceptance criteria**

```gherkin
Scenario: a clean session costs nothing
  Given the project's last closed session has 1 friction signal
  When lain chat launches
  Then no process is spawned and that session is stamped clean

Scenario: friction triggers one pass a day
  Given the last closed session has 2 signals and no stamp
  When lain chat launches twice in one day
  Then 1 detached "lain improve <session>" is spawned, with stdin from /dev/null and output to the schedule log

Scenario: the user turns it off
  Given the user file says improve auto: false
  Then no launch spawns a pass
  And the same verb in a project file is refused as belonging in the user file
```
Spec file: `spec/lain/cli/improve_schedule_spec.rb`, `spec/lain/config/builder_spec.rb`

**Stop and report if:**
- Building the report at launch over a large session costs more than the launch can spare (`bin/hot-path-bench`'s launch rows, `lain up`'s budget): fold only the signal count, or defer it to the detached child.
- T94 has not added its public entry to `builder.rb` yet (the 2 cards share the file): wait for it.

---

### T99: Show the launch line and update the friction agent's docs and QA          [risk: low]

**Depends on:** T96, T97, T98
**Files:** `lib/lain/cli/chat_launch.rb` (one notice through the `&notice` block, once per new batch: "improve: N new suggestions for your lain setup (lain improvements)"), `lib/lain/cli/up.rb` (the same line in `@warnings`), (`:19-20`, `:505-520`), (the `improve` verb, the user file table at `:459-468`, the stale verb count at `:11`), (section 5, `:326-363`, per `rulings-diverge-friction.md` B6), `planning/qa/scenarios/config-middleware.md:175`, specs `spec/lain/cli/chat_launch_spec.rb`, `spec/lain/cli/up_spec.rb`, `spec/docs_config_examples_spec.rb`, and an e2e journey `spec/e2e/improve_schedule_spec.rb`
**Reuse:** the `&notice` path (`chat_launch.rb:129,605-607,655`), `Up`'s `@warnings` (`up.rb:1317-1325`), `spec/e2e/session_passes_spec.rb` as the journey's model.
**Shared-file wiring:** hand back the edits this card describes to `docs/users/commands.md`, `docs/users/configuration.md`, `planning/qa/scenarios/memory-and-dogfood.md`, `planning/qa/scenarios/config-middleware.md` (shared).
- `spec/support/slow_files.rb`: add `"spec/e2e/improve_schedule_spec.rb",`
- `docs/devs/architecture.md:170,672,1306,2522`: replace "dogfood queue for lain's maintainers" wording with "setup suggestions for the lain user, accepted by `lain improvements accept`" (the main session words each of the 4 lines)
**Reachable from:** `CLI::ChatLaunch#call` (`lib/lain/cli/chat_launch.rb:129`).

**Acceptance criteria**

```gherkin
Scenario: the line appears once
  Given 3 new unsettled notes
  When lain chat launches, and launches again
  Then the first launch shows "improve: 3 new suggestions for your lain setup (lain improvements)" and the second does not

Scenario: the journey end to end
  Given a recorded session with 2 signals and the spec-owned ollama stand-in
  When lain chat launches, the detached pass finishes, and lain improvements accept <id> is answered yes
  Then the user config holds the line and the next launch asks for trust
```
Spec file: `spec/lain/cli/chat_launch_spec.rb`, `spec/e2e/improve_schedule_spec.rb`

**Stop and report if:**
- The HUD `inbox N` counter (`frontend/input_pane/header_rows.rb:34`) is the only launch-visible place in `lain up`: the line must not go into that counter (it counts asks a human must answer).
- The e2e journey needs a new cassette: record it per CLAUDE.md's re-record recipe, against a loopback ollama, and hand the cassette path back.

---

### Q4: Manual pass over stage 0b          [risk: low]

**Depends on:** every stage 0b card (`cards-0b.md`); the checks below lean on T72, T76, T78, T79, T83 to T87, T90, T97 to T99
**Files:** none; findings go to `planning/qa-findings-sandbox-first-0b.md` (new, written by the main session)
**Reuse:** `/manual-qa`, `lain friction`, `lain improvements`, the tally scripts under `planning/trial-retrospective-research-2026-11/`
**Shared-file wiring:** none
**Reachable from:** the real `exe/lain`

**Acceptance criteria**

```gherkin
Scenario: every call record has a key
  Given a fresh session with 3 bash calls, 1 parked
  When the ladder tally script reads it
  Then every record about each call carries the same call_id, and the park carries its surface and the prompt shown

Scenario: the friction pass runs and can be accepted
  Given a closed session with at least 2 frictions
  When lain launches again
  Then 1 launch line names the new suggestions, and `lain improvements accept <id>` shows a diff, asks, and on a loosening change asks for a typed yes and then runs lain trust

Scenario: a rewind reads as a rewind
  Given a session forked back to an earlier turn
  When `lain friction` reads it
  Then its cache break is reported as rewound, not history_edited
```
Spec file: none; the check is the user's pass, recorded in the findings file

**Stop and report if:**
- A finding is a regression in a landed card: it becomes an F-card at the end of the stage 0b plan.

### Q9: Run a small lain epic with cheaper reviewers and the friction agent on          [risk: low]

**Depends on:** T82, T87, T95, T96, T97, T98, T125, Q4
**Files:** none; the measurements go to `planning/qa-findings-sandbox-first-0b.md`
**Reuse:** the experiment design and config snippet in `planning/trial-retrospective-research-2026-11/rulings-surfaces.md` section 6; the keep and delete bar in `rulings-diverge-friction.md` (ruling 7)
**Shared-file wiring:** none
**Reachable from:** `lain epic` on a scratch branch of a project the user picks (belle-curves, pitchcraft or frugirl), with `roles` setting `reviewer_code`, `reviewer_sre`, `reviewer_security`, `reviewer_dba` and `diff_critic` to `deepseek-v4-flash:cloud`

**Acceptance criteria**

```gherkin
Scenario: the reviewer experiment is measured
  Given an epic of 3 to 5 low-risk issues
  When it runs to its gates
  Then the findings file records parsed-verdict rate, quota per review, iterations to ceiling, and agreement with a glm-5.3 control over the same diffs

Scenario: the friction agent is measured
  Given the epic's sessions
  When the launch-time pass runs after them
  Then the findings file records passes run and skipped, notes made, refused, accepted and dismissed, and the pass cost against chat cost
```
Spec file: none; the check is the findings file

**Stop and report if:**
- The weekly ollama quota left is under 30%: defer the run and say so.
- Fewer than 10 friction notes arrive: record "not enough data" (the bar in `rulings-diverge-friction.md`), do not judge keep or delete.
