# Spike T221: can ollama and the patched container share the 24 GiB card

Measured 2026-12-05, ollama v0.34.4 on 127.0.0.1:11434, container started only by `bin/llama-rdna start`
(T232 argv: 27b, -c 32768, -ub 2048, MTP depth 5). Card total 24,560 MiB; desktop idle 1,744 to 1,886 MiB.
Each case under `flock -x suite.lock`. Decode = one 300 token request, temperature 0, thinking off.
Load average (1 min) is the figure at the decode. Raw runs: `tmp/t221/{A,B,C,D}.out`.

| Case | VRAM after 1st load | 2nd load | Decode, 1st alone | Decode, both loaded | Load1 |
|---|---|---|---|---|---|
| 1. container, then ollama qwen3:4b | 20,497 MiB | succeeded, but ollama spilled: 2,596 of 5,026 MiB on GPU; card 23,192 MiB | container 66.1 tok/s | ollama 15.7 tok/s (151 alone, 10x slower); container 61.6 tok/s (7% slower) | 6 to 7 |
| 2. ollama qwen3:4b, then container | 6,689 MiB | refused by VramGate (6,724 MiB used, limit 4,096) | ollama 152 tok/s | not run | 10 |
| 3. ollama qwen3.8:27b, then container | 19,854 MiB (16,593 MiB model) | refused by VramGate (19,861 MiB used) | ollama 19.2 tok/s | not run | 6 to 7 |
| 4. ollama qwen3-coder:30b, then container | 21,030 MiB (19,272 MiB model) | refused by VramGate (21,036 MiB used) | ollama 133.5 tok/s | not run | 5 |

Container alone: 14.0 s to ready, 20,497 MiB (about 18.7 GiB over the desktop).

Verdicts, one line each:
1. Fits only because ollama falls back to CPU for part of the model; ollama is 10x slower, the container 7% slower, no error.
2. Not tried on the card: the gate refuses, correctly, since 6.7 GiB plus about 18.7 GiB is over the 24 GiB (not measured past the gate).
3. Not tried: 19.9 GiB resident leaves no room; the gate refuses.
4. Not tried: 21.0 GiB resident leaves no room; the gate refuses.

Cases 2 to 4 stop at the gate by design; the physical load order ollama first was not forced past it
(that would bypass `bin/llama-rdna`). No ErrorDeviceLost, no hang in any case.

Unload path (`/api/generate` with `keep_alive: 0`, VRAM polled every 0.1 s):
- qwen3:4b: back to 1,886 MiB at 160 ms.
- qwen3.8:27b: 19,860 to 14,814 (164 ms), 4,808 (267 ms), 1,776 MiB (370 ms).
- qwen3-coder:30b: 21,035 to 12,416 (167 ms), 2,480 (270 ms), 1,744 MiB (373 ms).
- No unprompted reload: `/api/ps` empty 5 s after each, and still empty and card at 1,829 MiB 20 s after the last.

Findings:
- The pair cannot be co-resident at useful speed for anything bigger than a small model. Alternating works: unload is under 0.4 s, load is 1.5 s (4b) to 30 s (27b, 30b) for ollama and 14 s for the container.
- Order matters: container first lets ollama in with CPU spill; ollama first is refused by the 4,096 MiB gate (so T234's gate agrees with the measurement).
- Staleness trap: ollama keeps a model resident for its keep_alive after the container stops, partially offloaded from the earlier squeeze (case 1 left qwen3:4b at 2,596 of 5,026 MiB on GPU). Release it with keep_alive 0 before the next case; Q12 should release ollama before starting the container and after stopping it.
- `bin/llama-rdna` reads `OLLAMA_MODELS` or `~/.ollama/models`; this box's models are at `/mnt/nvme/ollama/models`, so it needs `OLLAMA_MODELS` set (first start failed with "manifest is absent").

Conditions: one 300 token decode per cell, single run; qwen3:4b ran at ollama's 32,768 window. Not run: any physical co-load in the ollama-first order.
