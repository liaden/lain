# Debugging notes: the local ollama arm

Running log for the `--provider ollama` arm's serving stack. Same shape as
`docs/devs/debugging-nvim.md`: symptom → diagnosis → fix, newest at the bottom.

## 2026-07-16: first full `chat --provider ollama --nvim` e2e: the second turn never returns

**Symptom.** First end-to-end run of the whole stack (`lain chat --provider ollama --nvim
<sock>`, qwen3:4b, prompt: "read README.md and summarize it in a sentence"). Turn 1 behaves:
the model issues the `read_file` tool call, the result journals, `lain://request` renders it
live. Turn 2, the request carrying the ~22.5KB README as a `tool_result`, never comes back:
20+ minutes, no response event in the journal, llama-server pinned at 100% CPU with 1h43m of
accumulated CPU time before we killed it.

**Diagnosis 1, the brew ollama is CPU-only.** `ls
/home/linuxbrew/.linuxbrew/Cellar/ollama/*/libexec/lib/ollama/` shows *only*
`libggml-cpu-*.so` variants, no `vulkan/`, no `cuda_*/`, no ROCm. The homebrew formula
simply doesn't build GPU backends, so no environment variable can help; `/api/ps` reporting
`size_vram: 0` was the tell. Everything ran on 8 CPU cores at ~8–20 tok/s.

Diagnosis 2, `num_ctx` defaulted to 4096 and truncated silently. The README alone is
~6–7k tokens; ollama loaded the model with a 4096 context (`ollama ps` CONTEXT column) and
llama-server's `--context-shift` silently evicted prompt tokens to cope. For a correctness
bench, silent truncation is poison, the model answers about a prompt it never fully saw,
and nothing in the journal says so. `Provider::Ollama` already honors `num_ctx` through
`Request#extra` (`Encoding::SAMPLER_KEYS`), but `exe/lain` exposes no flag for it;
follow-up below.

Diagnosis 3, the GPU was ready the whole time. The box has an AMD RX 5700 (Navi 10).
ROCm does not officially support gfx1010, but Mesa's RADV Vulkan driver sees it as a
conformant 1.4 device (`vulkaninfo --summary`), and llama.cpp's Vulkan backend is mature.

Fix. Replace the brew server with the official release build, which ships the Vulkan
backend, and quantize the KV cache so 32k of context still fits in 8GiB of VRAM:

```sh
brew services stop ollama          # also deletes the brew systemd user unit
# official v0.32.1 tarball (assets are .tar.zst now; ollama.com/download/*.tgz 404s)
mkdir -p ~/.local/opt/ollama && cd ~/.local/opt/ollama
curl -fLO https://github.com/ollama/ollama/releases/download/v0.32.1/ollama-linux-amd64.tar.zst
tar --zstd -xf ollama-linux-amd64.tar.zst && rm ollama-linux-amd64.tar.zst

OLLAMA_VULKAN=1 OLLAMA_CONTEXT_LENGTH=32768 \
OLLAMA_FLASH_ATTENTION=1 OLLAMA_KV_CACHE_TYPE=q8_0 \
  ~/.local/opt/ollama/bin/ollama serve
```

The KV settings decide whether the model fits: at 32k with f16 KV the footprint is
7.6GB against 6.3GB free VRAM, ollama splits 26%/74% CPU/GPU, and decode crawls at ~20
tok/s. With `q8_0` + flash-attn the same 32k fits at 5.2GB, `ollama ps` reports **100%
GPU, and decode hits ~85 tok/s** (the brew build's own llama-server flags used q8_0
KV too, so this parity is deliberate).

Result. The identical e2e turn (tool call, full README as tool_result, final answer)
completes in 56 seconds wall clock (vs. never, on CPU). Journal shows the whole loop
(2× `request_sent`, per-request `turn_usage`, 4 turns); all 4 `lain://` buffers render,
`lain://timeline` reading `user → assistant (thinking, tool_use) → user (tool_result) →
assistant`.

Gotchas found on the way:

- Restart race. A second interrupt makes `ollama serve` terminate *immediately*, but a
  server draining a runaway generation holds :11434 for many seconds after the first
  signal, a new serve started too eagerly dies on bind. Wait for the port to actually
  free (`ss -tln | grep 11434`) before restarting.
- qwen3:4b thinking spirals. On trivial prompts the model can burn thousands of
  thinking tokens (2,900 tokens deep on "say hello in 3 words" before we killed it).
  For raw API pokes, cap with `options.num_predict`; in lain, `--max-tokens` is the
  backstop. Bench arms should treat unbounded thinking as part of the cost distribution,
  not noise.
- Durability. `brew services stop` removed the autostart unit; the official build
  currently runs as a manual background process. If it should survive reboots, mirror the
  old unit as `~/.config/systemd/user/ollama.service` with the env vars above in
  `Environment=` lines.

Follow-ups for lain proper:

- `exe/lain chat`/`bench record` could take `--num-ctx`, threading `Request#extra["num_ctx"]`
  (the encoding already supports it). Better: `Provider::Ollama` could *refuse or warn*
  when a request it is about to send exceeds the server's context, silent truncation is
  exactly the kind of harness-induced variance the bench exists to catch.
- Ruby 4's `IO::Buffer is experimental` warning (from `journal.rb:139`) leaks onto the chat
  TTY. It is the interpreter talking, not an output-discipline violation, but it smears
  the frontend's screen, suppress with `Warning[:experimental] = false` in `exe/lain`.


## 2026-08-14: GPU upgrade (RX 5700 → RX 7900 XTX): full serving-stack characterisation

**Context.** The card changed from Navi 10 (8GiB, ROCm-unsupported, Vulkan-only) to **Navi 31,
24GiB**, reported by Vulkan as `AMD Radeon RX 7900 XTX (RADV NAVI31)`. Server rebuilt on
**v0.32.12**; model store moved to the 4TB NVMe (`OLLAMA_MODELS=/mnt/nvme/ollama/models`), which
also frees the 88%-full root disk. Harness: `bin/bench-ollama-gpu` (see § *Reproducing this*).

Read § *How these were measured* before trusting or extending any number here. The headline
finding is a measurement artifact that survived 3 rounds of self-review, and the same trap
is waiting for the next person.

### The `num_batch` default costs up to 3x decode and 8x prefill

Ollama passes `-b 512` to llama-server explicitly, overriding llama.cpp's own default of 2048.
Raising it is not tuning past upstream; it is undoing an override.

> **Corrected 2026-09-26: the number here was wrong and the conclusion stands.** The launch line
> reads `-b 1024`, probed directly on 0.32.12 and 0.34.4; see the 2026-09-26 entry. The override
> is real and still undercuts llama.cpp's 2048, so every measurement below stands (they compare
> request values, not the launch default), only the figure `512` was never right. Left in place
> rather than rewritten, because this is a dated log of what was believed and measured then. On Vulkan it is the single
biggest setting on this box, and it moves *both* phases:

| model | arch | decode @512 | decode @2048 | prefill @512 | prefill @2048 |
|---|---|---|---|---|---|
| `qwen3:4b` | 4B dense | 150.3 | 164.4 | 680 | 2,820 |
| `qwen3-coder:30b` | 30B MoE, 3B active | 118.4 | 128.8 | 340 | 2,222 |
| `qwen3.8:27b` | 27B dense (`qwen35`) | 23.1 | 65.2 | 89 | 577 |
| `muse-glimmer:30b` | 30B dense | 34.7 | 39.0 | 78 | 663 |

Vulkan, `num_ctx=32768`, KV `q8_0`, 7,496-token prompt for prefill, 300-token generations for
decode, medians of 3+ reps. **Pass it per request (`options.num_batch`), there is no server-side
default for it**, so a caller that forgets gets 512.

`qwen3.8:27b` is the one to notice: 23 → 65 tok/s, a 2.7x swing on decode alone, verified
interleaved (512: 23.1, 23.4 / 2048: 63.5, 59.6). Batch sensitivity is strongly model-dependent
and not predictable from architecture, the 2 dense 30B-class models differ by 2.7x and 1.1x
respectively.

**This corrected a conclusion this file previously stated.** Measured at the default batch, the
30B MoE looked 5.4x faster at decode than the 27B dense, and that was written up as "the
MoE/dense split dominates everything else." At matched, correct batch the gap is 2.0x
(128.8 vs 65.2). The MoE advantage is real; the number was inflated by ~2.7x by a config artifact
that hit the dense model hardest. Any claim below that compares models is only as good as the
batch setting it was taken at.

The trail: an HN commenter (id=49241679) reported ~700 tok/s prompt for `muse-glimmer:30b` on a
*7900XT*, a weaker card, where this box measured 78. Decode matched theirs closely (34.7 vs ~36),
which is what made the prefill gap worth chasing rather than dismissing: same model, same quant
class, same backend, one number 9x off. At `num_batch=2048` this box reads 663, landing on their
700 and closing the loop.

### Model selection for the local arm

At correct settings, Vulkan, 32k, q8_0, all fully GPU-resident:

| model | VRAM | layers | decode | prefill | verdict |
|---|---|---|---|---|---|
| `qwen3-coder:30b` | 17,524 MiB | 49/49 | 128.8 | 2,222 | the pick, MoE, tool-trained, 256k ctx |
| `qwen3:4b` | 2,376 MiB | 37/37 | 164.4 | 2,820 | fastest; the prior default, still fine for cheap work |
| `qwen3.8:27b` | 15,339 MiB | 66/66 | 65.2 | 577 | strongest dense, half the speed |
| `muse-glimmer:30b` | 15,246 MiB | 53/53 | 39.0 | 663 | slowest; per its own thread, aimed at guardrails not coding |

`qwen3:4b` went 85 → 164 tok/s on the identical model, the clean statement of the GPU upgrade
with the model held fixed, since it is the model the 2026-07 numbers were taken on.

**`nemotron-3.5-lightning:30b` does not fit and fails badly rather than cleanly.** 32.9B params
(`nemotron_h_moe`), Q4_K_M blob 23.68 GiB against ~22.5 GiB usable, the weights alone exceed
VRAM at any context length. Ollama's automatic sizing nonetheless reports `offloaded 54/54 layers
to GPU` and then wedges: GPU at 14% busy, VRAM pinned, `llama-server` in state `R` spinning on CPU,
**no log output for 40 minutes** mid-generation, and the desktop pushed into swap. Pinning below
the fit line runs (28.75 tok/s at `num_gpu=46, num_ctx=8192`, 150-token generation) but a 300-token
generation wedged again. Unusable here; the failure mode is a hang, not an error.

### KV cache: q8_0 vs f16 and the context ceiling

Prompted by an HN comment (id=49299605, `Aurornis`) warning that q8_0 KV "comes with notable drops
in performance for longer tasks." The 8GiB card forced q8_0; 24GiB makes it a choice.
`qwen3-coder:30b`, Vulkan, `num_batch=2048`, 200-token generations:

| context | q8_0 KV | q8_0 tok/s | f16 KV | f16 tok/s |
|---|---|---|---|---|
| 32k | 1,632 MiB | 127.3 | 3,072 MiB | 143.5 |
| 48k | n/a | n/a | 4,608 MiB | 56.8 |
| 64k | 3,264 MiB | 119.8 | 6,144 MiB | 40.2 |
| 96k | 4,896 MiB | 49.8 | 9,216 MiB | 24.2 |
| 128k | 6,528 MiB | 33.6 | n/a | n/a |

**Usable ceiling ~64k on q8_0, ~32k on f16**, the switch halves it. Per 1k tokens the cache costs
**51.0 MiB at q8_0 and 96.0 MiB at f16** (1.88x, not 2x: q8_0 carries per-block scales).

Two things worth keeping. At 32k, f16 is 13% faster than q8_0 (143.5 vs 127.3), quantized KV
trades decode throughput for capacity, so q8_0 buys 2x context at ~13% speed rather than being a
pure win; if the work fits in 32k, f16 wins on speed *and* on the quality concern above. And
"it loads" is not "it works": f16 at 96k reports `offloaded 49/49 layers to GPU`, allocates a
9,216 MiB cache and generates correct output, at 24 tok/s, a 6x collapse, because the cache no
longer fits and spills. Sizing by what loads without erroring picks a configuration 6 times too
slow, silently.

Compute buffers also consume VRAM and scale with `num_batch` (464 MiB at 2048, 1,856 MiB at 4096
for this model), so batch size, context length and KV precision compete for one budget.

### ROCm vs Vulkan

`/dev/kfd` is `root:render` with no ACL, so ROCm sees no device until the user is in the `render`
group (`sudo usermod -aG render,video "$USER"`; `sg render` picks it up without a logout). Until
then ollama silently falls back to Vulkan, which is also why the 2026-07 entry's
`OLLAMA_VULKAN=1` was doing real work. The ollama ROCm tarball ships `rocm_v7_2` with its own
`libamdhip64`, so AMD's `/opt/rocm` SDK is not needed. Force either backend with
`OLLAMA_LLM_LIBRARY=rocm_v7_2` / `=vulkan`; ROCm reports slightly more usable VRAM (23.9 vs 22.6 GiB).

`qwen3-coder:30b`, the one model that ran on both:

| | Vulkan | ROCm |
|---|---|---|
| decode | 119–131 | 92 |
| prefill @ ollama default (512) | 340 | 2,763 |
| prefill @ 2048 | 2,222 | ~2,100–3,000 |

**Vulkan wins decode by ~30%; ROCm wins prefill at defaults by 8x**, because ROCm is insensitive to
the `num_batch` default that cripples Vulkan. Interleaved 5-pass sweep on ROCm:

| num_batch | 256 | 512 | 1024 | 2048 | 4096 | 8192 |
|---|---|---|---|---|---|---|
| median prefill | 1,798 | 1,856 | 2,071 | 2,141 | 2,123 | 2,002 |

The 2048 setting is the optimum on both backends (4096 ties, 8192 regresses); on ROCm it is worth +15%, on
Vulkan up to 8x.

**ROCm's reliability is the problem.** `qwen3.8:27b` loads its tensors (66/66 layers, 15,339 MiB)
and then never becomes available, repeated attempts dying on `timed out waiting for llama-server
to start`, including at a 20-minute `OLLAMA_LOAD_TIMEOUT`, GPU at ~29% throughout. Model re-loads
at a new `num_ctx` fail the same way. The same model runs fine on Vulkan. **Vulkan is the default
to recommend**: faster where decode matters, starts promptly, runs every model tried. The ROCm
comparison rests on a single model, so treat "Vulkan decodes faster" as solid and "ROCm prefills
faster at defaults" as one data point.

### Thermals with no case fans

This box has no case fans, the card's own cooler is the entire solution, so this was worth
measuring rather than assuming. 196-second soak, 24,000 tokens, `qwen3-coder:30b`:

| | value |
|---|---|
| peak / final junction | 96C / 96C (plateaued) |
| peak / final VRAM (`mem`) | 92C / 92C (plateaued) |
| peak edge | 77C |
| peak power | 333W |
| peak fan | 1,751 RPM |
| throughput, 12 rounds | 124 124 127 124 124 123 125 125 125 124 126 124 |

Temperatures plateau rather than climb, ~14C below the ~110C junction throttle, with clocks
pinned at 1,249 MHz and no throughput decay. Fan peaked at 1,751 RPM, well short of its range, so
there is cooling headroom in reserve. Watch `mem`, not edge: it runs ~15C above edge at idle
and is the sensor closest to its limit. Caveat: 196s is long enough for the *card* to plateau, not
the *case*, with no case fans, ambient rises on a much slower time constant, so a multi-hour job
is untested.

### System RAM

Measured across a load of the 18GB `qwen3-coder:30b`: `llama-server` RSS 49.9 MB, system `used`
unchanged (7,007 → 6,951 MB), `buff/cache` up 746 MB. Weights stream NVMe → page cache → VRAM and
the page cache is reclaimable, so 15.9GB of system RAM is ample. RAM binds only when the model
*doesn't* fit: the nemotron wedge drove zram swap to 82% and left memory pressure at 3.1% against
the 0.35% baseline in `docs/devs/spec-suite-performance.md`, long after the process was killed.

### llama.cpp knobs outside ollama's reach

The shipped `llama-server` supports the full surface, `-ub/--ubatch-size`, `--spec-type`
(including `ngram-mod`/`ngram-cache`, which need no draft model), `--cache-reuse`,
`--no-context-shift`, each with a `LLAMA_ARG_*` env var, 130+ of them. **They do not pass
through.** Verified: with `LLAMA_ARG_UBATCH=1024` exported into `ollama serve`, the runner still
reports `n_ubatch = 512`. Ollama builds the command line itself. The reachable surface is
`num_ctx`, `num_batch`, `num_gpu`, `num_thread`, `use_mmap`, `use_mlock` via API options, plus
`OLLAMA_FLASH_ATTENTION` / `OLLAMA_KV_CACHE_TYPE` / `OLLAMA_CONTEXT_LENGTH`.

That matters because the biggest untested win is out of reach: ngram speculative decoding
self-speculates from repeated context, which is the shape of an agentic loop quoting tool results
back turn after turn. Reported effect elsewhere is large (36 → 60 tok/s via `draft-dflash` on
`muse-glimmer`, id=49241679). Testing it means driving `lib/ollama/llama-server` directly, a bench
arm, not an ollama setting. Two independent reports (id=49299605) say `--spec-draft-n-max` 2–3
beats over-drafting, so do not raise it blindly.

### How these were measured

Four traps, all of which produced confident wrong answers here first.

1. **The prompt cache fakes prefill.** llama.cpp caches by prompt *prefix*, so a repeated prompt
   reports a rate that is not a measurement: reps 2 and 3 of an identical 7.5k-token prompt read
   **393,042 and 423,914 tok/s**. Only rep 1 was real. Every prefill prompt must carry a unique
   leading nonce, which invalidates the whole cache and forces genuine work.
2. A blocked sweep lies; interleave it. Sweeping all reps of one `num_batch` before moving to
   the next gave a 1.7x spread within a single value (2,154 vs 3,661 at nb=2048), wider than
   the difference between values, with rep1 systematically below rep2. Cycling the values
   round-robin spreads warm-up and ambient load across all of them instead of concentrating it on
   whichever ran first. This is the same failure `docs/devs/spec-suite-performance.md` documents for the
   spec-worker sweep.
3. "Loads" is not "works", and neither is "offloaded N/N layers". Both nemotron (wedged at
   54/54) and f16-at-96k (6x slow at 49/49) reported full offload. The layer count describes intent,
   not residency. Score on the tok/s curve.
4. One config change can invalidate a cross-model conclusion. The MoE-vs-dense ratio moved from
   5.4x to 2.0x on a single setting. Before comparing models, verify the setting is optimal *for
   each of them*, batch sensitivity ranged from 1.1x to 2.7x across 4 models here.

Two smaller ones: `jq` fails on generated text containing raw control characters, so extract timing
fields with `grep -oE '"eval_count":[0-9]+'` rather than parsing the whole response; and ollama
respawns a killed `llama-server` for any queued request, so stop `ollama serve` first when
aborting a run or the runner comes straight back.

On precision. Run-to-run spread is roughly ±2% once the config is right: `qwen3-coder:30b`
decode at `num_batch=2048` read 127.1–132.0 across 7 samples in 3 sessions, median 128.8. So a
difference under ~5% is noise here and should not be reported as a result, which is also why the
`num_batch` effects above (10%, 170%, 650%) are safe to call, and why the ROCm 2048-vs-4096
distinction (2,141 vs 2,123) is not.

### Reproducing this

`bin/bench-ollama-gpu` carries every harness used above as subcommands, `decode`, `prefill`,
`batch-sweep` (interleaved), `kv-ceiling`, `thermals`, `summarize`. Raw NDJSON from this run is not
committed; the tables above are the record. Run `bin/bench-ollama-gpu --help` for usage. The
recommended serving config, with its reasoning, is in `/mnt/nvme/opt/ollama-env.sh`.

## 2026-08-17: the num_batch prefill gap is unreconciled, and the arm bench methodology changed

Two records for anyone about to trust a number from this file or from a recorded arm sweep.

### The `num_batch` prefill claim: 6.5x above, 1.31x in the POC

The § *headline* table above measured `qwen3-coder:30b` prefill at 340 → 2,222 tok/s (6.5x)
going from `num_batch=512` to `2048`, Vulkan, `num_ctx=32768`, KV `q8_0`, a fixed 7,496-token
prompt, medians of 3+ interleaved reps (§ *How these were measured*).

The 2026-08-15 manual integration POC measured the same model on the same axis, on the same box
and the same ollama build, and got 1,201/1,194 → 1,578/1,562 tok/s (1.31x), 2 reps with
distinct random-nonce prompts (trap 1 above: a repeated prompt hits the prompt cache and fakes
the rate), both replicating each other.

| source | num_batch=512 | num_batch=2048 | ratio |
|---|---|---|---|
| this file, 2026-08-14 (`bin/bench-ollama-gpu prefill`) | 340 tok/s | 2,222 tok/s | 6.5x |
| 2026-08-15 integration POC (2 reps, distinct prompts) | 1,201 / 1,194 tok/s | 1,578 / 1,562 tok/s | 1.31x |

Same model, same axis, same box, same build, and even the *baselines* disagree by ~3.5x before
either ratio is taken. This is an open discrepancy, not a correction of either number. Neither
run is known to be wrong, so neither is overwritten and the 2 are not averaged. Candidates
nobody has checked yet: prompt length/shape (this file's harness pins a fixed 7,496-token prompt;
the POC's prompts were not built by that harness), a `num_ctx` difference at request time, KV
cache state left over from a prior run on the same server process, or genuine drift in `ollama
serve`'s behavior between the 2 sessions. Whoever picks this up next should re-run both
harnesses back to back, interleaved, against the same warm server, before trusting either figure
for a decision.

### Arm bench methodology changed: `DualLedger` now settles on its own ledger, not the grader

`Arm::DualLedger` used to run its outer loop until the grader passed, which handed that one arm
an oracle its controls (`SingleThread`, `OrchestratorWorker`) never got, a cross-arm score
comparison then measured protocol rather than strategy, and an ungradeable task burned the whole
step ceiling in model calls (measured pre-change: 18x the controls' tokens on one ungradeable
task, 2,546 vs 141/162). As of this chunk it settles on its own ledger's progress reading
instead, the outer loop stops when the ledger stalls out with its rewrite already spent, or
`max_steps` binds, and the grader is asked exactly once, at the end, for the `Run`'s grade,
same as the other 2 arms. The run's terminal state is now journaled rather than inferred:
`:stalled` (the ledger dried up for good) vs `:done` (the step ceiling bound first, which is
not the same claim as "finished healthy").

Three consequences for anyone reading numbers recorded before this date against numbers recorded
after it. They are not the same measurement:

- **Grader calls per dual-ledger run:** every outer step under the old protocol (up to
  `DEFAULT_MAX_STEPS`, 6) → exactly 1 now.
- **Token cost per run drops accordingly**, no more oracle-chasing on tasks the grader never
  passes, but the arm still spends more than its controls: `bench/cli.rb`'s live-cost warning
  now says the dual-ledger arm asks the provider roughly `DEFAULT_MAX_STEPS` (6) times on
  essentially every task (its ceiling is the typical case now, not the worst one), so a live
  `bench arms` run should be budgeted at roughly 5x a control arm's cost.
- The sweep report's disclosure changed. `Bench::ArmSweep::Report` used to say single-thread
  and dual-ledger produce identical grade *and token* rows under the offline mock replay, with
  the difference visible only in the replans/stalls metric. That is now false: the grade rows
  still tie (an artifact of prompt-keyed replay, not a finding, see the report's own `NOTE:`
  text), but the token rows separate by about 5x (`recordings.yml`: single-thread 998 vs
  dual-ledger 4,990). Read the current `NOTE:` block at the top of any `arm sweep` report, or
  `lib/lain/bench/arm_sweep/report.rb`'s `NOTES` constant, for the live wording rather than
  trusting a copy made before this entry.

Any arm-sweep table recorded before 2026-08-17 should be treated as pre-methodology-change and
re-run, not compared directly against new output.

## 2026-08-24: there is a second ollama arm now, and this file is not its log

`--provider ollama-cloud` dials `https://ollama.com` through the same `Provider::Ollama` class,
picking an `Ollama::Deployment.cloud` instead of the `.local` this file has always meant. The wire
is byte-identical, so everything above about the *protocol* still applies to both arms. Nothing
above about the *serving stack* does, `num_batch`, `num_ctx`, the KV-cache tier, ROCm vs Vulkan,
thermals, the GPU generation: none of it is ours on the cloud arm, and none of it is observable
from here.

**The cloud arm's record is [`references/ollama/cloud.md`](../../references/ollama/cloud.md)**, which is
a different kind of document from this one, it is what a live paid subscription returned on the
wire on 2026-08-24, method and request counts stated, rather than a debugging narrative. Go there
first for anything cloud-shaped. The 3 findings most likely to send someone hunting a local
cause for a remote behaviour:

- **`temperature 0` does not reproduce.** Three warm same-seed runs, 3 distinct completions.
  This is not the first-run-after-load divergence documented above and it is not fixed by warming
  the model, there is no model of ours to warm. The cause is not established; a batching
  hypothesis was raised and then retracted, because the `thinking` channel came back byte-identical
  across all 4 runs while only `content` diverged, which is not what a batch-composition effect
  would do. What is established is the observation, and it is enough: **the cloud arm is not a
  reproducible bench arm.**
- A 429 is concurrency-shaped, not a token bucket. Five headers appear on a refusal and on no
  success: `x-ratelimit-max-concurrent` (4 on the measured plan), `x-ratelimit-active`,
  `x-ratelimit-queue-limit` (15), `x-ratelimit-queued`, and `retry-after` in integer seconds;
  there is no reset header of any kind. faraday-retry already honours `Retry-After` untouched, so
  a 429 is retried rather than surfaced. The header *names* are the durable finding; the numbers
  are one plan on one date, and are inferred to be plan-dependent.
- A cloud response is narrower than a local one. `load_duration`, `prompt_eval_duration` and
  `eval_duration` are all absent, `total_duration` comes alone. Anything decoding cloud responses
  must not reach for the sibling duration fields, and there is no cached-input field to read.

`/api/ps` has no meaning on this host (there is no resident runner to report), and `/api/show`
answers but returns the weights' trained maximum, not a served window, so it is the right
source for a `--num-ctx` refusal and must never become an occupancy denominator.

## 2026-09-26: upgrade to 0.34.4: mostly faster, 2 dense models regress hard, and the documented `num_batch` default was never right

**Context.** `/mnt/nvme/opt/ollama-0.34.4` (Vulkan + CUDA, no ROCm) is now the default build;
`ollama-env.sh` on `PATH` selects it. `/mnt/nvme/opt/ollama-0.32.12` (keeps `rocm_v7_2`) stays
installed side by side, sharing the model store, and is the rollback: source
`ollama-env-0.32.12.sh` and restart `ollama serve`. There is no systemd unit on this box, so
`sudo systemctl start ollama` is not the way in, and `~/.local/opt/ollama/bin/ollama` is the
stale 0.32.1 client from the 2026-07-16 entry above, not on `PATH` any more. Full comparison,
harness and raw tables:
`planning/specs/local-models-multimodal-qa/UPGRADE-ollama-0.34.4.md`.

**The `-b 512` default this file and `docs/users/providers/ollama.md` stated was never right.**
Sending no `num_batch` launches llama-server at `-b 1024` on both 0.32.12 and 0.34.4, probed
directly off the launch line, not inferred from throughput. The § *headline* measurements above
(340 → 2,222 tok/s at `num_batch=512` vs `2048`) are unaffected: that sweep set
`options.num_batch` explicitly on every request, so it measured 512-vs-2048, not the default.
Only the framing sentence claiming a flagless request gets 512 was wrong.

GPU contention can look exactly like a build regression. The first side-by-side prefill runs
showed 0.34.4 roughly halving, reported as a regression, until a re-run on an idle GPU (nothing
else drawing the card) showed 0.34.4 faster: `qwen3:4b` prefill 3,169/3,173 → 3,958/3,983
tok/s (+25%), decode level. The contended numbers survived 2 repeat runs because whatever was
drawing the GPU (a game, on this box) persisted across both, repetition proved stability, not
validity. The probe harness has no guard for this: it only flags *another ollama model* as
contention, so nothing here notices a game, a compositor or a browser on the card.

Two large dense models regressed for real, and it is architecture-shaped. `qwen3.8:27b`
prefill 702 → 196 tok/s (-72%) and `muse-glimmer:30b` 813 → 158 tok/s (-81%), both reproduced
alone on an idle GPU. Every MoE model in the sweep gained instead (`qwen3-coder:30b` +36%,
`north-mini-code-1.0` +38%), and so did the small dense `qwen3:4b`. Only the 2 *large* dense
models lost, consistent with a llama.cpp/Vulkan change in the dense matmul path, not a general
regression, and worth re-checking before recommending either model on 0.34.4.

`lfm2.5` stopped separating its reasoning. On 0.34.4 the `<think>` trace arrives inside
`content` instead of the `thinking` field, so nothing that parses `content` as an answer gets
one, QA accuracy 78% → 0%, code reviews 4/4 → 0/4 parsed. The model did not get worse; its
output stopped being separated. `lfm2.5` is unusable here until its template or parser is fixed,
and no upstream issue names this yet.

What the upgrade fixes. The `eval_count` anomaly from a `format` + thinking request (it used
to report `eval_count 40` against ~1.5k characters of thinking, undercounting cost 10-100x) is
gone, 0.34.4 counts thinking tokens. `/api/show` now advertises a per-model `thinking`
capability.

What it does not fix. `format` + `tools` still silently drops the tool call with no error
(ollama issue #13750, still open), lain's refusal guard (`Encoding#refuse_format_with_tools!`)
is still required. `qwen3-coder:30b` still emits about half its tool calls as literal
`<function=...>` text rather than a native `tool_calls` entry; that is the model's template in
the ollama library, not the server version.


## 2026-11-26: the patched llama-server on the 27b

**Symptom.** On ollama 0.34.4 (Vulkan) the 27b prefills at 223 tok/s, so a 7.5k prompt waits
about 34 s for its first token, and a prompt past about 15k tokens kills the request:
`decode() failed: vk::Queue::submit: ErrorDeviceLost`, which the client sees as an HTTP 500 or an
empty reply, 3 attempts out of 3. The 30b has no such problem. The question was whether the
patched llama.cpp build in
[`llama-cpp-rdna-boosts`](https://github.com/stew675/llama-cpp-rdna-boosts) fixes the 27b, and
whether heat or the power cap skewed any of it.

**Diagnosis.** It does fix the 27b. Same box, same GGUF blobs (ollama's, mounted read-only),
same context (32,768), flash attention on and a q8_0 KV cache. Prefill is 5.3x ollama's
(1,188 vs 223 tok/s at 7.5k), and 30k works at 1,045. The report is
`planning/rdna-boosts-research-2026-11.md`; its raw data and logs are under
`planning/rdna-boosts-research-2026-11/`, and its tuning round under `.../sweep/`
(`results-sweep.md`).

First spike, 2 interleaved rounds, medians in tok/s with the spread, `(max - min) / median`, in
brackets. A is ollama Vulkan, B is the stock `llama-server` that ships inside ollama
(Vulkan), C is the rdna-boosts ROCm image, all at `-ub 512` (from `results.md`):

| | A: ollama Vulkan | B: stock llama-server | C: rdna-boosts ROCm |
|---|---|---|---|
| 30b prefill 7.5k | 3,432 (1%) | 2,881 (3%) | 3,991 (19%) |
| 30b prefill 30k | 1,599 (8%) | 1,169 (3%) | 2,118 (2%) |
| 30b decode | 132 (2%) | 161 (2%) | 175 (22%) |
| 30b decode, repetitive | 129 (1%) | 158 (2%) | 170 (15%) |
| 27b prefill 7.5k | 223 (5%) | 239 (0%) | 1,188 (5%) |
| 27b prefill 30k | fails | 221 (2%) | 1,045 (2%) |
| 27b decode | 68.9 (11%) | 16.1 (1%) | 41.8 (4%) |
| 27b decode, repetitive | 106 (1%) | 16.2 (1%) | 41.9 (2%) |
| 27b decode, C with MTP | | | 76.0 (7%) |
| 27b decode repetitive, C with MTP | | | 108 (0%) |

"Repetitive" is a chat that quotes a 1k-token Ruby file and asks for it back with 1 edit. The
wide C spreads on the 30b are a warm-up rep (the first rep of every fresh C session read about
3,250 against about 4,000 for the rest) and one 138 tok/s decode rep in the first of the 2 rounds; the second read
174 to 175. On the 27b, B decodes at a quarter of A because ollama serves that model's `qwen35`
architecture through its own engine, so B is not a control for "ollama vs llama-server" there.
With n-gram speculation B reached 256 (30b) and 36.8 (27b), and C 410 (30b, 50% spread)
and nothing usable on the 27b (see the hang below). Treat the n-gram figures as an upper bound:
the first round repeated one prompt and the n-gram map learned its own earlier output.

The sweep tuned the 27b alone, 3 reps a cell (2 for prefill 30k), every session started on a
quiet box. These cells are the sweep's (`results-sweep.md`), and where it differs from the first
spike by more than rounding the sweep's figure is the one used:

| 27b, tok/s | prefill 7.5k | prefill 30k | decode | decode, repetitive |
|---|---|---|---|---|
| A: ollama, 3 control sessions | 222 / 218 / 224 | fails | 68.7 / 68.3 / 69.0 | 106 / 105 / 106 |
| C `-ub 512`, start of sweep | 1,193 | 1,052 | 42.0 | 42.1 |
| C `-ub 1024` | 1,278 | 1,139 | 42.2 | 42.0 |
| C `-ub 2048` | 1,304 | 1,157 | 42.0 | 41.9 |
| C `-ub 4096` | 1,287 | 1,144 | 41.9 | 42.0 |
| C `-ub 8192` | 1,264 | 1,114 | 41.8 | 41.9 |
| C `-ub 2048` on `rocm-7.14.1` | 1,267 | 1,144 | 42.5 | 42.3 |
| C `-ub 2048` + MTP depth 3 | 1,206 | 1,101 | 77.7 | 108 |
| C `-ub 2048` + MTP depth 3 on `rocm-7.14.1` | 1,240 | 1,090 | 77.4 | 109 |
| C best: `-ub 2048`, MTP depth 5, `--spec-draft-mtp-vocab 65536` | 1,244 / 1,239 | 1,097 | 75.4 / 80.2 | 128 / 128 |
| C `rocm-7.14.1`, MTP + n-gram flags (combo) | | | 67.7 | 136 |
| D: llama.cpp-rdna3, q4_0 KV, MTP | 1,182 / 1,178 | 1,101 / 1,099 | 82.7 / 75.6 | 106 / 106 |
| D with q8_0 KV (our serving setting) | 131 | 127 | 80.0 | 119 |
| D without MTP | 1,217 | 1,149 | 28.5 | 27.9 |

Paired figures in a row are the sweep's 2 rounds, first / second. The control sessions at the start and end
of the sweep agree within 2%, and with the first spike.

**The 27b result.** The best C reads 1,239 to 1,244 tok/s prefill at 7.5k, 1,097 at 30k, decode
75 to 80, 128 on repetitive text, and 20,527 MiB on the card (the research reports it as about
20.5 GiB; the figure includes about 1.8 GiB the desktop holds). Without MTP, C decodes at 42 against ollama's 69, so MTP is what
brings decode level with or above ollama. On the 30b the patched build wins by 16 to 33% on
prefill and 33% on decode, but ollama's 132 tok/s is already fast and `draft-mtp-adaptive`
aborts at start on it ("context type MTP requested but model doesn't contain MTP layers"), so
the 30b stays on ollama.

**Fix: the serving recipe.** One container beside ollama, for the 27b only, started by
`bin/llama-rdna start`. `bin/llama-rdna stop` stops it and `bin/llama-rdna status` reports it. A
`switch` subcommand that frees the card from ollama first is not built yet. Until then, stop the
resident ollama model by hand: 2 large models do not fit at once (the 27b with MTP uses 19,311 MiB
of the card's 24 GiB), and `start` refuses while the card is held. The argv, from
`Lain::LlamaRdna::Container#run_argv`, with `<models>` the ollama models dir and `<blob>` the
model layer of the `qwen3.8:27b` manifest:

```bash
podman run -d --pull=never --label lain=llama-rdna \
  --log-driver k8s-file --log-opt max-size=10m --name rdnaboost --network=host \
  --device /dev/kfd --device /dev/dri --group-add video \
  -v <models>/blobs:/models:ro \
  ghcr.io/stew675/llama-cpp-rdna-boosts:server-rocm-10.2-v18-919794500-r366 \
  -m /models/<blob> \
  -c 32768 -fa on -ctk q8_0 -ctv q8_0 -ngl 99 -np 1 \
  --port 8099 --host 127.0.0.1 --no-webui -b 2048 -ub 2048 \
  --spec-type draft-mtp-adaptive --spec-draft-n-max 5 --spec-draft-mtp-vocab 65536
```

Why each flag that differs from the fork's defaults is there:
- **`-ub 2048`.** Adds about 9% to prefill over 512 (1,304 vs 1,193 at 7.5k), and 30k gains
  about 10%. `-ub` 1024 to 4096 sit within each other's 3 to 9% spread, and 8192 is no better
  and costs 1,426 MiB more VRAM than 2048 (20,601 vs 19,175 MiB). The tripling that issue
  [#368](https://github.com/stew675/llama-cpp-rdna-boosts/issues/368) reports for `-ub 8192` on an R9700
  does not show on this card.
- **`--spec-draft-n-max 5`.** Ties depth 3 on ordinary decode and wins on repetitive text (119
  vs 108 at `-ub 2048` without the vocab flag).
- **`--spec-draft-mtp-vocab 65536`.** Repetitive decode 119 to 128; ordinary decode is within
  noise. Verification is untouched, so accepted tokens cannot change. A subset of 32768 lowers
  acceptance (0.54 vs 0.61).
- **`--spec-type draft-mtp-adaptive` alone.** No `ngram-mod`, see below.

The rest is not tuning. `-d` returns the container ID and leaves no client process to kill the
server by accident. `--pull=never` makes a missing pinned image fail instead of fetching
whatever a tag now names. The label is how `stop` and the next `start` recognise the container
as theirs. `GGML_CUDA_RMS_NORM_VEC=1` had no effect (77.0 / 129 / 1,209 vs 75.4 / 128 / 1,244)
and is not set. Load takes 15 to 17 s, and no `HSA_OVERRIDE_GFX_VERSION` is needed.

**The MTP-only decision.** The README's flags, `--spec-type draft-mtp-adaptive,ngram-mod`
(`--spec-draft-n-max 9`), decoded 56 tok/s once on 10.2, then the identical second request ran
over 340 s at 96% GPU for 300 tokens, and the driver was killed. MTP alone ran 12 of 12 reps
clean. The same combo ran clean on `rocm-7.14.1`, 3 of 3 decode and 3 of 3 repetitive, but at 68
tok/s on ordinary text (against 77 to 80 for MTP alone) for 136 on repetitive text (against
128). That is 15% of ordinary decode for 6% on repetitive text, so the recipe uses MTP alone.
10.2 was not rerun on the combo with varied prompts, so "7.14.1 fixes the hang" is an
inference. The combo's output quality was not checked.

**The draft-depth trap.** Below depth 3, drafting silently stops. `--spec-draft-n-max 1` or 2
gave 39 tok/s, under the 42 of no MTP, because the default `--spec-draft-n-min-adaptive` of 3 sits
above the ceiling. Set it equal to `--spec-draft-n-max` and depth 1 gives 59.3 (65.3 repetitive)
and depth 2 gives 71.4 (89.0). `Container` refuses an extra-flag depth under 3 that lacks a
matching floor.

**The ROCm line.** `server-rocm-7.14.1-v18-919794500-r366` ties 10.2 on every cell, with and
without MTP, and the fork's maintainer recommends 7.14.1 for speculative decoding
(`CONTAINERS.md`). It stays the documented alternative, not a second code path. Its manifest
digest is `sha256:ba64e21c6d5dea71c0b25101f35bc64cccea276d1d1ba32ae824960d119f711c` (22.9 GB,
image ID `f0ff6b1ca58b`). Pin the release form, never the moving `server-rocm-10.2` tag:
`CONTAINERS.md` says the moving tags are overwritten each release. On 2026-11-26 both 10.2 tags
resolved to the same image config, `sha256:2074100bb502a861fe7d5edc4cdb6a4babaa87e72c4a65dd531bc577551b526f`,
which is what `podman image inspect --format '{{.Id}}'` prints and what `status` compares. The
moving tag's manifest digest, `sha256:55f08a939e7800ad1dd5c79b3c99820a6c3b51926f646262f0fadff5401eb58e`,
is not the check, because a manifest digest can differ between tags of one image.

**Restart variance.** Five fresh starts of the best C agreed within 1%: decode 80.3 to 81.1, prefill
1,246 to 1,247 at 7.5k. Issue #368 shows an R9700 settling into a good state (prefill about
2,950, decode about 52) or a slow one (about 1,620 and 31) depending on the start. This card shows
none of that 2-state behaviour on ROCm 10.2. The first-spike C cells also agree across 2 fresh
sessions within 5%.

**Issue #373.** A gfx1100 MTP regression since r353: the RDNA3 arm of the verify-band gate was
removed, and the maintainer says it is still in r366, the release we run. The reporter read 64.8
to 79.5 tok/s as released and 67.6 to 81.7 with the arm restored, so our MTP decode is probably
about 3 to 4% low. Watch for the fix release, then re-pin and re-measure rather than assume.

**Power and heat.** Every C arm sits at the 290 W cap (the power-limit bits are set in 93 to
100% of busy samples, median clocks about 2,350 to 2,470 MHz), so its gains are what 291 W buys,
and with more headroom they would probably be larger. A and B ran at 233 to 256 W and about
3,000 MHz because they leave the GPU partly idle. On 27b prefill C does 4.6 tok/J against A's
0.95. Hotspot peaked at 98C of 110C in the first spike (VRAM 94C of 108C, fan 1,972 of 3,000
RPM) and at 84 to 96C in the sweep, with no drift from start to end (C `-ub 512` gfxclk 2,472
to 2,467 MHz, 290 W both, junction 92 to 94C). For every kept cell, the 2 rounds agree within
5%, so heat build-up did not penalise later rounds. The firmware's hotspot throttle flag (bit
36 of `indep_throttle_status`) is set on every sample, idle ones at 58C included, and reads 0
after the run, so it says nothing. The thermal figures cover only 15:17 to 16:01 of the first
spike; the 30b cells have 4 to 8 one-second samples each, so their clock and power medians are
rough.

**The fallback.** D is [llama.cpp-rdna3](https://github.com/osahum/llama.cpp-rdna3), a
Vulkan build with no ROCm, tuned by 1 author for this model on a 7900 XTX. It builds first try in
an Arch container from `sweep/scripts/D-Containerfile` at commit
`40e0958e5103369ee67ccec4e23824d191cde761` (about 20 min, Mesa 26.3.1), and its MTP uses the
head already inside our ollama blob, so nothing is downloaded. It ties the best C only with a
q4_0 KV cache: prefill 5% under C at 7.5k, level at 30k, decode level, repetitive decode 17%
under, and 1.5 GiB less VRAM. With q8_0 its prefill drops to 131. Without MTP it decodes at 28.5
against C's 42. It falls short of its README (about 1,180 vs 1,350 to 1,430 prefill, about 80 vs
89 to 101 decode), probably because it runs pinned at our 291 W cap and the README's figures are at
303 to 350 W. It also has 2 stars, no releases and says "Vibe coded. No support."

The q4_0 cache has a second cost. The
[Level1Techs study](https://forum.level1techs.com/t/why-your-local-llm-feels-dumber-than-it-is/253917)
(vLLM on NVIDIA, MTP off, so it says nothing about C directly) found int8 KV recovering from its
token flips and int4 KV not recovering from a tool-call error, in a 100k-token agent transcript.
Use D only if C fails the quality check or the fork goes stale, and then only after a KL check of
q4_0 against q8_0.

**What the quality check was and was not.** It was 5 greedy short prompts (`17*23`, `144/12+7`, a
Ruby fizzbuzz, the capital of Australia, the symbol for gold), on the chat path only, no tool
calls. All 5 were right with identical text on A, B and C on both models, on C with MTP on the
27b, and on every sweep arm that ran them (the combo did not). That is a smoke test. It would not
catch subtle degradation, and it says nothing about long contexts. The check that settles it is
`llama-perplexity --kl-divergence` of C against a stock llama.cpp build on the same GGUF, run on
20k to 32k-token agent transcripts, counting top-1 flips as well as mean KL, because the damage
the study found grows with context. That check has not run.

**The pinned risks.** The fork is pinned to llama.cpp `919794500`, release
`v18-919794500-r366`, image ID `sha256:2074100bb502...`. If the fork stops tracking llama.cpp,
the container is a dead end, and nothing in ollama picks these kernels up. Issue
[#374](https://github.com/stew675/llama-cpp-rdna-boosts/issues/374) says RDNA3 has no dense decode
path for Q5_K and that Q6_K prefill falls back to dequant plus rocBLAS above 128 tokens. The
Q4_K_M 27b may pay part of that.

**How these were measured.** The traps from § *How these were measured* above applied and were
kept. Every prefill prompt carried a unique nonce with `cache_prompt` off, rounds interleaved A,
B, C per model, and ollama was stopped between arms. The research dropped 2 rows: A decode
in the first round, taken while `podman pull` was extracting (30b read 104 vs 132), and every `-ub 1024`
row of the first spike, because another session's `rake pspec` ran during each attempt (load 10
to 26). Sweep sessions started behind the box gate (no suite, no pre-commit hook, load under 3)
and a watcher found no contamination. Run-to-run spread is about 2% once the setup is right, so
a gap under about 5% is noise: the `-ub` 1024 to 4096 ordering and D's decode against C's are
not resolved.

## Window probe cost

Measured 2026-08-17 on loopback: about 0.27 ms warm, about 0.3 ms with the server down. That is
cheap enough to ask per turn, which staying correct across a reload requires. Memoizing the
answer would make the stale-runner case (a runner reloaded at another `num_ctx`, see "Two context numbers" in the
[user page](../users/providers/ollama.md#two-context-numbers)) permanent.

A black-holed host is the case that costs. `--api-base http://10.255.255.1:11434` spends
the full `Transport::PROBE_TIMEOUT_SECONDS`, measured at 2,002 ms per call, and
`Middleware::ResolveWindow` re-asks at the top of every agent-loop iteration for as long as the
window book stays a guess. That measured +20 s on a 10-tool-call turn before it was bounded.

The budget is therefore charged by what a probe cost. `CLI::Backend::WindowBook#lookup` times
each `Provider#window_probe` on an injected monotonic clock, and a probe slower than
`WindowBook::Lookup::COSTLY_SECONDS` (50 ms) spends one of `WindowBook::Live::REASK_LIMIT`
re-asks. A wait of 50 ms is well above a local `/api/ps`, which answers or refuses in about a millisecond,
and well below what one agent-loop iteration can absorb. A timeout always exceeds it, because
`PROBE_TIMEOUT_SECONDS` is 2 s.

| host | typical probe | charged |
|---|---|---|
| local ollama, nothing resident | ~1 ms | no: re-asked every iteration while the book is a guess |
| ollama not started yet (`ECONNREFUSED`) | ~1 ms | no: learned once it starts |
| a slow remote or proxy, answering anything | 250 ms – 1.8 s | yes: at most `1 + REASK_LIMIT` probes per session |
| black-holed or silent host | Two s timeout | yes: the same bound |

What the probe answered is still typed, by meaning:

- `Provider::WindowProbe.resident(n)` when `/api/ps` names a runner for the model.
- `NONE_RESIDENT` when the server answered without one (no runner, a non-2xx, a body that is not
  ollama's) or the arm has no runners to ask.
- `UNREACHABLE` when nothing answered: a refused connection or a timeout
  (`Faraday::ConnectionFailed`/`TimeoutError` as the cause), or an `--api-base` no request can be
  built for.

Faraday gives a refusal and a connect timeout the same class, `ConnectionFailed`. Their
causes differ (`Errno::ECONNREFUSED` against `Net::OpenTimeout`), and so does their cost, which
is what the charge reads.

"Nothing resident" stays re-askable because the runner can load on any later turn, evicted by a
summarizer on another model or re-keyed by a sibling command. A session launched during a
reload that stopped asking divided by 8,192 for its whole life while ollama served 32,768.

A window that is still a guess is marked on both surfaces that show occupancy: the HUD reads
`ctx ~61%` and the prompt line `ctx ~61%`, from the state feed's `window_guessed` field.

## Running the ollama integration specs

The `:ollama` specs (`spec/integration/provider/ollama_spec.rb`) are gated like
`:api_integration`: excluded by default, opted in with `LAIN_OLLAMA=1`. When the
server is down or `qwen3:4b` is not pulled they skip with a message instead of
failing, because a missing local server is an environment gap, not a lain regression.

```bash
# Default run: :ollama excluded, localhost blocked (proven by the guard examples
# in spec/support/ollama_tag.rb):
bundle exec rspec

# Opt in (needs `ollama serve` + `ollama pull qwen3:4b`):
LAIN_OLLAMA=1 bundle exec rspec spec/integration/provider/ollama_spec.rb

# Point at a remote server:
LAIN_OLLAMA=1 OLLAMA_API_BASE=http://box:11434 bundle exec rspec \
  spec/integration/provider/ollama_spec.rb
```

Three layers run under `LAIN_OLLAMA=1`:

1. **Smoke**: a plain `/api/chat` round trip. It asserts the Response contract holds
   (content blocks are string-keyed Hashes, `stop_reason` normalized to `:end_turn`,
   `usage` populated from `prompt_eval_count`/`eval_count`).
2. **Determinism probe**: one warm-up call, then N=3 seeded `temperature: 0` runs. It
   asserts the 3 texts are identical. The paragraph after this list says what a divergence means.
3. **End-to-end**: a real `Agent` over `Provider::Ollama` and `EchoTool`. One task
   drives a tool call, the result lands in one user turn (gate 2), and the run settles
   (gates 4/5).

The determinism probe targets the reliable regime. It warms the model with one discarded
call, then measures 3 runs within that same warm load generation. If the 3 still diverge on your
hardware, that is a real finding: the spec pins whatever is true and the
[user page's determinism section](../users/providers/ollama.md#determinism) must be updated to
record it. A false determinism claim would poison every bench conclusion built on the local arm.

**Rehearsed 2026-07-15** against a local server with `gemma4:e4b` (qwen3:4b was
not pulled): warm-up plus 3 measured `temperature: 0` seeded runs were all 4
byte-identical, and the tool-call E2E layer round-tripped (echo called, one
tool_result user turn, run settled `done`). The probe's design holds live.

## Ollama environment variables read by the specs

| Var | Read by | Meaning |
|---|---|---|
| `LAIN_OLLAMA=1` | the test suite | Opt the `:ollama` integration specs in. Without it they are excluded and any localhost call is blocked (offline default). |
| `OLLAMA_API_BASE` | the test suite only | Point the `:ollama` specs at a non-default server. Threaded into both the reachability probe and `Provider::Ollama.new(api_base:)`. Defaults to `http://localhost:11434`. |

The library does not read `OLLAMA_API_BASE`. `Provider::HTTP::Configuration`
has no env-var default for `ollama_api_base`; the base is a constructor argument
(`Provider::Ollama.new(api_base:)`) or the `exe/lain --api-base` flag. The env var
exists only for the specs.
