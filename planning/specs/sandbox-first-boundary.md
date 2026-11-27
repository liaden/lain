# Sandbox-first boundary and the local 27b server: fixes, recording, the sandbox arm, the ladder's removal

status: in-progress
base: 353d8f913aee71b11b52f1430039cd03ead8eef0
commit-mode: orchestrator-commits
language: ruby, rust (cards in `crates/lain-fence` and `ext/lain` say so)
panel: Linus Torvalds, Jeremy Evans, Sandi Metz, Richard Schneeman, Aaron Patterson; add Raph Levien and Andrew Gallant for a card that touches Rust

## How this plan is laid out

The plan has 215 cards and 12 QA gates, too many for one file a session can read whole. This file holds everything every card needs: the rules, the shared files, the rulings, the graph between stages, the QA gates, the integration checks and the one Execution log. The cards live in 6 files beside it:

| File | Stage | Cards |
|---|---|---|
| `sandbox-first-boundary/cards-0a.md` | 0a: bugs, guards, landing git, `gh` runner, host-run boxes, early deletions | 57 and Q1 |
| `sandbox-first-boundary/cards-0b.md` | 0b: CallContext, record fields, orchestration, the critique rule, `diverge_at`, the friction agent | 30, Q4 and Q9 |
| `sandbox-first-boundary/cards-1.md` | 1: narrow fixes in today's ladder, answer word `once`, nvim, judge model, masking | 26 and Q2 |
| `sandbox-first-boundary/cards-2a.md` | 2a: the sandbox arm on today's paths | 51 and Q3 |
| `sandbox-first-boundary/cards-L.md` | L: the patched `llama-server` for the local `qwen3.8:27b`, beside ollama (`planning/rdna-boosts-research-2026-11.md`) | 21 and Q12 |
| `sandbox-first-boundary/cards-3-4.md` | 3, 4a, 4b, 4c: Lima, the default flip, trial-gated deletions, old records | 30, Q5 to Q8, Q10 and Q11 |

`sandbox-first-boundary/graph.json` is the machine form of every card's id, stage, risk, card file, `depends_on` and Files. `sandbox-first-boundary/ready.rb` reads it and this file's Execution log and prints the cards that can start now, longest remaining chain first (`--blocked` prints what each waiting card still needs). Run it instead of reading the card files to find work.

**Evidence lives in the main checkout.** The research reports and evidence the cards cite (`planning/trial-retrospective-research-2026-11.md`, its evidence dir, `planning/rdna-boosts-research-2026-11.md` and its dir) are untracked, so a card worktree does not carry them: briefs give agents those paths as absolute paths under the main checkout (the first line of `git worktree list`).

**For `/execute-plan`:** read this file whole, then run `ruby planning/specs/sandbox-first-boundary/ready.rb --log <the scratchpad Execution log>`. Read a card's text only when you start it, by its heading in its card file (`awk '/^### T41:/{f=1} /^### [TQ][0-9]+:/&&!/^### T41:/{f=0} f' <file>`), and pass that text, plus this file's path, in the brief. Log one line per event in the Execution log below, in the form `<time> | <id> | started|reviewed|landed|passed|blocked | <sha or note>`: `ready.rb` reads `landed` and `passed`. A card a spike makes unneeded (T234 if T221 shows the 2 servers share the card) is logged `landed | dropped per <id>`. A QA gate (an id starting with Q) is `passed` when its acceptance holds; when Q5 passes, the main session tags `pre-stage-4b` at HEAD, and stage 4b's rollback is `git revert` of its commits, never a reset; its findings that are regressions become F-cards appended to the card file of the stage they regress, with ids F1 upward, and the gate stays open until they land.

**Going wide:** 38 cards and the gate Q8 have no dependency and can start at once. Start every ready card (memory: go wide on plan runs; watch memory, not an agent count). The longest chain to the stage 2a trial gate (Q3) is 15 cards: `T66 T26 T68 T97 T99 T136 T137 T138 T139 T141 T143 T144 T165 T167 T162`; stage L's gate (Q12) is about 9 deep; stage L shares a few files with stages 0a and 0b (T226 after T80, T229 after T65), so it starts wide but not wholly apart, so prefer ready cards on it when the box is short of memory. `ready.rb` sorts by remaining chain for that reason.

## Intent

Lain's approval ladder parked 49% of 794 gated calls in the nyotes trials and spent 0.8 h of judge time, mostly on commands whose paths it could not name, while catching 4 real problems that the identity alias now prevents. This plan delivers the research in `planning/trial-retrospective-research-2026-11.md` (revision 7, all 14 decisions ruled): first the bugs and guards that are safe under any design, recording that makes the trials measurable, and the narrow ladder fixes; then one workspace sandbox on today's paths with a host proxy, named grants and a lean tripwire, behind `boundary: :ladder | :sandbox`; then, gated on 2 trials, the default flip and the deletion of the ladder's path tables, tiers and replay. Dead code goes early. Beside it, and independent of it, stage L runs the patched ROCm `llama-server` for `qwen3.8:27b` behind a new OpenAI-compatible provider, keeping ollama as the default, and compares quality on lain's bench before any daily use (`planning/rdna-boosts-research-2026-11.md`: 5.3x prefill and MTP decode at or above ollama on the 27b, where ollama's Vulkan path crashes above about 15k tokens). ROADMAP: the "Sandbox-first boundary and the local 27b server" line under `## Status`.

## Grounding

Checked 2026-11-26 at `142467d9d` on `main`. Seven drafting agents read every file each card names, verified each path with `ls` and `grep`, found the specs that pin each changed symbol, and named the production construction site for `Reachable from`. A lint script checked that every path under Files exists at this SHA or is created by the card or a card it depends on, that `graph.json` matches every card's Depends on line, that the graph has no cycle, and that no 2 cards that can run at once share a file (QA gates modeled: Q3 after every card of stages 0a to 2a, Q5 after Q3 and the 4a cards).

Where the report and the code disagreed, the code won, and the card says so:
- `Profile` order law: a human `y` on a non-contained call already gets TRACED at `confine/profiles.rb:223`, so T101 starts with a property spec and closes if it is green.
- Undo cannot restore from `Ext::Store` (it holds only after-turn bytes); T2 stores raw bytes in the shadow repository with `GIT_ATTR_SOURCE` set to the empty tree (git 2.40 or newer).
- `Digest.matching` would shadow stdlib `::Digest` in 10 files; the helper is `DigestPrefix`. `Net::AddressClass` would make `Lain::Net` shadow `::Net` at 4 bare sites; the classifier is `Lain::AddressClass` at `lib/lain/address_class.rb`.
- 3 raw `confine` reads remain, not 13 (T29); 3 flags-over-header blocks, not 4 (T28).
- `unnameable` in `approval/disclosure.rb` is live (it decides containment on opaque parks); T67 leaves it and T196 deletes it in stage 4b.
- The dropped-card diffs are not in the repo; no card.
- `approval` is a project-only config verb; T124 lets the user file carry only the 3 judge keys on it.
- Docker keeps about 730 of `Shell::Executable`'s lines (`Exec::Docker::Resolver` builds on them); T192 deletes only the run-file machinery.
- Stage 3 is mostly built (`bin/lain-vm`, `bin/ci/check-vm`); 2 cards remain.
- `Skill::RoleSpawn#build_subagent` passes `role.budget` over the default table, so a configured budget never reached test_engineer; T82 fixes it.
- `config/builder.rb:93` evaluates config with `instance_eval`, so a model-written config line must never reach it; T94 parses one verb line with Prism, literals only.

## Compatibility

| Surface | Verdict | Evidence |
|---|---|---|
| Answer words `network` and `secrets`, nvim `:LainApprove network`/`secrets`, `:LainDeny`, `:LainHold` | free to break | 1 user; rulings 8 and 9; no map in `~/dev/dotfiles-2.0` or `~/dev/junk-drawer` (grep) |
| Journal record shapes (park, answer, the 4 exec records, `request_sent`, `child_progress`) and old session files | free to break | ruling 13; memory old-sessions-disposable; nothing in `~/dev` reads them (grep of junk-drawer) |
| `improvements.ndjson` | free to break | no real file exists (`process-review.md`) |
| Config: `approval` in the user file (3 judge keys), `improve auto:`, pre-declared grants | free to break; additive | `~/.config/lain/config.rb` and `nyotes/.lain/config.rb` use none of them (grep) |
| Arms `judge_opaque`, `round_budget`, `round_dedup`, tripwire `off`, judge-denials `breaker`, the confine tier values | free to break | never changed from default in any journal (`census-and-arms.md`) |
| `--exec docker` | must keep | ruling 3; T182 pins it to `boundary: :ladder` until Q8 |
| Phone wire (`remote/wire.rb`, `crates/lain-wire`) | must keep | the phone carries approve, hold and deny only; the grant rides the park (`rulings-surfaces.md` section 3) |
| Landing commit identity and git config | free to break | ruling 11 pins them |
| The lent `GH_TOKEN` in model commands | free to break | ruling 1; 0 model `gh` calls in 31 journals |
| `Lain::Ext` magnus bindings | free to break | internal; the gem has no tags and no published version |
| `--provider` values and spec tiers | free to break; additive | `--provider llama-server` and a `:llama_server` tag tier are new (T229, T235); ollama stays the default |
| `lima/lain.yaml` `mounts: []` | must keep | deliberate, per its header; stage 3 keeps it |
| Real paths, project keys and trust keyed by path | must keep | ruling 12 keeps today's paths |

No must-keep surface would remove a card or a layer if broken.

## Spike findings

| Question | Result | Evidence |
|---|---|---|
| Does the sandbox work with toolchains bound at their real paths, no network? | Yes: `bundle exec`, an rspec file, a workspace `cargo build` and `clippy`, `pre-commit run`, `git commit`; 28 secret paths absent; start 15.8 to 16.2 ms | `planning/trial-retrospective-research-2026-11/spike-real-path.md` |
| Does lain itself run in a neutral-path namespace? | It runs, but its in-process tools still see the host, and path-keyed state splits; path neutralizing dropped (ruling 12) | `spike-namespace-lain.md` |
| Does a CONNECT proxy carry each package manager? | Yes; it sees host and port only, no headers | `spike-registry-proxy.md`, `spike-combined.md` |
| Is a CallContext in Fiber storage seen where records are written? | In `gather`'s children yes, if set per call inside `answer`; records written by the answering surface (`approval_decision`, `approval_deferred`) miss it, so `Pending` captures it at `bind` | `spike-fiber-stamp.md` (T71, T72) |
| Can `web_fetch` connect to the checked IP and keep SNI? | Yes: `http.ipaddr = checked_ip` in the net_http adapter block, one connection per hop | `spike-faraday-pin.md` (T56, T156) |
| Does lain's full suite pass inside the real-path box? | Nearly: `rake pspec` at 12 workers ran all 39,571 examples inside with 10 failures (0 outside), 216 s against 167 s. Nested user namespaces are needed and work when the outer bwrap has no `--disable-userns`. 9 failures are `cp -al` across 2 bind mounts (the checkout and `TMPDIR`), 1 needs a seeded cargo registry and `~/.rustup/update-hashes`. Added binds: a writable `/var/tmp`, ro `/run/systemd/resolve`, `/run/user/<uid>` with `XDG_RUNTIME_DIR`, `SHELL`, ro `~/.rustup/settings.toml`, `update-hashes`, the registry seed, and `lain-fence` in `target/release/`. This answers T130's question, so T130 is folded into T52 and T165 | `spike-suite-in-box.md` (T52 to T55, T165) |

Stage L's own spikes are cards: T220 captures llama-server's real endpoint and chat shapes as fixtures (nothing local confirms `/props`, `/slots`, the streaming and tool-call shapes), and T221 measures whether ollama and the container can share the 24 GiB card (it decides whether T234's switch is built). All spike worktrees are removed.

## Shared files

Only the main session edits these; a card hands back the edit as a diff or a precise sentence under Shared-file wiring:

`.rubocop.yml`, `Gemfile`, `Gemfile.lock`, `Cargo.toml`, `ext/lain/Cargo.toml`, `ext/lain/src/lib.rs`, `spec/spec_helper.rb`, `spec/support/slow_files.rb`, `spec/support/tags.rb`, `spec/rubocop/lain_cops_spec.rb`, `lib/lain/cli/arms.rb`, `lib/lain/sandbox/parts.rb` (once T136 creates it), `CLAUDE.md`, `ROADMAP.md`, `docs/devs/architecture.md`, `docs/devs/design.md`, `docs/users/*.md` (top level only; a new file in a subdirectory belongs to the card that creates it), `planning/qa/scenarios/*.md`, `.github/workflows/*`, `.github/actions/*`, `.pre-commit-config.yaml`.

The docs and QA scenario files are shared because 2 to 9 cards each edit them; the main session applies each card's hand-back when the card lands, so the scenarios stay true as the plan goes (memory: qa-scenarios-track-features). The ROADMAP `## Status` line for this plan was added with it; the main session marks it `[done]` at close-out.

## Rulings that shape the cards

From the research (all in the report's Decisions section): 1 the `GH_TOKEN` lend goes, `gh` runs behind one `Forge::Gh::Runner`; 2 moot under 12; 3 `Exec::Docker` parked, the ladder stays for Docker calls; 4 the Rust order algebra is wired into `Friction::BreakCause` and kept; 5 the masking decision moves to Rust, `hinted?` first; 6 critique stops on a round with only nits, cap 4, reset on feedback; 7 the friction agent is wired for the lain user, not the hopper; 8 nvim slimmed to 1 answer command; 9 answer words `y`, `y once`, `n [note]`, hold; 10 cheaper reviewers tried now (Q9), mnemosyne later; 11 landing git config pinned; 12 today's paths and the alias, 3 alias gaps fixed; 13 old sessions discarded or migrated once, no dual reader; 14 `causal_meets` feeds `FrustrationRepair`.

From planning, 2026-11-26 (memory `boundary-plan-rulings-2026-11-26`):
- Confident deletions go early (stage 0a: the seam trio, the `judge_opaque` route, DenialBreaker's breaker, BarUnreadBuild, `Bench::LandingMetrics`); the rest wait on the trials Q3 and Q5, not on a calendar.
- The second trial (Q5) runs on belle-curves, pitchcraft or frugirl; the reviewer and friction experiments are one QA card (Q9).
- `web_fetch` gets no interim host allowlist; only the address floor and resolve-then-check until the 2a proxy.
- A friction note that loosens project config is accepted with a typed `yes`, then `lain trust`.
- On the ladder arm, the `network` and `secrets` words become named one-call grants (`unconfined: <call>`, `unmask: <files>`) in stage 2a (T157).
- The alias's substring pass runs on bash output and logs only; `read_file` contents keep whole-word matching (T169).

Settled at assembly:
- The tests profile (verify, tip tests, grader on lain's own suite) allows nested user namespaces and new AF_UNIX sockets, because lain's suite starts bwrap inside bwrap and binds Unix sockets; every other profile blocks both (T152, T165).
- An epic in flight when the park record changes shape is discarded, not migrated (ruling 13; T158).
- The tripwire keeps its `stop` value (the binary-identity ruling); only `off` retires (T26).
- `lain doctor` is built by T173 in stage 2a; stage 0a's fallback notice is a `CapabilityDegraded` record that names the sysctl.
- After stage 4b a native macOS chat refuses bash with a hint to `bin/lain-vm up` (Lima is a hard dependency, ruling 2026-11-26).
- T193 removes the composed-read auto-allow that `--exec docker` calls use, so it waits on the Docker decision (Q8).
- Where cards of 2 boundary stages edit the same file, the earlier stage's card goes first (T72 before T118, T29 and T97 before T136), so a stage's gate never waits on a later stage.
- Stage L: ollama stays the default local server. The new provider is chosen with `--provider llama-server` (and `--summarizer-provider`), not a config verb, because `roles` takes only a model; `bin/llama-rdna` is a thin script over a specced `Container` class; the container runs the sweep's best config (`-ub 2048`, MTP alone at draft depth 5 with `--spec-draft-mtp-vocab 65536`) from the release-pinned `server-rocm-10.2-v18-919794500-r366` tag; the combined MTP and n-gram flags hung on 10.2 and lost 15% of ordinary decode on 7.14.1; nothing needs root.

## Rejected options

- One plan file per stage, run by separate `/execute-plan` sessions: cross-plan dependencies would need hand coordination, and the critical path crosses stages; one session and one graph keep the widest frontier.
- An interim `web_fetch` host allowlist (drafted as a card): research roles fetch arbitrary docs; ruled out.
- A `judge` config verb instead of judge keys on `approval`: the ruling names `approval`.
- Rust for `AddressClass`: fails tests 2 and 3 of `docs/devs/rust-bindings.md`, and a table in 2 languages drifts.
- A Rust proxy binary: duplicates `AddressClass` and the grant fold; a thread per tunnel in the chat process releases the GVL in `IO.copy_stream` (T149 measures render stalls).
- One proxy socket per chat with a header naming the call: the forwarder would rewrite CONNECT; one socket per call names the call by where it arrived.
- An overlay undo under `--isolation none`: overlayfs leaves the result undefined when the human edits the lower.
- New sandbox code under `Confine::Sandbox`: that namespace is what stage 4b thins; it lives under `Lain::Sandbox`.
- Threading `call_id` through 20 telemetry files: T72 stamps it in `Journal#record`, with explicit capture where the answering fiber writes.
- Running the improve pass at session close: shutdown pressure can hang an exit; it runs detached at the next launch.
- Wrapping `Shell::Out` itself to scrub env: human-step callers need `SSH_AUTH_SOCK`, tmux and herdr env; T58 to T60 scrub only model-influenced spawns.
- A per-call cgroup scope for every bash call in stage 0a: 7 ms each doubles `bash_true_workspace`; 0a scopes only the suite.
- Migrating `devices.rb`, `token_file.rb` and `frozen_load_path.rb` to `AtomicFile`: each has a reason in T22's allowlist.
- Migrating old sessions instead of discarding: a reader of the old shape in every projection costs more than the files are worth.
- For stage L, stock `llama-server` from ollama's bundle (decodes the 27b at 16 tok/s), ollama's ROCm build (30% slower, cannot start the 27b), vllm-radiance, building the fork from source (needs host ROCm), `-ub 8192`, MTP depth 1 or 2, `GGML_CUDA_RMS_NORM_VEC=1`, and llama.cpp-rdna3 as the main server (ties C only with a q4_0 KV cache; kept as the fallback if C fails Q12's KL check): all measured or ruled out in `planning/rdna-boosts-research-2026-11.md` and its `sweep/results-sweep.md`.
- Capability verbs as the boundary: raw bash is 22.6% of calls and 34% of parks (`verbs-and-scope.md`). A separate census of spawn and network sites: T60's named spawn allowlist and T179's threat-model specs cover it.
- Deleting `Exec::Docker`, `Shell::Parse`, `Pipeline`, `Shell::Verdict` or `ConfineToScope`'s Reach in stage 4b: Docker, the thin parser and the term arm still need them.

## Open decisions

None blocks a card. The `Exec::Docker` decision is the QA gate Q8, which only T193 and its dependents wait on.

## Dependency graph

Between stages and gates; each card file holds the card-level graph for its stage, with cards from other files dashed.

```mermaid
flowchart LR
  S0a[stage 0a cards] --> Q1
  S0b[stage 0b cards] --> Q4 --> Q9
  S1[stage 1 cards] --> Q2
  S1 --> Q9
  S0a -. file order .-> S0b
  S0a -. file order .-> S1
  S0b -. CallContext, records .-> S2a[stage 2a cards]
  S1 -. AddressClass, once .-> S2a
  S0a -. gh runner, host box .-> S2a
  S2a --> Q3
  Q1 --> Q3
  Q2 --> Q3
  Q4 --> Q3
  S3[stage 3 cards] --> Q7
  Q3 --> Q7
  Q3 --> S4a[stage 4a: pin docker, flip default] --> Q5
  Q5 --> S4b[stage 4b deletions] --> Q10
  Q8[Q8 Docker decision] --> T193
  Q5 --> T207 --> Q6 --> T208
  T208 --> Q10
  Q3 --> Q11[Q11 planted injections] --> Q5
  S0a -. file order .-> SL[stage L cards]
  S0b -. file order .-> SL
  SL --> Q12
```

## QA gates

| Gate | Card file | Waits on | What it checks |
|---|---|---|---|
| Q1 | `cards-0a.md` | the landing, lend, box and `web_fetch` cards | landing identity under a hostile git config, no token in bash, undo bytes, `python3.14` held to the lease rule, verify in the box |
| Q4 | `cards-0b.md` | the record, orchestration, critique and friction cards | every record keyed by call id, the friction launch line and accept flow, a rewind read as `rewound` |
| Q9 | `cards-0b.md` | Q4, T82, T87, T95 to T98, T125 | a small lain epic with reviewers on `deepseek-v4-flash:cloud` and the friction agent on, measured |
| Q2 | `cards-1.md` | the tier, masking, hangup, `once`, nvim and judge cards | attempt 4's parks replayed, `y once`, `:LainAnswer`, no orphaned chat, the configured judge model |
| Q3 | `cards-2a.md` | every 2a card, Q1, Q2, Q4 | attempt 5 under each arm twice, the frozen ladder baseline and labelled corpus, the threat probes on the real box |
| Q7 | `cards-3-4.md` | T180, T181, Q3 | the Lima pass on the MacBook (the user) |
| Q8 | `cards-3-4.md` | none | the user's `Exec::Docker` ruling, before T193 |
| Q5 | `cards-3-4.md` | T182, T183, Q3, Q11 | a second project under the sandbox default with the user answering; `bin/boundary-compare --check` |
| Q6 | `cards-3-4.md` | T207 | old sessions discarded with a date the user names |
| Q11 | `cards-3-4.md` | Q3 | the 4 tripwire marks' recall on planted injections, after importing and reading CaMeL, AgentDojo and Greshake et al. |
| Q10 | `cards-3-4.md` | every 4b and 4c card | the rewritten QA scenarios run once |
| Q12 | `cards-L.md` | every stage L card | the patched 27b with MTP against ollama on lain's bench tasks, tool calls included, before any daily use; first a KL-divergence check of the patched build against stock llama.cpp at `919794500` |

The manual passes are light on purpose: each runs `/manual-qa` over only the scenarios its stage edited, plus the named checks.

## Integration checks

After each stage's last card lands, and again at close-out:
- `bundle exec rake pspec` green, with the example count recorded and compared with the previous count plus the examples the stage's cards added and deleted.
- `bundle exec rubocop`, `cargo test`, `cargo clippy --all-targets -- -D warnings`, `pre-commit run --all-files`.
- `bin/comment-census --check-tickets` and `--check-load-order`, `bin/spec-census --check`, `bin/zeitwerk-census --check`, `bin/dup-census --check` (from T22), `bin/runtime-census --check`, `bin/hot-path-bench --check` (ceilings re-seeded only by T198, from 3 logs at load under 2).
- `ruby planning/specs/sandbox-first-boundary/ready.rb --blocked` prints nothing for the stage.
- The stage's QA gate passed, with its findings file committed.
- Close-out only: `git worktree list` and `git branch --list` match the start of the run; `lain doctor` reports every capability on this box.

## Panel review

4 rounds (Torvalds, Evans, Metz, Schneeman, Patterson, Levien, Gallant), stopped at the cap of 4 under the user's stopping rule, with round 4's findings applied and no fifth round. What the rounds changed:
- **Round 1 (4 blockers):** a `--boundary` flag (T136); a card wiring the CallContext's grants and marks on the production path (T211); hand-back targets counted as files in the overlap check and `lib/lain/sandbox/parts.rb` made shared; gates that wait on every card of their stage. Also: lazy switchboard slots for first contact, the sandbox rung placed after Triage and the rule denies in both ladders, the arm-retirement cards merged (T25 into T66, T27 into T26), the per-call CallContext capture on `Pending`, a named refusal for plain HTTP, one bwrap argv builder (T52 on T135), a planted-injection gate (Q11), and `ready.rb` taking F-cards, `--log` and `--stage`.
- **Round 2 (2 blockers):** a `Provider::LlamaServer` class shell first (T219), since Zeitwerk would make the name a Module; the launch tooling moved to `Lain::LlamaRdna`; the chat's sandbox unit started in `ToolsetBuild#record_opened` and stopped from `ChatLaunch#close_session`; first contact routed by approval level; a forwarder double-forked before `enforce()`; earlier stages ordered before later ones on a shared file.
- **Round 3 (2 blockers):** a lease's sandbox unit and how a leased child's bash finds it (T212); the judge prefetch asking the sandbox rung first, so an in-checkout call costs no judge request; the grant store owned by the unit; a `:sandboxed` containment state; `thinking_levels` for the new provider.
- **Round 4 (no blocker):** Docker keeps today's ladder under `--boundary sandbox` (keyed on `boundary_local?`); the CallContext carries the checkout root; `SeenHosts` built beside the marks; the proxy's socket dir slot; `judged_leave?`; `human:` threaded through the switchboard; the judge's thinking level for the new provider; the `::Lain::Exec` shadowing trap named.

## Execution log
