# acpr - full plan

Status: draft for alignment, 2026-11-25.
Companion documents: [VISION.md](VISION.md) (acceptance policy), [README.md](README.md) (user-facing pitch).

## 0. Original brief (verbatim)

> make a top notch R wrapper package for following ACPX tool in the reference link.
> plan and design at the posit-dev R package project. use posit-dev github developer and designer skills on their github as engineering principles.
> overall use case and the goal of this R package is to enable R shiny user community to quickly connect to any AI provider's subscription plans, covered by acpx.
> And then that should be have a seamless connection with Ellmer ecosystem.
> https://acpx.sh/

## 1. Problem and goal

Many R users already pay for an AI subscription (Claude Pro/Max, ChatGPT Plus/Pro through Codex, Gemini, GitHub Copilot, and others).
ellmer, shinychat, querychat and btw only talk to metered HTTP APIs, so using them means buying a separate API key and paying per token.
Those subscriptions are reachable from vendor CLIs, and [acpx](https://acpx.sh/) gives one structured, headless interface to about 30 of those CLIs over the Agent Client Protocol (ACP).

**Goal:** an R user runs `chat <- acpr::chat_acp("claude")` and gets a real `ellmer::Chat`, backed by their own subscription, that works unchanged in the console, in shinychat, and anywhere else ellmer works.

## 2. Decisions already made

| # | Decision | Choice |
|---|---|---|
| D1 | Package name | `acpr` |
| D2 | Deployment scope | Local and personal first. Deployed multi-user apps are a non-goal for v1. |
| D3 | ellmer integration | `chat_acp()` returns a real `ellmer::Chat` through a local Node bridge shipped in the package. In parallel, propose an extension point to ellmer upstream. |
| D4 | Default behaviour | Plain chat: temp working dir, client fs/terminal capabilities off, `deny-all`. Agent powers are opt-in. |
| D5 | Tier-1 agents | Claude Code, Codex, Gemini CLI, GitHub Copilot, OpenCode, Qwen Code, Pi. Others (Cursor, etc.) best-effort. |
| D6 | Distribution | GitHub only (no CRAN / r-universe plan). |

## 3. Facts the design rests on

### 3.1 acpx

- Headless ACP client, `npm install -g acpx`, Node >= 22.13, pre-1.0 (0.22.0 today; interfaces "evolving").
- One command shape for every agent: `acpx [global] <agent> [prompt|exec|sessions|status|cancel|set|set-mode]`.
- Persistent, cwd-scoped, optionally named sessions under `~/.acpx/`; `exec` is stateless; a queue owner keeps the adapter warm for a TTL (default 300 s).
- Output: `text` (unstable), `json` (raw ACP JSON-RPC NDJSON, no envelope, documented as stable shape), `--json-strict`, `quiet`.
- Stable exit codes: 0 ok, 1 agent/runtime, 2 usage, 3 timeout, 4 no session, 5 all permissions denied, 130 interrupted.
- Permissions: `--approve-all | --approve-reads (default) | --deny-all`, per-tool `--permission-policy`, `--non-interactive-permissions deny|fail`, `--no-fs`, `--no-terminal`, `--cwd`.
  These are protocol policies, not an OS sandbox: adapters can run native tools (for example Claude's own rules may pre-approve reads).
- `--model`, `set model`, `--config-option` (for example `reasoning_effort`), `--system-prompt` (Claude only), `--mcp-config` (MCP servers per session).
- Auth is owned by each vendor CLI; acpx passes `ACPX_AUTH_*` only for ACP `authenticate` handshakes.
- npm exports `acpx/runtime` (in-process sessions, `onPermissionRequest` callback, per-session `mcpServers`) and `acpx/agent-registry`.

### 3.2 ellmer / shinychat

- `ellmer::Chat` is R6. Every provider goes through `chat_perform()`, which always builds an httr2 request (`chat_request()`), then `req_perform()` or SSE streaming.
  `chat_perform()` is a plain internal function, not an S7 generic, so a non-HTTP provider cannot plug in through public API today (related upstream discussion: tidyverse/ellmer#1173).
- `shinychat::chat_server()` calls `check_ellmer_chat()`, which requires `inherits(client, "Chat")`.
- `ellmer::chat_openai_compatible(base_url, credentials, model, api_headers, preserve_thinking, ...)` is exported and gives a fully featured Chat (sync, streaming, async, tools, structured output) against any OpenAI Chat Completions endpoint.

### 3.3 Consequence

The only way to return a genuine `Chat` without touching ellmer internals is to put an HTTP endpoint in front of acpx.
Node is already required by acpx, and R's httpuv cannot stream SSE bodies, so the bridge is a small Node program shipped in `inst/bridge/`.

### 3.4 Prior art

- [YuLab-SMU/aisdk.acp](https://github.com/YuLab-SMU/aisdk.acp): ACP client written in R (processx, JSON-RPC). It owns the protocol; acpr deliberately does not.
- `hal`: ACP over JSON-RPC for Copilot CLI.
- acpr's differentiators: delegate protocol, adapters, sessions and auth to acpx; put all effort into the ellmer / shinychat surface.

## 4. Users and use cases

**Primary user:** an R or Shiny developer on their own laptop who already has at least one subscription CLI installed and logged in.

| # | Story | Surface |
|---|---|---|
| U1 | "Ask Claude a question from the R console without an API key." | `chat_acp("claude")$chat(...)` |
| U2 | "Prototype a shinychat app on my machine using my ChatGPT plan." | `shinychat::chat_server("chat", chat_acp("codex"))` |
| U3 | "Use querychat / btw with my subscription." | pass `chat_acp()` as the client |
| U4 | "Let the agent read my project to answer questions about it." | `chat_acp("claude", cwd = ".", permissions = "approve-reads")` |
| U5 | "Script a one-shot agent run and get the text back." | `acp_exec("summarise this repo", agent = "codex")` |
| U6 | "Is everything installed and logged in?" | `acp_sitrep()` |
| U7 | "Expose my R functions as tools the agent can call." (later phase) | `chat$register_tool(ellmer::tool(...))` |

## 5. Architecture

```mermaid
flowchart TD
  U["R console / Shiny app / querychat / btw"] --> C["ellmer::Chat (from chat_acp)"]
  C -->|"httr2, OpenAI Chat Completions + SSE, bearer token"| B["acpr bridge (Node, inst/bridge, loopback only)"]
  B -->|"acpx/runtime (pinned)"| X["acpx"]
  X --> A["ACP adapter: claude-agent-acp, codex-acp, gemini --acp, copilot, opencode, qwen, pi"]
  A --> V["Vendor CLI + user's subscription"]
  L["acp_* functions (setup, sessions, exec)"] -->|"processx, --format json"| X
```

### 5.1 Components

1. **R core (`R/acpx-*.R`)**: find, install and check acpx and Node; call the acpx CLI with processx; parse NDJSON into typed R events; map exit codes to classed conditions.
2. **Bridge (`inst/bridge/acpr-bridge.mjs`)**: one long-lived Node process per R session, started lazily, bound to `127.0.0.1` on a random port, authenticated by a random token.
   Implements a subset of the OpenAI API: `POST /v1/chat/completions` (stream and non-stream), `GET /v1/models`, `GET /health`, `DELETE /v1/conversations/{id}`.
   Translates ACP `session/update` events into Chat Completions deltas.
3. **ellmer adapter (`R/chat-acp.R`)**: `chat_acp()` registers a conversation with the bridge and returns `ellmer::chat_openai_compatible(base_url = <bridge>, credentials = <per-conversation token>, model = <agent/model>)`, plus validation of unsupported arguments.
4. **Shiny helpers (thin, `R/shiny.R`)**: session-end cleanup and deployed-environment detection. acpr ships no UI; shinychat owns UI.

### 5.2 Conversation mapping (stateless ellmer to stateful ACP)

- ellmer resends the whole history on every request; ACP sessions keep history on the agent side.
- Each `chat_acp()` call gets a unique conversation bearer. For resumed chats, clones and parallel calls use a separate bearer scoped to transcript replay. Closing the conversation revokes both bearers.
- The bridge stores a fingerprint (hash) of each turn it has seen per conversation.
  - If the incoming messages extend the known prefix, send only the new user message to the existing ACP session.
  - If they diverge (`set_turns()`, `$clone()`, edited history), open a fresh ACP session and seed it with a transcript of the prior turns, then send the new message.
  - The original chat owns a resumed native session. Clones and parallel calls replay the R-visible transcript on separate handles. In v0.1 those handles may be retired between turns while the original retains the resumed session.
- Idle conversations are closed after a TTL; `DELETE` on Shiny session end.

### 5.3 Feature mapping

| ellmer feature | v0.1 behaviour | Later |
|---|---|---|
| `$chat()`, `$stream()`, `$chat_async()`, `$stream_async()` | Supported | |
| `system_prompt` | Claude: native `systemPrompt`; others: prepended to the first prompt of a session | |
| `model`, `$set_model()`, `models_acp()` | Through acpx model selection; list from the adapter's advertised catalog | |
| `params` (temperature, etc.) | Classed error: not supported by ACP agents. `reasoning_effort` maps to `--config-option` where advertised | |
| Thinking | ACP `agent_thought_chunk` becomes `ContentThinking` (spike: `preserve_thinking`) | |
| Agent's own tool activity (reads, edits, shell) | Shown as short status lines in the stream when `show_activity = TRUE`; hidden by default | Richer shinychat display |
| `register_tool()` / ellmer tools | Classed error: "not yet supported" | Phase 4: tool bridge |
| `chat_structured()` | Classed error | Phase 4: schema-in-prompt + validation + retry |
| Images / PDFs | Classed error unless the agent advertises image content | Phase 3 |
| `get_tokens()` | Filled when the adapter reports usage | |
| `get_cost()` | `NA`: subscription, not metered | |
| `parallel_chat()` | Supported. Each concurrent request can start an adapter process. Unsupported requests surface through ellmer's HTTP errors. | ACPR error classes and an automatic process-count warning after v0.1.0 |
| `batch_chat()` | Ellmer rejects batch calls at its provider capability check. | ACPR classed error after v0.1.0 |

### 5.4 Tool bridge (Phase 4, needs a spike)

Goal: R functions registered with `register_tool()` run in the calling R session (so they can touch Shiny state), not in a separate process.
Mechanism: the bridge hosts an MCP server per conversation and passes it to the ACP session.
When the agent calls a tool, the bridge holds the MCP call open, ends the HTTP response with an OpenAI `tool_calls` finish, ellmer runs the tool in R and sends the result in the next request, and the bridge resolves the held MCP call and keeps streaming the same ACP turn.
Fallback if this proves fragile: serve the tools from a separate R process with `mcptools` and document the limitation.

### 5.5 Safety profiles

| Profile | How to ask | cwd | Client fs / terminal | Permissions |
|---|---|---|---|---|
| Plain chat (default) | `chat_acp("claude")` | fresh `tempdir()` subfolder | off | `deny-all` |
| Read a project | `cwd = ".", permissions = "approve-reads"` | given | fs on, terminal off | `approve-reads` |
| Full agent | `cwd = ".", permissions = "approve-all"` | given | on | `approve-all` |

- Permission names reuse acpx vocabulary exactly (`deny-all`, `approve-reads`, `approve-all`); acpr invents no synonyms.
- Printing a chat shows its profile. Non-default profiles emit a one-time `cli_inform()`.
- Docs say plainly that these are policies, not a sandbox (acpx and adapter docs say the same).
- Interactive approval inside Shiny (bridge forwards `onPermissionRequest` to an R callback) is a later, opt-in feature.

### 5.6 Lifecycle and environment

- acpx resolution order: `options(acpr.acpx_path)`, then `ACPR_ACPX`, then the acpr-managed install in `tools::R_user_dir("acpr", "data")`, then `acpx` on `PATH`.
- `acp_install()` installs the pinned, tested acpx version into the acpr data dir with npm, and asks first when interactive. A global install outside the supported range triggers a warning.
- The bridge starts with `processx::process$new(supervise = TRUE)`, prints `{port}` on stdout as a handshake, and is killed on R exit and on package unload.
- Deployed-environment detection (Connect, shinyapps.io, `SHINY_PORT` with no interactive session): one-time warning that points to the terms section. Not a hard block (open question Q3).
- OS: macOS, Linux, Windows all in CI with the fake agent.

## 6. Public API sketch (v0.1)

Naming follows the tidyverse design guide: `acp_` prefix for acpx operations, `chat_acp()` / `models_acp()` to match ellmer's `chat_*()` / `models_*()` families.

```r
# Setup and diagnostics
acp_install(version = acp_supported_version(), force = FALSE)
acp_sitrep()                      # Node, acpx, bridge, each tier-1 agent: installed? logged in?
acp_agents()                      # data.frame: name, tier, command, installed
acp_version()

# ellmer
chat_acp(
  agent = "claude",
  system_prompt = NULL,
  model = NULL,
  ...,                            # must be empty (rlang::check_dots_empty)
  cwd = NULL,                     # NULL = fresh temp dir
  permissions = c("deny-all", "approve-reads", "approve-all"),
  show_activity = FALSE,
  timeout = NULL,
  echo = NULL
)
models_acp(agent = "claude")

# Scripting (CLI wrapper)
acp_exec(prompt, agent = "claude", ..., cwd = NULL, permissions = "deny-all", model = NULL, timeout = NULL)
acp_exec_events(...)              # same, returns parsed ACP events

# Sessions (thin, mirrors acpx)
acp_sessions(agent, cwd = ".")
acp_session_new(agent, name = NULL, cwd = ".")
acp_session_close(agent, name = NULL, cwd = ".")
acp_session_history(agent, name = NULL, cwd = ".", limit = 20)

# Bridge (auto-managed; exported for debugging)
acp_bridge_status()
acp_bridge_stop()
```

Conditions (all `cli::cli_abort()` with classes, parent `acpr_error`):
`acpr_error_not_installed`, `acpr_error_node_version`, `acpr_error_agent_not_logged_in`, `acpr_error_usage` (exit 2), `acpr_error_timeout` (3), `acpr_error_no_session` (4), `acpr_error_permission_denied` (5), `acpr_error_interrupted` (130), `acpr_error_agent` (1), `acpr_error_unsupported` (ellmer feature an agent cannot honour).
Every message says what failed and the next step (for example "Run `acp_install()`" or "Run `claude` once in a terminal to log in").

## 7. Engineering principles (posit-dev / r-lib)

Sources: the [posit-dev/skills](https://github.com/posit-dev/skills) repo (`r-lib/r-package-development`, `r-testthat`, `r-cli`, `r-lifecycle`, `r-tidyverse-style`, `r-cran-extrachecks`; `posit-dev/describe-design`, `critical-code-reviewer`, `review-testing`, `implement`, `new-work`; `shiny/shiny-bslib`; `open-source/create-release-checklist`), the [tidyverse design guide](https://design.tidyverse.org/), and [R Packages (2e)](https://r-pkgs.org/).

- **Tooling**: devtools, usethis, roxygen2 (markdown), testthat 3e, pkgdown, Air formatter, lintr/jarl; `NEWS.md` per user-facing change.
- **Dependencies**: Imports kept to `ellmer`, `cli`, `rlang`, `processx`, `jsonlite`, `httr2`. Suggests: `shiny`, `shinychat`, `testthat`, `withr`. No tidyverse-wide dependencies.
- **API design**: required args first, then optional; `...` must be empty and checked; argument values validated with `rlang::arg_match()` and the `check_*` helpers; no hidden global state other than the bridge handle.
- **Messages**: cli semantic markup everywhere, classed conditions, snapshot-tested.
- **Lifecycle**: everything starts `experimental` (lifecycle badges); breaking changes go through `lifecycle::deprecate_*()` once anything is marked stable.
- **Process hygiene**: no writes outside `tempdir()` or `R_user_dir()` without consent; processes supervised and cleaned up; no network calls at load time.
- **Review**: each PR goes through the `critical-code-reviewer` and `review-testing` checklists; larger features start with a `describe-design` note under `design/`.
- **Agent-friendly repo**: `AGENTS.md` with build, test and style commands; install the posit-dev skills listed above into the repo for coding agents.

## 8. Testing strategy

| Layer | How | Where it runs |
|---|---|---|
| R unit | Pure functions (arg checks, NDJSON parsing, exit-code mapping, resolution order) | CI, all OS |
| CLI wrapper | `acpx --agent "node tests/fake-agent.mjs"`: a scripted fake ACP agent (built on the ACP TypeScript SDK) that replays scenarios: text, thinking, tool activity, permission request, timeout, error | CI, all OS (Node 22 + pinned acpx) |
| Bridge contract | Node tests for OpenAI request/response shapes, SSE framing, prefix-fingerprint logic, token auth | CI |
| ellmer integration | `chat_acp()` against the bridge plus the fake agent: chat, stream, async, clone, set_turns, errors | CI |
| Shiny | `shinytest2` smoke test of an example app against the fake agent | CI (Linux) |
| Messages | `expect_snapshot()` for every user-facing error and sitrep output | CI |
| Live agents | `ACPR_LIVE_AGENTS=claude,codex,...` runs a short scenario per tier-1 agent against real subscriptions | Maintainer machine only, before each release |

GitHub Actions: `r-lib/actions` check-standard (macOS, Windows, Ubuntu; R release, devel, oldrel-1), pkgdown to GitHub Pages, test coverage.

## 9. Repository layout

```
acpr/
  DESCRIPTION  NAMESPACE  LICENSE  NEWS.md  README.Rmd  VISION.md  AGENTS.md
  R/
    acpr-package.R  acpx-resolve.R  acpx-install.R  acpx-run.R  events.R
    errors.R  sitrep.R  agents.R  sessions.R  exec.R
    bridge.R  chat-acp.R  models.R  shiny.R  zzz.R
  inst/bridge/      acpr-bridge.mjs  package.json (pins acpx)  test/
  inst/examples/    shinychat-basic/  shinychat-project-reader/  querychat/
  tests/testthat/   fixtures/fake-agent.mjs  scenarios/*.json  _snaps/
  vignettes/        acpr.Rmd  shiny.Rmd  safety.Rmd  agents.Rmd
  design/           (describe-design notes, spike reports)
  .github/workflows/  R-CMD-check.yaml  pkgdown.yaml  test-coverage.yaml
```

## 10. Roadmap

| Phase | Scope | Exit criteria |
|---|---|---|
| **P0 Spikes** | (a) bridge with `acpx/runtime` vs spawning the CLI per turn; (b) streaming thinking into ellmer via `chat_openai_compatible`; (c) fake ACP agent driven by acpx; (d) prefix-fingerprint mapping; (e) tool-bridge feasibility (held MCP call). Open the ellmer upstream issue. | Short report per spike in `design/`; go/no-go on bridge internals |
| **P1 Core** | Package skeleton, resolve/install acpx, `acp_sitrep()`, `acp_agents()`, `acp_exec()`, events parser, sessions, error classes, CI with fake agent | `R CMD check` clean on 3 OS; sitrep correct on a real machine |
| **P2 ellmer** | Bridge, `chat_acp()`, `models_acp()`, conversation mapping, safety profiles, feature-mapping errors | U1, U3, U5 pass live on all tier-1 agents |
| **P3 Shiny** | Example apps, session cleanup, deployed-env warning, image input where supported, `shiny.Rmd` and `safety.Rmd` vignettes | U2, U4 pass live; shinytest2 smoke test green |
| **P4 Tools and structure** | Tool bridge (or `mcptools` fallback), `chat_structured()` | U7 works with shinychat tool display on at least Claude and Codex |
| **P5 Release 0.1.0** | pkgdown site, README, NEWS, release checklist, tag on GitHub | Release checklist complete |

## 11. Risks and mitigations

| Risk | Impact | Mitigation |
|---|---|---|
| acpx is pre-1.0 and changes | Breakage | Pin a tested version per acpr release; only use documented surfaces (raw ACP NDJSON, exit codes, `acpx/runtime`); version-range check in sitrep |
| Vendor terms on subscription use through third-party clients | User account risk | Local, personal scope (D2); acpr only drives the official vendor CLIs that acpx launches; a terms section in README and vignette; deployed-env warning |
| ellmer internals change | Breakage | Use only exported ellmer API (`chat_openai_compatible`); upstream extension-point proposal |
| Agents are not plain LLMs (latency, side effects, own tools) | Surprise, slowness | Plain-chat default, warm sessions, honest docs; `show_activity` |
| Permission policy is not a sandbox | Data exposure | Default empty temp cwd and deny-all; document the limits; no "safe" wording in the API |
| Stateless vs stateful mismatch | Wrong context | Fingerprint prefix logic, fork on divergence, tests for clone/set_turns |
| Node availability on user machines | Install friction | `acp_sitrep()` with exact fix steps; clear `acpr_error_node_version` |
| Windows process/port quirks | Flaky | CI on Windows from P1 |

## 12. Upstream engagement

- **ellmer**: open an issue (linked to #1173) proposing that `chat_perform()` dispatch on the provider (S7 generic), with acpr as the motivating case. If accepted, acpr ships an R-native `ProviderAcp` and retires the bridge.
- **acpx**: report adapter inconsistencies upstream instead of special-casing them in acpr.

## 13. Open questions

| # | Question | My default if you don't decide |
|---|---|---|
| Q1 | GitHub owner/org and license | Your personal account; MIT (same as acpx) |
| Q2 | Is the tool bridge (U7) required for 0.1.0, or can it ship after? | After 0.1.0 (P4 becomes 0.2.0) |
| Q3 | Deployed environment detected: warn, or refuse unless an option is set? | Warn once |
| Q4 | Show the agent's own tool activity in chat by default? | Hidden (`show_activity = FALSE`) |
| Q5 | Should the low-level sessions API ship in 0.1.0, or only `chat_acp()` + `acp_exec()` + setup? | Ship the thin sessions API |
| Q6 | One `chat_acp(agent =)` constructor, or also sugar like `chat_acp_claude()`? | One constructor only |
