# Scenario: failure injection and record integrity

**Round 26 is the re-check** for the round 25 fixes stated in the severed-reply note after §1b (d25-2: a cut-off reply is committed, marked and told to the model).

**Why this one exists:** these probes are **deterministic and fast** — every expected outcome is a
constant, a refusal string or an arithmetic fact rather than something a model decides — which makes
them the cheapest real signal in the whole QA suite. Round 4 ran the lot in a few minutes and all
of it passed. They are held apart from the subject scenarios so a broken machine cannot contaminate
a main pass — and so they can be run alone, as a regression gate, after any chunk touching the
journal, the store, the transport or the tools.

**Cost:** minutes. **Needs:** a project with at least one recorded multi-turn session.

**Three halves, and it is worth knowing which you are in.**

- **§§1–3 and §11 need nothing running** — a journal on disk, a shell, and `lain` on `PATH`. No
  cockpit, no nvim, no endpoint. (§1's two record-integrity checks are the one exception:
  *provoking* a zero-usage turn or a `TruncatedStream` needs a live endpoint behind a severing
  proxy, the same instrument §4 and §12 use — *confirming* one, once provoked, is the usual
  journal-on-disk read.)
- **§§4–6 drive the transport at a broken endpoint.** Requests are attempted; none of them reaches a
  model, so there is no generation to wait for and nothing the model can decide.
- **§§7–10 need a live session** with a real model behind it: the iteration ceiling, the tool
  bounds, the windowed-read contract and the summarizer's ceilings. The *constants and refusal
  texts* in those sections are still deterministic and readable through `/ruby` with **no model call
  at all** — do those reads first, because if a ceiling is already wrong the turns are wasted.

**Everything deterministic that the 2026-08-18 cost-axis chunk added lands here on purpose.** A check
that only runs inside an expensive scenario mostly does not run, and bounds, refusal wording and
ceilings are exactly the kind of thing that regresses quietly under a green suite.

---

## 1 — Record integrity, at rest

Every journal line parses; no `journal_error`; occupancy reconciles against `input_tokens` and the
served window; compaction decisions carry their denominator.

```bash
ruby -rjson -e 'bad=0; n=0; ARGF.each_line{|l| n+=1; (JSON.parse(l) rescue (bad+=1))}; puts "#{n} lines, #{bad} unparseable"' "$JOURNAL"
```

Remember token counts are nested: `turn_usage.usage.input_tokens`, not top-level.

### 1a — The zero-usage case: a suppressed reading must not overwrite a real one

`Agent::Accounting` (the last-turn reading `render_request` feeds to compaction) and `StatusFeed`
(the published occupancy) used to gate on all four usage fields reading zero. A response that
billed OUTPUT while reporting no INPUT passed that test, so both readers overwrote a real reading
with a suppressed one wearing its shape. Both now gate on `total_input_tokens` being positive
instead — the sum they actually publish — and a turn that fails the gate is skipped rather than
believed: `Accounting#last_turn_usage` keeps its prior value, and so does `StatusFeed`'s
`occupancy`, while its `unmeasured_turns` streak climbs by one. That streak is the fix's whole
point — without it the token count keeps climbing while occupancy sits still, which reads as a
stuck context rather than a stale reading.

**To provoke it:** the severing proxy from §4/§12, in front of a live ollama. Sever the stream
*after* the content tokens finish but *before* the terminal frame that would carry
`prompt_eval_count`/`eval_count`. That is the exact shape `Provider::Ollama` used to decode as an
ordinary turn — all-zero usage, prose intact, nothing said.

**To confirm it,** from the journal:

```bash
# the severed turn's own record: input_tokens/output_tokens/cache fields all zero
ruby -rjson -e 'ARGF.each_line{|l| r=JSON.parse(l) rescue next; next unless r["type"]=="turn_usage";
  puts "digest=#{r["digest"]} usage=#{r["usage"]}"}' "$JOURNAL"

# the next compaction_decision's used_tokens: must still be the LAST REAL reading, not the
# severed turn's zero
ruby -rjson -e 'ARGF.each_line{|l| r=JSON.parse(l) rescue next; next unless r["type"]=="compaction_decision";
  puts "used=#{r["used_tokens"]}"}' "$JOURNAL"
```

and from the status feed's `state.json` (path per `method.md`'s "Record before you interpret"):
`occupancy` unchanged across the severed turn, `unmeasured_turns` incremented by exactly one. A
`used_tokens` or `occupancy` that drops to (or through) zero across the severed turn, or an
`unmeasured_turns` that does not move, is the regression.

### 1b — `TruncatedStream`: the producer now names which zero-usage shape it made

`Provider::Ollama`'s stream assembler used to write `done: true` whether or not a terminal NDJSON
frame ever arrived, so a connection that died mid-answer reassembled into a body
shape-identical to a complete turn — `:unknown` stop reason, all-zero usage, prose intact — and
nothing said so. Two things say so now. A stream with no terminal frame carries `done: false` out of
the assembler, the provider fails the turn as `:truncated`, and the pane draws `error: truncated
stream: the connection ended before the model finished (see its truncated_stream journal record)`;
that wins over a tool call in the cut stream, so a half-received turn never runs a tool. And a
`Telemetry::TruncatedStream` record (journal type `truncated_stream`) names the shape: `kind` is `"unterminated"` (no terminal frame arrived at all — the prose is a fragment) or
`"counts_absent"` (a terminal frame arrived, the prose is whole, but it carried no
`prompt_eval_count`/`eval_count`), alongside `frames` (NDJSON objects ingested),
`accumulated_bytes` (message bytes accumulated), `tool_calls` (tool-call frames in flight when
the stream died — counted separately, because those carry no message text and would otherwise
look like empty keepalives), and `request_digest`, the join key back to the round trip the
stream was answering.

**To provoke it:** the same severing proxy, but only one of the record's two `kind`s is reachable
this way — the other is a rule about what does NOT get journaled, not a recipe for a record.

- **`kind: "counts_absent"` is the drivable half.** Let the stream reach a `done: true` frame with
  `prompt_eval_count`/`eval_count` stripped, **then close the connection** — do not merely stop
  sending bytes and leave the socket open. `StreamAssembler#truncation` is only read after
  `Transport#stream`'s `connection.post` call returns (`lib/lain/provider/ollama.rb:446-450`), and
  that call does not return until the response ends. A terminal frame sitting on a connection that
  stays open is a stream still waiting for more: past `stream_stall_timeout` (30s default,
  `lib/lain/provider/http/configuration.rb:110`) it raises `"stalled stream: … with the connection
  still open"` (`lib/lain/provider/http/streaming/faraday_handlers.rb:396-399`) instead of ever
  reaching `note_truncated_stream` — the exact failure round 15 hit driving this shape.
- **`kind: "unterminated"` is drivable by ending the body cleanly with no `done` line.** Send a
  few NDJSON lines, then the chunked terminator (a clean end of body), and nothing else. The chat
  fails the turn as `:truncated`, draws the message above, and writes the record with `kind:
  "unterminated"`. `spec/e2e/upstream_faults_spec.rb` drives exactly this through the real binary.
  A **hard sever** (RST, or a FIN with no chunked terminator) is a different shape and writes no
  record: `:post` is retryable (`max_retries: 3`,
  `lib/lain/provider/http/configuration.rb:111` — four attempts total, and not operator-tunable the
  way `stream_stall_timeout` is), and `RetryTap#retry_block` abandons the dying attempt and resets
  the assembler before the retry's first chunk lands
  (`lib/lain/provider/ollama/retry_tap.rb:111-119`, `lib/lain/provider/ollama/stream_assembler.rb:76-90`).
  So a hard-severed connection either gets retried into a clean completion — nothing to report — or
  every attempt fails and `stream_body` raises (`error: end of file reached`) before
  `note_truncated_stream` ever runs. That is pinned as deliberate:
  `spec/lain/provider/ollama/stream_assembler_spec.rb` — *"A mid-stream sever is cleanly
  RETRIED, so the abandoned attempt is not the turn — a record for it is noise"* — asserts an empty
  journal for exactly this shape. Round 15 confirmed it empirically driving a severing proxy: four
  attempts, `end of file reached`, **no turn committed**.

**Automated by** `spec/e2e/upstream_faults_spec.rb`, "refuses a reply severed mid-stream by name, records it, and answers the next ask": the `unterminated` half, through the real binary, with the named refusal on screen, no backtrace, and the next ask answered. **Still needs a human:** `counts_absent` behind a severing proxy, the hard sever's retries, the `request_digest` join, and the prompt fold and `/rewind 1` below.

**To confirm it:**

```bash
ruby -rjson -e 'ARGF.each_line{|l| r=JSON.parse(l) rescue next; next unless r["type"]=="truncated_stream";
  puts "kind=#{r["kind"]} frames=#{r["frames"]} bytes=#{r["accumulated_bytes"]} " \
       "tool_calls=#{r["tool_calls"]} digest=#{r["request_digest"]}"}' "$JOURNAL"
```

Join `request_digest` against the `turn_usage` record it explains. Driving `counts_absent`
correctly (terminal frame delivered, connection closed) is expected to produce exactly one
`TruncatedStream` naming that request. Driving the sever-before-`done:true` shape is expected to
produce **none** — that is the correct reading of a cleanly retried attempt, not the old
undiagnosable failure. A silent all-zero `turn_usage` with no `truncated_stream` explaining it is
still the regression to watch for; an absent record after a sever that also committed no turn at
all is not that regression.

**And read what happened to the PROMPT, which is the other half of the same failure.** Round 18
made the rule explicit and typed:

- **A failure after the request reached the wire keeps the prompt.** It stays on the chain,
  unanswered, and the **next** ask carries it too: one user turn holding both texts, cut from the
  stranded prompt's parent. The chat says so before the wire —
  *"the prompt at the head has no answer on this chain, so this ask carries it too -- /rewind 1
  before asking to leave it out"* — and the journal shows the retreat and the folded turn written
  together. A **second** prompt stacked beside the first, rather than one folded turn, is the
  regression.
- **Only a provably pre-wire failure withdraws it.** Every connection refused (§5's unroutable
  address) and a prompt refused for not fitting the window are the two shapes that retreat the
  Timeline, and only while that prompt is still the head. Anything else — a mid-stream sever, a
  stall, a `/stop`, a ceiling — leaves it stranded.

A cut-off reply (unterminated stream, or `context_full`) ended the ask with an `error:` line and wrote 0 `run_interrupted` records in round 26, so only the turn's `meta.stop_reason` (`truncated`, `context_full`) recorded it (d26-3). Fixed (T65): the ask still ends with the `error:` line, and now also journals a `run_interrupted` whose reason is the stop (`truncated`, `context_full`, `max_tokens`, `refusal`, `malformed` or `unknown`); count one per cut-off ask.

A severed reply gives no refusal and no fold either: an unterminated stream is committed as the assistant turn,
marked, and the model is told (round 25, d25-2, ruled). The committed turn carries `meta` `stop_reason: "truncated"` and a final text block,
`The reply was cut off before the model finished.` (`context_full`, with `The reply filled the context window before the model finished.`,
for a reply that ran out of window). A `tool_use` in the cut reply never runs: the next turn answers it with an error `tool_result` saying the
reply was cut off, the tool never ran and had no effects, and a `tool_use` whose id never arrived is dropped. Confirm all three on the
next request (capture it as in §12). `counts_absent` is the other shape: its prose is whole and it is not marked. So there is nothing here to
fold. Drive the fold from another failure after the request was sent: sever after the request, read the refusal, then ask something else and confirm one turn
carries both texts. Then `/rewind 1` before a third ask and confirm the earlier prompt is left out.

**Every stopped ask says why.** `run_interrupted` carries a `reason` from the closed set
`interrupted`, `grace_expired`, `stopped`, `ceiling`, `over_window`, `transport`,
`stalled_stream`, `torn`:

```bash
ruby -rjson -e 'ARGF.each_line{|l| r=JSON.parse(l) rescue next
  puts "#{r["ts"]} run_interrupted reason=#{r["reason"]}" if r["type"]=="run_interrupted"}' "$JOURNAL"
```

Each section below that stops an ask names the reason it should carry: §4 and §5 `transport`, the
stalled-stream shape `stalled_stream`, §7 `ceiling`, §9's over-window refusal `over_window`,
`/stop` `stopped`, Ctrl-C `interrupted` or `grace_expired`. **`torn` is the default for a cause
nothing classified** — a run of `torn`s is not a passing run, it is the classifier failing to
recognise its own failures, and it is worth filing as such.

## 2 — A torn `turn` record

**Tear a `turn` record specifically.** Skipping unparseable lines is `Journal.records`' documented
contract (the fd can be shared with Rust tracing spans), so tearing an arbitrary line proves nothing
— it is invisible by design. Halve an actual `turn` record and the loss becomes legible.

**Three readers no longer skip, since 2026-09-14, and each is a check worth one torn line.** The
discharging chunk found the shared-fd contract has no production caller, so an unparseable line is
always damage, and made the readers where a skipped line decides something refuse instead:
`lain epic submit`/`status`/`land`/`finish` over a torn `gate_decision` or `stage_transition`
(`epic-tier.md` §9, *driven 2026-09-14*), and `lain consolidate` over a torn `child_turn`
(`memory-and-dogfood.md` §4, *driven 2026-09-14*: `<file>: line 58 is torn: "…" does not parse,
and whole records follow it`, exit 1). `lain sessions` and the fork/resume doors below still count
and skip; the `1 line unparsed` note is their contract.

```bash
ruby -rjson -e '
src, dst = ARGV
lines = File.readlines(src)
idx = lines.each_index.find { |i| (JSON.parse(lines[i])["type"] rescue nil) == "turn" && i > 10 }
lines[idx] = lines[idx][0, lines[idx].bytesize / 2] + "\n"
File.write(dst, lines.join)' "$GOOD" "$TORN"
lain sessions
```

Expected: **one fewer turn, under the SAME head digest, plus `1 line unparsed`.** Then fork the
damaged session at that advertised head.

**Read that head by PATTERN, never as the row's last field.** The damage note is appended after the
digest, so `awk '{print $NF}'` returns the literal word `unparsed` on exactly the rows this section
cares about — and `lain chat --fork SESSION@unparsed` then refuses with `no turn matching "unparsed"`,
which is a correct refusal of a bogus input wearing the shape of a pass. Round 8 lost the `--fork`
door to this and had to re-drive it. Use:

```bash
HEAD=$(lain sessions | command grep 'TORN-turn' | command grep -oE 'blake3:[0-9a-f]+')
lain chat --fork "TORN-turn.ndjson@${HEAD}" --provider ollama --model qwen3-coder:30b < /dev/null
```

Expected from that fork:

    cannot fork <session>: turn record 3 (user) recorded as "blake3:<64 hex>" re-commits to
    "blake3:<64 hex>"; its content no longer matches its content address

Exit 1, no backtrace, naming the record index, its role, and **both** digests, each quoted and printed in full (a digest is 64 hex characters, under the 160 character cap on a quoted value). Corruption is meant
to be **invisible at rest but unforgeable on use** — check both halves, not just the first.

## 3 — A dangling causal edge

Remove a record that a later record depends on, then try both entry points.

**Which key to break depends on what ran.** A session of plain turns links via `parent`;
`causal_parents` appears only once a spawn or a message has landed. Round 4's journals had **no**
`causal_parents` at all, so a probe written only against that key silently tests nothing — check
first:

```bash
ruby -rjson -e 'k=Hash.new(0); ARGF.each_line{|l| r=JSON.parse(l) rescue next; k["parent"]+=1 if r["parent"]; k["causal_parents"]+=1 if r["causal_parents"]}; p k' "$JOURNAL"
```

Then remove a turn a later turn names, and expect **the same clean refusal from both**:

```
cannot fork <session>: turn record 0 (assistant) recorded as "blake3:<64 hex>" re-commits to "blake3:<64 hex>"; its content no longer matches its content address
cannot resume <session>: turn record 0 (assistant) recorded as "blake3:<64 hex>" re-commits to "blake3:<64 hex>"; its content no longer matches its content address
```

Both exit 1. An earlier follow-up recorded this as "fixed for `--fork` only"; that is now stale in
the good direction — `--resume` is equally clean and carries its own `cannot resume` prefix.

A bad digest **prefix** must also refuse by name: `no turn matching "<prefix>" recorded in <session>`.

### A crashed session, salvaged from the response log

Round 26: j25-1 is fixed. A crashed copy of a real session (journal cut after `request_sent`, WAL kept, writer pid dead) resumes with `recovered turn blake3:...` equal to the original's digest; an empty complete frame is refused: `the response log held no answer (a complete ollama-ndjson frame of N bytes: it reassembled to no content)`. A header without `wire` is refused as corrupt. **The cut must drop the human's prompt**, as a real SIGKILL does: the user turn is journaled only together with its reply, so a crash mid-stream leaves `request_sent` and no user turn. Cut the journal after the last `request_sent` and before the user `turn` that follows it (a cut that keeps the user turn is the easy shape and proves less). The salvaged chain must hold the prompt as a user turn rebuilt from the `request_sent` payload, with the recovered answer parented on it, not on the previous head (d27-6, fixed).

### Every door, not just `--fork`

**A damaged journal must refuse by name from all four doors, and one of them used to die with a raw
backtrace.** The rebuild has three production constructors — `--fork` and `--resume` share one —
and they used to rescue independently, so which exception a damaged journal produced was an accident
of which record set the damage landed in. Drive the same damaged file through each:

| door | how | expected |
|---|---|---|
| `--fork` | `lain chat --fork SESSION@DIGEST` | `cannot fork <session>: …` |
| `--resume` | `lain chat --resume SESSION` | `cannot resume <session>: …` |
| the bench | `qa-lain bench variance <the damaged file>` | `<path>: <the same refusal>` (the file must be CLOSED: over an open session, such as a live cockpit's copy, it is never replayed and reads `never closed ...` then `needs at least two recordings`) |
| the supervisor | a supervised restart whose replay reads it | `cannot restart "<role>" from its session record: …` |

All four exit 1 with **no backtrace frames** — `Bench::Session::Corrupt` is a `Lain::Error`, so the
exe maps it onto Thor's contract. **The supervisor door is the one worth the effort**: it had no
rescue at all before this chunk, so a damaged journal took a supervised restart down with a raw
trace. If it is hard to reach in the sandbox, say so in the record rather than marking it passed —
an untested door here is exactly the shape of the defect.

### Damage the flat records too, not only the turns

The probes above all break a `turn`. A `message` or `child_turn` record has its **own** index space
and its own sentence, and the two must not be conflated:

    turn record 26 (user) cites a causal parent this fold never landed: …
    message record 4 (<label>) cites a causal parent this replay never landed: …

Both land as `Bench::Session::Corrupt`, which is the single refusal currency the callers above
depend on. Two shapes are worth breaking separately, because they escaped by different routes and
only one was ever a *dangling* edge:

- **dangling** — a `causal_parents` digest no record in the file carries;
- **malformed** — a `null` inside `causal_parents`, or a real digest beside a `null`. These are not
  the same case: a `null` used to be compacted away and the record then called reachable, so the
  Store refused a put nothing had pre-checked and `Store::MissingObject` escaped as itself. A bare
  `ArgumentError` from sorting a list containing `null` is the other old shape. **Neither is an
  acceptable answer now** — anything but `Corrupt` from any of the four doors is the finding.

**Round 9 drove both shapes through three doors each (six combinations) and they pass — with the
malformed case answering in its OWN vocabulary, which is better than this section predicted.** It
does not borrow the dangling sentence; regress against these exact texts:

    # dangling, and note it uses the MESSAGE index space, not the turn one
    message record 14 (message) cites a causal parent this replay never landed:
    no object "blake3:52afd5de…" in store: putting "blake3:034fd821…" would dangle

    # malformed -- names the actual bad value and what the field is FOR
    message record 0 (message) records causal_parents as [nil, "blake3:059603fa…"];
    the field is a set of digest strings, and only an array of them lands

All six exited 1 with **zero** backtrace frames, and both damaged files still advertised `43 turns`
and the correct head digest at rest — invisible at rest, unforgeable on use, in both directions.
**The supervisor door was NOT driven** and stays owed; round 9 says so rather than marking it passed. It stays unreachable
too: `Supervisor::Restart` has no caller outside `lib/lain/supervisor/restart.rb`, so no door can drive it (round 22).

## 4 — A severed transport

**Use a severing proxy, not a killed server.** Put a small TCP forwarder in front of the model
endpoint and have it `SO_LINGER 0`-close (a hard RST) after N bytes of response, then point
`--api-base` at it. Deterministic where killing a service is a timing race, and it leaves the
operator's model server untouched — which matters on a shared machine.

`qa-lain bench record <taskfile> -n 1 --out <dir>` is the non-interactive vehicle. **Always take a
control run against the real endpoint in the same session**, because the whole finding is the gap
between them (this is how a 1.9s control vs >400s hang was found; a bare "kill the server" would
almost certainly not have).

`bench record` honours `--num-batch` / `LAIN_NUM_BATCH` (round 26), so it no longer re-keys the shared runner.

### 4b: a TLS connection dropped mid-response is retried by the Agent *(round 3)*

**Status:** written 2026-11-04 from the code at HEAD (`agent/transport_retry.rb`, `agent/stop_reason.rb`). Not yet driven.

A response cut by an unexpected TLS end of file used to end a run of hours. Use a TLS-terminating forwarder in front of the
endpoint that closes the TCP socket with no `close_notify` after N bytes of the first response only, then relays normally. Expect
the ask to complete from the same rendered request, 1 or more `provider_retry` records with `path: "agent"` (the providers' own
retries carry another path) and `attempt` 1, 2 and so on, `will_retry_in` backing off from 0.1 s doubling, and the step counted
once in `turn_usage`. Make every attempt drop: after 4 attempts the last drop surfaces as the ask's error, with the final
`provider_retry` having `will_retry_in` null. Controls that must NOT retry at the Agent: a handshake or certificate failure (a
wrong CA), a 429 or 5xx, a refused connection (Faraday's layer retries those, and the 2 layers must not multiply).
**Wrong looks like:** a retried certificate failure, a step counted per attempt, or 3 x 4 attempts.

## 5 — An unreachable endpoint

**`--api-base` probes are TURN-level, not launch-level** — judging by launch records is a false
pass. The launch-time window probe falls back cleanly and the chat starts normally at `you>`; the
failure is on the first turn. `--prompt '<text>'` is the cheap vehicle, in a window with
`remain-on-exit on`.

- An unroutable address (`http://10.255.255.1:11434`): expect a **fast, named** failure — ~26s at
  the default 5s connect timeout, ~8s under `LAIN_CONNECT_TIMEOUT=1` — with retries rendered live.
  Not the ~20 minutes of silence this used to cost.
- A scheme-less typo (`localhost:11434`), the mistake a human actually makes: must refuse at
  construction naming `--api-base`, **not** crash with a Faraday backtrace. It is a *valid* URI —
  scheme `localhost`, opaque `11434` — so a `URI::InvalidURIError` guard does not catch it. Since
  round 18 the refusal offers the shape it wanted: `--api-base "localhost:11434" has no host;
  <remedy>, e.g. http://localhost:11434`.

**This is the pre-wire shape, so the prompt is WITHDRAWN here**, not folded: every attempt failed
before the server saw anything, so it does not come back with the next ask. **Use a closed port
(nothing listening) for this check.** A listener that accepts and then resets, as `pathcount.rb`
does, is post-wire: the server saw the connection, so the prompt folds instead. Confirm the
difference against §1b's post-wire fold — the two must not behave alike, and a withdrawn prompt
reappearing is as much a finding as a stranded one vanishing.

Count the real attempts with a counting TCP listener (`method.md`), then check the rendered ordinals
**against** that count: since T18 the give-up line names the attempt that failed rather than the
retry budget, so `1, 2, 3, 3` for four attempts is the regression and `1, 2, 3, 4` is the pass. See
`session-and-window.md` §2 for the expected lines.

**Automated by** `spec/e2e/upstream_faults_spec.rb`, "names an endpoint that refuses connections at the first ask, and writes no turn_usage": a refused connection on loopback is named, by its address, at the first ask and not at launch, with no backtrace and no `turn_usage`. **Still needs a human:** the unroutable address and its timing, the scheme-less typo, the withdrawn prompt against §1b's fold, and the attempt ordinals against a counting listener.

## 6 — Ctrl-C during a parked `ask_human`, and `/stop`

This used to be a documented gap: signals were routed to a null handler outside an ordinary
turn's ask, so either the process died outright or the ask stayed parked, and the only real check
was that the session journal still parsed afterwards. **Round 18 gave the signal a route and the
human a verb**, so there is something to drive:

- The trap now only **records** the signal; a live fiber routes each recorded one against
  whatever is on screen, so a signal arriving while the prompt is changing is not lost. Press
  Ctrl-C while an `ask_human` is parked and the countdown must appear.
- At that countdown, **`s` stops the ask** and keeps the session: the journal gains a
  `run_interrupted` with `"reason": "stopped"`, there is **no** `session_closed`, and the prompt
  comes back as `you>` on the same chain. d28-4, open: the `(human> closed -- the ask waiting on it was stopped)` note is appended to the countdown line with no newline.
- **`/stop` does the same thing from the parked prompt itself.** It is lifted off the input rail
  before the command registry sees it, so it works at a `human>` or a `[y/N]`, not only at
  `you>`.
- The stopped ask's prompt is **kept**, not withdrawn (§1b), but "the next ask folds it" holds
  only when the chain's head is the prompt. After a stop at a parked tool the head is the
  cancelled tool result, so read the head before predicting the fold.

- **The stopped ask's question retires with it** (round 20's C-1: the `ask_human` row stayed in
  `lain://inbox` and `inbox:N` stayed in the HUD for good after a stop). After `s` or `/stop` at a parked
  `ask_human`: the journal holds a `questions_consumed` record naming the question, the HUD reads
  `inbox 0`, `lain://inbox` is empty and `/inbox` offers nothing. Any of the four still showing the
  question is C-1 back.

**Automated by** `spec/e2e/stop_while_busy_spec.rb`, "consumes the question when an ask parked on it is stopped" and "stops an ask parked on an approval when /stop is typed, without running the call or closing the session": in a cockpit, `/stop` at a parked `ask_human` and at a parked approval journals `run_interrupted` with `reason: stopped` and brings back `you>`; at the approval it also writes no `session_closed`, and at the question it retires the question from the journal, the status feed and `lain://inbox`. `spec/lain/seams/plain_chat_prompt_guards_spec.rb` drives `/stop` and Ctrl-C then `s` at a `--no-nvim` `human>` and checks the `human>` read closes and `you>` comes back. **Still needs a human:** no `session_closed` after a stop at a parked `ask_human`, Ctrl-C and its countdown, `/stop` at a `--no-nvim` `[y/N]`, the kept prompt folding into the next ask, the HUD's `inbox 0` and `/inbox` offering nothing.

Still check that the journal parses afterwards — that was the old check and it is still the
cheapest one. A `session_closed` beside the stop, or a session that has to be `--resume`d to
continue, is the finding.

### 6b: a hangup mid-spawn ends like a terminate

Round 20's E-3: SIGHUP (a closed terminal, a dropped ssh session) mid-spawn left no completion record, no
`ending_not_recorded` and a lease never released, while SIGTERM was correct, because `Signals::MAP` trapped
INT, TERM and QUIT and HUP took Ruby's default. HUP is now trapped, and ends like QUIT: a closed terminal has nobody to answer a countdown. Drive both against one
recipe: start `lain chat` with a subagent spawn parked on a hanging provider (`inject_e.rb`'s hang mode, or
a blackhole endpoint for the child), then `kill -HUP <pid>` in one run and `kill -TERM <pid>` in another.
**PASS, identically for both:** the journal holds the spawn's completion (or an `ending_not_recorded`) and
then `session_closed`, and the spawn's lease is released (the journal holds an `isolation_lease kind: kept` record for it: a researcher child now gets a `Scratch` lease that is `kept`, not a worktree, so there is no `locked` worktree to look for).
**Catches E-3 returning:** the HUP run with a `:spawn` record and no completion, or a lease still held
after the process is gone.

TERM opens the 60 s countdown first and its ending lands at `grace_expired`. HUP opens no countdown: the run is interrupted at once and the ending lands at `interrupted`, within a few seconds. Both journal the completion message and the kept lease.

A third run, with no `kill`: start `lain chat --input socket:<name>` on a terminal, send an ask a hanging provider holds, then close the terminal window (or `tmux kill-pane` on a pane running it). **PASS:** the chat is gone within 5 s, its `input-*-<name>.sock` is gone from `$XDG_RUNTIME_DIR/lain`, and the session file ends with `run_interrupted` (`reason: interrupted`) and then `session_closed`. **Catches:** a chat still listed by `ps` after 5 s, which is the 60 s window opening on a hangup. A HUP sent to a `lain input` pane alone ends only that pane; the chat stays up.

## 7 — The iteration ceiling

Drive past the loop ceiling and confirm what happens **after** it:

```bash
ruby -rjson -e 'n=0; ARGF.each_line{|l| r=JSON.parse(l) rescue next; n+=1 if r["type"]=="turn_usage"}; puts n' "$JOURNAL"
ruby -rjson -e 'ARGF.each_line{|l| r=JSON.parse(l) rescue next; puts "#{r["ts"]} #{r["type"]}" if r["type"]=="run_interrupted"}' "$JOURNAL"
```

Since T14 the ceiling bounds **one ask**, so this is now three checks and not one, and the third is
the one that was actually fatal:

1. **A long single ask still stops.** 25 model calls inside one prompt raise `Budget::Exceeded`.
   Name a vehicle that forces serial calls, such as a chain of files where each read names the
   next, under **unguessable file names** (a numbered chain lets the model skip ahead). "Call X 30 times" does not work: the model batches the calls into a few turns and the
   ceiling counts model calls, not tool calls.
2. **The stop is SAID, in one line:** `error: loop ran 25 iterations, ceiling is 25`. Round 4's
   failure rendered *nothing at all* while the HUD kept reading `idle 0s`.
   A prose tool call ends a chain early on this model (about 15 calls in a cockpit, round 28), so read `turn_usage` before calling the ceiling reached. d28-1, open: after a withheld prose call the model's NEXT reply can be the literal `(a tool call written as text was withheld)`, which lain shows as lain's own sentence and journals as an ordinary answer (`end_turn`, no `malformed_response`).
3. **The next prompt is answered normally**, on a fresh count. A per-session counter is the
   regression: it accepted every later prompt, committed it, immediately `run_interrupted` it, and
   answered nothing. `turn_usage` climbing past 25 across several prompts *while answers keep
   arriving* is the pass, not the failure — do not read a high count as a spent session.

**A refusal is not a crash**, and this is measurable rather than aesthetic. `Budget::Exceeded`
escaping its `Async::Task` used to print `Task may have ended with unhandled exception` plus 27
frames *before* the correct one-line message. T16 carries the refusal out as a value instead:
measured **2849 bytes of stderr and one warning, down to 226 bytes and none** — the same output a
clean ask produces. So size the stderr rather than eyeballing it:

```bash
lain chat ... --prompt '<the ask that exhausts the ceiling>' 2>err.txt; wc -c err.txt; command grep -c "in '" err.txt
```

Zero backtrace frames, and a byte count in the low hundreds. A kilobyte of stderr in front of a
correct message is the old shape.

## 8 — Tool bounds, in both shapes

**The house rule is never lose bytes silently, and it has two shapes on a stated boundary.**
Enumerations cap and disclose in band; whole artifacts refuse and name a narrower action. Both are
deterministic — the ceilings are constants, the decision is arithmetic — so the *text* of every
refusal can be checked with **no model call at all** through `/ruby`, and only the delivery needs a
turn.

**A tripped bound writes no journal record** (`method.md`): its only trace is a `tool_result` block
with `"is_error": true`, so use that reduction, not a record-type grep.

**Round 18 replaced the scattered per-tool constants with one table.**
`Tool::Bounds::CEILINGS` maps every result-returning tool to the same `RESULT_BYTES`, and the
number is sized to the smallest local window rather than to a model: at the worst measured
density one result is about 40% of a 32k window. Read it from the process rather than the source:

```bash
$QA/drive.sh '/ruby [Lain::Tool::Bounds::CEILINGS.values.uniq, Lain::Tool::Bounds::CEILINGS.size,
                     Lain::Tools::ReadFile::BOUND.limit, Lain::Tools::Bash::OUTPUT_BOUND.limit,
                     Lain::Tools::ListFiles::BOUND.limit]' 6 30 >/dev/null
$QA/peek.sh 6
```

Expected `[[16384], 16, 16384, 16384, 500]` — **one** ceiling, 16 KiB, over all sixteen tools, so
a whole read, a windowed read and command output are now bounded alike. Row caps are a separate
axis and are unchanged: 500 rows for a listing and for `glob`, 200 for `file_symbols`
definitions and `test_pattern`, 500 for `file_symbols` references, 20 for `web_search`. The old
figures — 256 KiB whole, 1 MiB windowed, 128 KiB of output — are what a driver will remember;
finding them is a stale binary, and a scenario line that still asserts them (§8 and §10 did until round
20) is a stale scenario.

Two consequences worth driving, because they are what the drop from 256 KiB to 16 KiB buys and
costs:

- **`bash` output is bounded while it is captured**, not measured after the fact, so a command
  that would print a gigabyte does not first buffer one.
- **`edit_file` on any file over 16 KiB now depends on §9's windows adding up.** That is not a
  side effect; it is the reason the adding-up rule exists.

### The refusing shape

Seed the sandbox and drive one turn per probe — `bash` is gated, so these also exercise the gate:

```bash
cd $QA/project
# 60-byte lines, so both files are line-structured (a one-long-line file takes a DIFFERENT
# refusal path -- see below) and their sizes are exactly the ones quoted in the messages.
ruby -e 'File.open("big.txt","w"){ |f| 50_000.times { f.write("x"*59 + "\n") } }'   # 3,000,000 bytes
ruby -e 'File.open("mid.rb","w"){  |f|  5_000.times { |i| f.write("# %04d " % i + "x"*52 + "\n") } }'   # 300,000 bytes
```

Re-verified 2026-09-12 against the built library — these are the exact strings, and **the size, the
ceiling and at least one narrower action must all be present**. The narrower-action clause
(`"outline it with ... or grep it for the lines you actually need"`) is
`Lain::Tools::ReadFile::STRUCTURAL` rendered inline rather than typed by hand here — check that
constant, not this file, when a tool is added to or removed from the structural-read set:

```bash
$QA/drive.sh '/ruby Lain::Tools::ReadFile::STRUCTURAL' 6 30 >/dev/null
$QA/peek.sh 6
```

**Corrected by round 17: the refusals name the RESOLVED ABSOLUTE path, not `./`.** The two below
used to read `./big.txt` and `./mid.rb`; match on the size, the ceiling and the advice, with `<abs>`
standing for the project directory.

```
<abs>/big.txt is 3000000 bytes, over the ceiling of 16384 -- instead, read part of it with read_file's offset and limit, or outline it with file_symbols or ast_search, or grep it for the lines you actually need

<abs>/mid.rb is 300000 bytes, over the ceiling of 16384 -- instead, read it with read_file's offset and limit (a window covering the whole file counts as a complete read, so edit_file still accepts it), or outline it with file_symbols or ast_search, or grep it for the lines you actually need

the command's output (exit status: 1) is 200000 bytes, over the ceiling of 16384 -- instead, re-run it with the output narrowed through head, tail or grep, or redirect it to a file and read one window of that with read_file
```

**Round 23: the live ceiling is 16384 on all three, and windows add up, so the `big.txt`/`mid.rb` difference below no longer
holds.** Any line-structured file over the ceiling, 3 MB and 300 KB alike, is offered the windowed advice; the live
distinction is `one.json` against `lines.json` (below). Treat the paragraph that follows as history.

`read_file`'s windowed advice is the same for a 3 MB file as for a 36 KB one ("a limit of about 201 lines fits one window") and never said how many windows were needed; the model followed it 25 windows to the ceiling, 75 calls across 3 asks (round 26, d26-2). Fixed (T66): the advice now says `this file takes about N windows of 16384 bytes` (N is the size over the window), and over 20 windows it offers a structural read first; the ceiling refusal reads `over the ceiling of N <unit>`. d28-2, open: the two figures disagree, since 184 windows of 16384 bytes and a limit of about 201 lines (about 12.3 KB at 61 bytes a line) are different window sizes, so following the line advice takes about 249 calls (`read_file.rb:598` against `:622`).

**The difference between those first two was the whole design and was worth reading twice.** The
smaller file is offered a *full-cover window* — advice that leads somewhere — because a window
covering it would itself be admitted. The 3 MB one is not, because that advice would be refused in
turn, and a refusal that names a move which is itself refused is a loop. **Both files offered the
same advice is the finding**, whichever way round.

**Bytes that are not text refuse by name too, in both tools, and neither tears the ask.** Round 17's
F88: `bash` output carrying any byte ≥ 0x80 — a valid `✅` included — died with `error: string is
not convertible to UTF-8` after the command ran, and the unanswered call it left disabled compaction
for the rest of the session (F89). *Driven 2026-09-14*, two one-turn sessions:

```
bash's stdout (exit status: 0) was not text: only its first 3 bytes are valid UTF-8, so it cannot be recorded as part of this conversation -- instead, keep only the text with `| head -c 3`, or look at its bytes with `| xxd | head`, or identify it with `| file -`

<abs>/latin1.txt is not valid UTF-8, so its contents cannot be recorded as part of this conversation -- instead, identify it with bash (`file PATH`), or look at its bytes with bash (`xxd PATH | head`)
```

and `cat` of a file holding `✅ ok` committed `✅ ok` as ordinary output. Neither session journaled
`run_interrupted`. A `run_interrupted reason=torn` whose head is a `tool_use` is F88/F89 back.

Five more things to check, because each is a way the shape can be right and the behaviour wrong:

- **No payload bytes in the refusal.** The message carries a size, a ceiling and prose. A preview
  "to be helpful" is truncation wearing a refusal's clothes; a single line of `big.txt` in the
  transcript fails this check.
- **The exit status survives the `bash` refusal.** `exit status: 1` is inside the message above.
  Losing it turns a refusal into a second failure the model cannot diagnose. Ask for a command that
  prints past the ceiling *and* fails — `head -c 200000 /dev/zero | tr '\0' x; exit 1` is enough,
  and being gated it also puts one more approval through the surface.
- **The decision precedes the read.** An oversized file must be refused from its size, not read and
  then measured. Watch for a multi-second pause or a memory spike before the refusal — either means
  the file was materialised first, which is the memory half of the claim failing quietly.
- **One enormous line is its own case, and worth TWO extra seeds, the probe and its control.** There is
  ONE ceiling now (16 KiB, `Tool::Bounds::RESULT_BYTES`), so the boundary a single line hits is
  `Tools::ReadFile::LINE_LIMIT` (16,128 bytes, the ceiling less the notice's room), and `WHOLE_BOUND` and
  `WINDOW_BOUND` (256 KiB and 1 MiB) no longer exist. Round 20 found this section still naming them and
  seeding 1.2 MB and 300 KB files whose expectations were for the old pair. Seed both shapes:

      ruby -e 'File.write("one.json", "[" + "0,"*20_000 + "0]")'            # 40,003 bytes, ONE line
      ruby -e 'File.write("lines.json", "[\n" + "0,\n"*8_000 + "0]\n")'    # 24,005 bytes, 8,002 short lines

  Both are over the 16 KiB ceiling, so an unwindowed `read_file` refuses both, and what is checked is the
  **advice**, which was measured 2026-09-30 through `Tools::ReadFile.narrower_for`.

  **`one.json` is the probe.** A newline-free file over the line limit cannot be narrowed by `offset`/`limit`
  at all, since both count lines, so every window is refused in turn. Its refusal must say so and point at a
  byte range: the distinctive fragment is `one line alone is over the 16128-byte line limit`, and it names a
  ``head -c 16384 PATH`` sized to `bash`'s own ceiling, so following the advice steps the model *down* a
  ceiling rather than into another refusal. It also offers the in-place `sed -i` route through `bash`, which
  is approval-gated.

  **`lines.json` is the control, and it is the guard against over-reach.** Its lines are short, so a window
  IS followable and the correct advice is the windowed one, with a limit sized to the file
  (`this file's first lines average about 3 bytes, so a limit of about 4096 lines fits one window`):

      read it in pieces with read_file's offset and limit, each under 16384 bytes (windows that together
      cover every line count as a complete read, so edit_file still accepts it)

  If `lines.json` gets the byte-range advice too, the fix over-reached and every many-line file over 16 KiB
  has lost its route back to being editable. **Both files offered the same advice is the finding, whichever
  way round**: the same rule as `big.txt`/`mid.rb` above.

### The disclosing shape

```bash
mkdir -p "$QA/project/many"
ruby -e 'Dir.chdir(ARGV[0]) { 1_200.times { |i| File.write("f#{i}.txt", "") } }' "$QA/project/many"
```

Ask for a listing of it (`list_files` on `many/`, or `glob 'many/*'`). The result must be 500 rows **plus one trailer naming both numbers**:

    ... capped at 500 of 1200 paths

Checks: the true count is present (`500` alone tells the model nothing about how much it is
missing); the cap is applied **after** the deterministic sort, so two runs return the same 500 rows
in the same order; and a *small* directory gains no trailer at all — a notice on an uncapped result
is as much a defect as a missing one. `grep` and `ast_search` keep their older
`... capped at 200 matches` trailer, deliberately, and must **not** have been unified into this
wording: that string is pinned by the secret-filter specs. d28-3, open: `grep` on a directory labels hits relative to that directory (`g.txt:2:...`, not `gdir/g.txt:2:...`), and the tool description does not say so.

## 9 — The windowed read, and which refusal `edit_file` gives

`read_file` takes `offset` (1-based line) and `limit` (line count), and `edit_file` now distinguishes
three reasons for saying no. **This is the pair that could deadlock**, so drive it as a sequence, in
this order:

1. `read_file` on `mid.rb` with **no** window → refused for size (above).
2. `read_file offset: 1, limit: 50` → returns lines 1–50, and *only* those.
3. `edit_file` on `mid.rb` → **must refuse, naming the window**:

       only part of /abs/path/to/mid.rb was read in this conversation's current history -- the windows you read
       do not cover every line of one version of the file, so editing it would clobber lines you never saw.
       Windows add up: read the lines you have not seen with offset and limit, or the whole file again if it
       changed, then edit

4. `read_file offset: 1, limit: <lines beyond the end>` — a window covering the whole file → the
   read is recorded as **complete**. **A single full-cover window can no longer reach the
   over-window wall**: every window is capped at 16 KiB, so the wall is reached in aggregate (several
   reads whose sum overruns the loaded window), and that is the vehicle to use. **On a 32k window this step is also round 17's F90 trigger**:
   the 300 KB window made a 330,522-byte request, and ollama truncated the prompt to 16,386 tokens
   from the front — system prompt and tools gone — while lain journaled the truncated count as 50%
   occupancy. Since 2026-09-14 lain asks ollama not to truncate, so this request is **refused**, and
   the step's expected outcome on a 32,768-token window is that refusal, not a completed read. The
   refusal is the provider's count against the context it loaded (*driven 2026-09-14* over a 160 KB
   prompt, a different vehicle for the same wall):

       error: not answered: ollama refused this prompt at 164997 tokens against the 32768-token context it loaded, so no model saw it, and it was withdrawn. Nothing older can be compacted yet, so make room with /rewind past the turn that grew it, /unpin a pinned turn, or a narrower read.

   with one `window_pressure` record (`kind: over_window`). To reach step 5 on this box, raise
   `--num-ctx` past the file (and the server's `OLLAMA_CONTEXT_LENGTH` with it) or use a smaller
   `mid.rb`. Silent truncation — `input_tokens` falling below the previous turn's with no
   `window_pressure` — is F90 back. **The per-tool ceilings are still not window-relative**, and
   that is now a ruling rather than an open decision: round 18 made them static and sized them to
   the smallest local window instead (§8). A read the tool admits can still overrun the window in
   aggregate, and the refusal above is what catches it — but a single 300 KB read no longer gets
   past the tool at all.
5. `edit_file` on `mid.rb` again → **must be permitted**. `mid.rb`'s lines are numbered (`# 0000 xxx…`) on purpose: 5,000 identical lines made every `edit_file` ambiguous (`old_string occurs 5000 times`), so the edit must name a unique line such as `# 0042 `.

**Step 5 is the deadlock guard and the reason this sequence exists.** If a full-cover window did not
complete the read set, every file over the tool ceiling would be permanently uneditable and the
only escape would be `write_file`, which overwrites whole the very file too large to read. Confirm
the read-set state directly rather than inferring it from the edit:

```bash
$QA/drive.sh '/ruby [session.read?(File.expand_path("mid.rb")), session.partially_read?(File.expand_path("mid.rb"))]' 6 30 >/dev/null
$QA/peek.sh 6
```

`[false, true]` after step 2 (it also lags: right after step 2 it read `[false, false]`, so read it after the next
tool round, round 25); `[true, false]` after step 4. Read `session.read?` only after a
**later tool round**: right after the ask whose only tool round read the file whole it answered
`[false, false]`, and after the next tool round `[true, false]` (round 22's C-5). The edit itself is
permitted either way, so the instrument lags and the behaviour is right.

**6. Several windows ADD UP, which is new in round 18 and now the ordinary path.** With the
ceiling at 16 KiB (§8), a single full-cover window is impossible for most real files, so a read
is complete when the line spans the model actually saw **cover the file between them**. Drive it:
read lines 1–50, then 51–120, then 121–end, each a separate call, and confirm `session.read?`
flips to true on the last one without any single call having covered the whole file. Spans are
merged per **file identity** (device, inode, size, mtime), not per path, and they must be
contiguous — leave a gap of one line in the middle and the file must stay incomplete. A gap that
still completes is the serious finding here: it means `edit_file` will clobber lines nobody saw.
A 600-line `win.rb` read as 1-250, 251-500, 501-600 reads `[true, false]`; a gapped twin reads `[false, true]` (round 26).

**7. A read counts only while the turn that delivered it is on the chain.** `/rewind` past the
turn whose `tool_result` carried the read and the file must go back to unread — `edit_file`
refuses again. This is the round-18 fix for a read set that outlived its own evidence:

```
you> (read mid.rb fully, across windows)
you> /rewind <past the reading turn>
you> (ask for an edit to mid.rb)   -> must refuse, naming the window
```

An edit permitted after that `/rewind` is the regression. Two shapes to check beside it: a read
whose result was an **error** never counts at all, and a read still in flight counts (it is
pending, not absent) so a round is not made impossible by its own bookkeeping.

**The refusals now name the file, by its RESOLVED ABSOLUTE PATH** -- they used to say the literal
word `path`, which told a model nothing when several files were in play. Match on the remedy and the
shape, not on a fixed string.

**The message the old behaviour gave is the thing to watch for**: `<abs path> was never read this session`
after a windowed read. That is not merely wrong, it is a loop generator — it sends the model back to
read the file, get the same window, and be refused identically. The third refusal (a masked read,
from the secret boundary) is a *different* sentence and says the situation is permanent for the
session; the three must not collapse into one wording.

## 10 — What the summarizer will pay a model to read

Two independent gates, and the point of the check is that they stay independent:

```bash
$QA/drive.sh '/ruby [Lain::Oracle::RoutedSummarizer::MODEL_THRESHOLD_BYTES,
                     Lain::Oracle::RoutedSummarizer::INPUT_BOUND.limit]' 6 30 >/dev/null
$QA/peek.sh 6
```

Expected `[4096, 262144]` — a **lower** bound (too small to be worth a model call) and an **upper**
one (too large for a model to serve). Collapsing them into one knob is the regression: they answer
different questions, and merging them silently changes which results get a free-tier summary.

**The upper bound is unreachable by construction in this tree**: every tool caps its result at
16 KiB, so no result gets near the 262144 ceiling. Check the two constants above and the independence
of the gates by reading, and drive the decline path only with a result a spec or a stand-in tool
can make large. If a tool that legitimately returns megabytes comes back, drive one large result and
check:

- the oversized result is **declined before any tier is asked** — no `oracle_answer` for it, and the
  project's own declared summarizers are not consulted either;
- the decline is counted as a **miss**, not a hit. A refusal string stored as a summary would report
  as a summary that landed, and `summary_hits`/`summary_misses` on `compaction_decision` is the only
  read on whether the fires work at all;
- **that same `compaction_decision` must also read `misses_all_size_declined: true`.** A miss below
  `MODEL_THRESHOLD_BYTES` and a miss over the summarizer's input ceiling both land in `summary_misses`,
  and the two are not the same failure — one never reaches a model call at all. This field is what
  tells a size decline from a dead summarizer: it is true only when every miss this decision counted
  was a size decline, so a `summary_misses` count with the flag `false` means something else is
  wrong;
- the result then renders as an **elision line** carrying its type, content address and byte count,
  and, for an elided round, the tool's name and the path it read.
  Silence there — a block that simply vanishes — is the failure.

## 11 — `lain up` refuses before it builds, and reports a corpse it cannot attach to

The 2026-08-06 report was "`lain up` starts and immediately crashes". What actually happened: `chat`
refused a missing API key, printed a clear line, exited 1 — and being the session's only pane, took
the **whole tmux server** down with it, so the operator saw a terminal blink once and return to a
shell. That is now covered on **two** paths, and they are different mechanisms with different
evidence, so drive them separately and do not conflate a pass on one with a pass on the other.

### 11a — the pre-flight refusal: no pane, no session, no tmux at all

`Up#create_session` runs `ChatPreflight` **first**, before `new-session`. It spawns
`<exe> chat <args>` with `LAIN_PREFLIGHT=1`, which constructs everything a chat needs and exits
without reading stdin; a nonzero exit becomes `Up::ChatRefused`, which is a `Lain::Error` and so
reaches Thor's contract — message on stderr, nonzero exit, **no backtrace**. The reasoning is worth
knowing, because it is what the check is really for: a chat this session could not run is a session
that should never have been created, and a refusal raised *after* `new-session` would strand an
empty session for the next `lain up` to reattach to.

```bash
tmux -L lain-qa kill-server 2>/dev/null
lain up "$QA/project" -- --provider anthropic --model claude-opus-5   # no ANTHROPIC_API_KEY in the sandbox
echo "exit=$?"
tmux -L lain-qa has-session -t lain-qa; echo "has-session=$?"
```

Expected: the refusal on the **operator's own terminal**, nonzero exit, and `has-session` failing
because **no session was created**. `list-panes` and `capture-pane` are the wrong assertions here —
there is nothing to capture, and a driver reaching for them will read "no server running" as the
defect rather than as the pass.

The same shape covers the other construction refusals, which is the point of doing it here rather
than only through `lain chat` in `session-and-window.md` §1 — a bad `--num-ctx` or an unknown
`--compact-strategy` now costs no pane either:

```bash
lain up "$QA/project" -- --num-ctx 0
lain up "$QA/project" -- --compact-strategy nonesuch
```

**The caveat that decides whether this section tests anything.** `ChatPreflight#call` rescues
`Errno::ENOENT` and `Mixlib::ShellOut::CommandTimeout` and degrades to a **warning**, opening the
cockpit unchecked:

    could not pre-flight the chat arguments (<reason>) -- opening the cockpit unchecked,
    so a refusal will surface in the chat pane instead

That is correct behaviour — a pre-flight that cannot run must not take `lain up` down — but it
silently restores the pre-chunk world, and the sandbox is exactly where it fires: the pre-flight
spawns `$PROGRAM_NAME`, so a shim that is not on `PATH` under `cwd`, or a cold bootsnap cache
pushing the child past `TIMEOUT` (15s, plus Mixlib's flat ~3.1s escalation), lands here. **Read the
warning lines before believing a §11a result**, and if that sentence appears, this section measured
the corpse path below and not the pre-flight one.

### 11b — the corpse report: a pane that dies faster than anyone can read it

`ChatPreflight` can only cover what `chat` will *refuse*. A pane that fails to exec, whose login
shell exits, or which crashes on the way up is discovered only by running it — so `PaneCorpse`
reads the pane back `GRACE = 0.15`s after it was handed its command and, if it is dead, raises
`Up::ChatDied` instead of attaching. The session **does** survive here, deliberately, and the
message says so:

    the chat pane exited <status> moments after `lain up` started it, so this did not attach.
    Session 'lain-qa' survives with the dead pane in it: another `lain up` attaches to it as it
    stands, `tmux kill-session -t lain-qa` clears it for a fresh start. What <pane> held:

    <the pane's scrollback>

Check three things, and the third is the one that replaced the old residual:

1. **`lain up` did not attach**, and said why on the operator's terminal — nonzero exit, no backtrace.
2. **The session is still there** with the dead pane in it, exactly as the sentence promises. An
   operator told "nothing to attach to" and then dropped into that pane by re-running `lain up` one
   command later has been misled by us, not by tmux.
3. **The refusal's first line survives.** `PaneCorpse#held` reads `capture-pane -p -S -` —
   *scrollback*, not the visible region — precisely because tmux draws its own `Pane is dead
   (status N, ...)` banner into the pane and scrolls the content up by one line. A plain
   `capture-pane -p` comes back without that first line; `-S -` still has it.

**That retires the old "the banner eats the FIRST line, always" table**, which recorded a residual on
a path that no longer reaches the operator. It is recorded here as retired rather than deleted
because the underlying tmux behaviour has not changed — only who reads around it. If a future
`capture-pane` in this section loses the causal first line again, the `-S -` has been dropped.

**The `-- --nosuchflag` probe is retired with it, and for a different reason: it no longer reaches a
pane at all.** Thor's unknown-flag error is a nonzero exit from `lain chat`, so §11a's pre-flight
catches it first and it never becomes a corpse. Multi-line retention is now 11b's business instead,
and it is `PaneCorpse#held` that bounds it: `MAX_LINES = 40` and `MAX_BYTES = 4000`, with runs of
blank rows squeezed to one so that tmux's grid padding does not spend the line budget (measured:
twenty blank rows between the cause and the banner). So drive a pane-only failure and check
the *shape* of what comes back.

**Getting into 11b at all takes care, because 11a now catches almost everything.** Anything `chat`
refuses — a bad `--api-base`, a missing key, an unknown strategy — is a nonzero exit from the
pre-flight child and never becomes a corpse. What reaches 11b is a failure the pre-flight child
does not share, and the bench already has one: launching by a **relative** path. `ChatPreflight`
expands a `$PROGRAM_NAME` containing a separator against the launch cwd, so the check passes, while
`PaneCommand` interpolates it raw and the pane exits **127** the moment its cwd differs. That
asymmetry is deliberate on the pre-flight's side and is exactly the corpse case:

```bash
cd "$QA" && bundle exec ./exe/lain up "$QA/project"    # relative $PROGRAM_NAME; pre-flight passes, pane 127s
```

(`method.md` gives the same mechanism as the reason to launch by absolute path through a shim. Here
it is being used deliberately, as the cheapest way to make a pane die without making `chat` refuse.)

The cause must be present and readable, blank-line padding must not have crowded it out, and a
program's own paragraph break should survive as a single blank line. Losing the whole body — the
report arriving with `(nothing -- it died without writing a line)` against a pane that plainly wrote
one — is the failure; that sentence is reserved for a pane that really said nothing, and
`(nothing -- tmux would not hand back the pane's screen)` for a capture that failed.

A pane that dies *slower* than `GRACE` is simply not converted into a message; `remain-on-exit
failed` still holds the corpse on screen where it can be read, exactly as before. That is a small
bound on purpose, not a compromise — only a healthy launch pays for it, and only for the remainder.

### 11c — `remain-on-exit`, which underpins both

```bash
tmux -L lain-qa show-window-options -t lain-qa:chat remain-on-exit   # -> remain-on-exit failed
```

`failed` — not `on` — is what makes holding a corpse cost nothing in the ordinary case. **A clean
exit must still close the pane.** If a normal `/quit` leaves a dead pane behind, the option has been
widened to `on` and the fix has overshot. The check needs an **attached client**; a detached test
server cannot show it. Inside a sandbox pane, `env -u TMUX lain up ... --socket S` is a working
recipe for attaching one.

**On an older tmux this whole section degrades rather than fails.** `remain-on-exit failed` needs
tmux ≥ 3.2 and the option is set best-effort on purpose: a diagnostic nicety must not take `lain up`
down. `PaneCorpse` is best-effort on the same rule — a tmux that will not answer means the check
cannot tell, and it stays quiet rather than guessing. Record the tmux version beside the result, or
neither reading can be interpreted.

## 12 — Concurrency against a one-slot server

**Why this section exists: `bench.md` records `n_slots = 1` as a precondition for "the whole class of
contention defects" and until round 6 nothing drove it.** F10 (round 3) and F26 (round 6) are the
same mechanism and were both found by accident, a round apart, because the class had a precondition
and no probe. This is that probe.

**The mechanism to look for.** Lain issues more than one model call per turn — the turn's own
request, and an **oracle** consulted about a tool result — and the second is dispatched within tens
of milliseconds of the first. On a server with one slot they serialize, the loser blocks *at the
server* with **zero bytes**, and if that wait exceeds `stream_stall_timeout` (30s) the turn is torn
down with `stalled stream: no bytes for N.Ns` on a completely healthy endpoint.

**Corrected by round 17: the oracle's call IS journaled now** — an `oracle_answer` record and a
`provider_wait` beside it — so the gap is readable from the journal as well as from the proxy. Keep
the proxy anyway: it is what separates a wait at the server from a slow model. **And the ~30 s waits
round 17 read there were not contention.** They were F95: under `LAIN_NUM_BATCH=2048` the summarizer's
request dropped the chat's `num_batch`, so ollama reloaded the runner at `-b 512` for the oracle and
back at `-b 2048` for the next turn (29.4 s against 1.6 s without the variable). Since 2026-09-14 a
secondary call on the chat's own model carries the chat's `num_batch`/`num_ctx`, visible in its
`request_sent.extra`; a different model (the secret oracle's `qwen3:4b`) gets none. So before reading
a `provider_wait` as starvation, check the runner did not reload — `method.md`'s runner-argv read — and
check the tier request's `extra`. *(Prediction, not yet driven.)*

### The instrument

A **logging pass-through proxy** — forward to the real endpoint, and record start / first-byte / end
per upstream request. `$QA/proxy.rb` ships with the sandbox. Point `--api-base` at it:

```bash
ruby "$QA/proxy.rb" "$QA/records/proxy.log" &     # listens on 127.0.0.1:21434
lain up "$QA/project" -- --provider ollama --model qwen3-coder:30b --api-base http://127.0.0.1:21434
```

Then drive a turn whose tool result is large enough to summon the oracle. A failing compile is
reliable (`cargo build 2>&1 | head -40` against a crate that does not compile); so is any `bash`
call returning tens of KB.

### What to read, and what each reading means

```bash
command grep -E 'START|FIRST-BYTE' "$QA/records/proxy.log"
```

- **Two `START`s within ~50ms** is the dispatch shape. One is journaled, one is not.
- **Count the proxy's `/api/chat` requests against the journal's `request_sent` and `oracle_answer`
  together.** Round 6 measured **8 against 7** when the oracle's call was unjournaled; the internal
  call is on the record now, so a surplus over the two counts together is a call still hidden.
- **`FIRST-BYTE` minus `START` for the journaled request is the starvation.** Round 6 measured
  **35.8s** and **64.8s** on a healthy resident model. Anything over `stream_stall_timeout` will have
  torn the turn down; correlate with `run_interrupted` in the journal.

### Two controls, because both innocent explanations are plausible

Neither is optional — a starvation reading without them is a guess, and round 6 nearly filed the
wrong cause twice.

1. **It is not prefill.** Time an *uncached* prompt of comparable size end to end. Generate it
   freshly so no prefix cache can cover it, and **pass no options the resident runner disagrees
   with** (see `method.md` on `num_batch` manufacturing a reload). Round 6: 36,622 bytes, **9.3s**.
2. **It is not the stall clock arming before the first byte.** `FaradayHandlers`' class doc says the
   clock arms on the first tick and not before, so a slow *first* byte must be exempt. Drive it: a
   proxy variant that holds the first response byte for 40s must produce **no stall** and a normal
   answer. Round 6 measured 42.6s wall and a clean reply — the documented split holds, which is what
   proves the tear-down is queued/mid-stream silence rather than a timing bug.

**A clean run here is a real result and worth recording as one** — it means either the concurrency
is gone or the server has more than one slot. Record `-np` from the runner's argv beside the
reading, because this whole section is void on a multi-slot box.

### 7b: a skill's allowance lasts for the run *(round 3)*

**Status:** written 2026-11-04 from the code at HEAD (`middleware/skill_dispatch.rb`, `agent/accounting.rb`,
`telemetry/run_allowance.rb`, `cli/resume.rb`, `budget/table.rb`). Not yet driven. §7's "25" is now the default row of the
budget table; a fresh chat starts under that row (25 unless the project sets another), not under a fixed constant.

1. Run a skill the table names (`/plan-epic`, 60 by default): that ask runs under 60, and the journal holds a `run_allowance`
   record with `iterations: 60`.
2. Interrupt it (Ctrl-C) and send a plain line, or an unnamed skill: the re-ask keeps 60, since a plain line or an unnamed skill
   grants nothing. Run a different named skill: its row replaces the last grant, journaled again.
3. `lain chat --resume <session>`: the newest `run_allowance` is read back and the resumed chat starts under it, not under 25.
   **Wrong looks like:** the re-ask after an interrupt dropping to 25, or a resumed chat that forgot the grant.

## 13 — Bash on a box that cannot build the sandbox *(sandbox arm)*

**Status:** written from the code in `sandbox/gap.rb`, `sandbox/exec.rb` and `cli/wiring/toolset_build.rb`. Not yet driven. This
box has no AppArmor userns sysctl, so the refusal is specced with a probe double only; drive it on an Ubuntu 24.04 guest, where
`kernel.apparmor_restrict_unprivileged_userns=1` is the default.

1. `lain chat --boundary sandbox` on the guest with no `boundary` verb: ask the model to run `echo hi`. The call is refused
   naming `lain doctor` and both fixes (the sysctl, an AppArmor profile granting `userns` to bwrap), and nothing ran. In-process
   tools (`read_file`, `grep`) keep working.
2. Add `boundary host_ask: true` to the user's config.rb and repeat at a terminal: each bash call parks to you with one sentence
   showing the whole command and saying it runs unsandboxed and why. Allow runs it, and its stderr ends with
   `[ran: unsandboxed, no limits; no user namespaces]`; deny
   refuses it.
3. Put the same verb in the project's `.lain/config.rb`: loading refuses it, naming the user's config.rb.
4. Run headless with `--human remote` and `host_ask: true`: the call is refused, nobody is asked, because a phone cannot say
   "unsandboxed".
5. Apply the fix (`sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0`) and repeat 1: bash runs under bwrap, and the
   park row names the sandbox again.
   **Wrong looks like:** a call that ran bare with no park, or a park row that still says the call is sandboxed.
