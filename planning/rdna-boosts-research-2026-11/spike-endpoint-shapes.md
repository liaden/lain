# llama-server endpoint shapes, captured 2026-11-30

Server: image `server-rocm-10.2-v18-919794500-r366` (ID 2074100bb502), 27b blob, argv from T232 (MTP only, no n-gram, no `--jinja`), port 8099. Every fixture in `spec/fixtures/llama_server/` is the raw response body, unedited, issued once with made-up prompts. Captured by a one-off script that was not kept, with nothing else running on the box.

## Fixture to field

| fixture | status | field a reader uses |
|---|---|---|
| `health_ready.json` | 200 | `{"status":"ok"}` |
| `health_loading.json` | 503 | `error.code` 503, `error.type` `unavailable_error`, `error.message` "Loading model" |
| `props.json` | 200 | `default_generation_settings.n_ctx` (32768), `total_slots`, `model_alias`, `model_path`, `build_info` |
| `slots.json` | 200 | array; `[0].n_ctx` (32768), `id`, `is_processing` |
| `models.json` | 200 | `data[0].id` (also `models[0].name`) |
| `chat_sync.json` | 200 | `choices[0].message.content`, `choices[0].finish_reason`, `usage`, `timings` |
| `chat_stream.sse` | 200 | `choices[0].delta.content`; last chunk before `[DONE]` has `choices: []` with `usage` and `timings` |
| `chat_tool_sync.json` | 200 | `choices[0].message.tool_calls[0]` (`id`, `function.name`, `function.arguments` as a JSON string) |
| `chat_tool_stream.sse` | 200 | `choices[0].delta.tool_calls[]` keyed by `index` |
| `chat_reasoning_stream.sse` | 200 | `delta.reasoning_content` chunks, then `delta.content` |
| `chat_length.json` | 200 | `finish_reason` "length" |
| `error_window_exceeded.json` | 400 | `error.type` `exceed_context_size_error`, `error.n_prompt_tokens`, `error.n_ctx` |

## The open questions

- **Served window:** `props.default_generation_settings.n_ctx` and `slots[0].n_ctx` both read 32768 (-np 1, so the whole `-c`).
- **Loaded model identity:** the server reports the container path of the blob, `/models/sha256-f5f1dd89...`, as `model_alias`, `model_path`, `data[0].id` and each chunk's `model`. It never says `qwen3.8:27b`; the caller maps blob to name.
- **/health while loading:** HTTP 503 with the JSON error body above (13 polls at 1s with the model in page cache), then 200 `{"status":"ok"}`. Before the listener opens the connection is refused.
- **finish_reason seen:** `stop` (sync, stream, reasoning stream), `tool_calls` (tool sync and stream), `length` (max_tokens 8). Streamed chunks carry `null` until the last content chunk.
- **Tool call ids:** present, without `--jinja`. The tool call came back structured in both modes, so T233 needs no extra flag for the 27b.
- **Streamed tool arguments:** the first delta for an index carries `index`, `id`, `type`, `function.name` and the first argument fragment (`{`); later deltas carry only `index` and `function.arguments` fragments, with no id. Fold by `index`, concatenating `arguments`.
- **Final usage or timings:** yes. With `stream_options.include_usage` true, a last chunk with empty `choices` carries `usage` (with `prompt_tokens_details.cached_tokens`) and `timings` (`draft_n`, `draft_n_accepted`), then `data: [DONE]`. Sync responses carry both at top level. Not tested: a stream without `include_usage`.
- **Oversized prompt error:** HTTP 400, and yes it carries both counts: `n_prompt_tokens` 150052 and `n_ctx` 32768, also in the message text.
