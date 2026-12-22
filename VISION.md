# Vision

`acpr` exists so that an R user who already pays for an AI subscription can use it from R, `ellmer`, and Shiny on their own machine without buying a separate metered API key.
It serves R and Shiny developers working locally, turning any agent that `acpx` can drive into an ordinary `ellmer::Chat`.
It owns exactly one thing: the connection between `acpx` and the `ellmer` ecosystem.

## `acpx` does the agent work

`acpr` delegates the ACP protocol, adapter launch, session persistence, queueing, and authentication to `acpx` and the underlying vendor CLIs.
It does not implement ACP itself and avoids carrying per-agent special cases that `acpx` or the adapter should own.
An agent bug belongs upstream; `acpr` only carries a workaround when documented as a temporary shim with a clear removal condition.
`acpr` pins and tests one `acpx` version per release, because `acpx` is pre-1.0 and its interfaces still move.
`acpr` reuses `acpx` vocabulary as-is, so `deny-all`, `approve-reads`, and `approve-all` mean the same thing in both tools.

## `ellmer` is the interface

`chat_acp()` returns a real `ellmer::Chat`, which supports text conversations and streaming in `shinychat`. Compatibility with other clients depends on the features they use.
`acpr` adds no parallel chat object, chat UI, or prompt API that duplicates `ellmer` or `shinychat`.
`acpr` uses only `ellmer`'s exported API and never reaches into its internals.
Our goal is to report unsupported features with a classed error. In 0.1.0, use text inputs only. The bridge can omit non-text content.
When `ellmer` offers a first-class extension point for non-HTTP providers, `acpr` moves to it and retires its local bridge.

## Plain chat unless told otherwise

By default an agent behaves like a chat model: an empty temporary working directory, client filesystem and terminal callbacks off, and ACP permission requests denied (`permissions = "deny-all"`).
Registering an R tool explicitly allows the agent to call it in the current R session, independently of ACP permissions.
Agent powers (a project directory, approving reads, approving everything) are opt-in and written explicitly in the call.
`acpr` describes these settings as protocol policies, not an OS sandbox, because adapters can still run their own native tools.
The local bridge listens only on loopback (`127.0.0.1`) and requires per-session/per-conversation bearer secrets.
Each vendor CLI owns its own login: `acpr` never reads, stores, refreshes, or forwards subscription credentials.

## Your computer, your subscriptions — and Terms of Service compliance

`acpr` is built for ordinary personal use by one person on their own machine using their own AI subscription:

- **Direct and local.** Prompts and any project context you opt in to share go directly from your machine to the AI provider you chose through your own CLI login. Nothing is proxied through a third-party service.
- **Provider Terms of Service come first.** Headless and third-party CLI harness usage draws from your signed-in subscription's limits and is subject to each provider's current Terms of Service, Acceptable Use Policy, and plan rules (consumer vs. Team/Enterprise/API). Provider policies on third-party harnesses and subscription OAuth logins vary and can change without notice. Users are solely responsible for checking and complying with their provider's terms before using `acpr`.
- **No pooling, sharing, or multi-tenant proxying.** Subscription limits assume ordinary use by one individual. `acpr` never helps pool, share, or resell one subscription across multiple users.
- **Use metered API keys for shared or production apps.** When running in a deployed Shiny/server environment, `acpr` warns once. For deployed, multi-user, or always-on production workloads, use a metered API key directly with `ellmer`'s native HTTP providers rather than a personal subscription.

## Built like an r-lib package

Public names follow the tidyverse design guide: `acp_*()` for `acpx` operations, and `chat_acp()` / `models_acp()` to match `ellmer`'s families.
Every user-facing error is a classed `cli` condition (`acpr_error_*` inheriting from `acpr_error`) that says what failed and the next step to fix it.
The full automated test suite runs without any subscription, against a scripted fake ACP agent driven through `acpx`.
Live agent tests run manually on the maintainer's machine before each release, never in CI.
Dependencies stay small; every new `Imports` entry needs a reason no existing dependency covers.
Antigravity (`agy`), Claude Code, Codex, Gemini CLI, GitHub Copilot, OpenCode, Qwen Code, and Pi are first-class (Tier 1): documented and supported in examples; other agents `acpx` supports work on a best-effort basis.

## AI-assisted development

`acpr` is developed with substantial AI assistance under human direction on architecture, scope, and review.
We state this openly so users and contributors can apply appropriate scrutiny, and we lean on strict engineering guardrails—clear scope in `VISION.md`, minimal dependencies, deterministic subscription-free tests, and clean `R CMD check` runs—to keep quality high.

## Scope

`acpr` is not an ACP client implementation, not an agent orchestration framework, and not a Shiny UI kit.
It does not replace `ellmer` providers that use metered API keys, and it does not wrap `acpx` flows, compare, or multi-agent runs.
Agents that accept ACP-provided stdio MCP servers can call registered `ellmer` tools one at a time in the user's R session.

A change aligns when it makes a subscription-backed `ellmer::Chat` work more like any other `ellmer` chat, keeps the plain-chat default intact, or removes R-side code by relying on `acpx` or `ellmer`.
A change should be resisted when it reimplements something `acpx` already does, depends on `ellmer` internals, widens agent powers without an explicit opt-in, adds UI that belongs in `shinychat`, or tries to turn personal subscriptions into a multi-user hosting layer.
