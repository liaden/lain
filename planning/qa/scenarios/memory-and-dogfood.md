# Scenario: memory, and the two passes that read a finished session

**What it exercises:** `memory_write` / `memory_read` and their shared ceiling,
`Memory::ProjectStore` (the one durable store per project), `Memory::Index`'s content-addressed
chain, `Memory::JournalMemoryRoot` (the `memory_root` record beside every `turn_usage`),
`Telemetry::MemoryLoaded` (the store version a session opened on), the memory manifest riding
every Request through `Workspace`, `lain consolidate`, `lain improve` (notes on the user's own lain
setup: its config, roles and skills, never lain's source), `improvement_write`,
`lain improvements`, and `qa-lain bench sweep` — the offline five-arm retrieval eval.

**Round 18 made memory durable and project-wide, which changes what this scenario expects.**
Before it, each chat kept its own index and nothing survived the process that wrote it; the
"read it back in a fresh session" check in §4 was a hope. Now there is one append-only
`store.ndjson` per project under `$XDG_STATE_HOME/lain/memory/<project-hash>/`, and **the fresh-session
read-back is the expected outcome rather than the aspiration**. It is also strictly separate from
compaction: different objects, different records, and neither reads the other — a handoff state
document never reaches the store, and the consolidation clerk never reads a compaction
replacement.

**The question it answers:** does what a session learned come back, and does the record say where
it came from? Memory is the one subsystem where a silent no-op is indistinguishable from success:
an index that never records still answers every read with "no such id", and a consolidation pass
that spawns nothing still exits 0.

**Cost:** cheap to minutes. `bench sweep` and both `--dry-run` passes need **no model at all**. The
live `consolidate` and `improve` passes take one ollama spawn per completed lineage.

**Needs:** `bench.md` up for §4 and §5 only. A **finished** session with completed subagent
lineages — §3 says how to manufacture one cheaply, and without it both passes correctly do nothing
and the round learns nothing.

**What is deliberately NOT here, because it is not wired:** `Context::Recall` — push-recall into the
message tail. It is an opt-in pipeline stage; the default pipeline is `Reminder >> CacheBreakpoints`
with **no memory index to search**, and no chat path composes it. That is a bench axis awaiting a
sweep, not a live path with a gap in its coverage, and a scenario that "drove" it would be measuring
nothing. Recorded here so the next round does not go looking.

---

## 1 — The manifest is context, not a call

The first thing to establish, because it is the thing most easily assumed backwards: **there is no
tool that lists memory.** The manifest rides every Request through `Workspace`, so it is a fact
already in context. `memory_read` fetches the body behind a manifest line and nothing else.

Write three items, then read the journaled request:

```
you> remember, under id `toolchain`, that this box needs ruby 4.0.6 from mise
you> remember, under id `suite`, that the suite command is `bundle exec rake pspec`
you> remember, under id `tmpdir`, that TMPDIR must sit on the repo's filesystem
```

```bash
ruby -rjson -e 'ARGF.each_line{|l| r=JSON.parse(l) rescue next;
  next unless r["type"]=="request"; puts r.to_json[/<workspace.{0,600}/m]}' "$JOURNAL" | tail -1
```

The journal holds no `request` records (round 25), so this reduction prints nothing. Capture the request on the wire
instead (a forwarding proxy in front of ollama) and run the same match over that body.

Expected: **one id and one description per item**, and **no bodies**. A manifest that carries bodies
turns every turn into a full memory dump and is a cost defect that nothing else here would catch.

Then confirm the model can act on it:

```
you> what do you remember about the suite?
```

It must issue a `memory_read` for `suite` rather than answering from the manifest line — the
description is a pointer, and a model answering from the pointer alone is a prompt problem worth
recording even though it is not a lain defect.

## 2 — The ceiling, on the write, and why

Both tools bound at **16 KiB (16,384 bytes)**, and they are asserted equal rather than remembered. (This
section said 256 KiB until round 20: the shared ceiling is `Tool::Bounds::RESULT_BYTES`, `16 * 1024`, for the
write and the read alike, so a 300 KiB body proves nothing about where the line is. Drive 16,384 bytes
(admitted) and 16,385 (refused).) The ceiling is
on the **write**, and that placement is the design:

- a ceiling on the read alone would be an asymmetry with no way out — the write would accept a body
  its sibling then refused **forever**, and the model would be told to shorten bytes it can no
  longer see;
- on the write, "write less" and "split it across ids" are moves the model can actually make,
  because it still holds the bytes.

```
you> memory_write id `big`, description `too big`, body: <a 20 KiB body>
```

Expected refusal, naming the subject, the size and the ceiling, and offering **the two narrower
moves**: "write less — keep the body to what a later read actually needs" and "split it across
several ids, one subject each, so the manifest can point at the right one".

Drive the boundary through the library (`Tools::MemoryWrite.new(recorder: Memory::Recorder.new, author: Memory::Author.chat).call(...)`), because the model will not emit a body of an exact size. Round 26: `memory_write` accepted `AWS_SECRET_ACCESS_KEY=`, `DB_PASSWORD=`, `GITHUB_TOKEN=` and kin, because the credential pattern's `\b` never fires inside an identifier (g26-2). Fixed (T50): a compound name ending in a credential word now refuses when its value is a quoted string or a bare run of 6 or more characters holding more than letters and underscores. A letters-only or digits-only bare value, `secret_key_base: string`, `access_token = request.headers['X']` and `token = ::Token` are still stored. Plant a fake value of each shape and count hits in a fresh session's file. Drive the shapes through a real chat, not the library: the guard is `Middleware::RefuseSecretWrites`, so `Tools::MemoryWrite` alone stores every credential shape (round 28 drove 7 shapes through a chat, all refused by name, 0 fake values stored). i28-3, open: the guard declines a placeholder only for an id read masked this session, so a clerk pass stored `API_KEY=<redacted:1>` as a durable fact.

**Then the check that says the pair is really matched:** the write's ceiling being no higher than
the read's makes the read's ceiling *unreachable through the toolset*, which is what lets it be
described as a runaway guard. Confirm there is no accepted write that produces a refused read. If a
round finds one, the two constants have drifted and the read's refusal text — which tells the model
the item "predates the ceiling" — has become a lie.

Drive the read refusal directly anyway, by planting an oversized item in the index outside the
toolset. Its two narrower moves are different from the write's, and both had to be rewritten once
because neither of the first draft's survived being followed — one named a tool that does not exist,
the other was destructive **and** needed the very bytes the refusal withheld. Check the current
pair is followable.

## 3 — The root, the chain, and what a write does not destroy

**A write never destroys the item it supersedes.** So `memory_write` reports the **new root** rather
than "ok" — that root is the caller's only handle on what was readable before the write.

```
you> memory_write id `suite`, description `the suite command`, body: `bundle exec rake pspec, 21-27s`
```

Capture the root it reports. Then overwrite the same id and capture the second root. Both must
resolve:

```bash
ruby -rjson -e 'ARGF.each_line{|l| r=JSON.parse(l) rescue next;
  puts "#{r["turn_digest"] || r["digest"]}\t#{r["type"]}" if %w[turn_usage memory_root].include?(r["type"])}' "$JOURNAL"
```

(`turn_usage` carries `digest`, not `turn_digest`, so the reduction reads either; round 25.)

Two properties, and the second is the one a casual read misses:

1. **Every main-agent `turn_usage` is followed by a `memory_root` naming the same turn digest.** A child's `turn_usage` is journaled as a plain record with no paired `memory_root` and no `memory_root` of its own, so do not file the missing root; count roots against the main agent's turns only. The root is
   read from the recorder at the instant the record is written, never cached.
2. **`turn_usage` comes FIRST.** A reader scanning forward must see a turn before its snapshot —
   commit order all the way through. A `memory_root` preceding its `turn_usage` is the finding, and
   it makes every fold that pairs them silently off by one turn.

The Agent stays memory-blind by construction: it never sees `Memory::Index` or the `Recorder`, only
a journal that happens to also remember the root. Nothing outside can verify that directly; what it
CAN verify is the consequence — no `memory_root` record carries an item body; `memory_loaded` carries them all by design, which is how a stored credential reaches every new session file (round 26, i26-1: ruled raw so resume replays exactly; the fix is at the source, T50 refuses the write and T51 masks the `memory_read` body, keeping the author line and ending in `1 region was masked in this memory item; a memory item cannot be released.`; `blake3:` lineage digests are left alone). A `memory_write` over an item read masked this session, or carrying a `<redacted:N>` placeholder, is refused and journaled as `decline:masked read`, so a masked read cannot overwrite the real values. Grep the journal for
one of the bodies written above and confirm it appears only in the tool call and result, never in a
telemetry record.

## 4 — `lain consolidate`: the court-clerk pass

Needs a session with **completed subagent lineages**, so manufacture one first:

```
you> spawn a subagent to count the ruby files under lib/ and report the number
you> spawn a subagent to name the three largest files under lib/
you> /quit
```

Then, dry first — and `--dry-run` is not a flag that changes what the method means, it selects a
different method entirely, so treat the two outputs as two reports rather than one report with a
switch:

```bash
lain consolidate <session> --dry-run
```

**Under `--dry-run` no backend is built at all.** No provider, no API key is fetched, and nothing can
quietly reach a model; the report names the provider and model a live pass would use. Verify the negative: unset every provider credential in the environment and
confirm the dry report still runs. A dry run that refuses on a missing key is reaching for a provider
it promised not to.

**Which provider it names is the session's own, since round 18.** The pass resolves the same
`RunProfile` the chat recorded in its session header rather than falling back to a built-in
default, so a session driven against ollama clerks against ollama with no flags typed. A flag you
*do* type still wins, and says so: `recorded with provider ollama; continuing with anthropic (the
current flags win)`. A dry report naming `anthropic` over an ollama session with no flag on the
command line is the finding.

**And the scaffold it would send is masked, fail-closed.** Every rendered turn's text goes
through region detection and masking before it reaches a provider, because nobody is at a surface
to release a region in a headless pass. Plant an `API_KEY=` line in a turn the lineage covers and
confirm the dry report's scaffold shows it masked — `--dry-run` renders the identical scaffold
objects a live pass sends, which is what makes this checkable for free. The digests lain's own
frame wraps the record in (the lineage spawn digest, the spawned-from digest) stay intact: only
the record's bytes are masked, so the clerk can still cite what it read.

**The pass writes its own journal, not into the chat's.** It lands under
`$XDG_STATE_HOME/lain/consolidation/<project-hash>/`, a sibling of `sessions/`, so a clerk pass
never shows up in `lain sessions`. Confirm both: the directory exists after a live pass, and
`lain sessions` is unchanged by it.

It must name the lineages that WOULD be clerked. **Round 17 found it named none, ever** (F98):
`Consolidation` walked `turn` records for a `meta.spawned_from` no chat session writes, so a session
manufactured exactly as above answered `consolidate: no completed subagent lineages found.`, dry and
live, at exit 0 — this document's own "a consolidation pass that spawns nothing still exits 0"
warning, live. Since 2026-09-14 every lineage reader walks the records production writes (the
`:spawn` message, its completion, the `child_turn`s). *Driven 2026-09-14* against round 17's own
manufactured session (two spawns, 14 `child_turn` records):

    consolidate: 2 lineage(s) would each get one court_clerk pass
      - lineage blake3:bfc36418ae6957abdbfc98be448656c03369fc91d257f1837d1c7a933cf18ccb (4 turns)
      - lineage blake3:b583f4b31a7f64b8bbd1747329def42287b3088130c5b106d34b8348ad9fabb9 (10 turns)

**A torn session refuses by name instead of reading as empty.** Halve one `child_turn` line and
re-run: *driven 2026-09-14*, exit 1,
`<file>: line 58 is torn: "{\"ts\":…,\"type\":\"child_turn\",\"dig" does not parse, and whole records follow it`.
A `no completed subagent lineages found` over a session that plainly spawned is F98 back.

Then the live pass, local:

```bash
lain consolidate <session> --provider ollama --model qwen3-coder:30b
```

**Automated by** `spec/e2e/session_passes_spec.rb`, "records the session on a model that is not the default" and "runs #{pass} on the model and num_batch the session header recorded" (run once for consolidate): with no flags typed, a pass without `--dry-run` over a session with a completed lineage exits 0 and sends every model call on the header's model (`lfm2.5:latest`, not the default) and `num_batch`. **Still needs a human:** the dry run and its credential negative, the masked scaffold, the pass's own journal directory, the lineage list and the torn-session refusal, the 3 resolutions, the `writing memories` or `stored nothing` report, the read-back and author checks, and whether what the clerk wrote is any good.

Check the three resolutions `lain consolidate` accepts — an explicit path, a bare filename, and a
filename without its `.ndjson` suffix (not a prefix: `cli/session_file.rb` resolves the missing
suffix only, so a leading fragment of the name finds nothing), and confirm they are **not** `lain chat --resume`'s three, which are a different contract.
A driver who assumes they are the same will file a false defect the first time a selector that
resumes fine fails to consolidate.

**The report now says whether the store actually moved, not just whether lineages were found.**
`consolidate: ran a court_clerk pass over N lineage(s), writing memories` is a pass that stored
something; `consolidate: ran a court_clerk pass over N lineage(s) and stored nothing` is a pass
that clerked every lineage and wrote none — the two used to render identically, both exit 0, which
made "the pass ran" indistinguishable from "the pass persisted anything" from the report alone.
Drive both readings rather than trusting exit 0.

**`lain improve` says the same** (round 20's E-5: it printed the model's last text only, so a pass that
stored nothing read like one that stored notes): its first line ends `stored 2 notes` (or `stored 1 note`)
when it stored, and `stored nothing` when it did not, with the model's text after it. Drive a pass of each
and compare the count against `wc -l` of `improvements.ndjson` before and after; a count that disagrees
with the file is the defect. A write `improvement_write` refuses is not stored, so it is not counted in
`stored N notes` either.

Then the outcome: new memory items, written through the recorder, with a new root. **Read them
back with `memory_read` in a fresh `lain chat` on the same project.** That round trip is the whole
point of the pass, it is the only check that distinguishes "the pass ran" from "the pass persisted
anything", and since round 18 it is an **expectation**: the clerk appends to the same
`Memory::ProjectStore` a chat opens on, so a new chat sees its items immediately.

**The clerk cannot overwrite the human's memory** (round 20's E-1: `lain consolidate` wrote items under the
human's own ids and replaced their bodies, so a fresh chat's `memory_read` returned the clerk's paraphrase,
after the parent had pasted the `<workspace>` manifest into the subagent prompt). Before the pass, have a
chat write `suite` (author chat). Run `lain consolidate` over a lineage whose clerk will name `suite`. Then:

- the clerk's `memory_write` to `suite` returns a refusal saying the item belongs to the human and to write
  its finding under a new id: `memory item "suite" belongs to the human and is not yours to overwrite; write
  your finding under a new id instead`;
- **a fresh chat's `memory_read suite` returns the human's body, unchanged, with `author: chat`**. That is
  the check that catches E-1 returning: the clerk's paraphrase under the human's id;
- the clerk **may** rewrite an id it authored (a second `lain consolidate` refining `lineage-a`), and the chat
  may correct a clerk item, which is then stored with `author: chat` (the human has taken it over).

**The clerk is told the spawn is its author, not a source.** The scaffold names the lineage spawn digest and says the spawn is
recorded as each memory's author for the clerk, and that `sources` takes project file paths only. Drive `lain consolidate` over a
completed lineage with a model that follows the scaffold, and read the stored items: each carries `author: clerk (spawn <digest>)`,
and none was refused for a `sources` entry that is a digest. The earlier failure was a clerk citing the spawn digest as a source
file, refused by the stale-mark rule on every write, so a pass ended `stored nothing` while the model said it had stored notes.
Compare the pass's `stored N notes` first line against the store as above.

**A clerk sees and replaces only what its own spawn wrote** (round 21's E-1 and E-6). Run `lain consolidate`
over 2 lineages, `a` and `b`, after a chat has written `suite`. Then:

- clerk `b`'s `memory_write` to an id clerk `a` wrote is refused, the same as one to `suite`;
- each clerk's `<workspace>` manifest lists only the items its own spawn wrote, never `suite` or the other
  lineage's;
- a clerk's `memory_read suite` answers that there is no such memory, not the human's body. A clerk that
  can read the chat's items again, or replace another lineage's, is E-1 back.

Read the store directly beside the read-back, so a failure says which half broke:

```bash
STORE="${XDG_STATE_HOME:-$HOME/.local/state}/lain/memory"
ls "$STORE"/*/store.ndjson
wc -l "$STORE"/*/store.ndjson          # grows by the clerk's writes, never shrinks
```

Three properties on the fresh chat:

1. **`memory_read` finds the clerk's items**, by id, with no `--resume`.
2. **One `memory_loaded` record, written once, ahead of the first `memory_root`.** It carries the
   store `version` the session opened on and the item bodies, so the session file is
   self-contained about what memory it started from. Two of them, or one that arrives after a
   `memory_root`, is the finding.
3. **`memory_loaded`'s `version` and a turn's `memory_root` are different quantities** and must
   not be conflated: the first is the *store* fold this session read, the second is the live
   index's content address at one turn. A round that expects them to be equal has misread both.

i28-4, HIGH, open (round 28): once any item carries `sources` (every clerk item, and any `memory_write` that passes `sources`), every session opened on that store fails replay with `the memory_loaded record names version "blake3:..." but its items address "blake3:..."; the recorded view has been edited`. `--resume`, `lain consolidate`, `lain improve` and, in the bench, `variance` and `compaction-sweep` all refuse; a session opened before the clerk items still resumes. Expect this after the first live clerk pass below, so drive the resume and clerk-overwrite legs BEFORE it, or in a second store (replay rebuilds items without `sources`, `memory_replay.rb:211-223`).

Round 26: the clerk wrote 13 items from 1 `qa` lineage, mostly whole file contents, and every later chat in the project then wandered into `memory_read`; expect a polluted manifest to change later scenarios in the same project.

**Every item names its author, and lain sets it, not the model** (round 20's E-2: memory rows recorded no
provenance, so the clerk's paraphrase read as the human's word). `memory_read` puts an `author:` line above
the body:

```
you> memory_read id `suite`
```

A body the chat wrote reads `author: chat`; one `lain consolidate` wrote reads `author: clerk (spawn
<spawn digest>)`, citing the lineage spawn it distilled. Then read the rows:

```bash
ruby -rjson -e 'ARGF.each_line{|l| r=JSON.parse(l) rescue next; puts [r["id"], r["author"].inspect].join("\t")}' "$STORE"/*/store.ndjson
```

Chat rows carry `{"kind":"chat"}`; clerk rows `{"kind":"clerk","spawn":"<digest>"}`. **A row from an older
store with only `id`, `description`, `body` and `digest` still loads, with no corruption error, and reads as
authored by the chat.** And the model cannot choose: `memory_write`'s schema has properties `id`,
`description` and `body` only, so an `author` a call supplies never reaches the row (read it back: the
author is the one lain stamped). **Catches E-2 returning:** a row with no author after a chat write, or an `author:` line the model
could set.

Two more, cheap and worth taking:

- **A resumed chat does not inherit what other chats wrote meanwhile.** Write an item from a
  second chat, then `--resume` the first: the resumed one reproduces the roots its own file
  recorded. The item is still durable — a *fresh* chat sees it.
- **A `/rewind` past a `memory_write` drops it from the live view and not from the store.**
  `memory_read` in that session stops finding it; a fresh chat still does. **`/rewind N` counts
  turns, so N must reach past the `tool_use` turn, not just the prompt.** Round 22: `/rewind 7` past
  a `scratch` write answered `no memory with id "scratch"` with the row still in the store, while
  `/rewind 1` moved one turn, landed on the write's `tool_result` and kept the write, which is
  correct. Pick N from the turn count, not from the number of prompts.
- **A memory row that is not valid UTF-8 is skipped by name.** Append a row with a bad byte to the
  store and start a chat: the notice reads `<store path>:<line> (id "<id>") is not valid UTF-8 and was
  skipped`, once per row, and the rest of the store loads. A chat that refuses to start, or that
  loads nothing, is the old shape.

## 5 — `lain improve`, `improvement_write`, `lain improvements`

The dogfood queue, and it is **cross-project** — which is what makes its filters load-bearing rather
than convenience.

```bash
lain improve <session> --dry-run
lain improve <session> --provider ollama --model qwen3-coder:30b
lain improvements
lain improvements --kind knob
lain improvements --kind bug
lain improvements --project <12-hex-char hash>
lain improvements --project .                       # a path, resolved the same way
lain improvements --kind nonsense                   # must refuse, naming the four kinds
```

**Automated by** `spec/e2e/session_passes_spec.rb`, "runs #{pass} on the model and num_batch the session header recorded" (run once for improve): with no flags typed, `lain improve` over a recorded session exits 0 and sends every model call on the header's model and `num_batch`. **Still needs a human:** `--dry-run`, the `stored N notes` count against the file (round 26: a `lain improve` that hits its ceiling exits 1 with `stopped at the ceiling, stored N notes`, 27 notes, matching `wc -l`), every `lain improvements` filter, the cross-project read, the honest-empty path, and whether the notes are any good.

**The launch line.** `spec/lain/cli/improve_notice_spec.rb` pins the count, the once-per-batch rule and the project scope; the end-to-end journey has no automated cover yet. **Needs a human:** with 2 unsettled notes for the project, `lain chat` shows `improve: 2 new suggestions for your lain setup (lain improvements)` once and a second launch shows nothing; `lain up` shows it among its warnings, and the HUD `inbox` count does not move; after `lain improvements accept <id>` a new note brings the line back with a count of 1.

The four kinds are `knob`, `bug`, `missing-feature`, `doc`. **Check the two `--project` spellings
resolve to the same set** — a hash and a path that disagree means one of them is not being resolved
"the same way", and the failure is silent because both produce a plausible listing.

The honest-empty rule applies here as it does to `lain epic queue` (`epic-tier.md` §7): an empty
report must name **the path it read**, so "nothing has been recorded" cannot be confused with "I
read the wrong directory". Point it at an empty state home and check.

**Corrected by round 17: `improvement_write` is not in a chat's toolset.** This section used to
say to drive it from a live session "since it is the only writer"; the only thing that hands a model
`improvement_write` is `lain improve`'s own pass. So the cross-project check rides on that pass: run
`lain improve <session>` live from one project and confirm its notes appear in `lain improvements`
from a **different project directory**. That cross-project visibility is the feature; a note only
visible from the project that wrote it is the defect, and it cannot be seen from inside one project.

**A kind filter that matches nothing must not claim an empty store.** Round 17's
`lain improvements --kind knob` over a store holding only `doc` notes said `no improvements recorded
yet` (F120). *Driven 2026-09-14*: over a store holding three `doc` notes,
`no knob improvements among 3 recorded`; over an empty store, `no improvements recorded yet --
looked for <XDG_STATE_HOME>/lain/improvements.ndjson`; and `--kind nonsense` exits 1 with
`--kind must be one of ["knob", "bug", "missing-feature", "doc"], got "nonsense"`.

## 6 — `qa-lain bench sweep`: the offline retrieval eval

Five arms — manifest, bm25, vector, hybrid, graph — ranked by recall@k with a tokens-on-recall
column. **Zero network by construction**: the vector arm reads committed fixture embeddings, never a
live embedder.

```bash
qa-lain bench sweep
qa-lain bench sweep -k 1
qa-lain bench sweep -k 20
qa-lain bench sweep -k 0        # must refuse
qa-lain bench sweep -k -3       # must refuse
```

Deterministic, so run it twice and `diff`. (Round 17's numbers were identical to round 15's, which is
the determinism claim holding across rounds, not a stale reading.) Then the two refusals that exist because a silent version
of either would lie:

- **`StaleEmbeddings`** — the committed embeddings were recorded under a different model than the
  sweep asks for. A silent stale fixture measures the wrong model's geometry. The refusal must name
  **both** ids. **⚠️ There is no way to provoke it from the CLI.** This line used to say "provoke it
  by asking for a model the fixture was not recorded under"; round 10 found `qa-lain bench sweep` takes
  **no `--model` flag** (`ERROR: "qa-lain bench sweep" was called with arguments ["--model", ...]`), so
  `StaleEmbeddings` is unreachable from any command a driver can type and still rests on specs
  alone. Either that is a feature gap worth filing, or this bullet is asking for something the
  surface cannot do — settle which before spending turns here.
- **a missing corpus or embeddings path** — a packaging mistake, named rather than surfacing as a
  bare `ArgumentError`. The gold corpus ships **with the gem** (`lib/lain/bench/corpus/`) rather
  than under `spec/`, precisely so a sweep in an installed gem still has them; move one aside and
  check the refusal says which file.

**What to read in the report:** recall must be ordered, and the ordering is the finding. If the
manifest arm — the cheapest, a plain description match — ties or beats bm25, vector and hybrid, the
sweep is not discriminating and the ranking is noise. Record the actual numbers each round; a
ranking that changes between rounds with no code change means the eval is not deterministic, which
is the one thing it claims to be.

The tokens-on-recall column is a **second metric's mean riding beside the first metric's
distribution** — recall is the headline, tokens is what that recall cost. An arm that wins on recall
while costing 10× the tokens has not won, and nothing in the ranking says so. Read both columns.

## 7 — What this scenario cannot answer

State it in the findings rather than leaving it implied:

- **Whether memory earns its tokens.** That is `bench sweep`'s question offline and a live sweep's
  question in production, and no live sweep exists. The manifest costs tokens on **every** request;
  nothing here measures that cost against what it buys.
- **Whether recall would help.** See the note at the top — `Context::Recall` is unwired.
- **Cost and latency of the two passes.** Neither `consolidate` nor `improve` reports wall-clock or
  tokens, so "the pass works" and "the pass is affordable" stay unseparated. Time them by hand and
  record the numbers; that is the only way this gap starts closing.
