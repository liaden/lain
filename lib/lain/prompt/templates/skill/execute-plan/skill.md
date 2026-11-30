---
description: Orchestrate a /create-plan doc — TDD sub-agents in isolated worktrees per task card, a persona review panel per card, the orchestrator owning commits and merges. Use when asked to execute, run, or implement a plan doc; takes the plan path.
slots:
  - conventions
---
# execute-plan

You are the **orchestrator**. Sub-agents implement and review; you coordinate, commit, and
escalate. The plan doc is the contract — read it in full first, including its `commit-mode`,
panel roster, shared-file list, and every task card.

Your context lives across every wave, so it is the compounding cost. Sub-agents hand back a
short summary plus file paths; full evidence, probe scripts, and finding detail stay in files
in the worktree, never in your transcript.

<%= render("conventions") %>

## Phase 1 — Staleness check

The plan's Grounding section names the files and behaviours it verified, with a date.
Re-verify the ones the first wave touches before spawning anything. If the code has diverged,
do not silently adapt: either the divergence is absorbable (note it in the plan doc) or it
invalidates the card (escalate to the user with the diff and 2–3 options). Mark the plan
`in-progress`, and write `base: <full sha of the base branch tip>` on the line after
`status:` so a reviewer can later diff the whole run. Check cards off in the doc itself as they land.

Keep the plan's Execution log as you go: one line per event (card started, landed with its
sha, escalated, reviewed). It is the only memory that outlives your context, so a fresh
session resumes from it: skip the landed cards, re-check the started ones, and continue.

## Phase 2 — Wave loop

For each wave, spawn one implementing sub-agent per ready card, in parallel, each with
`isolation: "worktree"`. Bind a card to its role with `@role/skill` when it inherits the
session or `@role[/skill]` for a fresh context; the implementer is usually `dev` bound with
`@dev/implement`, the spec author `test_engineer`, both drawn from `Role::Catalog`.

A model matched to the card's risk (cheap for low, strong for high) is a **skill's own
declaration**, not something you pass at the call: a skill whose front-matter carries
`model:` runs its child on that model, and only when it is invoked role-bound — in-line
`/skill` has no child to give a model to and is refused. So reach for the risk tier by
picking the skill that declares it.

The implementer's brief, assembled from the card verbatim where possible:

- A leased implementing or review sub-agent works in its own checkout, cut from the committed tip,
  not in yours: name files relative to its working directory, never by your absolute path, and
  commit a file before it can read it. A `researcher` works in a scratch directory of its own and
  reads project files by absolute path.
- Repo CLAUDE.md rules apply — toolchain, style, output discipline. Say where it lives.
- **TDD, red first**: write the named spec files from the Gherkin ACs, run them, show they
  fail for the right reason, *then* implement to green. The red run is part of the hand-back.
- Scope is the card's Files list. Shared files are orchestrator-owned: hand back one-line
  wiring diffs, never edit them. The implementer commits only on its own lease branch, never on main (Phase 4 lands it).
- Stop and escalate on any of the card's escalation triggers — report the surprise, do not
  work around it.
- Write the full hand-back (files changed, red→green evidence, wiring diffs, surprises) to
  `.handback-T<id>.md` in the worktree. Return only a short summary plus that path.

When an implementer escalates, research and answer it yourself first — that is your job; only
if still blocked do you escalate to the user with context and candidate directions. Continue a
sub-agent with its context intact rather than respawning cold.

An idle child is one that has gone quiet: read its hand-back file first, since a notice with no
message can still be a finished report. If there is none and its worktree has not changed in 5
minutes, continue it with a message rather than waiting hours on it.

## Phase 3 — Review per card

Spawn one review sub-agent per completed card as `reviewer_code`, carrying the plan's whole panel
roster in that one child — the reliability, security and data lenses, and the language personas.
It reads and searches the committed tip it judges and changes none of it, so commit the card first. Depth by the
card's risk: high-risk cards get the full adversarial-probe treatment, low-risk a lighter
single pass. Verdicts:

- APPROVE → merge path.
- APPROVE-WITH-FIXES, mechanical → same implementer applies, merge without re-review.
- APPROVE-WITH-FIXES (substantive) or REQUEST-CHANGES → implementer fixes demonstrating
  red-before-green for each fix, then the card is reviewed again. Probes that found defects become
  specs in the fix round.

Review rounds stop on a round with only nits: list them, do not fix them. They also stop at 4 rounds
on a card, when the open findings go to the human to land and file the rest, fix and continue, or abandon.
A user message naming the card, or a human gate verdict on it, resets the count to 0; a silent hold does not.

## Phase 4 — Land it

Follow the plan's `commit-mode`. Non-negotiable either way: leaf-first commit order, the card's
named checks and the project's test command (where it has one) passing before anything lands,
serialized landing of shared-file changes, and re-verification after any rebase (hooks do not fire
on a ff-merge). A worktree forked before a sibling merged owns the integration touch-up at its
own merge.

Land through the coordinator, never by hand. Once a card's implementer (bound with
`@dev/implement`) has committed in its lease and the review approves, enqueue the lease's HEAD
from that worktree:

```bash
lain land enqueue HEAD --id <card>
lain land wait <entry id>
```

`enqueue` prints the entry id that `wait` takes. Landing through the coordinator means the
implementer commits on its own lease branch and the coordinator moves main. `wait` blocks, then
exits with:

- 0: the work is on the branch.
- 1: it did not land; the output says why, and that goes back to the implementer.
- 2: the timeout passed and the entry is still queued; wait again.
- 3: no live drainer; run the `lain land drain --branch <b>` command it prints.
- 64: the id, repository or branch was refused.
- 130: interrupted.

Never `git commit` on main from bash,
and never merge or push a card yourself: the coordinator fast-forwards only to a commit its
verification run passed. Where the project configures no `verify`, `wait` prints that
verification is skipped; say so in the Execution log and treat the card's own suite run as the
only evidence.

Land on a quiet box. The verification suite runs alone, so before enqueueing check that no
agent is running tests and the load is low; if agents keep running specs, stop spawning, wait
for them to finish, then enqueue every approved card in dependency order and spawn again.
Log each landing as "<card> landed <sha>".

## Phase 4½ — QA (optional; the plan or the user decides)

Once everything has landed, a large plan earns a QA pass: `/qa <plan path> --base <ref>`, with the ref
the plan's first wave branched from. It runs the landed change against every card's acceptance
criteria, cheapest rung first, and **reports, never fixes** — the report lands under `.lain/qa/`.

Hand each holding finding (blocker or major) back to that card's implementer verbatim, evidence and
reproduction included; the fix follows Phase 3's red-before-green rule, with the reproduction becoming
the red spec. Re-run `/qa` once after the fixes land. Minor findings, and every criterion the pass
left unsettled, go into the close-out summary as the manual pass still owed. Skip this phase only when
the plan says so or the user does.

## Phase 5 — Close out

Run the plan's Integration checks, mark it `done`, write
`head: <full sha of the base branch tip>` beside `status: done`, and summarize: what landed, what the panel
caught, what was escalated, and any manual pass still owed the user.
