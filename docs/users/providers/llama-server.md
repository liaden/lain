# llama-server

`--provider llama-server` runs lain's chat on one patched llama-server, started in a container on
this machine's GPU. It talks to the server's OpenAI-compatible `/v1/chat/completions` with streaming,
holds no API key, and only dials loopback.

The provider is `lib/lain/provider/llama_server.rb`. The measurements behind the server's launch flags
are in [`docs/devs/debugging-ollama.md`](../../devs/debugging-ollama.md#2026-11-26-the-patched-llama-server-on-the-27b).

## When to use it

Use it for the 27b (`qwen3.8:27b`) with long prompts. On the development machine (an RX 7900 XTX) the
patched build prefills about 5.3x faster than ollama on that model (1,188 against 223 tok/s at 7.5k
tokens) and decodes with MTP speculative drafting. Ollama on the same card failed with
`vk::Queue::submit: ErrorDeviceLost` on prompts past about 15k tokens; the container did not.

Stay on [ollama](ollama.md) for any other model, for small models, and for anything that needs
`--num-ctx`, `--keep-alive` or `--effort`. The container serves exactly one model, which is the one
`bin/llama-rdna` was built for.

## Start the server and chat

```bash
bin/llama-rdna start          # starts the container on http://127.0.0.1:8099
exe/lain chat --provider llama-server
bin/llama-rdna stop           # when you are done
```

`bin/llama-rdna status` reports the container, and `bin/llama-rdna --help` lists the commands. The
script reads `OLLAMA_MODELS`, or `~/.ollama/models` when that is unset, because the container mounts
ollama's model blobs read-only. If your models live elsewhere, set `OLLAMA_MODELS` first; a wrong
directory fails with "manifest is absent".

The default model is `qwen3.8:27b`. The default `--api-base` is `http://127.0.0.1:8099`; pass
`--api-base` to dial another loopback address. The compaction summarizer follows the chat by default,
so a llama-server chat summarizes on the same server (`--summarizer-provider` overrides that).

## What the chat takes from the server

The server holds one model, so `--model` names the model in the session record and the request. It
does not choose one, and lain never switches the server's model.

The context window is read from the server's `/props` (`n_ctx`) on each render and is never guessed
from the model. A restarted server that serves another window is picked up on the next turn. A prompt
the server refuses for not fitting arrives as a window-exceeded error carrying the server's own counts.

The server runs with `-np 1`, one request at a time, so lain's admission gate lets 1 request through
and skills tell the model to spawn researchers one at a time.

## Flags and what they do here

| Flag | Result |
|---|---|
| `--num-ctx` | Refused at launch: `--num-ctx 99999 cannot be sent to a llama-server: its window is fixed at launch by its -c flag`. |
| `--effort` | Not sent. One launch notice says so. |
| `--num-batch`, `--keep-alive` | Ignored. One notice each names the flag and its value. |
| `--think on` or `--think off` | Sent as `chat_template_kwargs.enable_thinking`. |
| `--think low` (any graded level) | Refused at launch. With the server up, the refusal names the accepted levels, `on` and `off`; with it down, it says the level cannot be checked. |
| `--temperature`, `--seed` | Sent per request, as on ollama. |

The auto-approval judge runs with thinking off, so a reasoning model does not spend the judge's output
budget before it names a verdict.

## Fixed in the launcher

The context window (`-c 32768`), the batch sizes (`-b 2048 -ub 2048`), the single slot, the KV cache
type and the MTP draft settings (`--spec-draft-n-max 5`) are arguments of the container, set in
`lib/lain/llama_rdna/container.rb`. They are not chat flags, and changing one means editing the
launcher and restarting the container. The reason for each is in the
[developer notes](../../devs/debugging-ollama.md#2026-11-26-the-patched-llama-server-on-the-27b).

## Sharing the card with ollama

Measured on 2026-12-05, recorded in
[`planning/rdna-boosts-research-2026-11/spike-coexistence.md`](../../../planning/rdna-boosts-research-2026-11/spike-coexistence.md):
the card holds about 20.5 GiB with the container loaded (the desktop's 1.8 GiB included) of 24 GiB. With the container loaded first, ollama's
`qwen3:4b` loaded only by spilling to the CPU and ran at 15.7 tok/s against 151 alone. With an ollama
model already resident (4b, 27b or `qwen3-coder:30b`), `bin/llama-rdna start` refuses, because the
card already holds more than its 4,096 MiB limit. Alternating works: an ollama unload takes under 0.4 s.

`bin/llama-rdna switch` unloads ollama's models and starts the container. Close any chat on ollama
first, because ollama reloads a model on its next request. `bin/llama-rdna stop` frees the card again.

## Pinned fork

The server is a third-party fork of llama.cpp (`llama-cpp-rdna-boosts`), pinned to one release
(`v18-919794500-r366`) and one image ID, and `bin/llama-rdna` starts only that image and never pulls. Its MTP decode may be
a few percent slow on this GPU from an upstream regression (issue 373, described in the developer
notes), and a newer fork release can change behavior without a lain change. Treat an upgrade as a new measurement.
