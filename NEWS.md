# acpr 0.1.0

* Initial release connecting `ellmer` and `shinychat` to subscription-backed ACP coding agents via `acpx`.
* Registered `ellmer` tools run in the calling R session for agents supporting ACP-provided stdio MCP servers.
* Structured validation distinguishes arrays, objects and scalars and rejects duplicate object fields.
* Core chat and model API: `chat_acp()`, `acp_chat_close()`, and `models_acp()` backed by a loopback-only local Node.js bridge (`acp_bridge_status()`, `acp_bridge_stop()`), with automatic conversation cleanup on Shiny session end and garbage collection.
* One-shot execution and structured output: `acp_exec()`, `acp_exec_events()` (with `as.data.frame()` and `print()` S3 methods), and `acp_structured()`.
* Environment and installation helpers: `acp_install()`, `acp_uninstall()`, `acp_supported_version()`, `acp_version()`, `acp_available()`, `acp_agents()`, and `acp_sitrep()`.
* Bridge runtime loading resolves `acpx/dist/runtime.js` from the selected `acpx` installation, including recognized Windows npm `.cmd` shims (`?acp_bridge`).
* Restores public CLI sign-in helpers and browser login in both local Shiny examples for Codex and Antigravity; other providers use their native CLI.
* Ships two example Shiny apps: `inst/examples/chat` (minimal) and `inst/examples/playground` (full API tour).
