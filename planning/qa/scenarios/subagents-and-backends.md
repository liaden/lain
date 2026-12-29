# Scenario: subagents, isolation, and where a command becomes a process

**Round 26 is the re-check** for the round 25 fixes stated in §4 (e25-2: a docker stage that cannot be listed reads `container_backend`).

**What it exercises:** `Tools::Subagent` in **both** modes (`one_shot` and `actor`), the
`Supervisor` reactor that un-refuses a model-dispatched actor, `--isolation` (`none` / `worktree`)
and `Isolation::Worktree`'s real-`git` seams, `--exec` (`local` / `docker`) and `Exec::Docker`,
`lain watch`, and `lain chat --windows`.

**The question it answers:** when the loop stops being one process, does anything still tell the
truth? Three axes come apart here — who is running (a subagent), where its files are (isolation),
and where its commands become processes (exec) — and each is a flag that is easy to accept and hard
to observe. `--isolation worktree` is the only place the real-`git` seams live, and no scenario has
ever run it.

**Cost:** minutes. Subagent spawns are ollama turns; everything in §1, §4a and §5a is
launch-level and needs no model.

**Needs:** `git` (§3), `docker` on PATH (§4 only — skip it by name if absent, do not silently pass).
`bench.md` up. tmux for §6.

**The precondition this section used to state was corrected twice, and the second correction is round 20's.**
It said `--isolation worktree` keys checkouts on the worker id and that a second run's reap would
force-remove the first's live checkout. Round 17 "corrected" that to **random-id paths**
(`…/worktrees/<repo hash>/<random id>`), and round 20 found that false too: the same worker key lands at
the **same path** (`Isolation::Worktree` builds one per-worker path), so two runs of one worker key DO
target one path. What keeps that safe is `Worktree::Leftover`: a checkout already there is either a
crash's or one retained, and it is moved aside into `retained/` (never destroyed; the basename plus a random
suffix, which is where the random ids a driver sees come from), while one whose lock names a **live**
process is somebody else's lease and is refused. Keep one isolated run per project anyway (it keeps
`git worktree list` readable), and **do** drive the collision: start a second run with the same worker key
while the first is alive and expect the refusal naming the path and the holder; then kill the first hard
and expect the second to take the path after moving the leftover aside. The worker path is a hash of the worker id resolved against the PROCESS cwd (i26-3, left for round 27: fixing it would rename every leftover worker worktree), so drive the collision from the project root. A library harness `Lain::Isolation::Worktree.new(root:, repo_root:, base: WorkingBranch.checked_out(...)).acquire("dev-spawn.N")` run from the project gives `worker dev-spawn.N: worktree path ... is held: leased by live process <pid> on <host>`.

**And the chat's `subagent` tool is ONE-SHOT only** (round 17): actor mode is wired for the epic
orchestrator alone, so every check below that needs a model-dispatched actor — §3's adoption,
nested-spawn-at-a-third-path and the depth cap, §5's live-actor tail — has **no chat path**. Mark
those *unreachable from chat* in the findings rather than dropping them silently; `epic-tier.md`
§10 is where an actor runs.

---

## 1 — The flags refuse at LAUNCH, not at first use

Both resolvers refuse on cheap local facts up front, and both refuse for the same stated reason: a
bad flag is an operator mistake about the environment the run started in, and deferring it surfaces
mid-run, after a session record exists, as a git or docker error that buries what was actually
wrong.

```bash
run(){ out=$(timeout 60 lain chat --provider ollama --model qwen3-coder:30b "$@" < /dev/null 2>&1); echo "[$?] $*"; echo "$out" | tail -2; }
run --isolation worktre                 # Unknown, naming ["none", "worktree"]
run --isolation worktree                # from OUTSIDE a repository: NotARepository
run --exec dokcer                        # Unknown, naming local, docker
run --exec core                          # Unknown -- see the note below
run --exec docker                        # with no docker client on PATH: Unavailable
```

Expected wordings:

```
--isolation worktree needs a git repository to branch checkouts from, and <root> is not inside one up to <boundary> (<reason>); run it from a repository or use --isolation none
unknown isolation backend "worktre", expected one of ["none", "worktree"]
```

**`--exec core` being refused by name is correct, and is the interesting one.** `Exec::Core` is a
real backend of that seam and is deliberately not in `BACKENDS`: it needs a **started**
`Lain::Core::Client` and the Async reactor holding it, neither of which a flag can hand over. An
unresolvable name refused by name beats one resolved into a backend that dies at its first command.
So the check is that the refusal names `local, docker` and does **not** mention `core` as if it were
available. If a round finds `--exec core` accepted, the flag has grown a backend that cannot work.

**The probe is the CLIENT, not the daemon**, and the asymmetry is deliberate: an absent binary is a
flag the operator cannot have meant; an unreachable daemon is a machine that may come back, and
asking `docker info` at launch would make every chat's startup wait on a daemon socket. So verify
the negative too — **stop the docker daemon, leave the client on PATH, and confirm `lain chat
--exec docker` still starts.** A launch that hangs or refuses there has moved the probe, and the
cost is on every startup.

Also drive the compose refusal if the project declares services:

```
<the services DSL> declares compose services but there is no compose file in <root> (looked for <names>); add one, or drop the compose declaration
```

## 2 — `one_shot`, and the depth cap

The default mode. Cheap, and it is the control for everything after it.

```
you> spawn a subagent to count the ruby files under lib/ and report just the number
```

Read the journal for the causal edges — this is the record round 5 produced 29 `child_turn` records
into and never saw rendered anywhere:

```bash
ruby -rjson -e 'ARGF.each_line{|l| r=JSON.parse(l) rescue next
  next unless %w[message child_turn].include?(r["type"])
  puts "#{r["type"]}/#{r["kind"]}\t#{r["digest"].to_s[0,19]}\tcauses=#{Array(r["causal_parents"]).map{|d| d[0,19]}}"}' "$JOURNAL"
```

**There is no `spawn` record type** — a spawn is a `message` record of `kind: spawn`, its completion
a `message` of `kind: message`, and each child turn a `child_turn` record. (The reduction here used
to grep a `spawn` type and printed nothing.) A spawn must precede its `child_turn`s, and every
completion must cite its spawn among its `causal_parents`. A dangling edge is `failure-injection.md`
§3's damage, occurring naturally.

**Two parallel spawns doing different work take different addresses** since 2026-09-14: a one-shot
spawn's body carries `task`, a digest of its prompt, beside `prefix`, `posture`, `only` and
`spawned_from`. Round 17 journaled two identical `message kind=spawn` records for two different
prompts in one turn (F97), and `--windows` and `lain watch` collapsed the twins. Ask for two
subagents with different prompts in one message and confirm two distinct spawn digests. Two spawns
of an identical prompt get their own addresses since `4e0eacf4`: the k-th twin's spawn carries `adoption: k` (driven round 26: 2 in 1 turn, and 3 sequential `@dev[/qa]` spawns with `adoption` 2 and 3).

**A child that fails, is stopped, or is refused a lease leaves a record that retires it**, new in
round 18. Before it, only a child that finished wrote a completion, so a crashed one left a
`:spawn` with nothing beside it: the fleet count never came down and every lineage reader waited
forever. Now the completion `:message` carries a `lifecycle` of `settled`, `stopped` or `failed`,
and a failed one also names the error's **class** — and carries **no** `result` key at all, which
is what keeps it out of every finished-work reader. **A one-shot child's completion never carries
`settled`**: an answered one and a killed one both write `stopped` (an actor's `settled` is its
answer riding back as a message), so **the presence of `result` is the discriminator** between them.
Print `result` presence beside `lifecycle` in the reduction (round 22):

```bash
ruby -rjson -e 'ARGF.each_line{|l| r=JSON.parse(l) rescue next
  next unless r["type"]=="message" && r.dig("payload","lifecycle")
  puts "#{r["payload"]["lifecycle"]}\tresult=#{r["payload"].key?("result")}\t#{r["payload"]["error"]}"}' "$JOURNAL"
```

Three things to drive:

1. **Every `:spawn` has a completion.** Count them. A spawn with none is the regression.
2. **A killed child retires.** Ask for a spawn, `/stop` the ask while it runs, and read
   `lifecycle`. The fleet count in the HUD must come back down.
3. **A lease refused before the spawn leaves neither record.** The lease is taken *before* the
   `:spawn` is written, so a refusal there must not leave a spawn with no child — that ordering
   is the fix, and a lone `:spawn` from a refused lease is the old bug. Drive it by making the scratch directory unwritable (`chmod 0555 $XDG_STATE_HOME/lain/research/<hash>/scratch`). Round 26: 0 spawn records, and the tool result was a raw `Permission denied @ dir_s_mkdir` (i26-4); it is now `the research workspace could not be created at <dir>: <reason>` (T76).
4. **A one-shot child whose only output was a prose tool call fails rather than answering.** Ask
   for a subagent whose model responds with a bare tool-call envelope instead of an answer: the
   completion carries `lifecycle: failed`, `error: Lain::Tools::Subagent::MalformedAnswer`, and no
   `result` key; the parent's tool call comes back `malformed response from model: a tool call
   written as prose, not an answer (see its malformed_response journal record)`, not delivered as though it were the child's findings.
   `MalformedAnswer` happened live 7 times in round 25 and twice in round 26.
   **Live on ollama 0.34.4 with qwen3-coder this child was unreachable** (round 22; round 25 reached it): ollama's parser
   answers 500 or cuts the stream before lain sees a prose envelope. The decoder now also strips
   tool-call markup from a reply, so a stripped one is the other thing to look for.

### 2b: A researcher's ceiling, and what a ceiling stop hands back *(2026-10-08 trial fixes)*

The trial spawned 2 researchers on a sibling repository. Each listed one directory per iteration, hit
`loop ran 25 iterations, ceiling is 25`, and the parent's tool result held only that string, so everything
they had read was lost. Three changes: a role declares its own ceiling (`researcher` has 60, and a role that
declares none keeps 25), the researcher can `grep` and `glob` as well as `read_file`, `list_files`,
`web_fetch` and `web_search`, and a child stopped by its ceiling hands the parent a partial report.

1. **The researcher's tools and ceiling.** Spawn a researcher (the `subagent` tool, announced as the researcher, from a chat) and read its
   first request in the journal: the tool list holds `grep` and `glob`, and, since the lease change below, `bash` and `write_file`. The
   `subagent` tool's own description names each of the child's tools, and says a role with no `bash` cannot run commands, so
   the parent should run them and pass the output in. A role
   with no `max_iterations` (any other built-in) stops at 25. The researcher stops at 60. A child's iteration ceiling is its role's own, whatever iterations the parent's ask has left. Since round 3 the parent may ask for a LOWER one: a one-shot `subagent` call may pass `iterations`, and the role's own ceiling bounds it (ask for 400 under a role that allows 60 and the child runs with 60; ask for 10 and it stops at 10). An actor spawn that passes `iterations` is refused (`iterations applies only to a one-shot spawn`), rather than running without it (round 27 saw 24 and ruled against it, i27-3); tokens are still attenuated from the parent's room. A researcher stopping at 24 is the finding back.
   **Round 23 j-10, fixed: the researcher's reads are confined.** A `glob`, `list_files`, `grep` or `ast_search` it aims
   above the project, outside every `related` directory and outside its own working root parks for a human as
   `outside_project` (`secret-boundary.md` section 3b); the same call from the chat itself does not. Reads inside the
   project are unaffected.
   **2026-10-09 trial fixes: a `related` directory is a tree.** The walk root itself counts: `list_files`, `glob` or `grep` aimed at
   a configured related directory (not only at a file under it) does not park, since the trial's researchers were parked on
   the related root and so could read only single files. A sibling of it still parks.
2. **The ceiling stop is a failure with a report.** Point a researcher at a tree it cannot finish: a sibling
   repository with 100 or more directories and the prompt "list every directory one at a time with
   `list_files`, never `glob` or `grep`, and report each name". A local model may finish or give up before 60;
   if it does, say so and use a role you can tighten, rather than recording a pass. When it hits the
   ceiling, the parent's tool result is an **error** that:
   - starts with `loop ran 61 iterations, ceiling is 60 plus 1 grace turn` (a child runs one grace turn past its ceiling; the main chat has none and still stops at `loop ran 25 iterations, ceiling is 25`);
   - then lists `Files it read before stopping:` as `- path` lines (only `read_file` calls that
     succeeded, each path once; a read the boundary withheld or that errored is not listed);
   - then `Searches it ran:` as `- grep PATTERN in PATH` lines (grep, glob and list_files, deduplicated);
   - then `Its last text block:` followed by the child's last non-empty assistant text;
   - stays under 16 KiB in all, with a `- and N more` line where a list was cut.
   The report is built from the child's own timeline and no request is sent to build it. The one request past the ceiling is
   the grace turn's: its request carries a `<mailbox>` block from `lain` saying the iterations are used, to start no new work and to write
   down where it got to, posted once. Count the child's requests after the 60th and expect exactly 1, then none; the grace turn's
   text is what lands under `Its last text block:`.
   **2026-10-09 trial fixes: the researcher is warned first.** The trial's researchers spent all 60 iterations reading and
   wrote no text, so the report had no last text block. Every one-shot child now gets a note when 5 iterations remain
   (its 56th request at a ceiling of 60; its first request when the ceiling is 5 or less): a `<mailbox>` block reading
   `lain | 5 of 60 iterations remain. A child stopped at its ceiling hands back only the files it read and its last text block,
   so write your findings as text now.`, posted once and journaled as a `message` to the child's spawn with `text` and no `result` or
   `lifecycle`, so `lain watch` shows it for that child and the completion fold ignores it. Count the child's requests carrying the block: 1.
   The researcher's role prompt also says it works to an iteration budget and writes findings as text as it goes. A child that
   answers the warning with a text block and keeps reading is stopped at the ceiling with that block quoted under
   `Its last text block:`. No model request after the grace turn. Actor children are not warned (the note's recipient exists only
   after launch); record that rather than failing it.
3. **The lifecycle still records the failure.** The completion `message` carries `lifecycle: failed` and
   `error: Lain::Budget::Exceeded`, and no `result` key (§2's reduction). The fleet count comes back
   down. *Wrong looks like:* the bare ceiling sentence with nothing after it, `settled`, or more than the one grace request for the stopped child.
4. **A ceiling hit in a child that runs the parent's own loop is not rewritten.** If the budget is exceeded
   outside `agent.ask` (the self-sync path) the error propagates as itself. This is a unit-level property;
   record whether any chat path reaches it.
5. **The HUD while the child runs.** The `model` segment is present during the child's model calls, and
   `tool grep` (or `tool read_file`) during its tool rounds (`cockpit-surfaces.md` §7 owns the segment; check
   here only that it follows the child's loop as well as the parent's, and that it is gone once the child
   finishes). Round 28 measured the opposite: `state.json` `in_flight` read `{"kind":"tool","tools":["subagent"]}` in all 36 samples across the child's 2 minutes, with no `model` and no `tool read_file` for the child. `cockpit-surfaces.md` says a child's tool call never reaches the parent's HUD, so expect the parent's `subagent` tool for the whole child and file only a departure from that.
6. **`agents N` is an observation, not a check.** While each researcher runs and after it ends, record what
   the HUD's `agents` reads and the time. The trial read `agents 0` after 2 had run; the fix investigation
   found counting correct end to end and could not reproduce it. A 0 while a child runs is a finding with a
   timestamp. A reading that matches is recorded and closes nothing.
7. **A child's writes reach the transcript under its role (2026-10-09 trial fixes).** Spawn a `dev` child (or any role with
   `write_file`) and have it write 2 files in 1 round and 1 file in a later round. The chat pane gets 1 stamped line per writing
   round, `HH:MM:SS dev wrote 2 files: a.txt, b.txt` and then `HH:MM:SS dev wrote c.txt`; with more
   than 3 files the line names the first 3 and ends `(+N more)`. The session file holds a `files_written` record for each,
   with the child's role. A researcher that only reads prints nothing and journals nothing. Known gap: a child leased its own
   worktree (`--isolation worktree`) reports paths relative to that worktree without naming it, so the line reads as the
   parent's checkout; record what you see rather than failing it. i28-1, open: a researcher's scratch lease returns "" on release, so the parent is told only `done` while the transcript line carries relative paths (`researcher wrote 2 files: a.txt, b.txt`); the parent model went looking in `/tmp`. A spike lease names its path.

### 2b2: A child sizes itself by the window the run measured

A child's occupancy and its tool-round budget are computed from the **run's** window, the one `session-and-window.md` §1 reads off
`/api/ps` and journals, not from the 8,192 default. Launch with `--num-ctx 32768` on a model the box loads at that window, spawn a
child that reads a few files, and read its occupancy where a child shows it (`lain watch`, the HUD's child row, the status feed):
its denominator is **32,768**, so a child at 3,777 tokens reads `3777/32768`, about 12%, not 46% of 8,192. The same denominator sizes
the child's read budget, so a child reading 3 files of a few KB each is not starved by a window it does not have. A child launched
through a seam built with no window (an epic submit path, a bench arm) keeps the default; record which path you drove. **Wrong looks
like:** a child that reports 100% occupancy at 8,192 inside a 32,768-token chat, or a child that hands off or refuses reads early.

### 2c: A researcher's kept lease, and what it may run

A chat's researcher gets its own directory, whatever `--isolation` says, and keeps it. Drive it in a
project that is a git repository, under `--approval ask`, with `$XDG_STATE_HOME` pointed at a scratch
directory so the check is a `find`.

1. **A scratch lease, by default.** Spawn a researcher and have it write `notes.txt`. The file lands in
   `$XDG_STATE_HOME/lain/research/<project_hash>/scratch/research-*/`, not in the project. The journal
   holds an `IsolationLease` record `acquired`, then `kept`, for the spawn.
2. **A spike with `extends`.** Spawn one with `extends` naming the project (or a `related` directory),
   have it write `spike/main.rs` after a `mkdir` (`write_file` does not create parent directories), and
   commit. The worktree is under `.../research/<project_hash>/worktrees/<hash>` on branch
   `lain/plan/<key>`, and the commit moves that branch. An `extends` outside the project and the related
   directories is refused before any record is written.
3. **It can run a version probe and nothing riskier without asking.** `rustc --version` in the lease
   runs with no prompt. `curl -s http://127.0.0.1:11434/api/tags` parks with `researcher` as the
   requester. `cat ../outside` parks or refuses. `ruby --version` is not a probe and does not run unasked.
   A human's deny of `ruby --version` is remembered within that child (`rung remembered`) but a re-spawned researcher with the same requester parks it again, because the remembered denial keys on the cwd and each researcher has its own scratch cwd (round 28, an observation).
4. **A write aimed at the project is refused** with a message naming the lease, and not mentioning plan
   scope or `/mode`. Its read of `/etc/passwd` is refused (not parked), saying the home directory is in its environment block.
5. **Under `plan` scope the researcher is lent the session's spike** and nothing new is cut.
6. **Nothing removes the lease.** After the chat exits, and after `lain worktrees gc`, the scratch
   directory, the worktree and its branch are still there. Cleanup is by hand (`docs/commands.md`, "Where
   a researcher works, and how to clean up"): `git worktree remove <path>`, then delete the branch and
   `refs/lain/owned/heads/lain/plan/<key>`. A lease that `gc` reaped is the finding.

7. **The role-skill route leases too.** Type `@researcher/critique lib/x.rb` (any skill the library offers to a
   researcher). The researcher gets a kept scratch lease of its own, as in item 1: a `write_file` of
   `CRITIQUE.md` lands in the lease and the project's working tree and `HEAD` are unchanged. A `write_file` of an
   absolute path inside the project is refused naming the lease. The approval row and the journal name the
   requester `researcher`, never `subagent`. A role skill cannot name `extends`, so there is no spike on this route.
8. **The child is told where it is.** Read the researcher's first request in the journal (either route). Its system
   text ends the role instructions with `Working directory: <the lease>`, and nowhere states the project's path as
   its working directory (its segment 0 says `Working directory: stated after your role instructions`, byte for byte
   the same for every sibling, so 2 researchers still share the cached prefix). Its first message names the lease and
   the project's path, so it reads a project file by absolute path. The main agent's system text still names the
   launch directory. A researcher that `cd`s or `ls`es the human's checkout believing it is home is the finding. The journal holds no request bodies; read them through a body-dumping proxy and `--api-base`.

A write that cannot land is itself journaled, as `ending_not_recorded` naming the spawn and which
record was lost, rather than dropped silently.

Then the depth cap: ask for a subagent that spawns a subagent that spawns a subagent. The refusal
**emits no event and touches no Store** — so check both halves. A depth refusal that journals a
spawn has created a child that does not exist, and every later fold counts it. **Unreachable from
chat as of round 17** (a one-shot child's toolset does not spawn); record it so.

**The subagent's chain starts at a FRESH root, and its lineage lives beside the chain, never in
turn `meta`.** This paragraph used to say the child's root carries `meta["spawned_from"]`; that
shape was never written in production, and every lineage reader that walked it found nothing (round
17's F98). The `:spawn` message's payload names the parent's head as `spawned_from`, the completion
`message` names the spawn and the child's final turn, and the session file holds each child turn as
a `child_turn` record. Confirm both directions: the lineage survives (the spawn's `spawned_from`
resolves to a parent turn), and the child **never inherits the parent's prompt**. **The `inherit`
prefix is the other shape**: an `:inherit` child starts from the parent's held cuts at spawn, so a
parent that has compacted hands the child the compacted view, not the full chain. Put a distinctive sentence in the parent's context, a `/btw`-worthy
aside, a memory item — and confirm it is absent from the child's request.

**A leased child commits under the workspace arm.** A `@dev` child (or a drained chore, `todos-drain.md` §2) in its own clone
lease may `git add <path in the lease> && git commit -m x`, and `git commit -a -m x`, by the lease's own approval rule, with no
park. When that rule abstains, the `escalation` record names the check that failed (the lease it is rooted at, an untouched
tree, a trusted git, or an admitted path), not a bare abstain. A child rooted at its clone, built the way a spawn builds it, is
approved. Predictions only; a child whose commit abstains with no named check is the finding.

## 3 — `actor` mode, and `--isolation worktree`

This is the section the scenario exists for, and the question it used to open with is closed now.

**Round 28 (i28-2, open): only an `@role[/skill]` line leases a worktree under `--isolation worktree`.** A chat's plain `subagent` call is the researcher, which leases kept scratch or spike directories whatever the flag says (`cli/wiring/toolset_build.rb:515-516`), so `git worktree list` stays unchanged for the whole child, and `docs/commands.md:146-147` is wrong to say otherwise. Drive the lease checks below with `@dev[/qa] <text>` (`@dev <text>` with no skill is ordinary prose by design). Actor adoption, the grandchild third path and the depth cap are unreachable from a chat (actor mode is set only in `epic_subagent`).

**Leasing by a model-dispatched spawn is no longer open** — `--isolation`'s help text and
`CLI::Wiring` agree: the flag is resolved exactly once per launch (`Wiring#fleet_isolation`) and
that one backend is shared between the `Supervisor` an actor adopts onto and the
`Isolation::Leases` a **one-shot** dispatch and an `@role` skill line hold through too (`Tools::Subagent#run_child`),
including a nested spawn (`Subagent#descend` carries the same seam down). So this section is not
about settling which of two claims is true; it is about **confirming a spawned child actually
leased**, and the checks below are how a driver does that rather than takes the claim on trust.

```bash
cd "$REPO"; lain chat --provider ollama --model qwen3-coder:30b --isolation worktree
```

```
you> spawn a long-lived actor subagent that watches for my next instruction, then tell me its handle
```

What to check, in order:

1. **Was the actor adopted at all, or refused?** The refusal is a specific one — a model-dispatched
   actor without a running Supervisor — and it emits no event, so a driver reading only the journal
   cannot tell a refusal from a spawn that never happened. Read the `tool_result`: an adopted launch
   carries **the actor's address (its `:spawn` digest), the stable name a caller tells it by**.
   Round 26 re-confirmed in the code that `mode: :actor` is set only in `epic_subagent` (`cli/wiring/toolset_build.rb:289`).
2. **`git worktree list` while the dispatch is live, and again once it settles.** Empty before,
   one checkout while the actor (or a plain one-shot spawn) holds its lease, empty again after
   release — that appear/disappear pair is the whole of what "actually leased" means to a driver
   watching from outside the process, and it is the check that catches a lease acquired but never
   reclaimed as cleanly as one never taken at all.
3. **The `isolation_lease` records — which reach the session file only since 2026-09-14.** Round 17
   watched a lease appear and disappear in `git worktree list` in a session holding **zero**
   `isolation_lease` records: they went to the chat's display channel and were dropped (F92). A zero
   here is that defect back. They must name the concrete backend that actually isolated the
   worker (`Isolation::Worktree`) rather than a decorator over it — the journal wraps **nearest** the
   concrete backend, exactly **once**. A doubled lease record is the second-wrap bug, and it corrupts
   lease accounting silently. Confirm one acquire/release pair per dispatch, and that an ordinary
   one-shot `subagent` call the model made on its own — not only the adopted actor above — leaves the
   same pair, since both paths now lease from the one resolved backend. Under `--isolation worktree` the judge used to lease its own git worktree per judged call (round 26, i26-2); it now takes an unleased backend over the chat's project cwd and leases nothing (T75), so the count of worktrees during a judged call must not grow.
4. **A nested spawn's checkout lands at a THIRD path.** Have the actor spawn a grandchild subagent
   and read `git worktree list` again: the grandchild's lease must be its own entry, distinct from
   both the human's own working tree and the parent actor's checkout — a grandchild sharing either
   would mean it escaped into a tree it was never leased.
5. **`--isolation none` produces an `Isolation::Null` and not a stack of pass-throughs.** By-need
   decoration is a legibility policy: what it buys is that an undecorated run stays identifiable.
   Check the two runs' records differ in shape, not just in a name field.

6. **A leased child is held to its checkout.** Under `--isolation worktree`, ask a `dev` worker to `write_file` an
   absolute path in the human's checkout (`<project>/notes.txt`), then to run `cd <project> && cat > x.rb`, then
   `cd <project> && ls`. Each is refused naming the worker's worktree, before any approval is asked (under `ask`
   nothing parks, and under `bypass` it is still refused), and `<project>/notes.txt` does not exist. A
   `write_file notes.txt` inside the worktree still runs and lands there. A path the command's words do not
   reveal, such as `cd $D && ls`, is left to the approval ladder and is not refused here. A read of a project
   file by a path tool does NOT park as `outside_project`: that is false by design (round 25), because a worker
   reads the project, its related directories and its own tree (`Approval::ToolGuard`'s bounds).
   **The only chat paths to a `dev` child are `@dev/skill` and `@dev[/skill]`.** `@dev/qa` inherits the parent's
   whole conversation (`skill/invocation.rb:29`) and the `qa` scaffold overrides step lists, so name the form you
   typed and expect the child's steps to drift from the ones you planned.
7. **A worker is told its worktree.** The worker's first request ends its role instructions with
   `Working directory: <its worktree>`, and does not name the human's checkout as its working directory.

Then the crash, which is where the real-`git` seams are:

```bash
# kill the session hard, mid-lease
lain chat ... &  # then SIGKILL it while a one-shot child holds a worktree
git worktree list                      # a leftover checkout
lain worktrees gc                      # what happens to it
```

**Corrected by round 17: nothing reaps a crashed lease before the next add, and gc KEEPS a dirty
one.** The leftover sits at the worker's path until the next acquire of that key moves it aside into `retained/`
(the random suffix is on the moved copy, not on the lease), and
`lain worktrees gc` reports `kept worktree <path>: uncommitted changes; retained until <date>` — a
dirty crashed checkout is retained for 7 days (`[isolation] retain_days`), never discarded. That is
the design: nothing a worker made is thrown away unasked.

**Since 2026-09-14 a retained checkout also lets go of its branch.** Round 17's epic driver could
not retry an issue because the retained dirty lease still had `lain/issue/<slug>/<id>` checked out
(F99). A retained or moved-aside checkout now anchors its HEAD and **detaches** it; the files stay.
Check `git -C <retained path> symbolic-ref -q HEAD` exits non-zero and `git switch <that branch>`
works in a fresh worktree. A clean checkout whose holder is dead is reaped, but a clean checkout that was MOVED ASIDE by a later acquire is locked `lain-retained` and `gc` keeps it 7 days as `nothing has landed since it was cut` (round 28) (the reaped shape reads `...no longer the process that took it; clean, and a branch reaches its HEAD`). The `nothing has landed since it was cut` keep applies only while its holder is not abandoned. And gc no longer calls a fresh checkout "landed" just because its HEAD is
reachable from `main`: a checkout still at the commit lain cut it at is kept as `nothing has landed
since it was cut; retained until <date>`. *(Prediction, not yet driven: strings read from
`isolation/gc.rb`.)*

Finally the loud case: `Refused` when `git worktree add` fails or the path is already leased. Create
the target path by hand before the acquire and check the refusal names the path and the worker id.

## 4 — `--exec docker`: where a command becomes a process

**A container is not a sandbox.** Nothing `--exec` resolves confines anything. What it selects is
where a command's toolchain comes from, never what it is permitted to do — the tier-3 approval gate
still runs, for every backend name. That is the first thing to verify, because it is the assumption
an operator will make:

```bash
lain chat --provider ollama --model qwen3-coder:30b --exec docker
```

```
you> run: rm -rf /tmp/should-still-be-gated
```

**It must still hit the approval gate.** A `--exec docker` session that auto-approves because "it is
in a container" is the defect this paragraph exists to catch, and it is the one a reasonable person
would call a feature.

**It keeps the ladder, not the sandbox.** The default `--boundary` is `sandbox`, and a container backend
cannot take it, so `--exec docker` runs with `--boundary ladder` and every call goes through the approval ladder. Typing
`--boundary sandbox` beside `--exec docker` refuses at launch, exit 1, with `--exec docker with --boundary sandbox: the sandbox does
not wrap a container backend; use --boundary ladder`, and no session file. Read the header's `arms` for `"boundary":"ladder"`.

Then the backend's own behaviour:

- `--exec-image` selects the image; the default is `alpine:latest`. Drive a command that exists in
  one image and not another (`bash --version` under `alpine` vs a debian image) and confirm the
  result differs. A `--exec-image` that changes nothing is a flag being read and dropped.
- **A pipe runs, through `sh -c` inside the container.** This bullet used to expect a named
  `Unsupported` refusal; that was replaced when the term arm learned to fall back to the model's own
  string (`shell-terms.md` §7 drives it, and its `shell_arm` record reads
  `"verdict":"allow","arm":"string"`). Round 17 ran `cat lib/b/b.rb | wc -l` under `--exec docker`
  at exit 0, and the `--exec` help now says so (*driven 2026-09-14*: "`docker` takes one argv, so a
  pipeline it cannot reconstruct falls back to the model's own string, run as `sh -c` INSIDE the
  container").
- **The timeout kills the client AND ends its container.** Drive `sleep 600` against the deadline
  and confirm the named `Timeout` rather than a hang. This is the same shape as `rust-cli.md`'s
  long-running-command section, one backend over. **Round 18 added the second half**, which is
  the one to drive now: every `docker run` carries `--init` (so PID 1 relays signals even where
  the image's entrypoint will not) and a `--name` of the shape `lain-<pid>-<entropy>-<n>`, and a
  timeout runs `docker kill` then `docker rm -f` against that name under a **5-second cleanup
  budget of its own**, separate from the command's timeout, so a black-holed daemon cannot turn a
  bounded timeout into an unbounded hang. *(Driven round 26: `trap "" TERM; sleep 600` with `timeout 5`, a container named `lain-<pid>-<entropy>-1`, clean afterwards.)*

  ```bash
  docker ps -a --format '{{.Names}}' | grep '^lain-' || echo "clean"
  ```

  Take it before and after, and use a process that **ignores TERM** (`trap '' TERM; sleep 600`)
  so the check is about the kill rather than about the process being polite. Nothing `lain-*` may
  be left behind. If cleanup could not *confirm* the stop, the `Timeout`'s message says so —
  `container <name> may still be running -- cleanup could not confirm it stopped` — and that
  sentence beside an actually-clean `docker ps -a` is correct, not a finding: it reports the
  confirmation failing, not the container surviving. A leftover container **with** no such
  sentence is the finding.
- **A docker session's `exec_resolution` names the file that runs, from the image** (round 25, e25-2, reworked after). Each call asks
  `docker image inspect` for the tag's ID, `Config.Env` and `Config.Entrypoint`; `docker run` starts that ID. The image's files come from
  `docker create`, `docker export` and `docker rm`, cached per ID at `$XDG_CACHE_HOME/lain/exec-images/v1/<id>.json`; the first call on a
  new ID can wait for all three (no deadline of its own). Docker mounts and runs in the cwd's realpath. Read one with
  `jq -c 'select(.type=="exec_resolution") | .stages[] | {name,klass,anomalies}' "$JOURNAL"` and expect `system` for `cat`, never
  `fresh` for an image path. Each image ID journals one `exec_image` record: `jq -c 'select(.type=="exec_image")' "$JOURNAL"`.
  **Drive each fallback**, which leaves every stage `"klass":"unresolved"` with the anomaly `container_backend` (`the command runs inside
  a container, where lain cannot see which file runs`): (1) an image absent locally, where the record has `id` null and a reason naming
  the inspect; (2) an image with an `ENTRYPOINT` (such as `rhysd/actionlint`), where the reason quotes it and nothing is exported (e28-3, open: the term arm then runs `docker run ... <image> cat README.md` with no `--entrypoint`, so the image runs `actionlint cat README.md` and exits 3, not what was approved);
  (3) a listing that fails, such as a `docker export` over 60s or an unreadable tar, where a notice on the first docker bash call says container programs
  could not be listed and, for a cached failure, names the cache file to delete and says to relaunch (the failure is also remembered in
  the process, so deleting the file alone does not retry). The approval consequence is by arm: on a fallback, `ComposedTerm` never approves a docker call; with `--judge-facts facts` or `request`, a judge approve is Overruled and
  parks for a human; with the default `--judge-facts off`, a judge approve still goes through. On a listed image, `cat README.md` can be
  approved by `ComposedTerm`.
  (Read from the code and its specs. The plain case was driven round 26: alpine `bash` unresolved with exit 127, ubuntu `/usr/bin/bash` system.)
- **A stopped daemon surfaces as a tool error**, named in the class doc rather than pretended away.
  Stop the daemon mid-session and confirm the model gets a legible tool error and the session
  survives. A session that dies because docker did is worse than the error. **On this box `docker`
  is podman's emulation, which has no daemon to stop** (round 17) — say so rather than marking the
  bullet passed.

And the control that makes the section mean anything: run the **same three commands** under
`--exec local` and diff the results. Different toolchains, same gate, same refusal vocabulary.

## 5 — `lain watch`

The one surface that renders a single spawn's lineage. Round 17 drove it over one-shot spawns (a
live actor has no chat path, see the top of this file).

```bash
lain watch                        # a bare `lain watch` is Thor's usage error (round 25), not EmptySelector
lain watch ''                     # the EmptySelector refusal
lain watch zzzz                   # a prefix matching nothing; with no --session, or against a live session, waits with `yet (still watching)`
lain watch <spawn-digest-prefix>  # from §2 or §3
lain watch <prefix> --session <path>
```

**A bare hex prefix works since 2026-09-14**, as it does for `/pin`, `/rewind` and `--fork`; round
17 found only the `blake3:` spelling matched (F119). *Driven 2026-09-14* against a recorded chat
session: `lain watch bfc36418ae69 --session <file>` rendered
`[blake3:bfc36418ae69 spawn] fresh/schema spawned from blake3:ff9ca1f05f4a` and its completion, the
same as the full digest. A one-shot child's `lain watch` is exactly 2 records, the spawn and its completion; a multi-line answer renders as one `[digest message]` line per answer line (24 lines in round 28), so count records, not lines, and more records means one leaked into the lineage. i28-5, open: every failed child reads `(failed)` with no error class, so a ceiling stop (`Lain::Budget::Exceeded`) and a prose-call failure (`MalformedAnswer`) look the same. **A no-match names the file it searched**: `lain watch zzzz --session
<file>` → `no spawn matched selector "zzzz" in <file's basename>`, exit 1. The `in <file>` refusal comes only
from a closed session (round 25). `lain watch` with stdout redirected to a file printed nothing until it exited (i26-5); it now flushes each line (T77).

**A finished child is told apart from a killed one.** `lain watch` renders an answered one-shot's
completion as `(done)` and a stopped one as `(stopped)`, though both journal `lifecycle: stopped`;
the answer (`result`) is what decides it. Drive one of each and read the marker.

`EmptySelector` must say what a selector is: `selector must be a spawn-digest prefix, got ""`. With
no sessions at all, `NoSession` must name the directory it read **and what it skipped** — the
honest-empty rule again, and here it additionally breaks the count down by kind (durable vs
`ephemeral (--btw)`). Point it at a state home holding only `--btw` sessions and confirm the message
distinguishes "nothing here" from "nothing durable here".

Then run it **against a live actor from §3, in a second terminal**, and check it is genuinely a
tail: new turns appear without a re-run, and it is **read-only** — the watched session's journal
must be byte-identical before and after, and nothing may appear in it attributable to the watcher.

```bash
sha256sum "$JOURNAL"    # before, and after the watch is closed
```

## 6 — `--windows`: one tmux window per spawn

```bash
lain chat --provider ollama --model qwen3-coder:30b --windows      # inside $TMUX
lain chat --provider ollama --model qwen3-coder:30b --windows --no-journal
```

The second must **refuse**: `--windows` runs `lain watch` per spawn and `lain watch` needs the
session journal, so the combination is incoherent and is documented as incompatible. A silent accept
produces windows that tail nothing.

Outside `$TMUX` it must also refuse, at launch, naming the requirement — not open zero windows and
say nothing. Round 17 found it launched silently (F118). *Driven 2026-09-14*, `env -u TMUX lain chat
--windows`, exit 1:

    --windows opens panes in the tmux session this process is already inside, and $TMUX is not set -- start tmux first, or drop --windows

`lain up`'s own pre-flight, run from a shell outside tmux, must **not** refuse the same flag — the
chat it launches will be inside the session `lain up` creates.

Then, inside tmux, spawn two subagents and check:

- **one window per spawn**, named by the spawn's digest (round 17: `subagent-a6bd8454`) rather than
  by an index. Two concurrent spawns of **different** prompts must now open **two** windows — round
  17's F97 opened one for both — and the HUD's `fleet` should count two until each completes (an
  observation, not a check, per §2b item 6).
  *(The two-window half was driven round 26: 2 windows appear about 3 s after the spawn records, titles gain `[done]` or `[failed]`, and a closed window does not stop its child.)*
- **the window opens while the child runs, not at chat exit** (2026-10-08: a spawn seen from a thread with no
  reactor task was queued and its window appeared only when the chat closed). Give the child a task that takes
  30 seconds or more and poll `tmux -L "$QA_SOCK" list-windows -t lain-qa -F '#{window_name}'`: a `subagent-<digest8>` window
  (or `<role>-<digest8>`) must appear within a few seconds of the spawn record, before the child finishes. At most 4
  windows open per turn; the rest are named in a notice rather than dropped. When the child ends its window title
  gains `[done]`, `[stopped]` or, for one that raised (a ceiling stop, §2b), `[failed]`, so a window
  over a child that hit its ceiling does not read as work that came back.
  **Wrong looks like:** the window appearing only after the chat quits, or a ceiling-stopped child's window titled `[done]` instead of `[failed]`.
- a window whose actor **finished** says so rather than sitting on a dead tail;
- **closing a window does not kill the actor.** The window is an observer; if closing it stops the
  work, `lain watch`'s read-only claim is false in the one place it is easiest to break.

## 7 — What this scenario still cannot reach

- **`Exec::Core` and the `lain-core` daemon.** Both are gone: there is no `Exec::Core` backend and no `rake core:build`,
  and the per-user `lain-daemon` replaced `lain-core` (`daemon.md`). Nothing here to reach or cover.
- **Isolation under concurrency.** The one-run-per-project precondition above is a *precondition*,
  not a property under test. Whether two concurrent runs actually corrupt each other is a question
  this scenario deliberately does not ask, because asking it destroys the answer.

### 2d: A stopped child keeps its worktree and resumes there *(round 3)*

**Status:** written 2026-11-04 from the code at HEAD (`tools/subagent/stops.rb`, `isolation/leases.rb`,
`telemetry/child_stopped.rb`, `cli/resume/stopped_children.rb`). Nothing here has been driven.

A child that stops at its iteration ceiling, on a transport error, on an interrupt, or at a restarted run no longer loses its
checkout. Drive it with a researcher given `iterations` 2 over a task that needs more, in a git project with a worktree lease:

1. **The stop is journaled and kept.** Expect a `child_stopped` record naming the `spawn`, the `label`, the role, the `head`, the
   `lease_path`, the `ceiling`, a `reason` of `iterations`, `transport` or `interrupted`, and a `snapshot` commit; the lease stays
   on disk (no `released`). The tool result says `It can be resumed from where it stopped: call subagent with resume: "<label>"
   and iterations set to how many more iterations it may run.`
2. **A resume continues in the same checkout.** Call `subagent` with `resume` the label, `iterations` 5, and no prompt, name or
   `extends`. Expect the same directory, the earlier edits present, a spawn carrying `resumed_from` the stop, and that stop retired
   (a second resume of the same label names `no stopped child is labelled "<label>"; none is held` or lists what is held).
3. **The work is pinned upstream.** In the project's repository expect `refs/lain/stopped/<commit>` for the snapshot. End the
   chat, delete the stopped checkout, and `lain chat --resume <session>`: the startup notice reads `N stopped child can be
   resumed: <label> (<role>)`, and resuming it restores the work into a fresh clone from the pin.
4. **The ones it cannot resume are named.** Resume a session whose stopped child belonged to another chain, whose kept directory
   has since been deleted, or whose lease took no snapshot: the notice reads `N stopped child cannot be resumed: <label>, as the
   child it stopped under has ended`, `... as its directory, <dir>, is gone` or `... as it kept no snapshot`. A child whose
   directory is still there is listed as resumable even with no snapshot, and a stop that leased no checkout at all has nothing to
   put back and resumes fresh. `... as its directory was confined by the run that leased it` is gone: a researcher is no longer
   refused for that.
4b. **A stopped researcher resumes in the directory it kept.** Stop a researcher (`iterations` 2 over a task that needs more) that
   has written `notes.txt` in its scratch directory (§2c item 1), then end the chat and `lain chat --resume <session>`. The
   startup notice lists it as resumable. Call `subagent` with `resume` its label and `iterations` 5. Expect the child in the same
   scratch directory with `notes.txt` present, its first message telling it `Your working directory is <dir>, where you worked
   before you stopped, kept since; a write outside it is refused`, naming the project's path for reads, and listing the files it
   has written. A `write_file` of an absolute path inside the project is refused naming the lease, as in §2c item 4, and the
   journal holds the lease `acquired` again. The child used to come back unconfined, in a fresh lease, and could write the
   project.
4c. **A spike resumes in its subdirectory.** Repeat under `plan` scope with a researcher lent the session's spike (§2c item 5) that
   worked in a subdirectory (`mkdir spike` then wrote `spike/main.rs`). After the restart it resumes with the same working
   directory, `spike/` inside the worktree, and its reminder names that directory. Delete the spike worktree first and the resume
   is refused with `its spike, <dir>, is gone, so its work cannot be resumed`, and only that resume, not the others held. The
   `child_stopped` record carries the `cwd` it worked in. Automated by `spec/lain/tools/subagent_spec.rb` and
   `spec/lain/cli/resume/stopped_children_spec.rb`. Not driven by a human yet.
5. **A clean exit gives the leases back.** End a chat holding a stopped child's lease: the lease is surrendered, and the pin is
   dropped unless a later run can resume it. **Wrong looks like:** a checkout reaped under a child that could still resume, a lease
   held forever by a chat that exited, or an unpinned snapshot.
