# Architecture

This document is for people changing lain, and it names the files behind each concept at `HEAD`
so you can go from an idea straight to the code. The README is the user-facing view; this one
assumes you are about to edit something.

Where this document and the README disagree, follow this one. Where either disagrees with the
code, follow the code.

## Process topology

`lain` is one Ruby process that owns the loop, and it runs tmux-native. `lain up` creates (or
reattaches to) a tmux session with a `chat` window and a session-scoped status HUD. The window
has 3 panes: `lain up --nvim` (the default) cuts an `nvim --listen` pane, splits a `chat`
pane beside it, and splits an input pane beneath that chat pane. `--no-nvim` drops only the
editor; the chat is still a transcript over an input pane. All of them are pinned to one cwd and
one deterministic nvim socket, so the editor and the chat that attaches to it can never diverge.
The window layer is a multiplexer concern, so the same tmux session renders under iTerm2's `tmux
-CC` on macOS.

The split exists because the chat pane is a scrolling transcript: anything drawn into it
scrolls away, so a prompt and a live HUD cannot share it. The input pane runs `lain input`
(`Frontend::InputPane`, `lib/lain/frontend/input_pane.rb`), which draws the HUD line above the prompt
and refreshes it without a keypress, and feeds what the human types back
to `lain chat --input socket:NAME` over a Unix socket (`CLI::InputSocket`,
`lib/lain/cli/input_socket.rb`) at
`${XDG_RUNTIME_DIR:-/tmp}/lain/input-<project-hash>-<name>.sock`. Both panes derive that path
identically before either process starts, so it carries no pid. `Up::INPUT_PANE_HEIGHT` is 6
rows and is a minimum height: a `window-layout-changed` hook re-seats the
pane only when something drove it under the floor, so a human who grows it keeps the larger size.
Below `Up::SEATED_WINDOW_HEIGHT` (13 rows) the hook backs off and lets tmux's own arithmetic run.

Two frontends subscribe to one Journal, and the agent knows about neither. `Frontend::TTY`
(`lib/lain/frontend/tty.rb`) is the chat pane. `Frontend::Neovim`
(`lib/lain/frontend/neovim.rb`) injects its whole runtime (every `lain://` buffer, every
`:Lain*` command, all RPC) into a bare editor at attach time over msgpack-RPC on a Unix socket.
Subagent spawns can open read-only viewer windows (`chat --windows`, each running `lain watch`,
`lib/lain/cli/watch.rb`).

`crates/lain-daemon` and Neovim talk to `lain` over the same transport, msgpack-RPC on a Unix
socket, which is why they look symmetric below. Both paths are live: every chat registers with
the per-user daemon, which hosts the phone relay worker (`crates/lain-daemon/src/relay.rs`, with
`crates/lain-wire` defining the phone types) and posts the ntfy notice.

Headless runs are forked by `lain daemon spawner`, a Ruby process the daemon drives
(`crates/lain-daemon/src/spawner.rs`). Inside a herdr pane the chat also reports its state to herdr
(`lib/lain/herdr/reporter.rb`). `crates/lain-fence` is a separate binary that bash confinement execs
per call (Landlock and seccomp, no socket). `ext/lain` is in-process and built.

```mermaid
flowchart LR
  subgraph sess["tmux session 'lain' (or iTerm2 tmux -CC)"]
    TTY["chat pane<br/>lain (Ruby) · TTY frontend · owns the loop<br/>scrolling transcript"]
    IN["input pane<br/>lain input · HUD line, over the prompt<br/>seated at a 6-row floor"]
    NVIM["nvim pane (lain up --nvim)<br/>nvim --listen"]
    WATCH["subagent viewer windows<br/>lain watch · read-only"]
  end
  IN <-->|lines up, HUD frames down<br/>unix socket · one input rail| TTY
  TTY <-->|msgpack-RPC · unix socket<br/>runtime injected at attach| NVIM
  TTY -->|read-only journal tail| WATCH
  TTY -->|in-process FFI · magnus| EXT["ext/lain (Rust) · built<br/>pure · synchronous<br/>BLAKE3 · Rust canonical encoder for the DAG<br/>persistent DAG · BM25 · AST search"]
TTY -.->|msgpack-RPC · unix socket<br/>crates/lain-rpc| DAEMON["crates/lain-daemon (Rust · tokio)<br/>per-user daemon<br/>registry, agenda, run supervisor, timers"]
  DAEMON -->|socket pair| RELAY["relay worker<br/>same binary, Landlock-confined<br/>TCP on the tailscale address"]
  PHONE["phone app<br/>apps/lain-remote"] -->|paired token<br/>crates/lain-wire types| RELAY
  DAEMON -->|HTTP or HTTPS notice<br/>after an item waits 60s| NTFY["ntfy topic"]
  NTFY -.->|push| PHONE
  DAEMON -->|JSON lines| SPAWN["lain daemon spawner (Ruby)<br/>forks each headless run"]
  TTY -.->|pane report-agent<br/>only inside a herdr pane| HERDR["herdr"]
  TTY -->|bwrap, strace, then lain-fence per confined bash call| FENCE["crates/lain-fence (Rust)<br/>Landlock + seccomp<br/>runs one command, then exits"]
  TTY -->|HTTPS| ANTH["api.anthropic.com (default: vendored transport)"]
  TTY -->|HTTP| OLL["local Ollama (--provider ollama)"]
  TTY -->|HTTPS · Bearer| OCL["ollama.com (--provider ollama-cloud)<br/>same native wire, someone else's server"]
  TTY -->|own fd, append-only| J[("$XDG_STATE_HOME/lain/sessions/&lt;hash&gt;/*.ndjson")]
```

### Runtime boundaries

The diagram below shows where your code runs, which decides whether a change of yours may block.

```mermaid
flowchart TB
  subgraph RUBY["Ruby · one OS process · GVL"]
    subgraph REACTOR["main thread · ONE async reactor, all agent work"]
      LOOP["Agent#run<br/><i>Sync { run_loop }</i><br/>joins caller's reactor, or spins one up"]
      GATHER["ToolRunner#gather<br/><i>sibling fiber per parallel_safe? tool</i><br/>unsafe tools are barriers"]
      SUP["Supervisor task<br/><i>outlives any single #ask</i><br/>hosts actor subagent fibers"]
      EAGER["Oracle::Eager<br/><i>transient task per summary</i><br/>reaped with the reactor"]
      APPR["Approval::Parked::Queue<br/><i>fibers park on Async primitives</i>"]
    end
    subgraph THREADS["helper threads · frontend drains only, never agent work"]
      TTYT["Frontend::TTY renderer"]
      NVIMT["Neovim RpcThread<br/>SizedQueue-bounded"]
    end
    LOCKS["Store · Journal<br/><i>Monitor</i>: deliberate holdovers,<br/>NOT evidence the fiber model failed"]
  end

  subgraph RUST["Rust"]
    EXT["<b>ext/lain</b> · in-process · magnus FFI<br/><i>pure · synchronous · NO tokio</i><br/>runs on the calling Ruby thread<br/>holds the GVL for a small job, releases it for a large one<br/>canonical · digest · dag · bm25 · astgrep<br/>deny print_stdout/stderr · unsafe only at the FFI boundary"]
    DAEMON["<b>crates/lain-daemon</b> · separate OS process<br/><i>tokio rt-multi-thread</i><br/>registry · agenda · run supervisor · ntfy<br/>relay worker is a confined child process<br/>forbid(unsafe_code)"]
    FENCE["<b>crates/lain-fence</b> · short-lived process per confined call<br/>Landlock + seccomp, then execs the command<br/>isolation, not pure work"]
  end

  LOOP --> GATHER --> APPR
  LOOP --> EAGER
  LOOP --> SUP
  REACTOR -->|"in-process FFI call<br/>blocks the reactor by design:<br/>must stay fast and batched"| EXT
  REACTOR -.->|"msgpack-RPC · unix socket<br/>async boundary crossed as IO,<br/>so the reactor yields"| DAEMON
  REACTOR --> LOCKS
  REACTOR -->|"Channel · SizedQueue"| THREADS

  RACTOR["<b>Ractors: not used for execution.</b><br/>Ractor.shareable? is a mechanical invariant on value objects,<br/>and Compaction::Scheduler::COMPOSE calls Ractor.make_shareable,<br/>which is why a mutable summarizer reference raises there."]

  classDef ruby fill:#fdf0e0,stroke:#c47a2c,color:#222
  classDef rust fill:#e8e4de,stroke:#8a6544,color:#222
  classDef note fill:#f6f6f6,stroke:#999,color:#333
  class RUBY,REACTOR,THREADS ruby
  class RUST rust
  class RACTOR note
```

Four consequences for code on either side:

- Everything the agent does shares one OS thread. Fibers yield only at IO boundaries the
  scheduler controls, which is what makes the parallel-tool fan-out safe with no lock anywhere.
  It also means a non-yielding call anywhere on that reactor stalls all of it, including the
  drain feeding the frontend.
- An `ext/lain` call blocks the reactor by design. It is synchronous by the
  placement rule, so it must stay fast and cross the FFI boundary in batches. A per-element call
  inside a DAG walk loses to plain Ruby and stalls the loop while losing.
- A `lain-daemon` call does not block it, because it is IO. The msgpack-RPC round trip is a socket read
  the scheduler hooks, so the reactor yields to other fibers while the daemon works. That
  asymmetry is the placement rule restated at runtime.
- The 2 real threads are frontend drains. Neither runs agent work. Both exist because a
  renderer that falls behind must not block the render path, which is also why `Channel` and
  `Channel::DropOldest` have different overflow policies (below).

The case for `async` fibers over threads or Ractors, and the measurements behind
the shellout and flood decisions, are in [`docs/devs/concurrency.md`](concurrency.md).

**What a launch spends was cut in 6 places.** Every lain process starts with the heap sizes measured for it
(`Lain::HeapEnv::VALUES`, 3 `RUBY_GC_HEAP_*_INIT_SLOTS` values): the installed shim exports them (`bin/install-shim` reads them from
that file, since a shebang never applies to a shim that runs `ruby exe/lain`), as do `PaneCommand` for the cockpit's panes and
`Daemon::Launch` for the daemon and so for every run, and a caller's own value wins. `Confine::Probe` runs its 3 layer checks in
threads and joins them, journaling after the joins. The daemon's build digest hashes the binary with blake3
(`Ext.blake3_hex`). `Sensitivity::Policy#digest` is the one digest of what `classify` reads (rules, read roots, epic home, taint and
the classifier), and with a source stamp over the lain files that hold the built-in tables it keys the history pointer file,
`$XDG_STATE_HOME/lain/history-pointers/<project>/pointers-<digest>.json`: blob ids and names, never a value, written by temp file and rename.
A later launch reuses the ids while the tips are unmoved, classifies only new commits' paths when they moved (read from
`git log --raw`, which sees a blob copied into a new path), and rescans in full for a shallow or partial repository or a damaged file.
`InputSocket#welcome` nudges its publisher, so a pane that attaches gets its prompt at once instead of at the next tick.

## Data flow

The design turns on the difference between what is sent to the model and what is stored in the
Timeline. `Workspace` renders into the `Request` and is never appended to the Timeline.

A subagent's chain lives in the shared `Store` and starts at a fresh root by default, so the child's
prompt chain never includes the parent's conversation; the `inherit` prefix arm is the exception,
starting the child on the parent's head to share its cached prefix. Such a child renders the
parent's held compaction cuts as they stood at spawn, through a Source of its own, while its chain
stays the raw fork. The cuts are a snapshot taken at spawn, so a later parent cut never reaches it;
the child then compacts on its own, and its own cuts are not journaled.

Causal lineage is not on any turn: a `:spawn` event names the parent's head as `spawned_from`, the completion `:message` names
that spawn and the child's final turn, and the session file records each child turn as a
`child_turn` record, once per digest (a turn equal to one already written gets none), so
a reader walks the Store, not the records.

`Bench::Session::Lineages` reads a file's
completed lineages back from the rebuilt Store for `lain consolidate`, `lain improve` and
friction's `Grader::ToolCallIndex`; `lain watch`'s `LineageFilter` follows the same message records
live, and the fleet surfaces key on the spawn digest. Only the child's final result re-enters the parent's Timeline, as an ordinary `tool_result`.

```mermaid
flowchart TB
  U([user turn]) --> TL
  TL["Timeline<br/>content-addressed Merkle DAG"] --> CTX
  TS["Toolset<br/>capabilities, attenuated"] --> CTX
  WS["Workspace<br/><b>sent, not stored</b>"] --> CTX
  MEM["Memory index<br/>content-addressed · BM25"] -->|Context::Recall<br/>after the last cache breakpoint| CTX
  CTX["Context#render<br/><b>pure</b>"] --> REQ["Request · provider-neutral"]
  REQ --> ENC["Provider#encode"] --> RESP["Response<br/><b>full</b> content blocks"]
  RESP -->|commit: text + thinking + tool_use| TL
  RESP -->|tool_use| TR["ToolRunner"]
  TR -->|ONE user turn, all tool_results| TL
  TR -.->|spawn: fresh root<br/>:spawn event names the head| CH["child Timeline<br/>shared Store"]
  CH -.->|final result only| TR
  REQ -.->|digest| C{{"prompt cache prefix<br/>tools → system → messages"}}
```

The sections below name the files behind each box.

## Canonical, Event, Store, Timeline

| Concept | Files |
|---|---|
| Deterministic serialization | `lib/lain/canonical.rb` |
| Content addressing (digest mixin) | `lib/lain/content_addressed.rb` |
| The envelope that generalizes `Turn` | `ext/lain/src/event.rs` (`Lain::Ext::Event`, `Lain::Ext::Payload`) |
| The append-only object database | `ext/lain/src/dag.rs` (`Lain::Ext::Store`) |
| The (head digest, store) pointer | `ext/lain/src/lib.rs` (`Lain::Ext::Timeline`) |
| The one place each is built | `lib/lain/dag/factory.rb` |
| The kind and role vocabularies, and the projections over events | `lib/lain/event_log/` |
| Deep immutability | `lib/lain/freezable.rb` |

`Lain::Canonical` produces deterministic bytes: sorted keys, stable array order, BLAKE3 digest.
Those bytes carry 2 invariants at once, event identity and prompt-cache stability. That is
the claim in `CLAUDE.md` that one function serves 2 invariants. `Lain::Canonical` is Ruby; the Rust
extension holds BLAKE3 and a separate canonical encoder the DAG uses. It keeps a weak,
process-wide set of the Arrays it has returned, so normalizing one again hands back the same
object without walking it; off the main Ractor it always normalizes in full.

There is no standalone `Turn` class in the current tree. `Lain::Ext::Event`
(`ext/lain/src/event.rs`) is a CloudEvents-shaped envelope over a closed kind set,
`EventLog::Kinds::KINDS` (`turn spawn message snapshot`), and a `:turn` event is what `Turn.new`
used to build. `Ext::Timeline#commit` builds one. The Merkle-DAG properties `CLAUDE.md` describes
are unchanged, now built over the Rust event. The Ruby `Event`, `Store` and `Timeline` were deleted
on 2026-10-20; the frozen corpus under `ext/lain/corpus/` holds what they answered.

`Ext::Store` is the append-only, content-addressed map underneath. It holds 2 maps in one
keyspace: events, each carrying its payload, and every other member (payloads, blobs, canonical
values). A `Timeline` is only ever a `(head_digest, store)` pair, which is why `#fork` returns
`self`: under immutability, forking and identity are the same operation. Every Timeline, Store and
stored event is built by `Dag::Factory`, so no caller binds itself to the extension's constructors. A typed
digest prefix goes through `Lain::DigestPrefix`; `delete_prefix("blake3:")` outside it is a
`Lain/DigestPrefix` offense.

### Two parent edges

The render chain and the causal graph diverge on purpose. `render_parent` is the single
first-parent edge the model sees. `causal_parents` is a set carried by `:spawn` and `:message`
events (subagent lineage, below) that never enters a render chain. `Ext::Store#put` checks
referential integrity on both, against the event map only, so neither edge can name a payload.

### Three orders, and where each lives

The 2 edge kinds give one Store's DAG 3 orders, each with its own greatest-lower-bound question,
and they are not interchangeable. A `Timeline` is an *element* of these orders, not their owner: an
order belongs to the Store the Timelines point into, so it answers questions about 2 of them rather
than living on either. Two Timelines over different Stores share no DAG, and every order refuses
them by name (`Ext::Timeline::CrossStore`) rather than answering the bottom.

The render order is `Ext::Dag::RenderAncestry`; its Ruby module, `Dag::RenderAncestry`, went
with the Ruby DAG. `.meet` is the deepest common ancestor along the first-parent walk, returned as a
`Timeline`; `Timeline#diverge_at` is its head digest, the event where 2 chains part;
`.below?` is `Timeline#ancestor_of?`, which stays on the Timeline because a chain walk is the
Timeline's own vocabulary. They stay render-only deliberately, so their answers do not move as
causal edges land. `Friction::BreakCause` calls `ancestor_of?` and `diverge_at`, and
`Grader::FrustrationRepair` calls `causal_meets`; `meet` and `dominator_meet` have specs and no caller.

Dominance and causal ancestry are Rust types, and have been Rust-only since 2026-09-14, by ruling.
`ext/lain/src/algebra.rs` names the 3 orders as zero-sized types. `RenderAncestry` and `Dominance`
implement a `MeetSemilattice` trait whose private supertrait nothing outside `algebra.rs` can name,
and which that file writes only through the `declare_meet_semilattice!` macro, in the same expansion
that emits the 4 law tests over the type, so no type can claim the structure without the laws
being stated over it. `CausalAncestry` implements
`MaximalLowerBounds` instead, so "not a semilattice" is a fact the compiler holds: a function generic
over the trait cannot be instantiated at it.

Ruby reaches the orders by name as
`Lain::Ext::Dag::RenderAncestry.meet`/`.below?`, `Lain::Ext::Dag::Dominance.meet`/`.below?` and
`Lain::Ext::Dag::CausalAncestry.meets`, and as `Ext::Timeline#meet`, `#dominator_meet`,
`#dominates?` and `#causal_meets`. The `Ext::Dag` classes register the very functions those
`Ext::Timeline` methods delegate to (`Timeline::meet_via::<S>` and `below_via::<S>`, generic over the
trait, and `causal_meets`), so the 2 spellings cannot come to answer differently. Mind the
names: `Lain::Dag` is the Ruby module holding `Dag::Factory` and `Lain::Ext::Dag` the Rust one, and
a bare `Dag::` written lexically inside `module Ext` resolves to the Rust one.

`causal_meets` is reachability over *both* edges, git's "all parents". The causal DAG admits no
unique greatest lower bound, so it returns the set of maximal common ancestors, in digest
order, the way `git merge-base` does.

`dominator_meet` is the checkpoint primitive: the deepest common dominator of the 2 heads over
the union graph, under a virtual root. That is the latest event every path from the root to both
heads must pass through, so it is the latest point no in-flight branch can bypass, which makes it
the answer for synchronization and safe compaction. A node's dominators are totally ordered, so
unlike `causal_meets` this one is a genuine meet-semilattice. It is specified and unwired:
nothing in `lib/` calls it, and a caller would have to hold `Ext::Timeline`s, which the production
path does not build. `ext/lain/src/graph.rs` builds the union graph scoped to the closure of the pair
it is asked about and hands it to `petgraph`'s `simple_fast`, which is Cooper, Harvey, and Kennedy's
"A Simple, Fast Dominance Algorithm", so the crate builds the graph and never the solver.

The caveat is inherent to causal stability, and is not a defect: one quiet participant
stalls the frontier. An open subagent branch, spawned but not yet folded back, pins
`dominator_meet` at or before its spawn point however far the parent advances, until that branch
speaks or closes. Actors' explicit stop is the operational mitigation.

## `Context#render`

`Context#render` (`lib/lain/context.rb`, `lib/lain/context/base.rb`) is the pure function
`(Timeline, Toolset, Workspace) -> Request` that `CLAUDE.md` names. Purity means no `Time.now`,
no session ids, and no `Dir.pwd` inside `#render`. Prompt caching imposes the same constraint on
the encoded request, so purity and cache-hit-ability are one requirement. `Workspace` and
`Request` are the 2 collaborators that purity is defined against.

Eleven combinators live under `lib/lain/context/`, each an endomorphism on the message list:

| Combinator | What it does |
|---|---|
| `cache_breakpoints.rb` | places the cache breakpoints; requires `:prompt_caching` |
| `reminder.rb` | folds the `Workspace` into the request tail |
| `prune.rb` | drops all but the last N |
| `compact.rb` | rewrites the head through an injected pure `summarizer` |
| `protected_patterns.rb` | the exclusion policy `compact.rb` partitions its drop set with |
| `dedupe_tool_calls.rb` | collapses repeated identical calls |
| `purge_failed_inputs.rb` | removes inputs whose calls errored |
| `recall.rb` | injects memory hits after the last cache breakpoint |
| `mailbox.rb` | folds inter-actor messages in |
| `message_envelope.rb` | the envelope shape a folded message takes |
| `tail_injection.rb` | appends at the tail without disturbing the cached prefix |

`Context.pipeline` (in `context.rb`) composes the default chain,
`Reminder.new(workspace:) >> CacheBreakpoints.new`, with `Context::Combinator#>>` (a monoid; see
the algebra section below). There is no constant snapshot of its capabilities: `Context#requires`
is derived from whichever pipeline is actually in effect, injected or default, so a capability
declaration cannot drift from what `#render` runs.

The pipeline has a name. `lain chat --context-pipeline <name>` selects one from
`CLI::ContextPipeline::PIPELINES` (`lib/lain/cli/context_pipeline.rb`): `default` (which is
`reminder+cache-breakpoints`), `reminder`, `cache-breakpoints`, `prune`, `dedupe-tool-calls` and
`purge-failed-inputs`, joined by `+` and folded with `>>` left to right, so order is a semantic. A
word replaces the default instead of adding to it (`prune` alone sends no reminders and marks
no cache breakpoints), and an unknown, empty or repeated part refuses by name.

Combinators needing a
collaborator only a run can supply (`Recall`, `Compact`, `Mailbox`, `PinnedMessages`) are not words.
The name is resolved once, in `CLI::Backend#context`, into the pipeline a `Context` is built with;
`#render` reads nothing new, so purity holds. The `Context` carries `pipeline_name`, and the session
header records it as `context_pipeline` only when one was named: an unset flag writes no key,
so every header already on disk stays byte-identical, while an explicit `default` is recorded and so
can be told apart from an unset flag.

The name is inherited where a pipeline is: a spawned child's `Context` comes from the same
`backend.context` factory, and `Context#with_system` swaps the persona while keeping the pipeline
and its name, so a child renders through its parent's pipeline. On replay,
`Bench::Session::Loader` re-resolves a recorded `context_pipeline` (a name it cannot resolve is a
corrupt record), so a named session dry-replays under its own pipeline, and `Bench::Variance`
refuses to compare recordings whose pipelines render different stages. `--resume` and `--fork` do
not inherit the recorded name; the new launch's flag decides.

`Workspace` (`lib/lain/workspace.rb`) carries the sent-not-stored state: todos, staleness
ledger, budget countdown. `Reminder` folds it into the request tail. It is never appended to
the `Timeline`, and that omission is the whole mechanism behind `CLAUDE.md`'s "Workspace is
sent, not stored".

The request digest is the last state of a prefix chain. `Request#digest` is computed 1 time, in
`Request.new`, by walking `Request::PrefixChain`. The seed state digests model, tools and system;
each message then digests `[previous state, marker-stripped message]` into the next state; and the
request's digest is the digest of the last state together with `max_tokens`, `reasoning`, `effort`
and the cache markers the walk stripped. So the digest extends the seed with the fields that are
not messages, and 2 requests that differ only in where a cache marker sits share every state and
differ in the final digest.

The chain a caller passes is a memo, never a member: a position hits
when the previous state is equal and the message is `Canonical::Equality.same?` (equal dumps; Ruby's
`==` would hold `1` and `1.0` alike), and the digest is the same whichever chain built it.
`Request::PrefixChain::NONE` is the Null Object for a caller with no memo. A walk that comes out
with a different state drops the entries after it, so a long conversation digests only the
messages it has not seen.

## Compaction, oracles, and memory

Compaction is on by default on the live chat path, and it splits across 2 tiers that fail
independently.

**The eager tier is a live model call, off the critical path.** `Oracle::Eager`
(`lib/lain/oracle/eager.rb`) fires one summary per large tool result on its own transient
`Async` task and holds the answer keyed by the result's source digest. An immutable source
can never go stale, so the digest is the correct key. The tier is always a local model,
never the chat's provider (`CLI::Backend#summary_oracle` wires `Provider::Ollama`
unconditionally): a fire happens per large result, and paying frontier tokens to compress one
would cost more than resending it. Containment is the point of the task boundary. A fire that
raises dies with its task, journals nothing, holds nothing, and never surfaces at the reactor.
With no ambient reactor at all, `#fire` is a graceful no-op returning `nil`, which is what keeps
the tool phase runnable as plain synchronous Ruby. What fires it is `Compaction::SummaryObserver`
(`lib/lain/compaction/summary_observer.rb`), an observer `Agent::ToolRunner` hands each completed
`tool_result`; it is the write half of the key `Compaction::SummarySnapshot` reads.

**The compacting turn itself is pure.** `Context::Compact` takes a `summarizer` answering
`#call(Array<Hash>) -> String`, and on the live path that is a `Compaction::SummarySnapshot`
(`lib/lain/compaction/summary_snapshot.rb`): a frozen copy of what the Eager held as of this
turn. It must be a snapshot rather than the live Eager for 2 reasons. The Eager stays mutable as
fires land, so a `Compact` referencing one is not `Ractor.shareable?` and `Scheduler::COMPOSE`'s
`Ractor.make_shareable` raises on the first compacting turn. And cutting the reference makes the
render deterministic: a fire landing mid-turn cannot change the bytes this turn's prompt is
built from. A digest with no held summary renders an elision line. Always build one with
`.take`. A hand-built map passes the content-address validator while missing every lookup,
silently and permanently, and `#hits`/`#misses` report 0/0, which is indistinguishable from a
snapshot over no messages.

The decision machinery is 4 collaborators, split because they answer different questions:

| File | Question |
|---|---|
| `compaction/head.rb` | *What* would be elided this turn, and how big is it, in `Context#render`'s own byte projection |
| `compaction/need.rb` | Is a compaction *warranted* (byte threshold, or approaching the context window) |
| `compaction/cold.rb` | Is the prompt cache *cold*, so the rewrite costs nothing to defer for |
| `compaction/scheduler.rb` | Given those, does one run *now*, and what did it cost |

`Head` exists because that question had 2 answers: `Compact#call` derived its own drop set from
`keep_last` while `Need` measured a head its caller supplied, and a one-message disagreement is
invisible (Need raises the flag over a window Compact declines to drop, every turn, with no
error anywhere). Both now receive the same object. A `Head` paired with a `Compact` must keep
`protected_patterns` at `ProtectedPatterns::NONE`; a real policy makes the head a superset of
what is removed and reintroduces exactly that silent disagreement.

A committed compaction is held, not re-decided. The Timeline is never rewritten: a compacting
turn renders a derived chain, and what it commits is policy state, a `Telemetry::CompactionCut`
(`lib/lain/telemetry/compaction_cut.rb`) over
`digest, head, strategy, kind, parent, supersedes, collapses, plan_step_completions`: the source
`digest` it collapsed up to, the `head` it was committed at, the `strategy` arm that collapsed it,
and the ranges this cut *newly* collapsed with their replacements.

Earlier ranges are its
`parent`'s, linked by the parent record's content address, so a record's size stays flat however
many advances precede it. A cut is addressed by its own content rather than by its source digest,
because a re-collapse can share a digest with the last cut it replaces.
`Session#record_compaction_cut` keeps and journals it beside the pin-set, refusing a cut whose
parent it never recorded, and `SessionRecord::Replay` folds it back.

`head` is the turn the committing render stood on, `EventLog::Guards.stands_on`: the model's own turn at
the head, or, where the render added a user turn that was refused before any model saw it, the
turn *beneath* that withdrawn prompt. Pinning it to the asked prompt instead made every withdrawn
ask re-commit the same cut, because the prompt it named left the chain with it.

`kind` is one of `advance`, `collapse` and `handoff`, and `supersedes` is what tells them
apart structurally. An `advance` carries only the newly collapsed ranges and supersedes nothing.
A `collapse` names at least 2 cut addresses in `supersedes` and re-summarizes what they render
between them. A `handoff` supersedes every cut that held. Both validations are on the record, so
an `advance` with a non-empty `supersedes` is not writable.

Every later turn, `Compaction::Source::HeldCut` picks the latest recorded cut that meets 3
conditions: its commit head is on the head's chain, it was committed by this run's arm, and its
seam falls short of the keep_last boundary. The Source then derives from the source root with that
cut's lineage held. Its ranges are written from the records, the strategy is offered only the span
after it, and `Head` measures only that span. So a signal that clears renders the same replacement
bytes rather than the full history, a summary is paid for once and survives `--resume` (the
strategy's memo does not), and the cached prefix stops moving.

The cut advances only when a later compaction's pipeline is chosen past it; a summary that
failed collapses nothing, cannot shrink the render, and commits nothing. It retreats when
`/rewind`, `/fork`, a resend or a resume moves the head below its commit head. Such a head is a
forward run from there, so it renders what that forward run sent, and the next `context_derived`
names no cut, or the one that does hold. A cut freezes the replacement it committed, so an eager
summary landing later inside its range changes nothing already sent.

A completed plan step stays pending until a compaction commits. `Session#plan_step_completed?`
is a level that stays up until the next `todo_write`, and the render right after that write is
usually warm and defers. So a step fires on every render until a commit consumes it: a timing
defer keeps it pending and the first cold render compacts. The commit records the
`Session#plan_step_completions` it consumed on its cut, which is how a resume sees a consumed step
as consumed.

Held cuts re-collapse. Once more than one cut is held, a signal with nothing newly droppable
past them used to have nowhere to go, and the summaries accumulated one per advance forever. Now
`HeldCut#collapsible?` is true at 2 held cuts, `Source#movable?` admits a move on it alone, and
`Source::Derived#collapsed` offers the strategy the `HeldCut::Stretch` (the held replacements
plus whatever was retained between them, as this chain renders it) and commits one `collapse`
superseding them all.

Readers fold the superseded cuts out; a `collapse` that would not shrink is
declined and journaled as `refused: inflates` like any other; and replay refuses a `collapse`
naming an address its file lacks. A pin placed inside a range a held cut already collapsed still
does not bring that turn back, and that one remains an open decision.
Every cut keeps the running ask's prompt as well. Once that ask ends, a later cut may fold the
prompt, and a prompt that sits before the first held range stays verbatim until a handoff.

A rewrite must pay for itself. `Compaction::Worth` refuses one that drops less than a tenth of
what it measures (`below_floor`). When the cache is warm, a live plan gives a horizon, and the
model's price list charges for a cache write, it also refuses one whose read saving over that
horizon does not cover the cache write it breaks (`cache_break_unpaid`). The horizon is the open
todos times the answered model requests per completed todo, both counted over the whole session,
and it is unknown until a todo completes. The floor alone decides when there is no horizon, no
warm cache, or no priced cache write. An approaching window or the hard cap skips the check,
because the over-window request a cut prevents costs more than any rewrite. Each refusal is
journaled in the decision's `refused` field as `inflates`, `below_floor` or `cache_break_unpaid`.

When no cut can make room at all, the fallback is a handoff. `Compaction::Source::Fallback`
(`lib/lain/compaction/source/fallback.rb`) fires only after a provider has refused a prompt whole
(`WindowExceeded`) *and* the source is stuck: nothing droppable, or the refused render already
held the newest cut. It spends exactly 1 summarizer call, through `Oracle::Handoff`
(`lib/lain/oracle/handoff.rb`), whose schema is 5 required strings: `goal`, `progress`,
`files_and_decisions`, `open_todos`, `next_step`, the last rendered under "Where the work stood" so
the document defers to the human's newest message. The rendered state document replaces everything
before the current ask and keeps 3 things: the ask itself, an unanswered `tool_use` /
`tool_result` pair (the Messages API refuses a split pair), and the pins.

It is recorded like any
other cut (one record of `kind: handoff`, the document positioned where the replaced history
began and the later ranges collapsing to empty content) and replayed like one, so `--resume`
renders what the live run sent. `--compact-fallback` chooses between it and `Fallback::None`, and
a chain that has handed off does not regain the `keep_last` tail by advancing past it.
A handoff declines without its summarizer call when what it must keep (the ask, an unanswered tool round
and the pins) already comes to the refused window, by its byte share of the provider's exact count; that
decision is journaled again with `handoff: "declined"` and `kept_tokens`, and the refusal then says how large
the newest tool round alone is.

The summarizer sees every turn in its range that no held cut covers. That set is read off the held
cuts' spans, not off the newest cut's position, because a strategy may leave a lone human turn
verbatim beside collapsed stretches (the opening one included), and the handoff replaces that turn
too. The turn is shown in its place among the earlier summaries, oldest first, so a directive a
later stretch overrode never reads as the newest word.

An idle chat can compact before the next line. With `--compact-schedule idle` (the default), a
fresh chat ticks every 5 seconds (`Repl::IdleCompaction`) and calls `Agent#prepare_idle`, which
runs `Compaction::Source#prepare` under the dispatch lock and declines when that lock is already
held, so a prepare never races a reply. `Source::IdleGate` decides whether the chat has waited long
enough: past the provider's cache TTL, or at least 120 seconds where there is none, with 1
judgement per head. Idle past the gate is read as cold even though no response confirmed it, so
the cut journals `cache_state: presumed_cold`; a confirmed one journals `cold`.

The cut it commits
is an ordinary `compaction_cut`; the private `Preparation` inside `Compaction::Source` (`source.rb`) adds the 2 records around it,
`compaction_prepared` when the cut lands and `compaction_applied` on the render that sends it. The
cut consumes the last-turn usage reading by value, so the render that follows does not re-fire the
summarizer on a reading the cut just made stale. `--compact-schedule turn` keeps the older shape,
where the cut waits for the next ask. When the provider's context window is only guessed (provenance `:guessed`), the window-approach signal is withdrawn, so an idle chat prepares only past `--compact-bytes` and says nothing about it. The schedule is a bench arm: it is recorded in the header and
`Bench::Variance` refuses to pool different ones.

`CLI::CompactionMount`
(`lib/lain/cli/compaction_mount.rb`) plugs 3 things into one `Agent.new`, and the third is the
reason it is an object rather than 3 keywords: `Compaction::Source#context_for` is handed the
last turn's input tokens as an Integer, but `Compaction::Cold` needs `cache_read_input_tokens`,
which exists only on a model response. So the Source is *also* a `#<<` sink and rides the
Agent's turn-usage journal through a `Journal::Tee`. Skip that tee and nothing fails: the
byte threshold and hard cap still fire, but `Cold` is never fed, the `:cold` path is dead, and
every compaction journals `cache_state: forced`, quietly turning a bench comparison arm into an
arm that measures nothing.

`CLI::Backend#pipeline_source` is memoized for the same class of reason and raises
`Backend::Rebound` on a second call with different arguments, because the Source accumulates run
state (`Cold`'s observed warmth, `Eager`'s fired summaries) and a rebuilt one would reset both
every turn while nothing raised. Compaction also gets its own `PriceBook` degrading to zero,
so a local model with no list price cannot crash a chat mid-conversation;
`Telemetry::Compaction` carries the model those figures are quoted in, so a zero beside
`qwen3:4b` reads as the fallback it is.

The oracle tiers generalize this. An `Oracle::Definition` (template + schema + tier) is
content-addressed, so a heuristic answer and a model answer to the same question are 2 different
oracles at 2 different addresses. `Heuristic` is deterministic Ruby, `Model` is a live call,
`Recorded` replays journaled answers, and `Recorded::Journaling` decorates any tier so every Q&A
rides the existing `Telemetry::OracleAnswer` path. `Summarize`, `PruneScoring`, and `MemorySave`
are the 3 shipped questions.

Memory (`lib/lain/memory/`) is a content-addressed index with a `manifest`, a `graph`, and
`bm25`/`hybrid` retrieval, written through `memory/recorder.rb` and read back by
`Context::Recall`, which injects after the last cache breakpoint so a recall cannot break the
cached prefix. `Embedder` (`lib/lain/embedder/`) is the batched seam for a real embedding backend
against a deterministic PHI-free one. Each `hybrid` arm truncates to `Hybrid::CANDIDATES` hits
before RRF sees a rank, a bound whose reason does not depend on any corpus.

Memory is durable and project-wide. `Memory::ProjectStore`
(`lib/lain/memory/project_store.rb`) is one append-only `store.ndjson` per project, under
`$XDG_STATE_HOME/lain/memory/<project-hash>/`, written under a sibling lock file so concurrent
chats and `lain consolidate` can all append. `ProjectStore::Loaded` folds it last-write-wins by
id and derives a `version` from the folded digests. `#view` opens a fresh chat on the current
fold, so a new chat sees what earlier chats and the consolidation clerk wrote; `#resumed`
re-addresses a replayed recorder's own items instead of re-reading the file, so a resume
reproduces the roots its own file recorded rather than inheriting what other chats wrote
meanwhile.

A session's view is its `Memory::Recorder`: the items the store resolved at load time,
plus this chain's own writes, re-folded by `#follow` on a `/rewind`. Two records carry it into the
session file, and they are not the same quantity: `memory_loaded` is written once and names the
store version this session opened on, with the item bodies, so the file is self-contained;
`memory_root` is written once per committed turn and names the live index's content address at
that turn.

`lain consolidate` writes through the same store, so its `court_clerk` pass is durable rather
than in-process. Its own journal lands under `$XDG_STATE_HOME/lain/consolidation/<project-hash>/`,
a sibling of `sessions/`, so a clerk pass never appears in a chat listing. Each clerk sees, and may
replace, only the items its own spawn wrote: its manifest and `memory_read` are a view over that
slice alone, and `Memory::Ownership` refuses it any id the chat or another lineage holds.

Twin
spawns share a digest, so a repeat pass over the same lineage refines its own items; the price is
that a clerk cannot de-duplicate against what the chat already knows. The scaffolds it builds are
masked fail-closed: every rendered turn's text goes through `Sensitivity::Regions` and
`Sensitivity::Masking` before it reaches a provider, because nobody is at a surface to release a
region. Only the record's bytes are masked; the digests lain's own frame wraps them in stay
intact, so the clerk can still cite what it read.

### Project memory and compaction are different subsystems

They are named apart on purpose, and neither reads the other.

| | project memory | compaction |
|---|---|---|
| what it is | durable facts written with `memory_write` or by `lain consolidate` | a derived, rebuildable view of one chat's own history |
| lives in | `Memory::ProjectStore`, `$XDG_STATE_HOME/lain/memory/<project-hash>/` | `Compaction::Source` state, and `compaction_cut` records in the session file |
| scope | the project, across chats | one chain |
| records | `memory_loaded`, `memory_root`, `memory_write` tool turns | `compaction_cut` (`advance`, `collapse`, `handoff`) |

A handoff state document is never written to project memory, and the consolidation clerk never
reads a compaction replacement. Both directions are pinned structurally by the
`Lain/MemoryCompactionSeparation` cop (`.rubocop/cops/lain/memory_compaction_separation.rb`):
nothing under `lib/lain/compaction/` names `Memory::ProjectStore`, and a consolidation scaffold
never carries a cut's replacement text.

## Effects, handlers, Gate, and Middleware

A tool call is built as an `Effect`: frozen `Data` values in `lib/lain/effect.rb`
(`Effect::ToolCall`, `Effect::Approval`). An `Effect::Handler`
(`lib/lain/effect/handler.rb`) interprets it.

**There are 2 interpreters and they do not compose.** `Effect::Handler::Live`
(`lib/lain/effect/handler/live.rb`) runs the tool for real, converting anything the tool raises
into an `is_error` result at the one boundary the loop trusts; `Effect::Handler::Mock` answers
canned results, which is what specs swap in. Same effects, 2 interpretations. A handler
terminates the tool phase's `Middleware::Stack` and never decorates another handler: everything
that may refuse, park or observe a call before it runs is a middleware in front of it, so the whole
path a call takes is one inspectable list with the interpreter at the end.

`Agent::ToolRunner#dispatch` is the one place the 2 meet, and it resolves the tool once. The
name is fetched from the runner's `Toolset`, and that object rides the env as `:tool` through every
layer; a name the set does not hold arrives as `Toolset::Unheld`, a Null Object that refuses by
name. At the interpreter end the runner reads the set again and calls the handler only if the name
still resolves to the very object the stack judged, or was unheld at both reads (so `Live` refuses
it by name, or `Mock` answers it canned).

Approval can take as long as a human takes,
and a `/mode` flip in that window may withdraw the capability being asked about; the identity check
refuses that call exactly as it refuses a name the set never held, and refuses a `:tool` some layer
swapped in the same way. That covers the agent whose toolset the flip rebinds; a child's toolset is
fixed when it is spawned, so a child's call parked across a flip is not withdrawn by it.

`Middleware::Gate` (`lib/lain/middleware/gate.rb`) is the approval layer. It holds no `Toolset`: it
judges the tool the env carries, on 2 axes OR'd together, the tier the tool declares
(`#requires_approval?`) and the path this call names (`Sensitivity::Policy#gates?`), and asks an
injected `policy` answering `#rule(effect, context) -> Ruling` (`ApproveAll`, `DenyAll`, or an
`Approval::Escalation` ladder); a bare callable is adapted once, and only `true` or an allow Ruling
approves, so a rung's deny Ruling is never read as a yes. Its guarantee is positional: what it
approved is what runs only while it is the last layer before the interpreter, since a layer after it
could rewrite the tool or the input. `Middleware::Sensitivity` sits just ahead of it and refuses a
*denied* path outright, because a denied path is not approvable and no ruling should be asked for it.

**One builder assembles every agent's tool stack.** `Approval::ToolGuard` (`lib/lain/approval/tool_guard.rb`) builds the stack for 3 kinds of agent:

- a chat's agent (`.stack`);
- each of that chat's children (`ToolGuard::Spawned`, the builder the spawn seam carries, reading
  the parent's board when the child is built);
- a run with no chat (`.detached`), whose gate approves deliberately because nobody is at a surface
  to answer.

A child leased a checkout (a bench arm under `--isolation worktree`) is held to it instead. A call
its path policy gates outside the lease is refused, saying no human is attached. A leased child with
no chat also refuses any bash command whose paths cannot be read, and refuses a script the run wrote
(`LeasedPolicy`, the freshness check, with the lease's own clock started when its checkout finished).
The check covers the program a command runs, the files that program is known to run, and the regular
files it hands an interpreter as an operand or a -r feature. It does not follow what those files
load or require. A script that predates the run still runs, and its own writes are not confined.

The
layers, in order: the members a user's `config.rb` registered (see below), `ConfineToScope`,
`RefuseSecretWrites`, `RedactSecretReads`, `WithholdSecretPaths`, `GuardTestLayout`,
`WithholdAutomaticOutput`, then `Sensitivity`, then `Gate`. `Middleware::Gate.closes!` refuses any stack
that does not end Sensitivity → Gate; `ToolGuard` holds every stack it builds to it, and
`Tools::Subagent` holds whatever a seam's builder hands a child to it before any of the child's
tools can run. Under the `handler_union` spawn posture the child renders the shared union, so
`Middleware::RefuseUnpermitted` is inserted just outside `Sensitivity` to refuse a tool the child
was not attenuated to, before a human is ever asked about it.

A user's middleware is outermost, and read once. `middleware do ... end` in
`$XDG_CONFIG_HOME/lain/config.rb` (gated by `lain trust --user`) and in a project's
`.lain/config.rb` registers members for the `model`, `tool`, `turn` and `repl` phases and, for
`http`, Faraday entries on the provider's connection. `Config.middleware` returns the user's
registrations then the project's, `CLI::ChatLaunch` reads it once before the session record opens
and hands it to `CLI::Backend`, which `CLI::Wiring` reads it back from, so a launch cannot see 2
versions of one file.

In every phase configured members sit outside lain's own, which keeps what
`Gate.closes!` pins: nothing a user writes can come between the gate and the interpreter. A
registration is a recipe built fresh per stack, except `http`, which Faraday builds once per
connection and every subagent shares. Commands without a chat (`bench`, `consolidate`, `improve`,
`epic submit`) read no config. The env keys and the user-facing rules are in
[`docs/users/commands.md`](../users/configuration.md#middleware).

`Lain::Middleware` (`lib/lain/middleware.rb`) is the Rack/Sidekiq/Faraday-idiom public API these
layers are written against: `Middleware::Base#call(env, &app)` passes a call on through
`#downstream` or answers it, and composition is membership in a `Middleware::Stack`, an ordered
list with `#use`, `#insert_before`, `#insert_after` and `#to_a`. It is a list and not an operator
because the ordering is where mistakes happen, and a list stays inspectable.

Four middleware phases ride this API today: model, tool, turn, and repl.
`lib/lain/middleware/journal_requests.rb` and `journal_turns.rb` are the model and turn phases
that write into the session record (disk layout below). `refuse_secret_writes.rb` is a
tool-phase middleware, the first of `Approval::ToolGuard`'s 8 guards after `ConfineToScope`, that withholds a
credential-shaped `memory_write` before it reaches the recorder. `skill_dispatch.rb` is the
repl-phase middleware a `@role/skill` line folds through.

The model phase exists because lain runs 2 transports that do not share an HTTP stack. `Provider::Anthropic` (the default path) is Faraday-based;
`AnthropicReference`, the SDK oracle the specs diff it against, is on `net/http` and `connection_pool`.
Faraday middleware can wrap the second and not the first, so it cannot be where cross-transport
instrumentation lives. The model phase is the one layer at which both transports look identical
to the bench, which is why retries, cost accounting, and cache instrumentation live there.

No middleware here can interrupt what runs inside it. Interrupting arbitrary Ruby needs a
watchdog thread, which the no-threads posture rules out, so a middleware wanting to bound how long
a downstream takes can only publish a value into `env` (a monotonic deadline, say) for a
cooperative downstream to honor, and check afterward whether it was. Anything you write into a
middleware runs inside the tool's own fiber, so a non-yielding middleware stalls the reactor and
nothing can stop it: see [`docs/devs/concurrency.md`](concurrency.md).

`Agent::ToolRunner` (`lib/lain/agent/tool_runner.rb`) is where the tool phase gets driven from the
loop: `#dispatch` runs the stack with the handler as its innermost block.
The loop itself, `Lain::Agent` (`lib/lain/agent.rb`) with `Agent::Budget` and
`lib/lain/agent/loop_machine.rb`, is a `state_machines` state machine. A spec generates
[`docs/devs/agent-state-machine.md`](agent-state-machine.md) from it and fails the build on
drift. That document covers the wire's `stop_reason` handling, which this one does not repeat;
lain's own typed reasons for a *stopped ask* are below.

### Stopped asks and the prompt

`Agent::StopReason` (`lib/lain/agent/stop_reason.rb`) classifies whatever the ask raised against
its whole cause chain and answers one of `stopped`, `ceiling`, `over_window`, `stalled_stream`,
`transport` and `rejected` (a status the request itself earned, kept beside it as `status`),
defaulting to `torn` when nothing matches. That symbol is what `Telemetry::RunInterrupted` records, over the closed
`REASONS = %i[interrupted grace_expired stopped ceiling over_window transport rejected stalled_stream torn]`.
The first 2 come from Ctrl-C and the shutdown window, not from an ask. It is a
different enum from `Lain::StopReason`, which is the model's own wire-level stop.

The prompt is withdrawn only for a provably pre-wire failure. `Agent#withdrawing` retreats
the Timeline for `WindowExceeded` and `Lain::PreWire` alone, and only while that prompt is still
the head. Everything else leaves the prompt stranded: unanswered at the head, and folded into
the next ask. `Agent#prompted` cuts one user turn carrying both texts from the stranded turn's
parent rather than stacking a second prompt, and the chat says so, naming `/rewind 1` as the way
to leave the earlier one out.

A caller that wants text uses `Agent#ask!`, which raises `Response::Failed` (a `Lain::Error`
carrying the `Response::Failure` the pane prints) on any failed stop rather than returning a prose
tool call or a cut-off sentence as the answer; an actor runs the same check through
`Response::Failed.refusing` and dies with a `failed` note. It is a failed answer, not a stopped ask,
so nothing records it as torn.

The `tool_use` turn settles before any tool runs. `Middleware.settles!` refuses a turn-phase
stack whose members answer only `#call`, and `Agent#account` calls `turn_middleware.settle`, so
`Middleware::JournalTurns` writes the turn to the session file, before the usage record and
before the round's first tool starts, all inside the same cancellation-shielded commit atom. A
session killed while a tool runs therefore resumes, and no later record can cite a turn the file
lacks. That is what retired the child-only settle handles and `Bench::Session::Lineages::InFlight`.

A tool can end the turn. A result built with `Tool::Result.held` commits its round and settles the
run as `held` (`Lain::StopReason::HELD`), with the held text after the model's own, instead of asking
the model again. Every middleware that rebuilds a result forwards the flag through `Result#replacing`,
so a redaction or a withholding cannot turn a hold back into another request.

## Modes

`Lain::Mode` (`lib/lain/mode.rb`) is `Data.define(:scope, :approval, :layers)`, and the first 2
are the axes:

| axis | values | what it decides |
|---|---|---|
| scope (`mode/scope.rb`) | `checkout`, `plan` | *where* a write or a command may land |
| approval (`mode/approval.rb`) | `ask`, `auto`, `bypass` | *who* answers for a gated call |

`checkout` is the project's own working tree. It does not confine where a tool may write, but it
escalates what lands outside: a `write_file` or `edit_file` path, or the written or changed-into
path of a `bash` command, that falls outside the project root and its `related` directories is
gated and noted `outside_project`, so the judge answers it under `auto`, a human under `ask`, and
the rules under `bypass` (an unattended `ask` refuses it). The check is `Middleware::Gate`'s, made
with the same symlink-aware containment the read side uses. Reads are unchanged, and so is the rest
of the ladder.

`plan` confines the paths a tool
names (`write_file`/`edit_file`'s `path`, `bash`'s `cwd`) to a leased spike, refusing
anything else by name and pointing at `/mode checkout`. `Isolation::Spike`
(`lib/lain/isolation/spike.rb`) cuts that spike as a worktree on `lain/plan/<key>` from a commit
of the checkout's tracked state, built through a temporary index so the real index, stash and
reflog are untouched; outside a git repository `Isolation::Scratch` hands out an empty directory
instead. It is confinement, not a sandbox: a human-approved shell command's own words can
still write anywhere, because only the named location is checked.

All 3 approval levels run one ladder, and a rung above the bottom refuses under every one:
`Escalation::Triage` (argv words that name a denied path), then the rules. Under the sandbox boundary
(below) 2 rungs sit between them: the rules again, asked only to refuse, so that a remembered allow cannot
answer ahead of the sandbox, and `Sandbox::Policy`, which approves a bash call the sandbox holds and
sends one that needs a grant to the rungs below. `Approval::Ladder` is the
first-decisive fold behind both: `Escalation` builds one over its rungs per call, and the rules rung
builds one over its rules; nesting is a monoid, and `Ladder::Poisoning` runs once at the edge of each,
so a fault suppresses a later automatic allow and never a human's. A rule's allow over a broken rule
is suppressed into a faulted abstention, so the call reaches the bottom: a human under `ask`, and a
refusal under `bypass`. Under `auto` the judge is still consulted, but the edge turns its approve
into a refusal, so after a broken rule it can only deny or defer, and a defer reaches a human. They
differ at the bottom. `ask` parks on `Approval::Surfaces`.

`auto` puts `Approval::Judged` there: tier 0 first,
which sends a call barred from automatic approval, or one whose path is a credential, named,
configured, protected or malformed, to the asking rung without a model; then `Approval::Judge`,
a fresh-root `auto_approver` child bounded at 30 seconds that answers approve, deny or defer. Defer,
and a fault (an error or the bound running out), hand the call to the asking rung, which is
`Surfaces` in a chat and `Judged::Unattended`, a refusal, under `--non-interactive`. A judge fault
travels in the outcome beside the asking rung's answer, and the edge suppresses an automatic allow
below it. `bypass` takes `Escalation::Bypass` and approves what the rules left open. A launched
chat starts in `auto`; `Mode.new` itself still defaults to `ask`, and `/mode !` resets to `ask`. A
scope never changes the toolset, so a flip cannot move the tool block a prompt cache keys on.

Under `auto`, a turn of 2 or more calls that need approval has its judge requests started together: `ToolRunner#dispatch_runs` asks
the `Switchboard`'s `Approval::JudgePrefetch` to start one request per such call, with `Judged#inquiry` building the request the
judged rung would make (a bash call is previewed through its own `ParsedCommand`, so its disclosure matches the gate's). The calls
still run in order, and each reaches the judged rung as before, which takes the fetched verdict only if it is keyed by the digest of
the request it would make now; a call whose facts moved asks again, and the unmatched fetch is stopped. Nothing a verdict implies
(the memo, the journal) happens at fetch, so a call a rule settled first leaves its
verdict unused. Every unused or failed fetch is journaled as `judge_prefetch` (`call`, `used: false`), a used one after it is
awaited, and a stop cancels what is in flight and writes nothing. Only the session's own judged rung prefetches; a leased worker's
resolves programs through another `PATH`, and a child gets `JudgePrefetch::NONE`. A command rewritten before `ParsedCommand`,
including the built-in identity restoration, previews a different request and misses. A turn of 2 bash calls with a 1 second judge
went from 2.11 s to 1.03 s.

**Triage is not a shell boundary.** It reads the words of a term `Shell::Verdict` parsed, and a
verdict that abstains leaves it nothing to read, so quoted paths, redirects, globs, `sudo`, `cd /etc
&& cat shadow` and the like reach `bypass` unchecked. Under the sandbox boundary that is no hole,
because the sandbox is what holds a bash call and triage only refuses ahead of it; under the ladder
boundary (`--exec docker`, a native Mac, `--boundary ladder`) nothing else holds it. The parts of that gap the plan closed:
`Shell::Term` is a value object, `a && b` runs as a sequence without a shell (a builtin
abstains the whole sequence), and a redirect to `/dev/null` is understood. Account and sudo files
are a `Sensitivity` rule anchored at the filesystem root (`Rule.absolute`), denied for every agent
and level, and a child's reads of `/etc/passwd` and `/etc/group` are refused in
`Sensitivity::Policy::Confined`. `Middleware::RememberedDenials` refuses a requester the paths a
human denied it, and the exact calls a human or the silence rule denied, for the session; the next line the human types lifts the silence rule's.
No built-in rule approves a read. A read-only call is a sandbox call on a read-only checkout, and where
no sandbox runs it, such as `--exec docker`, it reaches the judge under `auto` or a human. `Shell::Reading`
holds the read-only word rules, and where the shell verdict abstains it reads the string itself,
accepting only leading `cd`s, plain quoting, `2>&1` or a `/dev/null` discard after a stage, and `|`,
`&&` and `;` (refused after a `cd`), so such a command still yields a term for the rules that read one
(`Approval::LeaseCommit`, `Approval::ShadowedProgram` and the config hold). `Approval::Judged::ConfigHold`
keeps a short table of readers (`cat`, `head`, `tail`, `wc`, `nl`, `grep`, `sort`, `cut`, `tr`, `rev` and a
printing `sed -n`) and the flags each must not carry, which decides whether a bash call naming
`.lain/config.rb` only reads it. What a bare name resolves to is a separate question, below.

`Approval::LeaseCommit` is the 1 rule that approves a write with no human: `git commit -m` in the clone
lease lain cut for the chat, built only where the workspace sandbox was built to hold the call. That
sandbox is the boundary: it contains whatever git runs, and the upstream hooks a commit runs still run
tracked files the chat may have edited, inside it. The rule's checks are defence in depth, refusing the
steering this lineage is known to plant: a hook, config, filter driver or env it could have written, a
repository other than the lease's own, and a clone holding a nested repository. The commit reaches the
project only through the merge coordinator's verified landing.

Shift+Tab (`Switchboard#cycle_approval`) flips `ask` and `auto` through `mode_switch`, from the
chat's own prompt (only at its prompts; a key typed ahead mid-run is dropped) or the `lain input`
pane's socket (at once, with or without a prompt open). The key is set by the user-level config's `keys` verb (`Config::Keys`).

Layers (`mode/layer.rb`) are the orthogonal, non-exclusive third member: `goal`, `notify` and `vi`.
The `auto_approve` layer and the racing `AutoSurface` it added are gone; asking a model first is
approval `auto`.

`Mode::Switch` (`mode/switch.rb`) is the live slot, and it journals only a move: switching to
the mode already in force writes nothing. The posture table, `Permits::All`/`Only`, `READ_ONLY`,
`ToolsetBuild::PosturePermits`, `Subagent::Seam#permits`, the `deny_all` gate-policy entry and
the `manual` and `accept_edits` tokens are all gone; `/mode` refuses them, and `auto_approve`, as unknown.

## Tools, tiers, and the toolset

A `Tool` (`lib/lain/tool.rb`, with 23 classes under `lib/lain/tools/`) declares 2 orthogonal
properties about itself, and both default to the conservative answer so a new tool must opt in
deliberately.

`#requires_approval?` is the tier axis, and the tiers are not a list the gate maintains. Tier
1 is direct Ruby with no subprocess. Tier 2 is an argv Array through `Lain::Shell::Out`. Neither
has a model-controlled command string, so neither gates. Tier 3 is a String command through
`sh -c`, and those override to `true`. The axis that predicts danger is whether the model
controls the command string, not read-versus-write, which is why `write_file` does not gate and
`bash` does.

**Searches list what git would show, and run off the reactor.** `grep`, `glob`, `list_files` and
`ast_search` take their files from `Lain::FileWalk`, a lazy `Enumerator` that lists a repository
with `git ls-files --cached --others --exclude-standard`, nested repositories included. A search
therefore honors ignore files, and a `search include:` glob in `.lain/config.rb` re-includes ignored
paths on purpose. `Tool::Bounds::WalkLimit` caps one walk by entries listed and bytes read, and the
result names the truncation. `Dir.glob` and `File.foreach` never yield to the scheduler, so each
search body runs inside `Tool::Offload.call`: a thread joined from the tool's fiber, killed and
joined when the fiber is stopped. `Shell::Out` terminates and reaps its git child when the thread
dies, so a stopped walk leaves no process behind. The daemon arm of `grep` is IO already and stays on
the reactor.

`#parallel_safe?` is the concurrency axis: reads only, no `Session` write-set mutation, no
process-global state. `Agent::ToolRunner#gather` fans a contiguous run of safe tools out as
sibling fibers; every unsafe tool is a barrier that runs alone, in wire order.
`spec/lain/tools/parallel_safety_spec.rb` pins the true-set and false-set to equal the shipped
toolset exactly, so a new tool must choose or fail by name, and
`spec/lain/tools/parallel_commutation_spec.rb` proves the claim those tools are making: every
unordered pair of the 10 non-spawning safe tools runs in both orders, each order as 2 single-use
responses back to back, and the `tool_result` content, the `is_error` flag, and the `Session`
read-set all agree.

Both orders are serial by construction, because a run of 1 is never gathered.
Comparing 2 gathered fan-outs would be a timing probe that proves nothing. The reasoning behind the
barrier semantics, and the rejected subset-first alternative, is in
[`docs/devs/concurrency.md`](concurrency.md).

`Toolset` (`lib/lain/toolset.rb`) is a frozen `Enumerable` whose `#only` and `#except` return new
attenuated sets. That is the whole authorization model: possession is the authorization, and
`toolset.only(:read_file, :grep)` is a capability, not a permission check. `Tool::SpawnPolicy`
packages an attenuation for a named `Role`, resolved through `Role::Catalog` so a role's tool set
cannot drift between its definition and a spawn site.

Two Toolsets are `==` when their canonical schema bytes match. The digest is computed eagerly in
`#initialize`, since the object freezes itself on the next line, and it is *schema* equality rather
than behavioral equality: 2 tools with identical schemas and different `#perform` bodies compare
equal, which is the equality prompt caching already lives by. That equality is what let the
[attenuation](glossary.md#object-capability-attenuation) laws be stated at all:
`spec/lain/toolset_spec.rb` includes the `"an attenuation"` group over `#only` with `#except` as its
dual.

The security reading
sits in `toolset.rb`'s doc comment where a reader meets the operations: a capability once dropped
cannot be regained by the holder, there is no join, and union exists only at construction, below the
trust boundary, in `Tools::Subagent#child_union`. Monotonicity is what makes that checkable, and it
is bounded by the request rather than by the receiver, over the surface that actually authorizes
a call (`#fetch`, the one message `Agent::ToolRunner` resolves a call with, and `#include?` beside it)
rather than the surface a reader looks at.

The 2 spawn postures are 2 enforcement semantics for one attenuation, and a bench comparison of their
cache economics is valid only if they agree on everything else.
`spec/lain/tools/subagent_posture_equivalence_spec.rb` pins that: identical delivered `tool_result`
blocks over allowed calls, and one designed divergence on a disallowed one: `:schema` never renders
the name, so `Toolset#fetch` raises with nothing journaled, while `:handler_union` renders the union
and `Middleware::RefuseUnpermitted`, in the child's tool stack, answers an `is_error` result and
journals a `refused` record. Under
`:handler_union` the rendered schema does not determine the capability set: 2 children with different `only` sets render byte-identical tools
blocks, which is what makes the sibling cache sharing the posture exists for possible.

**A chat's child is told its own working directory**, at the end of its role tail, after the cache breakpoint.
Its segment 0 is the child form of the system render, whose environment block says the directory is stated after
the role instructions, so 2 siblings in different leases or worktrees still share segment 0 byte for byte. The
main agent's render is unchanged.

Every tool result has a static byte ceiling, and they are one table rather than a constant
per tool: `Tool::Bounds::CEILINGS` (`lib/lain/tool/bounds.rb`) maps all 16 result-returning tools
to the same `RESULT_BYTES` of 16 KiB, measured on the bytes the model sees. The number is sized
to the smallest local window, not to a model: at the worst measured density one result is about
40% of a 32k window.

The same file holds the 5 bound *shapes* a tool chooses between:
`Enumeration` (a row cap with an in-band notice), `Fill` (byte-bounded rows with a trailer),
`Artifact` (refuses whole, no payload), `Handback` (hands the overrun back for a caller or a
human to decide) and `Spilled` (keeps the whole in a file and hands back a head that says how
much of how many bytes it shows and where the rest is). A clipped head alone reads as complete;
one whose last line names the whole and its path cannot, so `Spilled` is the one shape that
shows part of a whole artifact. `web_fetch` is measured on the readable text its nokogiri
converter produces rather than on the markup; `raw: true` asks for the markup instead.

`Tool::Spill` (`lib/lain/tool/spill.rb`) keeps those files under
`$XDG_STATE_HOME/lain/answers/<project_hash>/`, built once per session by `ToolsetBuild` and
swept when a session starts: files over 7 days old, and any `.pending` file whose writer no
longer holds its lock. `bash` tees both streams into a pending file (mode 0600, flocked, capped
at 5 MiB) through its live sinks, and `web_fetch` streams its readable text into one, lifting
the converter's 16 KiB stop only when a spill is wired. A `bash` spill is kept only after
`Middleware::WithholdAutomaticOutput` has scanned the whole of it, read from the descriptor the
tee wrote to rather than by name; a withheld or unreadable spill is deleted. With no spill
(`Spill::Null`) both tools refuse over the ceiling as before.

A subagent's answer over the 16 KiB ceiling is first summarized by the child itself
(`Tools::Subagent::Answer`). If the summary is also over the ceiling, empty or cut off, or the
summarizing ask fails, the same `Tool::Spill` writes the whole answer (and any finished summary)
to the answers dir, and the parent gets a pointer naming each path and size. An `answer_bounded`
record says `spilled` and gives the path. `BoardBuild` hands that dir, keyed by project, to
`ToolGuard::Inputs#answers`, so a leased parent may read it. Only a spill that cannot be written
falls back to the refusal floor.

When an Agent is given one, a tool round's results are also bounded as a whole, by
`Tool::RoundBudget` (`lib/lain/tool/round_budget.rb`): the policy builds a budget each round from a
`Tool::Room` (the Agent's window, the last turn's usage and the reply ceiling), less
the reply reserve. The reserve is `ReplyReserve.tokens`, `min(ceiling, max(min(4096, window / 4),
window / 8), window / 2)`, the one figure `Compaction::Need` and `Review::Critique` also read, so the
compaction trigger and the round agree on every window. `Agent::ToolRunner` applies it in call order, a torn round included. A repeated result is
answered "same result as call <id>" when that is shorter, a rerunnable read past the budget is an
error result (so it does not count as read), and when anything was shortened a `round_bounded`
record names the turn and what was delivered, deduplicated and withheld. A chat always runs the window policy with dedup on; `--round-budget` and `--round-dedup` no longer exist.

`Tool::Input` (`lib/lain/tool/input.rb`) is ActiveModel: one field declaration yields both the
JSON Schema the model sees and the local validation, so they cannot diverge, and coercion is
free. Its validations check shape, not safety; the file's header comment says so, because
they read like security controls and are not.

`Tool::Contracts` (`lib/lain/tool/contracts.rb`) is design-by-contract in the Eiffel sense, and
it answers a different question than the Tool does: the Tool says what a capability *is*,
Contracts says what must be true around using it. The motivating case is `edit_file` requiring
"this file was read this session", an invariant the tool depends on but does not establish, and
one a free-form `bash` tool structurally cannot express. A violated predicate raises. `Tool#call`
is what runs validate → preconditions → `#perform`, which is why subclasses implement `#perform`
and never `#call`: routing through the public entry point is what makes the contract and schema
checks unskippable.

### Triaging a bash command

`Shell::Parse` (`lib/lain/shell/parse.rb`) reports what tree-sitter's bash grammar saw, and just
as importantly what it did not; `Shell::Verdict` (`lib/lain/shell/verdict.rb`) reads that report
and answers one question: *is this command syntactically literal and fully understood?* It never
answers *is it safe*. An allow hands over a term (`[["grep", "-r", "foo", "."], ["wc", "-l"]]`) and
deliberately not the original string, because re-running an accepted string through `sh -c` turns
every parser/shell disagreement into a live bypass. `Shell::Pipeline` runs that term through
`Open3.pipeline_r` with no shell anywhere.

Under the ladder boundary this decides every bash call. Under the sandbox boundary the sandbox holds the call,
and the same parse, carried once per call by `Middleware::ParsedCommand`, feeds triage, the leave check and the
secret-path check.

Parse carries 3 independent signals:

1. Broken: an ERROR *or* a MISSING node, in one query. `has_error()` alone was measured
   letting `")"`, `"def"`, `"1 +"` and `"[1,"` through as silent zero-matches.
2. Uncovered bytes: every non-whitespace byte must sit inside a span the parser recognizes.
   This is the signal that does not depend on the grammar admitting a mistake: tree-sitter-bash
   #315 parses `$FOO/$BAR/` into a corrupted `command_name` of `"$FOO/$"` with zero ERROR and zero
   MISSING nodes, and only the swallowed `$` at byte 5 gives it away.
3. Kinds and separators: the vocabulary a verdict allowlists over.

Coverage is not a "compound syntax cannot hide here" guarantee. tree-sitter-bash does not
model `time` as a keyword, so a leading command word the grammar does not know degrades its whole
tail to plain `word` nodes in an ordinary `command`: `time { echo PWNED; }`, `time if true; then
ls; fi` and `time rm -rf /tmp/x` all reach full coverage with the blandest possible kind set, and
the last of them execs faithfully.

Swept as a leading token, 12 reserved words reach
covered-and-unbroken (`}`, `coproc`, `do`, `done`, `elif`, `else`, `esac`, `fi`, `in`, `then`,
`time`, `]]`); `coproc` is benign only because no such binary exists, where `/usr/bin/time` does.
Nor is it only the leading stage (`echo hi; time { rm x; }`, `ls | time rm x` and `true && time
rm -rf /tmp/x` are all fully covered), so a name check reads every stage's `argv.first`. The
residual risk is therefore a *program name*, which is a judgement, and it lives in Verdict's
`PROGRAM_RUNNERS` denylist rather than as a "suspicious leading word" heuristic in the parser.

The reconstructed argv is the tree's word splitting and none of a shell's interpretation, so 4
things belong to whoever executes it: quotes survive verbatim (dequoting is interpretation); a
redirection is an argv term inside the command node and is dropped outside it (`echo a >b c`
yields `["echo", "a"]`, and only `kinds` reporting `redirected_statement` tells you `c` is gone);
a heredoc body is blanketed rather than tokenised; and a NUL byte parses clean into an ordinary
word, which `exec` then refuses.

Verdict's 3 tiers are node kinds (an allowlist, never a metacharacter denylist), program
names, and word text: a glob, a tilde, a brace and a backslash have no node kind at all, so
`rm *` parses identically to `ls -la`. There is a fourth thing to count: tree-sitter-bash lexes a
newline as whitespace, so `echo hi\nrm -rf /tmp/x` arrives as 2 stages and an empty separator
list. Reading separator texts cannot see it; N stages against N−1 pipes can.

The one expansion a term performs itself is a word that is `~` or starts `~/` with nothing else
that expands. It becomes the HOME the chat lends every bash child, and the term runs that argv
with no shell, so the path every approving rung judges is the path that runs. The exception is
`--exec docker` for a pipe or a discard: the docker arm refuses the term, so the model's string
runs as `sh -c` in the container, whose HOME is its own; the container keeps host files out, so
nothing leaks. `~user`, `~+`, `~-`, a quoted `~`, and a `~` past a word's start or after `=` still
abstain. An expanded word gets no pass of its own: a bare `~` and `~/../../etc/passwd` are still
refused by the root check, and `~/.ssh` by triage.

`Shell::Named` reads the same parse for a different question: which paths a command names. It is a
lister and not a classifier. It resolves each word past the program against the directory its stage runs
in, so an approval rung can ask about the files a `bash` call touches rather than about its `cwd`. A bare
word counts as a path too, because a word that is no file costs a false positive and a file skipped would
be a bypass. `Named.from` takes a parse a caller already holds, and `Middleware::ParsedCommand` carries one
parse per call to every reader (`ParsedCommand::Absent` answers an empty, non-opaque lister for a tool that
has no command). `Shell::Stages` stays beside it for the callers that need each stage's argv and directory.

Two short lists say more. `Named::Writes` lists the programs whose point is writing, and marks their
destinations, and every word when an option it cannot place might take a value. `Named::Recursive` lists the
programs that read a whole tree and puts `<root>/**` on each root, or on the cwd when none is named. A
program on neither list writes nothing here and reads only the words it was given. A thin check for git
commands that throw work away stays, and a git read is told apart so that its history counts as read.

The lister fails closed. The command is opaque, and a consumer that parks on opacity parks on it, when the
parse was not fully read, or a word holds an expansion, a quoting form the lister does not undo, or a
backslash; when a `cd` might not bind the stages after it; when an option names a directory; when a `..`
follows a name a link could redirect; or when the program runs other programs (a shell with `-c`, an
interpreter given code, `find` with an action, a wrapper). A bash call that names no command is opaque too
(`Named::UNREADABLE`). An opaque call counts every literal word and redirect target as read, so a secret
named inside a loop or an inline program is still seen. Under the ladder boundary and `--exec docker`
that means more searches ask than a per-program table would have let through. Under the sandbox boundary
the lister feeds the leave check and the secret-path check only, and the box holds what the words do not
name. `Exec.child_env` scrubs `CDPATH`, so a `cd` lands where the lister resolved it.

A word the lister does not list can still hand its words on. `bundle exec X` (and `bundler exec X`) is read as X with an
untrusted name: X's `Named::Recursive` roots and its read of the directory it runs in still count, as reads. A program no
list names (`uv run grep -r KEY .`) is read once with every word plain, and again from each later word whose last path
segment names a runner or a recursive reader (`/bin/sh`, `./grep` and `bin/rg` count; a bare `.` does not), as an untrusted
inner command. The readings are kept apart: `Named#opaque?` is true if any is opaque, `Named#plain_opaque?` only if the
plain one is, and `Named#wrapped` holds each inner reading's paths, opacity and words. Nothing an inner reading names is
marked written, and a writer's name alone (`tee`, `install`) is never taken for a program. Under the ladder boundary and
`--exec docker` this parks more (`echo sh` is opaque like `sh`, and so is any listed program name a program is handed).
Under the sandbox boundary the secret-path check asks about a wrapped reading's opacity only when that reading's own words
name a secret, so `uv run sh -c 'cat .env'` asks as `sh -c 'cat .env'` does, and `dotenv -f .env run sh -c 'npm start'`
does not. The check judges each call's secret candidates once, pairs each word only with its own stage's directory plus
the root and cwd, and resolves each directory once per call (`Landing.of` with a per-call memo), so a long `cd` chain stays
linear. Limit: where a wrapped reading is opaque, its program text (`sh -c .env`) is only a guess, so with the secret file
absent from disk the call is not asked about, exactly as the direct spelling is not; once the file exists it asks.

### Bounding a bash call: the sandbox, and the ladder where it cannot run

A program name is not an identity, and a command's words are not its reach: `PATH` is inherited, a script
reads what its words never name, and a parser can read a string wrongly. So a bash call is bounded by what it
can reach when it runs, and the arm `--boundary` picks where that bound lives. `sandbox` is the default on
Linux. `ladder` holds where the sandbox cannot wrap the run, which is `--exec docker` (the container is its
boundary and no bwrap wraps it) and a native Mac with no bwrap; `CLI::BoundaryPin` sets it there and refuses
`--boundary sandbox` for either, and `--boundary ladder` asks for it anywhere.

**The sandbox.** One `Sandbox::Unit` per chat (`Sandbox::Units` adds one per lease, found by the env a lease
hands its children) builds the box. `Sandbox::Exec` decorates `Exec::Local`: the inner exec keeps the
deadline, the group kill and the capture, and each stage is prefixed with the bwrap argv that `Sandbox::Argv`
folds from the unit's parts in the one order `Sandbox::Parts.standard` fixes, a later bind shadowing an earlier
one at the same path. The checkout sits at its real path and the rest of the home is absent, not masked, so a
probe for a key finds nothing to name. Each secret file the session's path policy names in the checkout is bound
over read-only with decoy bytes, an empty file or a Rails key's stand-in (`Sandbox::CheckoutSecrets`, over
`Confine::MaskList`, `Confine::Decoys` and `Sandbox::DecoyFiles`; `Sandbox::Granted` does the same in a related
directory), and nothing new is asked. A tracked file whose bytes are the blob the index held when the first unit
over the checkout started is left as itself, since its bytes are in git's objects anyway and a project's
committed test keys must read as themselves. The record is taken again when the index or HEAD moved between
calls, so a human pull or commit is seen, and never from a move made during a call, so a call cannot confirm a guess
by staging it. An untracked, ignored or edited tracked secret is decoyed, and so is every
hard link of it in the checkout, found by inode with `find`, so a link the listing does not hold (one in a pruned
tmp, node_modules or .venv directory) is decoyed too; a link outside the checkout, or one `find` cannot reach,
fails the call closed and names the file. The list is asked as each call is armed, so a secret made after launch is covered from the
next call; one made during a call, or between the arm and the spawn, reads as itself in that call, a race
accepted as the cost of asking once per call. The part comes last, and binds the shallowest directory between
the checkout and a decoy over itself, so the decoy cannot be moved off its file; in a lease's overlay the decoys
are a read-only layer of the overlay instead (`Sandbox::DecoyLayer`), and the copy-back leaves out every decoyed
path and any copy of a non-empty decoy's bytes. A read gets the decoy. A write to one is refused, and noted when
the shell's error names the path; a command given as a string that names one is told it reads as a decoy.
`Confine::DecoyGuard` keeps a decoy out of git's index as on the ladder, guards a repository the call makes at
the settle, and pads an edited tracked secret's decoy to its blob's size so status and diff stay clean (`-diff`
keeps a diff from printing it), so the length of a tracked secret is visible in the box. Its own git on the host
reads no user or system config, runs no hooks and reads no attributes, and blanks every filter the repository's config defines, so no
filter the call writes runs over a secret. A branch switch that moves HEAD past an edited secret is named with
both heads and no command, since the file on disk holds edits a checkout would discard. Not covered: a secret file the list leaves out (below the top
level of a tmp, vendor, target or node_modules directory, and in a .venv, venv, __pycache__, .tox, .mypy_cache or
.pytest_cache directory), and a tracked, staged or stashed secret's bytes in git's objects. The in-process tools
still read the real file, gated by the path policy. The host's toolchains are bound read-only where they really
are, found by reading
files and never by running rustup or mise. A project's package caches are seeded privately per project. The
host environment reaches a command only by name (`env pass:`, `LAIN_ENV_PASS`). Git runs with a pinned
identity, the git dir's hooks and config are bound read-only, and the files that run later as the human
(`Sandbox::RunLater`: CI and agent config, hooks, `.envrc`, toolchain files, git's own hooks and config) come
last and read-only, so a write to one is refused and journaled as a leave request and never a silent plant. A lease's calls write into an overlay that is copied into the lease when the call ends, or
kept for undo. Only bwrap with user namespaces and a private network are required; Landlock and seccomp
through `lain-fence` are extra layers that `Confine::Probe` journals as `capability_degraded` when missing. A
box without the required ones builds no sandbox: bash refuses with `lain doctor`'s 2 fixes, or asks the
human per call under the user's `boundary host_ask: true`, and the in-process tools keep working.

There is no network inside the box. The only way out is the proxy (`Sandbox::Proxy`): a CONNECT server that
the unit keeps, reached from the box over a Unix socket made per call and a forwarder inside, which sees host
and port and nothing else. Under
it sits an address floor that resolves a name once and passes only a public address. A host a lockfile at
`HEAD` names among the fixed registries is admitted and journaled; any other host is a first contact, and who
answers it follows the approval level: the judge for a host the human named under `auto`, the human under
`ask`, nobody under `bypass` (allowed for that call, never written as a grant). A host that first appeared in
tool output, or an IP literal, is the human's at every level. `web_fetch` goes through the same admission.

**The leave request.** A bash call needs nothing the box holds. What it needs beyond the box is a leave:
`Sandbox::Decision.leaves` reads the parsed command, the root and the home, with no other input, and lists
each as a kind (`danger`, `device`, `write`, `install`, `host`) and how long its answer lasts. A `danger` leave
(the closed list `Sandbox::Danger` names) is asked every time. A `device`, a `write` outside the box's own
writable places and an `install` into a toolchain home hold for the session once granted. An empty list does not
mean the call is allowed: the box refuses what it does not mount, and an opaque call needs no leave for being
opaque.

`Sandbox::Policy` is the rung that reads the list. A call with no leave, or whose leaves are all held, is
approved with nothing parked and no judge request. A call with a leave it does not hold goes below: a
session-scoped leave to the rungs below when a person is at the terminal (the judge under `auto`, a person
under `ask`), otherwise to a human, and a `danger` leave or any call this rung cannot decide to a human at
every level; with nobody to ask it is refused and told so. A call that stays inside but names a secret path and writes it, names a host or runs a network
program is asked about as well (`Sandbox::Policy::Secrets`), since the box masks what a plain read prints and
not where the bytes go. A lineage that holds a tripwire mark may only be answered by a human. The answers are
`y`, `y once`, `n [note]` and hold on every surface; a `y` takes the one grant the row names, and a judge's
allow holds for the call it was given.

**The grant file.** A grant is a line of `grants.ndjson` in the project's state, appended and fsynced under a
lock and never edited (`Sandbox::Grants`): `id`, `kind`, `subject`, `requester`, `at`, `by`, and a revoke is
`{revoke: id}`. Every chat of the project reads the one file, re-parsed when its mtime moves, and a revoke
bites at the next read, the proxy's next request included. `lain grants` and `/grants` list and revoke. The
`grants` config verb adds hosts and devices that are read from config and never written to the file; a
project's own config adds only `always_ask` rows unless the user's file says `project_grants: true`. A grant covers the requester that asked and the
requesters below it, so the chat's own agent holds for every child and a child's grant covers that child alone.

**The tripwire.** `Tripwire::Marks` folds the journal per lineage into 4 marks that never decay
(`touched_secret`, `foreign_target`, `leave_refused`, `host_run_write`), and a child starts with its parent's.
`Tripwire::Response` is a function of the set alone: `touched_secret` makes a lineage human-only, and
`touched_secret` with `leave_refused` or `foreign_target`, or `host_run_write` with `foreign_target`, pauses it.
The older `Tripwire::Ledger` still scores signals per requester and writes a `tripwire` record for each; under
`--tripwire stop` a seeded signal (`Tripwire::Stops::STOPPING`, today `refused_exec` alone) past the hard stop
stops a subagent and pauses main, or stops all, and `Middleware::TripwireStop` refuses a stopped requester's
calls and holds a paused main's for a human. The stop fails closed: an honest refused exec trips it.

**What is journaled.** Each call writes one `exec` record when it ends (`Telemetry::Exec`): a `plan` of what was
decided and set up before it ran, and an `observed` of what it did. A call that went through a leave also writes
`leave_requested` (kind, subject, whether it was refused, what the model was told), a park writes `park` and its
answer `answer`, and the journal stamps each with the `call_id` of its call so a reader joins them on it. A
call the human let run bare under `host_ask` carries `sandbox: none` and the reason.

**The ladder, where the sandbox does not run.** The ladder bounds the call by what its words name. A
`Shell::Verdict` of the parse says whether the command is literal and fully understood, `Escalation::Triage`
refuses a term whose words name a denied path, the rules and then the judge, a human or `bypass` decide, and
nothing but the words and the box below holds what the command does. On Linux with `--confine workspace` an
allowed call runs as `Exec::Sandboxed` over `Exec::Local` under the `workspace` profile (`Confine::Profiles`:
bwrap with a read-only root, a private `/tmp`, the session's secret paths masked, then `lain-fence`'s Landlock),
except a human's allow that was not contained or took the `unconfined` grant, which runs traced: watched and
journaled and not confined.
`--confine off` builds none, and a
box lacking bwrap or Landlock builds none and says so at startup. `--exec docker` is not wrapped at all.
A stage is resolved before it runs (`Shell::Executable::Resolver`, one per session, wrappers unwrapped) to a
frozen `Shell::Executable`: the resolved path, its realpath and link chain, the later `PATH` hits it shadows,
the anomalies in the environment (`empty_path_entry`, `relative_path_entry`, `project_path_entry`,
`exported_function`, `ld_preload`), a class (`system`, `user`, `project` or `unresolved`), whether this lineage
wrote it (`fresh`), and the files it will run (`run_files`). Under `--judge-facts facts` the judge sees them and
`Shell::Executable.bar` defers a judge approval over a fresh or unresolved stage, run file or anomaly;
`Approval::ShadowedProgram` names a program that shadows a system one in the park row; and the written-code check
of `Approval::ToolGuard::LeasedPolicy` and `Approval::LeaseCommit` read `run_files` to refuse a leased run that would
execute what it wrote. The child env drops `LD_PRELOAD`, `LD_AUDIT`, `BASH_FUNC_*` and `CDPATH`
(`Exec::ChildEnv`) so an exported function never reaches the shell; naming `BASH_ENV`, `ENV`, `SHELLOPTS`,
`BASHOPTS`, `PS4`, `PROMPT_COMMAND`, `LAIN_CHAT_RESTART`, `LD_PRELOAD`, `LD_AUDIT` or `BASH_FUNC_*` in a pass
list refuses the launch, and `LD_LIBRARY_PATH` is dropped too and passed only by name (`LAIN_ENV_PASS`).

Under `--exec docker` the file that runs is in the image, so `Exec::Docker::Resolver` answers from the
image's own files. Every call asks `docker image inspect` for the ID, `Config.Env` and `Config.Entrypoint`
of the tag (never memoized, so a rebuilt tag applies to the next call), and `docker run` starts that ID.
The files come from `docker create`, `docker export` and `docker rm`, read as tar headers with nothing run
in the image: the `PATH` directories' children, every link hop and every ancestor directory, cached per ID
at `$XDG_CACHE_HOME/lain/exec-images/v1/<id>.json`. The inspect and the create get 5s each, the export 60s
and the rm 5s; `#listing` has no deadline of its own, so the first call on a new ID can wait for all
3. Each ID journals one `exec_image` record (tag, ID, whether it was listed, why not).

Docker mounts the project and the cwd's realpath at themselves and runs in that realpath. A path under a
mount is answered by the host (`Shell::Executable::MountedStat`), any other by the listing (`ListedStat`),
and a relative link with `..` resolves parent-first as the kernel does. An image path is `system` because
no call can write the image (`writable?` is false) and is never `fresh` because every call starts a new
container; only a mounted path can be either otherwise.

Three fallbacks leave every stage `unresolved` with the `container_backend` anomaly
(`Resolver::CONTAINER`), so the call goes to the judge or a human: an inspect
that names no ID, an image declaring an `ENTRYPOINT` (the argv goes to it, and the listing cannot say what
that runs), and a listing that failed. A failed listing prints a notice on the first docker bash call
that meets the image, once per ID; the launch prints nothing. A timeout or a bad tar is cached on disk and
remembered in the process, so its notice names the cache file to delete and says to relaunch. A refusal
is remembered only in the process and has no file.

The arms, recorded in the session header's `arms` key when on (`CLI::Arms`):

| Flag | Values | Default | Switches |
|---|---|---|---|
| `--confine` | `off`, `workspace` | `workspace` | whether the ladder boundary runs an automatic allow in the `workspace` profile; the sandbox boundary does not read it |
| `--tripwire` | `observe`, `stop` | `observe` | the ledger, always attached; `stop` adds the stops |
| `--judge-facts` | `off`, `facts`, `request` | `off` | facts and the bar; `request` adds the human's last line |
| `--judge-denials` | `off`, `escalate_only` | `off` | what the judge's denials do |
| `--judge-history` | `off`, `calls`, `calls_and_grants` | `off` | tells the judge the lineage's last 6 calls (masked summary, outcome word, seconds, any refusal), and with `calls_and_grants` the chat-wide leave grants, never a call's output |
| `--boundary` | `ladder`, `sandbox` | `sandbox` | `sandbox`: every call runs in one workspace sandbox. `ladder`: the approval ladder bounds each bash call, and is the value `--exec docker` and a native Mac are pinned to |

`Arms::SETS` is the one table of arms and values; `OFF` and `UNSET` derive from it, and callers ask predicates (`sandboxed?`, `tripwire_stops?`, `judge_requests?`, `judge_history?`, `judge_history_grants?`, `sandbox_boundary?`) rather than compare values.

`qa-lain bench arms` defaults `--confine` to `off` (it takes `off` or `workspace`) and runs no tripwire: the bench builds no ledger, so its `run_arms` record leaves the key out.
The env scrub is not an arm: it runs in every session.

**Per-call gates run once per round or once per change, not once per call.** A `Tool` answers `side_effects?` (true unless it says
otherwise; the read tools say false), and `Agent::BeforeEffect` is the list of hooks `ToolRunner` runs after approval and the
toolset identity check, just before a call with side effects runs. A raising hook answers an error result and the call does not run;
a child's agent gets the same hooks through `Subagent::Seam`. The first hook primes the round's snapshot: `ToolDelivery#perform`
arms the round (`SnapshotSlot#arm`), the first prime stages the shadow-git baseline once under a lock that sibling fibers wait on,
and a prime outside an armed round does nothing. A round that cannot write therefore stages nothing, and `/undo` finds nothing in
it. Bash primes through `Exec::Priming`, wrapped around any exec no sandbox bounds (`--confine off`, the docker backend, a box whose sandbox
degraded) and, for the ladder's `Sandboxed`, around its profiles, which skip the prime only when the chosen profile is confined and none
of its write directories is at, under or above the slot's root. Under the sandbox boundary the exec is `Sandbox::Exec`, primed like any other, except that a call whose
context asks for a read-only checkout stages nothing. The
inputs of a call's secret handling are kept between calls, each by checking its own stamps on every ask, with no plan object
carried from approval to run: `Confine::MaskList` lists the project again only when a directory under the root, the git index or the
root's own `.git` moved (a stamp inside the clock's racy window counts as moved); `Secrets::Remembered` keeps a built secret set
while the child environment, the history's ref stamps (`HistoryLiterals::Fingerprint`, stat stamps rather than hashes) and a digest
of the decrypted credential leaves are unmoved; and `Sensitivity::ScanInput` carries the regions found in an output, so the layers
that scan it share 1 detection. Every git call over the project root goes through `Isolation::WalkedCheckout`, which passes
`--git-dir` and `--work-tree` for the repository the walk found, because git reads `core.worktree` and `core.bare` from a config the
workspace may have written; a scan in `walked_checkout_spec` names the few sites that deliberately do not (the clone a lease cuts, which a pin would break, and
those that open a git directory or a lease's own clone). On the ladder `Confine::DecoyGuard` hardens its own host git the same way
as in the box (no user or system config, no hooks, no attributes, every filter the repository defines blanked), guards a
repository the call makes, writes `-diff` and quotes a path that is not plain in its attributes lines, and gives the `SWITCHED`
and `SWITCHED_HELD` notes after a move of HEAD. A git older than 2.42 runs the guard's index writes without `--attr-source`,
which the other layers make safe, and journals that once per unit.

## The secret boundary

The split is forced by *when the answer is available*: a path classifier can answer before a file
is opened, a region detector cannot until it has the bytes. So there are 3 places, and
tier-1 `read_file`/`grep`/`glob`/`list_files` check nothing themselves.

A file, or a directory below the root, whose name names a secret is gated for every reader. The
words are `pass`, `passwd`, `passcode`, `token`, `private` and `auth`, each its own word in the name
(a separator or a lower-to-upper step such as `dbToken` starts one), plus `api key`.
Four longer words, `secret`, `password`, `credential` and `apikey`, also match at the end of a longer
name (`mysecrets.txt`, `1password`), since few ordinary words end in them. So `vault-pass.txt` and
`api_keys.txt` gate, and `AUTHORS` does not. Source and markdown files are excepted, by extension
(`.rb`, `.erb`, `.py`, `.ts`, `.vue`, `.go`, `.rs`, `.md` and the like).

Known edges: `dbPasswordFile.txt`
passes, because `Password` is neither at the end nor alone, and `libsecret` gates; a bare `pass` also gates compiler-pass files such as `*_pass.mlir` and `hlo/pass/`, by ruling. With no root the base
is cwd, and a call that runs in a checkout outside the root (a leased worker, `/mode plan`) also counts
the names below that checkout. A survey counts the directory names below its own root, wherever that
root lies. An ancestor of a base never counts, and an exemption that lifts a name is counted against
the rule.
Such a file enters a survey masked whole and stays masked there; a file gated by its shape
(`.env`, `*.pem`) keeps region masking and release.

**A session has one set of read roots**: the answers dir, and the epic home when `epics_home` is `:xdg`. `CLI::Wiring::BoardBuild.read_roots` builds them once, and `Sensitivity::Policy.new(read_roots:)` lends them to every agent of the session, children included. So a read there needs no approval, while a write there still counts as outside the project. A write there still counts as outside the project, and a bash command that reads there runs in the sandbox, where the session's secret paths are masked.

**Under the sandbox boundary a bash call meets the secret paths in the box, beside the 3 places below.** The home is
absent and each secret file in the checkout that git does not hold as the blob recorded
at start is bound over with decoy bytes at every call (`Sandbox::CheckoutSecrets`); a tracked, staged or stashed
secret still reads through git's objects.
`Sandbox::Policy::Secrets` still asks about a call that names a secret path and writes it, names a host, or runs
a network program, because the box masks what a plain read prints and not where the bytes go.

`Policy` judges a path twice before the call runs: as the call wrote it, and where it lands
(`Landing.of`, resolved against the call's own worker cwd, so a worktree or `/mode plan` moves the
base with it), and the stricter verdict wins. A link's name says nothing about what it opens, so
`notes.txt -> ~/.ssh/id_rsa` is refused like the key itself. A dangling link is judged where its
target would be created (`Landing.eventual`), since a write through it creates that file, and is
at least gated as malformed; a landing that cannot be resolved at all (a loop, an unreadable
directory) is gated as malformed, never raised.

The filter judges each listing row the same way,
because a walk follows a linked base, and the oracle and the human prompt are shown
`name -> landing` whenever the 2 differ. `Sensitivity` itself stays lexical: the filesystem is
asked by `Policy` and, for the links a survey walks, by `Survey::Walk`, which classifies a link's
name and target itself.

| where | object | question |
|---|---|---|
| gate on the effect | `Sensitivity::Policy` | may this call happen? |
| filter on the result | `Middleware::WithholdSecretPaths` → `Sensitivity::Filter` | which rows may the model see? |
| mask on the content | `Middleware::RedactSecretReads` → `Sensitivity::Masking` over `Sensitivity::Spans` | which bytes may leave? |

`read_file`, `grep` and `ast_search` are the readers of the mask step. A `grep` or `ast_search` result
is scanned row by row; a detected region the ledger has not released for that file is masked in place
(`<redacted:N>`), nothing parks, and the result ends with a trailer saying how many rows were masked and that
`read_file` on the file asks for their release. A row scan never marks a file declined, so a file masked by
a search still parks on its next `read_file`, and a PEM body lain does not already hold, which cannot be detected one line at a time,
is not masked there. The journal records each masked file as `search_redacted`, not `source_masked`: replay
folds every `source_masked` into the masked read-set, and a search reads no file whole. `ast_search` rows
under a secret path are withheld by `WithholdSecretPaths`, as `grep` rows are.

A `memory_read` result is masked by the same step, body only, with no release: the author line is lain's own and
the body goes through the region detector plus the session's secret literals (`Sensitivity::TextMask`), nothing
parks, and a trailer says the item cannot be released; it counts the regions masked now and, when the body already held
`<redacted:N>` placeholders, how many were already redacted, since masking a placeholder again is the identity. A whole `blake3:<64 hex>` token is lain's own lineage
digest and stays unmasked. The clerk's read goes through the same mask. The session remembers each item it read
masked, and `RefuseSecretWrites` refuses any `memory_write` to that id for the rest of the session, placeholder
or not, so a masked read cannot overwrite the real values.

A new item holding a `<redacted:N>` placeholder is
allowed: the placeholder is a slot whose bytes are already gone, so writing it loses nothing. The refusal is
journaled as `decline:masked read`. `improvement_write` is append-only and not
checked. Each masked memory read journals `source_masked` (kind `memory`, the item id and a region count, never bytes), and
`SessionRecord::Replay` folds it back with every masked file, so a resumed or forked session refuses the rewrite
too. The journaled
`memory_loaded` copy stays raw, because masking it would move the item digests every `memory_root` check and
replay reads.

A `bash` result is masked by the same step, with no release. `Sensitivity::Literals` is where a literal is chosen:
the values of secret-named variables, plus, for each variable `env pass:` hands the command, the regions
`Sensitivity::Regions` finds in its value (a DSN gives its password, so the password is masked printed alone while
`RAILS_ENV=development` lists nothing).

A passed name ending `_URL`, `_URI` or `_DSN`, or holding `DATABASE`, or `CONN` or
`CONNECTION` followed by `_` or the end of the name, also lists each token `Sensitivity::RustShapes.decider.hinted_each?` accepts, asked in 1 batch for all the names a spawn passes: 16 characters or more,
lower, upper and a digit, 3.5 bits per character, or hex at 3.0. Nothing under 8 bytes is listed. Limits: a value the
detector reads whole (`Password=pw;Database=x`) lists that run, so the password printed alone is not masked, and a
passed name that is not hinted gets no relaxed bar. Only passed names are scanned, never the kept ones. A masked
result journals `command_redacted` with a count of regions, never their bytes.

What reaches the session file follows from that. A lent secret is masked in its plain and `KEY=value` spellings,
as a placeholder. Its base64 and hex spellings are caught only because a long encoded blob looks like a
credential, and then the whole output is withheld; a short secret (13 bytes in the spec) in base64 is not caught
and reaches the session file. A reshaped secret (reversed, split across lines, rot13, partial) reaches it too: the
mask catches an accidental print, not an exfiltration. `spec/lain/seams/secrets_at_rest_spec.rb` pins each
limit, so a fix flips it on purpose.

The live display gets the same mask, by the boundary (`Sensitivity::Display`): `Effect::Handler::Live` puts the
chat's display on each invocation, and it feeds each output stream through a `Sensitivity::TextMask::Stream` over
the same `Sensitivity::Secrets` the result masker reads, both streams drawing on 1 numbering per call (the model's
copy numbers by position in the result, a second numbering), so the chat pane and `lain://journal` never carry the
raw bytes; past about 1 MiB the live display stops with a note. A Null channel, a child's, gets Null sinks and no
detection.

A spawned child is also confined by path: `ToolGuard.working` wraps the board's policy in `Sensitivity::Policy::Confined`
with the child's roots (the project root, the `related` directories and the worker's own checkout), so a read tool
(`read_file`, `glob`, `grep`, `list_files`, `ast_search`, `file_symbols`) aimed anywhere else is gated as `outside_project`
and parks, while the main agent's stack, built by `ToolGuard.stack`, reads where it likes. The gate and the listing filter
share the one confined policy, so a listing never hides a path the child can read by name. Only the path a call names (and
`glob`'s walk root) is judged: a `grep` that walks into a file link pointing outside reads through it unasked, a known gap,
and a chat with no project marker takes the cwd as the root, so its confinement covers the whole cwd: a chat started in $HOME confines its children to all of $HOME. A never-parking child is refused rather than parked.

A fourth table key, `related`, changes only the mask step. A read under a related directory has its
flagged regions masked without a prompt and none is ever released, so a project's own notes
directory does not park every read at the gate. It does not change what the path rules gate or deny.
The loader refuses `/`, the home directory and its ancestors, an entry that is not a directory, and
an unclean path; the home-ancestor check is lexical, so a home reached through a symlinked parent can
be related by its other spelling, which only suppresses prompts because masking still applies.

The invariant is one compiled `[sensitivity]` table per run, and one object that answers about
a path. The claim that stood here before, "`Policy` holds the only `Filter.new` in `lib/`",
was true and too narrow: a second filter was hard to build, but a second classifier was not, and
`/survey` built one from its own later re-read of `.lain/config.rb`. A session outlives that
file: a turn may rewrite it (`write_file` is tier-1, and `.lain/config.rb` classifies *ordinary*,
because the table names secrets and not itself) and so may a human in the next pane. So the listing walked one table while the gate beside
it held another; both halves working, nothing wrong to look at.

`Wiring::BoardBuild` therefore compiles the table once and hands the classifier to `Policy`, and
`Switchboard#surface_kwargs` hands `/survey` the Policy itself: it answers `gates?`,
`denial`, `filter` and `classify`, 4 phrasings of one question, so the survey walks through
the gate rather than beside it. Two places still build a classifier of their own, both over that
same compiled table and both deliberate: `BoardBuild::Classifiers` mints one per gated bash
call, because a bash call names its own working directory and the triage rung must anchor the
argv it reads on that one, and it holds an eager session-anchored one as the fallback for a `cwd`
it cannot resolve; built eagerly so a wiring bug raises at startup rather than leaving the rung
inert in silence.

`Filter.new` happens in exactly one place in `lib/`, inside `Policy#initialize`, and every reader
takes the filter that came with the gate. That is a convention: `Filter` is a public constructor over anything answering `#classify`, and
the convention keeps a gate from refusing a path the listing beside it enumerates.

Both gate and filter turn on not ordinary, never on `Verdict#gated?`, which is false for a
denied path and would wave `~/.ssh/id_rsa` through while withholding `.env`.

**A `[sensitivity]` pattern can be anchored at the project root.** A leading `/` anchors there
exactly as a leading `~/` anchors at home, and a bare pattern stays a basename glob; a
path-shaped bare pattern is refused at load rather than silently matching nothing. An anchored
pattern is a literal, clean path (no glob character, no empty, `.` or `..` segment), because
the rule it states is subtree containment, not matching: under `denied` or `gated`, `/vault`
covers `vault` and everything beneath it, with or without the trailing slash. Under `exempt` an
anchored pattern names exactly one file, a directory is refused, and what the exemption lifts
is the human read prompt and nothing else: an ordinary-by-exemption verdict still fails the
automatic shell approver's own test, so one fixture's exemption cannot approve `cat` of every
`.env` in the tree.

`Policy::PATH_FIELDS` is the whole of what the boundary knows about tools, which input field
names a path, per tool. That coupling cannot be abolished (something must know `bash` names a
directory in `cwd` while `read_file` names a file in `path`), so it is data in one place, pinned
by a spec that fails by name when a new path-taking tool ships. That spec has no allowlist:
an earlier edition scoped out the 3 AST readers, which made a green suite state 3
bypasses as intended, and `ast_search path=.env pattern="$A = $B"` returns the captured values,
byte-for-byte what `read_file` returns.

### Detection

`Sensitivity::Regions` runs 2 detectors over the same bytes; the credential shapes from
`CredentialPatterns.for(:content)`, and a Shannon-entropy run detector for tokens no issuer
prefix names. Entropy is triage, not a verdict. A region is the assignment's value alone, so
masking leaves a `.env` still legible as a `.env` and partial approval falls out for free.

A digest is not a secret unless a key says so. A digest-width hex run (sha1, sha256, blake3 and their kin) is what `git log`, a lockfile, a `sha256sum` listing and a journal print by the thousand, so it is a region only when hinted: an `ALGORITHM_PREFIX` (`sha256:`, `blake3:`) marks it a digest outright, and otherwise `NearestKey` walks back at most `KEY_WINDOW` bytes over punctuation, earlier values and generic words to the nearest key, which must name a secret. The walk crosses a line break only when the gap also holds `:` or `=`, and a key holding `/` is a path, never a key. Over this repo the change took 4255 digest-width regions in a real journal to 0 and masked nothing new, so the walk runs only for digest-width tokens; anything else keeps the old rule. The residual, measured: a hint after the token, a key more than `KEY_WINDOW` bytes back, and a `value:` nested under a secret-named parent all stay raw.

The gate exists because the patterns alone were unusable: measured over this repo before it
(`**/*.md` less `references/repos/` and `.claude/`, plus `lib/**/*.rb` and `spec/**/*.rb`) they
matched 70.9%, 86.0% and 95.4% of files; `^ident = value` is Ruby assignment syntax, so a
name-agnostic assignment shape matches source code by construction. An assignment now yields a
region only when its name hints at a credential over a value with substance, or its value is
secret-shaped. The name is matched as a substring, because `DATABASE_PASSWORD` has no word
boundary before `PASSWORD`; a value-shape test alone would not do, because a named passphrase is
low-entropy, exactly the secret a shape test structurally cannot see.

With the gate, the substance floor, the thresholds and the shape rules below, over the same 3
globs (re-measured on 2026-10-08, when the tree had grown to 284, 845 and 993 files):

| corpus | files with a region | regions | pattern / entropy |
|---|---|---|---|
| markdown | 43 of 284 (15.1%) | 83 | 33 / 50 |
| `lib/**/*.rb` | 57 of 845 (6.7%) | 80 | 80 / 0 |
| `spec/**/*.rb` | 153 of 993 (15.4%) | 717 | 627 / 90 |

The floor sits at the recall-preserving end of its plausible range: at 8 rather than 6 it buys
back 2, 4 and 20 regions of noise (mostly 6–7 byte fragments like `test")`) and pays for them
with `hunter2`. What remains in `lib/` is Ruby whose variable happens to be named `token`,
`session` or `pass` over a substantial value, not a credential among them; the entropy residual
is hash-shaped fixtures in `spec/`, correctly so, plus URLs and paths in markdown that carry a
mixed-case segment or a hex key, and hyphen-joined identifiers, because `/`, `-` and `_` are all
base64url characters. Every region has a release path whose cost is one decision, held to one by
the digest.

Two shape rules cut the false positives that entropy cannot separate, since a slash-joined path
scores 4.21 to 4.40 bits per character against 4.66 for an AWS-shaped secret. A token candidate
made of at least 2 slash-joined segments, each word-shaped (lowercase, UPPER_SNAKE or Capitalized)
and none a hex or base36 key by itself, is not a secret; so `Cargo/Dioxus/clippy/deny` and
`XDG_CONFIG_HOME/lain/config` pass, and `wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY` and a hex key
inside a URL path still fire. A candidate whose runs of 16 or more ascending characters cover more
than half of it, like the base64 alphabet literal, is not a secret either. The accepted cost is a
secret made only of lowercase slash-joined words; and about 3 git SHAs in URLs stay flagged as keys. Over
2,423 files of this repo the entropy regions went from 857 to 634 with none gained.

`regions.rb` and its spec are in that corpus. Measuring a change to the detector
against a corpus containing the detector is how a review once produced a false finding: an edit
that shortened the file by 11 bytes moved 2 region offsets by 11 and read as behaviour.

A JWT is 3 regions, because `.` is not in the token charset, and the header of every
HS256 JWT is the identical byte string `eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9`, so under
content-addressed identity, releasing one JWT pre-releases that segment for every future JWT at
that path. The payload and signature are unaffected. Joining `.`-separated runs into one region
was measured and not taken: on its own it makes a JWT report 0 regions, since the base64
shape test does not admit `.` either, and fixing that widens what counts as base64 everywhere.

All the credential shapes are scanned in Rust (`Lain::Ext::Regions`, reached through
`Sensitivity::Regions::RustScanner`), at about 20 ms per MB over this repository's tracked files
(`ext/lain/src/regions.rs`, measured 2026-11-09, and 20.2 ms per MB again on 2026-11-10). There is
no Ruby scanner to fall back on.

Rust's regex engine (fancy-regex) bounds its backtracking, so a shape can fail to finish. It is
retried at 10 times the limit; what the retry still cannot finish is reported as a span, and the
span is over-masked: the single-line shapes mask the lines they could not finish, any other
shape masks from its last finished match to the end of the text. The reason is that a partial
list would under-mask without saying so. An over-masked region is named for the shape
(`over-masked: <shape> could not be scanned to the end`) and can be released like any other.
Two shapes, the openai-style api key and the credential literal assignment, still scan in
quadratic time on 1 long line without reaching a limit.

The decisions about those candidates are made in Rust too, in 1 call per scan. `RustShapes.decider` compiles once what
`Regions.pattern_candidates` used to decide in Ruby: which match qualifies, the value group, references and unquoting, and the
entropy judgements (`high?`, `predictable?`, `secret_shaped_each?`, reached through `Lain::Ext::Regions::Decider`). The entropy itself is
`Lain::Ext::Entropy` (`ext/lain/src/entropy.rs`), and finding where a known secret recurs in a text is `Lain::Ext::Recurrences.find`
(`ext/lain/src/recurrences.rs`), a first-byte search per needle for a short text and 1 Aho-Corasick pass once the text bytes times
needles pass 65,536, the crossover measured. A shape with a required literal (the key prefixes) is skipped when its literal is
absent from the text, through 1 case-insensitive automaton built at compile time; the shapes with no literal always run, so a
lockfile gains only about 7%, and a single-pass scan of the plain shapes was measured at 5 to 6% of the whole detect and not
built. Span merging and masking are linear in the span count. Ruby's answers were frozen into `ext/lain/corpus/{detect,
recurrences,entropy}.ndjson` before any of it moved, and the Rust agrees with them byte for byte; `entropy.rs` and `recurrences.rs`
are in the mutants run. The lockfile row of `bin/hot-path-bench` (`mask_lockfile_100k`) fell to 0.46 of its base from the entropy
move alone.

Each `bash`, `read_file`, `grep` and `memory_read` result that held an over-masked region
journals 1 `over_masked` record per shape, naming the tool, the shape and the count of spans,
never bytes; a region the human released is left out, and `Journal::Projection::Redactions`
counts the records. A tool result is capped at 16 KiB (`Tool::Bounds::RESULT_BYTES`) before it is
masked, so a result rarely reaches a limit. The live display, which masks whole output streams up
to about 1 MiB, is where an over-mask can show in practice.

Detection reads text through a view. A file in UTF-16 (with a BOM) is read as the text it spells,
its offsets map back to the original bytes, and its raw bytes are scanned too, so ASCII beside the
UTF-16 text is found. A placeholder is spelled in the same encoding, and a span that splits a
2-byte character masks all of it.

### The release ledger

`Sensitivity::Ledger` holds what this run has released, keyed by (path, digest), and the path
half is the containment. A region is its value alone, so identical bytes in one file are one
secret and one decision covers both, but across files they are not, and content addressing
cannot tell them apart (the JWT header above is the proof). The trade is deliberate: a lockfile
hash approved in one crate of a monorepo is asked about again in the next, which is the direction
this boundary errs in everywhere; a spurious match costs one prompt, a release that travels
costs a secret.

A relative path raises rather than being normalized. Nothing here opens or stats anything, so
"any spelling is merely its own key" holds for absolute spellings (`/repo/./.env` and `/repo/.env`
are 2 keys; fail-closed, one extra prompt, no merge) and is false for a relative one:
`config/.env` under a parent's cwd and under a child worktree's cwd are 2 files behind one key.
Normalizing cannot fix it, because the ledger is per-run and reaches every child through the board
thunk, so there is no single cwd to normalize against. Raising needs no cwd at all, and the arm
holding the effect and the worker cwd can resolve before it calls.

Reading reconciles in the same call: `#outstanding` drops the releases for digests the file no
longer holds. Command-query separation would split that, and the failure mode of the second call
being forgotten is that a secret deleted and later restored is sent without anyone being asked.
Reconciling is sound only over a complete detection, so `complete:` is a stated precondition with
its own keyword, and `complete: false` opts out of the containment: under it a deleted region
stays released, so delete-then-restore at that path is re-sent unasked. That is unavoidable
(nothing can reconcile what it did not look at) but it compounds, and a file read only ever under
a size cap never reconciles at all.

The ledger is run-scoped, mutable, and owned beside the run's one `Approval::Parked::Queue` and one
`Sensitivity::Policy`. There is deliberately no persistence path and no Null: remembering "yes,
send `.env.local`" across runs would turn one approval into a standing one,
and a Null would answer "nothing outstanding" forever; a release control that
releases everything, wearing the Null Object idiom as camouflage.


## The Provider boundary

`Provider` (`lib/lain/provider.rb`) is one round trip with no loop: `#capabilities`, `#encode`,
`#complete`. Capabilities are machine-checked rather than documented. `Provider::CAPABILITIES`
is a closed list of 9, a `Context` combinator declares `#requires`, and a mismatch resolves
through an explicit policy instead of a silent no-op.

`Capability::Policy.for` (`lib/lain/capability/policy.rb`) implements exactly 2 of them.
`:strict` raises, reusing the provider's own vocabulary in the message. `:degrade` tolerates the
mismatch but records it: one journal entry per degraded capability, and a
`Capability::DegradedSet` (`lib/lain/capability/degraded_set.rb`) naming what the run lost, which
is a value object rather than a bag of symbols precisely so `Capability::Guard` can refuse to
compare 2 runs whose sets differ. There is no `:simulate` policy; client-side approximation of a
missing server capability was considered and is not built.

`Provider::AnthropicReference` is the official-SDK path kept as the correctness oracle, and it
lives in `spec/support/provider_oracles/` rather than `lib/`. `Provider::Anthropic` and
`anthropic_encoding.rb` are the forked-transport path being byte-diffed against it, and the one
`--provider anthropic` actually builds. `Provider::Ollama` is the other live backend.
`Provider::Mock` is the deterministic test double.

**The round trip is deployment-neutral, and `Provider::Ollama` is where that stops being an
abstract claim.** It serves 2 arms (`--provider ollama` against a local `ollama serve`, and
`--provider ollama-cloud` against `ollama.com`) as one class holding an
`Ollama::Deployment` (`Local` or `Cloud`), not as 2 provider classes. `ollama.com` speaks the same
native `/api/chat`, so the encoder, the decoder and the wire bytes are identical across the pair
and only the endpoint, the credential and the model class differ. What the deployment owns is
exactly what locality used to answer for free: where to dial, whether a Bearer is carried, whether
https is required, how wide admission may open, and whether a probe endpoint (`/api/ps` for a
resident runner, `/api/show` for the weights' trained maximum) means anything on that host. The
2 arms consequently differ at the bench in hosted-ness and model class and nothing else, but
they are not comparable on determinism: measured 2026-08-24, `temperature 0` with a fixed seed
returns 3 distinct completions from 3 warm runs on the cloud host, so the local arm's
reproducibility does not transfer (`references/ollama/cloud.md`).

Provider-specific detail (setup, capability masks, wire quirks, local smoke-testing) lives in
`docs/providers/` (one doc per provider), and the porting trace in
`docs/devs/porting-providers.md`. Read those rather than looking for it here. Two cross-provider
transport records live there too: `docs/devs/stall-clock.md` (why the inter-chunk stall
clock is split between a Faraday middleware and the `on_data` proc, and the 5 places its
async raise can land) and `docs/users/providers/ollama.md`'s "2 context numbers" section.

`Lain::Request` and `Lain::Response` are the provider-neutral value objects every provider
translates to and from. `Lain::Usage` is a property-tested commutative monoid. `CacheProfile`
(`lib/lain/cache_profile.rb`) holds the per-provider cache economics that `StatusFeed` (below)
reads real TTL numbers from.

## Repl collaborator graph

`LainCLI#chat` (in `exe/lain`) is a 3-line delegation to `CLI::ChatLaunch`. The exe keeps only
the Thor flag declarations and the `Lain::Error` to `Thor::Error` mapping.

- `ChatLaunch` owns the lifecycle bracket and the order it guarantees: resolve `--resume`,
  open the journal, run the conversation, always close. Resume resolves *before* the chronicle
  opens, so a refusal (nothing to resume, an ambiguous selector, a mid-tool head) never orphans
  a fresh journal file. Its collaborator factories are injected, so specs drive the bracket
  without a TTY, a network edge, or global `ENV` mutation.
- `Wiring` assembles one chat's collaborators over an already-open `Chronicle`
  (`lib/lain/cli/chronicle.rb`): the toolset (`base_tools` plus a research `Tools::Subagent`, an
  `AskHuman` reply tool, and `RunSkill`), the agent over a bare `Effect::Handler::Live` with the
  tool stack `Approval::ToolGuard` builds over the run's `Switchboard` in front of it (`#agent_over`),
  the `Supervisor` (`lib/lain/supervisor.rb`), the
  `Skill::RoleSpawn` seam (`lib/lain/skill/role_spawn.rb`) a `@role/skill` line folds through,
  and the `Approval::Parked::Queue` (`lib/lain/approval/parked/queue.rb`) that gates tool calls. It hands back
  a built `Agent` and exposes the `ask_human` and `questions` seams `Repl` needs.
- `Repl` owns one conversation. It reads `you>` prompts through `CLI::Conductor`
  (`lib/lain/cli/conductor.rb`, the shutdown and signal bracket; see `lib/lain/cli/shutdown.rb`
  and `lib/lain/frontend/signals.rb`), routes each line through the repl-phase `Middleware::Stack`
  (`CLI::ReplMiddleware.build`, `lib/lain/cli/repl_middleware.rb`), and runs the ask itself
  (`Agent#ask`) inside an `Async` `Sync` block alongside the approval-watch and human-reply
  fibers. It hosts the `Supervisor`'s reactor task for the conversation's life (an
  actor's fiber must outlive any single ask) and nests an optional `Frontend::Neovim`
  (`lib/lain/frontend/neovim.rb`) inside the `Frontend::TTY` (`lib/lain/frontend/tty.rb`) run.
- `Repl::ConversationScope` (`lib/lain/cli/repl/conversation_scope.rb`) owns how long a
  surface lives, and the answer is the whole conversation. It opens the reply surfaces and
  the approval watchers once, against the repl's own task rather than any ask's, and closes them
  on every exit path. The per-dispatched-line `Repl::LineScope` it replaced is deleted: a surface
  that lived for one line could not answer a question that outlived it.
- `HumanReplies` is the `ask_human` reply surface: a TTY drain loop plus, when `--nvim` is
  attached, an `:LainReply` consumer reading the editor's command inbox. `AskHuman`
  (`lib/lain/tools/ask_human.rb`), built with a `notify:` seam, is the tool both surfaces resolve.
  A `human>` read watches the set it asks about through `AskHuman::Directory#awaiting?`, so a withdrawn
  question closes its read: a stopped ask hands the human `you>` back rather than leaving a read
  that takes the next prompt as an answer to nothing.

### One input rail, and one reader of stdin

Every line a human types reaches the chat through `Frontend::Intake`
(`lib/lain/frontend/intake.rb`), whatever produced it: `Frontend::StdinPump`
(`lib/lain/frontend/stdin_pump.rb`) for a plain `lain chat`, and `CLI::InputSocket` for the `lain
input` pane. nvim's replies, answers and approvals resolve what they answer directly and are not
lines. The one line that bypasses the Intake is a C-g compose: `you>` reads only the compose
marker, which is what history records, and `Compose#settle` dispatches the text written in nvim.
`StdinPump` is the one reader of
stdin: on a tty it drives the line editor, and off a tty it reads a private `dup` of fd 0 with
`$stdin` reseated onto `/dev/null`, so a shelled-out child cannot move a shared file offset under
it. The stdin-arbitration machinery this replaced (`Repl::LineScope`, `LineEditor::READS`,
`Conductor#owning_stdin`, and the 3 typeahead special cases in `Frontend::TTY`) is gone.

Two rules live on the rail rather than in any surface. Generation: a line whose generation
predates the prompt it arrives at was begun before that prompt was drawn, so it is held and can
never be the answer to a prompt a run is waiting on. That one rule replaced the typeahead special
cases. Order: the rail is also the prompt *queue*, so an answer-kind prompt (`[y/N]`,
`human>`) is inserted ahead of a still-waiting `you>` and everything else joins the tail, with
`#about` deduplicating the announcement when 2 readers ask about the same parked call. A prompt
that has to wait says so, and one decided elsewhere before it ever drew says how it was decided.

**History** is kept here too, because only the Intake sees which prompt a line finally answered
and the whole of it: a line is kept as it reaches `you>`, an answer never is, and a line read at
`command>` or a countdown is kept once, when it is held and reaches `you>`. The writing is the
injected `Intake::Discretion`'s, which withholds a line matching a write-tier credential pattern
and hands the rest to `TTY#remember`. A cockpit's lines are kept by the chat when they reach its
`you>`, never by the pane; a chat reading a pipe keeps none. A command run at `command>` is not
kept, since the prose typed there is kept when `you>` takes it.

`/stop` rides the same rail. A line reading exactly `/stop` is lifted off it as a stop signal
only when an ask is in flight and the prompt is not an idle `you>`; otherwise it stays an
ordinary line and the registered command answers it, saying that nothing is running. The
countdown offers `s` for the same thing while a run is parked. Stopping interrupts the task
hosting `Agent#ask`, records `run_interrupted` with reason `stopped`, writes no
`session_closed`, and returns to `you>` in the same session.
- `LiveViews` builds the `--nvim` and `--journal` tee: a `Channel::DropOldest`
  (`lib/lain/channel/drop_oldest.rb`) for the editor and a `StatusFeed`
  (`lib/lain/status_feed.rb`) for the tmux HUD, fanned through one `Journal::Tee`
  (`lib/lain/journal/tee.rb`). See the fan-out section below.

`CLI::Backend` (`lib/lain/cli/backend.rb`) is the provider, model, and sampler resolution every
model-calling command shares.

### `RunProfile`: one resolved backend per chat

`CLI::RunProfile` (`lib/lain/cli/run_profile.rb`) is `Data.define(:provider, :model, :api_base,
:num_ctx, :num_batch, :keep_alive, :effort, :typed)`, and `FIELDS` is every member but `typed`.
The last member is the one that makes the rest work: `typed` names which of the `FIELDS` the
human actually put on argv, which is only knowable because
`exe/lain` declares them with no Thor `default:`; a default would materialize the key and
make a typed flag indistinguishable from an unset one.

`ModelFlags` (in `exe/lain`) is the single band that declares those flags, with the sampling,
residency and price-tier flags beside them, on every command that calls a model: `chat`, `epic submit`, `bench record`,
`bench arms`, `consolidate` and `improve`. It replaced `EpicSubmit::Adjudication.flags` and the
backend halves of `RECORD_FLAGS` and `ARMS_FLAGS`, and `JournalPassFlags` now composes it rather
than carrying a provider default of its own.

A chat writes its resolved profile into the session header (`#to_header`, over
`SessionRecord::Sections::RUN_HEADER_FIELDS`: every field but `model`, which the header already
carries, `keep_alive` and `effort`). `#over` then lays a recorded profile under a typed one, so
resolution is typed → recorded → environment → built-in: `--resume`, `--fork`, `/fork` and `/btw`
default to the backend the header records, which is why a fork's pane command carries no backend
flags and therefore no secret. A flag the human types wins loudly: `CLI::Resume::MismatchNotices`
prints one line per disagreeing field; *"recorded with `<label>` `<recorded>`; continuing with
`<current>` (the current flags win)"* and never switches backends in silence.

## Channel, Journal::Tee, and StatusFeed fan-out

Two consumers, 2 overflow policies, split deliberately.

`Lain::Journal` (`lib/lain/journal.rb`) is the lossless record. It writes synchronously, under
a mutex, to its own fd. The disk-layout section below says what that fd is.

`Lain::Channel` (`lib/lain/channel.rb`) is a `SizedQueue`-backed event queue with blocking
backpressure, which is the right default for a consumer that must not miss an event but can
tolerate throttling its producer. `Channel::DropOldest` (`lib/lain/channel/drop_oldest.rb`) is
the frontend's variant: on overflow it drops the oldest event and publishes a
`Telemetry::Dropped` marker instead of blocking. A blocked producer on the render path would
deadlock if the drain thread ever raised.

`Journal::Tee` (`lib/lain/journal/tee.rb`) is the fan-out adapter. One `#<<` writes to
the durable `Journal` first, because that write is the experiment record and must always land.
It then attempts every live-view sink in order, capturing a `ClosedQueueError` rather than
short-circuiting on it (quitting Neovim closes its `Channel`), so one dead sink never starves
the others.

`StatusFeed` (`lib/lain/status_feed.rb`) is one such sink. It derives a small state struct
(cache-warmth deadline, the fleet of live spawns as both a count and a tree, the human-inbox
count) from the events it observes and republishes it for the tmux, TTY, and nvim renderers.

### Fleet records

`StatusFeed::Fleet` (`lib/lain/status_feed/fleet.rb`) folds every spawn the feed has carried into
the tree `lain://status` draws; the input pane's header shows only the HUD's count. The tree is not
built from the `:spawn` event's body, and that is the ruling the rest of it rests on: a spawn's
digest is an *address* (a bench arm joins 2 runs on it, `lain watch` follows it, an actor is
told by it), so growing its body by a prompt's first line would re-address every spawn in the
project for the sake of a status line. What a live view needs rides in
`Telemetry::ChildProgress` (`lib/lain/telemetry/child_progress.rb`) beside the spawn, naming
it, and the spawn stays byte-identical.

That record has 2 shapes and one class. The dispatch one carries what does not change:
`role`, `task_line`, and the `worker` key its lease was cut under. Each later one carries only
what moved, `turns` and `head`, so a 15-turn child costs one task line rather than 15.
A reader folds them onto one row by `spawn`, which is what makes the omissions safe: a fold takes
only the fields a record actually carries, because a turn record names no role and taking its nil
would erase what the dispatch said. `Tools::Subagent::Progress`
(`lib/lain/tools/subagent/progress.rb`) writes them, wrapping the child's turn observer so the
durable promotion happens first; a row claiming 3 turns where the session record holds
4 is worse than a row with no count.

**`head` is the tree's parent edge.** A `:spawn` names the head it came from and not the spawn
that owns that head, so a grandchild is placeable only against the heads its parent has reported;
a spawn whose `spawned_from` matches no reported head is a root. Two costs of the address ruling
are known and written down in the fold: identical twins share one `:spawn` digest and therefore
one row, and the parent edge is resolved once, at launch.

**Both surfaces render from one `StatusFeed::Fleet::Row`**, so the columns cannot come to differ
between them; each keeps only its own lead, a bullet for the markdown buffer and none for the
header. A row's role cell carries the spawn's label when the parent gave one, as
`asr-vad (researcher)`, so 2 researchers in flight read apart; an unnamed spawn shows its role alone.

Clamping is shared, not one surface's habit. `Row#listed` is what both call, and it clamps
the whole drawn line (the lead, the indent and every column) to 80 terminal columns, measured
by grapheme cluster through `Ext::Prompt.width` rather than by character. A character bound on
the task alone could not do it: 96 characters of CJK draw 214 columns, and only here is the
whole line known.

Exactly one thing differs deliberately: the age. `lain://status` shows it and the pane's
header does not. The header *is* the frame the chat publishes to the pane, and the pane redraws
whenever the frame changes, so an age column would make the frame differ from itself once a
second and buy a redraw a second. The started instant is published either way, so a surface that
can afford the redraw shows it; nvim rewrites the whole buffer regardless.

Every cell of every row goes through `Tools::AskHuman::InboxRow.one_line`; line breaks and tabs
to spaces, then whole ANSI sequences removed, then the control and format characters. The order
is forced: strip the ESC first and `[1A` is left behind as visible junk. That is what stops a
model-written task line from repainting the surface above it.

Where the published struct lives. The state file `StatusFeed` writes used to sit in
`.lain/`, argued as a project artifact next to `.git/`; it is machine state by behaviour (rewritten
every turn, with nothing in `lib/` writing a `.gitignore` for it), so every session left permanent
`git status` noise in the user's repository.

It now resolves to
`$XDG_STATE_HOME/lain/status/<project-hash>/state.json`, the same `<state_home>/<kind>/<hash>` shape
`Epic::Home.container` and `Paths#sessions_dir` already use, which puts `ProjectDir`
(`lib/lain/project_dir.rb`) on both sides of the line it draws: it names the `.lain/` tree and reads
`Paths` for the one file that left it. `ProjectDir#state_path` is the
one Ruby resolver *for that file*: `StatusFeed`, `CLI::Up`'s HUD and `Frontend::TTY`'s prompt all
default through it, and `spec/lain/project_dir_spec.rb` parses every file in `lib/` with Ripper and
fails on any expression that recomposes the path, in any spelling.

It is now the authority for the
whole `.lain/` tree too; `config.rb`, `prompt.toml`, the slot and skill directories, `epics/`,
`/meta/`'s 2 destinations and both DSL files are named readers on it. The
`<state_home>/<kind>/<key>` recipe that names the sessions, status, epics, worktrees, workspace, gc
and consent containers is `Paths#container`, one layer down beside the `state_home` and
`project_hash` it composes; `ProjectDir#container` is the door for a caller holding a project root
rather than a key, and supplies the key.

The Ripper scan grew with all of it and watches every one
of those names, plus `ProjectDir#dir` itself; the one reader that hands out the project directory
without spelling it. Neither owner file needs an exemption: the recipe, named once where its
ingredients live, mentions only one of them. The shipped tmux and nvim plugins hold the same
convention in shell and Lua and are the deliberate remaining consumers of the state path.

## Subagent, Supervisor, and isolation

`Tools::Subagent` (`lib/lain/tools/subagent.rb`) is an ordinary tool. Possession of it is
authorization to spawn a child `Agent`. The child runs a full, independent loop over the
*shared* `Store` but a *fresh* `Timeline` root, so the parent's prompt never inherits the
child's turns.

2 `Event`s record the causal lineage the render chain omits. A `:spawn` event names the parent
head the child was spawned from, and a `:message` event carries the child's result back.
Neither is in any render chain, so the render order (`Ext::Dag::RenderAncestry`) and the first-parent
walk are untouched by spawning. A child's tool stack is its parent's, built by the same
`Approval::ToolGuard` over the parent's board, so a child is guarded and gated as its parent is, and a
child's refused path lands in the same session journal.

A child's token budget is attenuated from the room its parent has left,
and its iteration ceiling is its role's own, whatever iterations the parent's ask has left.
A one-shot `subagent` child stopped at its iteration ceiling, and only that stop, can be resumed by
label (`subagent` with `resume:` and `iterations:`, capped at the role's ceiling): a new `:spawn`
starts at the stopped child's final head, names it in `spawned_from`, and cites the stopped spawn
as `resumed_from`, so `Bench::Session::Lineages` and the fleet's row read it as the same child
continuing.

Those 2 events are the record, and they are deliberately not the whole of what a watching
human needs. What a child is *for* and how far it has got ride beside them in
`Telemetry::ChildProgress`, so the spawn's address never moves; the fleet records section above has
the argument.

`Skill::RoleSpawn` (`lib/lain/skill/role_spawn.rb`) is the sibling seam a `@role/skill` repl
line folds through: same attenuated union, same spooled provider, chosen per call rather than
per toolset.

`Supervisor` (`lib/lain/supervisor.rb`) is the orchestration reactor *above* the `Agent`. A model-dispatched `mode: :actor` subagent spawns its fiber
on whatever `Async::Task.current` is live at launch time, so it must be adopted under a task
that outlives any single `Agent#ask`. The `Supervisor` owns that outliving task and is also the
fleet's registry (role, state, and head digest per adoption), which is what a HUD or a graceful
drain (`CLI::Shutdown`) enumerates. `Supervisor::Null` is the wired-nothing default that keeps
a non-actor subagent's refusal exactly as it was without the reactor.

`Supervisor::Restart` (`lib/lain/supervisor/restart.rb`) is supervision-as-replay: a killed actor
comes back from its own session record, not from a re-run. The record replays through
`Bench::Session::Loader`'s verified re-commit (every turn re-derives its content address against
the recorded one, so there is never a second replay implementation), the workspace returns through
`Workspace::Restore` from the last recorded `:snapshot`, and the revived actor is re-adopted.
Zero provider calls happen on that path: replay is re-commit, restore is a blob fetch, and the
revival block only seeds an agent at the replayed head. The Store is in-memory, so snapshot blob
bytes would otherwise die with the killed process; a sidecar carries them, since the `:snapshot`
event only *names* each file's bytes by digest.

### Isolation

`Isolation` (`lib/lain/isolation.rb`) answers a separate question: what host-side execution
context a worker leases. One message, `acquire(worker_id) -> Lease`. A `Lease` carries a
`WorkerEnv` (the cwd and env a tool resolves paths against) and a `#release` that reclaims
whatever the acquire provisioned. The 2 are separated so a strategy can enrich the leased
`WorkerEnv` without reshaping the base.

Three backends answer it directly:

| Backend | What a lease is |
|---|---|
| `Isolation::Null` | the shared process. The control arm still acquires and releases, so it honors the same lifecycle a fan-out arm uses |
| `Isolation::Worktree` | an isolated `git worktree` checkout per worker, with `GitEnv::SCRUB` applied; what epic and plan leases use |
| `Isolation::Clone` | a shared clone (`git clone --shared`) per worker, what chat and bench lease under `--isolation worktree` |

Every git lain spawns takes its env from `GitEnv`. A hash setting any `GIT_` name to nil, a `delete` or `except` of one, or a `GIT_` prefix filter (`start_with?` or a `\AGIT_` or `^GIT_` regexp) is a
`Lain/GitEnvScrub` offense; setting one to a path points git at a repository and is allowed.
A `.git` pointer file is read through `Isolation::GitPointer`; a regexp literal starting `\Agitdir:` elsewhere is a
`Lain/GitPointerRegexp` offense.

Three decorators wrap any backend. They are decorators rather than `worker_env_for`
overrides because each owns a `release` that must compose with the inner backend's own release:

- `Isolation::DbIndex` provisions one database per declared service per worker, named from the worker key.
- `Isolation::Compose` brings up a per-worker `docker compose` stack.
- `Isolation::Journal` records lease acquisition and release as telemetry.

A chat's research subagent leases outside this table. `Tools::Subagent::Kept` hands it a scratch
directory (`Isolation::Scratch`, prefix `research-`), or with `extends` a spike on
`lain/plan/<key>` (`Isolation::Spike#attached`), whatever `--isolation` says, and never releases
either: `Isolation::Gc` exempts them and nothing else reclaims them. Both live under
`$XDG_STATE_HOME/lain/research/<project_hash>/{scratch,worktrees}`, outside every fleet root, and an
`IsolationLease` record (`acquired`, then `kept`) journals each. The child's stack carries a second
`ConfineToScope` over its own checkout with the `LEASE` wording, and its toolset adds `bash` and
`write_file` (`Role::Catalog`), so it runs commands and writes where it may and nowhere else. Under
plan scope it is lent the board's spike instead. Cleanup is by hand and is in
[`docs/users/commands.md`](../users/commands.md#where-a-researcher-works-and-how-to-clean-up).

**Verify, tip tests and the grader run in the host box.** Agent code lain runs on the host with nobody watching
(the verifier's command, the grader's tests, a worker's checks, the factory's tip tests) goes through
`Isolation::HostBox`, which `HostBox.detect` answers once per bwrap. The box hides the home under a tmpfs,
unshares the network, starts the env empty and gives back only the toolchain names, and binds the toolchains,
the checkout, its git dir and the caller's writable dirs at their real paths. Nested user namespaces stay open,
because lain's own suite starts bwrap inside it. At the box's exit an audit compares the `.git` entries git itself
never rewrites, and any gitlink or nested `.git`, with their launch digests, moves what the box added into a
quarantine dir and refuses, naming both, since the human's next git run would read them. Where bwrap is absent or
cannot make a user namespace, `detect` answers `HostBox::EnvOnly`: the env scrub alone, which blocks neither
absolute-path reads nor the network. It journals a `capability_degraded` for `host_box` and `lain doctor`
reports whether the verifier is sandboxed. This is not the chat's `Sandbox::Unit`: it has no proxy, no grants and
no leaves, since nothing is there to answer.

`Isolation::Services` (`lib/lain/isolation/services.rb`) is what they read: a `.lain/services.rb`
Ruby DSL on the same `.lain/` convention as `Prompt::Slots` and `Skill::Catalog`, `instance_eval`'d
with no sandbox once its bytes are trusted (below), whose surface is `postgres` and
`compose`. A `redis` line is refused by name and pointed at a container: it was the one service
that allocated its resource from state shared across a backend's workers rather than naming it
from the worker key, so a second backend in one run handed out a colliding index.

An absent file loads to an empty collection, which makes both decorators Null by empty
enumeration rather than by a nil check: no declared services means no docker or `createdb`
command runs at all, and the lease is simply the inner one. The loading half of that (the
`ProjectDir`-relative `DSL_PATH`, the exist-guard, the `Builder.build(source, path)` dispatch and
the frozen enumeration) is `DslCatalog` (`lib/lain/dsl_catalog.rb`), shared with
`Summarizer::Catalog`; a subclass names only where its file is and who evaluates it.

**A project's Ruby runs only once its bytes are trusted.** A cloned repository carries its
`.lain/*.rb`, so `DslCatalog.load` asks `Project::Trust` (`lib/lain/project/trust.rb`) first and
refuses an untrusted file before evaluating it, naming the file and `lain trust`. Trust is keyed
on content, not on a root: the mark is `<state_home>/trust/<digest>`, over every `.lain/*.rb`
name and its bytes. A leased worktree or a bench subject holding the same bytes needs no second
decision, and a changed byte, an added file or a rename among those files is a new one. Trust
covers the top-level `.lain/*.rb` files only, never what they `require` or `load`: a helper a
trusted file pulls in can change with no new decision. Digesting `.lain/**` instead would void
trust on every `/meta` draft under `.lain/summarizers/`. `lain trust [PATH]` (`CLI::Trust`) shows
every file with its control and format characters escaped, says what is not covered, asks
`[y/N]`, and records the mark on a yes; a decline exits non-zero, and `--yes` grants headless.
The loader evaluates the bytes `Trust` digested, not a second read of the file.

`Isolation::Compose` is worth reading before you touch it, because 3 of its decisions are
safety-critical:

- The stack is per worker; the services are per stack. One `docker compose -p lain_<hash>
  up -d` and one `down -v` per worker regardless of how many services are declared. Each
  declaration only discovers its own published host port.
- It never `down -v`s a stack it did not create. `down -v` destroys volumes, so before `up`
  it probes `docker compose -p <project> ps -q`; a non-empty result means the namespaced name is
  occupied and it refuses loudly rather than adopting a stack it cannot prove is its own.
  Having proved the name empty, everything under it afterwards is ours, so teardown on a partial
  `up` and on release is always safe. It also scrubs `COMPOSE_PROJECT_NAME` and `COMPOSE_FILE`,
  which would otherwise redirect the explicit `-p`/`-f` into a destructive misfire.
- Credentials stay in the lease. Discovered service URLs live only in the leased `WorkerEnv`
  (sent-not-stored, exactly like `Workspace`) and never reach a turn's content or a digest. A
  provisioned service's journalable identity is its name plus the worker key, never its URL.

**Wiring status.** `--isolation` has a door at both entry points. `Isolation::Backend`
(`lib/lain/isolation/backend.rb`) is the one resolver: it turns a flag name into a concrete
backend and constructs `Worktree` (`:126`), `DbIndex` (`:164`), and `Compose` (`:173`),
decorating by need. `lain chat` declares the flag at `exe/lain:378` and `CLI::Wiring`
(`cli/wiring.rb:150`) hands the resolved backend to the `Supervisor` it builds at `:122`;
`qa-lain bench arms` declares it at `bin/qa-lain` and resolves through `Bench::CLI#arm_isolation`
(`bench/cli.rb:247`).

What is still short of a consumer is the reach on the chat side: only an actor-mode subagent
leases, and no chat path constructs one, which `exe/lain:377-381` says in its own help text; so
the flag resolves a real backend that nothing in chat asks for a lease from. The library
defaults are unchanged, and describe the un-flagged caller rather than the CLI: `Supervisor`
defaults to `Isolation::Null` (`supervisor.rb:44`), and `Arm#run` to `Arm::NoIsolation`
(`arm/single_thread.rb:46` and its 3 siblings; `arm/driver.rb:39`).

Where the cancellation guarantees come from is covered in
[`docs/devs/concurrency.md`](concurrency.md), alongside the fibers-not-threads argument.

## Session NDJSON and WAL disk layout

`Paths` (`lib/lain/paths.rb`) is the one naming authority *for XDG-resolved session artifacts*;
the project-relative `.lain/` tree is `ProjectDir`'s, and the 2 never overlap. A live session's
NDJSON file lands
under `$XDG_STATE_HOME/lain/sessions/<project-hash>/` (`Paths#sessions_dir`, where
`project_hash` is the first 12 hex chars of `SHA256(realpath(project_dir))`) as a timestamped
file that `Journal.open` creates.

A chat started with `--root` files its session under the root's key, wherever it was launched
from, and `Paths#filing_dir(root:)` names that directory. A reader folds 2 directories, the
root's sessions directory first and then the cwd's (`Paths#session_dirs`), so a session filed
under the cwd's key by an earlier version stays visible, and `lain sessions` and `--resume` run
inside the root find a chat launched from elsewhere. A chain parent is named by basename alone, so
`Paths#chain_file` looks in those 2 directories and then across every project's sessions
directory; the timestamp and pid make a basename unique among them. Epic writers still file under
the cwd's key.

Its companion write-ahead log sits beside it. `Paths.wal_for(ndjson_path)` strips whatever
extension the NDJSON path carries and appends `.wal`, so `<stem>.ndjson` gets `<stem>.wal`.
`CLI::Chronicle#spool` (the writer) and `CLI::Resume`'s salvager (the reader) both derive that
path from the same session file, so they can never name different files.

`Journal` (`lib/lain/journal.rb`) is the NDJSON writer: one event per line, synchronous, under
a mutex, on its own fd, never stderr. A serialization failure is caught and replaced in-line
with a self-describing `journal_error` record rather than tearing a line or dropping the event.

The chronicle's journal is opened with `fsync: :on_sync`: records are written, not synced one by one, and `Journal#sync` makes
every record since the last sync durable with 1 fsync. `CLI::Chronicle#sync` runs after a request is written and before it
goes to the provider (`SyncedRequest`), before any call with side effects runs (a before-effect hook, `Agent::BeforeEffect`), and
when the repl's line is done and the chat waits on the human, so a turn costs at most 2 fsyncs instead of 1 per record. A failed
fsync is kept, raises `Journal::Unsynced` on every later record and sync, and ends the chat with the stop line rather than running
past a record the disk refused; `Conductor#close` rescues it once. The `.wal` empties on the same rhythm: the main agent's
`turn_landed:` hook (attached by `Wiring`, outside `defer_stop`) marks its turn, and the sync that follows calls
`ResponseWal#landed`, which truncates the file under the WAL's monitor only when no frame is streaming and no frame of another
fiber is closed but unrecorded and not yet durable. A child never truncates, and a sync that raised never does. `Journal.records(type:)`
skips lines that do not name the type before parsing them.

`SessionRecord` (`lib/lain/session_record.rb`) defines the on-disk shape written *through* that
journal: a `session` header written first with no head (open), then one `turn` record per
committed `Event`, plus live-only record types (`Telemetry::Message`, `Telemetry::ChildTurn`,
`SessionClosed`, `RunInterrupted`) that an older reader skips by construction. `ChildTurn` is a
*spawned* chain's turn: a child's `ask_human` question and the subagent lineage's `final` edge
both cite one, and no render-chain `turn` record can carry it (the fold re-commits every one of
those onto a single chain), so it gets its own type and its own `render_parent` field.

The header's `format` is `SessionRecord::FORMAT`, 4 today, and `Bench::Session::Loader` raises
`Corrupt` on any other. Format 4 reads every line 1 time through `Telemetry.read`
(`lib/lain/telemetry.rb`), which strips the Journal's envelope (the `ts` stamp and the chain link)
and rebuilds the record a type claims. A claimed type that will not rebuild is damage to a record
of ours, so the resume refuses it as `Bench::Session::Corrupt`, where format 3 skipped it. A type
nobody claims comes back whole as `Telemetry::Untyped`, a frozen `fields` Hash: the session's own
grammars (`turn`, `session`, `rewound` and the like) and anything foreign or torn read this way and
are never dropped.

`Telemetry.read(hash, strict: false)` is the lenient reading, which answers
`Untyped` for a claimed type that will not rebuild. The same typed records feed the
`Journal::Projection` folds (see the algebra section), whether the file is read whole or followed
live. `Bench::Session::RequestReplay` rebuilds each recorded `request_sent` and raises `Corrupt`
when its digest differs from the recorded one, so a session written under an earlier digest
definition does not replay.

`SessionRecord::Scribe` (`lib/lain/session_record/scribe.rb`) is the live writer attached to an
already-open `Journal`. `SessionRecord::Replay` reloads a session. `SessionRecord::Salvage`
(`lib/lain/session_record/salvage.rb`) recovers a paid-for-but-uncommitted response from the
`.wal` when a session resumes open after a crash. It is the reader side of
`Provider::ResponseWal` (`lib/lain/provider/response_wal.rb`), which frames each round trip's
*raw* wire bytes (not a re-serialization) between an RS-delimited header and terminator record,
so a salvage pass can re-parse exactly what the provider sent even if the process died
mid-turn.

`Bench::Session` (`lib/lain/bench/session.rb`) is the format's other writer. A recorded bench
run and a live chat are byte-compatible on purpose, so one loader reads both.

## Arms, bench, grading, and cost

`Lain::Arm` (`lib/lain/arm.rb`) makes an orchestration topology a value on a deliberately minimal
seam: `#run(task, spawn_seam:, isolation:, grader:) -> Arm::Run`. The `Run` carries the arm, the
recorded `Timeline`, the `Grader::Grade`, wall-clock seconds, and the journal-sourced `Ledger`
that prices it. Four arms ship (`arm/{single_thread,orchestrator_worker,dual_ledger,adaptive_router}.rb`),
with `arm/synthesis.rb` and `arm/ledger_state.rb` as one topology's collaborators rather than the
base's, because a seam that grows every child's knobs stops being a seam. `Arm::Driver`
(`arm/driver.rb`) runs a task list across arms and is where an `isolation:` backend is injected.

`Ledger` (`lib/lain/ledger.rb`) is where the Merkle DAG pays for itself. It aggregates over
unique reachable digests across the given Timelines, because summing along branches
double-counts a shared prefix. Two subtleties live in its doc comment: turns are deduplicated,
but *payments* are not (one reachable digest may carry several `Index::Entry`s, e.g. a retry), and
spend on a rewound branch no longer reachable from any head is genuinely off the books.
`PriceBook` (`lib/lain/price_book.rb`) prices the 4 token classes in `BigDecimal`, never Float.

`Compare` (`lib/lain/compare.rb`, `compare/table.rb`) folds n runs into a per-metric
`Distribution` (n, mean, median, min, max) and raises on fewer than 2 runs, because one run of
each is not a distribution. `Capability::Guard` (`lib/lain/guard.rb`) refuses a comparison whose
runs degraded differently.

`Grader` (`lib/lain/grader.rb`) has one output, a `Grade` of `score`, `pass`, and `why`, and a
blank `why` raises at construction because an unreadable judgment is unusable. `Fixture` is
deterministic assertions with no model; `Rubric` is an LLM judge in a separate context window.
`Verified` (`grader/verified.rb`) decorates a finding-producing grader and filters each finding
through an injected `Refuter`, journaling the refuted ones too, so `Refuter::Recorded` can replay
the verdicts. `Recall`, `ToolSteering`, and `FrustrationRepair` are the other shipped graders, and
`grader/journaling.rb` is the decorator that puts any of them on the telemetry path.

`Bench` (`lib/lain/bench.rb`) splits into `dry_replay.rb` (re-render from a recorded timeline,
free and byte-diffable), `live_replay.rb` (re-run against the API), `variance.rb`, and 4 sweeps
(`sweep.rb`, `arm_sweep.rb`, `decider_sweep.rb`, `plan_sweep.rb`).
`bench/speculative.rb` is the branch search the content-addressed DAG makes cheap: `#fork` is
identity over a shared Store, so N branches start from the same immutable node and it is the
divergence, not the fork, that costs anything.

## Lifecycle tables

A lifecycle whose legal moves used to live in hand-written guards is declared with the `workflow` gem's DSL and
run as a `Lain::TransitionTable` (`lib/lain/transition_table.rb`). `TransitionTable.declare(initial:)` reads the
gem's `Workflow::Specification` once and keeps only a frozen hash of each state's events and targets, so the
table is Ractor-shareable and `move(state, event)` is a pure lookup. An illegal move or a missing edge raises
`TransitionTable::IllegalMove`, naming the subject, the state, the event or target, and where it was read.

A table carries no guards, effects or callbacks, and the gem keeps or drops several shapes without a word, so
declaring refuses each of these with an `ArgumentError` naming what was refused: no block; an `initial:` that is
not declared; a state declared twice; a state declared inside another state's block; a state given meta, either
the positional hash or `meta:`; an event declared outside a state; the same event twice in 1 state; an event
whose target is an undeclared state; an event without exactly 1 of `transitions_to:` or `transition_to:`; an
event with any other option, `if:`, `meta:` and unknown keys alike; an event with a block; and `on_entry`,
`on_exit`, `before_transition`, `after_transition`, `on_transition` and `on_error`. `Agent` stays on
`state_machines`.

The spawn's table is `Tools::Subagent::SpawnMoves::TABLE` (`lib/lain/tools/subagent/spawn_moves.rb`): a `:spawn`
starts at `launched`, and each lifecycle `:message` citing it among its `causal_parents` is 1 move (`settled`,
`answered`, `stopped`, `limited`, `raised`); an `ending_not_recorded` moves nothing.

`Epic::IssueMoves::TABLE` (`lib/lain/epic/issue_moves.rb`) holds an issue's 4 moves: `Epic::Scribe#issue_moved` asks
it before writing, and `Epic::Progress.fold` does not. The QA gate releases a checkpoint from either live status, so
its in-flight release is the `land` edge, and only the from and to pair is journaled.

`Chores::ItemMoves::TABLE` (`lib/lain/chores/item_moves.rb`) is the chore line's table: `Chores::Queue` asks it on
each claim and finish.

## The algebra: laws as architecture

The bench's whole premise is "swap a strategy, run both, compare". Swapping is only meaningful
if composition is lawful: if the prompt you get depends on how a pipeline was bracketed, or a
session total depends on the order you folded it, then 2 runs differ by accident of assembly
and the comparison measures nothing. So lain names the algebraic structure of its operations
explicitly, holds each implementation to its structure's laws in that implementation's own spec,
and asserts the deliberate *violations* as examples that show the law failing.

None of this needs math past what a working programmer already has. Each concept below links to
[`docs/devs/glossary.md`](glossary.md), which gives the general definition before the
lain-specific use. One prerequisite runs under everything here: laws are statements about
*values*, so they are only checkable because `Event` and `Timeline` are
[regular types](glossary.md#regular-type): deeply frozen, equality by content,
`Ractor.shareable?` as the mechanical no-mutable-state test.

### Where laws live

A law is stated once, as an RSpec shared example group under `spec/support/shared_examples/`, and
an operation is held to it where a reader of that operation will find it: its own spec, at its
mirrored path, includes the group with a population. From `spec/lain/usage_spec.rb`:

```ruby
include_examples "a monoid",
                 operation: ->(a, b) { a + b },
                 identity: described_class.zero,
                 generator: usage_generator
```

The groups: `"a monoid"` and `"a commutative monoid"` (`monoid.rb`), `"a meet semilattice under
ancestry"` (`meet_semilattice.rb`), `"an elementwise map"` (`elementwise.rb`), `"a pure operation"`
(`pure.rb`), `"an attenuation"` (`attenuation.rb`), `"a monoid homomorphism"` with its negative
reading `"not a monoid homomorphism"` (`monoid_homomorphism.rb`), `"an incremental fold"`
(`incremental_fold.rb`) and `"a round trip"` (`round_trip.rb`). There is no registry and no
declaration in `lib/`: the claim *is* the inclusion, so an operation nobody holds to a law makes no
claim, and deleting the operation deletes the spec that proved it.

**The population is the part that can lie.** A law over an empty population is "true, of
nothing", and a population built by the operation under test bends along with it:
`spec/lain/context/base_spec.rb` draws single leaves rather than chains folded with `>>` for exactly
that reason. So a group guards its own population where it can (the elementwise group requires a
span the call genuinely rewrites, and one in which some element repeats), and where sampling would
miss a hard case the spec says so and adds an exhaustive read beside it:
`spec/lain/interval_partition_spec.rb` enumerates all 34 partial interval partitions of `0..3`
and checks every pair and triple, because the shared group samples 10 draws per law.

**A negative is an ordinary example.** RSpec has no "expect this group to fail", so the groups
whose negative matters ship their laws as a *battery* the group itself runs (`AlgebraLaws::Pure`,
`AlgebraLaws::Elementwise`, `AlgebraLaws::MonoidHomomorphism`, `AlgebraLaws::Attenuation`,
`AlgebraLaws::IncrementalFold`, `AlgebraLaws::RoundTrip`), and a
spec showing an operation is not the structure reads that battery directly, through
`AlgebraLaws.outcomes` (`spec/support/shared_examples/law_outcomes.rb`) wherever a law might raise. Each law answers `:holds`, `:fails`, or the
exception it raised, kept apart: the example requires the law it turns on to be `:fails` and no law
to have raised, because a negative confirmed by an *error* proves nothing. Where the group and the
battery are one object with 2 readings, the positive and the negative cannot drift, since there is
only one transcription. And the example exhibits its witness: `PurgeFailedInputs` is shown giving
2 `==` messages 2 different images in one call.

An order in Rust carries its claim as a type (the DAG section above): `MeetSemilattice` is sealed,
and `declare_meet_semilattice!` is the only way to write its impl, in the same expansion that
emits the 4 law tests, named after the Ruby group's 4 laws. A set-valued order implements
`MaximalLowerBounds` instead, so its refutation is the impl that does not exist. The binding's
specs under `spec/lain/rust/` then include the Ruby group against `Ext::Timeline`.

```mermaid
flowchart LR
  OP["operation, in lib/"] -.-> SPEC
  SPEC["its own spec, at the mirrored path<br/><i>include_examples 'a monoid', generator: ...</i>"] --> GROUPS
  GROUPS["shared example groups<br/>monoid · meet_semilattice · elementwise ·<br/>pure · attenuation · monoid_homomorphism ·<br/>incremental_fold · round_trip"]
  NEG["a negative, as an ordinary example<br/><i>AlgebraLaws.outcomes(battery)</i>"] --> BATTERY
  BATTERY["the group's battery: :holds / :fails / raised<br/>the named law :fails, nothing raised,<br/>the witness exhibited"]
  GROUPS -.->|"one object, two readings"| BATTERY
  RUST["ext/lain/src/algebra.rs<br/>declare_meet_semilattice!: sealed impl + the four laws"] --> CARGO["cargo test"]
  GROUPS --> BIND["spec/lain/rust/: the same groups<br/>against Ext::Timeline"]
```

### Monoids

A [monoid](glossary.md#monoid) is an associative operation with an identity: string
concatenation with `""`, list append with `[]`, function composition with `id`. Associativity is
the operationally interesting law: it says grouping is irrelevant, so a *pipeline is fully
described by its sequence*. Four operations in the table below are held to it, and 3 more after it, each in its own spec:

| Where | Operation | Unit | The bug the law rules out |
|---|---|---|---|
| `Context::Combinator` (`context/base.rb`) | `>>` | `Context::Identity` | the rendered prompt depending on how the combinator chain was bracketed |
| `Usage` (`usage.rb`) | `+` | `Usage.zero` | a session total depending on fold order (commutative as well, so *no* order dependence at all) |
| `Compaction::Strategy::Base` (`compaction/strategy/base.rb`) | `\|` | `Strategy::Identity` | Two policies over one span deriving differently depending on which was written first (commutative as well: ranges fold in ascending index order regardless of operand order) |
| `Mode::LayerSet` (`mode/layer.rb`) | `\|` | `LayerSet.empty` | the layers a human enabled depending on the order they were enabled in (commutative as well) |

`Sensitivity::Roots` (`sensitivity/roots.rb`) is held to the commutative group as well, with `|` as
the union of the directories a confined policy holds and `Roots.none` as the unit. It defines no
`==`, so its spec supplies the equality a caller cares about: 2 values are equal when `held?`
agrees over a fixed set of paths. Its `<=` is a preorder only, since a root beside its own child
holds what the root alone does. `Budget::Spent` and `Sensitivity::Spans` are held to the same
group in their own specs.

`Middleware` is deliberately not in the table. A stack is composed by membership in a
`Middleware::Stack`, an ordered list, rather than by an operator, so there is no bracketing for a
law to rule out.

The payoff is the [free monoid](glossary.md#free-monoid). Since bracketing is irrelevant, a
strategy *description* is exactly its finite sequence of combinators, and the descriptions form
the free monoid on the combinator set. Distinct descriptions can name the same strategy
(compose with `Identity`; prune twice), so the strategy space proper is the image of the
description space, but descriptions are what a bench *can* enumerate: fix a generator list,
bound the length, and the words are walkable mechanically. `--context-pipeline` is the first door
onto that space, a `+`-joined word over a fixed list of 5 stages, but no command walks the
words. `qa-lain bench sweep` (`bench/sweep.rb`) is the offline recall@k *retrieval* eval over the
committed gold corpus; 5 retrieval arms, no combinator. So the enumerable space is what the
algebra buys the bench, and spending it is unwritten work.

### Homomorphisms

The next question, in plain terms: *does processing 2 adjacent spans separately give the same
answer as processing them joined?* Symbolically `f(a · b) = f(a) · f(b)`, a
[monoid homomorphism](glossary.md#monoid-homomorphism). For compaction strategies this is
the classifier:

- `Compaction::Strategy::Elide` is one, held to both halves of the law (empty span to unit,
  concatenation to concatenation of collapses) and to the elementwise group, which the theorem
  below makes equivalent, both in `spec/lain/compaction/strategy/elide_spec.rb`.
- `Compaction::Strategy::Summarizing` is not: summarizing a concatenation is not the
  concatenation of summaries, and 1 span answers 1 block where its halves answer 2.
  `spec/lain/compaction/strategy/summarizing_spec.rb` includes `"not a monoid homomorphism"` and
  shows the elementwise battery's concatenation law failing on it. The negative guards a real
  refactor: rewrite `Summarizing` to summarize each message independently (parallelizable,
  cacheable per message) and every example-based test stays green while the output quietly stops
  being a summary of a *conversation*. Those examples make that tidy-up fail loudly.

A theorem does real work here. Single messages are the span monoid's *generators*: every span
factors uniquely as a concatenation of them. A homomorphism is therefore pinned down by its
values on single messages, and, because the domain is free, any per-message map extends to a
homomorphism: `flat_map` is that extension. The 2 directions together make "is a homomorphism"
and "is a per-message map, concatenated" the same condition. So each elementwise operation writes
its whole-span method by hand as one `flat_map` over a per-message map, and the elementwise group
holds that line to the property with 2 laws: `concatenates?` catches the whole-span method drifting
from the per-element map it names, and `functional?` catches a per-element map that consults
position or carries state between elements, which a correct concatenation cannot save. Two
refinements matter in practice:

- The per-element map is `M -> [M]`, zero-or-more, not `M -> M`: `Context::DedupeToolCalls`
  drops a whole message when purging empties it, and concatenation is what makes that a drop
  rather than a hole.
- An `analysis:` names a whole-span *analysis* computed once and handed to every element
  (`DedupeToolCalls` is included with `each: :without_stale, analysis: :stale_tool_use_ids`). For
  that family the plain homomorphism law is false even when the map is correct, because splitting
  the span splits the analysis, so the group judges it by the conditional law
  `call(S) == S.flat_map { each(_1, analysis(S)) }` instead.

`Context::PurgeFailedInputs` is the true negative, shown in `purge_failed_inputs_spec.rb` by the
elementwise battery's "gives 2 equal elements equal images within one call" law failing, and its
witness is worth reading: a span
`[m, error, m]` whose first and last messages are `==` gives them different images in 1 call, so no
function of `(element, analysis)` can reproduce it, whatever the analysis.

Related, 1 level down: what a strategy answers from `#ranges` is an
[interval partition](glossary.md#interval-partition) of the collapsible span: ascending,
non-overlapping, non-empty ranges, with the gaps between them retained verbatim. Those
conditions are well-formedness, refused in 1 place because the derivation folds the ranges straight
into writes, with no per-index membership check downstream to catch a bad answer. That place is now
`Lain::IntervalPartition` (`lib/lain/interval_partition.rb`), a public value carrying 7 refusals,
each stated on its own terms so a message names the fault a reader has to fix rather than whichever
later check tripped over it.

It sits at lib level because it has 3 callers and only 1 is a strategy:
`Strategy::Base#ranges` validates the hook's proposal, `Source::Derived::PinCuts` builds the runs a
set of cut points leaves, and `Strategy::Composed` asks 2 proposals for their common refinement. The
partition framing also settles what a pin is: a cut point. `PinCuts` splits the span around a pinned
turn rather than lifting it out, so the pin survives in place between the 2 replacements either side.

Combining 2 strategies over one span was designed in `chunk-derived-context-timeline.md` and deferred
as speculative generality; Joel un-deferred it on 2026-07-29 because building it is what proves the
extraction, and `Compaction::Strategy::Composed` (`elide | summarize`) is that consumer. It is
partial on purpose: 2 strategies compose only over disjoint stretches, and an overlap refuses
naming both operands and the shared indices, because collapsing one range twice writes 2 replacement
events over 1 preimage. "Disjoint" is asked of the value: the 2 proposals' `#meet` has no ranges.

The dispatch back is stateless, which it has to be; a strategy stays frozen and `Ractor.shareable?`,
so each proposed range carries its proposer as a frozen `Range` subclass, `IntervalPartition`
answers an already-inclusive range by identity, and the fold hands back the very object it was given.
`Base#blocks_for(messages, range)` is where the range enters, and `Source::Derived::PinCuts` forwards
it, since PinCuts wraps every operator-supplied strategy and is the only path a strategy reaches in
production. `#blocks` keeps its 1-argument shape, because an elementwise map is a function of the
message alone: a range is a parameter no elementwise map can use, and widening the hook would have
put it in every one. `Elide`, `Summarizing` and `Identity` are untouched by the widening, which is
the test of whether it was done at the right level.

### Incremental folds

An [incremental fold](glossary.md#incremental-fold) reads a session's records one at a time and
carries a state forward. `Journal::Projection` (`lib/lain/journal/projection.rb`) is that shape as a
frozen value: a subclass names its `.unit` and its `#step`, `.over(records)` is the `inject`, and a
step answers a new projection and leaves the receiver as it was. `Journal::Projections` steps
several members together so a reader that wants 3 answers parses the file 1 time. The members are
`Projection::Redactions` (the counts `lain export` and its html footer share), `Projection::SessionRow`
(what `lain sessions` lists of one file), `Projection::Lineage` (which messages belong to each spawn),
and the 6 `SessionRecord::Replay` projections. `Lineage` is read by `Bench::Session::Lineages` over a
closed file and stepped by `lain watch`'s `LineageFilter` as records arrive, so the live view and the
read-back agree because they run 1 fold.

`"an incremental fold"` (`incremental_fold.rb`) holds a projection to 2 laws that every projection
carries and a third that only some do:

- Persistence. A projection and the one its step answers are both `Ractor.shareable?`. Shareable
  means deeply frozen, so a step that moved its receiver would have had to find it unfrozen.
- Chunked equals whole. The projection over a file's newline-terminated lines equals the one
  stepped through a `Journal::Tail` fed the same bytes cut anywhere: byte by byte, at every 2-way
  cut, with a multibyte character split and the last line left unterminated. That is what a
  follower sees of a file still being written.
- Homomorphism, for a projection that declares `#combine`. The group reuses `"a monoid
  homomorphism"`, taking record lists as spans: 2 halves folded apart and combined equal the whole.
  `Redactions` declares it (`+` on both counts). `Lineage` and `SessionRow` do not, and say why in
  their doc comments: a record joins a lineage through one that landed before it, and a rewind and
  the turn that lands it can fall on either side of a cut, so a fold of the halves loses the links
  that cross the cut.

The population is a list of record lists as `Telemetry.read` answers them, with `Untyped` among them,
and the group checks that some list holds more than 1 record so a step follows a step.

`"a round trip"` (`round_trip.rb`) states the law a writer and its reader hold together:
`parse(render(x)) == x`. `spec/lain/telemetry/round_trip_spec.rb` holds every claimed
`Telemetry` record to it through the Journal's bytes, so a field the writer drops or reshapes, or a
String that comes back a Symbol, fails there. Its negative reads the group's battery directly, as
the other groups do: a lossy pair under a lenient parse gives `:fails`, because a strict parse would
surface the loss as an exception instead.

### Meet-semilattices

A [meet-semilattice](glossary.md#meet-semilattice) is a partial order where any 2 elements
have a greatest lower bound, their *meet* (necessarily unique when it exists; that is what
"greatest" means in a partial order). `gcd` over integers is one, and so are `min` over numbers
and longest-common-prefix over paths. The laws
(`spec/support/shared_examples/meet_semilattice.rb`) are
[idempotence](glossary.md#idempotence), commutativity, associativity, and "a meet sits below
both operands", and knowing whether an operation obeys them tells you whether "the" meeting point is
even a coherent phrase.

`git merge-base` is the instructive example because it is 2-faced. On linear or first-parent
history it is a genuine meet: "where do these 2 histories last agree?". In general it is not,
and git's own `--all` flag is the confession: a criss-cross merge leaves several maximal bases
and no greatest one. One Store's DAG answers the question 3 ways, each an order of its own, and
where each one's claim is held says which side of that line it falls on:

- Render ancestry, `Lain::Ext::Dag::RenderAncestry` (Rust; its Ruby module went with the Ruby
  DAG on 2026-10-20): first-parent render edges only. The chain is linear, so the meet exists and is
  unique. Held to the group through `Ext::Timeline#meet` in `spec/lain/rust/timeline_spec.rb`, by
  `declare_meet_semilattice!` in `cargo test`, and against `#meet` in `spec/lain/rust/dag_spec.rb`.
- Causal ancestry, `Lain::Ext::Dag::CausalAncestry` (Rust): reachability over both edge kinds.
  Not a semilattice: a criss-cross fan-in leaves incomparable maximal common ancestors, so no
  greatest lower bound exists at all, and the answer is the *set* of maximal ones,
  `git merge-base --all`'s shape. The type implements `MaximalLowerBounds` and never
  `MeetSemilattice`, and `spec/lain/rust/causal_meets_spec.rb` includes no law group for the same
  reason.
- Dominance, `Lain::Ext::Dag::Dominance` (Rust): the deepest common
  [dominator](glossary.md#dominator-immediate-dominator-dominator-tree) over the union graph.
  A node's dominators are totally ordered, so uniqueness comes back, which is exactly what a
  checkpoint primitive needs. Declared through the macro, so `cargo test` runs the 4 laws, and
  `spec/lain/rust/dominator_meet_spec.rb` runs the Ruby group with dominance injected as the order.

The criss-cross that separates them, arrows pointing to parents as the
[DAG](glossary.md#directed-acyclic-graph-dag)'s edges do:

```mermaid
flowchart BT
  A --> R["R"]
  B --> R
  C["C (head 1)"] --> A
  C --> B
  D["D (head 2)"] --> A
  D --> B
```

`causal_meets(C, D)` is `{A, B}`: both are common ancestors, neither is an ancestor of the
other, and any singleton answer would be arbitrary. `dominator_meet(C, D)` is `R`, the latest
event *every* path to both heads passes through, and therefore the latest point no in-flight
branch can bypass: the safe place to synchronize or compact. Same graph, different question,
and only the lattice-lawful ones may be used where the code assumes a unique answer, which, for
the 2 Rust orders, the compiler now enforces rather than a reader.

A fourth meet lives outside the DAG. `IntervalPartition#meet` is the common refinement of 2
partitions of one span, and it is the pairwise intersection of their ranges rather than the union
of their cut points. The distinction is not pedantry: these partitions are partial, a gap is a
stretch no range claims and the derivation retains verbatim, so a cut-point reading fills the gaps
and proposes a collapse neither operand asked for. It also breaks both properties the meet exists
for; meeting with the uncut partition stops answering the other operand, and the result stops
refining its own operands. The order it is a meet of is `#refines?`, and its spec holds it to the
group over an exhaustive population rather than a sampled one: all 34 partial interval partitions of
`0..3`, small enough to enumerate outright, with every pair and triple checked beside the group's
sampled draws.

### Attenuation

`"an attenuation"` is the one law group whose motivation is a security property rather than a
compositional one. `spec/lain/toolset_spec.rb` includes it over `Toolset#only`, with `#except` as its
dual. The dual rides on the same inclusion instead of being a second one, because `except(x)` *is*
`only(names - x)` and that equation is one of the laws.

Seven laws, and 2 of them are raises: chaining `except` over the same names, and attenuating outside
the previous request. The partiality is the structure rather than a rough edge on it, and pinning the
raises is what keeps the operation from looking total. The alternative reading of the chained
`except`, "run it twice from the parent", is `f(p) == f(p)`, determinism wearing idempotence's
clothes, and it would hold no matter what the operation did.

Monotonicity is where the absent join is checked, and the sentence to take away is that a capability
the *receiver* lacked is not the security property, while a capability the attenuation dropped
is. Bounding a result by the receiver's names is nearly free and certifies nothing, since `only`
fetches out of the receiver's own index. The law is `observed(only(s, r)) ⊆ r`, probed with the
dropped names as well as the kept ones, and `observed` reaches the surface that authorizes rather
than the surface that reads: a `Toolset` correct in `#names`, `#each`, `#to_schema` and `#digest` and
lying in `#include?` and `#fetch` passed every other law in the group while a dropped tool dispatched
end to end. That escape is now a spec, run through the real `Agent::ToolRunner` and
`Effect::Handler::Live`.

There is no join, and no negative example for one either: a law group that no operation is held to
would be a claim with no consumer, so the reading lives in `toolset.rb`'s doc comment and
monotonicity is what holds it: union exists only at construction, below the trust boundary, where
`Tools::Subagent#child_union` assembles a child's set out of tools the parent already holds. The
claim covers the model-facing surface and says nothing about the Ruby object graph:
`only(:subagent).fetch("subagent").attenuates_from` hands back the whole un-attenuated union, and a
spec pins both halves so neither drifts into the other.

A sandbox grant narrows the same way, and its law is a subset one. The requesters a grant covers are the
asker and those below it (`Sandbox::Grants::Entry#covers?`), so what a child holds is the chat's own agent's
grants plus its own, never a sibling's, and a grant made for a child never reaches the chat's agent. Nothing
can be recorded that would cover more than its asker: a requester that is not the chat's own agent but is
named like it is refused at `Grants#grant`, and a project's `grants` config line counts only for `always_ask` unless the user's file allows more. That
group is not `"an attenuation"`, which is about a `Toolset`; `spec/lain/sandbox/grants/entry_spec.rb` and
`grants_spec.rb` pin it, and no shared group runs over it.

### Deliberate negatives

The pattern above (Summarizing's failing homomorphism, causal ancestry's missing semilattice impl)
is deliberate policy: where a structure's *absence* is a design decision, that absence is asserted
as executably as a presence (an example that makes the law fail, or a type that cannot take the
impl), because a negative living only in a comment rots silently while the spec suite stays green.
Two more instances shape the compaction design:

Derivation is not monotone. Timelines are ordered by prefix, and the tempting model is that
compaction respects that order: extend the source, and the derived chain extends too, sharing
its prefix. It does not (`derive(T1) <= derive(T2)` fails even when `T1 <= T2`), for 2
independent reasons: a retained turn re-committed under a different parent chain gets a
different digest, and the `keep_last` window slides. (In the glossary's categorical terms:
derivation is not a [functor](glossary.md#functor) between the prefix orders.) The wrong
model is extending from the last derived head unconditionally, and 2 specs go red if anyone
"fixes" the code toward it; `Derivation::Resume` extends only when the held seam and the
prefix digests match what a full derivation would produce, and is otherwise refused.

Full re-derivation stays affordable because the derived
chain is bounded by `keep_last`, not by history length. A held compaction cut changes what
the negative means without making it false: the cut is a source digest passed in, not a derived
head held, and while it holds with nothing new collapsing the derived chain *does* extend as the
source does, because the replacement's bytes and parent chain are identical turn to turn. That
monotonicity between advances is the cut's purpose, and `derivation_spec.rb` and
`source_spec.rb` pin it beside the uncut negative. With a cut held, the derived chain is bounded
by the held replacements plus the turns since the cut, not by `keep_last` alone; the
content-addressed Store writes only the new ones.

The preimage is the record. A compaction maps source turns to derived events, and a
replacement's `causal_parents` records which source turns collapsed into it: the
[fiber](glossary.md#fiber-preimage) of the map over that replacement, in the glossary's
vocabulary (no relation to Ruby's `Fiber`). A retained event's preimage is the singleton you
can read off the event itself, so its causal set is stored empty: nothing collapsed here.

Replacements' preimages plus retained turns cover the source span exactly once, and nothing
else is stored: no side table of "what became what", because the derived chain *is* the mapping
read backwards, which is what makes re-deriving an edge and comparing it possible at all.
A causal parent the `Store` has not seen raises, so a preimage is never silently incomplete.
This is also why a strategy is deliberately not an
[endomorphism](glossary.md#endomorphism) on message arrays: a bare
`#call(messages) -> messages` would compose beautifully and destroy the preimage.

```mermaid
flowchart LR
  subgraph SRC["source timeline"]
    t1 --> t2 --> t3 --> t4 --> t5
  end
  subgraph DER["derived chain, bounded by keep_last"]
    r["replacement<br/>(collapse of t1..t3)"] --> k4["t4 retained"] --> k5["t5 retained"]
  end
  r -. "causal_parents: the preimage {t1, t2, t3}" .-> t1
  r -.-> t2
  r -.-> t3
```

Purity is held the same way, by `"a pure operation"`: an operation that reaches no mutable state.
`Strategy::Identity`, `Elide` and `ElideToolObservations` are held to it in their specs;
`Summarizing#blocks` and `SummarizeConversation` are shown failing it, because each holds an oracle
(a live model call, per the compaction section above: equal inputs need not answer equal outputs),
which is precisely why re-deriving their edges needs the journalled answer rather than the edge
alone. The negative is a spec, not a runtime classification: nothing in `lib/` reads a purity
claim back to classify a drifted edge.

A monoid action has no group, and the reason is a worked negative. A fold looks like a monoid
action: `act([], s) == s` and `act(L + R, s) == act(R, act(L, s))`, with a list of records
acting on a state. There is no group for those 2 laws, because both are theorems of `inject`
over any step function, mutating ones included. Folding
`L + R` is folding `L` and then folding `R` from where `L` stopped, whatever the step does, so the
battery could never read `:fails` and a law that cannot fail holds nothing. What a projection can
get wrong is what `"an incremental fold"` checks instead: that a step leaves its receiver alone,
that a cut file folds as the whole file, and, for a projection that can combine, that 2 halves
folded apart equal the whole. The same test applies to a new group proposal: find an operation
that violates the law, or the group is a restatement of the language.

### Holding an operation to a law

For a new operation with compositional shape (a `>>`, a `+`, a merge, a collapse), the
checklist is short:

1. Find the law's group in `spec/support/shared_examples/`. If there is none, write one: named
   laws, and a battery the group runs if the structure's absence is ever going to matter.
2. Write the `include_examples` in the operation's own spec, at its mirrored path, with the
   population inline; a generator or a thunk over a list. Make it non-empty, include the draws
   that bend the law hardest, and do not build it only through the operation under test.
3. If the structure is deliberately absent, write an ordinary example instead: run the battery
   through `AlgebraLaws.outcomes`, require the law it turns on to be `:fails` and nothing to have
   raised, and exhibit the witness that shows why.
4. For an order implemented in Rust, add it in `ext/lain/src/algebra.rs`: write its
   `impl MeetSemilattice` by hand and invoke `declare_meet_semilattice!(Order, tests: …, population: …)`
   beside it, which writes the sealed marker and the 4 law tests over that population, or
   implement `MaximalLowerBounds` for a set-valued one, then include the Ruby group in the binding's
   spec under `spec/lain/rust/`.

What the discipline buys, concretely: a strategy-description space the bench can enumerate
rather than curate (the free monoid); bracketing ruled out as a source of prompt variation
(associativity certifies the composition operator, and `Context#render`'s purity is what
extends that to the request bytes); token totals independent of fold order (commutativity); a
compaction audit with no bookkeeping tables (preimages); a checkpoint primitive that is
provably unique where the naive one provably is not (dominators versus causal meets); and Rust
orders held to the same law names the Ruby groups use, with the render order passing *the same
unchanged group* against the binding, and the deleted Ruby's answers frozen in a corpus the
extension must reproduce, which is how a port is known to be a swap rather than a rewrite.

## The phone surface and the epic gate

**The phone is one more surface over the same agenda, never a second authority.** With `remote
relay:` set, the lain-daemon runs the relay worker on the paired-devices file and the listen address.
The address must be loopback or this host's `tailscale0` address (`Config::Builder` refuses an
all-addresses spelling, and the relay refuses any other), and the relay confines itself with Landlock
before it serves. `lain remote pair` and `lain remote revoke` write the devices file
(`Remote::Devices`, 0600, one token digest per device name); the relay rereads it each second, so
neither verb restarts it and a revoke closes that device's connection. `Approval::RemoteSurface` is
the chat's side: it folds what waits on a human (this chat's parked calls, the project's held gates,
open questions: `Remote::Agenda`) into a masked view (`Remote::Agenda::View`, with paths in a refusal
hidden), publishes it through the chat's daemon registration, and takes answers back as pushes with
`:human` authority naming the device. A gate is published under a key of its rows' artifact digests,
so 2 chats in 1 project show it once and a wave with any row asked again is a new item. An answer the
desk beat leaves a `remote_answer_lost` record. A dead relay degrades the surface with a recorded
`capability_degraded` and a `phone surface off` line in the chat, never the chat itself; a daemon
restart is not a death, and the surface publishes everything again. With `remote ntfy:` set, the
lain-daemon sends the notice, from its main process and never the confined worker, which has no
network. The worker reports each item's opening and closing on its uplink, and the daemon sends 1
notice per phone item that has had no answer for 60 seconds: a title and an Open link to
`lain-remote://item/<phone id>`, and nothing of the item. A chat that reconnects to the same daemon
is not announced again; the set lives in the daemon's memory, so an item still waiting after a daemon
restart, which mints new phone ids, is announced once more. The daemon bounds what the confined
worker can make it send: at most 30 notices per minute-long window, and a window that dropped some
is followed by 1 summary notice (`lain: N more items waiting`) with no link. The TLS roots of an
https topic are the system's as OpenSSL finds them: `SSL_CERT_FILE` replaces only the default file
and `SSL_CERT_DIR` only the default directories (on macOS a set variable replaces the keychain).
The proxy variables (`http_proxy`, `https_proxy`, `no_proxy`) are passed to the daemon, whose HTTP
client picks the proxy as it does (`HTTPS_PROXY` before `HTTP_PROXY`, `NO_PROXY` respected). The daemon that hosts the worker is described under
[lain-daemon](#lain-daemon-the-per-user-daemon).

**Every reader of an epic gate reads one fold.** A `gate_decision` record carries an
`Approval::Verdict` or, for a gate that parked, `Epic::GateDecision::Deferred`, and `Epic::Signoff`
folds those records per partition into what stands:
`SignoffQueue`, `Epic::Gate`, the held-gate check, landing approvals, the planning view and the
adjudicator all ask it, so a deny revokes an earlier approval everywhere, only the standing digest
counts as approved, and a hold settles nothing. `spec/gate_decision_fold_discipline_spec.rb` names every
other `lib/` reader of gate decisions. A park is read off its verdict, never off its policy, and a
record with no verdict is refused as unreadable. The stage boundary reads research at the digest
`research.md` holds now, from one digest source shared by `epic_submit`, `lain epic approve` and the
adjudicator, so an edited research document closes the plan stage again. The epic plan is approved
only at its structural digest (issues, edges, titles, criteria), so a status flip, which routine
work rewrites in `epic.md`, keeps the approval while a split, merge, retitle or criteria edit stales
it. An edit to an issue's description, subject or level is signed again at that issue's plan, whose
digest covers them. `epic_review` journals an `epic_reviewed` record (`Epic::ReviewResult`): the
digests its critics read and the findings of a closing block parsed strictly, anything else being
unparsed with its raw lines shown.
`epic_submit` takes that record's id, and the gate question marks it current or stale against the
digest being signed.

## Everything else, mapped

Subsystems without a section above, each self-documented in its own index file:

| Area | Files | What it is |
|---|---|---|
| Skills and roles | `lib/lain/skill/`, `lib/lain/role/` | config values, not behavior. A role is an attenuation plus a prompt slot; `Role::Catalog` is the one place its tool set can change |
| Prompt slots | `lib/lain/prompt/` | the `.lain/slots/` fills and the shipped ERB templates `Slots.load` renders the system prompt from |
| Plans and Gherkin | `lib/lain/plan/`, `lib/lain/gherkin/` | a content-addressed IR for acceptance criteria a grader can attest against |
| Approval | `lib/lain/approval/` | the queue tier-3 calls park in, with racing surfaces (TTY, the editor's list), and the judge-first rung `auto` approval uses |
| Structural search | `lib/lain/structural/` | the Ruby side of `ext/lain`'s AST/tree-sitter search |
| Friction and dogfood | `lib/lain/friction/`, `lib/lain/improvement.rb`, `lib/lain/consolidation.rb` | offline passes that read a finished journal back into knob guidance, harness-improvement notes, and memory |
| Session and worker env | `lib/lain/session.rb`, `lib/lain/worker_env.rb` | the read-set/write-set a tool resolves against, and the per-tool cwd that is never `Dir.chdir`'d |
| Atomic writes | `lib/lain/atomic_file.rb`, `bin/dup-census` | `AtomicFile` owns write then rename (`mode:`, `fsync:`, `dir_mode:`), and `bin/dup-census --check` is its guard. It allows 5 hand-rolled writers by name: `remote/devices.rb` `replace` (the relay accepts only `.devices.<hex>` scratch names), `gateway/token_file.rb` `write` (its scratch prefix is swept by name), `boot/frozen_load_path.rb` `write_atomically` (it runs before any gem or Lain constant exists) and `review/queue/pending.rb` `keep` (a no-clobber publish: its link fails with EEXIST where `AtomicFile` would replace a newer review) and `provider/response_wal.rb` `retire_file` (it streams a log of up to hundreds of MB through gzip, and `AtomicFile` takes the whole bytes) |
| Telemetry | `lib/lain/telemetry.rb`, `lib/lain/telemetry/` | the index holds the `Journalable` duck, the `Carriers` namespace, and `Telemetry.fixed_point`; one file per record holds 41 of the kinds that answer the duck, 30 of those with a construction contract; 28 named `Telemetry::Carriers` entries, each beside the record that checks it, plus 2 anonymous `declare` blocks. This subtree is not the whole vocabulary; see below |

**How many journal record types there are, and how to re-derive it.** Two mechanisms produce
NDJSON records, so any single number needs its criterion stated.

*Classes answering `#to_journal` through `Telemetry::Journalable`*; the criterion is
`klass < Lain::Telemetry::Journalable`, which counts inheritance as well as `include`
(`Telemetry::RequestResent` subclasses the `RequestSent` event in `telemetry/request_sent.rb`
and is the one a grep for `include` misses). That is 53 classes, each with a distinct
`journal_type` string: 34 inside `lib/lain/telemetry/` and 19 defined elsewhere; `Epic::GateDecision`,
`Epic::Gate::Adjudicator::GateEvidence`, `Epic::IssueTransition`, `Epic::StageTransition`,
`Compaction::Source::CompactionDecision`, `Compaction::Source::CompactionPrepared`,
`Compaction::Source::CompactionApplied`, `Compaction::Source::DerivationRefused`,
`Supervisor::DrainTimedOut`, `Supervisor::Restart::Restarted`,
`Supervisor::Restart::WorkspaceBlob`, `Middleware::RefuseUnpermitted::Refused`,
`Tools::Subagent::Stagger::{Dispatched,Released}`, `Arm::DualLedger::LedgerTransition`,
`CLI::FleetWindows::WindowsCapped`, `Improvement`, and the 2
`Tool::SpawnPolicy::PrefixStrategy::SiblingTemplate` records. Re-derive with
`ObjectSpace.each_object(Class).select { |k| k < Lain::Telemetry::Journalable }` after
`require "lain"`.

> ⚠️ Those 3 figures are stale, and re-deriving is the point of the recipe above. Run as
> written on 2026-08-17 the tree answers 75 / 38 / 37, not 53 / 34 / 19; the enumerated list
> is short by around eighteen classes that later cards added without re-counting. They are left as
> found deliberately: incrementing a number known to be wrong by 21 would signal "verified" where
> the truth is "inherited", and a full correction is a documentation audit rather than a line in
> whichever card happens to add the next record type. Trust the recipe, not the digits.
> Re-run on 2026-10-17, after `Compaction::Prepared` was deleted, it answers 114 / 66 / 48.
> `CompactionPrepared` and `CompactionApplied` add 2 to the total and to the third figure (re-run on 2026-10-17 after this plan's records: 116 / 66 / 50, total / in `lib/lain/telemetry/` / elsewhere).

*Records written as plain Hashes, with no `Journalable` class behind them*; at least 10 more:
`session` / `turn` / `rewound` (`session_record.rb:27-29`, and `bench/session.rb:67-68` writes the
first 2 for the bench), `journal_error` (`journal.rb:276`, `approval/parked/queue.rb:364`),
`approval_decision` (a hand-written `#to_journal` at `approval/parked/queue.rb:203`, over
`tool_use_id`, `requester`, `tool`, `surface`, `verdict`, `timed_out` and `latency`; the
`tool_use_id` is what pairs a decision with its `awaiting_human`, and because one call can park
twice, at the path gate and again at the release, records within an id pair in order),
`goal_iteration` / `goal_iteration_dropped` / `goal_pin` / `goal_pin_missed` (`cli/goal_driver.rb`;
an iteration a late human line withdrew before dispatch writes a `goal_iteration_dropped`, so the
iterations that really ran are the `goal_iteration` count minus the drops), and
`live_replay` / `live_replay_turn` (`bench/live_replay.rb:101,90`). That list is a floor: it is
what a sweep of `"type" =>` literals in `lib/` turned up once content blocks and JSON Schema
fragments were excluded, not a proof of completeness. A reader of the NDJSON should discriminate
on the `type` string and always have an `else`.

## lain-daemon: the per-user daemon

One `lain-daemon` runs per user and runtime directory, started on demand by whichever lain needs it
first (`Lain::Daemon.ensure`, under a lock beside the socket) and by `lain daemon ensure` at login.
The Ruby side is `lib/lain/daemon.rb` (start, attach, replace, stop), `lib/lain/daemon/launch.rb` (the
argv, the environment and the digest that says whether a running daemon is this launch's),
`lib/lain/daemon/registration.rb` (a chat's connection to it) and `lib/lain/cli/daemon_command.rb`
(`lain daemon`). The binary is `crates/lain-daemon`, with `main.rs` holding the method table. Its
socket path, trace path and run settings arrive in argv and its ntfy topic and launch digest in the
environment, because path policy stays in Ruby. Every call passes a uid check at dispatch, and a
caller that is not the daemon's user is refused.

A launch whose digest differs from the running daemon's replaces it only when no chat is registered and
no run is live; otherwise `Daemon.ensure` says what it waits for and keeps the old one.
[docs/users/remote.md](../users/remote.md) is the user's side of the phone path.

- The registry (`registry.rs`). Each chat calls `session.register` over its own connection, and
  the daemon accepts it only when the peer pid is the pid the chat names. A session lives as long as
  its connection. The registry answers `session.list`, routes a review offer to the chat it is for
  (`offer.send`, with the chat's outcome returned through `offer.reply`) and finds the registered
  session a run's process descends from. A chat that loses the daemon reconnects and publishes
  everything again (`Daemon::Registration`).
- The relay worker (`relay.rs`, `relay/agenda.rs`, `relay/devices.rs`, `crates/lain-wire`). With
  `--relay` the daemon starts its own binary as `lain-daemon relay`, a Landlock-confined child with an
  empty environment whose stdin is a socket pair to the daemon, and stamps each forwarded item with the
  publishing chat's registration. A worker that exits is not restarted today: `daemon.info` reports
  `relay: unavailable`. [The phone surface](#the-phone-surface-and-the-epic-gate) section has the rest.
- ntfy from the main daemon (`agenda_watch.rs`, `ntfy.rs`). The worker has no network, so the
  daemon, not the worker, posts the notice for an item still open after 60 seconds, with its topic read
  from `DAEMON_NTFY_TOPIC`. The same section has the notice's shape and bounds.
- The run supervisor (`supervisor.rs`). `run.start` takes a kind from a closed set, `epic` (a
  headless `chat --non-interactive --approval auto --human remote` running `/implement-epic SLUG`),
  `chores` (`lain todos drain`) and the daemon's own `review-poll` (`lain queue poll`), and builds
  every argv itself from `--ruby` and `--lain`, so no caller supplies a command. A run is its own
  process group with a log under `$XDG_STATE_HOME/lain/daemon/runs/`, and `run.stop` sends TERM to the
  group and KILL after 70 seconds, past the chat's own 60 second shutdown grace. The supervisor matches
  a run to the session it registers and reports when that session has something parked, which
  `lain daemon herdr-sync` shows in herdr. The run's environment is an allowlist
  (`Daemon::Launch::KEEP` and `RUN_ENV`). `ANTHROPIC_API_KEY` is the only secret-shaped name in it,
  and only the daemon and its runs have it; the relay worker has an empty environment.
- The periodic review poll (`periodic.rs`). Every 5 minutes, starting at once, the daemon starts a
  `review-poll` run for the user (only with `--poll-user`, set when the user config has a `github`
  verb) and 1 `lain queue poll --root R` for each registered root whose chat sent `project_poll`; a
  project is first polled at the tick after its chat registers.
  A tick while the last poll of that root still runs is skipped, and a tick the daemon was too busy to take is
  dropped, not repeated.
- The spawner (`spawner.rs`, `lib/lain/daemon/spawner.rb`). The daemon boots a `lain daemon
  spawner` Ruby process as it starts (`Supervisor::warm`), before any run asks for one. It `require`s lain once and then forks each
  run from itself, reading JSON lines on its stdin. A fork answers in about 40 milliseconds against about 700 for a fresh `exe/lain`
  boot. It forks only while it has 1 thread. It also binds `$XDG_RUNTIME_DIR/lain/spawner.sock` (Linux only, mode 0600) in the same
  `select` loop, where `exe/lain-pane` sends a pane's terminal as a descriptor with a request; the spawner forks the program onto it,
  after the program waits for the client's go line. A pane's waiter leaves the spawner's process group, so the daemon's kill of that
  group does not take a live pane, and the spawner's exit reports cover run pids only. A pane is forked only for the same `exe/lain`,
  the same Ruby and the same Ruby build as the client's, so another install is answered `stale` to that client alone, and the client
  execs its own fallback, which is also what happens with no daemon, `LAIN_DAEMON=off`, a bare or relative launcher, a non-Linux host
  or any client-side failure. When lain's own files change, the spawner closes and unlinks the pane socket and writes an unsolicited
  `stale` line; the daemon starts a fresh spawner at once without killing the old, which drains its runs and panes, and asks the
  pending request again of the fresh one. At most 3
  spawners start in a minute, after which runs start by exec. A start the spawner does not answer within 10 seconds is made by exec
  too.

The daemon's local socket reaches every process running as the user, so what a caller can do is the
boundary. It can register itself, publish items stamped with its own registration, and send an offer.
It cannot answer an approval, register as another process or start a run with an argv of its own.
Only a paired phone answers. A bash profile that confines gets no daemon socket.

## `ext/lain` vs `crates/lain-daemon`: the placement rule

The rule, verbatim from `CLAUDE.md`: anything async, I/O-bound, or isolation-relevant lives
out of process (`crates/lain-daemon`, msgpack-RPC over a Unix socket); data-structure work lives
in-process (`ext/lain`, magnus, pure and synchronous). `ext/lain/CLAUDE.md` restates the same
line and adds the mechanical reason: driving an async runtime from inside an FFI call while
holding the GVL is a known hazard, and an in-process sandbox is not a sandbox. Today
`crates/lain-daemon` is the per-user daemon: it registers chats, holds the agenda, and runs the
phone relay as a confined worker. The isolation work
that exists lives in its sibling `crates/lain-fence`.

`ext/lain` denies `clippy::print_stdout` and `clippy::print_stderr` at the crate root, matching
what the `Lain/TerminalOutput` cop enforces on the Ruby side. It does not forbid `unsafe`:
`lib.rs` has 6 `unsafe` sites, all confined to the magnus FFI boundary (`classname` and
`as_slice`).
`#![forbid(unsafe_code)]` lives on `crates/lain-daemon` instead, whose `main.rs` carries it at the
crate root alongside the same print denies.

`ext/lain/src/` today holds `canonical.rs` and `digest.rs` (the Rust side of `Canonical`
hashing); `dag.rs`, `event.rs` and `graph.rs` (the persistent Merkle DAG, and the union-graph
queries over it; dominance and causal ancestry); `algebra.rs` (the 3 orders over one Store as
types; the 2 semilattices behind the sealed `MeetSemilattice` trait); `bm25.rs`, `astgrep.rs`, `treesitter.rs`,
`fuzzy.rs` and `prompt.rs` (pure, synchronous work: in-memory BM25, the AST/structural search
backing `lib/lain/structural/`, completion's fuzzy matcher and the prompt format DSL);
`read_text.rs`, the one string boundary every text-taking binding reads through; and `lib.rs`, the
magnus bindings.

**Which structures earn a binding**, and why `Timeline` is the first candidate: Ruby has
no persistent map with structural sharing *between versions*, so a speculative branch that
snapshots state pays `Hash#dup` at O(n) where a HAMT forks in O(1). That asymptotic gap is the
argument, and "Rust is faster" is not. The gap is latent today: `Cargo.toml` says so
explicitly, because the Store mutates one map in place and no Timeline retains a prior version,
so the current O(1) `fork` comes from the handle plus content addressing rather than from the
HAMT. The binding earns rule 2 of `docs/devs/rust-bindings.md`'s 5 only once speculative branching
snapshots
the map. Until 2026-10-20 pure Ruby shipped first and stayed, because the property tests had to
pass unchanged against both implementations. That day the Ruby `Event`, `Store` and `Timeline`
were deleted, and a port is now held to its laws natively in `cargo test`, to the shared groups
in `spec/lain/rust/`, to a frozen conformance corpus of the old implementation's answers
(`ext/lain/corpus/`), and to a `cargo-mutants` sweep run by hand (`docs/devs/rust-bindings.md`, rule 5).
Dominance and causal ancestry have been Rust-only since 2026-09-14, held to written-down fixtures
as well.

The shareability trap held for the port: a magnus-wrapped object is not `Ractor.shareable?` for
free, and `Ractor.shareable?(event)` staying `true` is spec'd mechanically. `Ext::Event` and
`Ext::Payload` are `frozen_shareable`; a new wrapped value object must establish the same.

`crates/lain-daemon` is a separate binary: a msgpack-RPC daemon on a Unix socket whose path
arrives via argv, because path *policy* stays in Ruby (`Paths#runtime_dir`) and the daemon never
computes its own. `crates/lain-rpc` is the codec and server it is built on. The relay worker
(`relay.rs`, with `crates/lain-wire`) is the phone relay, confined by Landlock and refusing to
start unconfined (a non-Linux build returns `StartError::Unconfined`), the out-of-process side the
placement rule reserves for async and network-facing work. `crates/lain-fence` is the other
out-of-process crate, a binary that applies Landlock and a seccomp filter to itself and execs one
command (see the sandbox section above).

`lib/lain/core.rb` is the Ruby half: `Core::Client` owns the wire over an injected
`Core::Transport`, with one reader-loop fiber demuxing an `msgid -> Promise` map over
out-of-order completions. Both `ext/lain` and `crates/lain-daemon` are real, built crates today.
