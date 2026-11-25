# Vision

`acpr` exists so that an R user who already pays for an AI subscription can use it from R, ellmer and Shiny without buying a separate API key.
It serves R and Shiny developers working on their own machine, and it turns any agent that acpx can drive into an ordinary `ellmer::Chat`.
It owns exactly one thing: the connection between acpx and the ellmer ecosystem.

## acpx does the agent work

acpr delegates the ACP protocol, adapter launch, session persistence, queueing and authentication to acpx.
It does not implement ACP itself and does not carry per-agent special cases that acpx or the adapter should own.
An agent bug is fixed upstream, and acpr only works around it with a documented shim that has a removal condition.
acpr pins and tests one acpx version per release, because acpx is pre-1.0 and its interfaces still move.
acpr reuses acpx vocabulary as-is, so `deny-all`, `approve-reads` and `approve-all` mean the same thing in both tools.

## ellmer is the interface

`chat_acp()` returns a real `ellmer::Chat`, so shinychat, querychat, btw and user code work without changes.
acpr adds no parallel chat object, chat UI or prompt API that duplicates ellmer or shinychat.
acpr uses only ellmer's exported API and never reaches into its internals.
An ellmer feature that an agent cannot honour fails with a classed error that names the feature, never a silent no-op.
When ellmer offers a proper extension point for non-HTTP providers, acpr moves to it and retires its bridge.

## Plain chat unless told otherwise

By default an agent behaves like a chat model: an empty temporary working directory, client filesystem and terminal off, every tool request denied.
Agent powers (a project directory, approving reads, approving everything) are opt-in, written explicitly in the call, and shown when the chat is printed.
acpr describes these settings as policies, not a sandbox, because adapters can still run their own native tools.
The local bridge listens only on loopback and requires a per-conversation secret.
acpr never reads, stores or forwards subscription credentials; login happens in the vendor's own CLI.

## One person, one subscription

acpr is built so each user brings and authenticates their own subscription: locally in the R console, RStudio, Positron, or a Shiny app, or in a hosted app where every user signs in to their own isolated profile via the vendor's official web portal.
When running in a deployed environment without an explicit isolated profile, acpr warns once.
acpr never helps pool, share or resell one subscription across multiple users.

## Built like an r-lib package

Public names follow the tidyverse design guide: `acp_*()` for acpx operations, `chat_acp()` and `models_acp()` to match ellmer's families.
Every user-facing error is a classed cli condition that says what failed and the next step to fix it.
The full test suite runs without any subscription, against a scripted fake ACP agent driven through acpx.
Live agent tests run on the maintainer's machine before each release, never in CI.
Dependencies stay small; a new Import needs a reason no existing one covers.
Claude Code, Codex, Gemini CLI, GitHub Copilot, OpenCode, Qwen Code and Pi are first-class: documented, tested and used in examples.
Other agents acpx supports work on a best-effort basis.

## Scope

acpr is not an ACP client implementation, not an agent orchestration framework, and not a Shiny UI kit.
It does not replace ellmer providers that use API keys, and it does not wrap acpx flows, compare or multi-agent runs.
Tools registered with ellmer run in the user's R session, never inside the agent's process; until that path exists, registering a tool errors.

A change aligns when it makes a subscription-backed `ellmer::Chat` work more like any other ellmer chat, keeps the plain-chat default intact, or removes R-side code by relying on acpx or ellmer.
A change should be resisted when it reimplements something acpx already does, depends on ellmer internals, widens agent powers without an explicit opt-in, adds UI that belongs in shinychat, or serves multi-user deployments.
