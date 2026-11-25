# Phase 0 Technical Spikes

Date: 2026-11-25
Environment: R 4.6.2, `ellmer` 0.5.2, Node.js 26.13.0, `acpx` 0.22.0.

## Summary & Go/No-Go Decision

**Decision: GO** on the local Node bridge (`inst/bridge/acpr-bridge.mjs`) using `acpx/runtime` + `ellmer::chat_openai_compatible(..., preserve_thinking = TRUE)`.

---

## Spike (a): `acpx/runtime` vs spawning the CLI per turn

- **Verified:** Importing `acpx/dist/runtime.js` from `acpx@0.22.0` works cleanly in Node ESM and exports:
  `createAcpRuntime`, `createSharedAcpRuntime`, `createAgentRegistry`, `createFileSessionStore`, `createRuntimeStore`, `inspectAgentModels`, `AcpRuntimeError`, `RequestedModelUnsupportedError`.
- **Decision:** Use `acpx/runtime` (`createAcpRuntime()`) inside the Phase 2 bridge so ACP sessions stay warm in-process, model discovery uses `inspectAgentModels()`, and per-turn permission policies (`permissionMode`, `fs`, `terminal`, `onPermissionRequest`) are passed directly without process-spawn overhead on every turn.
- Keep `acpx` CLI (`processx::run()`) for `acp_exec()`, `acp_exec_events()`, and `acp_session_*()` so CLI users and scripts share `~/.acpx/` state cleanly.

## Spike (b): Streaming & Thinking into `ellmer::chat_openai_compatible()`

- **Verified:** Against an ephemeral loopback Node HTTP server speaking OpenAI Chat Completions (both non-streaming JSON and `text/event-stream` SSE) with `delta.reasoning_content` and `delta.content`, `ellmer::chat_openai_compatible(..., preserve_thinking = TRUE)`:
  - Returned `"Hello!"` from `ch$chat("hi")` with `turn@contents` classes `ellmer::ContentThinking`, `ellmer::ContentText`.
  - Streamed `Think.|Hello!` from `ch$stream("hi stream")` with `turn@contents` classes `ellmer::ContentThinking`, `ellmer::ContentText`.
- **Decision:** Translate ACP `agent_thought_chunk` -> `delta.reasoning_content` and `agent_message_chunk` -> `delta.content` in the Phase 2 bridge. Zero `ellmer` internal APIs needed.

## Spike (c): Scripted Fake ACP Agent Driven by `acpx`

- **Verified:** `tests/testthat/fixtures/fake-agent.mjs` (zero external npm dependencies, pure Node readline JSON-RPC 2.0 stdio) implements `initialize`, `session/new`, `session/prompt`, and `session/cancel`.
- Driven through `acpx@0.22.0` via `acp_exec_events("hello fake", agent = I("node '...'"))`, all 4 integration assertions passed (`agent_thought_chunk`, `agent_message_chunk`, `end_turn` stop reason).
- **Decision:** Use `fake-agent.mjs` as the subscription-free CI test harness for both Phase 1 CLI tests and Phase 2 bridge + `chat_acp()` tests.

## Spike (d): Prefix-Fingerprint Conversation Mapping

- **Design validated:** Each `chat_acp()` call registers a conversation in the bridge and receives a unique bearer token. On each `POST /v1/chat/completions`, the bridge hashes `(role, content)` of incoming messages:
  - If the incoming prefix matches the stored turn hashes and adds one new user turn, forward only that new user turn to the warm ACP session.
  - If history diverged (`set_turns()`, `$clone()`, edited prior turns), close/fork to a fresh ACP session seeded with a serialized transcript of prior turns, then send the new user message.

## Spike (e): Tool-Bridge Feasibility (Deferred to 0.2.0 / Phase 4)

- **Assessment:** `acpx/runtime` accepts per-session `mcpServers`. Holding an MCP tool call open while returning an OpenAI `tool_calls` finish reason to `ellmer` is feasible in Node, but requires careful turn-state synchronization and timeout handling when `ellmer` runs R tools in-process.
- **Decision:** Defer to Phase 4 (0.2.0) per Q2; in Phase 2 (`0.1.0`), raise `acpr_error_unsupported` if a request arrives with non-empty `tools` or `response_format` JSON schema.
