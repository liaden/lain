# Q12 findings: patched llama.cpp 27b with MTP (arm C) against ollama (arm A)

Run 2026-12-10 on this box. Verdict: STOPPED at the KL gate by the card's own stop rule, before any bench row.
No quality, tool-call or speed numbers exist. The KL protocol in the card could not be run as written (below), and
the substitute method says the card's thresholds cannot be met by any two numerically different runs of this model.

## What ran

- Box guard before each GPU block: `cat ~/.local/state/lain/locks/suite.lock` empty, `bin/box-state --guard` exit 0
  ("quiet enough to time"), `curl -s 127.0.0.1:11434/api/ps` listed no model. No waits were needed.
- Stock build: upstream ggml-org/llama.cpp at 919794500475862f6768c353255469dc661cb734 ("convert: qwen3-asr: put
  language output into thinking block (#32571)", 2026-11-20). Built Vulkan (Mesa RADV, no host ROCm) in a container:
  `podman build --memory=5g -t localhost/q12-stock:919794500 -f Containerfile .`, patterned on sweep/scripts/D-Containerfile
  (archlinux, pacman mesa vulkan-radeon shaderc cmake ninja gcc; `cmake -DGGML_VULKAN=ON -DGGML_NATIVE=ON -DCMAKE_BUILD_TYPE=Release`,
  targets llama-perplexity and llama-server, -j3). Source was a `git archive` of that commit. Build took about 14 min. Image
  id 3e51e12bee45. It runs on the GPU (VRAM 19.8 GB used).
- Arm C: pinned image `ghcr.io/stew675/llama-cpp-rdna-boosts:server-rocm-10.2-v18-919794500-r366` (id 2074100bb502, matches
  `Container::IMAGE_ID`), started once with `OLLAMA_MODELS=/mnt/nvme/ollama/models bin/llama-rdna start` ("ready after 14.0s"),
  later by hand with the same argv plus `--ctx-checkpoints 2 --cache-ram 0` (see OOM below). Window served: n_ctx 32768,
  n_vocab 248320.
- Both arms, same blob, same flags: `-c 32768 -fa on -ctk q8_0 -ctv q8_0 -ngl 99 -np 1 -b 2048 -ub 2048`.
  Arm C adds `--spec-type draft-mtp-adaptive --spec-draft-n-max 5 --spec-draft-mtp-vocab 65536`.
- Podman ran under the isolated HOME with a storage.conf whose additionalimagestores points read-only at the real image store
  (so the pinned 25.8 GB image was not re-pulled). Nothing was written under the real ~/.local by me.

## Transcripts

No lain-repo dev session exists in the journal store (7,345 session dirs, 21 .ndjson files; the only large ones are
`~/dev/nyotes` sessions on model glm-5.3). The card's fallback was used: 4 main-agent requests (requester none, with the
real 26 to 27 tool schemas) from 2 nyotes sessions, each encoded with `Provider::LlamaServer::Encoding` and rendered by
the container's `POST /apply-template` (T220 shows the endpoint), tokenized by `POST /tokenize` with parse_special. No
credential pattern matched in any payload. Findings below carry numbers and positions only. The rendered text files were
deleted after the run; the per-position logprob files (token ids, no text) remain under $TMPDIR/sfb-Q12/tx/.

| transcript | tokens | session |
|---|---|---|
| cc9f9d99d34b | 27,737 | A (20261120T213809) |
| 838a84701870 | 20,472 | B (20261120T231023) |
| 54a18af43358 | 24,569 | B, a later prefix of 838a's session |
| aa7ad616e6cf | 28,696 | B, a later prefix again |

Three of the four share a session, so they are not independent. All are under 32,768, so none fills one chunk.

## Why the card's KL method could not run

1. `llama-perplexity --kl-divergence-base` needs 2 x n_ctx tokens in the file, so a 20k to 32k transcript cannot be
   one chunk of 32768 (the tool errors "you need at least 2*n_ctx tokens").
2. Memory. With n_vocab 248,320 at n_ctx 32768 the stock tool holds the second half's float logits (16,384 x 248,320 x 4 =
   16.3 GB), a uint16 log-prob buffer sized n_ctx x vocab x 2 (16.3 GB), and the context output buffer. The box has 15.9 GB of
   RAM and 3 GB of swap. The KL pass on the fork's tool needs another 8 GB for the base file. Even n_ctx 8192 needs about
   10 GB. Not attempted; it would have OOM-killed other work.
3. llama-perplexity tokenizes with parse_special off in both builds (perplexity.cpp line 310 and 473), so chat-template
   markers would have been scored as plain text.

An OOM did hit one run: the first arm-C server was killed (exit 137, kernel oom-killer, anon-rss 10.3 GB) by prompt-cache
checkpoints while I sent many cached requests. All later runs used `--ctx-checkpoints 2 --cache-ram 0` on both arms.

## Substitute method (teacher-forced through the servers)

For each transcript and each position p in the late half (p >= 16384), `POST /completion` with the token array
`ids[:p]`, `n_predict 1`, `n_probs 100`, `temperature 0`, `samplers [temperature]`, `logit_bias [[ids[p], 100]]` (forces the
real next token so no cache rollback), `cache_prompt true`. The response carries the top 100 raw log-probs at p.
KL(stock || C) is the sum over stock's top 100 of p_i (ln p_i - ln q_i), with q's smallest listed log-prob as the floor for a
missing token; stock top-100 mass averaged 0.996 to 0.999. A flip is a different argmax.

Script: `$TMPDIR/sfb-Q12/scripts/kl_collect2.py http://127.0.0.1:8099 {stock|fork}`, then `kl_analyze2.py`.

A first pass with stride 20 (`kl_collect.py`) was discarded: a 20-token incremental batch gave visibly wrong distributions
on both servers (position 16804 on stock: top token 14611 at -0.88 against 3611 at -0.01 from a fresh prefill; position
19004 on fork likewise). The kept pass uses stride 512 in 4 phases (offsets 0, 128, 256, 384), which matched a fresh prefill
to about 0.01 to 0.1 nats on 8 spot checks.

## KL results (282 positions, kl2 files)

| transcript | tokens | positions | mean KL | median | p99 | max | flips | flip rate | ppl stock / C (top-100 coverage only) |
|---|---|---|---|---|---|---|---|---|---|
| cc9f9d99d34b | 27,737 | 89 | 0.177 | 0.0022 | 5.71 | 5.71 | 6 | 6.7% | 8.65 / 7.81 (73 of 89) |
| 838a84701870 | 20,472 | 32 | 0.088 | 0.0003 | 2.67 | 2.67 | 1 | 3.1% | 7.21 / 7.32 (26 of 32) |
| 54a18af43358 | 24,569 | 64 | 0.431 | 0.0005 | 17.07 | 17.07 | 4 | 6.3% | 10.01 / 10.03 (53 of 64) |
| aa7ad616e6cf | 28,696 | 97 | 0.298 | 0.0005 | 17.07 | 17.07 | 6 | 6.2% | 8.01 / 7.93 (80 of 97) |
| all | | 282 | 0.266 | 0.00055 | 6.94 | 17.07 | 17 | 6.0% | |

Perplexities are over the positions where the real next token was inside both top-100 lists, so they are biased low and
are not llama-perplexity figures. Against llama.cpp-rdna3's 0.0017 to 0.0023: the median is 0.0006 and the mean of the lowest
90% of positions is 0.0045, but the mean is 0.27 because 11 of 282 positions (3.9%) have KL over 1.

Where flips fall: all 17 are in tool results (reading file text, 249 of the 282 positions). 0 of 27 positions inside
tool-call arguments and 0 of about 13 inside tool-call names flipped. The earlier stride-20 pass agreed (flips in tool results
only, bar 3 in "other" in the first transcript), but is discarded for the batch fault above.

## The noise floor is as large as the signal

The same 24 late positions were evaluated from scratch (no cache) on each arm (`kl_fresh.py`; 6 per transcript, several chosen
because they had the largest KL, so the sample leans toward bad positions):

| comparison | n | mean KL | median | max | flips |
|---|---|---|---|---|---|
| fresh stock vs fresh C | 24 | 0.667 | 0.0021 | 11.0 | 4 (16.7%) |
| stock fresh vs stock incremental (same build, different batching) | 23 | 0.431 | 0.0004 | 9.1 | 3 (13.0%) |
| C fresh vs C incremental (same build, different batching) | 23 | 1.654 | 0.0100 | 17.0 | 6 (26.1%) |

Within one build, changing only the batch shape moves the next-token distribution at a few positions (0 to 5 in 24) by 1 to
17 nats. The cross-build figure is the same size as the within-build one. These positions are chaotic for this model at long
context (inside tool-result text); at the rest the two builds agree to about 0.001. So the stock-against-C difference is
not distinguishable from batch-shape noise in this sample. It does not show that C's numerics are worse; it shows the card's
fixed thresholds (mean KL under 0.01, flips under 1%) would fail for any two runs that differ in kernels or batching, including
stock against itself.

## Stop rule

The card says: mean KL over 0.01 on any transcript, or flip rate over 1%, is a quality finding; stop before the bench rows and
do not test llama.cpp-rdna3. Both fire on every transcript under the substitute method, so I stopped. Not run: bench record A
against C, bench arms, speed rows, the 20k-completes-on-ollama check. The main session should rule whether the card's KL gate
is the right gate (see recommendation) before anyone spends the 1 to 2 hours on the bench rows.

## Other observations for the card

- `bench arms` on spec/fixtures/arms/tasks.yml: its 8 prompts name files (lib/widget.rb and so on) but carry none, and the
  arms run toolless unless `--isolation worktree --journal PATH` is given from a scratch git repo, so "tasks that need at
  least 1 tool call" is not what the fixture is. Also `bench record` has no grader; a per-task grader pass needs the arms path.
  Both would need a decision before the bench rows run.
- ollama is not on `PATH` here (`ollama list` not found); the HTTP API on 127.0.0.1:11434 works. `bin/llama-rdna` needs
  `OLLAMA_MODELS=/mnt/nvme/ollama/models` (no `~/.ollama/models`), as T221 already noted.
- The `--cache-ram`/checkpoint OOM above is a real hazard for any long agent session against arm C on a 15 GB box: the
  container grew to 10.3 GB resident after about 500 cached requests with the shipped argv. Worth a line in T237's docs.

## Verdict lines

- KL against stock: not measurable as specified (RAM and token-count limits). Substitute: mean 0.266, median 0.0006, 17 flips in 282 (6.0%); over 0.01 and over 1%, but equal to the stock-against-itself noise floor (mean 0.43, 13% flips), so no quality finding against C is established.
- Quality no worse than A within the grader: not run.
- Tool calls no worse: not run (the first thing to check if the run resumes, per T223).
- Speed gain over A: not run. Incidental: prefill of 16,384 tokens took 18.5 s on stock Vulkan (887 tok/s); arm C's first transcript pass took 119 s against 152 s on stock for the same 89 requests.
- Recommendation: keep `--provider llama-server` as opt-in; propose no daily use until the bench rows run. Suggest replacing the KL gate with a same-build baseline (stock vs stock at a different `-ub`) and an alert only when C exceeds that floor.

## State left behind

llama-server container stopped and removed; stock container removed; ollama running with no model resident. No tmux, pty or daemon
started. Under $TMPDIR (/home/tara/tmp/lain/sfb-Q12): stock-src (git clone), stock-build, home/ (podman storage with the stock
image), scripts/, tx/ (logprob jsonl only). Rendered transcripts deleted.
