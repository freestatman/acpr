# acpr

<!-- badges: start -->
[![Lifecycle: experimental](https://img.shields.io/badge/lifecycle-experimental-orange.svg)](https://lifecycle.r-lib.org/articles/stages.html#experimental)
<!-- badges: end -->

> [!NOTE]
> `acpr` is **experimental** and built with AI assistance (see [AI-assisted development](#ai-assisted-development)). Before connecting any subscription, please read [Usage note & subscription Terms of Service](#usage-note--subscription-terms-of-service).

`acpr` lets you use the AI subscription you already pay for (Claude Code, Codex / ChatGPT, Antigravity, Gemini CLI, GitHub Copilot, OpenCode, Qwen Code, Pi, and other ACP-compatible agents) from R without a separate metered API key.
It wraps [acpx](https://acpx.sh/), a headless client for the [Agent Client Protocol (ACP)](https://agentclientprotocol.com), and returns an ordinary [ellmer](https://ellmer.tidyverse.org) `Chat` object for text chat, streaming, and [shinychat](https://posit-dev.github.io/shinychat/).

## Installation

```r
# install.packages("pak")
pak::pak("freestatman/acpr")
```

`acpr` requires [Node.js](https://nodejs.org) 22.13 or newer, plus the CLI of each agent you want to use installed on your machine (for example `claude`, `codex`, `agy`, `gemini`, `copilot`).
Then install the tested `acpx` version and check your environment:

```r
acpr::acp_install()   # installs the tested version of acpx for acpr
acpr::acp_sitrep()    # checks Node.js, acpx, and installed agent CLIs
```

See `?acpr::acp_bridge` if you prefer to point `acpr` at an existing `acpx` installation.

## Usage

### Chat with `ellmer`

```r
library(acpr)

chat <- chat_acp("codex")
chat$chat("Explain tidy data in one sentence.")

# Inspect models advertised by an agent
models_acp("codex")
```

### Register an R tool

Agents that accept ACP-provided stdio MCP servers can call functions registered
with `ellmer`. Each function runs in your current R session.

```r
chat <- acpr::chat_acp("codex")
double_it <- function(x) 2 * x
chat$register_tool(ellmer::tool(
  double_it, "Double a number", arguments = list(x = ellmer::type_number())
))
chat$chat("Use double_it to double 21.")
chat$set_tools(list())  # Remove all registered tools
acpr::acp_chat_close(chat)
```

**Only register functions you trust the agent to run.** Even with
`permissions = "deny-all"`, registered R tools have your R session's access
and their results go back to the agent. Validate inputs and limit returned data.
Agent configuration may prevent MCP use. The bridge handles one call at a time.
Changing the advertised tool definitions starts a new ACP session with the chat transcript on the next turn.
Use text inputs only. The bridge can omit images and other attachments.
For structured output, use `acp_structured()` instead of `chat$chat_structured()`.

### Use with `shinychat`

Install the optional app dependencies with `install.packages(c("shiny", "shinychat", "bslib"))`. Then pass the chat directly to `chat_server()`:

```r
library(shiny)
library(shinychat)
library(acpr)

ui <- bslib::page_fillable(chat_ui("chat"))

server <- function(input, output, session) {
  chat_server("chat", chat_acp("codex"))
}

shinyApp(ui, server)
```

For personal local use, both examples show CLI authentication status and
offer **Sign in via browser** for Codex and Antigravity. Codex displays a
device code; Antigravity accepts a provider-issued authorization code. After
successful sign-in the app checks the CLI login and reconnects. For other
agents, sign in through their native CLI and then connect.

From R, use `acp_auth_status("codex")` and, if needed,
`acp_auth_start("codex")`. Open the returned session's official portal URL,
enter the device code there, and check `acp_auth_poll(session)`. For an OAuth
code flow, use `acp_auth_submit(session, code)`; use
`acp_auth_cancel(session)` to stop an unfinished login. Keep these sessions,
URLs and codes private. No subscription tokens are handled by acpr. These
examples are local, single-user demonstrations, not a shared authentication
service.

Two example apps ship with the package:

```r
# Minimal single-agent chat (set ACPR_AGENT to choose the agent)
shiny::runApp(system.file("examples/chat", package = "acpr"))

# Playground: switch agents/models/permissions, structured output, events, environment
shiny::runApp(system.file("examples/playground", package = "acpr"))
```

To try an R tool in the playground, select **Enable double_it R tool** and
**Connect / apply settings**. Click **Insert example prompt** and send it.
If the agent calls the tool, expand **Used double_it** to inspect the arguments
and result. The **Last R call** line confirms execution in R. The separate
**Show native agent activity in chat** setting controls the agent's own tools.

If an older bridge rejects tool registration after an upgrade, restart the R
process hosting the app and launch it again. Refreshing the browser alone
keeps the same bridge.

### One-shot prompts, events, and structured output

```r
# Stateless one-shot prompt
acp_exec("Summarize the tidy data principles in 3 bullets.", agent = "codex")

# Tidy data.frame of ACP events (message chunks, thought chunks, tool calls)
ev <- acp_exec_events("Explain ACP in two sentences.", agent = "codex")
as.data.frame(ev)

# Schema-validated structured extraction using ellmer types
acp_structured(
  "Summarize ggplot2 in one sentence with a maturity score from 1 to 10.",
  type = ellmer::type_object(
    name = ellmer::type_string(),
    summary = ellmer::type_string(),
    score = ellmer::type_integer()
  ),
  agent = "codex"
)
```

## Plain chat by default

The agents behind `acpx` are coding agents capable of reading files and executing shell commands.
By default, `acpr` runs them in **plain chat** mode: inside an empty temporary directory (`cwd = NULL`), with client filesystem and terminal callbacks disabled and `permissions = "deny-all"`.

Grant workspace access only when you need it, and only explicitly:

```r
# Approve ACP read requests in the current project
chat <- chat_acp("claude", cwd = ".", permissions = "approve-reads")
```

**Important:** Permission modes (`"deny-all"`, `"approve-reads"`, `"approve-all"`) are ACP protocol policies, **not** an OS sandbox—an agent adapter may still invoke its own native tools according to its local configuration. See `?chat_acp` and [VISION.md](VISION.md) for details.

## Supported agents

- **First-class (Tier 1):** Antigravity (`agy`), Claude Code (`claude`), Codex (`codex`), Gemini CLI (`gemini`), GitHub Copilot (`copilot`), OpenCode (`opencode`), Qwen Code (`qwen`), and Pi (`pi`).
- **Best-effort (Tier 2):** Other agents [acpx supports](https://acpx.sh/) (such as Cursor, OpenClaw, Kiro, Kilo Code, and Mux).

Run `acp_agents()` to list the agents in the package registry and check which CLIs are on your `PATH`.

## Usage note & subscription Terms of Service

- **Your computer, your subscriptions.** `acpr` runs locally on your machine and invokes the vendor CLIs you already installed and signed into. Your prompts—and any project files you explicitly opt in to share—go straight from your machine to the AI provider you chose through your own account. Each vendor CLI owns its own authentication: `acpr` never reads, stores, refreshes, or forwards subscription tokens, and does not proxy traffic through any third-party service.
- **Check and comply with your provider's Terms of Service.** Headless and third-party CLI harness usage draws from your signed-in subscription's limits and is governed strictly by your AI provider's current Terms of Service, Acceptable Use Policy, and plan rules (consumer vs. Team/Enterprise/API). Provider policies regarding third-party harnesses, CLI automation, and subscription OAuth logins vary by vendor and can change without notice (for example, some consumer plans restrict subscription credentials to official first-party interfaces or treat automated usage differently from interactive use). **You are solely responsible for checking and complying with each provider's terms before using `acpr`.**
- **Personal use only; use API keys for shared or production apps.** Subscription allowances assume ordinary personal use by one person on their own account. Do not use `acpr` to pool, share, proxy, or resell a subscription across users. For deployed, multi-user, or always-on production applications, use a metered developer API key directly with `ellmer` (such as `ellmer::chat_anthropic()`, `ellmer::chat_openai()`, or `ellmer::chat_google_gemini()`).
- **Review outputs and agent actions.** AI-generated responses can be inaccurate, and opting in to `approve-reads` or `approve-all` allows local file access or command execution. You are responsible for reviewing outputs and any local actions taken by an agent.
- **No warranty.** `acpr` is open-source software licensed under the MIT License and provided "as is", without warranty of any kind.

## AI-assisted development

This package was designed, implemented, and documented with substantial **AI assistance** under human direction and review.
Correctness is guarded by a subscription-free `testthat` suite (using a scripted fake ACP agent driven through `acpx`) and `R CMD check`, but as an experimental AI-assisted project, please inspect the code and verify behavior for your own use case—especially before granting workspace permissions beyond the default `"deny-all"`.

## Related

- [ellmer](https://ellmer.tidyverse.org): the chat interface `acpr` plugs into.
- [acpx](https://github.com/openclaw/acpx): the headless ACP client `acpr` wraps.
- [VISION.md](VISION.md): design principles, scope, and non-goals.
