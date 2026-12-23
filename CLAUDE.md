# Working on Lain

Lain is the agent you develop with, and it carries a **study bench** where lain's own developers
prove that an architectural or process idea really pays off. The bench makes context strategies,
tool designs, and orchestration tactics swappable, observable, and comparable, so a choice is
measured where it can be. The test for a feature is whether it removes a step from a real day of work.

The committed plan is `ROADMAP.md`'s `## Status` and `## Milestones` — read it before deciding architecture.

This file is the **rules**. The evidence behind them lives next door, and each rule below
links to its own:

| | |
|---|---|
| `docs/devs/architecture.md` | how the system is put together, subsystem by subsystem |
| `docs/devs/toolchain-traps.md` | failures that are not what they look like — read before believing a red suite |
| `docs/devs/spec-suite-performance.md` | worker counts, profiling, allocations; read before changing how the suite runs |
| `docs/devs/rust-bindings.md` | the five tests a capability passes before it earns a binding |

## Toolchain

The shell's default `ruby` is the wrong one. This project needs **4.0.10, from mise**; 4.0.6 is the floor, because 4.0.5
crashes the VM under `rake pspec`. `.envrc` handles an interactive shell that has `cd`'d in;
non-interactive callers (agents, scripts) prefix with `direnv exec .` or export it themselves:

```bash
eval "$(mise env -s bash ruby@4.0.10)"
export LD_LIBRARY_PATH=/home/linuxbrew/.linuxbrew/lib   # OpenSSL; see toolchain-traps
export TMPDIR="$HOME/tmp/lain"                          # same filesystem as the repo, required
export LAIN_SPEC_WORKERS=12                             # .envrc is gitignored; a worktree gets none
# CI reads its Ruby from .ruby-version; change the version there
# export LAIN_ENV_PASS=LD_LIBRARY_PATH                  # only where a bash child's Ruby needs it; this box does not
```

```bash
bundle exec rake pspec         # THE suite command: ~220s at 12 workers, 47,299 examples, 2026-12-23.
                               # It always runs the :slow files (it sets LAIN_SLOW=1), and so do
                               # the commit hook and CI, which both go through it.
bundle exec rspec              # the quick local loop: skips the :slow files (spec/support/slow_files.rb).
LAIN_SLOW=1 bundle exec rspec  # every example SERIALLY, ~22m, 2026-09-20 -- 13x the wall, and NOT
                               # "no extra signal": it is how you tell a real failure from a
                               # contention flake. The tmux/nvim/wall-clock specs that red under
                               # 12 workers ran green serially.
bundle exec rspec path/to/one_spec.rb   # one file or one example; a :slow file named by path runs
bundle exec rubocop -a         # safe autocorrect only; never -A
bundle exec rake compile       # builds the Rust extension into lib/lain/lain.so (needs clang)
cargo test && cargo clippy --all-targets -- -D warnings
pre-commit run --all-files     # what the git hook runs
```

Nine tiers are excluded by default (`:api_integration`, `:spike`, `:services`, `:core`, `:live`, `:slow`, `:ollama`, `:ollama_cloud`, `:llama_server`); gated in `spec/support/tags.rb` and its three siblings (`ollama_tag.rb`, `ollama_cloud_tag.rb`, `llama_server_tag.rb`):

```bash
LAIN_INTEGRATION=1 ANTHROPIC_API_KEY=sk-... bundle exec rspec   # :api_integration -- costs money
bundle exec rake daemon:build && bundle exec rspec --tag core   # :core -- the one real-binary wire seam; needs the built lain-daemon
LAIN_LLAMA_SERVER=1 bundle exec rspec spec/integration/provider/llama_server_spec.rb   # :llama_server -- needs bin/llama-rdna start
```

Spec git reads a spec-owned global config (`spec/support/isolated_git_config.rb`); a lib site that
reads the user's config on purpose sets its own `GIT_CONFIG_GLOBAL` in its spec.

Rules, with the evidence in [`docs/devs/toolchain-traps.md`](docs/devs/toolchain-traps.md):

- **Do NOT use `~/.rubies/ruby-4.0.6`** — dead `$LOAD_PATH`, and forcing it with `RUBYLIB` is
  worse than the breakage. **If the suite fails in a way you did not cause, check the
  interpreter before believing it.**
- **`TMPDIR` is shared mutable state between concurrent agents.** A red `pspec` is not evidence
  until nothing else is running. `rake pspec` waits on the suite lock
  (`$XDG_STATE_HOME/lain/locks/suite.lock`); `cat` that file to see the holder. A bare `rspec`
  takes no lock, so a red beside one is still not evidence. `LAIN_SUITE_LOCK_HELD=1` is set only
  by the merge verifier, for the suite it runs inside the lock; exported anywhere else it skips the lock.
  Before trusting a worktree's `git status`, `pgrep -cf '[p]re[-_]commit (hook-impl|run)'` must read 0 —
  the hook autostashes repo-wide, so another worktree's `git status` lies while it runs. **That pattern is precise on purpose**: a bare
  `[p]re-commit` matches any command line merely *containing* the word, your own echo label
  included, so it reads busy on a quiet box. The `[-_]` is not optional: git runs the hook as
  `python -mpre_commit hook-impl`, and the hyphen-only spelling read 0 under a live hook until 2026-11-10.
  pgrep is box-wide, so a hook in another repo counts too; that errs toward waiting, never toward a miss.
- **`LAIN_SPEC_WORKERS=12`** is the measured default *on this box*; `physical - 1` is the worst
  count tried. On 2026-10-02 (a smaller suite) the median wall was 57.7s at 12 workers, 53.7s at 14
  and 53.1s at 16 (5 interleaved runs each); 2026-10-22 is 74s at 12, and 2026-11-04 is 121s at 12 (load 4 at the start). The wall is the larger of the
  slowest file (29s) and the total work divided by the workers (780s / n), plus about 10s of startup. The wall is a MAX over files, not a sum, so **never shard a spec to game the
  packer** — one spec file per public entry point, at its mirrored path. See
  [`docs/devs/spec-suite-performance.md`](docs/devs/spec-suite-performance.md) before optimising anything
  here; profile first, and a cost inside the SUBJECT is an application finding, not a spec one.
- **Check the example COUNT, not just the failure count.** `parallel_tests` reports only the
  examples that SURVIVED, so a dead worker, an OOM kill and a `SystemExit` all look like a pass.

## RuboCop

`rubocop -a` applies only `Safe: true` cops. **`-A` is dangerous here** — an unsafe cop once
proposed a "correction" that would have discarded every turn with no test failure.

**A tripped `Metrics/*` limit is a smoke alarm, not a specification.** The test is SRP, and only
one of its three answers is config: one responsibility badly expressed → extract a private method;
two responsibilities → extract the collaborator (`Agent::Budget`, `Agent::ToolRunner`); one whose
length IS its shape → raise the limit in its own commit and say why there, the rarest of the three.
Numbers and reasons live in `.rubocop.yml`, which is where a raise goes — never an inline `rubocop:disable`.
The headroom is for merging back the classes the old ceiling split, not for new ones to grow into.

## Code style

- **No `next`, `break`, or `redo`** unless genuinely unavoidable. `raise ... unless cond` beats
  `next if cond`; `select` then `each` beats `next unless`; `digest &&= step` beats
  `break if digest.nil?`.
- **`Enumerable` and `Enumerator` are the good abstractions.** A method that yields composes.
  `include Enumerable` over reimplementing `map`; return an `Enumerator` rather than an Array a
  caller may not want; `each_with_object`/`inject` before an accumulator you mutate by hand.
  `Enumerator::Lazy` is how a Timeline walk stays O(1) in memory.
- **SOLID, read through Sandi Metz.** Small objects, one responsibility each; depend on
  messages, not on types; inject collaborators rather than construct them.
- **Null Object over `nil` checks.** `Sink::Null` is the exemplar — no caller ever writes
  `if sink`. A `nil` guard repeated at three call sites is an object waiting to be named.
- **TDD is what finds the seam.** Writing the spec first makes a dependency visible and forces
  it to be injected. `Provider::Mock` and `Effect::Handler::Mock` exist because specs needed them.
- **ActiveSupport is welcome where it earns its place** — `ActiveSupport::Concern` especially.
  Judge each core extension on whether it preserves **loud failure**: `StringInquirer` was
  rejected because `method_missing` makes a typo (`.setled?`) return `false` in silence.
- **Tool input goes through `Tool::Input`** (ActiveModel): one declaration yields both the JSON
  Schema the model sees and the local validation, so they cannot drift. Those validations check
  **shape, not safety** — read the comment atop `lib/lain/tool/input.rb` before adding a
  validator that sounds like a security control. It is not one.
- **Comments are minimal, and explain WHY.** If a reader cannot tell *what* the code does, that
  is a defect in the code — extract a named method until it reads. Comment only what is
  *forced*: a wire-format quirk, a cop's false positive, a performance shape. Match
  `lib/lain/epic/graph.rb`.
- **Value objects are deeply frozen.** `Ractor.shareable?(event)` must stay `true` — the
  mechanical statement of "no reachable mutable state". There is a spec.

## Comments

The rule above says a comment explains WHY. These say how much of it there may be, and what
one is allowed to cite. `bin/comment-census` measures all three and is the worklist.

- **Density is set by an exemplar, not by a ratio.** `lib/lain/epic/graph.rb` is the measured shape:
  **0.77 prose:code, longest comment block 13 lines**, measured 2026-10-20. It replaced
  `lib/lain/timeline.rb` (0.79 and 16), deleted with the Ruby DAG. Write toward that file rather
  than toward a number — the mandate is *whatever comments remain are genuinely useful*, and a ratio
  met by deleting a reason is a failure wearing a pass's clothes. For scale, the census read `lib/`
  on 2026-09-12 at 61,518 prose against 51,296 code (1.20:1), 471 of 773 files carrying more
  comment than code.

- **YARD tags are exempt from all of it.** ~4,900 lines across `lib/` and `spec/`, and they
  carry the shape a reader skims by: `@param`, `@return`, `@!attribute` and their kin are
  never what a density argument is about. The census counts them as their own figure for
  exactly this reason.

- **Ticket references are banned in comments — every project-internal `<LETTER><NUMBER>`
  scheme.** `T15`, `F31`, `B12`, `E4`, `AC 2`, `OM-6`, `CE-5`, `RES2`: all out, and there is
  **no exempt tier**. QA finding numbers go with the rest, on the human's ruling that a
  citation's value is ephemeral while the work is in flight and that git history is the
  archive afterwards. **What replaces a citation is the reason in words** — never delete the
  surrounding sentence to lose a number, and a comment that only ever said "F31" was
  carrying no reason at all, so that one goes whole.
  - **Scope**, and exactly what the checker scans: `lib/`, `spec/`, `lib/lain/frontend/neovim/runtime/*.lua`.
  - **Not Rust.** `///` and `//!` under `ext/lain` and `crates/` are doc *attributes* held up
    by `#![deny(missing_docs)]`: deleting one is a denied lint and orphaning one is a compile
    error. A rule wider than its enforcement is false on landing, so this one stops at Ruby
    and Lua — and `spec/lain/comment_census_spec.rb` reads the scope named here back out of
    this file and compares it against what `bin/comment-census --check-tickets` really opens.
  - **A third-party identifier is not a ticket, and the letter cannot decide which is which.**
    `E4` is an enhancement note of ours; `E382` is nvim refusing `:write` on a `nofile`
    buffer. `C1` is a plan ticket in twelve comments here and Unicode's C1 control block in a
    thirteenth. So the classifier is **enumerated, not heuristic**, and a shape it cannot
    place is reported UNCLASSIFIED rather than swept — teach it before you sweep.

- **No comment may cite the retired require manifest as a live constraint.** `lib/` had 790
  `require_relative` lines and one hand-kept order; the lines went in one commit and the comments
  explaining them did not. `bin/comment-census --check-load-order` is the guard, over the same
  scope as `--check-tickets`, and **nothing gates on it** — same as its sibling. It does NOT ban
  discussing load order: the nvim runtime's numeric prefixes, the spec-support `Dir[]` glob,
  `active_support` before its own core_ext and a subclass after its superclass are all still real,
  and are allowed **by name**. A claim is an ordering sentence that also names `lain.rb`, the
  manifest, or a `lain/<unit>` path; an ordering claim about a lib unit the classifier cannot place
  is **UNCLASSIFIED and fails**, never swept — the ticket rule's discipline, because a deleted
  reason cannot be read back out of a sweep that looked right.

## Output discipline

Only the frontend may touch `$stdout`/`$stderr`. Everything else writes to an injected
`Lain::Sink` or pushes attributed events onto a `Lain::Channel`.
The `Lain/TerminalOutput` cop (`.rubocop/cops/lain/terminal_output.rb`) fails on
`puts`/`print`/`warn`/`$stdout`/`$stderr` anywhere in `lib/` outside `lib/lain/frontend/`; the
Rust crates deny `clippy::print_stdout`/`print_stderr`.

The experiment record does not rest on that scan. The Journal holds its own descriptor —
opened on the session file, never on a terminal stream — in sync mode, and writes each record
whole under a monitor, so a stray `warn` lands on fd 2 and cannot interleave into the NDJSON.
`spec/lain/journal_spec.rb` pins that. What a stray write costs is the **cockpit**: it
scribbles into the chat pane the frontend is painting.

## Requires

**A file's path is what names its constant, and that is the only rule.** `lib/lain/foo/bar.rb`
defines `Lain::Foo::Bar`; Zeitwerk finds it for that reason and no other. A new unit is a file at
its mirrored path — nothing else to do, no index entry, no manifest line, nowhere to register it.
External gem/stdlib requires stay in the leaf files that use them, documenting real dependencies. A require
inside a method is allowed for a heavy, rarely used gem (`irb`, `nokogiri`), with a spec on
`$LOADED_FEATURES` that a fresh boot does not load it.

**A `require_relative` anywhere under `lib/` is never correct.** `grep -rn require_relative lib/`
returns 0 and stays 0 — a convention, not a gate: neither the suite nor `rubocop` nor pre-commit
fails on one, so writing one is silent. `lib/lain.rb` is no longer a manifest; it holds the loader,
its four inflections (`cli` → `CLI`, `http` → `HTTP`, `qa` → `QA`, `tty` → `TTY`), the compiled extension's
require with its `LoadError` re-raise, the io-event selector pin (`Lain::IoSelector.pin`, after
`eager_load`), and `Lain`'s own five members — `spec/lain_spec.rb` pins
that membership by source location, so a sixth is a deliberate edit. There is no ignore list.

Index files are KEPT and are no longer require lists. A `foo.rb` beside a `foo/` is the namespace's
docstring and the namespace's own constants; `epic.rb`, `review.rb` and `telemetry.rb` are the
exemplars. A unit-level constant several children read at class-body time belongs there.

`eager_load` is load-bearing, not a performance choice. 296 constants under `Lain` have no path of
their own and are reachable only through the file that defines them; loaded lazily each becomes a
load-order dependency that boots clean and raises from a method body later, which is why
`lib/lain.rb` says so in writing, in the loader comment above `loader.setup`.

A cycle still has to be able to show itself — but the manifest was never where it did, and the old
claim that it was did not survive its removal: the one "irrecoverable cycle" found on the way out
was a misplaced file, and the genuine cycle (anthropic's three mixins reopening the class they are
mixed into) sat undetected under the manifest for as long as the manifest existed. What surfaces
one now is `bin/zeitwerk-census`.

`bin/zeitwerk-census` is the third sibling of `bin/comment-census` and `bin/spec-census`, and a
standing guard rather than a worklist: every tier reports 0 today. It boots `lib/` in child
processes four times — a survey that asks Ruby which file defines which constant, then Zeitwerk
alone in sorted order, in REVERSE sorted order, and in a SHUFFLED one — in about 6s, and reports
what stops resolving: a namespace file that is nothing but its index, and a constant reached while
a file loads that no path maps to. Either shape boots green wherever it survives, which is why
neither the suite nor `rubocop` is the thing that finds one.

What it proves is narrower than a green run looks. The shuffled pass SAMPLES the order space; the
defect that motivated it reproduced in 5 of 12 seeds, so three clean runs in a row are consistent
with a live one. The seed is printed on every run, green included, and `ZEITWERK_CENSUS_SEED=<n>`
replays it. It probes only what the loader manages, and nothing is ignored, so a clean census is a
claim about all of `lib/`. `spec/zeitwerk_spec.rb` owns the *other* question, whether the loader
can find every constant `lib/` defines, and the census does not restate it. `--check` is a ratchet
against a **named allowlist** rather than a count, because at this size identity is the stronger
gate: a count lets a new orphan in free the moment an old one is fixed. Both allowlists are empty.
Nothing gates on it, deliberately — one pass is four boots, which is not a per-commit price.
Removing a fixed entry is the mechanism; adding one goes in its own commit, saying why.

## Testing

Write specs alongside the code. Three levels, and the middle one is where this codebase's real
defects have lived:

- **unit** — one subject, collaborators doubled. The default, and 97.5% of the examples.
- **`:seam`** — two or more REAL components with no double between them, driving a real local
  resource (git, an editor, the compiled extension, a live fd). No network, runs by DEFAULT.
  `spec/lain/seams/` is for seams belonging to no single subject; one with an obvious subject
  stays at its mirror path and carries the tag. 2.5% of the suite but ~35% of a serial run —
  which is what makes `--tag '~seam'` a useful inner loop.
- **`:e2e`** — this checkout's real `exe/lain` processes (plain chat, the `lain up` cockpit)
  against a spec-owned stand-in for ollama, under `spec/e2e/`: one file per journey, deliberately
  unmirrored like `spec/lain/seams/`. Each file goes in `spec/support/slow_files.rb` by hand, which
  is what makes a bare `rspec` skip it. Re-record a journey with
  `rm -f spec/fixtures/vcr_cassettes/e2e/<cassette>.yml && LAIN_RECORD=ollama LAIN_SPEC_BUDGET=900 bundle exec rspec spec/e2e/<journey>_spec.rb`,
  where `<cassette>` is the name its spec passes to `E2E::Cassette.for`, against a loopback ollama
  serving `qwen3:4b` and `lfm2.5:latest`. `probes.yml` is shared and only gains entries for models
  it lacks; delete it to refresh every probe, and its `/api/ps` then records whatever models
  ollama has loaded at that moment. A re-record rewrites the whole reply, because
  `qwen3:4b`'s thinking stream is not reproducible byte for byte.
- **`:slow`** — a cost, not a kind: the spec files `spec/support/slow_files.rb` lists (its header
  holds the threshold and how to regenerate it), tagged by path, so no spec file carries it. A bare
  local `rspec` skips them and says how many; `LAIN_SLOW=1`, a file named by path, and `rake pspec` run them.
- **`:api_integration`** — hits the live API, costs money, opt-in. Named for what it integrates
  WITH: calling both tiers "integration" hid the distinction that matters, which is that one of
  them can fail because somebody else's service is down.

Specs require nothing internal: `spec/spec_helper.rb` does `require "lain"`. The corollary is the
commit-grouping rule below.

`bin/spec-census` is the spec tree's worklist, the sibling of `bin/comment-census`: it reports
assertion shapes that structurally cannot fail (`sole_raise_error`, `nested_expect`) and public `lib/`
methods only `spec/` ever names. Run it on demand. `--check` is a ratchet — `count <= ceiling`, seeded
at 184 and 49 — and exits non-zero, but **nothing gates on it**, deliberately: one pass costs ~5s and
106MB and parses `spec/` twice, which is not a per-commit price. Raising a ceiling goes in its own
commit, saying why.

`bin/runtime-census` guards the suite's wall against re-growth, and nothing gates on it either.
`--record` copies `tmp/parallel_runtime_rspec.log` into `tmp/runtime-census/` and keeps the last 3,
refusing a partial log (one that misses a ceilinged file) because pspec truncates that file when it starts. With
no flag it prints the slowest files and the simulated wall at 12 and 4 workers. `--check` exits 1
unless 3 recorded logs each name every ceilinged file, when a named file is over its in-script ceiling in 2 of
the 3, or when `LAIN_SLOW=1 rspec --dry-run` (about 30s) fails or counts fewer examples than the
floor. Lower a ceiling when a speedup lands; raising one goes in its own commit, saying why.

`bin/hot-path-bench` guards the chat-turn, bash-call, request and journal paths the way
`bin/runtime-census` guards the suite: `--record` keeps the last 3 logs (taking the suite lock),
`--check` exits 1 when a row sits over its in-script ceiling in 2 of the 3, and also when a row has
no ceiling or was skipped. Run `--check` before landing a change to one of those paths. Seed or
raise a ceiling only from 3 logs recorded at a load under 2, after `rake compile` (the bash rows
need a built `lain-fence`, and the workspace row Landlock too, or they are skipped); lowering one is free, raising one is
its own commit, saying why. The request_N rows time Request.new, Canonical.dump and 1 loopback HTTP
post of an N-byte body; request_guarded_N times only a post through the egress guard.

## Committing

Commit directly on `main`, in logical chunks, with terse high-signal messages. No trailers.

**Commit in dependency order.** pre-commit stashes unstaged tracked changes and runs the suite
against the staged tree, so a commit whose staged files reference not-yet-committed changes will
fail. Commit the leaf first. If a hook fails the files stay staged — `git reset` before the next
`git add`, or they get swept into the wrong commit.

**A new lib file and its spec land in the SAME commit**, and the hook cannot tell you otherwise.
Specs load through `require "lain"` and the loader reads the tree off DISK, while pre-commit
stashes unstaged changes to TRACKED files and leaves untracked ones alone — so a staged spec whose
subject is still untracked passes the hook and lands a `HEAD` that cannot load. (The manifest edit
this rule used to be about is gone; the disk-versus-`HEAD` gap is not.)

## Architecture, in one breath

Full treatment in [`docs/devs/architecture.md`](docs/devs/architecture.md).

`Canonical` gives deterministic bytes, serving turn hashing *and* prompt-cache stability — one
function, two invariants. `Ext::Event`/`Ext::Store`/`Ext::Timeline` form a lossless
content-addressed Merkle DAG in Rust, built through `Dag::Factory`, so `fork` is O(1) and
`Timeline#diverge_at` names the event where 2 chains part, which `Friction::BreakCause` uses to tell a
rewind from a render change when a prefix breaks (the byte position of a break is `Bench::Rewrites`',
over request digests); the Ruby DAG was deleted on 2026-10-20. **There is no `Lain::Turn`**: it
collapsed into `Lain::Ext::Event`, kind-tagged `:turn`, over a closed
`EventLog::Kinds::KINDS = %i[turn spawn message snapshot]`. `Context#render` is a **pure** function
`(Timeline, Toolset, Workspace) → Request`; purity and cache-hit are the same constraint. Tool
calls are `Effect`s interpreted by an `Effect::Handler`, with `Middleware` the Rack-idiom public
API in front of it — one `Middleware::Stack` per agent, ending in the gate, then exactly one
interpreter. Tools are capabilities, not permissions. `Provider` is
one round trip, never a loop — Lain owns the loop, because the loop is the object of study.

- **`Workspace` is sent, not stored**: it renders into the Request, never onto the Timeline. A
  subagent's chain starts at a *fresh* root by default (the `inherit` prefix starts it on the
  parent's head instead), and its lineage lives in events beside the chains, never in turn
  `meta`: a `:spawn` names the parent's head as `spawned_from`, its completion `:message` names
  that spawn and the child's final turn, and the session file holds each child turn as a
  `child_turn` record, once per digest. So lineage survives while a fresh child never inherits
  the parent's prompt. The 1 lineage projection, `Journal::Projection::Lineage`, reads them:
  `Bench::Session::Lineages` folds a closed file through it and `lain watch`'s `LineageFilter`
  steps it as the records arrive.
- **`Project` splits root from cwd**: **root** is the authority boundary (what `.lain/` governs),
  **cwd** is where a relative path resolves. `$HOME` is never *inferred* as a root.
- **Every human line arrives at one `Frontend::Intake`** — the `lain input` pane's socket and the
  in-process line editor feed it, `Frontend::StdinPump` is the only reader of stdin, and the Intake
  owns the prompt queue, the one generation rule that replaced the typeahead special cases, and the
  history (kept at `you>`, whole, credentials withheld). nvim's replies and approvals resolve
  directly and are not lines; a C-g compose's text is the one line that bypasses it, and its history
  entry is the compose marker.
- **A mode is scope × approval**: scope (`checkout`/`plan`) decides *where* a named write or
  command may land, approval (`ask`/`auto`/`bypass`) decides *who* answers a gated call. `auto`
  (the default at launch) asks a judge first and parks only what it cannot settle; `bypass`
  approves what the rules allow. **A bash call's boundary is the sandbox, not the ladder**: under the
  default `--boundary sandbox` every call runs in one bwrap box (the checkout at its real path, no home,
  no network but a CONNECT proxy), `Sandbox::Policy` approves a call the box holds, and only a *leave*
  (a host, device, write, install or danger verb the box does not hold) reaches the judge or a human.
  What a human grants is kept in the project's append-only `grants.ndjson`, and a revoke bites at the
  next read. **Triage is not a shell boundary**: it refuses a denied path ahead of the box, and where the
  ladder still bounds the call (`--exec docker`, a native Mac, `--boundary ladder`) a command the shell
  verdict cannot parse is not checked word by word, under `bypass` least of all. Every level but an
  unattended `ask` keeps the triage and rule denies rather than replacing the ladder. Checkout scope
  escalates a `write_file` or `edit_file` landing outside the project root and its related directories,
  and notes a command that writes or changes directory there.
- **All durable memory lives in one `Memory::ProjectStore` per project**, so a fresh chat sees
  what earlier chats and `lain consolidate` wrote; compaction is a different subsystem with its
  own records, and neither reads the other.
- **The secret boundary is three places, and the split is forced** — a path classifier answers
  before a file is opened, a region detector cannot until it has the bytes. Gate on the effect
  (`Sensitivity::Policy`), filter on the result (`Middleware::WithholdSecretPaths`), mask on the
  content (`Middleware::RedactSecretReads`). **Tier-1 `read_file`/`grep`/`glob`/`list_files` do
  not check paths** — the boundary is one place a reader can find, not a check in every tool.
  And there is exactly one `Filter.new` in `lib/`: `Sensitivity::Policy` builds its own in
  `#initialize` and nothing exposes the classifier, so a gate that refuses a read while the
  listing enumerates the same path is unrepresentable rather than merely untested.

## Rust

**Rust is here for its data model and for capabilities Ruby has no good answer to, not for
speed.** The placement rule: **anything async, I/O-bound, or isolation-relevant lives out of
process (`crates/lain-daemon`, msgpack-RPC over a Unix socket); in-process work (`ext/lain`,
magnus) must be pure, synchronous, and must not own the terminal.**

Before binding anything, read [`docs/devs/rust-bindings.md`](docs/devs/rust-bindings.md) for the five
tests it must pass, then `ext/lain/CLAUDE.md` before writing the code.

## Known traps

Headlines only. Every one is verified, and the full account of each is in
[`docs/devs/toolchain-traps.md`](docs/devs/toolchain-traps.md) — read it there before working around one.

- Anthropic's stream accumulator is `accumulated_message`, **not** `get_final_message`.
- On the **streaming** path with raw-hash tool schemas, `tool_use.input` arrives as a JSON
  **String**; `Provider::Anthropic` parses it and nothing above the Provider may see it.
- The system keyword is `system_:` (trailing underscore); content-block `.type` is a **Symbol**.
- `:model_context_window_exceeded` and `:compaction` are **Beta-only** stop reasons, and the
  enum is non-exhaustive — always have an `else`.
- Anthropic's minimum cacheable prefix is 4096 tokens; a short system prompt silently will not
  cache, with no error.
- `require "active_support/core_ext"` raises unless `require "active_support"` comes first.
- Constants defined **inside a `Data.define(...) do ... end` block** are scoped to the enclosing
  module, not the Data class. Reopen the class instead.
- **A reopened class gets exactly ONE docstring, and it goes on the REOPEN** — YARD silently
  discards the rest. YARD also reads `@word` at the start of a comment line as a **tag**, so
  write a prose reference to a keyword argument inline, never as a line's first token.
- **`rm .git` before running anything in a COPY of a linked worktree** — its `.git` is a pointer
  file, so the specs drive git against the *original's* admin dir. One run deleted the copy.
- **A class named for a top-level constant SHADOWS it** for everything lexically inside the
  enclosing namespace. Root-qualify (`::Lain::Sensitivity`) at such a site.
- **`pre-commit` exports `GIT_INDEX_FILE`** into every hook, so a fixture that shells to `git`
  without scrubbing builds against lain's index — passes every normal run, fails at commit time.
  A linked worktree's hook also exports `GIT_DIR`, so scrub both.
- **Mutation harnesses lie by default here.** Same-size mutants collide with bootsnap's
  `(mtime-seconds, size)` key and run against stale bytecode. Stamp mtimes, wrap the run in
  `ensure`, and score on **the count EQUALLING the captured baseline** — a mutant that does not
  load is an unrun one, not a surviving one.
- **A generic filename in a shared scratchpad is shared mutable state between agents.** Name
  scratch files uniquely; the failure mode is a confident green from the wrong tree.
- **A tmux pane inherits the SPEC RUNNER's PATH, so a pane spec can pass on a binary production
  never sees.** `bundle exec` puts an installed `lain` on it, and a bare `lain watch` therefore
  worked in every spec for the life of a feature while dying of status 127 in a real cockpit.
  The spec PATH now also starts with a `tmux` wrapper that adds `-f /dev/null`, so a developer's
  tmux plugins never run in a spec server; tmux loads every `-f` in order and `/dev/null` adds
  nothing, so a spec's own `-f` still loads.
- **Do not read the tree while a suite run is in flight** — a read can miss edits already on
  disk. Re-check after the run, not during.
- **`ls-files` truncates against the PROCESS directory.** `-C <dir>` is the fix; `--full-name`
  is not.
- **A `SystemExit` inside an example truncates the run and still reports "0 failures".** Pass
  `debug: true` to any Thor `.start` in a spec.
- **Record a flaky spec by NAME, never by line number** — lines drift within days, and a stale
  entry reads as "not a known flake". The current list, and the retired ones, are in
  `docs/devs/toolchain-traps.md`.
- **Never name a `.toml` explicitly on a `rubocop` command line.** It gets parsed as Ruby and
  "corrected"; an `Exclude` entry does not save you. A bare `bundle exec rubocop` is safe.
- **`rubocop -a`'s safe cops can still break parsing.** `Style/BlockDelimiters` rewrites a `{ }`
  block as `do ... end` inside an ENDLESS method definition, and Ruby cannot parse the result.
- **bootsnap never evicts.** `spec/bootsnap_setup.rb` caches only sources under the repo (outside its
  `tmp/`) and the gem dirs; a spec that boots Ruby over a tmpdir copy compiles that copy uncached.
