# Scenario: the epic tier, end to end

**Round 26 is the re-check** for the round 25 fixes stated in the stage-boundary denial check (h25-1), the red step refusals, and the retry's delete question.

**What it exercises:** `lain epic status / show / queue / approve / deny / submit / add / split / merge /
land / finish`, `/implement-epic` and the `lain://status` buffer, `lain worktrees gc`, `Epic::Home`
(both `epics home:` values), `Epic::Stage`'s boundary rule, `Epic::Scribe` as the one write path,
`Approval::Gate::Policies` and all four policies, `Approval::SignoffQueue` as a **fold** rather than
a file, and the `epics` / `gate` / `isolation` / `tests` verbs of `.lain/config.rb` and their refusals.

**The question it answers:** does a four-stage pipeline stay honest when nothing but a journal
remembers where it is — and does the driver that works it to a branch stay honest about which issue
failed and why? Every verdict here is a journaled `gate_decision`, every advance is a
`stage_transition`, and no command holds state between invocations, so two readers of the same
journals must agree by construction and a damaged record must **abort** rather than read as drained.

**Cost:** §0–§9 are deterministic and need no model at all **except §5d** (`adjudicated`), which
spawns a local role. §10 (the driver) runs a real model over real issues and is the expensive part;
drive it against a local model on a two-issue fixture.

**Needs:** a project directory and `git`. A throwaway GitHub repo for §12 (`finish`) only —
everything up to and including local landing pushes nothing. nvim and tmux for §11 only.

**Rounds 13–17 have driven it, round 17 most of the way** (in a fork context: `finish` was a
capability gap, and `--width 2`, Ctrl-C between issues and a stale attach token were not reached).
Round 17's corrections are applied below, and the chunk that discharged its findings changed the
fold, the gate's question, the advance rule, graph edits, the driver and gc — each section says
where. Strings marked *driven 2026-09-14* were read off the built binary at `70c0782f` over a
hand-written two-issue epic; everything else is a claim about the checkout it was written against.

---

## 0 — The subject: an epic the driver writes by hand

**Write it fresh per round, and write it yourself.** The tier reads markdown a human authored; a
model-authored epic makes "the status report named the wrong issue" a finding nobody can repeat.
Four issues is the minimum that exercises the graph (a blocker, a blocked, a discovered-from edge,
and one that is `abandoned` — which is the case §2 turns on). For §10 you want **two** issues that
can actually be implemented by a small model in a fixture project: keep them tiny and independent.

```bash
export QA_PROJ="$QA/epic-subject"; mkdir -p "$QA_PROJ/.lain"; cd "$QA_PROJ"   # .lain too -- round 17
git init -q .; git config user.email qa@example.invalid; git config user.name QA  # §10 commits here
cat > .lain/config.rb <<'RUBY'
epics home: :xdg
RUBY
lain trust --yes                                                                 # config.rb runs only once trusted
```

On a box whose default branch is `master`, run `git branch -m main` before §12b (round 25).

(Round 17's corrections: the `cat >` above failed with no `.lain/` to write into, and §10's red step
failed "Author identity unknown" under the sandbox's redirected `XDG_CONFIG_HOME`, which hides the
operator's git identity — `qa-sandbox.sh` now seeds one, and a subject repository should set its own.)

**The issues live INSIDE `epic.md`, in that document's own markdown grammar — NOT as
`issues/<id>.md` files with status frontmatter.** This paragraph said otherwise until round 13,
which hand-wrote the layout as described, got a silent **zero** issues out of a non-empty `epic.md`,
and then read `Epic::Document.parse_markdown` — `Graph.new(issues: Reader.new(source).issues)`,
parsed from the epic document. Everything above the first heading is **preamble**: it is not part of
the graph or its digest, and since 2026-09-14 it is **kept** when a graph edit rewrites `epic.md`
(§8). An issue is a heading of the shape ``### [ ] `id` Title``, with its criteria in a ```gherkin
fence under it — the shape the driven subject used:

````markdown
Preamble: why this epic exists, in prose.

### [ ] `greet` Greeting.hello returns hello

```gherkin
Scenario: the greeting says hello
  Given the Greeting module
  When hello is called
  Then it returns "hello"
```
```` Write
`epic.md` to that grammar and verify the count in `lain epic status` before building anything on top
of it: a driver following the old wording gets `0/0 done` and `remaining: nothing -- every issue is
done`, which reads like a finished epic rather than an unparsed one.

**`lain epic status` prints the home it resolved**, so run it once with an empty home first and
write into the path it names rather than reconstructing `<state_home>/epics/<project_hash>/` by
hand. That path is a hash; a driver that guesses it writes a second epic nobody reads and then files
"status shows nothing" as a defect.

**Write `Blocks:`, never `Blocked by:`.** `Blocked by:` is derived from the `blocks` edges of the issues
that block an issue, so writing it by hand is refused by name (`Epic::Document::DERIVED_LINKS`); a
driver who follows an older version of this scenario and writes it gets that refusal, which is not a
finding. The writable link fields are `Blocks`, `Related` and `Discovered from`, and each names issues by **backticked id**: `Blocks: `top`` reads, while a bare `Blocks: top` refuses with `line N: Blocks: top names no backticked issue id`.

**Corrected by round 17: part of an issue's status IS in that tree.** `done` and `abandoned` are the
heading marks `[x]` and `[!]` in `epic.md` — §2 and §8 set them by editing the mark. What is
deliberately absent is **runtime** state: `pending -> in_flight` and every gate decision are
journal folds, never a file, so a status or queue file appearing beside `epic.md` is the finding.

## 1 — Where the home is, and the trap in `repo` mode

`epics home:` takes exactly `:xdg` or `:repo` and nothing else.

```bash
# each of these must refuse at load, naming the config path, exit 1, no backtrace
printf 'epics home: "repo "\n'    > .lain/config.rb && lain trust --yes && lain epic status
printf 'epics hoem: :repo\n'      > .lain/config.rb && lain trust --yes && lain epic status
printf 'epics home: [:repo]\n'    > .lain/config.rb && lain trust --yes && lain epic status
printf 'epics :repo\n'            > .lain/config.rb && lain trust --yes && lain epic status
```

Expected shapes: an invalid-home refusal naming the two legal values; a refusal that names the
unknown key `hoem` and lists the known ones; a wrong-typed `home`; and Ruby's own error for
`epics :repo`. **Every one names `.lain/config.rb:LINE` first** — a refusal that names no file sends
an operator hunting through possible config locations. Drop the `lain trust --yes` from one line to
see the other refusal: the untrusted file, naming `lain trust`.

### 1b — the repo-mode trap, which is a real one

`epics home: :repo` resolves under `<root>/.lain/epics/`, and **this repository's own `.gitignore`
holds `/.lain/`** — so the mode chosen specifically so a team can review an epic in a pull request
can produce a tree git will never show them. `Epic::Home` does not detect this (it is a pure path
calculator with no subprocess); `lain epic status` does, beside the line where it prints the home.

```bash
git init -q .; printf '/.lain/\n' > .gitignore
printf 'epics home: :repo\n' > .lain/config.rb
lain trust --yes
lain epic status
```

**Expect a warning naming the ignored path.** Silence here is the defect — and it is the failure
mode that reads as success, because everything else works perfectly right up until the PR is empty.

### 1c: `lain trust`: Ruby that runs only once its bytes are trusted

Round 20 replaced the TOML config file with `.lain/config.rb` and gated **every** top-level `.lain/*.rb`
(`config.rb`, `services.rb`, `summarizers.rb`) on one trust decision, because a cloned repository's Ruby
was already being `instance_eval`ed with no consent. Drive it in the subject repository:

1. **Untrusted refuses before anything runs.** With a `.lain/config.rb` and no mark, `lain chat`, `lain
   epic status` and `lain up -- --epic demo` (chat flags go after `--`; `lain up --epic` alone dies with `Unknown switches`, the wrong reason) each refuse with `<abs>/.lain/config.rb is Ruby this project runs
   on launch, and these bytes have not been trusted. Read it, then run: lain trust <root>` (measured
   2026-09-30), from the project root **and from a subdirectory** of it. Put a `puts "RAN"` (or `File.write`
   a marker) at the top of the file: the marker must **not** appear.
2. **`lain trust` shows and records.** `lain trust` prints each file (control characters escaped) and asks
   `[y/N]`; a `n` or end of input records nothing and exits non-zero, so `lain trust && lain chat` stops.
   `lain trust --yes` records without asking (`trusted: <path>`), and the next launch evaluates the file.
3. **A changed file is a new decision.** Change one byte of `.lain/config.rb` (or add a `.lain/services.rb`,
   or rename one): the next launch refuses as untrusted again.
4. **A worktree of a trusted project is trusted**: a worker checkout with byte-identical `.lain/*.rb` loads
   its files with no second consent (trust is keyed on the digest of the `*.rb` set, not on the root).
5. **A project with no `.lain/*.rb` needs no trust**: `lain chat` starts with no mark, and `lain trust`
   says there is nothing to trust.
6. **The agent cannot grant it.** Ask the model to `write_file .lain/config.rb`: an `awaiting_human` parks
   for a human (`secret-boundary.md` §2), and even an approved write leaves the file untrusted until a human
   runs `lain trust`.

7. **Finding the root reads no config** (there is no `root =` rung any more; `--root` and the nearest `.lain/`
   marker are the two ways). Nest `a/.lain/config.rb` (containing `raise "outer evaluated"`, trusted or not),
   `a/b/.lain/` (empty) and `a/b/c/` (no `.lain/`), and launch from `a/b/c`. The root is `a/b`, the
   launch succeeds, and the outer file is never evaluated: an `outer evaluated` refusal means the walk read a
   config it did not need, and a file that will not parse cannot block resolving the root either.

**Catches the round-20 gap returning:** a launch that evaluates a `.lain/*.rb` no human trusted, or that
starts with a broken `config.rb` and says so only in a notice (H-3, in `shell-terms.md` §2).

## 2 — `status`, and the remaining-work rule

Three refusals and one report:

```bash
lain epic status no-such-epic     # UnknownEpic
lain epic status                  # with TWO epics in the home: Ambiguous, never a guess
chmod 000 "$HOME_DIR" && lain epic status   # UnreadableHome -- not "no epics yet"
```

b28-5, retired with `plans/`: `lain epic show plans/x half` is now refused as an unknown document. Whether a home holding only a stray file still counts as an epic, so Ambiguous can name a half-made directory, is unchecked since.

`Ambiguous` matters more than it looks: picking the alphabetically-first would report on work the
caller never asked about, **in the one command whose entire job is telling the truth about which
work is where**.

Then the rule this section exists for. **Not done is remaining, and `done` is the only thing that
counts as done.** Mark one issue `abandoned` and one `done`, leaving a third blocked by the
abandoned one:

- the abandoned issue **must still appear** in the listing, and must still block what it blocked
  (`Epic::Graph#ready` satisfies a blocker only when it is `done`);
- **every id named in a `blocked by` annotation must be present in the listing above it.** An
  earlier draft treated `abandoned` as finished and produced a report that explained a blockage
  with an id the reader could not find anywhere on the page.

Run `lain epic status` twice and `diff` the two outputs. **It is documented read-only and
deterministic** — same home, same session files, same bytes. A diff is a finding.

### 2a: `show`, which prints a document as written *(2026-10-09 trial fixes)*

The epic home sits under `$XDG_STATE_HOME`, so `research.md` had no reader outside the chat. With the §0 epic in the home:

```bash
lain epic show                      # research.md of the sole epic, byte for byte
lain epic show epic                 # epic.md
lain epic show issues/greet         # one issue file
lain epic show sources/asr-ecosystem # a research source, after epic_write wrote one
lain epic show research demo        # a named epic, when the home holds several
lain epic show notes                # UnknownDocument
```

Diff each output against the file under the home: they must be identical, and the command writes nothing. `notes` is refused with the
names `research, epic, issues/ID or sources/NAME`. A document that has not been written (`issues/nope`, an issue with no file) fails naming the file and the
epic home, not an empty print. With two epics in the home and no slug it is `Ambiguous`, as `status` is (§2), and with an empty home it
refuses `no epics yet in <home> -- there is nothing to name` (unlike `status`, which answers with guidance and exits 0).
*Wrong looks like:* an empty print for a missing document.

### 2b — the mermaid rendering

```bash
lain epic status --mermaid
```

Renders the issue graph as mermaid flowchart source instead of the text report. Two things to check,
because both were bugs once: **node ids are injective** (two issues whose ids sanitize to the same
token must not collide into one node), and labels escape `&`, `<`, `>`, `"` and `#`. **Round 22:
the escape half is unreachable through `lain epic add`**: a label is the issue's id alone, and ids are
`[a-z0-9-]`, so none of those characters can appear in one; check injectivity (`a--b` and `a-b` come out
as distinct nodes) and treat the escape as covered by the unit spec. Paste the
output into any mermaid renderer and confirm it draws; a diagram that fails to parse is a finding
even though the command exited 0.

## 3: `gate` lines, refused at load and for every stage

Both sides of the mapping are closed sets. A typo in a stage name is the dangerous one: silently
dropping `reserch` leaves that stage `interactive`, and an unattended run then wedges on a gate
nobody is there to answer.

```bash
# write .lain/config.rb, run `lain trust --yes`, then `lain epic status`; each exits 1
printf 'epics do
  gate :reserch, :deferred
end
'     # "has no stages", naming the pipeline
printf 'epics do
  gate :research, :defered
end
'     # "names unknown gate policies", the known set
printf 'epics gates: "deferred"
'                       # "must be a table"
```

*Evaluated 2026-09-30*, each prefixed with `<path>:N:` (the file and the line of the verb):

```
`gate` has no stages "reserch"; the pipeline is research -> epic_plan -> issue_plan -> implementation
`gate` names unknown gate policies "defered"; known policies: interactive, hands_off, deferred, adjudicated
`gate` must be a table, got String: "deferred"
```

**Every unknown key is reported in one pass**, not just the first: put two typos in the table form
(`epics gates: {reserch: ..., epic_pln: ...}`) and check both are named (`has no stages "reserch", "epic_pln"`); the block form
reports each bad `gate` line too, one `config.rb:<line>:` message per line joined by newlines; a single bad line still gives the one-line message (h26-10 fixed, T47). **A bare `epics gate: :deferred` is refused too**
(`` `epics` has no keys "gate"; known keys: home, gates, width ``): `gate` is a line inside the `epics`
block, not a keyword.

**Then the property that makes this worth doing at launch at all:** `Policies.for_all` resolves
EVERY stage's policy, not only the stage being submitted. `lain epic submit` builds the
adjudication pair whenever ANY stage is configured `adjudicated`, and builds no provider at all
otherwise. So configure `gate :implementation, :adjudicated` in the `epics` block (then `lain trust --yes`), unset the provider's API key **and leave `LAIN_PROVIDER` unset** (`LAIN_PROVIDER` is the default provider, so a shell exporting `LAIN_PROVIDER=ollama` supplies a provider that needs no key and the check passes while asserting nothing), and submit
**`research`** — an entirely different stage. It must still refuse at wiring, before anything is
journaled, naming the missing key. Then set every stage `interactive` and submit again with the key
still unset, **from a terminal**: that must succeed, because a session with nothing to adjudicate
never constructs a provider. (From a pipe or `< /dev/null` it meets §5a's "stdin is not a terminal"
refusal instead — a different wiring refusal, and not this one.)

A run that submits `research` happily and only discovers the broken `implementation` wiring at 3am
on the overnight gate is the regression. This check is the whole reason `for_all` exists, and it
cannot be seen by submitting the stage you configured.

## 4 — `submit`, and which artifact each stage names

Two stages submit the epic's own documents and need nothing but the home. Two are about one issue,
and `implementation` has **no document in the home at all** — it gates a changeset digest.

```bash
lain epic submit research
lain epic submit epic_plan
lain epic submit issue_plan                          # NeedsIssue
lain epic submit issue_plan --issue export-stream
lain epic submit implementation --issue export-stream            # NeedsDigest
lain epic submit implementation --issue export-stream --digest sha256:...
lain epic submit reserch                             # unknown stage
```

*Driven 2026-09-14*, the last (round 17 corrected the text this section expected):
`name must be one of research -> epic_plan -> issue_plan -> implementation, got "reserch"`, exit 1.

Exact refusals, and each **ends with the command that would work**:

```
the issue_plan stage gates one issue's work, and nothing named the issue -- lain epic submit issue_plan --issue ID
the implementation stage gates a changeset, and no artifact in the epic home addresses one -- lain epic submit implementation --issue ID --digest ADDRESS
```

**Nothing re-hashes a working tree to invent that digest**, and that is deliberate: a second opinion
on the same content is how two records of one thing start disagreeing.

### 4b — an implementation approval is scoped to its issue

**The implementation artifact digest composes the issue id.** Submit the same changeset digest for
two different issues and approve one: the other must still read as unapproved. An approval that
leaked across issues would let one issue's sign-off land another's code, and it is invisible on
screen because both rows show the same changeset.

### 4c: The same stages from a chat: `epic_write`, `epic_submit`, `epic_graph` *(2026-10-08 trial fixes)*

The trial's agent could not reach the epic home or the gate: the skill told it to call `Epic::Home.resolve`
and run `lain epic submit`, neither of which a chat can do, so it read lain's own source instead. A chat now
carries 3 epic tools beside `request_review`, with or without a mounted epic, and the epic skills render the
absolute epic home into their text. `greenfield-epic.md` §7 drives the whole journey from an empty directory;
this section drives each tool against the hand-written epic of §0, with a model behind it.

Start a chat in the §0 project (`--epic demo` mounts it; without the flag one epic in the home mounts by
itself, and with none the tools still exist). Ask for each in turn, and read the tool results and the journal.

1. **`epic_write` writes one artifact and takes no path.** Input: `slug` (required, lowercase letters, digits
   and dashes), `artifact` (`research`, `epic`, `issue` or `plan`), `issue` (required for the last two) and
   `content` (the whole file, replacing what is there). Ask it to write `research` for slug `demo`: the file
   lands at `<epic home>/demo/research.md`, nothing is written inside the project, and a `doc_written` record (`epic_slug`, `kind`, `path`, `byte_digest`) is journaled
   through the epic home. `issue` without an `issue` id, an `artifact` outside the four, and a slug with a
   capital or a slash are refused by name. It asks no tool approval, and it is exempt from `plan`-mode
   write confinement by name, since epic artifacts are planning documents; check that in `/mode plan`.
   A symlinked segment in the home path is refused. **While `request_review` holds the file** (a review
   of `epic.md` open and unread), `epic_write` of `epic` refuses rather than regenerating a human's unread
   edits.
   **The document opens in nvim (2026-10-09 trial fixes).** With the cockpit's nvim pane, the `epic_write` above also opens
   `lain://epic/demo/research.md` read-only in a split below, without taking focus, whether or not an epic is mounted. A second write
   refreshes it in place; with its window closed, a second write refreshes the hidden buffer and opens no window.
   `greenfield-epic.md` §7.13 is the full journey. The transcript also gets 1 stamped line for the round, `wrote demo/research.md`.
2. **`epic_submit` puts a stage in front of its gate, in-process.** Input: `stage` (`research`, `epic_plan` or
   `issue_plan`; `implementation` is not offered, since only the driver holds a changeset address), `slug` and
   `issue` (required for `issue_plan`). With the default `interactive` policy the question arrives at
   `lain://inbox` and the tool waits; answer it. The tool result is the same text `lain epic submit` prints,
   starting `approved blake3:… by policy interactive`; the session file holds a `gate_decision` with
   `policy: interactive` and `answered_by` that is not `unanswered`. The chat's HUD and prompts keep updating while the
   gate waits. If nobody answers within the gate's window the gate is held under the default `approval silence: :hold` (denied under `silence: :deny`), and either way nothing advances (§14b). With
   `gate :research, :hands_off` the result says `by policy hands_off` and no question appears.
   **Wrong looks like:** a result with no policy named, a hang that freezes the HUD, or an answer given in a
   shell that never reaches the model.
   **A review named by its id (epic_review).** Before `epic_plan` or `issue_plan` the skills run `epic_review` (fresh
   read-only reviewers, one per wave for `issue_plan`), each ending with a `MUST-FIX:`, `MINOR:`, `VERDICT:` block. Its
   result ends `review id: review-<12 hex>`, and the skill passes that id as `epic_submit`'s optional `review`. The
   question at `lain://inbox` then shows `Review review-... by epic_review: revise, N must-fix, M minor`, every must-fix
   finding whole on its own indented line, the minor ones only counted, and per document either `reviewed <digest>:
   current` or `reviewed <digest>, gating <digest>: stale` when the file changed after the review. A block that does not
   read (missing, written twice, or out of step with its verdict) shows `unparsed` and the raw verdict lines, never a
   count. Free text, an unknown id, or a review of another stage or epic is refused naming epic_review, and nothing is
   asked. Without `review` the question is unchanged. **Wrong looks like:** a stale review shown as current, a count
   on an unparsed review, a finding read as a reply, or the review changing the stage's gate digest.
   **Stopping.** `epic_review` refuses a round once every id in its scope was last reviewed with only minor findings, listing them as not to be fixed, and refuses a fifth round on an id whose round 4 still held a must-fix, offering to land and file the rest. A human gate verdict on the partition resets both. **Wrong looks like:** a round run over a nits-only review, a fifth round after a must-fix round 4, or a count that survives a human verdict.
3. **An `adjudicated` stage is relayed, not faked.** With `gate :research, :adjudicated`, the tool refuses with
   `the research gate is adjudicated, and a chat cannot build the adjudication spike prompt it needs; ask the
   user to run `lain epic submit research demo` from a shell`. The model relays the sentence and stops.
4. **`epic_graph` edits the graph in-process.** Input: `verb` (`add`, `split` or `merge`), `slug` (required) and
   the verb's own fields: `add` takes `id`, `title`, optional `discovered_from`; `split` takes `id` and `into`;
   `merge` takes `left`, `right`, `as` and optionally `title`. A missing field names itself; an
   unknown verb lists `add, split, merge`. The edit is §8's, so the preamble survives, edges rewrite and
   the id grammar refuses where the issue is built, as an **error result** and with `epic.md` byte-identical.
   The chat's journal gains a `graph_revision` (`operation` is the verb). A refusal while a review holds
   `epic.md` is an error result, not an edit.
5. **The tools are in every chat.** Read the first request's tool list: `epic_graph`, `epic_submit`, `epic_write`
   (the list is alphabetical, so they come before `request_review`) whether or not an epic is mounted. With none mounted, `epic_graph` add/split/merge
   refuses by name. A **new** epic that `epic_write` creates mounts only after a restart; the model says so
   and `/implement-epic` answers `this chat is in no epic` until then (`/epic status` is not a command).
6. **The skills name only what the agent can reach.** `/skill research-epic` (or the first user turn in the
   journal) holds the absolute epic home and names `epic_write` and `epic_submit`; it holds no `Epic::Home`,
   no `Lain::Epic` and no `lain epic submit` as something the agent runs. After a run, count `read_file`
   paths under the lain checkout: it is 0.

## 5 — The four policies

One epic, one stage, re-run under each gate policy (`gate :research, <policy>` in the `epics` block, then `lain trust --yes`). Read the journaled `gate_decision`
after each and check **both** `answered_by` (who decided) and `policy` (how) — they are independent
axes and a surface that collapses them cannot tell a human's approval from a 4B model's. The submit options are
under `lain epic help submit`; `lain help epic submit` prints the command list instead (round 25).

```bash
peek(){ ruby -rjson -e 'ARGF.each_line{|l| r=JSON.parse(l) rescue next;
  puts "#{r["policy"]}\t#{r["answered_by"]}\t#{r["approved"]}\t#{r["stage"]}" if r["type"]=="gate_decision"}' "$JOURNAL"; }
```

### 5a — `interactive` (the default)

A prompt on the command's terminal, ending in the cue `[reply; blank denies]`. `y`, `yes` and `approve` are affirmative, a hold word pauses the work, and **every other reply is a refusal**, which is the fail-closed default. The prompt lists the words (`Reply approve, approved, y, yes to approve, deny, denied, n, no to deny, or hold, wait, stop to pause the work until you speak again; a reason may follow a denial word, and a note a hold word; any other reply is recorded as unrecognised and denies. [reply; blank denies]`), so a gate approval cannot carry a reason: a reply with one is `unrecognised` and denies. This is the epic gate's own grammar, not the chat `[y/N]` of `cockpit-surfaces.md` §5, which holds prose instead of denying on it.

**Corrected by round 17: the answers cannot be piped.** This section used to drive `printf 'y\n' |
lain epic submit research`; an interactive gate refuses a stdin that is not a terminal before it
asks anything, so every piped line tests the refusal below and none tests an answer. **Drive `y`,
`n` and end-of-input in a tmux pane** (type `y`, `n`, and Ctrl-D at the prompt, one submit each),
and read the `gate_decision` after each. **End-of-input is not a human's answer** since 2026-09-14:
it journals `answered_by: unanswered`, where round 17 found `answered_by: human` (fork E3). *(Driven in round
22: `n` gives human and false, Ctrl-D gave `answered_by: eof`, named `unanswered` since 2026-12-02, `yes` gives human and true.)*

Then the refusal, which is what a pipe or `< /dev/null` reaches. It used to print a backtrace, then
the jargon `… but this session is missing asker` (round 17). *Driven 2026-09-14*, both
`lain epic submit research < /dev/null` and `printf 'y\n' | lain epic submit research`, exit 1:

```
epic stage "research" is configured for the "interactive" gate policy, but stdin is not a terminal, so nobody can answer it; add `gate :research, :hands_off` (or :deferred) to the `epics` block of .lain/config.rb to decide it unattended
```

**And an unattended submit of a stage that is NOT interactive proceeds**, even when another stage
still is. Round 17 found `research` as `:hands_off` refused because `implementation` was left
interactive (fork E2). *Driven 2026-09-14*, `gate :research, :hands_off` and nothing
else, `< /dev/null`, exit 0 (the first line gained ` by policy <name>` on 2026-10-08, so a reader of the
verdict, the model above all, sees which policy decided; `hands_off` here):

```
approved blake3:… by policy hands_off
  research for epic demo (42 bytes)
  research completed, epic_plan started
```

### 5b — `hands_off`

Approves without asking. Check the record says so: `policy` is `hands_off` and `answered_by` is
**not** `human`. A `hands_off` decision that journals `answered_by: "human"` makes the whole
experiment record a lie.

### 5c — `deferred`

Parks instead of deciding. Then §7's fold is what sees it.

### 5d — `adjudicated` — the one model call

Spawns a role over the artifact and settles the verdict, parking anything it is unsure about.

```bash
printf 'epics home: :xdg do\n  gate :research, :adjudicated\nend\n' > .lain/config.rb && lain trust --yes
lain epic submit research
```

Expected: a `gate_evidence` record for the spike, and a terminal `gate_decision` with `policy:
"adjudicated"`. **Corrected by round 17: a gate the adjudicator parks is journaled with `policy:
"deferred"` and `answered_by: "gate_adjudicator"`**, and the command says so the way any deferred
submit does — `deferred blake3:… / parked in <epic>/research -- nothing advanced / review it: lain
epic queue <epic>`. Read both fields; a parked adjudication reading `policy: adjudicated` would be
the collapse §5 warns about. **The uncertain branch is what to push on** — an adjudicated gate that never parks
anything is one that has stopped adjudicating. Drive it a second time against a deliberately
ambiguous artifact (a `research.md` holding one sentence and no acceptance criteria) and confirm it
parks rather than approving. The clean control was driven in round 27: a `research.md` with real acceptance criteria settles `approved` with `policy: adjudicated` and `answered_by: gate_adjudicator`, nothing parked.

Under the default `epics home: :xdg` the evidence researcher cannot read the artifact it adjudicates (its read is outside the project and a judge-spawned child cannot ask), so `gate_evidence` read the unparked sentence and the gate parked every time (round 26, h26-4). Fixed (T41): the researcher's tool guard allows a read of the epic's own home for that one decision, and a read of another epic's home is still refused. Re-drive under the default `home: :xdg` and expect an approve over a clean artifact.

**A human's deny is a deny, even over a deferral (round 23 g23-1, fixed).** `lain epic submit` reads the decision it just
made, not the queue: with an earlier submit of the same artifact left parked (`policy: deferred`), a later `n` prints
`denied`, and so does the `epic_submit` tool result a model reads. Before, the queue's old row made the command print
`deferred … parked in demo/research … review it: lain epic queue` after the human's `n`, 2 of 2, while the journal held
`interactive/human/false` and the queue was empty. Drive it: park a deferral (`gate :research, :deferred`, submit), switch to
`interactive`, submit the same artifact, answer `n`. Expect `denied`, with no `review it: lain epic queue` line, and read the
`gate_decision`: `policy: interactive`, `answered_by: human`, `verdict: deny`.

What §9 CAN check is that a second terminal verdict on the same address is refused. Drive `approve`
twice on one digest.

### 5e — `interactive` over a wave of issue plans

One question decides a whole wave of issue plans, and each issue is still journaled as its own
`gate_decision` under its own digest. Use an epic where `a` blocks `b`, `c` and `d`, so wave 2 is
`b, c, d` (`lain epic status` lists the waves), with research and epic_plan approved and an issue file
for each. In a tmux pane, one submit per case:

```bash
lain epic submit issue_plan --wave 2
```

The question names the wave and the count (`wave 2 (3 issues)`), lists each issue on its own line
with its title, blockers and view path, and ends:

```
Reply approve to approve every issue in the wave, deny to deny every one, or deny <id>: <reason> to deny only the issues named, starting each further one with ; <id>: or on a new line; the issues not named are approved. Reply hold, wait, stop to pause the whole wave; any other reply, or an id not in the wave, is recorded as unrecognised and denies every issue. [reply; blank denies]
```

1. **Approve all.** Answer `approve`. Expect 3 `gate_decision` records, `approved: true` for `b`, `c`
   and `d`, each with its own `issue_id` and `artifact_digest`, and all 3 issues `in_flight`.
2. **`deny <id>: reason`.** Answer `deny c: the end time is missing`. Expect `b` and `d` approved and
   `c` denied with that reason; the result names all 3 outcomes and exits 1. `c`'s implementation still
   refuses, naming `c`'s issue_plan gate.
3. **A semicolon in a reason.** Answer `deny c: keep the WAV; add the end time; d: rename it`. Expect `c`
   denied with `keep the WAV; add the end time`, `d` with `rename it`, and `b` approved.
4. **A typo id in a later clause, lower case.** Answer `deny b: too big; cc: rename it`. Expect **every** issue denied, `answered_by:
   unrecognised`, and a reason saying `cc is not in wave 2` that keeps the human's words.
   **Wrong looks like:** `c` approved because the clause meant for it named a typo.
5. **A typo id in a later clause, upper case.** Answer `deny b: x; C: y`, then (fresh epic)
   `deny b: x; c_d: y`. Expect the whole wave denied each time: `C` is not the id `c`,
   and a word with an underscore is not a wave id. A typo id on a new line is covered by `gate_spec`
   only: the pane's prompt reads 1 line, so Enter sends the first line alone.
6. **Hold.** Answer `hold`. Expect 3 decisions with `answered_by: held`, nothing approved or denied, and
   the result `held wave 2 of epic …`, exit 1.
7. **A re-ask after one issue changed.** Approve the wave, then edit `issues/c.md` (or add an edge
   touching `c`), and submit wave 2 again. Expect the question to list **only** `c`; the result says
   `already approved b …` and `already approved d …`, and their approvals stand. Answering `deny b: x`
   to that re-ask denies `c` and says `b is in wave 2 but was not asked this time: its approval stands`.

`lain epic submit issue_plan --wave 1.5` refuses with `there is no wave 1.5`, and `--wave` beside
`--issue` refuses with `name an issue or a wave, not both`.

## 6 — The stage boundary, which is the ruling this tier turns on

**A stage's gates may only open when every EARLIER stage's sign-off partition is drained.** Deferring
is allowed to accumulate *within* a stage — that is what deferring is for — but it may never cross a
boundary, or an epic reaches implementation on a plan nobody signed off.

```bash
printf 'epics do\n  gate :research, :deferred\nend\n' > .lain/config.rb && lain trust --yes
lain epic submit research          # parks
lain epic submit epic_plan         # MUST refuse: StageBlocked
```

*Driven 2026-09-14*, exit 1: `epic "demo" cannot open its epic_plan stage -- research still holds
sign-offs parked (approve or deny them before the boundary opens)`.

Then the half that proves the key is a **pair** and not a global:

```bash
# a SECOND epic in the same home whose research was APPROVED
lain epic submit epic_plan other-epic     # MUST proceed -- partitions are (epic_slug, stage)
```

**Give the second epic an approved research first** (submit `research` for it and approve it). Since round 18
a stage opens only on positive approval evidence, so a second epic whose research is merely *untouched*
refuses `epic_plan` too, and "MUST proceed" over an untouched one is a stale claim, not a defect. The check
that the key is a **pair** is that the first epic's parked research does not block the second epic's
`epic_plan`: the second proceeds while the first still refuses.

A global drain would let one epic's unreviewed research block every other epic's planning, and
concurrent epics are the normal case. **Both halves, or this section tests nothing.**

**Drained is not enough: round 18 added positive approval evidence.** A stage used to open when
the earlier stages held nothing parked, which quietly counted a *denial* as progress — an empty
queue is not an approval. The boundary now asks two questions of every preceding stage: is it
drained, **and** is the newest terminal decision on its `(epic_slug, stage[, issue_id])`
partition an approval? Drive the case the old rule got wrong:

```bash
printf 'epics do\n  gate :research, :interactive\nend\n' > .lain/config.rb && lain trust --yes
lain epic submit research          # then DENY it at the gate (a resubmit with the same bytes answers `already approved`: change research.md first, round 25)
lain epic queue                    # nothing parked -- the stage is drained
lain epic submit epic_plan         # MUST refuse: drained, but never approved
```

The refusal names both conditions, and names the stages under each: still-parked stages and
never-approved stages are listed apart, because the remedies differ (answer them, versus submit
and approve again). Then re-submit `research`, approve it, and confirm `epic_plan` opens.

**A later-stage approval cannot step over an earlier denial** (round 25, h25-1, fixed). With `research` denied, park an
`epic_plan` gate (from another route), then `lain epic approve <the epic_plan digest>`. It exits non-zero with
`epic "<slug>" cannot open its epic_plan stage -- research not approved (a stage opens only once every earlier stage carries an approved sign-off)`
and journals nothing: no stage transition and no decision. The artifact digest composes the stage, so research and epic_plan never share one; the
old clause about one digest parked in 2 partitions is not reachable (round 26). `lain epic approve` that opens the epic_plan over the denial is the finding back. And with no
interactive stdin, `lain epic submit epic_plan` over an unapproved research meets this same boundary and names it, not stdin. Round 26
re-checked all three. After a denial withdraws research's approval, `status` used to say only `stage epic_plan` (h26-6); it now adds `epic_plan is not open: research is not approved` (T43, which also covers a stage never approved).

**And a denied resubmission withdraws a standing approval.** Approve `research`, submit it again,
deny it, and `epic_plan` must close again — approval is the *newest terminal decision* on the
partition, not a flag that latches. An `epic_plan` that stays open there is the serious finding
in this section.

## 7 — `queue`, `approve`, `deny`: draining is journaling

The queue is a **fold**, not a file: an artifact is parked exactly when a `deferred` decision has no
LATER terminal one for the same partition. So `approve`/`deny` append a terminal `gate_decision` and
let the next fold see the partition drained.

```bash
lain epic queue
lain epic approve <digest> --reason 'read it, it is fine'
lain epic queue                                   # the row is gone
lain epic status                                  # and the epic ADVANCED
lain epic deny <unknown-digest>                   # UnknownDigest, and it LISTS what IS parked
```

**An approval from the queue advances the epic** since 2026-09-14. Round 17 found approving
`research` or `epic_plan` here wrote no `stage_transition`, so `lain epic status` stayed at `stage
research` forever and no command could repair it (F112). One rule now decides what an approval
advances, whichever surface approved it, and a standing approval with no transition is repaired by
the next `lain epic submit` of that stage. *Driven 2026-09-14*:

```
$ lain epic queue
1 gate waiting for sign-off, ready-to-review first
research  epic demo  waiting 3s
  question:  <not recoverable from the journal>
  artifact:  blake3:3ad9c6cb…
  evidence:  <none -- no spike ran>
$ lain epic approve blake3:3ad9c6cb… --reason 'read it, it is fine'
signed off blake3:3ad9c6cb…
  demo/research — approved by human after 36s
  research completed, epic_plan started
$ lain epic status
epic `demo` — stage epic_plan — 0/3 done, 0 in flight, 0 gates parked
```

(Three issues because the status was read after §8's `add`; the stage is the assertion.)

**Issue-scoped rows name their issue** (round 17's fork E15 found implementation rows that did not):
two parked `issue_plan` gates listed as `issue_plan  epic demo  issue greet  waiting 3s` and
`issue_plan  epic demo  issue shout  waiting 1s` (driven the same day). And the evidence cell says
`<none -- no spike ran>` when the policy gathered nothing, where round 17 read `<none gathered -- the
spike did not answer>` for a spike that never ran.

**The honest empty is the check nobody thinks to make.** The empty rendering must name the directory
it read **and what it understood there** — lines seen, records kept, lines it could parse nothing
from:

```bash
printf 'not json at all\n' > "$SESSIONS/junk.ndjson"
lain epic queue
```

A count of FILES cannot tell "nothing is parked" from "I understood none of this", and this is the
one screen a human reads specifically to decide that nothing is outstanding.

Finally, check `--reason` reaches the record, and that `answered_by` is `human` and `policy` is
`signoff` for both verbs.

## 8 — Editing the graph: `add`, `split`, `merge`

Restructuring is a command, not a hand edit, and each one is journaled as a `graph_revision`.

```bash
lain epic add late-discovery "Something the work turned up" --discovered-from=export-stream
lain epic split export-stream --into=export-stream-buffer,export-stream-writer
lain epic merge left-id right-id --as=merged-id --title="One issue instead of two"
```

What to check, because the edge rewrite is the whole point:

- **the preamble survives.** Round 17 found `add`, `split` and `merge` deleting everything above
  the first heading (F117). *Driven 2026-09-14*: after `lain epic add late-discovery "Something the
  work turned up" --discovered-from=greet` (`add applied to epic \`demo\`: (none) -> \`late-discovery\``),
  `epic.md` still opened with its preamble line. The graph digest ignores the preamble, so editing
  only the prose never moves a digest;

- after a **split**, every part carries the original's outbound edges, **every part's provenance is
  the split issue** even if it declared its own, and the original is gone from the graph while its
  id survives in `Discovered from:`;
- after a **merge**, the result carries both sides' edge sets minus the self-references the rewrite
  would otherwise create, **and a `Discovered from:` both sides share** — round 17 found merge
  dropping it (fork E7) *(driven in round 22)*;
- after each, `lain epic status` shows a graph with **no dangling `Blocks:` edge**;
- **an id the tier cannot use is refused where the issue is built** (round 20's G-1: `lain epic add`
  accepted `late_discovery` and `a.b`, and the epic was then refused by every other command). Drive
  `lain epic add late_discovery "x"` and `lain epic add a.b "x"`, and `lain epic split greet
  --into=x_y,zz`. **PASS**, each exits 1 with (measured 2026-09-30) `issue "late_discovery": issue id
  "late_discovery" is not a filesystem name: it must match /\A[a-z0-9][a-z0-9-]*\z/ (lowercase letters,
  digits and dashes, opening with a letter or a digit) -- the filesystem grammar`, and `epic.md` is
  **byte-identical** afterwards (`sha256sum` it before and after). **Catches G-1 returning:** the command
  succeeding, or `epic.md` changed by a refused command, or a later `lain epic status` refusing the epic.

Then the trap that fails silently: **abandoning a blocker does not unblock what it blocked.** Mark a
blocker `[!]` and confirm its dependents are still not `ready`. Unblocking is an edge edit.

## 9 — The fold must abort, never read empty

The ergonomic response to a record nobody can read — an empty queue — is maximally fail-open: an
empty queue reads as drained, drained opens the next stage, and the stage opens over work nobody
signed off. **Round 17 found exactly that** (F93): the fold read through `Journal.records`, which
skips an unparseable line, so with the parked `research` line halved `lain epic submit epic_plan`
returned **0** and parked `epic_plan` beside a research gate nobody had decided, while `lain epic
queue` said "nothing parked" with a warning. (This paragraph used to claim the fold raised and
nothing rescued it; it did not.) A parseable but malformed record died with ~30 frames of
`ArgumentError` instead (F114).

**Since 2026-09-14 every sign-off fold is strict by default, and only the queue LISTING is lenient.**
A torn line whose type is unreadable, `gate_decision` or `stage_transition` refuses the fold, naming
the file and the line; a torn line of any other type is counted and skipped.

Park something, then damage its `gate_decision` record — truncate the line mid-object, and
separately make it parse with a bad value:

```bash
lain epic submit epic_plan   # MUST refuse by name, exit 1, no backtrace -- the one that proves it
lain epic status             # refuses too
lain epic queue              # the LISTING warns; it does not claim the queue is complete
```

*Driven 2026-09-14*, the line halved:

```
$ lain epic submit epic_plan        (exit 1; lain epic status the same)
the session journal <sessions>/<file>.ndjson is damaged at line 1 (a torn gate_decision record) -- move the damaged file aside or repair the line; nothing was decided
$ lain epic queue                   (exit 0)
nothing parked for sign-off (folded 1 journal under <sessions>: 1 line, 0 gate records)
WARNING: 1 line could not be parsed as journal records. A parked sign-off could be among them, so this listing is not proven complete.
```

and with `"approved":"maybe"` in place of `false`, `queue`, `submit epic_plan` and `status` each
exit 1 with the one line
`the gate_decision record for "blake3:…" in "demo/research" cannot be read (approved must be true or false, got maybe) -- repair the line or move its session file aside; nothing was decided`.
`lain epic land` and `finish` over a torn implementation `gate_decision` refuse the same way
*(prediction, not yet driven)*. **The listing's rc=0 is correct; a SUBMIT at rc=0 is F93 back.**
(Round 17 withdrew the flipped-digest-byte variant: it fails closed as an unknown partition, not as
a drained one.)

Restore the journal afterwards and confirm both commands come back — a scenario that leaves the
subject broken cannot tell a fix from a corpse next round.

## 10 — The driver: `/implement-epic`

This is the new half, and it has never been driven. It needs the epic's issues **approved**, a
`tests` verb (§13), and a `Subject:` line in each issue's plan.

**Two things round 17 had to learn before §10 worked, both preconditions rather than findings.** The
subject repository needs a git identity the red step can commit under (§0), and the `tests` verb
may live in a **gitignored** `.lain/config.rb` — the conventional place — since 2026-09-14: the
driver reads the layout once from the project root, where round 17's driver read it from each
issue's worktree and blocked every issue for want of a file git never checked out (F115). A
`tests`-missing refusal naming the worktree rather than the project is that defect back.

### 10a — what an issue needs before it can start

Each issue is implemented from its rendered issue view, and its entry in `epic.md` declares the one
source file its generated failing tests mirror:

```
Subject: lib/exporter/stream.rb
Level: unit
```

Drive each refusal — every one names the issue:

- **no `Subject:` line at all** — refused, telling you to add one;
- **two `Subject:` lines** — refused as ambiguous rather than picking the first;
- **a non-canonical subject** (`/abs/path`, `../escape`, `a//b`, `trailing/`) — refused, and this one
  matters because a subject that escaped would write the generated test outside the checkout;
- **a subject under no declared source root** — refused, naming the roots;
- **an unknown `Level:`**, refused, naming the levels `tests` declares.

A subject that does not exist yet is **fine** — a test written before its class is the normal case. Except that a subject that does not exist yet makes `RSpec.describe Subject` raise on load, which the red step used to refuse as `did not load` (round 26, h26-3; driven in round 27). Ruled and fixed (T40): a run whose only errors are `uninitialized constant <Subject>` counts as red while the subject file is absent; any other load error is still refused. Check both, and that a subject file that exists but fails to load is still refused.

### 10b — startable means `in_flight`

**Approving the issue's plan is the one writer of the `pending -> in_flight` transition.** So:

- an issue whose plan is still `pending` is **reported and skipped**, never started;
- the run does not stall on it, and does not report it as failed.

Confirm both by leaving one of the two issues unapproved and driving the run.

### 10c — the run

```bash
lain chat --epic <slug> --windows
```

then at the `you>` prompt:

```
/implement-epic
/implement-epic --width 1
```

`--width` is the only flag it takes. **Its default depends on the endpoint**: 2 for a remote one, 1 on
a local one (`EpicDriver::Factory::LOCAL_WIDTH`, taken from the admission default), so a run against
ollama on loopback is sequential, and "it defaults to 2" is false there (round 22). Check that `--width 0`, `--width -1` and
`--width two` are each refused by name, and that an unknown flag is refused rather than read as an
argument.

What to watch for:

- **each issue runs in its own worktree**, cut from `epic/<slug>` and switched onto a lain-owned
  branch `lain/issue/<slug>/<id>`. A worker's `write_file` or `edit_file`, its `bash` cwd, a `cd`, a redirect
  and a path a known writer (`tee`, `cp`, `mv`, `sed -i`) writes are refused when they land outside its
  worktree, naming the worktree, before any approval is asked. Drive it: have a worker `write_file` an
  absolute path in the human's checkout and run `cd <checkout> && ls`; both are refused, even under `bypass`,
  and the file does not exist. The ENV-1 probe can be driven through the issue's plan text (round 25): write the
  `cd <checkout> && ls` step into the plan the worker is given, since this model never types it unprompted. Round 26 wrote that step into the plan and the model never typed it, the 2nd round undriven. A script or build tool the rules do not know, and a command whose paths cannot be
  named (an expansion such as `$D`), are left to the approval ladder, so this is a guard on named writes and not
  a sandbox. Nothing reaches `epic/<slug>` before that issue's implementation gate;
- **each worker is told its own place.** The first request of an issue's orchestrator, test engineer and dev
  worker ends its role instructions with `Working directory: <that issue's worktree>`, not the human's checkout;
- **an issue orchestrator reads its own epic's home without parking.** Under `epics_home :xdg`, its
  `read_file` of `epic.md` or `issues/<id>.md` in its epic home returns the file and nothing parks. The same read of a
  different epic's home still parks as `outside_project`, and a write there is still refused;
- **the red step commits with `--no-verify`**, because the commit is red by design and a target
  project's own pre-commit hook would refuse exactly the state the step exists to record. Confirm
  the failing-test commit exists and that the tests in it actually fail;
- **generated tests that already pass are refused** — if the red step reports examples ran and none
  failed, nothing is committed, because tests that pass before any work check nothing;
- **tests that never load are not red** (round 25, fixed): a generated test file that raises on load (a syntax or constant error, so the
  run has errors and no failed example) is refused with `<target> did not load: <first errors>; a run that errors before any example fails is
  not red, and nothing was committed`. **A red step that wrote anything but tests is refused** the same way: `the test_engineer child also
  wrote <paths>, and the red step may write only the tests, so nothing was committed`. A run with 1 failed example and no stray file is still
  accepted. Round 26 re-checks all three. Under Bundler 4 the rspec preset's own `Gemfile.lock` is no longer a stray write (h26-2 fixed, T39); a lockfile of another preset, or any other file, still is;
- **an actor that committed nothing opens no gate.** Round 17 found the implementation gate opening
  over the red commit alone (F111). The issue is now reported as `its actor settled having committed
  no work beyond its failing tests at <sha>, so there was no implementation to submit`, and no
  implementation gate opens *(driven in round 22: shout's red step, no gate opened)*;
- **a per-issue refusal stops that issue, never the run.** Break one issue deliberately (an
  unsatisfiable criterion) and confirm the other still lands;
- **Ctrl-C stops between issues**, not mid-merge. Work still in flight is reported as unsettled.

### 10d — the gate during an unattended run

**The tip's tests run before the implementation gate (round 23 g23-3, journal half fixed).** Once an issue is retired and its
sha anchored, and before the gate is asked, the driver checks that sha out detached in a throwaway worktree (under
`<worktree root>/tips`), runs the project's whole suite there with the declared `tests` preset, and journals one `tests_ran`
record: `issue_id`, `sha`, `ran`, and counts `passed`, `failed`, `errors` (never names), or `ran: false` with a `why`. Drive
it on `greet`'s red tip: the record reads `ran: true` with `errors` or `failed` above 0, where round 23's `NameError` outside
examples was invisible to the gate. Check:

```bash
ruby -rjson -e 'ARGF.each_line{|l| r=JSON.parse(l) rescue next;
  puts r.values_at("issue_id","sha","ran","passed","failed","errors","why").inspect if r["type"]=="tests_ran"}' "$JOURNAL"
```

- A load error (a `NameError` or `SyntaxError` while loading a spec file) counts once in `errors`, not twice.
- A project with no `tests` preset, a harness that times out or cannot parse its result, and a failed checkout are each
  journaled `ran: false` with the reason; the gate is still asked. A suite that could not run never withholds the question.
- A `/stop` while the suite runs stops the run as it would a model call, journals no `tests_ran` and asks no gate.
- The worktree is gone afterwards on every path (`git worktree list` shows no `tip-*` entry), and a human's other
  worktrees are untouched (the cleanup never prunes).
- The tests run on the sha the gate names, which is the post-retirement tip, not the actor's pre-rebase tree.
- The human still decides: a red tip does not refuse the gate.
- **The gate question carries the result (round 23 g23-3, fixed).** The implementation gate's fact line names the issue, the
  sha and `tests: 3 passed, 1 error` (failed and errors appear only above 0, `1 error` singular), `tests: 4 passed`, or
  `tests: not run (<why>)`, where a submission that recorded no run at all reads `tests: not run (no test run was recorded for this
  submission)` (round 25, fixed) and a one-issue graph reads `1 issue`, not `1 issues`. The evidence is not part of the gate's address, so re-asking over the same commit is the same
  gate. Read the question in `lain://inbox` or the plain `human>` prompt on the red `greet` tip: it says the tests errored
  before you answer. A `/stop` during the suite reports its own reason, `the run stopped while the suite was testing this
  issue's commit, so it was left ungated and unlanded`, not an ordinary stop.

**An unattended chat refuses an interactive gate at once.** `lain chat --non-interactive --prompt "/implement-epic greet"` with
no `gate :research` line (so research stays `interactive`), run in a pane: when the driver reaches the gate, the gate settles
within about 1 second as a refusal whose reason names the fix, `to decide research unattended, add \`gate :research, :hands_off\`
(or :deferred) to the \`epics\` block of .lain/config.rb`, and the journal's `gate_decision` is credited to surface
`unattended`. No notice goes to a desk or phone, and no wait sits out a 300 s timeout. **Positive control:** the same epic run
attended (no `--non-interactive`) parks the same gate and waits. A spawned child with no mailbox keeps its own, different
refusal (`no human mailbox is reachable from this agent ...`), which names no gate line, since a child has no stage to decide.
**Wrong looks like:** a refusal that waits out the timeout, or one that omits the config line.

At most **one** gate may be outstanding at a time, and a gate that is denied or times out must
**withdraw its question**. Drive a denial and then confirm the next issue's gate still opens: a
withdrawn question that was left outstanding killed the following gate, and it is invisible until
the second issue.

**The gate's question arrives as an inbox question in the chat** (round 17's correction): in a
cockpit that is the one-line `? … -- answer in lain://inbox, or /inbox` arrival and the `command>`
reader (`cockpit-surfaces.md` §5b); in a `--no-nvim` chat, `human>`. **And a settled gate retires its
question from EVERY reader** since 2026-09-14. Round 17's timed-out implementation gate (`answered_by:
timeout`) left `lain://inbox` listing the question, `inbox_count` at 1, `:LainReply` answering
"stale", `/inbox` saying none pending while `/status` said 1, and `fleet 1` long after the run said
`0 landed` (F100). Drive one timeout (the window is 300 s) and one answer, and after each confirm
`lain://inbox` is empty, the status feed's `inbox_count` is 0, and `/inbox` and `/status` agree.
*(The deny leg was driven in round 22: `deny` through `:LainReply` journaled human, interactive, false, and
`lain://inbox`, `inbox_count` and the HUD all read empty. The timeout leg is still not driven.)* An answer
given in nvim is journaled as the human's words, not as a denial.

### 10e — retries

The attempt is derived from the anchors already in the repository. Stop a run mid-issue, then drive
`/implement-epic` again: the issue must **launch a new attempt** rather than being refused because
the first attempt's anchor still stands.

**Round 17 found the retry WEDGED, and not on the anchor** (F99): the failed issue's lease was retained
dirty for 7 days and still had `lain/issue/<slug>/<id>` checked out, so the retry died with `… could
not be checked out … already used by worktree at …/retained/…`, `lain worktrees gc` kept it, and only
`git worktree remove -f -f` got past. Since 2026-09-14 a retained checkout anchors its HEAD and
**detaches**, keeping its files and letting go of the branch. Drive a per-issue refusal, then the
retry: it must launch, and `git -C <retained path> status` must still show the uncommitted work.
*(Driven in round 22: the retained checkout had a detached HEAD, kept its uncommitted `spec/`, and no
worktree held the branch.)*

**A retry's delete question offers only the branches that have not landed** (round 25, fixed): of a prior run's `lain/issue/<slug>/*`
branches, one already an ancestor of `epic/<slug>` is not listed, so the question never offers to delete landed work. A retry whose epic branch moved used to reuse the stale issue branch (h26-7, reproduced in round 27: `epic/demo` went from `c26e4ee` to `fdabdbe`, and `IssueActor#cut` passed `from` to `WorkingBranch.owned`, which reuses an owned branch and ignored it, so the red and gated commits sat on the old base with no delete question). Fixed: a reused branch whose tip is an ancestor of the epic tip is fast-forwarded to it, and its owned marker moves in the same step. Drive it: land or move `epic/<slug>`, retry the issue, and check `git rev-parse lain/issue/<slug>/<id>` equals the epic tip. A branch holding a commit the epic lacks, or one a live worktree has checked out, is reused where it stands.

**A retry is a new running row, not an invisible one** (round 20's G-4: `lain://status` and `state.json`
froze during `/implement-epic` because a failed attempt wrote no anchor, so the retry was handed attempt 1
again and its `:spawn` digest repeated, which `Fleet` ignores as one it has seen). Fail an issue's first
attempt before it writes an anchor (a per-issue refusal, or Ctrl-C), then retry it. **PASS:** the retry's
`:spawn` digest **differs** from the first attempt's (`grep '"kind":"spawn"'` the two records), and
`lain://status` and `.lain/state.json` list the retry as **running**. The lane and the worktree key are the
first attempt's, unchanged. **A retried RED step gets a fresh lane too** (round 22's G-n3: the red step
runs in the run's own lane with no lifecycle, so its retry journaled a byte-identical `test_engineer`
`:spawn`, and `lain://status` listed the live retry as `failed`): fail an issue's red step at the
ceiling, retry it, and the retry's `test_engineer` `:spawn` digest differs from the first one's and is listed
as running. **Catches G-4 returning:** the status feed stuck on the first attempt's
`failed` row while the run visibly works.

## 11 — The `lain://status` buffer

Needs the nvim cockpit. The attach token is a **digest of the injected runtime**, not a number: an
editor still holding a runtime some other lain injected is refused ONCE, with the stale marker
cleared, so running lain again attaches. A fresh editor never sees it.

```bash
lain up --nvim        # then, in the chat pane, lain chat --epic <slug>
```

In nvim, open `lain://status`. Expect: the epic slug, a progress summary, one line per issue with
its mark and state (a pending issue reads `pending, ready` or `pending, blocked by ...`), a
```mermaid fence holding the graph, and a `## fleet` section listing what is running.

Three checks:

- **without `--epic`** it says no epic is mounted rather than drawing an empty graph;
- it **re-reads from disk** when a turn completes, so a transition written by a *different* `lain`
  process shows up after the next turn — drive `lain epic approve` in another terminal and confirm
  the buffer catches up (h28-5, open: a whole `/implement-epic` run from the chat, and a `lain epic land` from a shell during it, left the buffer reading `in_flight` and `1 gate parked` until the next ordinary chat turn; a slash-command run does not count as a completed turn);
- a **fold failure is drawn into the buffer, not raised**: a raise here would kill the drain thread
  and freeze every other buffer. Corrupt a session file and confirm the buffer says so while the
  rest of the cockpit keeps working.

## 12 — Landing, and then finishing

**Landing is local and pushes nothing.** This is the part the old version of this scenario could not
drive.

```bash
lain epic land                       # NeedsArguments, ending in the command that works
lain epic land export-stream         # lands one approved issue onto epic/<slug>
lain epic land --resume export-stream
```

h28-7, open: after the last issue lands and `lain epic finish <slug> --local` merges, `lain epic status <slug>` still reads `stage issue_plan -- N/N done`; no surface says the epic reached implementation or finished.

**Round 23 g23-6, fixed: `land` names which thing is missing.** With no anchored worker commit for the issue it says `no
worker commit is anchored for issue X of epic <slug>, so nothing landed -- re-run the issue through the epic driver, which
anchors the work it hands back`; it no longer suggests `epic submit ... --digest`, which cannot create an anchor. With a
commit anchored but no approved implementation gate it says `no anchored commit carries an approved implementation gate for
issue X, so nothing landed --` followed by `lain epic submit implementation <slug> --issue X --digest <sha>` for each anchored
sha. Drive both: a hand-committed fix with no driver run gets the first; an anchored issue whose gate was denied gets the
second. And `epic submit implementation --digest` with a value that is not a commit in the repository (a wrong sha, a
word) is refused: `the implementation digest <x> is not a commit in <root>`. h28-2, open: an abbreviated sha (`8b6b677`, which `git cat-file -t` calls a commit) is refused the same way, because the check wants 40 to 64 hex characters; the refusal should say a full sha. Nothing checks at submit time that a commit by that sha exists beyond that shape, so `epic land` is where a bad one shows.

An issue whose actor committed nothing but its failing tests named its red anchor in `land`'s refusal as the sha to approve; round 26 followed the hint and landed failing tests on `main` (h26-1). Fixed (T36, T37, T38): a red-only commit is not offered for approval, approving one is refused (`only the failing-test commit is anchored for issue X; re-run the issue through the epic driver to anchor its implementation -- nothing landed`), and `lain epic submit implementation` of one is refused before a gate opens (`that commit holds only <id>'s failing tests; re-run the issue`). Drive all three. An epic with an abandoned issue cannot finish, and the remedy no longer names `land`: it says `mark it done or remove it from epic.md, never land it` (h26-5 fixed, T42; a mixed epic gets both remedies).

**`land` offers only the newest attempt's commits, and never a denied one** (round 27, h27-4, fixed). When attempt 1's commit was denied and attempt 2 anchored only its red commit, `lain epic land <issue> <epic>` used to say to approve attempt 1's denied sha; it now says to re-run the issue and names no sha. A digest approved and then denied does not count as approved. Drive it: deny attempt 1's gate, retry to a red-only anchor, run `land`, and read that no sha is named.

h28-3, open (the same filter, worse in effect): with `gate :implementation, :deferred` and the issue's gate PARKED (`lain epic queue` lists it), `lain epic land <issue> <epic>` says `no worker commit is anchored for issue X ... re-run the issue through the epic driver` and exits 1, while `refs/lain/worker/issue.<epic>.<issue>.1-<hash>` holds the commit and `lain worktrees gc` keeps it as anchored. A deferred park journaled a denial then, so `land` read it as denied; it now journals `verdict: deferred` and reads as parked. Expected: name the sha, or better `lain epic approve <digest>`. Control: after `lain epic approve <digest>` the same `land` lands the commit. Following the printed remedy re-runs the issue and supersedes the commit nobody had read yet. h28-4, open: `lain epic queue` for that parked gate reads `question: <not recoverable from the journal>` and `evidence: <none -- no spike ran>`, so a human approving from the queue never sees that `tests_ran` for the sha reports `1 error`.

`lain epic land` takes an **issue id, never a commit**. The SHA argument is gone: the commit it
lands is the one anchored when the implementation gate approved it — found, not named. So confirm
there is no way to type a commit at it, and that an issue whose implementation was never approved
refuses **before any forge intent is journaled**.

**`epic land` ends with a verification line.** After the per-issue lines it prints either
`verification skipped: <why>` (no `verify` argv in the `isolation` verb) or
`verification <outcome> on <tip>`. It lands through the merge coordinator's candidate desk, so it
shares the verify worktree and the branch's drain lock with `lain land`; drive it against a queued
entry in `merge-coordinator.md` §5 rather than here.

Two more:

- **an unapproved plan refuses**, even when the implementation is approved — an implementation parked
  before its plan was edited can still be approved from the queue, so landing re-checks the plan;
- **`nothing_to_do`** counts as landed only when this issue's own merge is already journaled.

Then the one command that needs a forge, against a **throwaway** GitHub repo:

```bash
lain epic finish
```

Takes an epic whose every issue is done to `main` as one pull request, then deletes its remote
branch. Check that a re-run over an already-`MERGED` PR reads as done rather than opening a second,
and that moving the `epic/<slug>` tip and finishing again is treated as a **new** finish. `lain epic finish` with no remote used to print `inconsistent_journal ... gh auth login` and exit 0, and `submit` exited 0 on `denied`. Now (h26-8 fixed, T45) a remote finish with no remote refuses before anything is journaled with `this repository has no remote; finish it with lain epic finish <slug> --local`, exit 1; `submit` exits 1 on a denial or a closed window and still 0 on `approved`, `deferred` and a standing decision, and a finish that stopped exits 1.

### 12b: `lain epic finish --local`, for a repository with no remote *(2026-10-08 trial fixes)*

The trial's project had no remote and no forge, so the only finish, a pull request, was unreachable.
`--local` merges `epic/<slug>` into `main` in this repository and pushes nothing. It needs no GitHub repo, so
drive it on the throwaway project of §0 once every issue has landed (the §12 `land` loop). `done` comes from the
journal, so the merge needs every issue really landed: a hand-edited `[x]` does not override a journaled
`in_flight` (round 25). On a box whose default branch is `master`, run `git branch -m main` first:

```bash
git remote -v                         # prints nothing: there is no remote
lain epic finish --local              # or: lain epic finish demo --local
git log --oneline --merges -1; git status --short; git branch --list 'epic/*'
```

1. **The merge is one commit on `main`, and the output says nothing was pushed.** Expected, in this order:
   `finished demo at <sha>`, `  branch epic/demo`, `  merged into main at <sha>; nothing was pushed`. `git log
   --merges -1` shows the merge; `main` holds the files of every landed issue; the working tree is clean. The
   merge is computed in the object store and `main` is then fast-forwarded, so a conflict is found
   without touching anyone's checkout. The local `epic/demo` branch stays for `lain worktrees gc`.
2. **The journal records a `local_merge`, not a pull request.** A `forge_intent` with `action: local_merge`
   (`head: epic/demo`, `base: main`, `sha`) and its `forge_outcome`, and no `pr_create`, `pr_merge`,
   `promote` or `branch_delete`. A plain `lain epic finish` afterwards must not read the local merge as its
   own remote merge.
3. **A re-run changes nothing.** Run it again: `main` already holds the epic tip, so the answer is an
   observed success and no second merge commit appears (`git rev-list --count main` unchanged).
4. **Refusals, each before anything merges.** An issue not yet landed: `epic demo is not finished: <id> is
   <status> -- every issue lands on epic/demo first (`lain epic land ISSUE_ID demo`), and nothing merged into
   main`. No `epic/<slug>` branch: `there is no epic/demo branch in <root> -- nothing merged into main`.
   `main` not checked out: `main must be checked out in <root> to finish locally, and <branch or "a detached
   HEAD"> is -- nothing merged`. Uncommitted changes to tracked files: `<root> has uncommitted changes (<paths>)
   -- commit or stash them; nothing merged`. Untracked files standing where the merge writes also refuse.
5. **A conflict stops with `main` unmoved.** Change the same line of a file on `main` and on `epic/demo`, then
   finish: the output reads `stopped demo ...`, names `conflicted` and the paths, and says `main did not move`;
   `git rev-parse main` is the same before and after. Resolve, then re-run `lain epic finish <slug> --local` (the rerun remedy names the slug, T46).
6. **Without `--local`, a repository with no remote cannot finish.** `lain epic finish` runs the remote path and
   fails at the push; record the text, which this section has not seen.
   *Wrong looks like:* a pull request attempt from `--local`, a second merge commit on a re-run, or `main`
   moving on a refusal.

**Known gap, and not a finding:** a merge whose handback record never reached the journal refuses
both `land` and `--resume` — **with the same refusal** (round 17) — and there is no command to adopt
it. If you hit it, record it; it is a recorded follow-up.

**Each epic lands in a checkout of its own** since round 18: `<worktree root>/landings/<slug>`,
one per epic, where there used to be a single shared `landing/` directory that made two epics
landing at once impossible. Confirm the path shape, and drive the case the old shape refused:

```bash
# `lain worktrees gc` has no --dry-run switch (it answers `Unknown switches "--dry-run"`), and a real run reaps; read the path off the run's own output
find "${XDG_STATE_HOME:-$HOME/.local/state}/lain/worktrees" -maxdepth 3 -path '*/landings/*' -print
```

Two epics driven concurrently must show two directories under `landings/`, and neither run may
refuse because the other holds one. A single `landing/` directory is the stale shape.

**The landing checkout is locked while a run holds it** since 2026-09-14 (round 17's F116 found gc
reaping a fresh, unlocked landing worktree as "landed on main" while an `--epic` cockpit was live).
A landing that finds its checkout held by something else refuses rather than merging in it, naming
the holder — `lain's landing checkout at <path> is leased by live process <pid> on <host>, so this
run will not merge in it -- stop whatever holds it, or `git worktree unlock` it …` *(driven in round
22 through `lain epic land`)*; the run's end releases the lock, Ctrl-C included.

## 13 — Test layout, and worktree GC

### 13a: `tests` is opt-in

**The whole file is evaluated once, so every reader refuses the same file. This replaces round 17's
"chat WARNS where epic REFUSES" asymmetry, and round 20's finding that `lain epic status` and `lain
worktrees gc` never loaded the `tests` verb.** A `tests` or `isolation` typo now refuses `lain chat`,
`lain epic status`, `lain worktrees gc` and `lain up -- --epic demo` alike, at `<path>:N`, before a session file
is written. Drive one bad line through all four and read the same message from each; a launch that starts
with the typo in silence is the defect (H-3's shape, in another verb). Evaluated 2026-09-30 on a real
binary with `tests preset: :nose`: `lain epic status` and `lain worktrees gc` both exit 1 with
`<path>:1: `tests` preset: "nose" is not one of cargo, minitest, pytest, rspec`.

**With no `tests` verb, nothing is refused.** Confirm that first, because it is the default every
target project starts in: drive a write to a badly-placed test file and check it goes through, with
one `test_layout_absent` record journaled to say the guard ran with nothing to enforce.

Then declare a layout (`lain trust --yes` after writing it) and re-drive:

```ruby
# .lain/config.rb
tests preset: :rspec
```

- a child's write to a **split sibling** of the mirrored path is refused, and the refusal **names the
  right path**;
- a test-named file **outside every level root** is refused as stray;
- a file whose level is wrong for the root it sits in is refused;
- **a refusal never names a path the guard itself would refuse** — that would send the author to a
  second refusal;
- `:no_source` (a test written before its class) is **let through at write time** with a journal
  note, and **refused at land time**. Drive both halves;
- an `edit_file` that changes a test's subject passes at write time and is caught at land time.

Also drive the refusals (each `<path>:N:` first): an unknown key (`tests preset: :rspec, bogus: 1` →
`` `tests` has no keys "bogus"; known keys: preset, source_roots, level_roots, exempt, default_level ``),
a `tests` verb with no `preset` (`` `tests` names no preset; set preset to one of cargo, minitest, pytest, rspec ``),
and a preset that is not one of them (`preset: :nose`).

### 13b — `lain worktrees gc`

```bash
lain worktrees gc
```

- after merging an epic to `main`, gc **reaps the anchors** and deletes the merged `epic/<slug>`;
- a **dirty** checkout is kept, not removed;
- a lease whose owning process is still alive is kept;
- a lock whose reason gc cannot read means **keep**;
- a stray claim file keeps the tree;
- a second concurrent `gc` does nothing and says so.

- **a checkout still at the commit lain cut it at is not "landed"** (since 2026-09-14): gc keeps it
  as `nothing has landed since it was cut; retained until <date>`, where round 17 reaped a fresh
  landing checkout as landed on `main` *(driven in round 22)*;
- **a live run's landing checkout is kept as held**, by its lock.

Then the launch-gated run: remove the stamp under `$XDG_STATE_HOME/lain/gc/` and start **`lain chat`**
— round 17's correction: it is the chat that schedules gc, not any `lain` command — it must spawn
exactly **one** detached gc run and renew the stamp. Start two chats in quick succession with a
stale stamp and confirm only one run starts (round 17 saw the loser print `another lain worktrees gc
is running for <project>; this run did nothing`).

### 13c: `isolation`

Drive the refusals, each naming the key and what would have been legal: `isolation retain_days: 0`
(`` `isolation` retain_days: 0 is not a whole number of days, at least 1 ``), `rebase_retries: -1`
(`... is not a whole number of retries, at least 0`), `diff_algorithm: :foo` (`... is not one of
histogram, patience, minimal, myers`), `conflict_style: :zdiff`, and an unknown key (`` has no keys
"bogus"; known keys: retain_days, rebase_retries, diff_algorithm, conflict_style, verifier, verify, verify_timeout, verify_keep, batch_cap, rebuild_cap, check, lint, lint_files, check_retries ``). Every reader
refuses the same file (§13a), so drive them through `lain epic` or `lain worktrees gc` and `lain chat`
and read the same line. Then set `rebase_retries: 0` and confirm worker self-sync is genuinely off.

## 14: Round 3 changes: a stopped run, a held gate, a revoking deny, a fresh research gate

**Status:** written 2026-11-04 from the code at HEAD (`5d769e5f`: `cli/command/stop.rb`, `cli/epic_driver/factory.rb`,
`cli/epic_submit.rb`, `epic/gate.rb`, `epic/signoff.rb`, `epic/stage.rb`, `epic/gate/policy.rb`).
Nothing here has been driven; every "Expect" is a prediction read off the code.

**14a: `/stop` ends an epic run.** Start `/implement-epic` over a two-issue epic on a local model and type `/stop` while an issue
runs. Expect one `stopped epic issue <id>` line per issue it ended, no further issue launched, and the chat still at `you>`
(`/stop` keeps the session). The issue is unsettled and ungated: the run's report says its work is kept on its ref at an
anchored sha, its checkout is released, and the next run starts a fresh attempt instead of resuming it. An issue stopped after
its gate was asked reads as abandoned and nothing lands. `/stop` with no run and no fleet answers `no ask is running -- ...`;
with the run in flight but no issue yet launched it prints `stopped the epic run`. A stop that lands while the issue's plan is still being read (the first
model wait of the launch) ends it too: the issue does not run on with no task to stop. After the stop, `lain epic status` counts the
issue as `stopped (no run holds them)` and lists it under ready, so nothing leaves it reading as in flight forever (§15a).
**Wrong looks like:** an issue that keeps running after a `/stop` typed during its plan read, an issue left
`in flight` with no run in `lain epic status`, a landed commit from a stopped issue, a second `/stop` that stops something more.

**14b: a gate nobody answers is held, not denied.** With `gate :research, :interactive` and no `approval silence:` line, set
`approval timeout: 30`, run `lain trust --yes`, submit `research` and let the window close. Expect the submit to exit 1 with
`unanswered blake3:…` and `nobody answered the research gate for epic <slug> within 30 seconds -- held for the human, nothing
advanced`, a `gate_decision` that is a hold, and the partition still `lain epic queue`-listed. The model's tool result tells it to
tell the user and to call `epic_submit` again only when asked. Then add `silence: :deny` to the `approval` line: the same lapse
ends `nothing advanced` with no `held`, the decision is a deny, and the result says how to reopen the gate. **Wrong looks like:** a
held gate that unblocks the next stage, or a denied one the queue still lists. A hold settles nothing, so `lain epic status`
must not advance either way.

**14c: a deny revokes.** Approve `research`, then `lain epic deny` a later digest of the same partition (park a second draft
with `gate :research, :deferred`, change `research.md`, submit again, then deny it). Expect the partition to stand denied
everywhere at once: `lain epic status`, `lain epic queue`, the stage boundary on `epic_plan`, `lain epic land`, and the
planning view all agree. A deny of a draft parked BEFORE the approved one does not withdraw the approval (clearing an old
queue item must not stall the epic). **Wrong looks like:** one reader still showing the approval.

**14d: edited research closes the plan stage again.** Approve `research`, then edit `research.md` and run `lain epic submit
epic_plan`. Expect a refusal reading `epic "<slug>" cannot open its epic_plan stage -- research changed since its approval;
resubmit research`, and the same sentence from `lain epic approve` of an epic_plan digest and from the `epic_submit` tool.
Delete `research.md` instead and expect `research's file is missing; restore it, then resubmit research`. Resubmit and
approve research and the stage reopens. The epic plan is read at its structural digest (issues, edges, titles, criteria): an
issue's status change in `epic.md` must NOT close the issue gates, while a structural edit (`lain epic split`, an `epic add`, a
retitle or a criteria edit) must refuse the next issue gate with `epic_plan changed since its approval; resubmit epic_plan`.
**Wrong looks like:** the three entry points giving 3 different answers, or a status flip that closes the issue gates.

**14d-2: land waits on a newer attempt.** Approve issue `a`'s implementation at attempt 1, then re-run it so attempt 2 parks.
Run `lain epic land a <slug>`. Expect it to exit 1 naming attempt 2's sha, saying the commit waits for sign-off, and pointing
at `lain epic queue <slug>`; `epic/<slug>` must not move. Then approve attempt 2 from the queue and expect land to merge attempt 2.
Repeat with attempt 1 parked rather than approved: approving attempt 2 while attempt 1 still sits in the queue lands attempt 2.
**Wrong looks like:** attempt 1 landing, or an approved attempt 2 refused because an older draft is still in the queue.

**14e: a deferred gate journals a park.** With `gate :research, :deferred`, submit research. Expect the `gate_decision` to
read `verdict: deferred`, `policy: deferred`, and `lain epic queue` to list it. **Wrong looks like:** `verdict: deny` on a park.

**14f: `epic_status` and `epic_show` as tools.** In a chat with the epic mounted, have the model call `epic_status` and `epic_show`
(the `plan-epic` and `create-epic-issues` skills do, instead of asking for a shell). Expect `epic_status` to return the text
`lain epic status` prints, `epic_show` with an issue `id` to return the text `lain epic show issues/<id>` prints, neither to ask
approval, and both to be read-only. They are not run in parallel with the tools that rewrite the same files. Each cuts by whole
lines at 16 KiB; for a cut `epic_show` the notice names the issue file's path so `read_file` can read the rest. With 2 epics in
the home and no `slug`, the refusal says to pass a slug (a tool caller's remedy, where the command line says to name one). **Wrong
looks like:** a tool result cut mid-line, or a gate prompt for a read.

**14g: the readiness check ending `/create-epic-issues`.** The skill's last step (Phase 5) calls `epic_status` with `readiness`
true and quotes the result. Drive the tool directly in 3 states and read the last lines:
1. a `tests` line that places every tested issue: first line `readiness: ready`, last line `N tested, M manual`;
2. a `tests` line that cannot place an issue (a `Subject:` the layout refuses): `readiness: 1 unplaceable` and one
   `- <id> unplaceable: <the layout's reason>` line per such issue;
3. no `tests` line: `readiness: no test layout`, a line `add to .lain/config.rb: tests preset: :<preset>, source_roots: [...]`
   covering only the issues that line would place, and `- <id> needs a Subject under a source root` for an issue with no subject or
   a root-file subject.
A manual issue (judged by a human, not by tests) is counted under `manual` and never named as unplaceable. **Wrong looks like:** a
proposal that places an issue its own preset does not cover, or `ready` with no test layout.

## 15: Phase 6 changes: a stopped issue in status, a spike issue, briefs for a relaunch, held gates, and reviewer budgets *(2026-11-25; predictions, not yet driven)*

**Status:** written from the code at HEAD (`epic/progress.rb`, `epic/spike_split.rb`, `epic/issue_view.rb`, `forge/local_landing.rb`,
`cli/epic_submit.rb`, `cli/epic_queue.rb`, `epic/signoff_desk.rb`, `config/roles.rb`). A two-issue epic as in §0, a local model, and `isolation worktree` for
15b to 15d.

**15a: an in-flight issue with no live run reads as stopped.** Start `/implement-epic`, let an issue start, then `kill -9` the chat
(no `/stop`, so no cleanup runs). From another terminal, `lain epic status`.
- **Happy path.** The summary line reads `... N done/M ..., K stopped (no run holds them), ...` instead of counting the issue as in
  flight, and the issue is listed under ready, so the next `/implement-epic` is the obvious step. Start the run again: the issue
  restarts and the status goes back to `in flight`.
- **Unhappy path 1, a live run.** While a run is alive, an issue it holds still reads `in flight` and is not listed as stopped.
- **Unhappy path 2, leases that cannot be listed.** Make the clone lease directory unreadable: the report says liveness was not checked
  and claims no issue stopped.
- **Unhappy path 3, no git repository.** Run `status` from a home that is not in a repository: the same "liveness not checked"
  sentence, and the fold still prints.

**15b: a `spike` issue lands only its deliverable.** Add `## Kind` with the word `spike` (a bare word or backticked, any heading level
of 2 or 3, case does not matter) and an `## Allowed paths` list naming 1 file, `notes/answer.md`, to an issue; have the worker also
leave a scratch file `scratch.py` in its checkout.
- **Happy path.** At the retirement anchor the driver cuts a split commit holding only `notes/answer.md`, anchored beside the
  attempt's own anchor, and the issue's gate, `lain epic submit` and `lain epic land` all name that split, not the raw tip. `git show
  --stat <split>` lists only `notes/answer.md`; landing puts only that file on the epic branch. The whole tip is kept at
  `refs/heads/spike/<slug>/<issue-id>`, with `scratch.py` in it, and the issue branch itself is untouched. Run the split again (a
  second launch of the same tip): the same split commit and the same gate address come back.
- **Unhappy path 1, submit a raw tip.** `lain epic submit` for the issue with the raw tip's digest is refused: `issue <id> is a spike,
  and <sha> is not a split of it: only a spike's allowed paths land, so the epic driver splits its tip into a commit holding only
  them before the gate -- submit a split instead: <ref> at <sha>` (or `run the issue through the epic driver, which splits it` when
  none exists).
- **Unhappy path 2, no allowed paths.** A spike with no `## Allowed paths` section stops with `issue <id> is a spike with no `##
  Allowed paths` section, so lain cannot ...`, reported against the issue, and lands nothing.
- **Unhappy path 3, nothing changed in them.** A worker that changed none of the allowed paths: `issue <id>'s spike tip <sha> changed
  none of its allowed paths`, nothing lands.
- **Unhappy path 4, a ref that cannot move.** Make `refs/heads/spike/<slug>/<id>` hold a commit the new tip does not descend from:
  `... already keeps <sha>, and issue <id>'s tip <sha> does not descend from it, so ...`. The ref is never forced.
- **Unhappy path 5, a sibling issue.** With issues `m0` and `m0.1` both present, landing `m0` reads only `m0`'s anchors, never
  `m0.1`'s (the matcher is shared between the split and the landing). An issue that is not a spike lands its raw tip as before.
- **Unhappy path 6, a deleted allowed path.** A spike that deleted an allowed path it had no entry for: `<tip> lists no entry for
  <path>, which it did not delete, so it was not split`.

**15c: a relaunched issue's brief carries what happened before.** Stop an issue mid-attempt (`/stop` after it committed once and wrote
todos), then run again.
- **Happy path.** The orchestrator's brief lists the kept branch's commits and how the last attempt ended: the stop, its open todos
  and the last paragraph it wrote, with the last paragraph first. A relaunched test engineer's prompt carries its last attempt's words
  and the questions it had answered. Each quote is masked (plant the sandbox's `OLLAMA_API_KEY` in a todo to see), cut to a stated
  size, and made legible; the orchestrator's `:spawn` records its role so the reader finds it.
- **A person's last gate ruling is quoted.** Deny the issue's implementation gate with a reason (`lain epic deny` or from the chat),
  then relaunch: the next brief quotes the reason, names the stage and the commit ruled on, and says when the quote was cut. Only a
  ruling a person made counts (CLI, chat or editor reply, the phone). A timeout, an interrupt, the unattended asker and the
  adjudicator are never quoted. Deny twice: the newest wins, read fresh at each launch.
- **The relaunched test_engineer starts from its draft.** Leave an uncommitted spec at the test target, then answer `relaunch`:
  the new checkout holds that file with the same bytes, never replacing a file already there, written with the default mode
  (0644 less the umask), and the test_engineer's prompt names it as the earlier attempt's, unreviewed. Nothing else the earlier attempt left is
  carried. A draft that is empty, over 256 KB, not valid UTF-8, nested or chained too deeply for the layout guard (deeper than 196 levels),
  or refused by the layout guard (except for a class that does not exist yet) is not carried. Only the newest earlier tree held
  for the lease is looked at; a draft left only in an older attempt's tree is not carried. On a platform without /proc/self/fd
  (macOS) an earlier draft is never carried: when tests are generated afresh the prompt says in one sentence that the platform
  could not check for an earlier draft, and the journal gets one `CapabilityDegraded` record naming `earlier_draft`, with or
  without a draft in the held tree. A manual-acceptance issue and a run that carries its red commit forward write neither.
- **Unhappy path.** An issue with no earlier attempt has no summary section, and a reply that was never a ruling (the `/stop`) does
  not appear as a quote.
- **A role child at its ceiling parks the issue.** Script the test engineer past its iteration ceiling (60) on issue `a` while `b` is ready. `b` launches at once; the chat then asks `Issue a: its test_engineer ended at its iterations ceiling ... Reply relaunch ... or stop`. Answer `relaunch`: the test engineer runs again on `a` (its prompt carries how the last one ended) and the run reads `2 landed, 0 left for you`. Answer `stop` (or anything but `relaunch`): `a` is reported with the ceiling sentence and nothing is committed on it. With no human to ask (`--non-interactive`) the question is refused at once and `a` is reported, as before. `/stop` while it waits reports `a` as stopped before an answer.

**15d: the run's end summary rereads the gates.** An unattended run in which a gate settles after its line was first printed
(approve it from another terminal while the run finishes): the end-of-run summary reports the gate as it reads now. A reread that
fails (make the journal unreadable) keeps the remembered lines and still prints the run's result.

**15e: a held live gate shows its question.** With a live gate held by its timeout (§14b), `lain epic queue` no longer reads
`question: none`: the row shows the question from the gate's own wait record, matched by the gate's ref and never by order (hold 2
gates, answered out of order, and check each row), and says `none (no adjudication ran)` for its evidence. `/inbox` lists it too
(`repl-commands.md` §12b).

**15f: a submission names the files a review read that changed since.** Review a commit, then add a commit that changes 1 of the
files the reviewer read and 1 it did not, and gate the later one. The submission says `review read N files at <sha>; the gate is at
<sha7>, which changes M files the review read`, listing them (a rename on both sides), or `which changes no file the review read`, or
`<sha> is not reachable` after a force-moved branch. A path inside a command the review ran counts as read.

**15g: reviewers have their own budget.** The 4 reviewer roles run with 40 iterations. A review that ends on its budget records the
outcome `ceiling`, not `failed`: in the pack's tally it is counted apart and does not read as a broken review. A reviewer's prompt
lists each file in the change with its added and removed line counts, read against the epic branch (the upstream tip when the
checkout is a clone lease); when the list cannot be read it says it is unavailable and is not silent, and a long list is capped.

**15h: the `roles` verb.** `roles reviewer_code: { model: "<name>" }` in `.lain/config.rb` (or the user's config) binds a model to a
role, read once at launch, and project beats user. Run the epic and read each role's `:spawn` record: the bound role runs on that
model, an unbound one on the default, and a skill's own `model` beats both. See `config-middleware.md` §9 for the refusals.
