# Stage L: the patched llama-server for the local 27b, beside ollama

Part of `planning/specs/sandbox-first-boundary.md`. Read that file first: it holds the rules, shared files, rulings and the Execution log for every card here. A dashed node in the graph is a card in another card file or a QA gate.

## Dependency graph

```mermaid
flowchart LR
  T65:::ext
  T80:::ext
  T125:::ext
  T219
  T220
  T220 --> T221
  T219 --> T222
  T219 --> T223
  T220 --> T223
  T219 --> T224
  T220 --> T224
  T219 --> T225
  T80 --> T226
  T219 --> T226
  T223 --> T226
  T224 --> T226
  T219 --> T227
  T222 --> T227
  T223 --> T227
  T224 --> T227
  T225 --> T227
  T226 --> T227
  T220 --> T228
  T227 --> T228
  T65 --> T229
  T227 --> T229
  T125 --> T230
  T228 --> T230
  T229 --> T230
  T229 --> T231
  T232
  T220 --> T233
  T225 --> T233
  T232 --> T233
  T239 --> T233
  T221 --> T234
  T232 --> T234
  T233 --> T234
  T227 --> T235
  T228 --> T235
  T230 --> T236
  T233 --> T236
  T235 --> T236
  T233 --> T237
  T230 --> T238
  T233 --> T238
  T232 --> T239
  T219 --> Q12
  T220 --> Q12
  T221 --> Q12
  T222 --> Q12
  T223 --> Q12
  T224 --> Q12
  T225 --> Q12
  T226 --> Q12
  T227 --> Q12
  T228 --> Q12
  T229 --> Q12
  T230 --> Q12
  T231 --> Q12
  T232 --> Q12
  T233 --> Q12
  T234 --> Q12
  T235 --> Q12
  T236 --> Q12
  T237 --> Q12
  T238 --> Q12
  T239 --> Q12
  classDef ext stroke-dasharray: 4 3
```

## Tasks

### T219: Add the Provider::LlamaServer class shell          [risk: low]

**Depends on:** none
**Files:** `lib/lain/provider/llama_server.rb` (create), `spec/lain/provider/llama_server_spec.rb` (create)
**Reuse:** `lib/lain/provider.rb` (the base class; its round trip is `#complete`, which already raises `NotImplementedError` at `provider.rb:213-214`), `lib/lain/provider/ollama.rb` (the docstring shape of a provider arm), `lib/lain/epic.rb` (a namespace file that exists so its children resolve)
**Shared-file wiring:** none
**Reachable from:** deferred: a shell; Zeitwerk eager-loads it at `require "lain"`, and the class is filled by T227 and built by `CLI::Backend#provider` (T229)

Every stage L card that writes under `lib/lain/provider/llama_server/` opens `class LlamaServer < Provider` around its module. If `lib/lain/provider/llama_server.rb` does not exist when the first of them lands, Zeitwerk sees only the directory and defines `Lain::Provider::LlamaServer` as an implicit Module; the child file's `class LlamaServer < Provider` then fails at boot with `TypeError: LlamaServer is not a class`. This card lands the namespace file first so the children can land in any order. The class holds its docstring (the OpenAI-compatible `/v1/chat/completions` arm for one patched llama-server, one model per server) and a `#complete` that raises `NotImplementedError` with the message "Provider::LlamaServer#complete is not built yet", naming no card. It declares nothing else: no `capabilities`, no `cache_profile`, no constants.

**Acceptance criteria**

```gherkin
Scenario: the class loads as a Provider
  Given a fresh process
  When require "lain" runs
  Then Lain::Provider::LlamaServer is a Class and its ancestors include Lain::Provider

Scenario: the shell refuses a round trip by name
  Given Lain::Provider::LlamaServer.allocate
  When complete is called with any Request
  Then NotImplementedError is raised with the message "Provider::LlamaServer#complete is not built yet"
  And the message holds no card id
```
Spec file: `spec/lain/provider/llama_server_spec.rb`

**Interface**

```ruby
module Lain
  class Provider
    class LlamaServer < Provider
      def complete(_request); end   # raises NotImplementedError: "Provider::LlamaServer#complete is not built yet"
    end
  end
end
```

**Stop and report if:**
- `spec/zeitwerk_spec.rb` or `bin/zeitwerk-census` reports the new file: a class shell with no children yet is a plain constant, so either reporting it means the file's path and constant disagree.
- `spec/provider_construction_discipline_spec.rb` fails: nothing constructs the shell, so it must stay green untouched.

---

### T220: Capture llama-server's real endpoint and chat shapes as fixtures          [risk: medium]

**Depends on:** none
**Files:** `planning/rdna-boosts-research-2026-11/spike-endpoint-shapes.md` (create), `spec/fixtures/llama_server/health_ready.json`, `spec/fixtures/llama_server/health_loading.json`, `spec/fixtures/llama_server/props.json`, `spec/fixtures/llama_server/slots.json`, `spec/fixtures/llama_server/models.json`, `spec/fixtures/llama_server/chat_sync.json`, `spec/fixtures/llama_server/chat_stream.sse`, `spec/fixtures/llama_server/chat_tool_sync.json`, `spec/fixtures/llama_server/chat_tool_stream.sse`, `spec/fixtures/llama_server/chat_reasoning_stream.sse`, `spec/fixtures/llama_server/chat_length.json`, `spec/fixtures/llama_server/error_window_exceeded.json` (all create)
**Reuse:** the serving argv in T232 (the sweep's best config: `planning/rdna-boosts-research-2026-11/sweep/scripts/rdna_session.sh` `COMMON` flags plus the flags in `sweep/scripts/phase4.sh`) and the 27b blob `sha256-f5f1dd8920d417aac2718b0bda3403da274301efdd6760b4f0f4b864ff2ad57d`; the request shape `rdna_bench_driver.py` already sends (`/v1/chat/completions` with `chat_template_kwargs.enable_thinking`)
**Shared-file wiring:** none
**Reachable from:** deferred: a spike; its fixtures are read by T222 to T228, T235 and T236, and the findings file by the main session

The research confirmed locally only: `GET /health` returns success once loaded; a non-streaming `POST /v1/chat/completions` returns `choices[0].message.content`, `reasoning_content`, and a top-level `timings` object (`prompt_n`, `prompt_per_second`, `predicted_n`, `predicted_per_second`, `draft_n`, `draft_n_accepted`); the server log line `n_slots = 1, n_ctx_slot = 32768, kv_unified = 'false'`. Nothing else is confirmed: `/props`, `/slots`, `/v1/models`, streaming, tool calls, `finish_reason` values, usage fields, and the oversized-prompt error body were never captured. This spike captures them.

**Acceptance criteria**

```gherkin
Scenario: every endpoint the provider will read has a captured response
  Given the patched container is running with T232's argv (MTP only, no n-gram) on port 8099
  When each endpoint and request in the Files list is issued once and the raw body saved
  Then each fixture file exists, is the server's bytes unedited, and spike-endpoint-shapes.md names for it the field a reader will use

Scenario: the findings file answers the open shape questions
  Given the fixtures are saved
  When spike-endpoint-shapes.md is read
  Then it states where the served window lives (props default_generation_settings n_ctx or slots n_ctx), what identifies the loaded model, what /health returns while loading, the finish_reason values seen, whether tool_call ids are present, how streamed tool arguments arrive, whether a final usage or timings chunk arrives, and whether the oversized-prompt error carries the prompt and window token counts
```
Spec file: none (a spike; the evidence is the fixtures and `spike-endpoint-shapes.md`)

**Stop and report if:**
- `cat ~/.local/state/lain/locks/suite.lock` names a holder, `bin/box-state --guard` exits 1, or `curl -s localhost:11434/api/ps` lists a resident model: the GPU is not free. Wait or stop; never stop ollama's model yourself.
- The 27b refuses a `tools` array or returns the tool call as plain text content without `--jinja`: record the flag that fixes it in the findings file, because T233 must add it to the launcher argv.
- Streaming tool-call deltas arrive with no `id` or with arguments in a shape T224 cannot fold by `index`: record it, do not guess.
- The container does not start with MTP alone (the first spike ran 12 of 12 reps clean, and the sweep's 5 fresh starts of this config agreed within 1%): report, do not try the combined MTP plus n-gram flags, which hung on 10.2.
- Stop and remove the container (`podman stop -t 5 rdnaboost`) before finishing; leave no model resident.

---

### T221: Measure whether ollama and the container can share the 24 GiB card          [risk: medium]

**Depends on:** T220
**Files:** `planning/rdna-boosts-research-2026-11/spike-coexistence.md` (create)
**Reuse:** T232's container argv (the sweep's best config, about 18.8 GiB of its own); `/sys/class/drm/card1/device/mem_info_vram_used` and `mem_info_vram_total` (the research used `card1`); `curl localhost:11434/api/ps` and `/api/generate` with `keep_alive`
**Shared-file wiring:** none
**Reachable from:** deferred: a spike; its verdict decides whether T234 is built and tells Q12 how to alternate the arms

Depends on T220 only so the two spikes do not use the GPU at once.

**Acceptance criteria**

```gherkin
Scenario: the coexistence matrix is measured
  Given ollama is running with no model resident and the desktop holds about 1.8 GiB
  When each of these is tried in turn: 27b container first then ollama qwen3:4b; ollama qwen3:4b first then the container; ollama 27b first then the container; ollama qwen3-coder:30b first then the container
  Then spike-coexistence.md records per case: VRAM used after each load, whether the second load succeeded, whether either server errored or slowed (one 300 token decode each), and the verdict in one line

Scenario: the unload path is measured
  Given ollama holds a model
  When the model is released with a generate request carrying keep_alive 0
  Then the file records how long until VRAM falls back, and whether ollama reloads it unprompted
```
Spec file: none (a spike)

**Stop and report if:**
- Any step would need `sudo`, a change to ollama's environment file, or restarting ollama: stop. Ollama's runtime state may be unloaded through its API; its config is out of scope.
- A load wedges the GPU (the research saw `vk::Queue::submit: ErrorDeviceLost` at 15k tokens on the 27b): record it, stop both servers, and report; do not retry a wedged case.
- The suite lock is held: wait.

---

### T222: Encode a Request as an OpenAI-style chat completions body          [risk: medium]

**Depends on:** T219
**Files:** `lib/lain/provider/llama_server/encoding.rb` (create), `spec/lain/provider/llama_server/encoding_spec.rb` (create)
**Reuse:** `lib/lain/provider/ollama/encoding.rb` (the model for tool_use and tool_result mapping, `SAMPLER_KEYS`, `THINK_KEY`, `STRUCTURED_OUTPUT_KEY`, how `Request#extra` rides), `lib/lain/request.rb`, the request body in `planning/rdna-boosts-research-2026-11/scripts/rdna_bench_driver.py`
**Shared-file wiring:** none
**Reachable from:** `Provider::LlamaServer#encode` and `#complete` (T227), built by `CLI::Backend#provider` (T229)

OpenAI-compatible bodies are documented and the research already sent one. Streaming and tool-call fields the body carries (`stream_options`, `tools`) are the part T220's fixtures confirm; the spec's expected bodies are written from the fixtures once T220 lands, and from the documented shape until then.

**Acceptance criteria**

```gherkin
Scenario: a plain chat request
  Given a Request with a system prompt, 2 user and assistant messages, max_tokens 300, extra temperature 0 and seed 42
  When it is encoded
  Then the body has model, messages with the system text first, max_tokens 300, temperature 0, seed 42, and stream false

Scenario: a streaming request asks for usage
  Given a Request with stream true
  When it is encoded
  Then the body has stream true and stream_options include_usage true

Scenario: a tool round trip
  Given a Request with 1 tool declared, an assistant tool_use block, and a user tool_result block
  When it is encoded
  Then tools carries the function schema, the assistant message has tool_calls with the same id and arguments as a JSON String, and the result is a role "tool" message with that tool_call_id

Scenario: thinking is a template switch, not a top-level field
  Given a Request whose extra think is false
  When it is encoded
  Then chat_template_kwargs has enable_thinking false and no top-level think key is sent

Scenario: an ollama-only knob is not sent
  Given extra carrying num_batch, num_ctx and keep_alive
  When it is encoded
  Then none of the three reaches the body, because a llama-server cannot take them per request

Scenario: encoding is deterministic
  Given the same Request twice
  When both are encoded
  Then the Canonical digests of the bodies are equal
```
Spec file: `spec/lain/provider/llama_server/encoding_spec.rb`

**Interface**

```ruby
module Lain
  class Provider
    class LlamaServer < Provider
      module Encoding
        # @param request [Lain::Request]
        # @return [Hash{String=>Object}] the /v1/chat/completions body
        def encode(request)
      end
    end
  end
end
```

**Stop and report if:**
- `spec/lain/provider/ollama/encoding_spec.rb` or `spec/provider_construction_discipline_spec.rb` needs an edit: this card creates only new files; an edit means the module nesting is wrong. Open the module inside `class LlamaServer < Provider`, the class T219 lands. If `lib/lain/provider/llama_server.rb` is missing when this card boots, Zeitwerk makes `LlamaServer` an implicit Module for the `llama_server/` directory and the boot fails with `TypeError: LlamaServer is not a class`: that means T219 has not landed, so stop rather than create the class file here.
- The 27b rejects `stream_options` or `chat_template_kwargs` (T220 findings): follow the findings.

---

### T223: Decode a chat completions body into a Response          [risk: medium]

**Depends on:** T219, T220
**Files:** `lib/lain/provider/llama_server/decoding.rb` (create), `spec/lain/provider/llama_server/decoding_spec.rb` (create)
**Reuse:** `lib/lain/provider/ollama/decoding.rb` (block shapes `decode_content`, `tool_use_block`, `parse_arguments`, `build_usage`, the empty-answer and truncated rules, the `wire_stop_reason` `else`), `lib/lain/stop_reason.rb`, `lib/lain/response.rb`, the fixtures from T220
**Shared-file wiring:** none
**Reachable from:** `Provider::LlamaServer#complete` (T227) and `Provider::Reassembly` (T226)

**Acceptance criteria**

```gherkin
Scenario: a plain answer
  Given spec/fixtures/llama_server/chat_sync.json
  When it is decoded with ceiling 300
  Then the Response has 1 text block, stop_reason end_turn, and usage whose input_tokens plus cache_read_input_tokens equal the server's prompt token count

Scenario: reasoning becomes a thinking block
  Given a body whose message has reasoning_content and content
  When it is decoded
  Then the content holds a thinking block before the text block, in the shape Ollama's decoder produces

Scenario: tool calls
  Given spec/fixtures/llama_server/chat_tool_sync.json
  When it is decoded
  Then each tool_calls entry is a tool_use block with the server's id, the name, and arguments parsed from the JSON String into a Hash, and stop_reason is tool_use even though finish_reason is tool_calls

Scenario: a spent ceiling is not a full window
  Given spec/fixtures/llama_server/chat_length.json and ceiling equal to the tokens generated
  When it is decoded
  Then stop_reason is max_tokens
  And the same body with fewer tokens generated than the ceiling decodes to context_full

Scenario: an unseen finish_reason is not a crash
  Given a body whose finish_reason is "something_new"
  When it is decoded
  Then stop_reason is unknown, normalized through StopReason.normalize

Scenario: an empty answer does not settle
  Given a body with empty content, no tool_calls and finish_reason stop
  When it is decoded
  Then stop_reason is malformed, as Ollama's decoder treats a silent reply

Scenario: unparsable tool arguments
  Given a tool call whose arguments String is not JSON
  When it is decoded
  Then the Response is malformed and carries the raw String, and nothing raises
```
Spec file: `spec/lain/provider/llama_server/decoding_spec.rb`

**Interface**

```ruby
module Decoding
  # @param body [Hash] a chat.completion object, whole or assembled from a stream
  # @param ceiling [Integer, nil] the max_tokens the request sent
  # @param journal [#<<] where a stray-output record would land
  # @return [Lain::Response]
  def build_response(body, ceiling, journal)
end
```

**Stop and report if:**
- Fixtures show the model's own tool markup left in `content` (Ollama's decoder repairs `stray_markup` and `prose_tool_call`): do not port those repairs in this card; record what was seen in a stop report so the main session can add a card.
- `finish_reason` and the tool_calls disagree in a fixture (tool_calls present, reason "stop"): derive `tool_use` from the presence of calls, as the Ollama arm does, and say so.

---

### T224: Fold a server-sent-event stream into one chat completion body          [risk: medium]

**Depends on:** T219, T220
**Files:** `lib/lain/provider/llama_server/stream_assembler.rb` (create), `spec/lain/provider/llama_server/stream_assembler_spec.rb` (create)
**Reuse:** `lib/lain/provider/ollama/stream_assembler.rb` (`feed`, `result`, `reset`, `truncation`, the `Truncation` kinds, buffering of a split line), `lib/lain/provider/anthropic/stream_assembler.rb` (SSE line handling), `spec/lain/provider/ollama/stream_assembler_spec.rb` (the shape of the cases), fixtures `chat_stream.sse`, `chat_tool_stream.sse`, `chat_reasoning_stream.sse`
**Shared-file wiring:** none
**Reachable from:** `Provider::LlamaServer#complete` streaming path (T227) and `Provider::Reassembly` (T226)

**Acceptance criteria**

```gherkin
Scenario: text and reasoning deltas fold
  Given the chat_reasoning_stream.sse fixture fed in 1 chunk
  When result is read
  Then the body's message has the whole reasoning_content and the whole content, and the finish_reason and usage of the last frames

Scenario: the same bytes in any split fold the same
  Given the chat_tool_stream.sse fixture fed 1 byte at a time, then in 1 chunk
  When both results are read
  Then the 2 bodies are equal

Scenario: streamed tool arguments are joined by index
  Given a stream whose tool call arguments arrive in 5 fragments for index 0 and 3 for index 1
  When result is read
  Then tool_calls has 2 entries in index order, each with its id, name and the arguments String joined whole

Scenario: a stream that never finished is reported
  Given a fixture cut before its finish_reason frame and before [DONE]
  When truncation is read
  Then it names a kind and the frames and tool_calls seen, and result carries finish_reason nil so the decoder reports truncated

Scenario: a retried attempt does not splice
  Given half a stream fed, then reset, then a whole stream fed
  When result is read
  Then the body is the whole stream's alone

Scenario: a corrupt data line raises JSON::ParserError
  Given a data line that is not JSON
  When it is fed and result read
  Then JSON::ParserError is raised, so the provider can wrap it as the Ollama arm does
```
Spec file: `spec/lain/provider/llama_server/stream_assembler_spec.rb`

**Interface**

```ruby
class StreamAssembler
  def initialize; end
  def reset; end                 # discard a retried attempt's partial state
  def feed(chunk); end           # returns self
  def result; end                # => Hash, a chat.completion object
  def truncation; end            # => Hash or nil, as Ollama::StreamAssembler#truncation
end
```

**Stop and report if:**
- The fixture shows tool-call deltas without `index`: fold by position and report.
- The usage or timings arrive in a frame with empty `choices`: handled here, but if they arrive only on a header or not at all, T223's usage rule needs the Response usage to be zero-filled and the finding in a stop report.

---

### T225: Open the llama-server transport and its deployment          [risk: medium]

**Depends on:** T219
**Files:** `lib/lain/provider/llama_server/transport.rb` (create), `lib/lain/provider/llama_server/deployment.rb` (create), `spec/lain/provider/llama_server/transport_spec.rb` (create), `spec/lain/provider/llama_server/deployment_spec.rb` (create)
**Reuse:** `lib/lain/provider/ollama/transport.rb` (`Provider::HTTP::Provider` subclass, `configuration_options`, `probe_connection`, `terminating`, `install_on_data`, `streamed_failure_of`), `lib/lain/provider/ollama/deployment.rb` (`LOCAL_REQUEST_TIMEOUT` 300, `LOCAL_MAX_RETRIES` 3, `stream_stall_timeout = request_timeout - STALL_MARGIN`, `apply(config)`), `lib/lain/provider/ollama/streamed_failure.rb` and `lib/lain/provider/ollama/retry_tap.rb` (reused as they are, as `Provider::Anthropic::StreamAssembler` already reuses `Ollama::RetryTap`), `lib/lain/provider/http/configuration.rb` (`option`)
**Shared-file wiring:** none
**Reachable from:** `Provider::LlamaServer#initialize` (T227)

Declares its own configuration option `llama_server_api_base` through `configuration_options`, as the ollama transport declares `ollama_api_base`, so `Provider::HTTP::Configuration` needs no edit. Paths: `v1/chat/completions` for the round trip; `health`, `props`, `slots`, `v1/models` for probes (paths per T220; if T220 shows a different path, T220's wins).

**Acceptance criteria**

```gherkin
Scenario: a sync post reaches the chat path
  Given a transport on http://127.0.0.1:8099 and a stubbed POST /v1/chat/completions
  When sync_post is called with a body
  Then the request goes to that path with a JSON body and the parsed response body is returned

Scenario: a stream yields raw chunks
  Given a stubbed SSE response in 3 chunks
  When stream is called with a block
  Then the block receives every byte in order and the call returns when the server closes

Scenario: a mid-stream failure keeps its message
  Given a stream that sends an error frame then closes
  When stream is called
  Then the raised Provider::HTTP::Error carries the frame's message, through StreamedFailure

Scenario: probes use the short budget
  Given a server that does not answer
  When props is called
  Then it fails within the probe timeout of 2 seconds, not the completion path's retries

Scenario: the deployment states the local envelope
  Given Deployment.local
  Then request_timeout is 300, max_retries is 3, stream_stall_timeout is request_timeout minus the stall margin, capabilities are streaming and structured_output, cache_profile is NO_CACHING, and there is no Authorization header
```
Spec file: `spec/lain/provider/llama_server/transport_spec.rb`, `spec/lain/provider/llama_server/deployment_spec.rb`

**Interface**

```ruby
class Transport < Provider::HTTP::Provider
  DEFAULT_API_BASE = "http://127.0.0.1:8099"
  def sync_post(payload, headers = {}, attempt:, frame:)   # => Faraday::Response
  def stream(payload, headers = {}, attempt:, frame:, &on_chunk)
  def health; end
  def props; end
  def models; end
end
```

**Stop and report if:**
- `Ollama::StreamedFailure` expects NDJSON error lines and cannot read an SSE error frame (read `lib/lain/provider/ollama/streamed_failure.rb` first): stop, and report whether a sibling `LlamaServer::StreamedFailure` is needed, which is a new card.
- The 2 specs for the vendored HTTP layer (`spec/lain/provider/http/error_middleware_spec.rb`) name `Ollama::StreamedFailure` in a way that a second user breaks: they must stay green untouched.

---

### T226: Register llama-server's two wire formats for the response WAL and replay          [risk: high]

**Depends on:** T219, T223, T224; also after T80 (they edit the same files; order set at assembly)
**Files:** `lib/lain/provider/response_wal.rb`, `lib/lain/provider/reassembly.rb`, `lib/lain/provider/llama_server/retry_tap.rb` (create), `spec/lain/provider/response_wal_spec.rb`, `spec/lain/provider/reassembly_spec.rb`, `spec/lain/provider/llama_server/retry_tap_spec.rb` (create)
**Reuse:** `lib/lain/provider/ollama/retry_tap.rb` (its `open_frame` hardcodes `"ollama-ndjson"` and `"ollama-json"`; subclass it and override only `open_frame`), `lib/lain/provider/anthropic/retry_tap.rb` (precedent for a per-provider wire label), `Reassembly::DECODERS`, `ResponseWal::WIRES` (closed list, checked at `response_wal.rb:182`)
**Shared-file wiring:** none
**Reachable from:** `Provider::LlamaServer#initialize` builds `LlamaServer::RetryTap` (T227); `lain resume` salvage reads `Reassembly.call` for any frame in the session WAL

This is the card most easily forgotten: the WAL accepts only the 4 wire labels in `ResponseWal::WIRES`, and a frame with an unknown wire raises `ArgumentError` at write, or "no reassembly for wire" at replay. A provider that reused `Ollama::RetryTap` would tag its SSE bytes `ollama-ndjson` and a crashed session would recover as an empty turn (the failure `reassembly.rb` documents).

**Acceptance criteria**

```gherkin
Scenario: a streaming frame is labelled llama-server-sse
  Given a LlamaServer::RetryTap and a spool that records frames
  When open_frame is called with stream true
  Then the frame's wire is "llama-server-sse"; with stream false it is "llama-server-json"

Scenario: the WAL accepts and replays the new wires
  Given a frame written with wire "llama-server-sse" holding spec/fixtures/llama_server/chat_tool_stream.sse
  When it is read back through ResponseWal and Reassembly.call with the request's ceiling
  Then the Response equals the one T223 decodes from the same stream folded by T224, tool_use blocks included

Scenario: a crash-cut stream recovers as truncated, not empty
  Given a frame with wire "llama-server-sse" marked incomplete, cut mid tool call
  When it is reassembled
  Then the Response has stop_reason truncated

Scenario: an unknown wire still fails loudly
  Given a frame with wire "llama-server-xml"
  When it is written
  Then ArgumentError is raised
```
Spec file: `spec/lain/provider/response_wal_spec.rb`, `spec/lain/provider/reassembly_spec.rb`, `spec/lain/provider/llama_server/retry_tap_spec.rb`

**Stop and report if:**
- Any other reader enumerates wire names (`grep -rn "ollama-ndjson" lib spec` finds a place beyond `response_wal.rb`, `reassembly.rb`, `retry_tap.rb` and their specs): add it to the card's work and say so in the report.
- `spec/lain/provider/ollama/retry_tap_spec.rb` fails: the subclass must not change the parent.
- A session-file salvage spec (`spec/lain/cli/session_file_spec.rb` or `SessionRecord::Salvage` specs) pins the wire count at 4: update it and name it.

---

### T227: Build Provider::LlamaServer, one round trip, sync and streaming          [risk: high]

**Depends on:** T219, T222, T223, T224, T225, T226
**Files:** `lib/lain/provider/llama_server.rb` (T219's shell), `spec/lain/provider/llama_server_spec.rb` (T219's spec), `spec/lain/provider/llama_server_streaming_spec.rb` (create)
**Reuse:** `lib/lain/provider/ollama.rb` (`#complete`, `dispatch`, `sync_body`, `stream_body`, `note_truncated_stream`, `build_config`, `journaled_retries`, `wrap_error`/`WindowExceededError`), `Provider::ErrorWrapping`, `Provider::Admitted` (kept), `Provider::Mock` (stays the double for callers), `lib/lain/telemetry/truncated_stream.rb`
**Shared-file wiring:** none
**Reachable from:** `CLI::Backend#provider` (T229), which passes `channel:, queue:, journal:, spool:, http_middleware:`

This card fills T219's shell and replaces its raising `#complete`; T219's "the shell refuses a round trip" example is deleted with it, and the "loads as a Provider" example stays. Deliberately absent: `Residency` (one model per server), a deployment for the hosted case (there is only a local deployment), and Ollama's balance and quota paths. `capabilities` is `%i[streaming structured_output]` read from the deployment, never a literal copy. The class is a `Provider`: one round trip, never a loop; `StopReason` mapping lives in T223 and ends in an `else`.

**Acceptance criteria**

```gherkin
Scenario: a sync round trip
  Given a LlamaServer on a stubbed server answering spec/fixtures/llama_server/chat_sync.json
  When complete is called with a Request, stream false
  Then it returns a Response with the text and usage, and 1 POST /v1/chat/completions was made

Scenario: a streamed round trip with a tool call
  Given a stubbed SSE answer from chat_tool_stream.sse
  When complete is called with stream true
  Then the Response has the tool_use block and stop_reason tool_use, and the chunks reached the spool frame in order

Scenario: a truncated stream is journaled
  Given a stream cut before its finish frame
  When complete is called
  Then a Telemetry::TruncatedStream record lands in the journal and the Response stop_reason is truncated

Scenario: an oversized prompt is a window refusal
  Given the stubbed error from spec/fixtures/llama_server/error_window_exceeded.json
  When complete is called
  Then LlamaServer::WindowExceededError is raised, an APIStatusError that includes Lain::WindowExceeded and carries the prompt and window token counts the fixture holds

Scenario: it declares itself honestly
  Then capabilities is the deployment's, cache_profile is NO_CACHING, and a Context combinator requiring prompt_caching degrades under the :degrade policy, journaled

Scenario: a second request waits its turn
  Given 2 threads calling complete against one endpoint
  Then the second enters Admission after the first finishes, and a ProviderWait record is journaled when queue is true

Scenario: a retry rotates the frame
  Given the first attempt returns 503 after 2 chunks and the second succeeds
  Then the spool holds 2 frames and the Response is built from the second alone
```
Spec file: `spec/lain/provider/llama_server_spec.rb`, `spec/lain/provider/llama_server_streaming_spec.rb`

**Interface**

```ruby
class LlamaServer < Provider
  include Encoding
  include Decoding
  include ErrorWrapping.under(Lain::Error)
  include Admitted

  class WindowExceededError < APIStatusError
    include Lain::WindowExceeded
  end

  DEFAULT_MODEL = "qwen3.8:27b"

  def self.local(**options) = new(**options)   # same discipline as Ollama.local
  def initialize(transport: nil, config: nil, channel: Channel::Null.instance, retries: nil,
                 sink: Sink::Null.new, api_base: nil, queue: true, journal: Channel::Null::INSTANCE,
                 deployment: Deployment.local, spool: nil, http_middleware: [])
  def capabilities; end
  def cache_profile; end
  def encode(request); end
  def complete(request); end
end
```

**Stop and report if:**
- `spec/provider_construction_discipline_spec.rb` lists `ENDPOINT_PROVIDERS = %w[Anthropic Ollama]` and scans only those: this card builds no production construction site, so it stays green here; T229 adds `LlamaServer` to that list. If a `lib/` file other than T229's constructs `LlamaServer.new`, stop.
- The oversized-prompt error body in T220's fixture carries no token counts: the `WindowExceededError` criterion changes to a plain `APIStatusError` with the message, and T228's window answer is then the only source of the window.
- `lib/lain/provider/ollama.rb` would need editing to share a helper: stop and report; copying 10 lines is cheaper than coupling the two arms.

---

### T228: Answer window, model and serving questions from llama-server's probes          [risk: medium]

**Depends on:** T227, T220
**Files:** `lib/lain/provider/llama_server.rb`, `spec/lain/provider/llama_server_probes_spec.rb` (create)
**Reuse:** `Provider#window_probe`, `WindowProbe::{NONE_RESIDENT, UNREACHABLE}`, `Provider#serves?`, `Serving`, `#model_capabilities`, `#model_identity`, `#trained_context_tokens`, `lib/lain/provider/ollama.rb` (`window_probe`'s rescue shape, `UNANSWERED`, `asked`), fixtures `props.json`, `slots.json`, `models.json`, `health_ready.json`, `health_loading.json`
**Shared-file wiring:** none
**Reachable from:** `CLI::Backend::WindowBook` and `CLI::Backend::NumCtx` through `backend.provider` (T230); `Wiring::Header` calls `model_identity` at launch (`lib/lain/cli/wiring/header.rb:21`); `ChatLaunch#refuse_before_launch!` calls `backend.thinking.extra` (`chat_launch.rb:373`), which calls `provider.thinking_levels(model)` (`cli/backend/thinking.rb:30`)

Ollama learns the served window from `/api/ps`. A llama-server states one window for its one slot. Per T220, read it from the path the findings name (props `default_generation_settings.n_ctx` or slots `n_ctx`) and nowhere else. A `/slots` entry shows the per-slot window, which with `kv_unified = 'false'` and `-np 1` equals the `-c` value (`n_ctx_slot = 32768` in the research log).

`#thinking_levels(model)` must exist. `Backend::Thinking#extra` calls `@backend.provider.thinking_levels(@backend.model)` with no `respond_to?` guard (`cli/backend/thinking.rb:30`), and only `Provider::Ollama` defines it today (`provider/ollama.rb:442`), so a `--think` launch on a llama-server would die of `NoMethodError` in the preflight. A llama-server's thinking is the chat template's on/off switch (`chat_template_kwargs.enable_thinking`, T222), not a graded level. So the method answers `LEVELS = %w[on off].freeze` when T220's findings show the served template takes `enable_thinking` (the `/props` field they name, such as `chat_template`, read once per provider), and `nil` otherwise or when the probe fails. A `nil` is "the server did not say", as on ollama, so `Thinking#refuse` raises its "think ... cannot be checked: no thinking metadata from <model>" refusal (`cli/backend/thinking.rb:38-41`) rather than sending a level the template may ignore. How a level reaches the wire is T230's.

**Acceptance criteria**

```gherkin
Scenario: the served window comes from the server
  Given a stubbed props answer whose served window is 32768
  When context_window_tokens is asked for "qwen3.8:27b"
  Then it answers 32768, and the provider asked for no trained maximum

Scenario: an unreachable server is distinguished
  Given nothing listening
  When window_probe is asked
  Then it is WindowProbe::UNREACHABLE after at most the probe timeout, not NONE_RESIDENT

Scenario: a server still loading answers nothing resident
  Given health reports loading (the status T220 recorded)
  When window_probe is asked
  Then it is NONE_RESIDENT, so the conservative fallback applies and nothing over-estimates

Scenario: trained maximum is never invented
  When trained_context_tokens is asked
  Then it is nil, so a flag cannot be refused against a number the server does not state

Scenario: serving
  Given a server whose models list names a different model than the one asked, as T220's findings define a mismatch
  When serves? is asked
  Then it is NOT_SERVED; an unreachable server and a matching model answer UNKNOWN and SERVED respectively

Scenario: identity
  When model_identity is asked
  Then it carries the digest or path basename the findings name and the quant if the server states one, and ModelIdentity::UNRECORDED otherwise

Scenario: thinking levels are the template's switch
  Given a stubbed props answer whose served chat template takes enable_thinking, as T220 recorded it
  When thinking_levels is asked for "qwen3.8:27b"
  Then it answers ["on", "off"]

Scenario: a template with no switch cannot be checked
  Given a stubbed props answer whose template does not take enable_thinking, or nothing listening
  When Backend::Thinking.new(level: "on", backend:) over this provider is asked for extra
  Then it raises Backend::Thinking::Invalid saying "cannot be checked", and no NoMethodError is raised
```
Spec file: `spec/lain/provider/llama_server_probes_spec.rb`

**Interface**

```ruby
class Provider::LlamaServer
  LEVELS = %w[on off].freeze
  def thinking_levels(_model) = ...   # LEVELS when the served template takes enable_thinking; nil when it does not say
end
```

**Stop and report if:**
- T220 shows no field that says whether the template takes `enable_thinking`: answer `nil`, so every `--think` is refused as "cannot be checked", and report it
- T220 shows no field that states the served window: leave `context_window_tokens` nil and report, so the conservative 8,192 fallback governs and compaction fires early. Never answer the model's trained maximum (`Provider#context_window_tokens` header).
- `spec/lain/provider/llama_server_spec.rb` (T227) also edits `llama_server.rb`: this card runs after T227, so no overlap; if both are in flight, stop.

---

### T229: Make --provider llama-server a Backend arm          [risk: high]

**Depends on:** T227; also after T65 (they edit the same files; order set at assembly)
**Files:** `lib/lain/cli/backend.rb`, `lib/lain/cli/backend/llama_server_tier.rb` (create), `lib/lain/cli/backend/ollama_tier.rb`, `spec/lain/cli/backend_spec.rb`, `spec/lain/cli/backend/llama_server_tier_spec.rb` (create), `spec/lain/cli/backend/ollama_tier_spec.rb`, `spec/provider_construction_discipline_spec.rb`
**Reuse:** `Backend::PROVIDERS` and `Backend.validated`, `Backend#provider` (the `case name` and its `egress = egress_entries(journal, requester)` line), `OllamaTier` (`claims_base?`, the key-never-held pattern, `default_model`), `Backend::Endpoint` (`--api-base` validation), `Backend#default_model`
**Shared-file wiring:** none
**Reachable from:** `CLI::Backend#provider` is called from `CLI::Wiring` (`lib/lain/cli/wiring.rb:735`), `Bench::CLI`, `Tier`, and `Summarizer`

`PROVIDERS` becomes `%w[anthropic ollama ollama-cloud llama-server]`, which also feeds the `--provider` and `--summarizer-provider` help text and `followed_provider` (an unflagged summarizer follows a llama-server chat, which is wanted: the same model, no swap).

**The base-claim trap.** `OllamaTier.claims_base?(name, chat_provider)` returns true for any tier when `chat_provider` is not in `OllamaTier::NAMES`. With `--provider llama-server --api-base http://127.0.0.1:8099 --summarizer-provider ollama`, the ollama summarizer would be handed llama-server's base: the wrong-host mistake that class's header describes. The rule must treat llama-server as an arm that owns a base.

**Acceptance criteria**

```gherkin
Scenario: the arm is selectable and built through Backend
  Given Backend.new with provider "llama-server" and model "qwen3.8:27b"
  When provider is called
  Then it returns a Provider::LlamaServer dialling http://127.0.0.1:8099, with the chat's channel, journal, spool and queue forwarded

Scenario: a custom base reaches only its own arm
  Given provider "llama-server", api_base "http://127.0.0.1:9000" and summarizer_provider "ollama"
  When both tiers' providers are built
  Then the chat provider dials 9000 and the ollama summarizer dials http://localhost:11434

Scenario: and the other way round
  Given provider "ollama", api_base "http://box:11434" and summarizer_provider "llama-server"
  Then the ollama chat dials box:11434 and the llama-server summarizer dials its default

Scenario: the default model
  Given provider "llama-server" and no --model
  Then Backend#model is "qwen3.8:27b"

Scenario: a bad base refuses at construction
  Given provider "llama-server" and api_base "localhost:8099"
  When Backend.new is called
  Then Backend::InvalidEndpoint is raised naming --api-base

Scenario: an unknown name still lists the set
  Given provider "llama-srv"
  Then UnknownProvider names all 4 providers

Scenario: construction discipline sees the new arm
  Given spec/provider_construction_discipline_spec.rb scanning lib/
  Then LlamaServer is in ENDPOINT_PROVIDERS and the only construction site is in cli/backend/llama_server_tier.rb, with a journal: keyword
```
Spec file: `spec/lain/cli/backend_spec.rb`, `spec/lain/cli/backend/llama_server_tier_spec.rb`, `spec/lain/cli/backend/ollama_tier_spec.rb`, `spec/provider_construction_discipline_spec.rb`

**Interface**

```ruby
class Backend
  class LlamaServerTier
    NAME = "llama-server"
    def self.default_model = Provider::LlamaServer::DEFAULT_MODEL
    def initialize(chat: true, api_base: nil); end
    def provider(channel:, queue:, journal:, spool: Provider::Spool::Null.new, http_middleware: [])
  end
end
```

**Stop and report if:**
- `Backend#initialize` builds `ollama_tier(name)` for both tier names to run its refusals (`lib/lain/cli/backend.rb`, the `[profile.provider, summarizer_name].each` line): for a llama-server name that builds an `OllamaTier` for a name it does not own. This card must route the llama-server name to its own tier and leave `ollama_tier` for the 2 ollama names. If `skill_locals` (`SkillLocals.new(...) { ollama_tier(provider_name) }`) then raises for the new name, stop and report: it is read at launch.
- `spec/lain/cli/backend_spec.rb` pins `PROVIDERS` to 3 entries or the help text to a literal list: update and name it.
- `Backend#provider` must pass `egress` into the new arm: `http_middleware: egress`. If it is not passed, T231's spec fails, so do not defer it to T231.

---

### T230: Give a llama-server chat its own sampler, effort and notice rules          [risk: medium]

**Depends on:** T229, T228, T125 (it edits `lib/lain/cli/wiring/judge_source.rb` first: `thinking_off` gains the configured level)
**Files:** `lib/lain/cli/backend.rb`, `lib/lain/cli/backend/startup_notices.rb`, `lib/lain/cli/exe/model_flags.rb`, `lib/lain/provider/llama_server/encoding.rb` (T222's; the level mapping), `spec/lain/cli/backend_spec.rb`, `spec/lain/cli/backend/startup_notices_spec.rb`, `spec/lain/cli/backend/window_book_spec.rb`, `spec/lain/provider/llama_server/encoding_spec.rb`, `spec/lain/cli/backend/thinking_spec.rb`, `lib/lain/cli/wiring/judge_source.rb` (`thinking_off`, `judge_source.rb:27-33`), `spec/lain/cli/wiring/judge_source_spec.rb`
**Reuse:** `Backend#sampler_extra` (returns `hosted_sampler_extra` unless `ollama_chat?`), `Backend#effort_rejected?`, `Backend#tier_options` and `shares_chat_runner?` (`RUNNER_KEYS` carry only for an ollama chat), `StartupNotices#hosted` and `#ollama`, `Backend::WindowBook::Run`, `lib/lain/cli/exe/model_flags.rb` (the `--api-base` help string says "ollama arms only")
**Shared-file wiring:** none
**Reachable from:** `Backend#context` (every chat), `Backend#startup_notices`, `WindowBook::Run.new(provider:, model:, cloud:, num_ctx:)` in `Backend#window_run`

Without this card a llama-server chat runs through the hosted-Anthropic branches: `sampler_extra` filters through `AnthropicEncoding.refused_sampling`, `effort_rejected?` calls `AnthropicEncoding.effort_accepted?` on a Qwen model id, and the startup notices say a hosted-sampling flag was ignored.

`--think` maps onto the template switch. `Backend::Thinking#extra` checks the level against T228's `thinking_levels` (`on`, `off`) and answers `{ Provider::Ollama::Encoding::THINK_KEY => level }` (`cli/backend/thinking.rb:32`; the judge tier merges the same key at `cli/wiring/judge_source.rb:33`), so the Request's `extra` carries `"think" => "on"` or `"off"`. T222's encoder already lifts a `think` extra into `chat_template_kwargs` and sends no top-level `think`; this card makes it map `"on"` to `enable_thinking: true` and `"off"` to `enable_thinking: false`, keeps a Boolean as it is (`oracle/model.rb:143` sends `false`), and raises `ArgumentError` naming the value for any other, which `Thinking` has already refused at launch. No `--think` sends no `chat_template_kwargs.enable_thinking`, so the template's own default applies.

The judge must not reason on a llama-server chat either. `JudgeSource.thinking_off` (`judge_source.rb:27-33`) sends
`false` only to a model that lists `false`, and a graded name only when every name is graded, so T228's `on`, `off`
send nothing today and the judge runs at the template's default, which may be thinking on. Add a branch after the
`false` one: `elsif levels.include?("off") then "off"`, so the judge's request carries `"think" => "off"` and the
encoder above maps it to `enable_thinking: false`.

**Acceptance criteria**

```gherkin
Scenario: sampler flags reach the wire as typed
  Given provider "llama-server", temperature 0 and seed 42
  When Backend#context is built and the Request encoded
  Then extra has temperature 0 and seed 42, and no num_batch, num_ctx or keep_alive

Scenario: effort is never sent and never refused
  Given provider "llama-server" and effort "high"
  Then effort_rejected? is false, the Context carries no effort, and startup_notices says once that the llama-server chat ignores --effort

Scenario: a secondary tier on the same server carries nothing
  Given a llama-server chat and a summarizer on the same arm and model
  Then tier_options is empty, since there is no runner key to share

Scenario: the window comes from the server through the real book
  Given a stubbed server serving 32768 and a Backend on llama-server
  When context_window is read
  Then the book answers 32768 with provenance probed, and with the server down it answers the conservative fallback, not a trained maximum

Scenario: --num-ctx is refused honestly
  Given provider "llama-server" and --num-ctx 65536
  Then Backend.new raises naming --num-ctx and saying a llama-server's window is fixed at launch by its -c flag, since the flag cannot be sent per request

Scenario: help text names the arm
  Then --api-base's help says it applies to the ollama arms and llama-server

Scenario: --think on reaches the template switch
  Given provider "llama-server", a stubbed props answer whose template takes enable_thinking, and --think on
  When ChatLaunch's preflight runs backend.thinking.extra and Backend#context's Request is encoded
  Then the body's chat_template_kwargs has enable_thinking true, and no top-level think key is sent

Scenario: --think off reaches the template switch
  Given provider "llama-server", a stubbed props answer whose template takes enable_thinking, and --think off
  When ChatLaunch's preflight runs backend.thinking.extra and Backend#context's Request is encoded
  Then the body's chat_template_kwargs has enable_thinking false, and no top-level think key is sent

Scenario: the judge turns a llama-server model's thinking off
  Given a judge tier whose thinking_levels are "on" and "off"
  When JudgeSource builds the judge's extra
  Then it carries "think" => "off"
  And for levels false, "low" and "high" it still carries false, and for "low" and "high" alone it carries "low"

Scenario: a graded level is refused at launch
  Given provider "llama-server", the same props, and --think high
  When ChatLaunch's preflight runs
  Then it raises Backend::Thinking::Invalid saying the model accepts on, off, before any request is sent
```
Spec file: `spec/lain/cli/backend_spec.rb`, `spec/lain/cli/backend/startup_notices_spec.rb`, `spec/lain/cli/backend/window_book_spec.rb`, `spec/lain/cli/backend/thinking_spec.rb`, `spec/lain/provider/llama_server/encoding_spec.rb`, `spec/lain/cli/wiring/judge_source_spec.rb`

**Stop and report if:**
- T220 shows the template reads a string `enable_thinking` or another key: map to what the findings show and say so, since T222's scenario assumes a Boolean
- Refusing `--num-ctx` conflicts with a spec that expects it to be accepted for every non-hosted provider: read `spec/lain/cli/backend/num_ctx_spec.rb` (if present) and `chat_flags_spec` first, and report instead of changing their meaning.
- `Backend::WindowBook::Served` matches model names with `Provider::Ollama#runs?` semantics (its docstring says "the SAME set"): if a llama-server's window is dropped when the asked name is not the resident one, the criterion above fails; fix by passing the name through, and say so.

---

### T231: Pin that the egress guard and identity alias wrap a llama-server request          [risk: high]

**Depends on:** T229
**Files:** `spec/lain/cli/backend/llama_server_egress_spec.rb` (create)
**Reuse:** `spec/lain/cli/backend_spec.rb` lines 503 to 551 ("the egress guard on every provider": `bound(backend_for(...))`, `literals_of`, `ask`), `lib/lain/cli/backend/egress_literals.rb` (`#entries`, `#guard`, `identity:`), `lib/lain/provider/http/egress_guard.rb` (`Refused`, `aliased_scan`), `spec/lain/provider/http/egress_guard_spec.rb`
**Shared-file wiring:** none
**Reachable from:** `CLI::Backend#provider` -> `LlamaServerTier#provider(http_middleware:)` -> `Provider::LlamaServer#build_config` (config.http_middleware); the production binding is `CLI::Wiring` calling `backend.egress_literals.bind(...)` at `backend.rb` `attach`

The guard is installed on every provider by `Backend#provider` computing `egress = egress_entries(journal, requester)` before the `case`. This card is the spec that makes the new arm unable to lose it: no injected double between `Backend` and the HTTP stack, only WebMock for the wire.

**Acceptance criteria**

```gherkin
Scenario: a secret in a prompt never leaves
  Given a Backend on provider "llama-server" with egress literals bound to a source refusing a known token
  And a WebMock stub on the server base that would answer
  When the provider completes a Request whose message contains the token
  Then Provider::HTTP::EgressGuard::Refused is raised, the stub was never hit, and an egress_refused record names host "127.0.0.1"

Scenario: the guard is in the stack
  Given the same Backend
  Then the provider's configured http_middleware classes include Provider::HTTP::EgressGuard

Scenario: an unbound guard refuses rather than sends
  Given a Backend whose egress literals were never bound
  When the provider completes any Request
  Then Refused is raised with "egress guard not ready" and nothing is sent

Scenario: the identity alias is applied to the body
  Given the home path, account and host aliasing is on
  When a Request whose message names the home path is completed through the stub
  Then the body the stub received has the placeholder and not the path

Scenario: the summarizer tier is guarded too
  Given summarizer_provider "llama-server" and a bound backend
  When summarizer_provider(...) completes a Request containing the token
  Then Refused is raised, with requester :summarizer

Scenario: the egress hold sees it
  Given supervise_egress "all" and a denying hold
  When the provider completes a Request
  Then the hold was asked once with kind egress and the request was refused
```
Spec file: `spec/lain/cli/backend/llama_server_egress_spec.rb`

**Stop and report if:**
- Any scenario passes before T229's `http_middleware: egress` is wired: then the spec is not exercising the guard (the stub should have been hit or Refused should have come from elsewhere); read the failing-first run before trusting the pass.
- The identity alias scenario cannot be driven without `Sensitivity::Secrets::Identity.session` reading the real home: use the injectable `identity:` of `EgressLiterals.new`, never the real account.

---

### T232: Resolve the model blob and build the podman argv for the patched server          [risk: medium]

**Depends on:** none
**Files:** `lib/lain/llama_rdna.rb` (create), `lib/lain/llama_rdna/container.rb` (create), `lib/lain/llama_rdna/blob.rb` (create), `spec/lain/llama_rdna/container_spec.rb` (create), `spec/lain/llama_rdna/blob_spec.rb` (create)
**Reuse:** the `COMMON` flags of `planning/rdna-boosts-research-2026-11/sweep/scripts/rdna_session.sh` and the best-config flags in `sweep/scripts/phase4.sh` (measured in `sweep/results-sweep.md`, § Best configs); the manifest layout `<models>/manifests/registry.ollama.ai/library/<name>/<tag>` (JSON with `layers[].mediaType` and `digest`, verified read-only for `qwen3.8/27b`: the `application/vnd.ollama.image.model` layer is `sha256:f5f1dd89...`, which is the blob the research mounted)
**Shared-file wiring:** none
**Reachable from:** `bin/llama-rdna` (T233); the class is pure, so no production construction site beyond the script

`Lain::LlamaRdna` has no namespace file today (`ls lib/lain/llama_rdna*` finds nothing), and a directory with no `.rb` beside it becomes an implicit Module, which is the shape `bin/zeitwerk-census` reports. This card creates `lib/lain/llama_rdna.rb` as a docstring module, like `lib/lain/epic.rb`: what the unit is (box tooling that launches the patched llama-server container on this GPU, beside ollama) and that nothing under it is a `Provider`. T233, T234 and T239 write under `lib/lain/llama_rdna/` and depend on this card for that file.

Exact argv, the research's recommendation after the 2026-11-26 sweep (MTP only, at draft depth 5):
`podman run --rm --name rdnaboost --network=host --device /dev/kfd --device /dev/dri --group-add video -v <models>/blobs:/models:ro ghcr.io/stew675/llama-cpp-rdna-boosts:server-rocm-10.2-v18-919794500-r366 -m /models/<blob> -c 32768 -fa on -ctk q8_0 -ctv q8_0 -ngl 99 -np 1 --port 8099 --host 127.0.0.1 --no-webui -b 2048 -ub 2048 --spec-type draft-mtp-adaptive --spec-draft-n-max 5 --spec-draft-mtp-vocab 65536`

Why each flag that differs from the fork's defaults is there:
- **`-ub 2048`:** adds about 9% to prefill over 512 (1,304 vs 1,193 tok/s at 7.5k). A batch of 8192 was no better and costs 1.2 GiB more.
- **`--spec-draft-n-max 5`:** ties depth 3 on ordinary decode and wins on repetitive text (119 vs 108). A depth of 1 or 2 also needs `--spec-draft-n-min-adaptive` set to the same value, because its default of 3 sits above the ceiling and drafting stops (39 tok/s, below no MTP at 42). The argv never sets a depth under 3.
- **`--spec-draft-mtp-vocab 65536`:** lifts repetitive decode to 128. Verification is untouched, so accepted tokens cannot change. A subset of 32768 lowers acceptance (0.54 vs 0.61).
- **No `ngram-mod`:** the README's `draft-mtp-adaptive,ngram-mod` hung on 10.2. On `rocm-7.14.1` it ran, but cost 15% of ordinary decode (68 vs 80) for 6% on repetitive text.

The tag is the release-pinned form, because `CONTAINERS.md` says the moving tags (`server-rocm-10.2`) are overwritten each release. On 2026-11-26 both tags resolved to the same image config, `sha256:2074100bb502a861fe7d5edc4cdb6a4babaa87e72c4a65dd531bc577551b526f` (the ID `podman image inspect --format '{{.Id}}'` prints), so `IMAGE_ID` holds that and status compares it. The moving tag's manifest digest was `sha256:55f08a93...`, but a manifest digest can differ between tags of one image, so it is not the check. `server-rocm-7.14.1-v18-919794500-r366` (digest `sha256:ba64e21c6d5dea71c0b25101f35bc64cccea276d1d1ba32ae824960d119f711c`) tied 10.2 on every cell, and the maintainer recommends it for speculative decoding. It stays the documented alternative (T237), not a second code path.

**Acceptance criteria**

```gherkin
Scenario: the blob is found through ollama's manifest
  Given a temp models dir with a manifest for qwen3.8:27b whose model layer digest is sha256:abc
  When LlamaRdna::Blob.resolve is called for "qwen3.8:27b"
  Then it returns the path blobs/sha256-abc and the path is checked to exist

Scenario: the argv is the research's, exactly
  When LlamaRdna::Container.for(model: "qwen3.8:27b", models_dir:) builds its run argv
  Then it equals the argv above as an Array of Strings, with -ub 2048, --spec-type draft-mtp-adaptive, --spec-draft-n-max 5, --spec-draft-mtp-vocab 65536, and no ngram-mod anywhere

Scenario: the image is pinned by release and its ID is stated
  Then the argv names server-rocm-10.2-v18-919794500-r366, never the moving server-rocm-10.2 tag, and LlamaRdna::Container::IMAGE_ID holds sha256:2074100bb502a861fe7d5edc4cdb6a4babaa87e72c4a65dd531bc577551b526f for the status check to compare

Scenario: extra flags cannot lower the draft depth below the adaptive floor
  When for is called with extra_flags ["--spec-draft-n-max", "2"] and no --spec-draft-n-min-adaptive
  Then it raises ArgumentError naming both flags, since the sweep measured that depth draft nothing and decode slower than no MTP

Scenario: the model must be a model this recipe was measured on
  When for is called with "qwen3-coder:30b"
  Then it raises LlamaRdna::Container::Unsupported saying the draft-mtp flag aborts a model with no MTP layers, as the research measured

Scenario: a missing blob is a named refusal
  Given a manifest naming a blob that is absent
  Then LlamaRdna::Blob::Missing is raised naming the path, and nothing is executed

Scenario: the namespace has its own file
  Given a fresh process
  When require "lain" runs
  Then Lain::LlamaRdna is a Module whose Object.const_source_location is lib/lain/llama_rdna.rb, and Lain::Provider has no Container constant
```
Spec file: `spec/lain/llama_rdna/container_spec.rb`, `spec/lain/llama_rdna/blob_spec.rb`

**Interface**

```ruby
module Lain::LlamaRdna      # lib/lain/llama_rdna.rb, a docstring module
end

class Lain::LlamaRdna::Blob
  class Missing < Lain::Error; end
  def self.resolve(model, models_dir:)   # => String, the blob path
end

class Lain::LlamaRdna::Container
  IMAGE = "ghcr.io/stew675/llama-cpp-rdna-boosts:server-rocm-10.2-v18-919794500-r366"
  IMAGE_ID = "sha256:2074100bb502a861fe7d5edc4cdb6a4babaa87e72c4a65dd531bc577551b526f"
  NAME = "rdnaboost"
  PORT = 8099
  SUPPORTED = %w[qwen3.8:27b].freeze
  class Unsupported < Lain::Error; end

  def self.for(model:, models_dir:, extra_flags: [])
  def run_argv; end          # => Array<String>
  def stop_argv; end         # => ["podman", "stop", "-t", "5", NAME]
  def api_base; end          # => "http://127.0.0.1:8099"
end
```

**Stop and report if:**
- `ls <models>/manifests/registry.ollama.ai/library/qwen3.8/27b` is absent at implementation time: the models dir moved; report and take it from `OLLAMA_MODELS` in `/mnt/nvme/opt/ollama-env.sh` (read the file, never print other lines).
- `bin/zeitwerk-census` reports `Lain::LlamaRdna` as a namespace that is nothing but its index: the docstring module is the fix it asks for, so a report means `llama_rdna.rb` is missing or misnamed.
- An implementer is tempted to run `podman` to test: do not. The spec injects nothing and executes nothing; a class that shells out is T233's.
- `podman image inspect --format '{{.Id}}' ghcr.io/stew675/llama-cpp-rdna-boosts:server-rocm-10.2-v18-919794500-r366` (read-only, no pull) prints a different ID, or the tag is absent locally: the release moved or was never pulled. Report; do not repin to a newer release, because every measurement is from r366.

---

### T233: Add bin/llama-rdna with start, stop and status          [risk: medium]

**Depends on:** T232, T239, T220, T225
**Files:** `bin/llama-rdna` (create), `lib/lain/llama_rdna/container.rb`, `lib/lain/llama_rdna/runner.rb` (create), `spec/lain/llama_rdna/runner_spec.rb` (create), `spec/lain/llama_rdna/container_spec.rb`
**Reuse:** `LlamaRdna::Container` (T232), `LlamaRdna::VramGate` (T239), `bin/box-state` (style), `Exec` runner conventions under `lib/lain/exec/` (check for an existing injected command runner before writing one), `Provider::LlamaServer::Transport#health` for the status probe
**Shared-file wiring:** none
**Reachable from:** the human, at a shell: `bin/llama-rdna start|stop|status`. No lain code calls it; a lain chat never starts a container

`start` must refuse before it runs podman when the GPU is held (T239). The script is a thin Ruby shim: it requires `lain`, builds the objects, prints, and exits. All `$stdout` use stays in `bin/`, outside `lib/`, so the terminal-output cop is not involved. Add to `Container` any flag T220 proved necessary for tool calls (for example `--jinja`).

**Acceptance criteria**

```gherkin
Scenario: start refuses when VRAM is held
  Given a VramGate reporting 21000 MiB used
  When start is run
  Then the exit status is 1, the message names the used and limit MiB and says to stop the holder, and the runner was never asked to run podman

Scenario: start runs the argv and waits for health
  Given a free GPU and a runner double whose podman run backgrounds and whose health turns ready on the 3rd poll
  When start is run
  Then the runner received Container#run_argv, and start returns 0 after health is ready, printing the base URL and the load seconds

Scenario: start fails fast when the container dies
  Given a runner whose container exits during load
  Then start exits 1 printing the last 5 log lines, and does not wait out the 20 minute limit

Scenario: stop is idempotent
  Given no container is running
  When stop is run
  Then it exits 0 and says nothing was running

Scenario: status reports in one line
  Given a container answering health and props
  Then status prints running, the image ID compared with IMAGE_ID, the served window, and the VRAM used; and prints stopped when nothing answers

Scenario: the script boots lain without a model server
  When bin/llama-rdna --help is run in a subprocess
  Then it prints usage and exits 0 without invoking podman
```
Spec file: `spec/lain/llama_rdna/runner_spec.rb`, `spec/lain/llama_rdna/container_spec.rb`

**Stop and report if:**
- An existing injected-command seam exists (`Exec::Run` or similar): reuse it instead of the new `LlamaRdna::Runner`; if none fits, keep `Runner` to 3 methods (`run`, `capture`, `alive?`).
- Shellcheck or `rubocop` object to a `bin/` Ruby file's shebang or `$stdout` use: `bin/*` scripts are not under `lib/`; report if the cop reaches it.
- Do not run `bin/llama-rdna start` while verifying: it needs the GPU. Verify with the doubles and `--help` only.

---

### T234: Add `bin/llama-rdna switch` to free the card from ollama and start the container          [risk: medium]

**Depends on:** T221, T232, T233
**Files:** `bin/llama-rdna`, `lib/lain/llama_rdna/switch.rb` (create), `spec/lain/llama_rdna/switch_spec.rb` (create)
**Reuse:** T221's coexistence verdict; ollama's `/api/ps` and a `/api/generate` request with `keep_alive` 0; `LlamaRdna::VramGate`; `LlamaRdna::Container`
**Shared-file wiring:** none
**Reachable from:** the human: `bin/llama-rdna switch`. Built only if T221 shows the 27b container cannot coexist with a resident ollama model

This card changes ollama's loaded model, not its config: it unloads through the API and never restarts ollama or edits its environment. If T221 finds coexistence works for the models in daily use, drop this card and say so. If T221 shows ollama and the container share the card, the main session logs T234 `landed | dropped per T221`.

**Acceptance criteria**

```gherkin
Scenario: ollama's resident models are released, then the container starts
  Given a stubbed ollama /api/ps listing 1 model and a runner double
  When switch is run
  Then a keep_alive 0 request was sent for that model, the gate was re-checked after VRAM fell, and only then the container argv ran

Scenario: nothing resident means no unload
  Given /api/ps lists no model
  Then no generate request is sent and the container starts

Scenario: it refuses when something else holds the card
  Given VRAM stays above the limit after the unload wait
  Then switch exits 1 naming the used MiB and starts nothing

Scenario: it never touches ollama's process
  Then the spec asserts the runner received no kill, no systemctl, and no signal to any ollama pid

Scenario: ollama reloads on demand afterwards
  Given the container is stopped
  Then switch back is documented as "stop, then the next ollama request reloads", and no code path pre-loads an ollama model
```
Spec file: `spec/lain/llama_rdna/switch_spec.rb`

**Stop and report if:**
- T221 records that ollama reloads an unloaded model unprompted (an open lain chat on `ollama` would do it): the card must say so in its help text; if the unload does not hold, stop and report.
- The unload path needs more than `keep_alive` 0 (a process stop): that edits ollama's runtime beyond the brief, so stop.

---

### T235: Add the :llama_server spec tier and a live provider spec          [risk: low]

**Depends on:** T227, T228
**Files:** `spec/support/llama_server_tag.rb` (create), `spec/integration/provider/llama_server_spec.rb` (create), `spec/lain/vcr_llama_server_posture_spec.rb` (create)
**Reuse:** `spec/support/ollama_tag.rb` (whole file: `OLLAMA_ENABLED`, `OllamaTestServer.unreachable_reason`, the `around` with `ExampleNetwork.permit`, `config.filter_run_excluding`), `spec/support/ollama_cloud_tag.rb`, `spec/integration/provider/ollama_spec.rb`, `spec/lain/vcr_ollama_posture_spec.rb`, `spec/network_posture_spec.rb` (check what it asserts about each tag)
**Shared-file wiring:** `spec/support/tags.rb` comment at line 30: "Three tags reach for `NetworkAccess.permit`: `:api_integration` and `:live` here, `:ollama` in ollama_tag.rb" becomes "Four tags ... `:ollama` in ollama_tag.rb, `:llama_server` in llama_server_tag.rb"; `CLAUDE.md` "Eight tiers are excluded by default" becomes "Nine", adding `:llama_server` to the list and its gate line in the paragraph that names `spec/support/tags.rb` and the two ollama siblings; `spec/lain/vcr_ollama_posture_spec.rb`-style guard in `spec/network_posture_spec.rb` needs no shared edit
**Reachable from:** `bundle exec rspec` loads every `spec/support/*.rb`; the tag is read by example metadata

Gate: `LAIN_LLAMA_SERVER=1` plus a reachable `LLAMA_SERVER_API_BASE` (default `http://127.0.0.1:8099`) whose `/health` answers. Unlike `:ollama` there is no model to pull: the skip reason names `bin/llama-rdna start`.

**Acceptance criteria**

```gherkin
Scenario: default runs skip the tier
  Given no LAIN_LLAMA_SERVER
  When bundle exec rspec spec/integration/provider/llama_server_spec.rb runs
  Then every example is excluded and the run prints how to enable them

Scenario: an enabled tier with no server skips with a reason
  Given LAIN_LLAMA_SERVER=1 and nothing on 8099
  Then each example is skipped (never failed) with a message naming bin/llama-rdna start

Scenario: the live spec round trips against a real server
  Given LAIN_LLAMA_SERVER=1 and the container up
  When a 1-sentence greedy prompt and a 1-tool prompt run through Provider::LlamaServer
  Then the first returns end_turn text and the second a tool_use block with parsed arguments

Scenario: localhost is blocked outside the tier
  Given the default posture
  Then a bare request to 127.0.0.1:8099 raises the WebMock error, as the ollama guard examples prove for 11434
```
Spec file: `spec/integration/provider/llama_server_spec.rb`, `spec/lain/vcr_llama_server_posture_spec.rb`

**Stop and report if:**
- `spec/lain/vcr_ollama_posture_spec.rb` or `spec/network_posture_spec.rb` asserts that nothing under `spec/support` besides the 3 known files calls `NetworkAccess.permit`: the new tag file must use `ExampleNetwork.permit` as the others do, and the guard spec may need its list widened; name it.
- The example count of a bare `rspec` changes by more than the new files' examples: a tag leaked.

---

### T236: Record cassettes for the llama-server provider          [risk: medium]

**Depends on:** T235, T233, T230
**Files:** `spec/support/vcr_configuration.rb`, `spec/fixtures/vcr_cassettes/llama_server_chat_streaming.yml` (create), `spec/fixtures/vcr_cassettes/llama_server_tool_loop.yml` (create), `spec/fixtures/vcr_cassettes/llama_server_props.yml` (create), `spec/lain/provider/llama_server_recorded_spec.rb` (create), `spec/lain/vcr_llama_server_posture_spec.rb`
**Reuse:** `spec/lain/provider/ollama_recorded_spec.rb` (the shape, including its grep guard), `spec/support/vcr_configuration.rb` (`PROVIDERS = { "anthropic", "ollama", "1" }`, the `records:` owner metadata), `spec/support/ollama_probe.rb` (the global `/api/ps` stub that beats a cassette: a llama-server probe stub must not repeat it), `spec/support/cassette_hygiene.rb`
**Shared-file wiring:** none
**Reachable from:** `bundle exec rspec` (cassettes replay offline by default)

Recording needs the container up: `bin/llama-rdna start`, then `LAIN_RECORD=llama-server LAIN_LLAMA_SERVER=1 bundle exec rspec spec/lain/provider/llama_server_recorded_spec.rb`. Check `~/.local/state/lain/locks/suite.lock` first; stop the container after. `LAIN_RECORD=llama-server` must arm only llama-server cassettes: ollama's cassettes stay `:none`.

**Acceptance criteria**

```gherkin
Scenario: recorded examples replay offline
  Given the 3 cassettes
  When bundle exec rspec spec/lain/provider/llama_server_recorded_spec.rb runs with no server and no env
  Then every example passes with no network, including a streamed answer with reasoning and a tool_use round trip through the Agent loop with a Provider::Mock-free provider

Scenario: recording is scoped to its owner
  Given LAIN_RECORD=llama-server
  Then ollama and anthropic cassettes stay in record mode none, and LAIN_RECORD=ollama leaves llama-server's none

Scenario: nothing secret or personal is recorded
  Given the cassette hygiene check
  Then no cassette holds the home path, the account name or a token shape

Scenario: LAIN_RECORD naming no provider still refuses
  Given LAIN_RECORD=llama-srv
  Then ArgumentError names the valid providers including llama-server
```
Spec file: `spec/lain/provider/llama_server_recorded_spec.rb`, `spec/lain/vcr_llama_server_posture_spec.rb`

**Stop and report if:**
- `spec/lain/vcr_configuration_spec.rb` (or the posture spec) pins `PROVIDERS` to 3 keys: update and name it.
- The recording captures the model's thinking text at length (the 27b streams reasoning): trim the prompt so the cassette stays under 200 KB rather than editing recorded bytes.
- The container is not up and cannot be started without stopping ollama's resident model: stop and ask; never unload a model the human may be using.

---

### T237: Record the rdna-boosts measurements and the serving recipe in debugging-ollama.md          [risk: low]

**Depends on:** T233
**Files:** `docs/devs/debugging-ollama.md`
**Reuse:** `planning/rdna-boosts-research-2026-11.md` (Comparison table, Spike findings, § Sweep: tuning the 27b, § Follow-up from the thread, Recommendation, Discarded options), `results.md` (Setup, Failures and caveats, load time and VRAM), `sweep/results-sweep.md` (Images, Headline table, Steps, Best configs, Caveats), `sweep/thermal-join.md`, `bin/llama-rdna` (T233), the existing entry shapes (`## 2026-09-26: upgrade to 0.34.4 ...`) and `### How these were measured` for the traps to cite
**Shared-file wiring:** none
**Reachable from:** deferred: documentation, read by developers; linked from T238's user page

Add one dated entry, `## 2026-11-26: the patched llama-server on the 27b`, newest at the bottom, in the file's own symptom, diagnosis, fix voice. It follows `~/.claude/reference/writing-style.md`: no em dashes, digits for numbers. It carries:
- **The 3-arm table** (A ollama Vulkan, B stock llama-server, C rdna-boosts) with the spread figures, plus the sweep's 27b table (`-ub` 512 to 8192, `rocm-7.14.1`, MTP depth, mtp-vocab, and D, llama.cpp-rdna3).
- **The 27b result:** prefill 5.3x, and ollama's crash at about 15k tokens (`vk::Queue::submit: ErrorDeviceLost`).
- **The serving recipe:** the exact `podman run` argv from T232, with its 4 tuned flags and why each is there, plus `bin/llama-rdna start|stop|status|switch`. Measured: 1,239 to 1,244 tok/s prefill at 7.5k, 1,097 at 30k, decode 75 to 80, 128 on repetitive text, about 20.5 GiB on the card.
- **The MTP-only decision:** the README combo hung on 10.2 (56 tok/s once, then over 340 s on the identical second request), and ran on `rocm-7.14.1` at 68 ordinary and 136 repetitive.
- **The draft-depth trap:** below 3, `--spec-draft-n-min-adaptive` must match `--spec-draft-n-max`.
- **The ROCm line:** `rocm-7.14.1` ties 10.2 and is the maintainer's pick for speculative decoding. Give its pinned tag and digest.
- **Restart variance:** the 5 fresh starts agreed within 1%, so this card shows none of issue #368's two-state behaviour.
- **Issue #373:** a gfx1100 MTP regression since r353, still in r366, so our MTP decode is probably about 3 to 4% low. Watch for the fix release.
- **Power and heat:** every C arm sits at the 290 W cap, so its gains are what 291 W buys. Hotspot peaked at 98C of 110C in the first spike and at 84 to 96C in the sweep, with no drift from start to end.
- **The fallback:** D, llama.cpp-rdna3 on Vulkan. It ties C only with a q4_0 KV cache (with q8_0 its prefill drops to 131), and the Level1Techs study adds a reason to avoid a 4-bit KV cache on tool-call work. It is rebuilt from `sweep/scripts/D-Containerfile`, commit `40e0958e5103369ee67ccec4e23824d191cde761`.
- **What the quality check was and was not:** only 5 greedy prompts, chat path only, no tool calls, no KL check until Q12, which runs it on 20k to 32k agent transcripts because the damage the study found grows with context.
- **The pinned risks:** the fork is pinned to llama.cpp `919794500`, release `v18-919794500-r366`, and image ID `sha256:2074100bb502...`.

**Acceptance criteria**

```gherkin
Scenario: the entry exists and is complete
  Given docs/devs/debugging-ollama.md
  When it is read
  Then the new entry has both tables, the argv with a reason for each tuned flag, every item in the list above, and links to planning/rdna-boosts-research-2026-11.md and its sweep/results-sweep.md

Scenario: the doc linters pass
  When `pre-commit run --files docs/devs/debugging-ollama.md` runs
  Then every hook passes, and the file contains no em dash added by this entry

Scenario: every number matches its source
  Then each figure in the entry equals the one in results.md or sweep/results-sweep.md, and a figure the 2 files give differently takes the sweep's, marked as the sweep's
```
Spec file: none (documentation; `bin/lint-gherkin-docs` and the hook are the checks)

**Stop and report if:**
- Q12's KL check has run by the time this card runs: link its findings file for the quality result; do not restate or invent its numbers.
- The research report and `sweep/results-sweep.md` disagree on a figure beyond rounding: report which, do not average.
- The pre-commit hook rejects a table row width: reflow, do not drop the row.

---

### T238: Write the user page for the llama-server provider          [risk: low]

**Depends on:** T230, T233
**Files:** `docs/users/providers/llama-server.md` (create), `docs/users/providers/README.md` (add the row `| llama-server (patched, local) | llama-server | qwen3.8:27b | [docs/users/providers/llama-server.md](llama-server.md) |` and change "3 `--provider` values" to 4; a file in the providers subdirectory, not a shared top-level doc)
**Reuse:** `docs/users/providers/ollama.md` (structure: install, driving it from the CLI, capabilities, two context numbers)
**Shared-file wiring:** `docs/users/configuration.md`: no new variable is introduced, only note under `LAIN_PROVIDER` that `llama-server` is a valid value; `docs/users/commands.md`: if it lists `--provider` values, add `llama-server`
**Reachable from:** deferred: documentation, linked from the providers README

Covers: what it is for (the 27b, long prompts, MTP decode), when to leave ollama as is; start with `bin/llama-rdna start`, run `lain chat --provider llama-server`, summarizer follows by default; `--api-base`; that one model is served and `--model` is only a label; that `--num-ctx` is fixed by the server's launch flags; that the window is read from the server; that ollama and the container may or may not share the card per T221; what is not supported (`--effort`, `keep_alive`, per-request `num_batch`); that the batch size and the MTP draft settings are fixed in the launcher (linking T237's entry for why), not chat flags; the pinned fork risk.

**Acceptance criteria**

```gherkin
Scenario: the page documents only behavior that exists
  Given the page and the T230 specs
  Then every flag it names is accepted or refused as written, checked by running `lain chat --help` and `lain chat --provider llama-server --num-ctx 99999` in a dry run that builds no provider

Scenario: gherkin docs lint
  When bin/lint-gherkin-docs and the pre-commit doc hooks run on it
  Then they pass
```
Spec file: none (documentation)

**Stop and report if:**
- Any sentence needs a claim T221 has not settled (coexistence): say "measured on 2026-11-26" with the file path, or leave it out.

---

### T239: Refuse to start the container while the GPU's VRAM is held          [risk: medium]

**Depends on:** T232
**Files:** `lib/lain/llama_rdna/vram_gate.rb` (create), `spec/lain/llama_rdna/vram_gate_spec.rb` (create)
**Reuse:** `/sys/class/drm/card*/device/mem_info_vram_used` and `mem_info_vram_total` (bytes; the research read `card1`, but card numbering varies, so pick the device with the largest `mem_info_vram_total`), `bin/bench-ollama-gpu`'s `CARD`/`mem_info_vram_used` read, `bin/box-state --guard` for the shape of a refusal
**Shared-file wiring:** none
**Reachable from:** `bin/llama-rdna start` and `switch` (T233, T234)

Depends on T232 only for `lib/lain/llama_rdna.rb`, the namespace file this class sits under.

Measured baselines the default limit comes from (`mem_info_vram_used` reads the whole card, desktop included): the desktop holds about 1.8 GiB, and the card reads 20,278 to 20,657 MiB used with T232's config loaded (`sweep/summary-table.md`, the `C102-best` rows), so the container itself takes about 18.8 GiB of the 24,560 MiB total. With 4096 MiB already used, 20,464 MiB is left, about 1.6 GiB above that need. With more used, the load cannot be trusted to fit, so the gate refuses rather than letting the container fail mid-load or ollama thrash. `-ub 2048` cost 0.8 GiB over the first spike's `-ub 512`, so a later change to `-ub` or the draft depth must recheck this margin.

**Acceptance criteria**

```gherkin
Scenario: a free card passes
  Given a sysfs fixture dir where the largest card has 1900 MiB used of 24560
  When VramGate#check! is called with the default limit
  Then it returns the used MiB

Scenario: a held card is refused with numbers
  Given 21000 MiB used
  When check! is called
  Then VramHeld is raised, its message naming 21000 used, the 4096 limit and the total

Scenario: the discrete card is picked, not the integrated one
  Given 2 card dirs, one with a 512 MiB total and 300 used and one with 24560 total and 21000 used
  Then the reading is the larger card's

Scenario: no readable card is a refusal, not a pass
  Given a sysfs dir with no mem_info files
  Then NoGpu is raised, so a machine with no AMD card cannot start the container by accident

Scenario: the limit is a keyword
  When check! is called with limit_mib: 8192 and 6000 used
  Then it passes
```
Spec file: `spec/lain/llama_rdna/vram_gate_spec.rb`

**Interface**

```ruby
class Lain::LlamaRdna::VramGate
  DEFAULT_LIMIT_MIB = 4096
  class VramHeld < Lain::Error; end
  class NoGpu < Lain::Error; end

  def initialize(sysfs: "/sys/class/drm"); end
  # @return [Integer] MiB used on the largest card
  # @raise [VramHeld, NoGpu]
  def check!(limit_mib: DEFAULT_LIMIT_MIB); end
  def used_mib; end
end
```

**Stop and report if:**
- Reading `/sys/class/drm` on the implementer's box shows `mem_info_vram_used` unreadable without root: the research read it unprivileged, so report instead of adding a `sudo`.
- Do not read the live sysfs in the spec: the sysfs root is injected, and the specs use a temp dir.

---

### Q12: Compare the patched 27b with MTP against ollama on lain's bench tasks before daily use          [risk: medium]

**Depends on:** every stage L card (`cards-L.md`, T219 to T239); the checks below lean on T221 (how to alternate the servers), T228 (the served window), T230 (the chat's sampler and window), T233 (`bin/llama-rdna start|stop|status`) and T234 (`switch`, or its `dropped per T221` log line)
**Files:** none; findings go to planning/qa-findings-rdna-boosts.md
**Reuse:** `bin/qa-lain bench record TASKFILE --out DIR --n N --provider P --api-base URL --temperature 0 --seed 42` (docs/devs/qa-lain.md), `bin/qa-lain bench variance DIRS` (Bench::Variance), `bin/qa-lain bench arms FIXTURE --provider P` with a fixture from `spec/fixtures/arms/tasks.yml` and its graders (`Bench::ArmTasks`, `Lain::Compare`), `bin/llama-rdna start|stop|status|switch`, `bin/box-state --guard`, `bin/bench-ollama-gpu`; for the KL check, `/app/llama perplexity` inside the pinned image (`podman run --entrypoint /app/llama <IMAGE> perplexity --help` lists `--kl-divergence-base` and `--kl-divergence`; verified present 2026-11-26) and the method of llama.cpp-rdna3's README (`llama-perplexity --kl-divergence` against the original build)
**Shared-file wiring:** none
**Reachable from:** deferred: a QA gate; its verdict decides whether the main session proposes any daily use of `--provider llama-server`

The brief calls it `lain bench`; the binary is `bin/qa-lain bench`. This gate answers the research's 2 quality questions, in this order: "does C match a stock build under `llama-perplexity --kl-divergence`", then "does C+MTP match A on lain's bench tasks, beyond 5 prompts". The KL runs on long agent transcripts, not on prose chunks or short prompts. The research's fourth read of the HN thread led to a [Level1Techs study](https://forum.level1techs.com/t/why-your-local-llm-feels-dumber-than-it-is/253917) (vLLM on NVIDIA, so not C itself). It teacher-forced a 100k-token tool-call transcript and found attention backends flipping top-1 tokens deterministically, 1 flip turning an interface name into a wrong command, and most damage late in long contexts. `llama-perplexity` scores only the second half of each chunk, so 1 chunk of 32768 scores the late positions that matter. The `-ub` question is closed: the 2026-11-26 sweep measured 1024 to 8192 on a quiet box, and T232 carries the result. The gate never switches a default.

**Acceptance criteria**

```gherkin
Scenario: the box is quiet before any timing
  Given `cat ~/.local/state/lain/locks/suite.lock` is empty, `bin/box-state --guard` exits 0, and ollama has no model resident
  When the gate begins
  Then it proceeds; otherwise it waits and records the wait

Scenario: the patched numerics match a stock build on long agent context
  Given a stock upstream llama.cpp at the fork's base commit 919794500, the same 27b blob, -c 32768 -ctk q8_0 -ctv q8_0 -fa on
  And at least 3 real lain agent transcripts with tool calls, each 20k to 32k tokens, rendered through the 27b's chat template into 1 text file each (the A arm's own bench journals from this gate when they reach 20k, otherwise the longest lain-repo dev sessions in the journal store)
  When the stock build writes --kl-divergence-base logits for each file as 1 chunk of 32768 and the pinned image's /app/llama perplexity runs --kl-divergence against them with -b 2048 -ub 2048
  Then findings records the stock build's exact commit and how it was built, and per transcript its token count, the mean and 99th-percentile KL, the top-1 flip rate (100% minus the same-top-token rate), and both perplexities
  And it compares the mean KL with llama.cpp-rdna3's published 0.0017 to 0.0023 for a half-float path, and says whether the flips cluster at tool-call names or arguments

Scenario: quality, A against C, on the same tasks
  Given the same task file and the same n, temperature 0 and seed 42
  When bench record runs once with --provider ollama --model qwen3.8:27b and once with --provider llama-server --model qwen3.8:27b, alternating the servers with bin/llama-rdna so they never hold the card together
  Then findings records, per task, whether the grader passes on A and on C, the pass rate with its count, and every task where they differ with the 2 outputs quoted

Scenario: tool calling, the research never tested it
  Given the arms fixture with tasks that need at least 1 tool call
  When bench arms runs on A and on C
  Then findings records tool-call success, malformed-turn counts (stop_reason malformed or truncated in the journal), and iterations per task for each arm, via Compare

Scenario: speed in lain's own terms
  Then findings records per arm the median time to first token and tokens per second for turns of about 2k, 8k and 20k prompt tokens taken from the journals' turn records, and says whether 20k completed on A (the research saw ollama fail near 15k)

Scenario: the verdict
  Then findings ends with one line per question: KL against stock, the mean and whether it is under 0.01; quality no worse than A within the grader's resolution, yes or no; tool calls no worse, yes or no; speed gain over A, as a ratio per prompt size; recommendation to the main session (adopt for the 27b, keep as opt-in, or drop)
```
Spec file: none (manual QA; evidence is the findings file, the recorded journals under `$XDG_STATE_HOME/lain/bench/`, and the command lines used)

**Stop and report if:**
- A suite starts mid-run (`suite.lock` names a holder): discard the affected timing rows and record why; quality rows are unaffected.
- The graders pass fewer than 3 of the tasks on A itself: the task file is too hard to separate the arms; say so, do not report a tie as parity.
- Tool calls on C come back as text in `content` or unparsed (T223's stop condition): this is a finding, report it before any speed figure.
- The run needs ollama stopped rather than unloaded (T221's verdict): ask; never stop ollama if a chat session of the human's is attached.
- No stock build at `919794500` runs without host ROCm: build upstream's Vulkan backend at that commit in a container, as the sweep built D (`sweep/scripts/D-Containerfile` is the pattern: Mesa RADV, `glslc`, cmake, `podman build --memory=5g`). A stock build at another commit is a weaker check; if you use one, record the gap, never call it a match.
- The mean KL is over 0.01 on any transcript, or the top-1 flip rate is over 1%: that is a quality finding. Stop before the bench rows, report, and do not test llama.cpp-rdna3 in this gate. Its q4_0 KV cache would need its own long-context KL check against q8_0, as a separate follow-up. The study found int4 KV did not recover from a tool-call error where int8 did.
- Rendering a journal through the chat template has no ready path: use the container's `POST /apply-template` with the T222 encoding of the transcript's request, if T220's capture shows the endpoint; otherwise report rather than hand-writing the template.
- Findings record numbers and token positions only, never transcript text: a dev session can hold content from the human's work. The rendered files stay under `$XDG_STATE_HOME/lain/bench/` and are deleted after the run.
- No transcript reaches 20k tokens: report the longest available and run on it, marked as short; do not pad with prose.
- A new fork release fixes issue #373 (the gfx1100 MTP regression) before this gate runs: still run the pinned r366 image, and note the release, because every T232 figure is from r366.

---
