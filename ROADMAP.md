# Lain — ROADMAP

> Lain is the agent you develop with, and it carries a **study bench** where lain's own developers
> prove that an architectural or process idea really pays off. The bench makes context strategies,
> tool designs, orchestration tactics, and memory/retrieval **swappable, observable, and comparable**
> — so we can *prove* which choice moved the correct-call rate, and transfer that intuition to
> medical-literature tool-call work where correctness cannot be eyeballed.
>
> **Sources of truth.** The approved architecture and its *why* live in `docs/devs/architecture.md`, and this
> ROADMAP's own `## Status` and `## Milestones` sections are the committed plan. Exploratory ideas
> live in `planning/`; grounding sources in `references/`. This ROADMAP organizes them into a
> sequenced plan and folds in the 2026 research scan and the TODO.md brainstorm.
>
> **Tags.** `[built]` shipped · `[planned]` committed direction · `[exp]` exploratory / to be
> validated on the bench itself.

---

## Two audiences: the lain dev and the lain user

Lain serves two distinct people, and nearly every item below belongs primarily to one of them:

- **The lain dev** builds and studies the harness. Their *project is Lain itself*, and their daily
  loop (plan, implement, verify, land) runs inside lain; the **bench** (M3c — `DryReplay`, graders,
  `Compare`, the swept axes, the parked GEPA / self-improving loop) is *their* cockpit for checking
  those choices. It measures the harness and is not shipped in the user's hot path.
- **The lain user** is a developer using Lain to work on *some other* codebase (ultimately
  medical-literature tooling). To them Lain is a coding agent: tools, memory, code mode, the
  interface, prompt slots, and graders-as-TDD-gate are *their* features. `.lain/` lives in *their*
  repo; the test harness a grader runs is *their* framework (rspec / pytest / jest / …).

**Lain dogfoods:** the lain dev develops Lain *with* Lain, so the user-facing features are exercised
on the harness's own codebase (its rspec suite, `.lain/slots/` in this repo). The two audiences
converge there — which is how the dev keeps the user's experience honest. Where a spec says "the
project," it means the **lain user's** project unless it is explicitly about building the harness.
Graders are dual-use: for the user they gate task completion; for the dev they score a strategy arm.

## The organizing idea: one seam, many swept axes

`Context#render(timeline, toolset, workspace) → Request` is a **pure** function. Tool design,
context management, and orchestration are three views of it; the provider is a fourth. The bench
holds a task fixed and sweeps **one axis at a time**, scoring distributions over `n` runs. Every
milestone exists to make an axis swappable and measured.

| Axis | Arms to compare | Primary metric |
|---|---|---|
| **Context** | prune / compact / recall placement / IVM combinators / cache-aware compaction / breakpoint placement | grader score vs. tokens; cache-hit; **cache-write** |
| **Tool design (ACI)** | terse vs. verbose vs. guardrailed feedback; tier 1/2/3; **tolerant/repair · prereq-enforced · phase-narrowed** | correct-call rate; recovery-from-error; **compounding accuracy over N steps** |
| **Tool disclosure** | upfront-JSON vs. deferred/searchable vs. code-API | tokens; correct-call rate |
| **Prompt slots** | base template vs. user-filled holes (persona · domain framing · output contract) | correct-call rate; grader; cache-hit |
| **Provider / model** | Anthropic vs. OpenAI-compatible vs. **local ollama** (`--provider ollama`) vs. **cloud ollama** (`--provider ollama-cloud`) vs. Bedrock (`planning/specs/bedrock-provider.md` — shipped, **untested going forward**). The two ollama arms are the cleanest cut on this axis: same native `/api/chat`, same encoder and decoder, so only hosted-ness and model class vary. **The cloud arm is a provider-axis arm and NOT a determinism-comparable one** — measured 2026-08-24, `temperature 0` + fixed seed + warm runs returned **three distinct completions from three runs** (`references/ollama/cloud.md`), so any cloud comparison is over samples, not points, and needs `n > 1` and a variance treatment. The local arm's temperature-0 reproducibility — itself high-probability rather than guaranteed — does not transfer. | grader score; cost; latency |
| **Orchestration** | single-thread · orchestrator-worker · **fork-worker** · **cache-sibling fan-out** · dual-ledger · handoff · LATS · MoA · adaptive router · **shared-artifact (CRDT)** · **control-flow-as-code (coded FSM vs prompt-ReAct)** | grader; tokens (~15× risk); cache-write; context-loss events; **loop-depth / no-progress**; **merge fraction** `[exp]` |
| **Decorrelation** (within a fan-out) `[exp]` | identical prompts · seeded prompt variation · role-differentiated · model-heterogeneous | **distinct approaches; inter-child diff distance; unique files touched** — diversity, *not* mean score (agents are low-variance: 18/30 chose one branch name, `planning/hn-agent-landscape-2026-08.md` T1-2) |
| **Verification** `[exp]` | no verifier · test suite · suite + profiler · metamorphic/property oracle · **harness-generated oracle** (recorded reference state) | grader score; turns-to-green; wall-clock share spent verifying |
| **Role assignment** `[exp]` | the same content rendered as the agent's own thought · a user message · a tool result · a system `<memory>` block | **explicit-correction rate** (flagged, *not* silently re-derived); grader score. `Context#render` already decides this and `KINDS` is closed, so the arms are byte-comparable by construction — and the best label is **domain-dependent**, so it cannot be fixed (`arXiv:2606.05976`: +23-93pp, bytes held identical) |
| **Memory / retrieval** | Manifest · BM25 · Hybrid · Vector · Graph · temporal-KG · content-addressed versioning · structural · **lineage/outcome-ranked (Journal-native)** | recall@k; tokens on recall; abstention |
| **Merge strategy** (concurrent edits) | git 3-way vs. CRDT auto-converge | final grader score; conflict/thrash |

**Report every arm at matched spend** `[exp]`. Token *price* is not task cost — a third party
measured a cheaper-per-token model costing *more per task* while scoring six points lower, and the
same model through two harnesses differing >2× in cost at equal quality
(`planning/hn-agent-landscape-2026-08.md` T2-9). Score-at-matched-spend plus the score/spend curve,
and the provider's write/read price *shape* is a confound, not a nuisance parameter.

**The bench's first experiment is on itself:** the 2026 literature ("the harness, not the model,
sets the score") is exactly Lain's thesis. Quantifying **harness-induced variance** with byte-diff
replay is a near-term headline result — it needs only measurement + replay (M2 + M3a), not the full
bench.

---

## Event sourcing is the storage spine

If the pure `Context#render` seam above is the **read side**, event sourcing is the **write side** —
and it is what makes the later milestones cohere. State is never mutated; it is a projection over an
**append-only, content-addressed event log.** Lain already is this (turns are events, the `Store` is
the log, `#render` is a projection), and nearly every remaining piece is the same substrate with a
different projection:

| Piece | Event log | Projection / fold |
|---|---|---|
| Timeline | the `Store` (turns) | `Context#render` → the prompt |
| Journal (M2) | NDJSON, append-only | cost/usage reports; resume-as-replay |
| Memory (M5/M6) | content-addressed index | recall (`Hit#why`); "as-of turn N" |
| Orchestration (M5) | attributed events in the `Store` | mailboxes (per-recipient views) |
| Workspace Timeline (M4) | file snapshots | the workspace at a turn; `diverge_at` |
| CRDT collab (M4) | the op-log | the converged document |

Consequences that recur below: **supervision/restart and session-resume are the same "replay to a
checkpoint"**; **compaction, IVM, and mailboxes are all views over a log, never destructive edits**;
and OpenHands' event-store-plus-derived-`View` (`references/oss-inspiration.md`) is external proof the
shape works at scale. This is the through-line for the M5 orchestration model
(`planning/specs/orchestration-model.md`); its foundational **event schema** — a CloudEvents-shaped
envelope + typed payload, direct addressing, a closed kind set, and git-style render (single-parent) +
causal (multi-parent) edges — is in `planning/specs/event-schema.md`, and the log-and-projections
structure it realizes (the 4 kinds, `meet`/`diverge_at` over the DAG, the Rust port) is in
`planning/specs/timeline.md`.

---

## Status

**The organizing idea, revised 2026-10-28.** Lain is the agent you develop with. The bench remains
and grounds choices where it can measure them; it no longer sets the order of work. The order is the
dogfood loop first (U1), then the views (U2), then polish and reach (U3). The test for a candidate
feature is "does this remove a step from a real day", and the bench's job is to say whether the step
was worth removing.

- **U1, the dogfood loop.** `[planned]` `planning/specs/ux-first-dogfood.md`, T32 to T46: a config
  tree and `bin/verify` for this repo, conventions slots, thicker `create-plan` and `execute-plan`,
  `handoff`, `implement` and `research` skills, `send_message`, the `TODOS.md` drain through a lease
  and `lain land`, the macOS build gate. Done when `/create-plan` and `/execute-plan` run inside lain
  for a lain card and land through `lain land`, and when a `TODOS.md` item runs overnight and shows
  up in morning-feed with an exported session.
- **U2, the views.** `[planned]` `planning/specs/ux-first-dogfood.md`, T47 to T54: `lain://tree`
  with labels and forks, `lain://todos`, `lain export`, `/share`, and a terminal plus morning-feed
  notifier. Done when `lain://tree` shows the rewinds and forks of a real session with labels, and a
  finished run notifies the terminal and the feed.
- **U3, polish and reach.** `[planned]` `planning/specs/ux-first-dogfood.md`, T55 to T62: TTY
  markdown, a working indicator, tool-call lines, glyphs, a `theme` table, diff colour, and the macOS
  runtime fixes. Done when the plan's integration checks 7 and 8 pass: an export opens in a browser,
  and the suite runs on the MacBook with only the known skips.
- **Hot-path fixes (2026-11-09).** `[built]` `planning/specs/hot-path-fixes-2026-11.md`, 37 cards
  from the 2026-11 profiling round: a mask list that re-identifies only what moved, a forked chat
  pre-flight, a cached load path at launch, fewer repeated git calls, a lighter suite, the secret
  shapes scanned in Rust, fewer allocations per record, and wider bash rules plus a remembered judge
  approval behind `approval judge_memo:`. Done when its integration checks pass.
- **Hot-path follow-ups (2026-11-10).** `[planned]` `planning/specs/hot-path-followups-2026-11.md`, 18
  cards from the fixes run's follow-ups: Stripe, diff-line and UTF-16 masking, every secret scan in
  Rust with a journaled over-mask, a rule-approved cargo build that runs under the workspace sandbox
  and reads cargo's files as TOML, a remembered-judge line, absolute pane launches, 3 flaky or
  clock-bound specs, and the measurements the run left open. Done when its integration checks pass.
- **Agent states and herdr (2026-11-10).** `[done]` `planning/specs/herdr-attention.md`, 22 cards and 3 flake fixes, 2026-11-11,
  from `planning/herdr-research-2026-11.md`:
  - a blocked, working, done or idle state for every agent, in the HUD and `lain://status`;
  - desktop and morning-feed notices that wait 30 s and skip the window you are at;
  - reporting to herdr beside Claude Code without touching Claude's panes, and lain's windows as
    herdr tabs;
  - `/park` re-entry notes, a `lain up` hint for an unclosed session, and `/resume`.

  Done when its integration checks pass, including the manual pass with Claude Code and lain side by
  side in herdr.
- **Review queue and HUD count (2026-11-16).** `[planned]` `planning/specs/review-queue-hud.md`, 30 cards
  plus 6 dotfiles steps, from `planning/review-hud-research-2026-11.md`:
  - `lain queue`: plan runs, local changes and PRs requested of you, picked in a fzf popup and offered
    to the chat in that checkout for 1 keypress, with 0 model calls;
  - a 5-minute poll that puts the review count in the herdr sidebar and the HUD;
  - `/review --since` for re-reviews and `--critique` for a targeted critique on request;
  - 1 opener for `/review` and `/survey`, `gh` under a configurable account, QA commands in `qa-lain`,
    and a Rust workspace that type-checks for macOS.

  Then `planning/specs/lain-macos-bringup.md`, run by Claude on the work MacBook.
- **lain-daemon (2026-11-16).** `[planned]` `planning/specs/lain-daemon.md`, 26 cards plus 3 dotfiles steps,
  from `planning/lain-daemon-research-2026-11.md`, after the review queue lands:
  - a per-user Rust daemon with a registry of live chats, routing for queue offers and approvals, the
    phone relay as a confined worker and ntfy once per item; the old core binary retires into `lain-rpc`;
  - headless runs (an epic, the review poll, chores) that park and route their asks to you with
    `--human remote`, only where bash is sandboxed;
  - a warmed Ruby spawner that forks runs, after the exec cost is measured.
- **Repo scaffolding cleanup (2026-11-18).** `[planned]` `planning/specs/repo-scaffolding-cleanup.md`, 17 cards,
  from `planning/repo-scaffolding-research-2026-11.md`:
  - root junk removed, merged card worktrees archived then pruned, finished `bin/` scripts deleted;
  - CI bash moved into `bin/ci/`, Ruby read from `.ruby-version`, upstream hooks and gitleaks added;
  - 5 lint-style specs moved into custom RuboCop cops or hooks;
  - the confinement probe tests the bwrap argv and binary the sandbox runs, and bootsnap stops caching
    tmpdir copies (83G at the audit);
  - a Lima template that runs lain on the Mac with every Linux confinement layer.
- **Bottleneck fixes (2026-11-23).** `[done]` `planning/specs/bottleneck-fixes-2026-11.md`, 28 cards and 5 fix cards, 2026-11-23,
  from `planning/bottleneck-solutions-research-2026-11.md`:
  - the snapshot stage only before a call that can write, a mask list and secret set rebuilt only when
    a stamp moved, and 1 secret scan per output;
  - launch: the prompt sent on attach, initial heaps, a blake3 daemon digest, a parallel probe, and a
    history scan that remembers which blobs are sensitive, never their values;
  - cockpit panes forked from a warm spawner, with exec as the fallback;
  - the journal fsynced per turn and before a tool with side effects, typed reads that skip other
    lines unparsed, and a `.wal` emptied once a turn is durable;
  - a turn's bash calls judged at once and run in order;
  - masking decisions, entropy and recurrences in Rust, behind a frozen corpus of today's answers.
- **`Exec::Docker` and compose isolation (2026-11-26, ruled 2026-11-27).** `[planned]` Kept, on the
  user's ruling at the sandbox-first run's Docker gate. `--exec docker` runs the model's bash on the
  user's own daemon with the project mounted read-write, and it stays for the work environment and
  `docker compose` services. It gets its own isolation in a follow-up plan: rootless Docker or Podman
  behind `DOCKER_HOST` (the options are in `planning/trial-retrospective-research-2026-11/external-r5.md`).
  Until that lands, Docker calls keep the approval ladder, and a call the ladder cannot place goes to
  the judge or a human; the composed-read auto-allow they used is gone.
- **Small local models on mnemosyne (2026-11-26).** `[parked]` Vulkan ollama on the RX 5700, serving
  a 4B to 8B model for the summarizer, commit messages, compaction, the embedder and a judge
  pre-screen. Measure with `llama-bench` before wiring a role to it. Evidence:
  `planning/trial-retrospective-research-2026-11/models-hardware.md`. Later, after the cheaper-reviewer
  experiment.
- **Sandbox-first boundary and the local 27b server (2026-11-26).** `[planned]` `planning/specs/sandbox-first-boundary.md`,
  215 cards and 12 QA gates from `planning/trial-retrospective-research-2026-11.md` and
  `planning/rdna-boosts-research-2026-11.md`: bugs and guards, call-keyed recording, narrow ladder fixes, one
  workspace sandbox on today's paths with a host proxy and named grants, then the trial-gated removal of the
  ladder; beside it, the patched ROCm `llama-server` for `qwen3.8:27b` behind a new provider. Done when the
  plan's integration checks pass and gates Q5 and Q12 have passed.
- **Spec suite clean-up (2026-12-25).** `[done]` `planning/specs/spec-suite-cleanup.md`, 10 cards that
  shrink `spec/` after the sandbox-first run: leftovers and dead code deleted, tiers from 9 to 6, shared
  helpers and `rspec-parameterized` tables over old and new specs, redundant rows removed, and `Agent` taking
  its collaborators directly. Done when the integration checks pass with the example count accounted for.
- **State-machine small fixes (2026-12-25).** `[done]` `planning/specs/state-machine-small-fixes.md`, 9 cards from
  `planning/state-machines-research-2026-12.md`: 3 defects (a paused actor briefed as ended, a price-tier verdict
  shared across bench lanes, the iteration count kept twice), 2 deletions (`cache_cold_confirmed`, `Effect::ModelCall`)
  and 4 guards and clean-ups. Runs after the spec suite clean-up. Done when the integration checks pass.
- **CLI placement (2026-12-25).** `[done 2026-12-28]` `planning/specs/cli-placement.md`, 16 cards from
  `planning/cli-placement-research-2026-12.md`: move only what code outside `cli/` and `bench/` uses out of
  `Lain::CLI`, leaves first, with a spec that keeps it out. Runs after the small fixes. Done when that spec passes.
- **Lifecycle tables (2026-12-25).** `[done 2026-12-29]` `planning/specs/lifecycle-tables.md`, 8 cards: the `workflow` gem
  declares the spawn, epic issue and chore item tables, run as frozen `TransitionTable`s; a whole-file rebuild raises
  on an illegal move, and the spawn readers are checked against the table. Runs last of the 3.
- **M0–M1 — housekeeping + the spine.** `[built]` `Canonical`, content-addressed `Timeline`
  (meet-semilattice property-tested), provider-neutral value objects, `Tool`/`Toolset`,
  `Effect`/`Handler`/`Middleware`, `Provider`, pure `Context#render`,
  `Agent`/`Budget`/`ToolRunner`, `Channel`/`Sink`, ~~`ext/lain` tracing~~ (struck 2026-10-17: scaffold removed, no caller).
- **M1b–M3b — hands, observability, test infra, transport fork.** `[built]`: tools
  (`read_file`/`list_files`/`bash`), `Handler::Approving` + TTY, the NDJSON `Journal` + cost
  accounting, `spec/support` + VCR, and the RubyLLM transport fork with `AnthropicRaw`.
- **M3c — the bench.** `[built]` (this session): the shared law groups (since 2026-09-14 each
  included in its subject's own spec, the registry that swept them deleted), the `Context`
  combinators under `>>`, the `turn`/`repl` middleware phases, `:strict`/`:degrade` capability
  guarding, and `Bench::DryReplay`/`LiveReplay` + `Grader::Fixture`/`Rubric` + `Compare` +
  speculative branching. The committed *core*; the `[exp]`/`[parked]` fold-ins below remain future work.
- **M4-1 — the Rust Timeline.** `[built]` (this session): `Canonical`/`Store`/`Turn`/`Timeline` ported
  to `ext/lain` as `frozen_shareable` `TypedData`, digests byte-identical to the Ruby reference, the
  same shared law groups passing against **both** impls. **✅ Closed 2026-10-20**
  (`planning/specs/algebra-and-flip.md`): every Timeline, Store and stored event is built by
  `Dag::Factory` over `Lain::Ext`, the Ruby `Event`, `Store` and `Timeline` are deleted, and the
  Rust is held to native `proptest` laws, the shared groups, a frozen conformance corpus
  (`ext/lain/corpus/`) and a `cargo-mutants` baseline in place of a second implementation.
  **✅ Done:** `planning/specs/rust-findings-resolution.md` — resolved the 2026-07-15 `ext/lain`
  findings (loud walks on corrupt chains, idiomatic errors via thiserror, FFI naming/dedup,
  Digest/Role domain types, edition 2024). (Stale "Planned" marker fixed 2026-07-17 — the plan
  doc itself has read `status: done` since before this chunk.)
- **M4-2 — the Neovim frontend.** `[built]` (2026-07-15, `chunk-spine-agents-sweep-nvim.md`):
  journal-subscribing `Frontend::Neovim` skeleton, read-only `lain://timeline`/`workspace`/`diff`
  projections, and editable `lain://request` + `:LainResend` (a resend journals as
  `request_resent`, never mistakable for a real dispatch). Provider round-trip of an edited
  request remains later `[exp]` work.
- **Spec suite speed and flakes.** `[done]` `planning/specs/spec-suite-speed-and-flakes.md` (65
  cards, 2026-10-02): the measured fixes from `planning/spec-suite-solutions-research-2026-10.md`
  and the load flakes they exposed. Dev-box `rake pspec` median wall 116s to 58s at 12 workers,
  runs with a failure 9 of 15 to 0 of 15, and mixlib-shellout is gone from the bundle.
- **End-to-end journeys.** `[done]` `planning/specs/e2e-journeys.md` (11 cards, 2026-10-03):
  the real `exe/lain` chat and `lain up` cockpit driven against a stand-in that replays ollama
  cassettes, so `/manual-qa` rounds can skip the scenario sections the suite now drives. 8 journey
  files, 38 examples, about 82s serial; `rake pspec` 21,642 examples at a 61 to 66s wall.
- **Rust hot paths.** `[built]` `planning/specs/rust-hot-paths.md` (2026-10-20 to 2026-10-21): message
  adoption and an Agent-owned prefix-chain memo (a chat turn at 10,000 turns 169 ms to 27 ms), 3
  binding fixes, `wiring_spec.rb` off the real checkout, a mask listing that also masks what a
  nested repo or a sensitive-named link hides (since the 2026-11 hot-path fixes, a
  directory's names are classified again only when its mtime or ctime changes), YJIT tried and left off, and the GVL released with early
  cancel around ast_search, TreeSitter, Bm25 and Fuzzy through 1 helper, held for small calls. Next:
  path encoding, since the suite under a non-ASCII TMPDIR is red (211 examples, red before this plan).

**The bench now exists.** For the first time the project can *compare strategies*:
`DryReplay` re-renders a recorded Timeline byte-identically under one `Context` and yields a
deterministic diff under another, and `Compare` reports distributions over `n` runs (refusing to
compare mismatched capability-degraded sets). The remaining committed work — the key-gated **P**
cleanup and the **M4-2/M5/M6** bands — is inventoried with acceptance criteria in
[`planning/remaining-work.md`](planning/remaining-work.md); this ROADMAP layers the research- and
TODO-driven `[exp]` ideas on top and sequences them. Suite: **12272 examples, 0 failures, 14
pending**; RuboCop clean at default metrics; `cargo test` **288/0** (post
chunk-project-root-and-secret-boundary, 2026-08-09). The previous edition of this line read
*2513 examples and `cargo test` 86/0*, dated three weeks earlier — the suite had grown almost
five-fold underneath it. It is a headline figure nobody re-reads, so treat it as a date stamp
rather than a fact and re-measure before quoting it.

---

## Milestones

Each milestone lists committed deliverables, then the research- and TODO-driven additions folded in.

### M1b — the hands `[built]`
- `Tools::ReadFile`, `Tools::ListFiles` (tier 1, structured, no subprocess); `Tools::Bash` (tier 3,
  `Mixlib::ShellOut`, `live_stdout/stderr` attributed at source).
- `Handler::Approving` gating tier 3; `--yolo` to disable.
- `Frontend::TTY` on the alternate screen; `exe/lain` on Thor.
- README rewrite with topology + data-flow mermaid diagrams; `docs/devs/concurrency.md`.
- **Fold-in:** design `Tools::Bash`'s feedback by SWE-agent **ACI principles** — concise-but-informative
  output, guardrails that hasten recovery `[exp]`. Note that the "bash-without-pipes / allowlist"
  frustration (TODO 55–59) is *resolved later* by code-mode (M5), where a pipeline is a Ruby
  expression of allowlisted capabilities, not a shell string. Tier-3 `bash` is the free-form baseline
  we measure against.
- **Fold-in:** `read_file`/`list_files` reach **ambient, untracked files**, not just git-tracked — a
  named frustration (TODO 113). Tools are capabilities over the *filesystem*, not over the git index.

### M2 — observability & durability `[built]`
- `Journal` as NDJSON on its own fd (never stderr), synchronous, lossless.
- Per-turn usage and dollar cost, **aggregated over unique digests**. ~~`Handler::Recorded`~~
  (deleted 2026-09-14: it replayed a record nothing wrote; the tool phase keeps 2 interpreters,
  `Live` and `Mock`). Channel
  split to drop-oldest for the frontend. ~~Rust `tracing` spans merge into the same stream.~~ (struck 2026-10-17: the scaffold was removed; nothing emitted spans.)
- **Prioritization:** token cost is the **80%-of-variance performance proxy** (Anthropic) — invest
  here; it de-risks every later experiment. *Measurement lands before the seams.*
- **Fold-in:**
  - **Resume-after-crash as a property, not a feature** (TODO 3): resume = replay the Journal to the
    last durable content-addressed digest `[exp]`.
  - **Semantic breakpoints as debug middleware** and a `wtf?` REPL groundwork (TODO 50–54) — hooks are
    middleware, so a breakpoint is a middleware that yields to a REPL `[exp]`. See "The DSL".

### M3a — test infrastructure `[built]`
- `spec/support` glob; VCR with safe defaults (network blocked, `record: :none`, `LAIN_RECORD=1` to
  record); cassettes under `spec/fixtures/vcr_cassettes/`; shared example groups for provider parity
  and monoid laws. Lands first — the transport fork is a test-driven port.

- **`[exp]` The parallel spec run fails silently when a worker is killed.** Observed 2026-07-28:
  `rake pspec` reported `4523 examples, 0 failures` where a serial `rspec` reported `5518` — the
  OOM killer took a worker and `parallel_tests` exited non-zero **without naming the ~1000
  examples that never ran**. It reads as a broken commit; it is a starved machine. Three commits
  in one session were blocked by this, plus two runs that surfaced as Ruby crash dumps in
  unrelated specs (`improvement_spec`, `derivation_audit_spec`) rather than as failures.
  Mitigated for now by `Rakefile#spec_workers` — one fewer worker than physical cores, overridable
  with `LAIN_SPEC_WORKERS`. **Not fixed:** a dead worker should fail *loudly and specifically*.
  Worth having the hook compare the reported example count against a recorded floor, so a
  vanished worker is an error naming itself rather than a mystery. Context from the same box:
  each worker loads the whole suite (ActiveSupport + the compiled extension + fixture corpora),
  and `mempalace` was resident at 3.7 GB with `rust-analyzer` at 1.2 GB of 15.9 GB total.

### M3b — transport fork `[built]`
- Vendor the RubyLLM slice into `lib/lain/provider/http/` with provenance; their 5 non-VCR unit specs
  must pass unchanged; bootstrap their anthropic cassettes.
- Mutate red-green: `parse_completion_response` stops flattening; `Message`/`Content` → `Lain::Response`;
  retry journaling; Faraday logger → `Sink`. Differential-test `AnthropicRaw` vs. the SDK oracle.
- Adopt `state_machines` for the Agent (illegal transitions checked; `before_transition` → Journal).
- **Fold-in:** add a **local-model provider arm** (ollama) to the provider axis `[exp]` — cheap,
  private meta-tasks (memory-save gating, query sanitization, prune-scoring, and local **autocomplete /
  interactive prompting**) that keep PHI off the wire (TODO 31–33). The **harness-variance experiment** can run as soon as this + M2 + M3a exist. These meta-tasks are now formalized as the
  **oracle seam** — `planning/specs/oracles.md` (OR-1). **✅ Done:**
  `planning/specs/code-review-ollama-test-infra.md` — native-API `Provider::Ollama` (qwen3
  default, temp-0/seeded determinism arm), resolution of the 2026-07-14 code-review comments,
  and the matcher/test-infrastructure upgrade. (Stale "Planned" marker fixed 2026-07-17 — the
  plan doc itself has read `status: done` since before this chunk.)

### M3c — the bench: algebra, seams, graders `[built]` — *the center of gravity*
> **Committed core `[built]` (this session):** the combinators, all four phases, capability guarding,
> and the full `Bench`/`Grader`/`Compare` + speculative-branching surface. The fold-ins below remain
> `[exp]`/`[parked]`. ~~Known follow-up: `Agent::Accounting`~~ — **built**; usage is journaled per
> turn and `Ledger`/`Compare` price from the Journal, not `turn.meta`. CE-1/CE-2/CE-3 and
> `Bench::Rewrites` landed in chunk-cache-memory-hands (2026-07-13).
- `[built]` Property-tested laws, each held in its subject's own spec by `include_examples` with a
  population (`Lain::Algebra`'s registry and sweep were deleted 2026-09-14; the three DAG orders are
  Rust types since 2026-10-20: `Ext::Dag::RenderAncestry` and dominance (behind the sealed `MeetSemilattice`
  trait) and causal ancestry (`MaximalLowerBounds`)). `Context`
  combinators composing under `>>`, each declaring `requires`, selectable by name with
  `--context-pipeline`. All four middleware phases (`model`/`tool`/`turn`/`repl`).
- `[built]` `Bench::DryReplay`, `LiveReplay`, `Grader::Fixture`, `Grader::Rubric`, `Compare` with
  distributions and capability-set guarding.
- **Fold-ins (this is where most new work lands):**
  - **Tool-disclosure axis** promoted here from M5 — pure `Context`/`Toolset` work, no exec boundary
    needed; likely the highest-leverage cheap change `[exp]`.
  - **GEPA-style optimizer** over tool descriptions / prompt slots — turns the bench from a ruler into
    a *search* (metric = grader, textual feedback = Journal, cheap eval = dry replay). **Parked** (a
   lain-dev tool; land the bench and run strategies by hand first — see the self-improving harness
   in
    `first-class-concepts.md`). `[exp · parked]`
  - **Cache-aware compaction scheduling** (TODO 4): a scheduling policy on `Compact` (3c-2.3) — run
    only when the cache is already cold (idle > the model's *sliding* TTL, confirmed by
   `cache_read_input_tokens == 0`), with soft-defer + hard-cap while warm, plan-step completion as a
    trigger, and prepare-once-apply-on-resume for idle. Compaction rewrites only the *message* cache
   tier, so the forced-warm penalty is bounded. **Spec:**
   `planning/specs/cache-aware-compaction.md`. `[exp]`
  - **Cache economics** (HN 48883275 + `references/prompt-caching-mechanics.md`): cache-**write**
    attribution via a per-breakpoint **Request digest chain** journaled per call (rewrite count +
    depth + the turn that broke the prefix — `diverge_at` at the request level, CE-2); the
    **byte-identical-prelude invariant spec** (two processes, same bytes — `Canonical`'s second
    invariant finally tested, CE-3); **`lain bench prelude`** — the exact prompt decomposition by
    pipeline stage, no proxy, plus the follow-on budget lint (CE-7); price-model honesty — fresh
    `DEFAULTS`, TTL-aware write rate when a TTL arm exists, wall-clock $/sec in `Compare` (CE-6).
    Prelude size alone is an anti-metric — always grader × tokens × cache-write.
    **Spec:** `planning/specs/cache-economics.md`. `[exp]` (CE-1, the breakpoint-cap **bug fix**, is
    in the near-term sequence, not here.)
  - **Plan-shaped compaction**: compaction seams as **explicit, author-editable plan content**
    with per-chunk size estimates (annotations first, Journal-calibrated later) — the seam
    schedule makes compact/don't-compact a computable EV decision (rewrite cost vs
    estimated-turns-remaining × tokens removed). Execution shape at a seam is a **swept policy**,
    not doctrine: linear+rewrite vs **fork-per-step** (append-only mainline of step-closure
    records — appends never invalidate, so zero mainline cache churn, provable via CE-2) vs
    hybrids. Closure records are mostly **deterministic** (step id, criteria pass/fail via GG,
    diff digests, elided-span digests — attested, nothing lost) and **eager unit summaries**
    (PC-7: ollama one-shots fired concurrently as large tool results land, keyed by source
    digest so they never go stale) make seam-time compaction an assembly step, not a 1-minute
    stall. `cache-aware-compaction.md` remains the reactive fallback + hard-cap safety net.
    **Spec:** `planning/specs/plan-shaped-compaction.md`. `[exp]`
  - **Oracles — cheap one-shot deciders** (haiku / ollama / heuristic behind the `ask_human`
    promise seam): typed, content-addressed micro-decisions (prune-scoring, memory-save gating,
    spawn-time routing) that never render into the main conversation — tail-or-nothing placement,
    structure only at spawn, every Q&A journaled so `DryReplay` substitutes recorded answers
    (the same machinery as recorded human replies). The **decider-locus sweep** (heuristic vs
    ollama vs haiku vs inline vs model-self-directed à la DCP's `compress` tool) is the headline
    experiment: "when does a cheap gating model beat a regex," scored grader × tokens ×
    cache-write × wall-clock. Also adopts DCP's mechanical combinators — dedupe-identical-calls,
    purge-failed-inputs-keep-error, shared protected-pins policy (OR-6).
    **Spec:** `planning/specs/oracles.md`. `[exp]`
  - **Context-as-IVM — a lens, not a unit:** treat the 3c-2 combinators as incremental view
    maintenance over the append-only log (implementation guidance for `Prune`/`Compact`/
    `CacheBreakpoints`/`Recall`, seeded by OpenHands' **nine condenser strategies**), not a separate
    deliverable. `[exp]`
  - **Attested-context combinator** + a grader that verifies every fact traces to a `tool_result`
    digest (hallucination becomes structurally detectable) `[exp]`.
  - **Behavioral & verification graders** (HN scan, `planning/hn-agent-landscape-2026-07.md` #1): a
   **two-pass verification wrapper** (a refutation pass filters false positives — a generic
   decorator
    over any rubric grader, reusable bench-wide), a **tool-steering detector** (declared
    description vs observed selection frequency), and a **frustration/repair grader** that walks a
    behavioral signal back through the DAG to the turn that caused it (attribution only our
    content-addressed lineage can do). All offline over the Journal, all `DryReplay`-substitutable.
    **Spec:** `planning/specs/graders.md`. `[exp]`
  - **Tool-call repair + guardrail stack** (HN 48883275 §4 + Forge id=48192383): the repair middleware
    (`tolerant` / `tolerant-and-tattling`) composed as a *sequence* — validate → rescue-parse →
   **prereq/step-enforce** → nudge-retry — each a `Middleware` in the monoid; scored by
   **compounding
    accuracy over N steps** on a **local 8B** (where the lift is visible), and a **per-phase toolset
    narrowing** guard (attenuation made dynamic mid-run). Shape, never safety — never reachable by a
    validator that sounds like a security control. `[exp]`
  - **DSL / grammar-constrained tool interfaces** (HN scan #5): GBNF grammar-constrained decoding as
    a local-model Provider variant (mask illegal tokens, no retry) vs post-hoc `Tool::Input`
    validate+retry; the ast-grep catalog exposed as a DSL-shaped tool; a per-tool declared-effects
    catalog (Jacquard effect rows = `Tool::Input` extended from shape to capability). Watch the
    validator-green-but-non-functional trap — score a non-functional check, not just "it parses."
    `[exp · parked]`
  - **Per-effect external-$ budget + recursive subagent ceiling** (HN scan #7, the DN42 bankruptcy):
   extend CE-6's cost model with a **tool-side external-cost** dimension (egress/instance $,
   invisible
    to a token cap) and a **per-lineage spawn ceiling** that hard-stops mid-run before a bill lands.
    `[exp · parked]`
  - **DELEGATE-52-style corruption fixture** (HN scan Tier-3): a long-workflow document-edit fixture
   (their naive `read_file`/`write_file` harness corrupted ~25% — *exactly what we vary*); A/B naive
    vs structured edit tools, beside the "Hey" fixture. `[exp · parked]`
  - **Start the memory sweep with `Manifest`** the moment the bench exists — no index, cache-stable.
  - **Pluggable prompt slots** — named holes the user fills with **markdown partials** (Rails-view-
    partial model) for durable, rarely-changed **freeform system-prompt adjustment** and **per-role
   behavior** (test-engineer / orchestrator). Fills live at `.lain/slots/<name>.md`, rendered via
   ERB
    in a **purity-enforcing locked binding** (impurity fails loudly), output content-addressed with
    slot digests journaled; rare mutation keeps them cache-safe in the prefix. CLI transparency now,
    Neovim-annotated in M4. **Spec:** `planning/specs/prompt-slots.md`. `[exp]`
  - **The experiment DSL** (RSpec/`factory_bot`-style) as the interface to `Bench`/`Compare` — a
   lain-dev tool, **parked** for now (design sketch in "The DSL" below); the bench works without it.
    `[exp · parked]`
  - **User-injectable middleware** (TODO 44): users add their own `model`/`tool`/`turn`/`repl`
    middleware into the stack via the DSL — a testable hook *is* middleware `[exp]`.
    Landed 2026-10-07 per `planning/specs/config-middleware.md` (item 53).
  - **Grader from Gherkin** (TODO 82–85): `/research` + `/plan` produce human-approved Given/When/Then
    acceptance criteria — a transient structured-English **IR**, not `.feature` files — that the
    test-engineer role (M5) turns into tests in the **lain user's** framework (rspec/pytest/jest/…);
   those tests *are* the `Grader::Fixture`. **Spec:** `planning/specs/grader-from-gherkin.md`.
   `[exp]`

### M4 — Rust timeline, Neovim, and time-travel `[planned]` (4-1 `[built]`)
- `[built]` (M4-1) Persistent Merkle DAG behind the existing interface; the same property tests pass
  unchanged, against **both** the Ruby and Rust impls. Cache-break localization. Speculative branching.
  In `ext/lain`, `frozen_shareable`, digests byte-identical to the Ruby reference. Since 2026-10-20
  the Rust DAG is the only one: the Ruby impl is deleted and its answers are frozen in
  `ext/lain/corpus/`.
- `[planned]` (M4-2) Neovim frontend with the **editable `lain://request` buffer** (edit it,
  `:LainResend`, watch what changes).
- **Fold-ins:**
  - **The Workspace Timeline** — **✅ landed 2026-07-17** (write side `b2b1051`, restore `03ef086`):
    a second content-addressed DAG of file snapshots (`:snapshot` events) paired with the
    conversation DAG — independent rewind of files vs. conversation. From Cline. The
    `Handler::Approving` coupling (cheap rollback made `--yolo` safe) closed with the flag's
    removal.
  - **Attention-following context** (TODO 17–21): the human's Neovim quickfix/marks/jump-history/
    registers as a live relevance signal (Aider-style ranking personalized to *live attention*).
    Editor state is **Workspace-shaped**: sent-not-stored, rendered after the last cache breakpoint
    (it changes every turn), snapshotted in ONE `nvim_exec_lua` batch, and journaled with the
    Request so `DryReplay` can reproduce the turn. A swept axis (none / quickfix-only / full /
    recency-scored), not a feature. Registers are a secret-leak surface: conservative allowlist,
    byte caps, opt-in. See `planning/interface-integration.md`. `[exp]`
  - **Plan-iteration as a diff-driven review + CRDT collab-buffer** (TODO 34–42): plans are templates
   with named **`COMMENT` annotation slots** the human fills — the plan-side twin of the
   prompt-slots
   arm — and the diff + those inline comments drive the next agent action; human and planner co-edit
    live `[exp]`. See `planning/crdt-exploration.md`.
  - **Aider's repo-map** (tree-sitter + PageRank) as a `Context` combinator `[exp]`.
  - **Full-prompt transparency** in the `lain://request` buffer: render the *whole* prompt with slot
   boundaries and **cache breakpoints annotated** (holes above the cache line = expensive to change;
   holes in the uncached tail = cheap), shown as a **diff against the base template**. Disclosing
   the
    harness, made visible — the inspection half of the prompt-slots arm. `[exp]`
  - **Spatial "where did the agent work" replay overlay** (HN scan Tier-3, Mindwalk): the Workspace
    Timeline already records which files each Effect touched — a spatial change-density overlay over
    the codebase is a *query over existing data*, not new instrumentation; an off-track detector for
    comparing orchestration tactics. See `planning/interface-integration.md`. `[exp · parked]`

### M5 — orchestration, memory, code mode `[planned]` (orchestration core `[built]` 2026-07-15)
- `Tool::Subagent` (async, attenuated, supervised). `Tool::Todo`. `Memory` (content-addressed,
  `Manifest` + `Bm25`), `Context::Recall` after the last cache breakpoint. **✅ Done (2026-07-15):**
  `planning/specs/memory-read-path.md` — the 5-3.1/5-3.2 close-out (manifest + `memory_read`
  wired into the live session, replay-side memory roots, Bm25 root-keyed cache). Server-side context editing
  as a comparison arm. Structured `edit_file` (`str_replace` + read-before-write). Choose the
  concurrency model. **Code mode** — `eval_ruby` against a persistent binding.
- **✅ Landed 2026-07-15** (`planning/specs/chunk-spine-agents-sweep-nvim.md`): fibers adopted in
  the agent loop (`Async` + a `Sync` bridge for non-reactor callers, structured cancellation —
  5-0.2/5-0.3); the `Lain::Event` envelope + Turn collapse (TL-1/TL-2) and the projections
  (TL-4 — mailbox/workspace_at/provenance/unique-usage); `Tool::Subagent` one-shot + actor +
  within-turn concurrency (5-1.1–5-1.4); `ask_human` as a promise (OM-4); and the role catalog
  on prompt slots (OM-5/PS-3). **Two cards deliberately stayed off main, awaiting a human
  decision** (see ROADMAP § Near-term sequence item 8): TL-3 (`meet`/`diverge_at` generalized
  over the causal DAG — the projection `causal_meets` vs a redefinition of `meet`) and TL-5
  (the Rust re-port, blocked on TL-3). **✅ Both ruled and landed 2026-07-17** — see item 10
  below: TL-3 ruled enriched (a) (render meet byte-unchanged, set-valued `causal_meets`, new
  `dominator_meet` checkpoint primitive); TL-5 landed as the T25 Rust re-port, un-parking all
  four digest-parity pendings. (2026-09-14: the render meet is now `Dag::RenderAncestry`, Rust's
  `Ext::Dag::RenderAncestry` alone since 2026-10-20, and
  `causal_meets`/`dominator_meet` live only in Rust, as `Lain::Ext::Dag::CausalAncestry` and
  `Lain::Ext::Dag::Dominance`; the checkpoint primitive is still unwired.) **Remaining M5 tail:**
  grader-from-Gherkin; the edge-grain
  provenance question for OM-1/OM-6 (today's parent→child `tool_result` link stays
  correlation-grain only, no causal edge — the 2026-07-17 chunk left this open by design).
- **✅ Landed 2026-07-17** (`planning/specs/chunk-meet-supervision-fanout-interface.md`): the
  Workspace Timeline write side + OM-6 supervisor reactor (actors become model-dispatchable, a
  queryable registry) with replay-restart (`bin/demo-supervision`); the sibling-template prefix
  arm (CE-4) + `stream_started` and stagger scheduling (CE-5, `bin/demo-fanout`); role→spawn
  glue (`Context#cache_marked` risk spent knowingly) and the `Embedder` model-id reader closed
  as RES4/RES3.
- **Fold-ins:**
  - **Event-sourced orchestration** (TODO 27–30): fibers (`Async` / socketry); the Store is the event
    log and mailboxes are projections over it; `ask_human` returns a **promise** (continue working,
   block only when the answer is actually needed); **one-shot *and* long-lived actor** subagent
   modes;
    supervision = replay-to-checkpoint (the same machinery as M2 resume). A whole team's run is
   forkable/replayable — you can *substitute a model for the human* from recorded replies for
   offline
    evaluation. **Spec:** `planning/specs/orchestration-model.md`. `[exp]`
  - **Supervision trees + checkpoint restart** (TODO 27 + 3) — **✅ landed 2026-07-17** (`b315b60`
    reactor, `fe9de76` replay-restart flagship, `bin/demo-supervision` ships): the orchestrator is
    a supervisor; a crashed subagent restarts from its last content-addressed checkpoint
    (Workspace Timeline).
  - **Meta-agents that study the harness** (TODO 94–100): the **court-clerk** (records memories from
   subagent timelines = the "dreams"/consolidation pattern, auditable because content-addressed) and
   the **friction-observer** (watches the Journal for harness friction, emits *experiment proposals*
    into the GEPA loop → a **self-improving harness**) `[exp]`.
  - **Spawn prefix strategy as an axis** (CE-4 — **✅ landed 2026-07-17**, `5b077c9`): fresh-root |
    fork-the-parent | sibling-template is a policy object at the spawn seam, **orthogonal to** the
    one-shot/actor lifecycle axis — the sibling-template arm now ships alongside fresh-root/
    inherit, preserving cache-sharing via `AttenuationPosture :handler_union`. Enables
    **fork-worker** (the HN thread's unresolved argument, answerable only by a bench — still
    open, `[exp]`) and **cache-sibling fan-out** (1 template write + N−1 reads via `stream_started`
    on the Channel + stagger scheduling — CE-5 **✅ landed 2026-07-17**, `b2967b9`/`738f83e`,
    `bin/demo-fanout` ships).
  - **Orchestration arms** (see `planning/orchestration-experiments.md`): single-thread ·
   orchestrator-worker · fork-worker · cache-sibling fan-out · dual-ledger (Magentic-One) · handoff
   ·
    LATS · MoA · adaptive router · shared-artifact (CRDT). Build the *comparison* before the fleet;
    each worker is worktree-isolated, and where tests collide (ports, DBs) they get a container or a
    separate DB schema (TODO 71–73).
  - **Code mode subsumes bash pipelines**, and **handles to out-of-context data** let the agent
    orchestrate computations over corpora it never loads (the medical-corpus unlock; smolagents'
    `PythonExecutor` ABC + state-dict-with-subagents-as-callables is the reference) `[exp]`.
  - **Control-flow-as-code vs prompt-driven loop as an axis** (HN scan #3, "Agents need control flow,
    not more prompts" + loopcraft): a coded state machine vs a prompt-driven ReAct loop over the
    **same Toolset** — measures how much loop reliability is control-flow vs prompt with tools held
    fixed (Lain owns the loop, so this is a first-class swept axis, not a hack). Emits per-iteration
    loop-depth / repeated-tool / no-progress Journal events. See
    `planning/hn-agent-landscape-2026-07.md` #3 + `orchestration-experiments.md`. `[exp]`
  - **git-for-its-mind** tools (`fork_and_try`, `rewind_to`, `diff_branches`) `[exp]`; the
   **self-crystallizing toolset** (promote successful code-mode fragments to versioned capabilities,
    TODO 104) `[exp]`.
  - **Agent role catalog** — orchestration roles are **attenuated subagents** (capabilities, not
    config), each `toolset.only(...)` + a role prompt slot: a **dev**; a **test-engineer** authoring
   Gherkin acceptance criteria that become `Grader::Fixture`s (TODO 82–85); specialized
   **reviewers**
   — SRE/perf, DBA/migrations, security/devops, dovetailing the `security-review` skill (TODO
   86–90);
    a **researcher** (TODO 60); plus the **court-clerk** and **friction-observer** above. The
    orchestrator fans out to, and merges, whichever roles the task structure calls for. **Built-in
    catalog + `.lain/slots/role/<name>.md` overrides (PS-3); user-defined roles are a longer-term
    goal.** See `planning/specs/orchestration-model.md`. `[exp]`
  - **Isolation as a swappable backend; egress as an observable Effect; credential brokering**
    (HN scan #6): microVM / container / bwrap as a *compared* knob (not just an exec seam); every
    allowed/denied network attempt an attributed Journal event; secrets stay host-side and proxied,
   never entering the sandbox (fits "Workspace is sent, not stored", keeps digests credential-free).
    Field lesson: the sandbox is the easy 10%, the policy engine + credential brokering the 90%.
    `[exp · parked]`
  - **Smaller parked arms** (HN scan Tier-3): **summary-inheritance** as a third CE-4 spawn-prefix
    strategy (fresh-root / fork / summary); the **DOWN/UP-loop** framing (loopcraft) as a lens over
    the four middleware phases + the human-loop-as-blocking-Middleware. `[exp · parked]`

### M6 — Rust round two & the retrieval sweep `[planned]` (retrieval sweep `[built]` 2026-07-15)
- Exec-boundary hardening and parallel tools remain `[planned]`; the **one Rust-implemented `Tool`**
  shipped as structural code search (two Rust bindings + five tools) — see the landed note below.
  **✅ Landed 2026-07-15** (`planning/specs/chunk-spine-agents-sweep-nvim.md`): `Memory::Vector`
  (exact cosine in pure Ruby over an `Embedder` seam — `Embedder::Ollama`/`nomic-embed-text`,
  `Embedder::Static` for determinism; usearch declined by the five-rule binding test at bench
  scale), `Memory::Hybrid` (RRF k=60), `Memory::Graph` (pure-Ruby wikilink N-hop; petgraph
  declined by the same test), and `lain bench sweep -k 5` — deterministic five-arm recall@k +
  tokens-on-recall over committed fixture embeddings, zero network, byte-identical across runs.
  Measured: vector .667, graph .438, bm25 = hybrid = manifest .333 — **hybrid did not beat
  vector** on this corpus (RRF dilution when one arm dominates), reported honestly rather than
  gamed; the corpus/fusion question is a follow-up, not a re-run.
- **✅ Landed 2026-07-18** (`planning/specs/structural-code-search.md`): the **structural** retrieval
  arm and M6's outstanding *one Rust-implemented `Tool`*. Two `ext/lain` bindings — `Ext::AstGrep`
  (ast-grep metavariable matcher) and `Ext::TreeSitter` (raw tree-sitter queries), both stateless,
  deeply-frozen, exact-pinned — behind five read-only tools: `ast_search` (structural code search),
  the `ast_dump`/`test_pattern` inspect pair (the model self-corrects a silently under-matching
  pattern), `code_outline`, and `file_symbols` (role-tagged symbol table from lain's own MIT
  tree-sitter queries). Degrades identically across typed/untyped code — the dependable modality
  where the graph layer (SCIP) is lossy. Pattern library seeded from `~/.zsh/ag_helpers`.
  **Deferred:** the role-catalog `only`-set wiring (the tools live in `base_tools`; attenuated role
  access is a follow-up because it must regenerate byte-identical prompt-cache tool-block specs), and
  `file_symbols` for **python** (ruby/typescript/rust shipped). Follow-ups in the spec: `method_call`
  over-report, paren-less `def`, grammar trim.
- **Structural memory** vs. structural code *search* above: the former recalls by trajectory *shape*
  (a fifth modality), the latter matches code by AST shape. Distinct.
- **Fold-ins (grounded in `references/memory-and-retrieval.md`):**
  - Grade on **LongMemEval** abilities + **ConvoMem** abstention + **MemBench** capacity; the arms to
    beat are **Zep**'s and MemPalace's temporal KGs vs. Lain's content-addressed versioning on the
    `knowledge-updates` split.
  - Adopt MemPalace's borrowable designs: the **AAAK symbolic index** as `Manifest`, the
   **"signal-not-gate"** retrieval-safety invariant, the **query sanitizer** (a contaminated query
   is
    a silent recall cliff), candidate-local **BM25 reranking**.
  - **Structural memory** (`petgraph` subgraph-isomorphism): recall by trajectory *shape* — a fifth
    modality BM25/Vector/Hybrid/Graph can't express `[exp]`.
  - **git-blame as attested, causal context** (TODO 22–26): code carries its commit lineage; git log
    as a procedural-memory corpus; **commit summaries pre-computed and keyed by SHA** as a lazy,
    expand-on-demand context artifact for the planner/debugger `[exp]`.
  - **Journal-native retrieval, ranked by lineage/outcome** (HN scan #4: deja-vu + zby's four-field
    taxonomy): index the Journal itself as the memory corpus (the turns we already own,
   content-addressed), with **index-time secret redaction**; rank hits by **successful
   `spawned_from`
    lineage/outcome**, not just lexical score, so an abandoned branch's close text loses to a
    proven turn — a hybrid BM25+lineage arm no flat verbatim index can express. zby's four-field
    record (substrate · form · lineage · authority) is an axis-set for the sweep; "storage ≠
    activation" is "capabilities not permissions" for memory. See
    `planning/hn-agent-landscape-2026-07.md` #4. `[exp]`
  - **Local-model fidelity + tiny tool-callers** (HN scan Tier-3): treat chat-template / tool-call
    fidelity as a *named measured variable* on the ollama arm (where small models silently break); a
    **26M distilled tool-caller** as a candidate Provider variant ("tool-calling is
   retrieval-and-assembly, not reasoning"); **in-process vs out-of-process inference overhead** as a
    measured trade-off (LibArgus argues the opposite of our exec split for the inference hot loop).
    `[exp · parked]`

---

## Research tracks — first-class concepts

Parallel to the milestones. These are *nouns* the substrate makes possible (see
`planning/first-class-concepts.md` and `planning/crdt-exploration.md`). Most can be de-risked in
Ruby before any Rust.

| Concept | Sparked by | Home | Ruby-first? |
|---|---|---|---|
| Context as **incremental view maintenance** | the monoid + persistent structures | M3c | ✅ |
| **Handles** to out-of-context data (code-mode) | code mode + `lain-daemon` | M5 | partly |
| **Workspace Timeline** (files as a 2nd DAG) | Cline checkpoints | M4 | ✅ |
| **git-for-its-mind** (fork/rewind as agent tools) | O(1) fork + TODO time-travel | M4/M5 | ✅ |
| **Attested context** (digest-chain provenance) | git-archaeology (TODO 22–26) | M3c/M5 | ✅ |
| **Structural memory** (recall by shape) | TODO archaeology + `petgraph` | M6 | partly |
| **Self-crystallizing toolset** | promote ad-hoc scripts (TODO 104) | M5 | ✅ |
| **Message-DAG orchestration** (human as agent) | TODO 27–30 | M5 | ✅ |
| **Self-improving harness** (friction-observer → GEPA) | TODO 96–100 | M3c→M6 | ✅ |
| **Cache-aware compaction** | TODO 4 | M3c | ✅ |
| **Cache economics** (write attribution · digest chain · spawn prefix axis) | HN 48883275 + caching mental model | M3c/M5 | ✅ |
| **Oracles** (one-shot deciders behind the `ask_human` promise seam) | TODO 31–33 + DCP review | M3c/M5 | ✅ |
| **Plan-shaped compaction** (seams as plan content · fork-per-step · eager unit summaries) | 2026-07-13 interview | M3c/M4/M5 | ✅ |
| **Shared-artifact editing** (CRDT blackboard) | TODO 27 + CRDT | M5/M4 | partly |

---

## The DSL — RSpec / factory_bot for the bench

> **Parked `[exp]` — a lain-dev tool.** This is a design sketch, not near-term scope; the bench (M3c)
> works without it. Kept here because it's the intended shape for defining experiments once the bench
> exists.

Ruby's DSL flexibility (block `instance_eval`, `method_missing`, trait builders) is the natural
interface to a study bench. `RSpec` and `factory_bot` are the models: **experiments read
declaratively, arms are traits, and the whole thing is diffable.** `[exp]`

An experiment is a swept axis with graded arms over distributions:

```ruby
Lain.experiment "tool description raises correct-call rate" do
  suite   :medical_extraction            # a Grader::Fixture
  runs    20                             # distributions, never single-run

  arm(:terse)   { toolset.describe(:search, TERSE) }
  arm(:verbose) { toolset.describe(:search, VERBOSE) }
  arm(:aci)     { toolset.describe(:search, ACI) }   # SWE-agent principles

  grade   :rubric, criteria: CRITERIA    # LLM judge in a separate context window
  compare :correct_call_rate, :tokens, :cache_hit
end
```

Toolsets and contexts are `factory_bot`-style factories with traits (capabilities attenuated by
trait, exactly as the plan wants):

```ruby
Lain.factory :toolset do
  tool :read_file
  tool :grep
  trait(:readonly)  { attenuate_to :read_file, :grep }
  trait(:with_bash) { tool :bash, tier: 3, gate: :approving }
end
```

Prompts are templates with named **holes** the user fills — a base layout, per-slot overrides, and the
whole thing content-addressed so `Compare` can diff two runs' prompts and refuse to compare across
different fills:

```ruby
Lain.prompt do
  slot :persona                          # Lain ships a default; the user overrides it
  slot :domain_framing, cache: :prefix   # above the cache line — expensive to change
  slot :output_contract, cache: :tail    # uncached suffix — cheap to change
  # holes render in a locked, pure binding: only content-addressed locals in scope
end
```

Orchestration topologies and hooks/middleware are declared the same way — which makes the TODO
"tool-call hooks are middleware, and middleware gets tested" (43–47) literal:

```ruby
Lain.orchestration :dual_ledger do        # Magentic-One arm
  lead    model: :opus
  workers 3, model: :sonnet, isolate: :worktree
  on_stall :replan
end

Lain.hook :model do |req, &downstream|    # a testable middleware
  break_here if req.cost > budget.ceiling  # semantic breakpoint → REPL
  downstream.(req)
end
```

And `wtf?` is the REPL primitive (TODO 52): print the current turn digest, cache status, spend, live
subagents, pending effects — then `fork` from the prompt to try a counterfactual. It's `rdbg` for the
agent loop, expressed in the same DSL.

> The payoff: an experiment definition *is* the record of what was swept. Because it's declarative and
> content-addressed alongside the run, `Compare` can refuse to compare two experiments whose swept
> axes or capability sets differ — no accidental apples-to-oranges.

---

## Interface & UX

Two frontends, one Journal — the agent knows about neither; both subscribe. TTY first (M1b), Neovim
next (M4). The window layer is a multiplexer concern; the editing surface is Neovim's; the transport is
the *same* msgpack-RPC that talks to `lain-daemon`, one idiom, two peers. The 2026-07-11 survey of the
actual desktop configs, the verified RPC probe, and the fleshed-out designs live in
`planning/interface-integration.md`.

**Window topology — tmux-native** `[shipped]` (TODO 7–16). The 2026-07-11 survey that settled
on tmux-native placement, with the desktop-config findings kept as a historical record, lives in
[`planning/interface-integration.md`](planning/interface-integration.md).
- ✅ `lain up` creates (idempotently) or reattaches to a `lain` tmux session — a `chat` window
  plus a session-scoped status HUD (`Lain::CLI::Up`, `plugin/tmux`). The `lain` process **owns
  the loop**; the chat window is `Frontend::TTY`. iTerm2's `tmux -CC` renders the same session
  natively on macOS — one mechanism, both platforms.
- ✅ `lain up --nvim` splits the window into an `nvim --listen` pane and a `chat` pane, both
  pinned to one cwd and one **deterministic socket** (`$XDG_RUNTIME_DIR/lain/nvim-<hash>.sock`,
  or `.lain/nvim.sock` when the project carries `.lain/`) so the editor and the chat that
  attaches to it cannot diverge. Lain prefers **attaching to the already-running editor** and
  spawns its own only as fallback (`plugin/nvim` owns the socket convention). `--nvim` without
  an `nvim` binary degrades to the plain chat window with a named warning.
- ✅ **The chat pane is a transcript, and the human types in a pane of its own** (item 48). The
  window is three panes: editor, chat transcript, and a `lain input` pane split beneath the
  transcript on its own Unix socket, `--no-nvim` dropping only the editor. That is what the
  "segregate the prompting area" bullet below asked for, taken one step further: a scrolling
  transcript cannot hold a prompt or refresh a HUD in place, so it holds neither. The pane is
  seated at a **floor** height rather than a fixed one, on a `window-layout-changed` hook.
- ✅ **Subagents get their own windows** — tmux-native, programmatic (`split-window`/`new-window`
  ids lain can track and kill), survivable across detach. `chat --windows` opens a read-only
  `lain watch` viewer window per spawn; `/fork` opens a window on the forked H-lineage. Per-pane
  session-scoped options (`lain up`) keep the global `tmux.conf` untouched.
- **Pane cwd = the agent's worktree** (TODO 71–73) `[exp]`: `Isolation::Worktree` already leases
  a per-worker checkout; wiring `split-window -c <worktree>` + a `role@branch` title so
  switching panes *is* switching isolated checkouts is the remaining step.
- **Idle detection is an interface signal** (TODO 4–6): the cache-aware compaction policy (M3c
  fold-in) needs to know "the human walked away" — tmux `client_activity`, `focus-events` (already
  on in the dotfiles), nvim `FocusLost`, and time-at-prompt are the sensors; the interface layer
  reports idleness, the `Compact` scheduling policy decides `[exp]`.
- **Segregate the prompting area from the Ruby REPL** (irb/pry/`rdbg`) — chat input and the live-Ruby
  console are distinct panes, never one interleaved stream. The chat-input half landed with the
  input pane above; the Ruby console still shares the chat pane through `/ruby`.
- **Crash-resume ↔ tmux-resurrect**: design `lain chat --resume` idempotent-by-default so
  `@resurrect-processes 'lain'` revives the bench after a reboot (TODO 3) `[exp]`.

**Neovim buffer surface** `[exp]` (plan Interface §; TODO 41–42)
- `lain://timeline` (the linear first-parent chain from one head — **not** the causal DAG) ·
  `lain://request` (**editable** — `:LainResend`) · `lain://workspace` · `lain://diff`. The
  **cache-annotated full-prompt transparency view** (prompt-slots arm) renders here.
- ✅ **The causal fan has a surface** (item 48, 2026-09-20). `lain://status` draws the live fleet
  as a nested tree, each child under the parent it was spawned from, and the input pane's header
  carries the top of it; that closes `planning/qa/README.md`'s long-standing known gap, which
  said no surface projected `spawn`/`child_turn` parent-child edges. `lain://timeline` is
  unchanged and still first-parent only, deliberately: the fan is a fleet view, not a chain
  view. The edge is carried by `Telemetry::ChildProgress` records **beside** each `:spawn`
  rather than in its body, because a spawn digest is an address a bench arm joins on and `lain
  watch` follows, and re-addressing every spawn in a project to feed a status line is not a
  trade this project takes.
- Markdown-rendered planning docs with inline annotation → the diff-driven plan-iteration loop
  (`planning/crdt-exploration.md` for the co-editing substrate).
- **Mermaid renders inline via `snacks.image`, pending a terminal switch.** snacks.nvim (installed)
  converts ```mermaid``` blocks itself (`mmdc` + ImageMagick) and draws them in-buffer over the kitty
  graphics protocol, auto-enabling tmux passthrough — but official alacritty ships no graphics
  protocol, so this requires moving to kitty (leaned; reference implementation, zen-mode already has
  a kitty block) or ghostty. Knock-ons: the default terminal and its `--class` spawn flags. On macOS,
  iTerm2 now implements the kitty protocol too — test with snacks' `SNACKS_*` detection override; if
  it holds, the Mac keeps `tmux -CC` *and* gets inline images.
  `markdown-preview.nvim` (bundles mermaid.js, scroll-synced) stays as the full-page review surface
  lain can trigger on `:LainPlan`. GitHub renders the same blocks once committed — one diagram
  source. Details: `planning/interface-integration.md` § Markdown & mermaid.

**Interactive debugging** `[exp]` (TODO 11, 53)
- `nvim-dap` over the interactive Ruby session; `rdbg --open` steps the agent loop from a third pane,
  whichever frontend is running. The dotfiles' dap config already has an attach-to-rdbg entry; align
  its transport (TCP port vs. rdbg's default unix socket) with how lain starts `rdbg`. `wtf?` (see
  the DSL) is the fast-path REPL introspection.

**Neovim-as-automation** `[exp]` (TODO 13–15, 48–49)
- Editor operations tier like any other capability. **Tier 1**: state snapshot, point-reads, and the
  inverse direction — lain *pushes* a quickfix list (`setqflist`) so "the 14 call sites I'm about to
  change" lands in the human's native review idiom. **Tier 2 allowlisted**: project-wide
  search-replace as `setqflist` + `cfdo s/…/… | update`, macro playback over a range, and **LSP
  through the user's already-running servers** (`vim.lsp.buf.rename`, references, diagnostics) —
  semantic refactors with zero lain-owned LSP processes. **Tier 3**: free-form `nvim_command` /
  `exec_lua` is shell-equivalent (`:!`, `system()` reachable) and gates like `Tools::Bash`.
- Coherence rules: when a buffer is loaded *and modified*, tool reads route through the buffer and
  writes go through buffer + `:update` (git checkpoints see disk); the agent never uses
  `nvim_input`/`feedkeys` (races the human) — only `nvim_buf_*` by id; one tool call = one undo block.

**The human is an actor — inbox, notifications, escalation** `[exp]` (TODO 29–30, 74–80, 101–103)
- The event-sourced orchestration fold-in (M5) already makes mailboxes projections over the Store and
  `ask_human` a promise; this is its **interface half**. The human's inbox is a queue they drain on
  their own schedule — never a modal prompt, since agents keep working until the answer is actually
  needed. Arrivals surface three ways, all from one notification middleware on the Channel: a dunst
  `notify-send` when the lain window is unfocused (an existing dotfile habit), a tmux status-line
  flag/count, and the queue itself rendered as `lain://inbox` (or a TTY view). Orchestrator
  escalations (TODO 74–80) are inbox items with an urgency field, not interrupts. **✅ The inbox
  half landed 2026-07-17** (`d0a3960`): `lain://inbox` + `:LainReply`, the TTY `/inbox` drain
  command, dunst arrival notifications (`d42cb44`), and the tmux status-line flag/count
  (`9b9ecd2`). **✅ An `[exp]` tail — richer inbox items and per-item targeting — landed
  2026-08-03** (item 27): `ask_human` asks a SET, answered as a markdown document in
  `lain://question`, opened per-item with `<CR>` from the inbox and attributed to the asker, which
  is now a subagent as often as the session's own agent. Orchestrator escalations with an urgency
  field remain `[exp]`.

**The remote surface — the human who is not at the desk** `[exp]` (research:
[`planning/remote-surface-research-2026-08.md`](planning/remote-surface-research-2026-08.md))
- The inbox above assumes the human is *at* the machine. A sideloaded Android app (Rust/Dioxus, the
  `../pitchcraft` build) reaching the desktop over Tailscale makes them an actor from anywhere:
  approve a parked tier-3 call, answer an `ask_human`, watch the run. **The approval seam already
  admits it** — `Approval::Queue` is N-surface by construction, `Pending#decide` takes a free
  `surface:` String (`queue.rb:184`), and `Lain::Notify` is a shipped out-of-band surface with
  dispatch, self-chosen correlation ids and `withdraw_settled` (`notify.rb:498`) to copy from. **A
  remote surface must not subclass `Approval::QueueSurface`** — that class exists so
  `AutoSurface`/`SecretSurface` *partition* the parked set (`auto_surface.rb:58` /
  `secret_surface.rb:107`, with a spec asserting the exclusive-or); a human surface races instead.
- **It is `auto_approve`'s missing half, and approval `auto` is a different thing entirely.**
  `AutoSurface` settles only on confidence; a `defer` "leaves the pending for the human surface or
  the fail-closed timeout" — and away from the desk there *is* no human surface, so every defer is
  `Approval::Queue::DEFAULT_TIMEOUT` seconds of wall clock followed by a denial. The run pays the
  latency and gets the refusal, on exactly the calls where judgement was worth having. Approval
  `auto` is **no longer approve-all** (item 48): it is the same ladder as `ask` — the triage rung,
  then the rule chain — with `Escalation::Remainder` at the bottom instead of the surfaces, so a
  triage deny or a rule deny still refuses, and a command barred by a withheld automatic output
  gets a *final* deny naming `/mode ask` as the way out. What it still does is **park nothing**,
  so a phone is inert under it exactly as it was under the old posture. The away-from-desk
  combination is therefore `ask` + `+auto_approve` + a remote layer — and that layer answers
  `alters_outcome?` **true**, so `Layer::Declaration` requires it to carry a lighter (`layer.rb`).
- **One prerequisite still falls out, and it is worth landing on its own.** `AutoSurface#settle`
  is a no-op on `:defer` (`auto_surface.rb:64`), so an abstention is journaled nowhere: the bench
  cannot count what the oracle punted on, and a remote surface has no honest "the oracle has had
  its say" trigger.
- **The second one is discharged, and the entry is corrected rather than deleted.** This bullet
  used to say the `notify` mode layer was declared `alters_outcome: false` with *no consumer
  anywhere in `lib/` or `exe/`* — a silently-active policy sitting inert in the tree — beside a
  dunstify Approve button that was a third *deciding* surface. Neither half holds. The layer
  (`layer.rb:88`) has a real consumer: `Frontend::TTY::Bell`, built with
  `raised: -> { layers.call.include?(:notify) }` and wired in production from `wiring.rb`, so
  while the layer is up an arrival rings the terminal bell and hands its note to tmux. That is
  the whole of what it does, and `alters_outcome: false` is therefore the right declaration
  rather than an unenforced one. The desktop notifier it was measured against no longer exists —
  `Lain::Notify`, `--desktop` and `LAIN_DESKTOP` were deleted in `c40ab419` — so there is no
  out-of-band deciding surface for a remote one to sit beside. Note for anyone re-checking: a
  grep for the *word* `notify` in the mode files finds nothing, because the consumer looks the
  layer up by symbol inside a lambda.
- **Scope is a frontend, not an approval remote** (ruled 2026-08-26). Visibility, history and remote
  chat are wanted too, and the two want different wires: an approval surface is request/response, a
  frontend is a durable subscription with backpressure and resume. Three tiers — **watch** (one more
  sink on `Journal::Tee`, at `CLI::Watch`'s read-only-by-construction posture), **answer** (the
  queue, plus a third producer on the rail `HumanReplies` and `Neovim::CommandInbox` already share),
  and **drive** (a `you>` line, which *extends* the Timeline and so routes as an inbox item that seeds
  a turn, never as a second prompt racing `Conductor`). Lain keeps the loop; the phone submits intent.
- **The wire is the one decision everything hangs on**, and the placement rule rules out `ext/lain`
  immediately. Leaning: `crates/lain-relay` reusing `rpc.rs`'s `Codec`, plus a shared
  `crates/lain-wire` so the pending/verdict schema cannot drift between daemon and app, with Ruby
  staying the dial-out `Core::Client` it already is. **The contract grows either way** — `rpc.rs`
  refuses msgpack-RPC notifications today and a subscription needs server push. Reconnect is the part
  already solved: durable sessions, `--resume`, the response WAL, and a content-addressed head the
  phone can name.
- **Blast radius is bounded twice before anything new is written.** `Escalation::Triage` is wired
  since F63 (`switchboard.rb:299`), so a protected path denies *above* the surfaces rung and can never
  reach a phone; and excluding region-carrying pendings is a one-line predicate. `Approval::Risk`
  (321 lines, built, **unwired** — item 29's "stays dead, as scoped") is the natural third bound and
  this is its first real consumer. The status screen owes `/introspect`'s discipline: render the
  `unreported` rows, because a plausible number read 20 miles from the terminal is F77 with better
  manners. `Review` stays at the desk — a phone should see *that* a review blocks, and no more.
- **Unmeasured, and named as such** (research § 8): the Dioxus Android build on this toolchain, the
  wake path (a foreground service vs. an ntfy buzz that opens the app), and real buzz-to-verdict
  latency against the 300s window — the number that decides whether a paired device earns its own
  timeout constant.

**Prompting-area autocomplete** `[exp]` (TODO 31)
- The ollama meta-task arm (M3b fold-in) names "local autocomplete / interactive prompting" but not
  its surface. Near-term: Reline's `completion_proc` (history, slot names, `@file` paths) — no ghost
  text in reline. The fuller answer is an nvim `buftype=prompt` buffer as an **alternate chat-input
  arm** — extmark ghost text works there, and the Frontend seam already makes input sources
  swappable.

**Line editors — one inputrc, four surfaces** (verified 2026-07-11)
- The chat prompt, irb, and rdbg are all **Reline**; the bash pane is GNU readline; all four read
  `~/.inputrc`. reline 0.6.3 supports the exact directives the dotfiles' *dropped* inputrc used
  (`editing-mode vi`, `show-mode-in-prompt`, vi mode strings) — restoring that one file makes every
  text-entry pane vi-mode with a visible mode indicator. `~/.editrc` is libedit = psql only.
  `Frontend::TTY#prompt` should adopt **`Reline.readmultiline`** (irb's own mechanism) — multiline
  input via termination block, demoting shift-enter/CSI-u to optional polish.
  Details: `planning/interface-integration.md` § Line editors.

**Approved interface experiments** `[exp]` (proposed & accepted 2026-07-11; feasibility notes with
verified machine checks in `planning/interface-integration.md` § Approved experiments)
- **One state feed, three renderers — tmux status primary**: cache warmth (last-request time vs.
  sliding TTL), fleet state, inbox count — published once by a Journal/Channel subscriber. The
  **tmux status line is the persistent HUD** (visible from every pane; session-scoped options so the
  global theme is untouched) with `monitor-bell` window flags; the TTY prompt shows a per-prompt
  snapshot (reline can't refresh mid-wait); an nvim lualine component reading `vim.g.lain_state` is
  optional enrichment, only visible when the editor pane is focused. Making cache economics
  *visible at the moment of typing* is the point. **✅ Landed 2026-07-17**: `StatusFeed` + tee
  (`86a2be0`), TTY prompt warmth (`66fd148`), `lain up` tmux HUD (`9b9ecd2`) — the nvim lualine
  enrichment remains `[exp]`. **Amended by item 48:** "reline can't refresh mid-wait" was a
  property of drawing the HUD into the pane that also reads the line. The input pane draws it
  above its own prompt and recomposes it on a cadence, so the cockpit's HUD is live while an ask
  runs and while you type. The reading behind it still only moves on an event, so the
  staleness caveat below is unchanged — what changed is the redraw, not the measurement.
- **Time-travel as editor motion**: in `lain://timeline`, cursor motion over a turn re-renders
  `lain://request`/`lain://diff` at that digest — scrubbing the session; `:LainFork` at the cursor
  opens a speculative branch. The human UI for `fork_and_try`/`rewind_to`/`diverge_at`; only a
  content-addressed timeline can do this.
- **Approvals in editor idioms**: the pending tier-3 queue as a list buffer (`<CR>` approve, `dd`
  deny, visual-select batch) and `dunstify --action` approve/deny buttons on notifications — both
  are views over `Handler::Approving`'s queue, no new authority. **✅ Landed 2026-07-17**: the
  queue behind `Handler::Gate` (`ab9a644`) and the dunstify approve/deny buttons (`d42cb44`); the
  editor list-buffer view over the same queue remains `[exp]`.
- **Human attention as a Journal stream** (opt-in): journal focus changes, idle gaps, and
  interventions as attributed interface events — the friction-observer correlates "human stepped
  in" with what the harness was doing, and replay reconstructs what the human was watching.
  Privacy-sensitive: opt-in, loudly flagged in the Journal.
- **Bench reports through the same pipeline**: `Compare` emits markdown + mermaid rendered by the
  snacks.image inline path — the experiment record read in the surface you work in, and an
  immediate dogfood of the mermaid decision.

**Config isolation — whose init.lua** (decided 2026-07-11)
- The **human's editor** runs their full personal config, always; lain's footprint is
  injection-at-attach (`nvim_exec_lua` bootstraps `vim.g.lain_chan`, `:Lain*` commands, `lain://`
  autocmds from lua shipped **in the gem**) so nothing lain depends on lives in dotfiles and version
  skew is impossible. **Headless automation / bench-replayed** nvim spawns `--clean -u <gem's
  init.lua>` — deterministic, plugin-free, `NVIM_APPNAME` rejected (a parallel profile that still
  drifts). Injected commands are namespaced, idempotent on re-attach, and version-handshaked.

**XDG conformance** `[landed]` (added 2026-07-11; landed 2026-07-16 via
chunk-fixes-xdg-resume-signals: `Lain::Paths` resolver, journal + reline history under
`$XDG_STATE_HOME/lain/`, session discovery directory-derived, `/tmp/lain` runtime fallback;
relative/blank `$XDG_*` treated as unset per spec; relative/blank `$HOME` **refused**
by `Paths::NonAbsoluteHome` since F50 — there is no further fallback, and a relative home made every
XDG path relative, which put machine state back inside the user's repository)
- Lain the CLI is an XDG Base Directory citizen: user config in `$XDG_CONFIG_HOME/lain/`, caches in
  `$XDG_CACHE_HOME/lain/`, durable state (reline history, session index) in `$XDG_STATE_HOME/lain/`,
  sockets and other ephemera in `$XDG_RUNTIME_DIR/lain/` (the nvim socket convention already assumes
  this; fall back to `/tmp/lain` when unset). Project-scoped `.lain/` is like `.git/` — a project
  artifact, not an XDG concern. Nothing lain-related ever lands as a bare `$HOME` dotfile.
  **Amended by F50 (2026-08-23):** the test of "project artifact" is what a file DOES, not where it
  reads well. The HUD's `state.json` was argued into `.lain/` by the `.git/` analogy and is rewritten
  every turn, so it belongs under `$XDG_STATE_HOME/lain/status/<project-hash>/` with the sessions and
  the epics. What stays in `.lain/` is what a user writes, reads back, and may commit.

**Onboarding — interview the user** `[exp]` (TODO 107–109)
- A first-run interview elicits the user's habits, domain, and working preferences, and **populates
  the `persona` / preferences prompt slot** (the prompt-slots arm) — so personalization is a
  content-addressed slot, not scattered config, and it becomes a swept axis like any other. MemPalace's
  `onboarding.py` is a reference.

> ✅ **Verified 2026-07-11** (probe: `planning/rpc_direction_probe.rb`, nvim 0.12.3 + neovim gem
> 0.10.0): a `Neovim.attach_unix` client **can serve inbound `rpcrequest`** — no `jobstart` host
> needed. `session.run` surfaces `Message::Request`; answer via `session.respond(id, value)`. Gem
> traps, every one of which the design had to bend around: writes **flush only on the loop's next read** (never
> respond-then-shutdown); `Message::Request` has no `#respond`; `session.run` blocks its thread; and
> `Session#main_thread_only` **raises off-thread**, so `Frontend::Neovim` owns ONE thread that both
> serves and sends, fed by an inbox queue (nested calls inside a callback ride the gem's
> Fiber-based `yielding_response`). Inbound handlers must enqueue-and-ack — a slow response freezes
> the *editor*.

---

## Near-term sequence

1. **✅ M1b–M3b — done**: hands, Journal + cost accounting, test infra, transport fork.
2. **✅ M3c — the bench — done** (this session): the `Context` combinators, the `turn`/`repl` phases,
   capability guarding, `DryReplay`/`Grader`/`Compare` + speculative branching. The thesis is
   unlocked.
3. **✅ M4-1 — the Rust Timeline — done** (this session): the persistent Merkle DAG in `ext/lain`, both
   impls green against the shared law groups. Since 2026-10-20 the Rust is the only impl (item 23).
4. **P — provisional cleanup** (needs a Console key): re-record the transport cassette, run the `:live`
   differential once, confirm the real rate-limit reset header. See `remaining-work.md` § P.
4b. **✅ Chunk done (2026-07-13)** — CE-1 (cap bug), CE-2 (`Request#prefix_digests` + journaled
   chain), CE-3 (two-process prelude invariant spec), `Bench::Rewrites` attribution, the memory
   write path (`Memory::Recorder`, `memory_write`, `JournalMemoryRoot`, `RefuseSecretWrites`),
   BM25 (`bm25` crate in `ext/lain` → `Memory::Bm25`) + `Context::Recall`, the session-state seam
   (`Session`, `edit_file` with the read-before-write contract, `todo_write`), and the 5-0.1
   concurrency spike (ShellOut **cooperates** with the fiber scheduler — idle-child measurement;
   5-0.3 must re-verify under stdout-flood). Cards, panel findings, and follow-ups:
   `planning/specs/chunk-cache-memory-hands.md`. (Subsumed the old items 5–6;
   `Agent::Accounting` had already landed pre-chunk. 3c-3.2, the repl middleware phase, turned
   out to be already built in `exe/lain`.)
7. **Early headline experiment** — quantify harness-induced variance (all prerequisites now built): a
   `DryReplay`/`Compare` sweep over the harness's own recorded sessions. The cache-write columns
   (CE-2) make this the study HN 48883275 could not produce: grader × tokens × cache-write, no
   proxy.
8. **✅ Chunk done (2026-07-15)** — the event spine, the M5 orchestration band, the M6 retrieval
   sweep, and the Neovim frontend, landed together
   (`planning/specs/chunk-spine-agents-sweep-nvim.md`):
   the `Lain::Event` envelope + Turn collapse (TL-1/TL-2), projections (TL-4), fibers adopted in
   the agent loop (5-0.2/5-0.3), `Tool::Subagent` one-shot + actor + within-turn concurrency
   (5-1.1–5-1.4), `ask_human` as a promise (OM-4), the role catalog on prompt slots (OM-5/PS-3),
   `Memory::Vector`/`Hybrid`/`Graph` + the gold-corpus sweep (`lain bench sweep -k 5`, 6-2.1–6-2.4),
   and `Frontend::Neovim` (4-2.1–4-2.3). **Two cards awaited a human decision and stayed off main:**
   TL-3 (`meet`/`diverge_at` generalized over the causal DAG — the projection `causal_meets` vs a
   redefinition of `meet`) and TL-5 (the Rust re-port, blocked on TL-3). **✅ Both ruled and
   landed 2026-07-17** — see item 10 below. **Remaining M5 tail (as of 2026-07-15):**
   OM-6 supervision (needs the Workspace Timeline), grader-from-Gherkin, the sibling-template
   prefix arm + `stream_started` (CE-5); plus new follow-ups from the plan doc: role→spawn glue
   (a seam-marked role bulk risks a 5-mark Anthropic 400 — spend the mark knowingly), an
   `Embedder` model-id reader, and the edge-grain provenance question for OM-1/OM-6. **All but
   the edge-grain provenance question landed 2026-07-17 too** — see item 10.
9. **Landed (2026-07-16)** — the 2026-07-16 review's blocker + majors, XDG conformance
   (§ Interface & UX), durable chat sessions + `--resume` (incl. SIGKILL/power-loss via a
   response WAL with resume-time salvage), and graceful-exit signals with a grace countdown:
   `planning/specs/chunk-fixes-xdg-resume-signals.md` — all 22 cards on main. Resume-after-
   crash is now a property (M2): chat journals a loadable session by default, the Loader
   reads open sessions and resume chains, salvage recovers paid-for responses without
   re-spending. Residuals recorded in the plan doc: OM-6 render-side snapshot seam, the
   interactive countdown at an idle prompt, provider field in the session header,
   always-AnthropicRaw-for-chat convergence, streamed-4xx retry coercion, live-429
   rate-limit-header confirmation.

---

10. **✅ Built (2026-07-17)** — `planning/specs/chunk-meet-supervision-fanout-interface.md`, all
   22 task cards landed, one commit each: the TL-3 ruling (enriched (a): render meet unchanged ·
   set-valued `causal_meets` · a new `dominator_meet` checkpoint primitive — research:
   `planning/dominator-meet-research-2026-07.md`; both now Rust-only, see M5 above) + the T25 Rust
   re-port un-parking the four
   digest-parity pendings; R.1–R.5 and the recorded residuals; the Workspace Timeline write side
   + OM-6 supervision with replay-restart (`bin/demo-supervision`); CE-4 sibling-template + CE-5
   `stream_started` + stagger (`bin/demo-fanout`); and the interface band (state feed + tmux HUD
   via `lain up`, queue-backed approvals with dunstify actions, the `lain://inbox` surface,
   buffer ergonomics). Record: the plan spec above and
   `planning/dominator-meet-research-2026-07.md`.

11. **✅ Landed — planned 2026-07-21, panel-reviewed** — two independent chunks authored via
   `/create-plan`, executable in either order:
   `planning/specs/chunk-parallel-tools-core-skeleton.md`
   (M6: parallel tool execution widened past `Subagent` with barrier semantics + the
   the old core binary crate's msgpack-RPC exec skeleton, `forbid(unsafe_code)`, confinement
   explicitly out of scope) and `planning/specs/chunk-gherkin-meta-agents-plan-compaction.md`
   (grader-from-Gherkin GG-1..5; the four meta-agents — court-clerk consolidation,
   friction-observer, harness-improver with the XDG improvements sink, and the auto-approver
   as an attributed approval surface; plan-shaped compaction PC-1..7 closed by the
   shape × density sweep; plus the owed `cache_profile` and `NonStringSlot` fixes as
   prerequisite cards).

12. **✅ Landed — planned 2026-07-23, panel-reviewed** — `planning/specs/chunk-ui-ux-tmux-nvim.md`:
   the UI/UX chunk — in-repo tmux + Neovim plugins, the `you>` command registry
   (/help /status /sessions /inbox /approve /model /rewind /fork /btw /quit /goal
   /ruby /meta), session forking with ephemeral journal-and-reap, the M4-2 provider
   round-trip of an edited `lain://request`, auto-approver wiring (`--auto-approve`),
   read-only per-subagent tmux windows (`lain watch`), `lain up` flag passthrough +
   `--nvim` cockpit, docs/devs/architecture.md, and the README/xmonad cleanup.

13. **✅ Landed — planned 2026-07-25, panel-reviewed** — `planning/specs/chunk-live-wiring.md`: the
   live-wiring chunk, closing the gap between five chunks of landed bench machinery and a chat
   session that uses almost none of it. Per-turn `Context` construction on the Agent
   (`PipelineSource`) with `Compaction::Scheduler`/`Need`/`Cold` **on by default**, backed by a
   frozen per-turn summary snapshot and eager summaries fired from the agent loop's long-lived
   reactor (not the reaping gather task); a per-model context-window book; the secret-write guard
   finally journaled, its oracle declines separated from credential-pattern hits, the memory-save
   heuristic recalibrated off unbroken-token shape, and `Oracle::MemorySave::Gate` wired live;
   plus two leaf gaps — four tools that ignore `worker_env.cwd`, and `causal_parents` dropped
   from journaled turn records (writer **and** the digest-verifying reader). Ruled out during
   planning with citations: `Plan::Runner` live wiring (a second execution mode, not wiring) and
   the tool-disclosure arms. **✅ Landed 2026-07-25** (`fddc8e3..56a7815`, 15 commits).

14. **✅ Landed — planned 2026-07-25, panel-reviewed** —
   `planning/specs/chunk-compaction-tiers-pins-isolation.md`: compaction tiers, pinned history,
   and isolation invocation. The summarizer becomes a *tier* (selectable provider/model, spend
   journaled through `Telemetry::OracleAnswer`, and a **custom deterministic tier** of user
   summarizer classes answering `suitable?`/`compact` from `.lain/summarizers.rb`, consulted
   before any model call); a human can **pin** history the compactor may not touch, with `/goal`
   objectives auto-pinned, which discharges the binding pre-ruling that `Compaction::Head` must
   become protected-aware in the same change; and the isolation backends built in chunk 11 become
   invocable from both `lain chat` and the bench, with a worker's commits preserved to a private
   ref before its worktree is reclaimed and conflicts resolved by a forked subagent. Folds in
   live-wiring follow-ups 13 and 14 (per-turn `Need` from the live model, and a compaction cost
   record that refuses to quote figures it cannot stand behind). Ruled out during planning with
   citations: the `name:verb` command-modifier grammar, and the conversational **span**
   summarizer (distinct from the per-result eager tier — a span's boundaries move every turn, so
   its cache key and invalidation are unsolved).
   **✅ Landed 2026-07-25** (`ad72d5d..2e828a6`, 15 commits), with two scope corrections found
   during execution and recorded as tickets rather than quietly dropped: **isolation reached no
   consumer** — the bench has no `arms` subcommand to attach `--isolation` to (Deviation 8, spec
   ticket 7) and nothing on the chat path constructs an actor-mode subagent (Deviation 9, spec
   ticket 13), so deliverable (C) landed as a wired seam ahead of both callers; and the chat fleet
   has no per-actor completion seam, so chat isolates workers without handing their commits back
   (spec ticket 6). Closed out **2026-07-26**: the four `exe/lain` flags the chunk's own cards
   assigned to the orchestrator (`--isolation`, `--summarizer-provider`, `--summarizer-model`,
   `--summarizer-max-tokens`) had never landed, so tiers A and C were unreachable from the command
   line; `spec/lain/cli/chat_flags_spec.rb` now parses the CLI subtree and fails when a flag the
   code reads is declared by no command, and the README, `docs/users/commands.md`, and
   `docs/users/providers/ollama.md` describe three summarizer tiers, pins, and isolation's real reach.

15. **✅ Landed — planned 2026-07-27, panel-reviewed** —
   `planning/specs/chunk-algebra-vocabulary.md`: the algebra vocabulary. Lain already maintains a
   monoid (`Context::Combinator#>>`), a commutative monoid (`Usage#+`), and a meet-semilattice on
   two
   of `Timeline`'s three meet-ish operations — and every one of those facts is evidenced only by how
   a
   method behaves plus an `include_examples` call in a spec, with nothing in `lib/` saying so. This
   chunk names the properties as modules (following `Lain::ContentAddressed`), declares them
   **per-operation** where the structures live (so `#causal_meets` can be declared *not* a
   semilattice, with its reason), and makes the declarations do real work via a registry-driven law
   sweep that refuses any claim with no means of proof and proves every refutation by asserting the
   law actually fails. Applies the same vocabulary to existing code: `DedupeToolCalls` and
   `PurgeFailedInputs` already analyze-then-map, and naming that factoring makes their analysis
   inspectable and their output traceable to its input. Closes a Rust gap too —
   `ext/lain/src/dag.rs`
   claims a meet-semilattice in its module doc and tests 2 of the 4 laws. Ruled out with citations:
   algebra traits in Rust (no production caller, and a second Rust-native parity suite would fork
   the
   differential oracle), and declaring `Regular` / `Store` idempotence / `Canonical` determinism
   (each
   needs a generator under the sweep's contract).
   **Superseded 2026-09-14.** The registry, its declarations, its sweep and its seal are deleted:
   each live operation's laws run as `include_examples` in its own spec, a deliberate negative is an
   ordinary example that shows the named law failing, and an operation with no production caller
   (`Middleware`'s `>>`, `Replacement#+`) went with it. The Rust ruling reversed on its own
   condition: the three DAG orders are now zero-sized types, the two semilattices behind a sealed
   `MeetSemilattice` trait whose production callers are the generic `meet_via`/`below_via` bindings, and
   `CausalAncestry` implements `MaximalLowerBounds` instead.

16. **✅ Landed — planned 2026-07-27, panel-reviewed** —
   `planning/specs/chunk-derived-context-timeline.md` (**requires chunk 15**): the derived context
   timeline. Compaction
   stops being a render-time projection and becomes a **second lineage** — a derived `Timeline` in
   the same content-addressed Store whose replacement events name the source events they subsume
   via `causal_parents`, so the session timeline stays the lossless record while the derived chain
   is what the provider sees. Promotes the Context-as-IVM lens (this file, above) from
   implementation guidance to a materialized, addressable, diffable artifact, and discharges
   `chunk-compaction-tiers-pins-isolation.md` follow-up 2 (the deferred span summarizer): its
   "a span's boundaries move every turn, so its cache key is unsolved" objection is answered by a
   derived chain having a content address. Carries a **pluggable strategy seam** — model
   summarization through a replayable oracle, and a deterministic zero-cost elision — because
   collapsing a span by asking a model, dropping it, and marking a finished plan step are three
   policies over one span and should be swappable like every other axis. Also fixes a correctness
   bug the planning probes found: the shipped compacting render is **Anthropic-invalid** at every
   `keep_last` (the assistant summary lands at `messages[0]`, the default `--compact-keep 20` adds
   a second consecutive assistant, and the boundary splits `tool_use`/`tool_result` pairs), which
   nothing downstream normalizes and no spec pinned. Ruled out during planning with citations:
   hierarchical/recursive derivation, the plan-step strategy, exchange-level reordering, and
   retiring `Context::Compact`.

17. **✅ Landed — planned 2026-07-28, panel-reviewed** —
   `planning/specs/chunk-chat-ux-and-ui-fixes.md`, grounded by
   `planning/chat-ux-research-2026-07.md`: the chat-window UX chunk, plus the four defects a live
   `lain up --nvim` run against the ollama arm surfaced. The defects: `lain://journal` can never
   fill (tool output rides the TTY channel, the editor's channel sits behind the tee, nothing
   bridges them); `lain up --nvim`'s `:LainStart` guard no-ops **silently** when the shipped plugin
   is not on the runtimepath; `Approval::Queue#admit` emits nothing, so no surface — HUD, editor,
   or bell — can report a blocked approval; and a zero-byte session file (the designed-in artifact
   of `Journal.open` preceding the header write) **breaks bare `--resume`** and makes `lain watch`
   poll forever. The UX: a starship-compatible prompt formatter in `ext/lain` (the grammar is
   1,712 bytes, four productions — starship itself is unlinkable, `mod modules` is private), the
   six metrics a prompt needs (**none** published today — context occupancy's ratio is computed
   inside `Need::ApproachingWindow#fired?` and discarded as a boolean), a `Theme` of named style
   tokens over the nine literal Pastel calls, a command render API so `/status` can be more than a
   String wrapped in cyan, Reline vi-mode + multiline, `C-g`→Neovim compose returning on `:wq`,
   and `/`+`@` completion over a `nucleo-matcher` binding — Reline's own completion being
   prefix-only and hard-coded. Ruled out during research with citations: shelling out to starship
   (four traps, and no config layering), `skim` as a library (installs a global allocator from its
   library crate), a full firenvim-style UI embed (~600–1000 lines, and UI-attaching to the user's
   nvim collapses their editor to the smallest client), and a ticking TTY status line (revisits the
   2026-07-11 tmux-primary ruling; the seam is left, the behaviour is not built).

18. **✅ Landed — planned 2026-07-28, panel-reviewed** —
   `planning/specs/chunk-vsock-exec-transport.md`, grounded by
   `references/firecracker-microvm-isolation.md` and two executed spikes: the **vsock-native exec
   transport**. `lain-daemon` learns to listen on `AF_VSOCK`, and `Core::Client` learns to take an
   injected transport, so the exec boundary can cross a hypervisor without a protocol change.
   Deliberately **backend-agnostic**: the guest-side listener is identical for Firecracker,
   libkrun, QEMU/KVM, and Cloud Hypervisor, so the chunk commits to no hypervisor and defers the
   libkrun-vs-Firecracker decision. Two spikes already de-risked the central claim — an unmodified
   `Core::Client` runs the boundary through a faked Firecracker `CONNECT`/`OK` handshake (6/6) and
   over real `AF_VSOCK` via `vsock_loopback`, which **autoloads unprivileged** so the whole chunk
   runs on hardware with no `/dev/kvm` (this desktop's SVM is off in BIOS). Static musl `lain-daemon`
   is 1.2 MB stripped, ~2.5% of Firecracker's rootfs budget. Panel review reversed three first-draft
   decisions: the "every transport's `#stop` must EOF the wire" contract clause was an accident of
   statement ordering in `Client#stop` promoted to an obligation — the client now collapses its own
   read side instead; `Client#pid` is deleted rather than widened to nil (its only readers are two
   specs that `Process.kill`); and the Rust generalization is larger than claimed, since
   `serve_connection` and both `Sink`/`Stream` aliases are hard-typed to `UnixStream` and the orphan
   rule forbids the off-the-shelf `tokio_util::net::Listener`. Ruled out during planning: a
   Firecracker-specific transport (six proven lines, but no consumer until a hypervisor is chosen,
   and the research favours libkrun for its virtio-fs and TSI) — `Child` *spawning* and
   `Transport::Vsock` *attaching* already exercise the contract in both shapes.
   **✅ Landed 2026-07-28** (`048f935`, `c338bf3`, `1c8734e`, `0e07a5f`, `8fa9058`, `f844d6c`). The
   same `Tools::Bash`-vs-`Tools::CoreExec` differential that pins the Unix path now passes across
   the vsock boundary, and `--tag vsock` is 19 examples that **skip rather than fail** where the
   kernel or the binary is missing. **The plan's premise was wrong in one respect and it changed
   the work:** the two spikes it rests on do not exist — no commit, no branch, no dangling object,
   no stash — so their results survive only as prose in
   `references/firecracker-microvm-isolation.md` §6, and T6 was re-rated from medium to high risk
   as the chunk's *only* end-to-end proof rather than a wiring exercise. Four grounding facts were
   re-measured and corrected in flight: `VMADDR_PORT_ANY` is `0xFFFFFFFF`, **not 0** (port 0 and
   everything under 1024 raise `EACCES`); `connect(2)` to a dead vsock port **succeeds** 4 runs in
   5 on `vsock_loopback`, so nothing detects "nothing is listening" at connect time and
   `ECONNREFUSED` never fires; `CID_HOST` and `CID_LOCAL` are indistinguishable against a live
   listener; and the kernel **reuses** a just-freed ephemeral port. The panel's most valuable
   catches were all of one kind — green tests not testing their subject: the daemon's readiness
   file **outlived the daemon that wrote it**, so a reused tracing path handed a reader a dead
   daemon's port (undetectable, because connect succeeds); the port write was not atomic, and every
   prefix of a 10-digit port parses cleanly, so a torn read yields a *wrong port* rather than an
   error; and T6's first draft had six of seven examples that would have passed identically over a
   Unix socket.
   **Note, 2026-09-12:** the differential named above was true as landed and cannot be re-run as
   written. `Tools::CoreExec` was deleted as unreachable — nothing in `lib/` or `exe/` ever
   constructed it — and the daemon arm of the differential went with it, along with the `:vsock`
   block that was its only end-to-end host. The bash arm survives, and so does everything the
   vsock work actually proved: `spec/lain/core/transport/vsock_spec.rb` still drives real `exec`
   RPCs against a real daemon over AF_VSOCK, and `spec/lain/core/grep_parity_spec.rb` still pins a
   parity claim over the Unix socket. What no example covers any more is `Exec::Core` — the Ruby
   backend — or a `Tool::Result` rendering over vsock. The removed code is in `git log`.
   **Note, 2026-10-17:** the vsock tier is deleted too: `spec/lain/core/transport/vsock_spec.rb`,
   `spec/support/vsock_daemon.rb` and the `:vsock` tag, with `Exec::Core`, `Core::Child` and
   `spec/lain/core/grep_parity_spec.rb` (named above) and the daemon's `exec` and `grep` RPCs. What
   pins the wire now is `Core::Client` over `Transport::Mock`, plus 1 `:core` example that drives the
   real old core binary through handshake, `ping` and a refused `exec`.

19. **✅ Landed — planned 2026-07-28, panel-reviewed** —
   `planning/specs/chunk-bench-arms-subcommand.md`: a **live door for the arm comparison**. Split
   out of chunk 18 during panel review — zero shared files, zero dependency edges, and unlike the
   transport work it spends real API money and carries a human-gated manual pass.
   `Bench::CLI#arm_report`
   has been fully implemented and spec-tested since the orchestration chunk but is reachable from no
   Thor subcommand, so the arm comparison can only be run by specs. Narrows (does **not** close)
   ROADMAP Deviation 8: the chat half was closed by the 2026-07-26 `--isolation` follow-up, and
   `Bench::CLI#arm_sweep_report` remains a second doorless report. Grounding corrected a claim the
   first draft made and acted on — `lib/` *does* construct a spawn seam
   (`bench/arm_sweep/recordings.rb:80`), and `ArmTasks` + `ArmSweep` supply the tasks, graders, and
   arms the entry point assembles. The sharp edge the plan exists to avoid: `--isolation` must carry
   **no Thor `default:`** — copying `chat`'s declaration would make `options[:isolation]` never nil
   and silently collapse the unset-vs-`"none"` distinction `#arm_isolation` documents and
   `spec/lain/bench/cli_spec.rb:223` pins.
   **✅ Landed 2026-07-28** (`ea9b0eb`, `30ff8de`, `16fc6be`). `lain bench arms FIXTURE` exists,
   declares that it spends real API money, and refuses an unknown backend naming the advertised
   set before any arm runs. **Deviation 8 is narrowed, not closed** — `#arm_sweep_report` is still
   doorless. Three things the panel caught that the specs had not: the orchestrator-worker arm was
   **structurally inert** — built without a `decompose:`, so the default line-splitter met the
   fixture's folded YAML scalars and every task decomposed to exactly one subtask, meaning the four
   `category: parallel` tasks could not test the hypothesis they exist for, and the report rendered
   a clean null result (orchestrator tokens were byte-identical to the control at a flat `100.0`;
   after the fix, `mean 212.5 / max 300`). The per-task grader dispatched by **matching prompt
   text**, and `ArmTasks` enforces unique ids but not unique prompts, so two tasks sharing a prompt
   both graded against the first one's gold and scored a false `1.000` — now refused loudly, though
   the underlying seam (`Arm::Driver` takes `tasks: Array<String>` and discards identity) wants a
   real per-task identifier. And the lease journal was first written to **stderr**, violating
   `journal.rb:23`'s "NEVER stderr" and interleaving Thor's own error output into the NDJSON — now
   an explicit `--journal PATH` through `Journal.open`, which is what makes the manual pass's
   "confirm the lease telemetry" step meaningful at all.

20. **✅ Landed — planned 2026-07-29, panel-reviewed** —
   `planning/specs/chunk-review-correctness-cost.md`: **chunk A of the simplification-review
   fixes** (`planning/reviews/2026-07-29-simplification-review.md`). The shipped defects (split-
   chunk streaming crash, `gsub` backreference interpolation reachable from model input, PlanSweep
   silently dropping `system:`, `lain up` re-execing every pane on the forbidden ruby-4.0.5,
   `AstGrep.dump`'s measured 75 MB-from-10 KB quadratic blowup), the verified performance fixes
   (`Scribe#catch_up` O(n²)-per-session, one-walk-one-dump on the Derived render path, Slots/
   Catalog load-once-render-once, `Toolset#to_schema`), the Rust safety/idiom work that is also a
   wiring prerequisite (recursion bounds, mutex-vs-Ruby discipline, the `NO_COLOR`-via-feature
   trim, one `read_text` encoding policy), a `Tools::Grep` `lain-daemon` RPC, and the record-keeping
   card (T39) that writes the epic-tier entry, the Rust parity gap (`planning/rust-parity-gap.md`,
   deleted 2026-10-20 and kept in item 23), and the unwired-seam triage item. Memoization is
   constrained by ruling: restructure over cache, stated key-space/bound/consistency, "not worth it"
   is an allowed verdict (T19). The Rust dag/canonical/event bindings stay **unwired** — wiring is
   the follow-up chunk this plan's T39 files.

21. **✅ Landed — planned 2026-07-29, panel-reviewed** —
   `planning/specs/chunk-review-missing-objects.md`: **chunk B, runs after chunk A lands** (its
   grounding line numbers assume A's diffs). The missing value objects behind the long parameter
   lists (`Agent` accepting its already-extracted collaborators instead of six pass-through
   ingredients, `Agent::Instrumentation`, the six-member `Spawn::Seam`, the injected
   `Arm::Instrument` — constrained by `arm.rb`'s own "a base that grows every child's knobs stops
   being a seam"), the duplication extractions (provider family error/usage/response modules, the
   three byte-identical session resolvers, `RunClock::MONOTONIC` as the one monotonic default —
   monotonic only, there is no single wall clock), the `telemetry.rb` index split, `Compare::Run`
   widened to a `metrics:` hash collapsing five hand-rolled sweep folds, and the audited
   low-value-test deletions plus the two coverage gaps (`Core::Child`, `Repl::ApprovalSurfaces`).

22. **Built (2026-07-28) — the epic tier, ahead of its own approval gate.** Twelve commits, all
   on 2026-07-28, earliest `3053e49` and latest `3d16d55`
   (`git log --oneline 3053e49^..3d16d55 -- lib/lain/epic.rb lib/lain/epic lib/lain/cli/epic.rb
   lib/lain/cli/epic_queue.rb lib/lain/approval` — the plain `3053e49..3d16d55` range is 41
   commits and excludes `3053e49` itself, so it is not the thing to cite). They landed a
   content-addressed issue graph and the sign-off machinery over it: `Epic::Issue` (an issue value
   that cannot be addressed until it parses, carrying the
   unit's `STORED_STATUSES` and grammar), `Epic::Graph` (blocking / related / discovered-from
   edges and the queries that schedule them), `Epic::Stage`, `Epic::Document` (the markdown an
   author edits, and the digest it must preserve), `Epic::Records`, `Epic::Progress` (runtime
   truth is the journal, folded over the document), `Epic::Home` (where an epic's artifacts live
   and what may name them); plus `Approval::Gate` with `Gate::Policy` and `Gate::Adjudicator`
   (fail-closed over any artifact digest, and a deferred gate that tries to answer itself before
   parking), `Approval::SignoffQueue`, and the CLI doors `lain epic status|queue|approve|deny`
   (`exe/lain:89-100`). Measured: `lib/lain/epic.rb` + `lib/lain/epic/` 1,837 lines,
   `cli/epic.rb` 441, `cli/epic_queue.rb` 353, the sign-off half of `approval/` 1,347 — **3,978
   lines, 6.6% of `lib/`**.
   **It waits on a review that has not happened.** Its grounding doc,
   `planning/epic-orchestration.md:3`, still reads "Status: **draft — awaiting Joel's review**
   (gate 1 of the very flow it describes)", and its own next step is "`/critique`, then
   `/create-plan` for the first chunk" — neither of which ran. The open decisions that review
   owes a ruling on are recorded there: the bench-native altitude axis, deferred gates,
   default-outside artifacts, and not over-fitting work's PR process. A quarter of what shipped
   is also unwired — `Approval::Gate` + `Gate::Policy` + `Gate::Adjudicator` (+ `Evidence`,
   `Outcome`) is 1,051 lines whose only non-comment references in `lib/`+`exe/` are its own
   files, so the epic CLI does not call it either (see item 24). Until this entry has a ruling
   behind it, no single-implementation seam in the repo can be defended as "committed
   direction", which is why the record comes first
   (`planning/reviews/2026-07-29-simplification-review.md` §1.2).
   **Update 2026-09-11: the "unwired" and "awaiting review" above are historical.** The 2026-07-30
   critique ran, and item 26 wired the gate — built by `lain epic submit` and `lain epic land`, and
   rebuilt from the journal. `planning/epic-orchestration.md` was refreshed on 2026-09-11 with the
   rulings (the decomposition-altitude sweep stays the goal; `Gherkin::Approval` converges into
   `Approval::Gate`; `adjudicated` is wired into `lain epic submit` rather than refused there;
   Linear is out) and the remaining work, sized.

23. **✅ Closed 2026-10-20 — the Rust `Timeline`/`Store` parity gap, and the wiring decision.**
   `planning/specs/algebra-and-flip.md` (T27 to T41) named the seam, `Dag::Factory`, flipped it to
   `Lain::Ext`, and deleted the Ruby `Event`, `Store` and `Timeline` (`a62537ca`) once their answers
   were frozen as a conformance corpus; `1bf87940` retired the last Ruby oracle. The grounding doc,
   `planning/rust-parity-gap.md`, was deleted with this entry's close, and its measurements are
   kept here. As written on 2026-07-29, line numbers as of `cc76ea4`. What already agreed then,
   verified against the built `.so`: the same `(role, content)` gave a byte-identical
   `head_digest` from both Timelines, and both an event and an `Ext::Turn` were
   `Ractor.shareable?`.

   `lib/lain.rb:77` requires the compiled extension **unconditionally**,
   so the question was never "is the extension present" — it is *which implementation a caller
   gets*, which makes this a design decision rather than an optionality problem. The gap is
   wider than "not wired": `Ext::Store#put` is monomorphic (`ext/lain/src/lib.rs:1007` takes
   `&Turn`; verified, `store.put("x")` raised `TypeError`) while the production `Store` holds six
   other duck-typed kinds; `Ext::Timeline#commit`
   accepts no `causal_parents:` (`lib.rs:1150-1155`, hard-coded `Vec::new()` at `:1169`) while
   four `lib/` sites pass one and a fifth splats it in; the Ext store carries an event's payload
   inline where Ruby stores two objects per turn (verified live: one commit onto an empty
   timeline left `size == 2` in Ruby and `size == 1` in Ext), which the same shared-prefix spec
   pins at 8 (`spec/lain/timeline_spec.rb:150`) and 4 (`spec/lain/rust/timeline_spec.rb:77`); and
   `Ext::Timeline#ancestors` returns an Array with no block form, so `Ledger`'s
   `timeline.ancestors { … }` (`ledger.rb:117`) would silently accumulate nothing (verified: a
   one-turn Ext timeline left the accumulator empty). Ruby's
   `causal_meets`, `dominator_meet`, and `correlation` have no Ext counterpart at all (reversed
   since: the Ruby `causal_meets` and `dominator_meet` were deleted 2026-09-14 and exist only as
   `Ext::Timeline` methods and `Lain::Ext::Dag::*` orders). **Ruled
   this chunk (item 20): the dag/canonical/event bindings stay unwired.** Timeline construction
   is scattered across **16 sites in 12 files** with no factory to swap (12 `Timeline.empty`, 11 of
   them passing `store:`, to 4 `Timeline.new(head_digest:, store:)`), so a wiring decision has
   to name a seam before it can name an implementation. On 2026-10-19 the plan's grounding
   recounted 23 `Timeline` sites in 19 files and 18 `Store.new`.

   How each gap closed: `causal_parents:` and the block-form `#ancestors` had landed by
   2026-09-12 (the block form is now lazy, one node per yield); the `correlation` reader landed
   with T29 (`1c35cbf3`), the 3 other event kinds with T30 (`39a564ac`), and polymorphic store puts
   with T31 (`56cff2b5`; 2 maps, events and members, with edges checked against events only). The benchmarks behind the flip
   are in the plan's Spike findings and Execution log; the user's gate was that the chat-path
   render on Ext is not slower than Ruby's (render after 1 commit at 10k turns: Ruby 39.6 ms,
   Ext 36.2 ms on a quiet box, 2026-10-20). The deleted doc's Ruby-only rows (the
   `causal_parents:` ArgumentError, the `Monitor` and `Mutex` lock row, the validated edges and the
   per-site line table) are recoverable from `cc76ea4`.

24. **Triage — the 30 unwired seams (the review's count; ~4,300 lines with zero production
   callers).** Inventory and per-unit line counts:
   `planning/reviews/2026-07-29-simplification-review.md` §1.1 — **re-measure before acting on
   the total**: its `compaction/prepared.rb` row says 230 where `wc -l` says 167, so the 4,353
   figure has at least one bad summand and the per-unit numbers are what to trust after a
   `wc -l`. **Confirm
   each is still needed before wiring or deleting** — this is a review item, not a build item,
   and the answer per unit is a door, a deletion, or a dated reason to keep it dark. The two
   shapes it splits into: **doors for roadmapped seams** — the sweeps are the clearest case, with
   `Bench::CLI#arm_sweep_report` (`bench/cli.rb:66`) fully implemented and reachable from no Thor
   subcommand (item 19 narrowed Deviation 8 and left this half open), and `Bench::DeciderSweep`
   (422 lines, which this file calls "the headline experiment" at § M5, above) having no
   `Bench::CLI` method at all, so it does not run without throwaway Ruby. The tool-disclosure arms
   were deleted on 2026-12-25, as chunk 13 had ruled. And **deletion candidates where a ruling
   already went the other way** — chunk 13 ruled the tool-disclosure arms out during planning and
   the machinery shipped anyway, and `Compaction::Prepared` (**167** lines by `wc -l`; the review's
   §1.1 table says 230, which does not reproduce) was built to pair with
   `Context::Compact` and was orphaned by chunk 16's migration to the derived chain; the specs
   and git history are the record either way. Also owed: a lint spec that fails a `lib/` class
   with zero `lib/`+`exe/` references and no explicit marker, so the inventory cannot silently
   regrow — `planning/specs/chunk-derived-context-timeline.md:171`'s F7 catalogue tracked nine of
   these and the count roughly doubled since.

25. **In progress — planned 2026-07-29, panel-reviewed** —
   `planning/specs/chunk-tool-algebra-lenses-partition.md`: the tool-use algebra chunk, from
   `planning/tool-use-algebra.md`. Four streams: the law suites the tool layer relies on but
   never proves (the exchange law behind `parallel_safe?`, posture equivalence over allowed
   calls, Toolset value equality + attenuation laws with the no-join security reading); the
   block lenses (`Response::ToolUse`, `Tool::ResultBlock` — the Env/MessageEnvelope `.wrap`
   pattern, ruled over a Hash subclass after a spike showed `Canonical.normalize` erases
   subclasses and raises on `Data`); `Lain::IntervalPartition` extracted from
   `Compaction::Strategy::Base` **plus the refinement meet and `Strategy::Composed`**
   (un-deferring derived-context follow-up 3 — Joel: building it proves the extraction); and
   the algebra registry's own follow-ups 0/0b/11 (Middleware monoid declaration, verb latch,
   `Registry#seal`) — all three since deleted with the registry and `Middleware`'s `>>`
   (2026-09-14). **Sequenced strictly after chunk 21's review-fixes chunk B lands** — its
   T21/T23/T32 touch the same files; re-verify all anchors against post-B main.

26. **✅ Landed, 26 of 27 (T20 deferred by ruling) — planned 2026-07-30, panel-reviewed** —
   `planning/specs/chunk-epic-wiring-intake-landing.md`: wire the landed epic domain and
   close the loop item 22 left open. Three streams, 25 cards: gate wiring (Submission
   artifacts answering the gate duck, per-stage policy from `[epics.gates]`, transition
   writers the Progress fold has been waiting for, registry rebuilt from the journal,
   `Policy::Adjudicated` so deferred gates spike before parking); review intake (ownership
   baton — `Epic::Review` promise-per-generation, shadow-copy diff as journaled events,
   `:LainReviewDone`, extmark annotations landing as `annotation` records); external state
   (Forge intent/outcome records with a Salvage-shaped reconcile, anchor-only handback,
   `Forge::Gh` executor pair, branch promotion, serial landing resumable after a crash,
   `lain epic land [--resume]`). Rulings recorded: extmark side-channel over in-text
   markers; serial landing first, stack cascade deferred to its own chunk (GitHub docs
   confirm every merge-button method rewrites SHAs); repo-mode gitignore stays as-is.
   Panel: ruby roster plus the standing algebra seats (Kmett, Milewski, Wadler, Elliott,
   Matsakis), APPROVE-WITH-FIXES applied. Refreshes `planning/epic-orchestration.md` (T12)
   against the 2026-07-30 critique (`.critique-epic-orchestration.md`).
   **26 of 27 cards landed as of 2026-08-02** (T26, the prose review baseline, was split out
   of T23 during execution; T27 was added when T23's "registration line" turned out to be a
   card). **T20 is deferred by ruling** — nothing constructs a chat actor or holds a
   `WorkerHandoff`, so there is nothing to hand back yet. **T23 landed as `c803437`**:
   `Tools::RequestReview`, the reader that finally makes `annotation` records non-write-only,
   via a journal decorator between `Review` and the journal rather than by widening
   `Token#resolve`. Its panel found a wedge worth naming — a raise between `Review#open` and
   the settle left the baton held *and journaled*, so a restarted lain refused every write to
   that epic with no user-reachable escape. The release line ruled on is **whether the human
   has been told**; before that the baton comes back, from `await` onward the human genuinely
   holds the file. Two second-order findings came out of the same seam and generalize past
   this card: `Async::Stop` descends from `Exception`, so `rescue StandardError` around an
   awaiting fiber has a hole in it, and an `ensure` that raises *replaces* what it was
   cleaning up after. **T27 wires the tool into a chat** — `wiring.rb` had zero `Epic::`
   references, so registering it forced the unanswered question of where a chat's epic slug
   comes from.
   **The 2026-07-30 resume was reviewed and repaired on 2026-08-02.** Thirteen cards had
   landed in five commits with no commit bodies, written without isolation, TDD, or a panel;
   three panels returned REQUEST-CHANGES on all of it. What they found is recorded in the
   plan doc, and the headline items are worth carrying here because each is a *class* of
   defect this bench should be able to name: a spec that called `Thor.start` inside an
   example **silently truncated the whole suite** for five commits (1160 examples, 0
   failures, nonzero exit, where 7728 was the truth — the count is the tell, never the
   failure list); `Forge::Landing` **discarded the promotion's verdict** and would merge a
   branch standing at a stranger's commit as the issue's approved work; the annotation seam
   and `:LainReviewDone` had **never once worked** while carrying green specs on both sides
   of them; `Supervisor#stop` **lost a crashed worker's commits**; and two `Metrics/*`
   suppressions stood where CLAUDE.md forbids them outright. T24 was rebuilt from its card
   by a TDD sub-agent (`Plan`/`Step`/`Evidence`, nine mutations red); the rest took targeted
   fix passes. The five commits were then rewritten as one commit per card with real bodies
   — `backup/codex-range-pre-rewrite` and `backup/pre-history-rewrite` keep the originals.

27. **Landed 2026-08-03** (17 commits, `9fbae30`..`a83477d`; planned 2026-07-30, panel-reviewed) —
   every card panel-reviewed, 11 of 17 needing a fix round. Suite **9452 examples, 0 failures**
   (from 8972); `cargo test` 277, clippy clean, `pre-commit --all-files` green; no `Metrics/*`
   limit loosened, and eleven objects were extracted rather than a cop widened. The tools block
   moved for `ask_human` **only** — `TodoWrite` migrated off its hand-written schema without
   shifting a byte. What the plan did not anticipate: subagent questions needed a second gate
   (`Permits`) taught about them, an `:inherit` child shares its parent's chain root so the
   asker's NAME had to ride the record, and the editor gesture needed a generation stamp because
   keying it on a rendering's height aliases under a burst. Seven manual passes remain owed. The
   original plan follows.

   **Planned (2026-07-30, panel-reviewed)** —
   `planning/specs/chunk-question-sets-and-the-answer-document.md`: `ask_human` becomes a
   **question set** — one tool call carrying several questions, each a markdown body with a
   closed option list, answered as a folded markdown document the human edits in place (tick a
   checkbox, indented prose beneath an option for why, `:w` to submit). 17 cards. The document is
   the artifact and the surfaces are ways of opening it: a new `acwrite` `lain://question` buffer
   modelled on `lain://compose`, `<CR>` from the inbox to open a set, autoload-the-next on
   submit; the TTY always answers, in free text, and only its pointer text changes when an editor
   is attached. Widens `Tool::Input` with array and nested-object fields (migrating `TodoWrite`
   off its hand-written schema — two callers, and it closes the schema/validation drift that
   file's header claims not to have), and reverses one capability policy on purpose: subagents
   may now ask the human, which is what puts several sets in the inbox at once. Grounding found
   **five** defects where the draft listed three; the two it added are aliasing bugs on
   `@last_question` (the A event's causal parent, and the delivery commit's retired digest) —
   the second retires the wrong question, which presents as a haunted inbox rather than a stale
   digest. Rulings recorded: the parser is handed the set it parses, so a fenced diff or mermaid
   block is skipped by literal match rather than by a fence tracker (`Epic::Document` *refuses*
   fences and could not be copied here); the question buffer holds exactly one set, which makes
   `RequestBuffer`'s clobber defect unreachable rather than defended; `x` ticks on an option line
   and is vim's `x` everywhere else; submitting is never blocked and an unanswered question says
   so; no answer timeout, deregistration riding the supervisor lease. Panel: ruby roster,
   REQUEST-CHANGES → all seven blockers applied.

28. **Planned (2026-08-02) — how lain merges its own workers' work.**
   `planning/merge-conflict-handling.md`. Today `Worktree::Handback` merges one worker at a time
   (`handback.rb:486`) and `WorkerHandoff` spawns a `merge_resolver` per conflict. Both costs are
   paid N times, and the larger one is not the resolver — it is the full-suite gate against each
   merged tree. The founding ruling (Joel): **a worker's commits are never optional.** Work worth
   planning is worth merging, so deterministic first and tokens when deterministic will not do it;
   `Retain` is for the crash cases (OOM, the 4.0.5 cvar segfault, kernel panic, power loss), where
   the honest answer is to anchor and leave recoverable rather than discard.
   **Shape: partition, batch the resolver, verify once** — probe each worker ref with
   `git merge-tree --write-tree`, land the clean subset sequentially onto an integration ref
   (journaling each `Outcome`, so per-worker attribution survives one suite run), spawn ONE
   resolver over the aggregate conflict set, then gate on a single suite run. Sibling conflicts
   are *correlated* — N workers touching one manifest produce N instances of one conflict — so
   the aggregate is both cheaper and better-posed than N hunks in isolation. Explicitly **not**
   octopus: verified on git 2.43, it refuses wholesale on any conflict and merges nothing. A
   single N-parent commit carrying a resolved tree is still available via `git commit-tree` (also
   verified, 4 parents), at the cost of a combination nothing tested and lost bisect.
   **Ruling: merge tuning is lain's CLI flags, never ambient git config.** `-X patience` /
   `--diff-algorithm=histogram` (Myers misaligns list-shaped files and invents conflicts that are
   not semantic) and `--conflict=zdiff3` (markers carrying the merge BASE, so a resolver sees what
   each side changed rather than two final states) are passed by lain and journaled with the
   intent. Git config is machine state: it governs whoever is working in the checkout, says
   nothing about the lain loop, and would make lain's behaviour unreproducible on a machine
   nobody has configured.
   **`.gitattributes merge=union` is a knob `Lain::Friction` proposes, never applies.** M1's
   observer is for the lain USER and folds a session Journal with no model call; handback outcomes
   already name conflicted paths, so "which paths conflict repeatedly, across how many distinct
   workers, by ADDITION rather than by edits to shared lines" is answerable from existing records.
   It must propose with evidence because union is wrong for ordered files, and this repo holds the
   exemplar: `lib/lain.rb` is a topological load-order manifest, so union keeps both requires in
   the wrong ORDER and the symptom is a load-time `NameError` out of a merge git called clean.
   **The custom LLM merge driver is its own card** — `.gitattributes` routing a path to a driver
   git invokes only for files that actually conflict, scoped to one file with its base, composing
   with `rerere` and per-path `union`, and working for rebase and cherry-pick too. Its costs are
   real: an unbounded provider round trip inside `git merge` is the footgun `WorkerHandoff`
   already names when it refuses to spawn while unwinding, so it needs a deadline and a loud
   deterministic fallback; and a driver sees one file and no suite, so the suite gate stays the
   real verification.
   **Rulings 2026-09-11** (`planning/merge-conflict-handling.md` updated). Workers branch from the
   **working feature branch's tip, never `main`** — today `Isolation::Worktree` runs
   `worktree add --detach` with no commit, so a worker branches from whatever the parent checkout
   has checked out, which is `main` whenever a fleet starts there, and conflicts accumulate. A
   worker **brings itself current** — rebases onto the tip and settles its own conflicts with its
   own context — before handback, so integration is a fast-forward where possible and the batched
   resolver is the fallback, not the default. **Worktree GC**: a worker's anchor ref is reaped once
   its work is an ancestor of the working branch; everything belonging to a working branch is
   reaped once that branch is merged into `main`; retained leases expire after **7 days** by
   default (configurable); and the sweep runs **daily in the background** as an idempotent
   `lain worktrees gc`. None of this is built yet.

29. **Landed 2026-08-09** (24 commits, `d0b3cc4`..this one; planned 2026-08-07, panel-reviewed) —
   **the project root, and the secret boundary.**
   `planning/specs/chunk-project-root-and-secret-boundary.md`
   (requirements draft: `planning/project-root-and-secret-boundary.md`, now stamped at every
   position the grounding overrode). **Twenty-three cards, seven waves** — the plan was written
   with twenty-two and gained T23 mid-execution, which is the entry's real finding and is worth
   more than the feature. Suite **12272 examples, 0 failures, 14 pending** (from 11211).
   **Every part of the path boundary was built, specced and green, and none of it ran.**
   `Switchboard.for` never passed `sensitivity:`, so the constructor's `Sensitivity::Policy::Null`
   default stood: `gates?` answered **false for every path in every real chat**, nothing anywhere
   called `Sensitivity.new` or `Rules.from`, so the `[sensitivity]` config table was parsed by
   nobody, and `Middleware::WithholdSecretPaths` was not in the production tool stack at all —
   two independent reasons the guard was dark, either of which alone would have made the fix look
   done. Twenty-two cards' specs all passed because **each injected its own classifier while
   production injected the Null**: this bench's recurring "green tests that do not test their
   subject" pattern, appearing at chunk scale rather than card scale, and invisible to the suite
   by construction. T19's implementer found it and T19's panel confirmed it empirically; T23's
   acceptance criteria were therefore written against the *production construction path*, and
   `CLI::Wiring::BoardBuild` now owns it. Measured on a real board afterwards: `gates?` on a
   `.env` under the project root is **true**, `denial("~/.ssh/id_rsa")` is **`:protected`**, and
   the tool phase carries `[RefuseSecretWrites, RedactSecretReads, WithholdSecretPaths]` with the
   listing filter taken from the same classifier the gate reads — one object, so a gate that
   refuses a path and a listing that enumerates it is unrepresentable rather than untested. The
   feature itself: `Lain::Project` splits **root** from **cwd** (`Dir.pwd` was the default at ~40
   sites), `lain up <path>` is real, `$HOME` is refused as an *inferred* root while `lain up ~`
   stays explicit; `Lain::Sensitivity` classifies ordinary/gated/denied and a denied read is
   refused ahead of any approval; `Sensitivity::Regions` content-addresses credential-shaped
   regions so an unrelated edit does not re-prompt and a newly added secret always does;
   `Approval::SecretSurface` lets an opt-in local ollama triage parked reads beside the human.
   Rulings held: **tier-1 tools keep their doctrine** — no path check landed in `read_file` or
   `glob`, the gate sits on the effect and the filter on the result; **content cannot gate
   pre-read**, so paths gate at the handler and content masks at the middleware; the local oracle
   is an `Approval::Queue` **surface**, not a middleware oracle; a denied read is **loud**; and
   `[[approval.allow]]` is honoured only from a **consented** root. `Approval::Remembered`'s read
   side is unblocked; `Remembered::Persister` and `Approval::Risk` stay dead, as scoped. The typed
   egress tool remains **deferred**; Landlock confinement landed in `crates/lain-fence` instead of the old core binary crate.

30. **✅ Landed (survey B12 part two open) — planned 2026-08-07, panel-reviewed — `/survey`: reviewing a corpus, in two chunks.**
   `planning/specs/chunk-partition-strategy.md` (4 cards, 3 waves) then
   `planning/specs/chunk-survey-corpus.md` (14 cards, 6 waves), strictly in that order. A review
   of a **folder as it stands** — a LaTeX resume, a `docs/` folder read for prose quality, a
   subsystem — reusing everything below `Source`: hunk keys, marks, anchors, `Session`, every
   surface, the docent. Two spikes established the load-bearing facts. **The two ways in are
   byte-identical** — synthesizing diff bytes and handing down model values produce the same
   keys, digests and anchors over 14 real files — so the choice was architectural, not risk, and
   model values win because the byte route forces a permanent fake commit walk. **History
   rewriting already preserves every mark** (reorder, squash, split, reword: base same, digest
   same, marks kept), because the changeset is a *two-tree* diff and `Session.digest` excludes
   head; a **rebase discards all of them**, by two independent mechanisms — `BaseMismatch` on any
   base move, and separately a neighbour's edit inside the `-U3` window rewriting a content key
   with no conflict at all. `Review::Delta` was built for exactly that and **is not wired**.
   Chunk A is a pure refactor useful on its own (`lain review --scope by_directory`): the
   `commits`/`cumulative` axis becomes `Partition::Strategy`, and a fourth hardcoded scope list
   hides in `exe/lain:174`'s Thor enum, ahead of any registry. Chunk B adds the corpus source,
   markdown/code/paragraph chunking (tree-sitter-md is **already compiled in**; no Rust), lazy
   per-file chunking, and accretion — the survey grows as files are opened. Panel review reversed
   the first draft on three points: `Session.digest_parts` cannot be polymorphic (one `Changeset`
   class, so identity comes from the **source**), the port's reversed-diff law is a *two-witness*
   cross-check a corpus cannot satisfy and so is a diff-source law, and `Bounds#check_cumulative!`
   evaluates `Size.lines_in` **eagerly as a `guard!` argument** — so laziness needed its own card
   or it would have shipped decorative.

31. **Proposed (2026-08-18, not yet folded)** — `planning/hn-agent-landscape-2026-08.md`: the
   August field, reconciled. Three HN scans and seven comment-mined papers accumulated in
   `references/` over five weeks with **no `planning/` counterpart and no ROADMAP line** — the July
   fold-in practice stopped after July. That doc is the backlog it created: **52 numbered items
   reconciled against this plan — 6 already covered, 13 partial, 20 genuinely new** — and the
   pattern is that almost everything new is a **metric or a control, not a mechanism**. The seams
   are built; what the field surfaced is what to *measure* across them and what to *assert* about
   them. Tier 1: the **Verification** axis (three windows converging, plus `arXiv:2608.13122`'s
   harness-generated oracle — 162 kernels, 5.1×, 5 real defects); **decorrelation + diversity +
   merge fraction** for fan-out (Anthropic: 18 of 30 agents chose one branch name, so a fan-out of
   5 may buy ~1× the coverage); **does `diverge_at` recover a poisoned session** (ThoughtDAG
   published a better-specified version — 4 models × 540 conditions, subgraph removal repairing
   72/72 against source-only's 68/72); the **freeze list + confound set** (incl. provider-side
   safeguards routing, which makes "hold the model fixed" unguaranteeable and invisible in the
   response); and **fixture sealing** so grader tampering is an invalid run rather than a flattering
   score. The axis-table rows for the first two are folded in above; the rest is a ledger in that
   doc. **Three claims in the source scans were wrong and are corrected there:** the "excursion"
   spawn arm already ships as `SpawnPolicy`'s `inherit`, the compaction-loop guard already ships as
   `Scheduler#shrinks?`, and "compaction only appends" is **false for Lain by construction** — the
   assertable law is that compaction must not *narrow the continuation set*. A phantom citation to
   an "unmatched-effort rule" in `chunk-bench-science.md` (which contains no such rule) was
   corrected in three places.

32. **✅ Landed — planned 2026-08-18, panel-reviewed** —
   `planning/specs/chunk-cost-axis-and-compaction-arm.md`: the cost axis, and the compaction
   strategies it makes measurable. **Every cost number this bench has produced for an Opus model is
   3× too high** (`PriceBook::DEFAULTS` prices opus at 15/75; current list is 5/25), and **fourteen
   tools bound their output not at all** — `read_file` is a bare `File.read` whose result is then
   inlined verbatim into the eager summarizer's prompt, against `arXiv:2508.21433`'s measurement
   that observation tokens are **~84% of an average turn**. Twelve cards: refresh the price
   table and lint
   it against rot; give `read_file` a window and teach `edit_file` to say *why* it refuses a partial
   read; add `Tool::Bounds` with **two shapes on a stated boundary** (enumerations disclose in band
   like `grep` already does, whole artifacts refuse and name a narrower action); ship the first
   **content-selective** strategies — `elide-tools` and `summarize-conversation` over one shared
   predicate — which is what makes `elide | summarize` composable instead of an `Overlap`; and join
   the two halves of a cache-waste meter that have existed unconnected since CE-2. Everything lands
   reachable from `lain chat` or `lain friction`. **13 cards, 3 waves.**
   A survey of the roadmap and spec tree proposed five adjacent additions; a critique panel then cut
   four of them **on soundness, not on cost** — an `arm_sweep_report` door whose card contradicted
   the method's own two-path signature and offline docstring, a zero-caller lint that inverts item
   24's "review item, not a build item" ruling and would ship with ~12 exemptions, a
   `name→builder` map that would have handed `DerivationAudit` a **live** tier where its own doc
   requires `Oracle::Recorded` (`cli/compaction_strategy.rb:212` refuses exactly that), and
   deferred-wiring markers no commit could ever read. What survived: the arm report gains a **cost
   column and attribution** (a dollar figure on a report naming no model is the lie
   `price_book.rb:48-50` refuses), and a summarizer input bound **re-sited** onto
   `Oracle::RoutedSummarizer` — because `effect/handler/summarizing.rb:33-44` records that the size
   gate was moved *out* of the mount for a reason, and the first draft put it back. CE-6.3's `$/sec`
   term is deferred on **design order**: item 21 already owns collapsing the four metric registries
   (two incompatible shapes), and a computed total is the case those shapes cannot express.

33. **✅ Landed — planned 2026-08-18, panel-reviewed** —
   `planning/specs/chunk-qa-round5-causal-fold-and-surfaces.md`: discharge QA round 5 at the level of
   its causes. Three of its eight findings share one shape — **an edge, a surface or a unit the
   design treats as first-class and the implementation treats as second-class.** The session rebuild
   *validates* the causal edge without replaying it, so **any session that spawned can be neither
   forked nor resumed** while `lain sessions` reports it healthy (F23); the design's own
   `event-schema.md` says supervision/resume is "replay `render_parent` + `causal_parents` … one
   mechanism", and it is two passes in sequence. The desktop notifier's spec comment says it "raises
   the notification for EVERY approval" while `sweep` blocks up to 300s on the first, so only one of
   N is ever shown (F24). The Lua refusal rail is documented as message-area-width-bound and has no
   width-aware code at all, so a 225-character refusal pages **and blocks the nvim RPC** (F25). Plus
   `lain://approval` never primed, a byte proxy and provider-measured tokens both called "tokens" in
   one NDJSON stream — and already *combined*, priced per-token in `Scheduler#cost_saved` — one-line
   files advised to use `offset`/`limit`, a raw-float retry backoff, and `lain up` losing a dying
   pane's first line to tmux's banner. **12 cards, 2 waves.**
   The panel returned *request changes* on the first draft and found four BLOCKERs, all fixed:
   T4's premise misquoted its own source (`Pending#decide` is **fiber**-safe, not thread-safe, so the
   verdict must cross back to the reactor fiber); T11's probe was exact in one size branch and a
   **false positive in the other**, empirically falsified against the real tool; T8's
   "cannot be combined" type collides with `scheduler.rb:290-302`, which already combines them, so
   the pricing question is now an open decision the card must stop at; and the plan had ordered a
   spec **deleted** that should keep passing — `chain_fold_spec.rb:86-113`'s fixture is turn records
   only, so it is a legitimate dangling case despite its prose. Also cut: a new `Fold` class, as
   speculative generality over a fixpoint `Loader` can reach in place. The orchestration-DAG surface
   was scoped **out** deliberately (T13 records the gap and corrects `ROADMAP.md:635`, which calls
   `lain://timeline` "the DAG" while it renders a linear first-parent chain).


34. **✅ Landed — planned 2026-08-21, panel-reviewed** —
   `planning/specs/chunk-qa-round8-cancellation-and-environment.md`: discharge QA round 8. **Six of
   its findings share one shape — the system knows a fact and never says it.** A cancelled tool call
   leaves a `tool_use` with no result, which permanently refuses every later compaction and makes the
   session unforkable *and* unresumable (F46); a compaction that has stopped increments a
   `consecutive` streak whose stated purpose is to say so and which **nothing in `lib/` reads**
   (F47); a provider with no prompt cache is reported as `saving $0.000000` two lines under
   `4 prefix rewrites detected`, both true and neither saying which question it answered (F49); a
   model emitting its tool call as prose decodes as `end_turn` and lands on the **healthy** arm
   (MODEL-2); and an approval parked for a human renders nowhere once a sibling surface answered the
   first one, because `ApprovalPolicy#watch` blocks in a terminal read with no way to abandon it
   (F40). A green suite of **14,926 examples** sees none of them.
   Alongside: `Grader::TestHarness` already scrubs lain's own bundler environment out of a child,
   with a class doc naming the hazard — and `Tools::Bash`, the tool the model actually uses, never
   got it, so every Ruby subprocess in the user's project resolves against **lain's** Gemfile (F45).
   That becomes **`Lain::Exec`**, a name for a question the code already answers twice without
   naming it: `Local` (in-process shellout), `Core` (the existing old core binary arm) and a new bare-bones
   `Docker`. Deliberately **not** under `Isolation`, which answers how a *worker* gets a *workspace*
   and which `exe/lain:843-845` records as "inert in chat today". **14 cards, 3 waves.**
   The panel returned *request-changes* with four BLOCKERs, all fixed, and three were premises the
   code contradicted rather than sizing problems: the first draft's refusal named `/rewind` as its
   remedy, which needs a **live REPL** and so can never be reached from a door that refuses before
   one exists; the "five duplicated git scrubs" were two documented decisions to stay separate plus a
   constant that **spawns nothing at all** (cut); a retry affordance was scoped to two files and
   needed the whole dispatch chain (deferred); and the malformed-call detector was made to hinge on
   an **undecidable** distinction only because of an unreachable rendering AC (dropped). The panel
   also found the plan asserting two `pending_tool_use?` copies were byte-equivalent when the
   difference — a nil guard — is load-bearing at `heads[heads.length]`. **F46's cause as filed was
   wrong and is corrected by T14**: the iteration ceiling is checked at `agent.rb:401` *before*
   `call_model` and cannot interleave into the dispatch window; the journal's five `run_interrupted`
   records follow 25/25/25/25/**12** turns, and the one that stranded the call came after 12. The
   repair therefore lands **at load** (`Resume`), which is trigger-agnostic and covers SIGKILL and
   OOM that no in-process handler sees.

35. **✅ Landed — planned 2026-08-23, panel-reviewed** —
   `planning/specs/chunk-qa-round9-where-the-record-lives.md`: discharge QA round 9. **Most of its
   findings are one shape — a fact written somewhere it does not belong, or under a name that is not
   its own.** Machine state that changes every turn is written into the user's source tree with no
   ignore path, so every session dirties a git repo (F50); the compaction record names its trigger,
   its cache state, its bytes and its dollars and never the **strategy that ran**, which is the one
   axis `--compact-strategy` exists to vary and the bench exists to compare (F51); a refusal about a
   survey reasons about "a branch" (F56); a receipt for one note says "their markers" (F53); an
   approval's key-hint line wears fold-fill characters because the padding fix landed on its blank
   neighbour and not on it (F52).
   **F57 is not that shape and leads the chunk.** `Exec::Docker` hardcodes
   `--user "#{uid}:#{gid}"` — correct for docker, and **exactly inverted for rootless podman**, where
   the host user is already container root. On a `podman-docker` host the backend mounts the project
   and can then neither read nor write it, measured both ways on one bind mount. It is also the first
   round-9 finding to leave the suite **red**: two `:seam` specs that passed only because they were
   *skipped* for want of a client. **13 cards, 3 waves.**
   **The panel overturned four of the plan's own premises**, each verified against the tree: the
   container client cannot be identified in `CLI::ExecBackend` (`#on_path?` returns a Boolean and
   discards the path, its `filesystem:` duck answers two messages, and `resolve` runs twice per
   launch), so resolution moved inside `Exec::Docker`, lazily, where a subprocess is already being
   spawned; threading the operator's `--compact-strategy` string through `CLI::Backend` is
   **forbidden by the cops** — measured at `ClassLength [111/110]` and `MethodLength [11/10]`, both
   at cap today, with CLAUDE.md forbidding either `Max` being raised, so the word rides inside the
   value `SpanSummarizer` already returns; a seam AC needing an image "not present locally" is
   unreachable because the gate's own message is *"a :seam spec must not pull it"*; and
   `plugin/nvim`'s half of F50 was **already written and already cross-pinned**
   (`init.lua:68` computes the same `sha256(cwd)[0,12]`), leaving POSIX `sh` — where reproducing it
   would add `realpath` and a sha256 binary to the one renderer designed to degrade with nothing
   installed — as the only real risk, and settled at plan level by telling the renderer its path.

36. **✅ Landed — planned 2026-08-23, panel-reviewed** —
   `planning/specs/chunk-qa-round10-one-gate-one-record.md`: discharge QA round 10, **delete
   `--yolo`**, and absorb the unlanded remainder of item 35. **The headline is that lain's
   protected-path argv check already exists and has never run.** `Escalation::Triage#literal`
   classifies every word of a parsed `bash` argv and denies with *"the command's argv names a path
   no approval may lift"*, and it is dead because `Switchboard#build_ladder` builds the ladder with
   no `triage:`, so the rung falls back to `AnyPath` — which answers `:ordinary` for everything, as
   its own comment admits ("Inert until wired"). That is **F63 (HIGH)**: `cat ~/.ssh/id_rsa` reaches
   the human as an *ordinary* approval and under an approve-all policy simply runs, which is how a
   round-10 probe read a private key. The fix is wiring, not invention. `--yolo` itself goes: read in
   exactly one place, doing two things `/mode auto` already does, and taking two now-unreachable
   branches with it — while the nil-queue family it shares with `--non-interactive` is renamed, not
   removed. The rest are refusals that mislead: a record that cannot say *why* a run stopped (F59), a
   retry line with no line ending (F58), a `read_file` that kills the ask instead of refusing a file
   (F62), and four CLI messages naming the wrong command, the wrong noun, or an empty store that is
   not empty (F60, F61, F64, F65, F66). **23 cards, 3 waves.** The panel returned four blockers, all
   verified against the tree: a wave-1 card that could not green its own suite, a card whose stated
   predicate contradicted its own acceptance criterion (and exposed a second unreported defect — a
   good UTF-8 file already dies under `LC_ALL=C`), a wave-1 card with a wave-2 criterion, and a
   **silently dropped round-9 card** that would have left `collapse_strategy` shipped and never
   written.

37. **Landed 2026-08-24** (24 commits, `c46c1a6c`..this one; planned 2026-08-24, panel-reviewed) —
   `planning/specs/chunk-ollama-cloud-arm.md`: **a second ollama arm, so the provider axis has a cut
   that changes only hosted-ness.** `https://ollama.com` serves the same native `/api/chat` lain
   already speaks, so `Provider::Ollama` gained a `Deployment` (`Local` / `Cloud`) rather than a
   second provider class — encoder, decoder and wire format stay byte-identical, and
   `--provider ollama-cloud` is the whole operator surface. What the arm cost is everything that
   stops being true when the server stops being ours: a Bearer the transport must carry and the
   redaction guards must never let escape, an https refusal, an admission width locality cannot
   infer (`LAIN_OLLAMA_CLOUD_CONCURRENCY`), a published context-window table instead of the 8,192
   guess, a response WAL so a crash does not lose a metered round trip, and a refusal to quote a
   dollar figure this arm does not have. **The chunk then measured the three facts it had refused to
   assume** (`references/ollama/cloud.md`, live paid subscription, 2026-08-24), and the answers
   overturned two planning assumptions: `/api/show` answers on `ollama.com` but reports the GGUF
   **trained maximum**, which caught the shipped `CLOUD_WINDOWS` table over-claiming on three rows —
   one by **3.8x** — all since corrected against measured trained maxima; and a 429 carries five
   **concurrency-shaped** headers (`x-ratelimit-max-concurrent: 4`, `x-ratelimit-queue-limit: 15`)
   with **no reset header at all**, rather than the 1/3/10 concurrency the pricing page advertised.
   **The finding most likely to mislead a bench reader is that `temperature 0` does not reproduce
   here** — three distinct completions from three warm same-seed runs, cause unestablished — so the
   cloud arm is not a reproducible bench arm, and the Provider / model row above says so. 15 cards,
   5 waves. **The transferable result is not the arm**: every card but one needed a fix round, and
   the recurring defect was always one shape — *a guarantee stated in prose and enforced by nothing*.
   Six of seven were caught by **mutation**, not by reading; the table is in the plan's Execution
   log. A second shape the panel found is worse, because mutation cannot catch it: *a spec that runs
   a different code path than its name claims* — three examples named "non-streaming" ran the
   streaming path, leaving one acceptance criterion with zero real coverage while 296 of 297 examples
   stayed green.

38. **✅ Landed — planned 2026-08-26, panel-reviewed** —
   `planning/specs/chunk-shell-term-approval.md`: **the pipeline algebra proper**, which
   `chunk-modes-approval-undo.md` deferred as "a separate feature chunk" and nobody wrote. **The
   headline is that lain's term arm has never bought what it exists to buy.** A command
   `Shell::Verdict` fully understands already runs as reconstructed argv with no shell anywhere —
   and still asks a human every time, because `Triage::Command` can only deny or abstain (its
   terminal constant is literally `NOT_SAFE`) and the one rung that *can* auto-approve matches on
   the model's raw string. So `Shell::Pipeline` is live in production, contrary to this chunk's own
   first assumption, while the deterministic-approval win sits uncollected. The chunk builds one
   frozen `Shell::Verdict` from a new config exclusion table and injects it at both seams that
   construct one today — at once the deny path (never reachable before: `capability_set` defaults
   to `AnyProgram` and nothing in `lib/` ever passed another), the end of a double parse, and the
   supply of an authoritative term to a rule that approves fully-safe pipelines with no human and
   no LLM. Alongside: every exec backend learns `#takes_term?` so `--exec docker` stops erroring on
   ordinary pipelines, both `sh -c` descriptions stop promising a shell the term arm never starts,
   the arm is journalled so `/mode auto` is no longer blind, and `lib/lain/shell/` gets the
   manual-QA scenario it has never had. **10 cards, 5 waves.** The oil question was researched and
   closed — **do not mandate YSH**: 225 `.ysh` files on GitHub against 26.4M `.sh`, no Linguist
   entry so The Stack v2's `go-enry` drops them, and a syntax constraint stated to a model holds
   about two-thirds of the time and fails *silently into bash*. **The panel returned five blockers,
   one a reproduced privilege escalation**: `Triage` downgrades a denied path named as a **bare
   word** from deny to abstain (`cat .netrc` abstains, `cat ./.netrc` denies — the model picks the
   spelling), safe today only because "the call still reaches a human anyway", which is exactly the
   premise an auto-approving rung destroys. It also caught the approval allowlist being drawn from
   `STDIN_SAFE`, a list answering a different question (`gzip`, `sort`, `xz` are on it and all
   destroy when handed argv); a widened `Data` whose `#with` would have accepted a forged term; a
   card wiring a tool nothing in `lib/` constructs; and a truncation constraint that does not
   exist. Cards went 13 → 10, waves 6 → 5. The plan carries a **Defense in depth** table naming
   which rung each axis stands on and the next one, on the standing principle that a stated limit
   describes where the implementation is rather than where it should stop — and it names a
   recurring defect shape this chunk is the **third** instance of: a safety mechanism that exists,
   is specced, and has never been wired (`Triage`'s `AnyPath`, `Shell::Verdict`'s `capability_set`,
   and `Tools::WebFetch`'s host allowlist, which is nil in production so cloud metadata and
   localhost are reachable today).

---

39. **In progress (T14 unlanded; manual passes owed) — planned 2026-08-27, panel-reviewed** —
    `planning/specs/chunk-qa-round14-escalation-and-isolation.md`: the QA round-14 discharge. Two
    session-killers and three smaller defects, plus the subagent isolation the `--isolation` flag has
    always promised and never delivered. **F79**: a spawn that parks a human question leaves a
    `causal_parents` edge no record carries, so `--fork` and `--resume` both refuse — reproduced on two
    independent sessions against a control that forks at exit 0. **F80**: a chat's subagents always ran
    in the host cwd and ENV, because `Subagent::Seam` carries no isolation member at all; the fix wires
    one and leases the one-shot child synchronously, which also reaches the DB-name and compose-service
    decorators the backend stack already composes. **F73** (a second cockpit deadlocks its nvim on a
    swap modal) reproduces from round 13 and is fixed at the scratch buffer. The readers/writers
    isolation strategy was cut to its own chunk on a panel finding that the toolset cannot answer
    "may this child write" — `Tool` deliberately carries no such axis. 12 cards, 4 waves.


---

40. **✅ Landed, manual pass owed — planned 2026-08-28, panel-reviewed** —
    `planning/specs/chunk-qa-round15-what-nothing-retires.md`: the QA round-15 discharge. Two of the
    round's three defects are one shape — a digest enters a standing set and nothing ever takes it
    out — and the third is that shape one remove further, a fact computed and told to nobody.
    **F81**: every answered *subagent* question leaves a permanently stale `lain://inbox` row and an
    `inbox_count` that never returns to 0. The filed mechanism ("the relay writes two records") is
    **wrong** and the plan corrects it: only the outermost relay hop is addressed to the human, so
    exactly one row is listed; the residue is on the retire side, where `ToolRunner` commits the
    answering turn citing that hop while `Scribe#child_turn` deliberately keeps a spawned chain's
    turns off the tee — a collision between two designs that are each correct alone, in which the
    only turn that *can* retire the question is the one that rule excludes. **F82**: one oversized
    tool result pins occupancy at ~100% with an empty compactable head, so `approaching_window`
    fires every turn with no action possible and nothing says so; the fix records it and says it
    down the diagnostics sink `CompactionMount` already reserves. **F83**: `fleet` counts finished
    subagents forever, taken by the human's ruling as the **W3 lifecycle design** rather than a
    ported predicate — a one-shot completion and an actor farewell speak different vocabularies, and
    naming it once is what lets two readers agree. The panel returned **three blockers, all
    verified**: the lifecycle object was placed under `lib/lain/tools/`, which `status_feed.rb:163-167`
    forbids the feed from reaching into and which `lain.rb`'s load order inverts — it would not have
    raised, it would simply have shipped; `StatusFeed` measures **115 lines against a 125 cap** with
    two cards queued to grow it, so the missing object (`StatusFeed::Fleet`, on `StatusFeed::Inbox`'s
    exemplar) became a card of its own; and the plan rejected routing the existing
    `Telemetry::ChildTurn` by quoting a reason this chunk itself declares to be the defect, when the
    real reason is bandwidth — those records are 47% of a journal with one trivial spawn and 88% with
    eight. Also carries the bench's own repairs: two driver scripts that resolve a pane by
    `grep -w ruby | head -1`, an RPC helper whose reads concatenate, a scenario contradiction on how
    many windows a survey's review tab has, a truncated-stream recipe that contradicts a shipped spec
    (and is why round 15's F78 re-check read zero records), and **two overlapping shell scenarios the
    merge left behind**, each declaring the same coverage gap as newly discovered. 18 cards, 3 waves.

---

41. **✅ Landed 2026-08-30, manual passes owed — planned 2026-08-28, panel-reviewed** —
    `planning/specs/chunk-qa-round16-identity-and-what-a-tool-may-return.md`: the QA round-16
    discharge, and the chunk's spine is **identity**. Two spawns of one arm from one head are
    byte-identical `:spawn` events, so they share a digest — and a digest *is* an actor's address.
    Round 15's fleet retirement turned that from an undercount into something worse: one farewell
    retires the shared entry while the surviving twin is still running, so the HUD reads `fleet 0`
    with a live child. Taken now rather than deferred a third time, on the human's ruling that
    **sibling-to-sibling agent communication is where this is heading** and an address that cannot
    distinguish two live children stops being a display bug the moment one agent addresses another
    by it. **F84** — `lain chat --windows` has never once opened a surviving window — was root-caused
    by measurement rather than inference: the round's own findings blamed an Async spawner, and the
    real cause is exit status **127**, because `FleetWindows` is the only tmux window-opener in the
    tree composing a bare `lain watch` with no `cwd:` and no `Up.pane_command` environment, while
    `tmux new-window` exits 0 as soon as the server accepts, so nothing could tell "accepted" from
    "survived". **F85** — the bench driver cannot see a `lain chat` that is not its pane's foreground
    process, so its ambiguity refusal gives false confidence; grounding also turned up a second bug
    the round-15 chunk's own escape hatch introduced. The other half is **what a tool may hand
    back**: `subagent`, `run_skill` and `ask_human` return arbitrary content with no ceiling, which
    is F82's mechanism, and the human ruled against refusal for all three — a human gets their
    message back with the option to send anyway, a subagent is asked to summarize its own overflow
    from a context that already holds it. The panel returned **three blockers, all verified**: a
    friction signal for over-verbose skills could not have worked, because `RunSkill` has no durable
    journal and the `journal:` tools receive is an in-memory render bus — proved by `shell_arm`
    appearing in zero real session journals — so it is cut with the wiring it would need named; the
    `worker_id` identity design collided with another wave-1 card and needed four files no card
    listed, so the ordinal design is decided in the plan instead; and the determinism AC could not
    reject the very design its own grounding rejected, because a nonce written into a body replays
    byte-identically — the real constraint is cross-run reproducibility, not replay. 12 cards,
    3 waves. An answer whose summary is still over the ceiling is written whole to
    `$XDG_STATE_HOME/lain/answers/<project>/` and handed back as a pointer (2026-10-31).

42. **✅ Landed 2026-08-02, recorded late (2026-09-11)** — `planning/specs/chunk-modes-approval-undo.md`:
   interaction modes, approval triage, and workspace undo. 22 of 23 cards landed on 2026-08-02, but
   the plan's status line still read "draft", so the chunk never got an entry here — item 38 names
   it only as the chunk that deferred the pipeline algebra. Landed: `Mode::Posture` / `LayerSet` /
   `Mode`, `/mode` with a journalled switch, the HUD, gated children, the shell parse → verdict →
   term path, the rule chain, remembered approvals (read side), the escalation ladder, and posture
   as a `Compare` axis. **What did not:** `/undo` (T14) — nothing on the chat path can read a
   snapshot back — which strands the working `ShadowGit` scope (T13); the prompt's mode indicator
   (T7) landed unwired; and two release gates are open — a posture flip leaves the session record
   declaring the old toolset, so `Grader::ToolSteering` grades against tools the agent was never
   shown, and `auto`'s reversibility argument has nothing behind it. The third gate (a
   pass-through ladder) was closed by items 36 and 38. The remainder is **proposed as
   `planning/specs/chunk-undo-reachability.md`** (requirements draft; about five cards and a
   one-line wiring fix), pending one decision: whether the owed scribe wiring yields an in-process
   readable snapshot log or only a durable record.

43. **Proposed (re-scoped 2026-09-11)** — `planning/specs/spec-naming-guard.md`: a **harness
   feature**, not a rule for this repo. When lain does TDD in someone else's project it should know
   that project's test layout — level roots (unit / seam / integration), each mirroring the source
   tree — and hold new tests to it mechanically, so a slow file cannot be split into siblings to
   game a parallel packer and a seam cannot hide in the fast loop by forgetting a tag. The layout is
   declared per project and mapped per language as data, and tests generated from Gherkin must land
   where the guard accepts them. Open: where lain enforces it (a tool-phase write refusal shaped
   like `RefuseSecretWrites`, a gate, or at land), detection versus declaration, and mixed-level
   files. lain's own `spec/` stays governed by `CLAUDE.md`; the five drifted specs found in this
   repo are a separate, optional fix in `planning/notes/lain-spec-mirror-drift.md`.

44. **Scope change (2026-09-11).** Linear is out of scope and is dropped from the epic plan. The
   Bedrock arm stays in the tree but is **untested going forward** — no further live rounds, and it
   is a prerequisite for nothing (`planning/specs/bedrock-provider.md`). macOS is kept in mind where
   portability is cheap, but there is no test environment, so macOS work is unverified and is not a
   prerequisite either.

45. **Planned (2026-09-11, panel-reviewed)** — `planning/specs/chunk-implement-epic.md`: the epic loop
   closed, in one chunk. It folds together items 42 (undo reachability), 43 (the test-layout harness
   feature) and 28's 2026-09-11 rulings (working-branch bases, worker self-rebase, worktree GC), plus
   the remainder of `epic-orchestration.md` §3.12 (the driver, the status buffer, and the altitude arms
   without the coverage grader). The outcome: `/implement-epic` works an epic's approved issues to one
   PR. Each issue runs as an `issue_orchestrator` actor executing lain's own `execute-plan` skill, in a
   worktree cut from `epic/<slug>`. It rebases itself before handing back, lands serially through one
   queue, and the fleet and issue graph show live in `lain://status`.
   - **Size:** 18 deliberately large cards in 8 waves.
   - **Panel verdict: REQUEST-CHANGES, with every finding applied.**
     - Traced from `exe/lain`, the issue actor was never cut from the epic branch; it is now a dedicated
       epic Supervisor.
     - Retiring an actor merged its work before the implementation gate; retirement now anchors, and
       the queue is the only merge.
     - Two wave-1 cards shared `signoff_queue.rb`.
   - **Before executing:** commit the 2026-09-11 docs pass, which the plan's grounding cites.
   - **✅ Landed 2026-09-11.** All 18 cards. The follow-ups it left are item 46.

46. **Follow-ups from the epic-loop chunk (2026-09-11).** Each one is a ruling made during
   execution, recorded here so a later chunk can pick it up rather than rediscover it. None blocks
   anything that shipped.
   - **`lain bench altitude` is the one deferred command.** The arms, the lease grader and
     `Bench::CLI#altitude_report` landed as library objects, spec'd and ready; nothing runs them
     from a command line. The design is smaller than first feared: `EpicDriver::Seams` is a public
     `Data` with a public `#driver`, and `ToolsetBuild` and `EpicMount.for` already assemble
     headlessly in three specs, so the work is a `Conductor::Null`, `grading:` threaded through
     `Seams#driver`, and a bench-side builder that differs per epic entry only by its gate policy.
     **`Wiring` is not touched and needs no new public seam.** The manual altitude integration
     check is deferred with it.
   - **Record a file's pre-image before its first write under `write_set`.** Until then, undoing
     that first write refuses by name — the one case `/undo` cannot restore.
   - **`/undo` plans with one `git cat-file` per changed blob:** 45 s on a 2,005-path turn, with
     the REPL blocked throughout. Use `cat-file --batch`, or compare blob ids computed in Ruby.
   - **The shadow store grows without bound and every session's first prime is cold** (3.86 s on
     60k files), because each session carries its own index file. It needs its own `gc`, and
     pruning of dead session index files.
   - **`StatusView` takes 141 ms to refresh over 60k records.** Skip the re-fold when the session
     files have not changed.
   - **Coordinating `/undo` across two chats on one project.** Chat A can write between chat B's
     prime and settle, so B's `/undo` may delete A's file. Documented limit today; the undo reply
     lists every deletion.
   - ~~**`Run#refused_before_merging?` lists refusal classes by hand**, so a refusal class added
     later would wrongly advise `--resume`.~~ **Closed by item 48.** A refusal declares itself:
     `Lain::RefusedBeforeActing` is a marker module the refusal classes include, and
     `refused_before_merging?` is an `is_a?` against it, so a new refusal class carries its own
     answer rather than waiting to be added to a list.
   - **An unjournaled merge has no adoption path.** A merge whose handback record never reached
     the journal refuses both `land` and `--resume`, with no command to adopt it — it needs a way
     out, e.g. `lain epic land --adopt`.
   - **An issue whose work spans several source files** has nowhere to say so: a plan declares one
     `Subject:` line, and generated tests mirror that single file.
   - **Unreachable anchors under `refs/lain/worker/*` are kept indefinitely**, the reaper's own
     included. Expiring them waits for a later ruling: a lost worker commit costs more than the
     refs do.

47. **Planned (2026-09-14, panel-reviewed)** — `planning/specs/chunk-qa-round17-the-record-the-human-the-window.md`:
   the QA round-17 discharge (`planning/qa-findings-round17-2026-09-14.md`, F88–F130), taken as one
   chunk on the human's ruling and cut by file ownership rather than theme. Grounding found six
   missing owners rather than forty-odd bugs, and each card restores one. **Bytes:** nothing checks
   a tool result's encoding before commit, so a `bash` `✅` tears the ask and strands an unanswered
   `tool_use`. `Tool::ResultBlock.of` becomes the one text boundary, and any tear now answers its
   call. **The record:** five collaborators journal onto the display channel, so `shell_arm`,
   leases and handbacks never reach the file. That was round 16's deferred Open decision 5, and it
   is taken now. Lineage readers walk a `meta.spawned_from` shape production never wrote, so
   `lain consolidate` finds nothing in any chat. **The human:** four stdin readers race for one
   terminal. The human ruled **nvim-first**: a cockpit answers in `lain://inbox`/`lain://approval`,
   and a plain chat keeps inline prompts behind a typeahead discard. **The window:** nothing
   measures a request before send, so ollama silently truncated the system prompt and tools away.
   Compaction re-decides each render and un-compacts when its signal clears. It becomes a
   **sticky cut** held as Source policy state, with the Timeline still lossless and the replacement
   spanning the compacted range. **Policy:** automatic shell approval gains a project-root
   predicate and the gated credential table widens, and all four mode layers get consumers.
   **Epic, undo, review:** fail-closed sign-off folds, one advance rule, and write-time undo
   pre-images (item 46's follow-up). `/critique` over a held review goes Docent-style over the
   changeset's objects, verified by a manual `/critique` of lain on itself. 29 cards, 6 waves.

48. **✅ Landed 2026-09-20 — planned (2026-09-15, panel-reviewed)** — `planning/specs/chunk-qa-round18-fix-at-the-owner.md`:
   the QA round-18 discharge (`planning/qa-findings-round18-2026-09-15.md`, with the research pass in
   `planning/qa-round18-research/`), taken as one chunk that fixes each finding at its owner and deletes
   what the owner makes redundant. There are no production users, so nothing is aliased.
   - **The record.** A `tool_use` turn reaches the session file before its tools run. Stopped asks carry
     a typed reason. Failed and stopped children leave a record.
   - **One backend.** A RunProfile is recorded in the header and used by `/fork`, `--resume`, bench,
     epic and the journal passes.
   - **The window.**
     - Static per-tool ceilings, and readable-text `web_fetch`.
     - A read counts only while it is on the chain, and seen windows add up.
     - Readings are tagged with their head.
     - Held cuts re-collapse, and a handoff state document is the fallback when no cut can make room.
   - **The human.**
     - One input rail, with a tmux input pane **under** the chat transcript — the cockpit is three
       panes now, and a `--no-nvim` window is still a transcript over an input pane.
     - Every approval surface is conversation-scoped.
     - `/stop` stops the running ask, and the fleet shows as a tree in `lain://status`.
   - **Authority.**
     - Modes become scope (`checkout`/`plan`, where plan confines work to a spike worktree) × approval
       (`ask`/`auto`, keeping the triage and rule denies); `manual` and `accept_edits` are deleted.
     - Automatic approval checks content before and after the call.
     - A leased child is judged against its own worktree.
     - Config patterns can be anchored to the project root.
   - **Project memory.** One store, kept strictly apart from compaction.
   - **Also:** positive-evidence epic stages, keep-or-delete on epic re-runs, the reviewed head as a
     changeset's NEW side, closable review rounds, bounded `bash` capture, and docker timeouts that end
     their container.
   - **Size:** 48 cards in 8 waves.
   - **Panel verdict: REQUEST-CHANGES, with every blocker applied** (socket naming, the profile's real
     write path, the docent/judge split, the project-memory view, and waves recomputed over spec files).
   - **✅ Landed 2026-09-20.** All 48 cards. It discharges round 18 and closes item 46's
     refusal-class follow-up. Round 19 is scheduled as a **full** round over every scenario, since
     this chunk moved the input surface, the modes and memory together.

49. **Planned (2026-09-21, panel-reviewed)** — `planning/specs/qa-round-19-fixes.md`: the QA
   round-19 discharge (`planning/qa-findings-round19-2026-09-21.md`), scoped to every HIGH, MED-HIGH
   and MEDIUM reachable from a `/` command, `lain up` or configuration. No production users, so
   nothing is aliased and the fixes go at the owner.
   - **The wire.** The ollama arm puts a generation cap on the wire at last — `max_tokens` has been
     journaled and never sent, so `--max_tokens`/`$LAIN_MAX_TOKENS` did nothing on the default
     provider while the two flags declared beside it worked. A cross-arm law pins that every arm
     sends it.
   - **The loop.** A prose tool call stops being a silent write-off: a new `StopReason::MALFORMED`
     fails the turn by name instead of landing on the healthy arm and handing the raw envelope back
     as a child's answer. `KNOWN` becomes the wire vocabulary and `ALL` the machine's.
   - **The gate.** An in-root symlink under an ordinary name no longer auto-approves — the rule
     classifies what a word *resolves to*, at the caller, leaving the classifier's no-syscall
     contract intact.
   - **The root.** `lain chat --root` governs what `.lain/` governs; every `Backend.new` states its
     root, and the guard widens to call sites that drop the keyword. Session *storage* keying is
     explicitly not in scope.
   - **The human.** `InputRail` becomes `Frontend::Intake` and takes history with it, so a credential
     typed at `you>` stops being written verbatim after the user is told nothing was; `/stop` reaches
     a running fleet; `/undo` stops being wedged by a plan-scope write, and an undo addresses the
     root its snapshot recorded rather than the slot's current one; a cockpit that loses both panes
     says it has no keyboard; the input pane repaints its HUD after a resize.
   - **The record.** Damaged `message` and turn records refuse as `Corrupt` rather than escaping as a
     raw `KeyError`; the session header records the compaction arm and `bench variance` refuses to
     compare across arms; a compaction says why it held no summaries; `lain consolidate` stops
     reporting success over a pass that stored nothing.
   - **Size:** 15 cards in 3 waves. Critical path T1 → T2 → T18.
   - **Panel verdict: RE-PLAN (scoped), with every blocker applied.** The review caught a card that
     would have shipped green over a dormant feature — `Response#initialize` normalizes an unknown
     stop reason to `:unknown`, so the new one would have been discarded while its own ACs passed —
     plus a journaling AC with no production writer, three undeclared `Backend.new` call sites, a
     fabricated dependency, and a rename card that manufactured the collisions it was serialized to
     avoid.
   - Deliberately deferred, each with its reason recorded: `bench arms`' ceiling abort,
     a consumer for `Telemetry::TruncatedStream`, and scoping the session write-set across a rebind.

50. **Done (2026-09-30)**: `planning/specs/qa-round-20-fixes.md`, the QA round-20 discharge
   (`planning/qa-findings-round20-2026-09-29.md`) over every finding rated LOW-MED or higher, plus
   `.lain/config.toml` replaced by a trust-gated `.lain/config.rb` (H-3). 39 cards, panel-reviewed.

51. **Done (2026-10-06)**: `planning/specs/qa-round-21-fixes.md`, the QA round-21 discharge
   (`planning/qa-findings-round21-2026-10-04.md`) over every finding rated LOW-MED or higher, code
   fixes only. 36 cards, panel-reviewed; the manual QA pass the plan names is still owed.

52. **Done (2026-10-06)**: `planning/specs/qa-round-22-fixes.md`, the QA round-22 discharge
   (`planning/qa-findings-round22-2026-10-06.md`) over every finding rated LOW-MED or higher, plus the
   forks' scenario corrections. 26 of 28 cards landed, panel-reviewed; the handoff fit check and its
   stall-line wording were deferred by ruling. The manual QA pass the plan names is still owed.

53. **Landed (2026-10-07)**: `planning/specs/config-middleware.md`, user middleware declared in
   `config.rb` for the model, tool, turn, repl and http areas, from both
   `$XDG_CONFIG_HOME/lain/config.rb` (trusted with `lain trust --user`) and `.lain/config.rb`. Closes
   round 20's Open decisions 1 and 2 and the "User-injectable middleware (TODO 44)" line. 13 cards,
   all panel-reviewed, in `7f47b802`..`88bd8680`, with a race fix in `de3320ac` that the suite
   surfaced on the way. The manual QA pass (`/manual-qa config-middleware`) is still owed.

54. **Done (2026-10-08), manual QA owed**: `planning/specs/greenfield-trial-fixes.md`, every
   finding from the first greenfield trial (`/research-epic` on an empty project over ollama-cloud):
   search that honors ignore files, stays bounded and runs off the reactor; epic skills that use
   agent tools in place of Ruby internals; `lain epic finish --local`; subagent ceilings and partial
   handbacks; secret-detector false positives and related directories; approval deadlines and deny
   reasons; cloud windows and width; and the cockpit under a real nvim config. 42 cards, with a new
   `greenfield-epic` manual QA scenario.
55. **Done (2026-10-09)**: `planning/specs/qa-round-23-fixes.md`, the QA round-23 discharge
   (`planning/qa-findings-round23-2026-10-09.md`) over every finding rated MEDIUM or higher: grep and
   ast_search mask secrets, the secret-name rule and the survey root, the oracle and child read scope,
   the live HUD, lapses, `[y/N]`, newline keys, nvim write refusals, `--max-tokens`, compaction that
   measures what it can claim, and 3 epic-gate fixes. 26 cards, panel-reviewed; F-8 stays deferred.
   All 26 landed, `7b528bfa..90e6d2ed`. Follow-ups: approval layering (`/mode auto` escalating an unsure
   call, the secret oracle as first triage; `planning/approval-layering-research-2026-10.md`), a child's
   grep through a link out of the project, and a link repointed before the oracle claims a pending.
56. **Done (2026-10-15)**: `planning/specs/cockpit-trial-2-fixes.md`, the second frugirl trial on
   ollama-cloud, which never wrote `research.md`: an ollama stall limit that waits out a whole tool
   call, notes typed mid-run that join the agent's next request through a live Mailbox, a near-ceiling
   wrap-up note for children, prompts, answers and written files echoed in the transcript, an
   answered question buffer that closes, `lain://epic/<slug>/<doc>` and `lain epic show`, a pasted
   paragraph with no paste markers, a child's walk of a related directory itself, and text beside
   tool results that the ollama encoder no longer drops. 17 cards.
   All 17 landed, `320745d0..5a266f34`. A note is taken only while a model call or a tool runs, and
   folds into exactly 1 request. Follow-ups: a resumed chat's files-written paths (Replay builds its
   Session with no root), a leased child's paths named without its worktree, the Shift+Enter reset
   flake family (3 recorded), 2 sources for "an ask is running" in the note path, and the frugirl rerun.
57. **Done (2026-10-15)**: `planning/specs/research-agents-and-approval.md`, the third frugirl
   trial's findings: an environment block in every system prompt, child role tools named to the
   parent, the account and sudo files always refused, approval values `ask`/`auto`/`bypass` with a
   judge-first `auto` on by default (tier 0 class check, 30s bound, unsure parks or refuses headless),
   Shift+Tab to cycle `ask` and `auto` (rebindable), a per-requester memory of human denies, `&&`
   sequences and `/dev/null` redirects understood without a shell, read-only probes approved, and
   researchers with gated `bash` and writes in a kept scratch directory or spike worktree. 21 cards.
   **Done (2026-10-15)**: all 21 cards landed; frugirl round 4 in the default `auto` is the user's
   manual check (`planning/specs/research-agents-and-approval.md`, Integration checks).
58. **Planned (2026-10-15)**: `planning/specs/qa-round-24-fixes.md`, the QA round-24 discharge
   (`planning/qa-findings-round24-2026-10-15.md`) over every finding rated MEDIUM or higher: a walk of `/`
   that ends, one reader for the paths a `bash` command names (used by the judge, the deny memory, Triage and
   lease confinement), each child told its own working directory and kept there on every route, approval roles
   that a project cannot rewrite, an oracle that cannot release a named shape, password shapes, a pinned
   exchange kept whole, short attestations, `shift: false` on ollama, the HUD's row-count redraw, a rebound
   approval key, `lain land wait` that knows a drainer, and the judge's decisions shown. 24 cards,
   panel-reviewed. The round's "not reached" sections stay round 25's coverage debts, by ruling.
   **Done (2026-10-16)**: all 24 cards landed, plus a 25th the run added (the input pane keeps an idle draft
   in raw mode while a child runs). Follow-ups: the judge path's open guardrail holes and a fail-closed default
   for unknown programs, a credential-printing command denylist, `Shell::Parse` kinds per stage, the terminal
   flake family (5 recorded), a project's `system.md` reaching approver prompts, and read roots for dev
   children. Round 25 re-drives each closed finding (`planning/specs/qa-round-24-fixes.md`, Integration checks).
59. **Done (2026-10-17)**: `planning/specs/bash-confinement.md`, the research's "plan now" items
   (`planning/binary-identity-research-2026-10.md`, untracked): the inherited env scrubbed of exported
   functions and loader injection, every `bash` stage resolved into a journalled `Shell::Executable` with
   ctime-based freshness, `ComposedTerm` ruling by the resolved class, its approvals run under bwrap, strace
   and a new Landlock helper (`crates/lain-fence`) behind a launcher a gVisor or microVM backend can replace,
   judge facts with a structured bar as an arm that starts off, an observe-only tripwire ledger, and the
   requester on every ladder record. Each step is a CLI arm recorded in the session header; the safe arms
   turn on by default last. 33 cards, panel-reviewed.

60. **Proposed (2026-10-16, not yet folded)**: `planning/hn-agent-landscape-2026-10.md`, the
   September and October HN scans reconciled. The 2026-09-22 scan's 24 items had no ROADMAP line;
   against the plan today they are 0 covered, 18 partial, 6 new, and 3 cite code that has since
   moved. The 2026-10-16 scan adds items 64 to 90. Two touch item 59 directly: its fence limits TCP
   by port, but with no network namespace DNS and UDP stay open, which is the channel OpenAI's agent
   escaped through this window; and its observe-only tripwire has no measured time from hit to stop
   (the incident's alert came at 12 minutes, the stop about 2.5 hours later). Four are fixes with
   known answers: `PriceBook` and `ContextWindow` are wrong for the Claude 5.5 family, a 5.5 wire
   pass (Opus 5.5 rejects the forced `tool_choice` structured output sends), `Agent::Budget` has no
   dollar ceiling and `Subagent` no width cap, and `Compare` prints no interval or cost per solved
   task. Research before planning: DNS and control-plane reach under confinement, a five-arm
   compaction sweep scored on the cache, provenance labels against the approval judge, and a spike
   on a local logprob judge.
61. **Done (2026-10-18)**: `planning/specs/qa-round-25-fixes.md`, the QA round-25 discharge
   (`planning/qa-findings-round25-2026-10-16.md`): bench arms held to their lease, a child environment chosen by
   allowlist with `bash` output always masked, crashed ollama sessions reassembled by the wire that wrote them, a
   parked call's reason on every approval surface, user binaries trusted only when they shadow nothing, compaction
   that hands off only when nothing is droppable, Ctrl-C that discards a draft without ending the cockpit, epic stage
   boundaries on every route, and the round's LOW to LOW-MED items with a fix in reach. Every card landed, T50 to T60 after item 59;
   the QA scenarios state the fixed behaviour and round 26 re-checks them.

62. **Planned (2026-10-17)**: `planning/specs/idle-compaction.md`, CAC-5 made usable on the chat path: the cut is
   committed while the human is away (cold or presumed cold past the TTL, a 2-minute floor for a provider with no
   TTL, judged once per head) so the next line renders through the held cut with no summarizer wait;
   `Compaction::Prepared` deleted, since a hold keyed on the exact head can never match after the prompt lands;
   `--compact-schedule idle|turn` as a bench arm with `idle` the default, recorded in the header and guarded by
   `bench variance`; 2 records, `compaction_prepared` and `compaction_applied`, and 3 Compare columns. 10 cards, panel-reviewed.
63. **Done (2026-10-18)**: `planning/specs/simplify-15-unreached-code.md`, the no-decision half of the
   2026-10-17 simplification survey: the unreached request/response half of the vendored HTTP provider
   deleted; the old core binary crate cut to its msgpack-RPC wire (`rpc.rs`, `main.rs`, `Core::Client`), with the
   `exec` and `grep` RPCs, the vsock listener, `Exec::Core` and `Core::Child` gone, by the ruling that the
   wire is the seed for the phone relay and the code-mode handle store; `Project::Dotfiles`, the spec-only
   landing desk, the Rust tracing scaffold and 3 spec-only names deleted; 1 session writer (the Scribe)
   and a `format` stamp on the header that the loader refuses when absent, after the human purges
   `~/.local/state/lain`; 8 runtime tolerances for pre-stamp records made hard. 17 cards, panel-reviewed.
64. **Done (2026-10-18, 15 cards, `14c883f9`)**: `planning/specs/container-facts-and-passed-masking.md`, the 2 UX points QA round 25 left
   for the human. Under `--exec docker` a bash program resolves from the image itself: an inspect per call names the image ID
   the run uses, 1 `docker export` per ID lists the image's `PATH` and is cached on disk, a mounted path resolves on the host,
   and an image path classes `system` because every call is a fresh `--rm` container, so a judge approval goes through under
   `--judge-facts facts`. A value a project passes with `env pass:` is masked in bash output wherever what the region detector
   finds in it recurs, and a name hinting at a connection string also masks its random-looking tokens. Refactors first: 1 exec
   backend and child environment per launch, the entropy test and the literal choice as named units. 15 cards, panel-reviewed.
   Follow-ups left open: an ADO.NET `Password=pw;Database=x` value is not masked when `pw` is printed alone; only pass-listed
   names are scanned, not `KEEP` names or lent values under other names; `Config` readers build their own `Paths` over `ENV`.
65. **Done (2026-10-19)**: `planning/specs/qa-round-26-fixes.md`, the QA round-26 discharge
   (`planning/qa-findings-round26-2026-10-18.md`): Ctrl-C over a typed line clears it in the pane and in a plain chat,
   a leased run with no human refuses a bash command it cannot read, bash output masked on the live display, failing
   tests never offered or accepted as an implementation, compound credential names refused and `memory_read` masked,
   `--no-compact` recorded and honoured on resume, an orphaned verify killed by the next suite-lock holder, every
   acting agent named with its role and skill, and `max_tokens` split into a per-model output ceiling and one reply
   reserve, which a per-round tool-result budget and a handoff that declines when it cannot help build on. 92 of 93
   cards landed, panel-reviewed; the opt-in stub arm was deferred to round 27 as a render-time mask, because a stub
   cut breaks the compaction floor and keep_last.

66. **Planned (2026-10-19, panel-reviewed)**: `planning/specs/algebra-and-flip.md`, the 4 streams the user ruled on after the
   round-26 review (memory `simplify-round26-rulings-2026-10-19.md`): the approval split re-cut from `simplify-12` T1 to T5
   around a `Sensitivity::Verdict` total order, one escalation record, authority as a field, an `Approval::Ladder` value with
   poisoning at the edge (the `RuleChain` bracketing defect is its first failing test), `Requester` as a value and one parse per
   bash effect; masks as a `Spans` monoid and a closure operator, the display mask moved into the boundary, one withheld-sources
   ledger; the bench folds held to their laws (one usage fold, compaction cost as an inductive value, `Recording#comparability`,
   one arm stamper, one model table, a `Room` value, `RoundBudget` laws, dedup as its own arm); `Budget::Ceilings` and `Spent`
   so a child never outranks its spawner, with child spend rolled up, width capped and `--max-cost`; `simplify-13` re-cut
   against HEAD plus the batch render crossing the benchmark showed was missing, ending with the Ruby `Timeline`, `Store` and
   `Event` deleted; and the round-26 copies replaced by their owners. 53 cards, no back-compat owed.

67. **Planned (2026-10-22, panel-reviewed)**: `planning/specs/qa-round-27-fixes.md`, the QA round-27 discharge
   (`planning/qa-findings-round27-2026-10-21.md`) and a profiled lean-up of the suite: a default launch survives its
   first compaction cut, a reader bench arm prices its gated calls, a leased run refuses a program it wrote, memory
   writes refuse the credential shapes the read side masks, salvage keeps the prompt, todos follow `/rewind`, the epic
   driver reads the newest decision and gc keeps unlanded anchors; rulings: a role's iteration ceiling is its own and
   checkout scope escalates an outside write. The suite half rests on test-prof, stackprof, a GC hook and rbspy: child
   boots (bootsnap in `exe/lain`), Reline's unanswered cursor query and fixed windows, plus `bin/suite-profile`. 45 cards.
68. **Planned (2026-10-23)**: `planning/specs/october-adoption.md`, 88 cards, adopts this item's findings. Source: `planning/hn-agent-landscape-2026-10-23.md`, the seventh HN scan
   (items 91 to 112), the MemPalace and smolagents submodule deltas, and a re-check of every earlier HN item against
   the tree. Since item 60: the dollar, width and depth ceilings, the delegation law, masked bash output and most Pi
   items landed; items 60 and 87 went stale. Still open, and sharpened by the new scan: item 64's 5.5 price rows
   (`bin/lint-price-freshness` starts failing commits on 2026-11-16), `Compare`'s missing interval, the header's
   missing harness digest and served model, and an uncalibrated 0-to-1 judge scale. New: a measured attack on
   compaction summaries (a forged approval survives 87% to 100% where a harness flattens the transcript), and Lain
   sends its summary back as `user` with no spec planting one; effort and tool-list changes as cache-break causes the
   meter cannot name; and MemPalace's own benchmark puts AAAK 12 points under raw text, against line 501's plan to
   adopt it as `Manifest`.
69. **Planned (2026-10-27)**: `planning/specs/simplify-16-october-patterns.md`, 47 cards in 3 waves, fixes the 10 repeated
   shapes `planning/simplification-impact-research-2026-10.md` measured across item 68's 107 commits: gate facts read
   from the Policy by every Landing caller, profile lists derived from members, 67 telemetry records on `settle!` under a
   golden line each, 1 digest helper; then bench scaffolding, arm predicates, the Null rule and `Backend#attach`; then
   graders, the small helpers and verified deletions. No gem or crate.
70. **Planned (2026-10-28)**: `planning/specs/ux-first-dogfood.md`, 69 cards in 5 groups: the QA round 28 discharge
   (`planning/qa-findings-round28-2026-10-28.md`: a sourced memory item resumes, a string-arm allow grants the parsed
   programs, a release reaches the egress guard, lockfiles read without a prompt, a crash is journaled as one), then the
   dogfood loop from `planning/ux-first-research-2026-10.md` (a config tree and `bin/verify` for this repo, conventions
   slots, thicker `create-plan` and `execute-plan`, `handoff`, `implement` and `research` skills, `send_message`, the
   `TODOS.md` drain through a lease and `lain land`, the macOS build gate), then `lain://tree` with labels, `lain://todos`,
   `lain export`, `/share` and a terminal plus morning-feed notifier, then TTY markdown, a working indicator, tool-call
   lines, a `theme` table and the macOS runtime, then the older-session fallbacks deleted. Rulings in the plan's Intent. Status carries the direction as U1 (T32 to T46), U2 (T47 to T54) and U3 (T55 to T62).
71. **Planned (2026-10-29, panel-reviewed)**: `planning/specs/algebra-applications-and-cleanup.md`, 41 cards in 3 streams,
   applies item 66's laws to what item 70 wrote by hand and takes the 2026-10-29 review's reuse and simplification
   findings: every journal record read back typed through 1 reader with session format 4, `Journal::Projection` held to
   an incremental-fold law so resume, export, the sessions listing, the review queue and `lain watch` fold a file once,
   `Sensitivity::Roots` as the confined policy's join, `Landing.walk` as the 1 symlink walk behind the seal and the
   resolver, the request digest as the prefix chain's last state (spiked: 6 to 7 times cheaper per chat turn; the
   Merkle shape measured slower and is rejected), 7 round trips held; then 1 escaper, 1 PATH search, `ProcessGroup`
   and `AtomicFile` in the chores, `Checkout.of` at 55 sites, and the small cleanups. No compatibility owed, sessions
   included (user ruling 2026-10-29).
72. **Planned (2026-10-31, panel-reviewed)**: `planning/specs/nyotes-trial-fixes.md`, 23 cards in 3 streams from
   `planning/nyotes-trial-findings-research-2026-10.md`: wave 1 (an epic gate bounded by `approval timeout:` that hears a
   denial's reason, an unsummarizable handback spilled to a file, children told their answer ceiling, the judge's clock
   paused while it queues, research-epic sized to the provider's width, neutral conventions defaults), then cargo epics
   (a stdout-reading cargo adapter, a missing-item compile error as red, a new subject's `mod` line, an inline default
   level, a `tests` timeout, and an epic-shaped `implement-issue` skill for the issue actor), then the cheaper cockpit
   findings (the HUD alone in the input pane, labelled fleet rows, pane titles, a full-width status bar, approval and
   question splits that keep the cursor, Tab completion of commands and skills in both prompts).
73. **Planned (2026-11-01, panel-reviewed)**: `planning/specs/nyotes-round2-fixes.md`, 48 cards in 5 waves from
   `planning/nyotes-round2-research-2026-11.md`: the implementer handed the issue it was approved on (the issue file
   becomes a projection of the issue, the graph and the authored prose, and `plans/` goes); one read-roots value per
   session that lends the epic home to every agent; fewer opaque shell readings; digests read as digests; a quota 429
   stopped and named; issue gates one per wave; a turn-ending `hold`; one window placement policy and a planning tab;
   plan-scaled iteration ceilings; over-ceiling output spilled after the withhold decision; compaction gated on the
   saving it pays for.
74. **Planned (2026-11-03, reviewed 3 times)**: `planning/specs/nyotes-round3-fixes.md`, 60 cards in 8 streams
    from `planning/nyotes-round3-sweep-research-2026-11.md`. First, the `nyotes/implement-readiness` branch lands with
    its durability fixes (an `Acceptance` value, one package rule). Then 1 value per repeated decision:
    - `Approval::Verdict` and 1 reply grammar, with silence holding by default and a held call postponed by a liftable deny.
    - `Sensitivity::Bounds` per agent, read by the policy, the gate, the scope and the sandbox, with named exec rules
      for build output.
    - A journaled stopped child that resumes in its own worktree, and the skill's allowance kept on the run.
    - A digest-keyed `Epic::Signoff` projection, and review results bound to the digests they read.
    - Every child metered, actors included.

    Time and tokens:
    - A tool-less, 1-request judge.
    - `ComposedTerm` widened behind a replay against recorded verdicts and a hazard corpus.
    - A review context pack with a round cap.
    - Compaction tuned to a provider that caches nothing.
    - `lain usage` by command and role.

    Last, stream P (added by the user): the old core binary grown into a tailnet relay, 1 agenda of everything waiting on a human,
    paired and revocable phones, an ntfy buzz that opens the app, and a sideloaded Dioxus app in
    `apps/lain-remote`.
75. **Planned (2026-11-11, panel-reviewed)**: `planning/specs/round29-fixes.md`, 42 cards in 6 streams from
    `planning/qa-findings-round29-2026-11-11.md` and `planning/round29-sibling-bugs-research-2026-11.md`, MEDIUM and up.
    1 owner per decision that several sites made on their own: 1 parse per bash effect; a bash approval that releases
    nothing, a disclosure on the row, and contained human approvals with an explicit network answer; `Epic::GateView`
    over the `Signoff` fold for every gate reader; `Backend::Tier` for every secondary model call, paying into
    `--max-cost`; `ChildArgv` for every lain child command line; checked git reads. Then the copies are deleted.
76. **Planned (2026-11-19, panel-reviewed)**: `planning/specs/round30-fixes.md`, 43 cards in 6 streams from
    `planning/qa-findings-round30-2026-11-18.md`, MEDIUM and up plus the LOWs that share a fix. Oracle inputs rendered
    as data; a reply that is not a tool turn keeps no call; a read-starved chat hands off; the known secret values
    masked on every surface through `TextMask`; a human `y` runs a project script contained; an unreadable lineage
    parks the next networked build; masks read as empty files and Rails's key pair as a decoy, so `bin/rails` boots
    contained; a human `secrets` answer unmasks 1 contained run, scanning what it wrote; a headless run takes the requester's provider; only a new build replaces the
    daemon, and a project can add its own review poll.

77. **Planned (2026-11-21, panel-reviewed)**: `planning/specs/attempt3-sweep-fixes.md`, 45 cards in 8 streams from
    `planning/nyotes-attempt3-sweep-research-2026-11.md`, 1 owner per layer the attempt 3 trial hit: identity aliased in
    everything sent off the machine and a truthful sandbox record; 1 tier line per bash result, linters and pinned mise
    installs inside the sandbox, a lineage-scoped tripwire; the child checkout contract, package caches and approved
    references lent through masked listings; an operand-role table, compound statements read, 1 git read table, input
    validated before the ladder, opaque calls to the judge behind a resolving bar and a replay-gated arm; a keyword-gated
    scanner with remembered per-file releases; quota pauses that keep the conversation and a retained tree handed on;
    gates that test what the issue says, record what a reviewer read and check allowed paths; held lines that die with
    their prompt.
78. **Planned (2026-11-24, panel-reviewed)**: `planning/specs/attempt3-phase6-fixes.md`, 62 cards in 7 streams from
    the nyotes attempt 3 phase 6 trial (`tmp/trials/nyotes-attempt3-notes.md`) and steps 1 to 3 of
    `planning/herdr-cockpit-research-2026-11.md`: the MacBook's `linux-vm-dev` branch verified on this box and merged; the
    idle chat's daemon reconnect storm; parks the judge should settle (loop variables, short heredocs, stat-only git,
    rustup proxies, build output, secrets releases across tools, listing-only scans, postponed re-sends, approval notes);
    gate reasons and stopped attempts handed to the next run, reviewer rows and a git_show tool, per-role models, a spike
    issue kind; labelled tool lines printed once, readable parks, a stopped state and human notices; a herdr host for
    `lain up`.
## Map of the documents

- **Architecture & why:** `docs/devs/architecture.md`, and this document's own `## Status`/`## Milestones`
  sections (approved).
- **Remaining committed work** (task-level units, acceptance criteria, dependency map):
  `planning/remaining-work.md`.
- **Exploratory ideas:** `planning/` — `research-scan-2026-07.md` (survey + prioritization),
  `hn-harness-overhead-2026-07.md` (the field's cache/overhead argument, Tier-1 items folded into
  `specs/cache-economics.md`), `hn-agent-landscape-2026-07.md` (broader HN scan — graders,
  guardrail stack, control-flow axis, Journal-native retrieval; Tier-1 → `specs/graders.md` + M3c/M5/M6
  fold-ins), `orchestration-experiments.md`, `first-class-concepts.md`, `crdt-exploration.md`,
  `merge-conflict-handling.md` (how lain merges its own workers' work — item 28),
  `human-in-the-loop-review-research-2026-08.md` (the diff-review surface, 7 measured spikes),
  `remote-surface-research-2026-08.md` (the phone as a third frontend: the approval queue's
  spare seam, the two `auto`s, and the wire that decides it — § Interface & UX).
- **Grounding sources:** `references/` — `INDEX.md`, `SCOPE.md`, `memory-and-retrieval.md`,
  `oss-inspiration.md`, `prompt-caching-mechanics.md`, `firecracker-microvm-isolation.md`,
  26 papers in `papers/rst/`, reference impls in `repos/`, and the recurring HN scans
  (`hn-agent-landscape-2026-07.md` … `-2026-10-23.md`), reconciled against this plan in
  `planning/hn-agent-landscape-2026-08.md`, `planning/hn-agent-landscape-2026-10.md` and
  `planning/hn-agent-landscape-2026-10-23.md`.
- **Origin brainstorm:** `TODO.md` — the raw idea list this ROADMAP reconciles.
