# acpr

<!-- badges: start -->
[![Lifecycle: experimental](https://img.shields.io/badge/lifecycle-experimental-orange.svg)](https://lifecycle.r-lib.org/articles/stages.html#experimental)
<!-- badges: end -->

> [!NOTE]
> acpr is in the design stage. The code below shows the intended API, not working code yet.

acpr lets you use the AI subscription you already pay for (Claude Pro/Max, ChatGPT plans via Codex, Gemini, GitHub Copilot, and others) from R.
It wraps [acpx](https://acpx.sh/), a headless client for the [Agent Client Protocol](https://agentclientprotocol.com), and gives you an ordinary [ellmer](https://ellmer.tidyverse.org) chat object.
That means it works anywhere ellmer works, including [shinychat](https://posit-dev.github.io/shinychat/), querychat and btw, with no API key.

## Installation

```r
# install.packages("pak")
pak::pak("freestatman/acpr")
```

acpr needs [Node.js](https://nodejs.org) 22.13 or newer, plus the CLI of each agent you want to use, installed and logged in (for example `claude`, `codex`, `gemini`, `copilot`).
Then:

```r
acpr::acp_install()   # installs the tested version of acpx for acpr
acpr::acp_sitrep()    # shows what is installed and logged in, and how to fix the rest
```

See `?acp_bridge` to use an existing acpx installation with chat or model discovery.

## Usage

```r
library(acpr)

chat <- chat_acp("claude")
chat$chat("Explain tidy data in one sentence.")
```

Use it in a Shiny app exactly like any other ellmer chat:

```r
library(shiny)
library(shinychat)

ui <- bslib::page_fillable(chat_ui("chat"))

server <- function(input, output, session) {
  chat_server("chat", chat_acp("codex"))
}

shinyApp(ui, server)
```

## Plain chat by default

The agents behind acpx are coding agents that can read files and run commands.
By default, acpr runs them as a plain chat: in an empty temporary folder, with every tool request denied.
Give an agent more access only when you need it, and only on purpose:

```r
# Let the agent read (but not change) the current project
chat <- chat_acp("claude", cwd = ".", permissions = "approve-reads")
```

These settings are policies, not a sandbox. See `vignette("safety")`.

## Supported agents

Full support: Claude Code, Codex, Gemini CLI, GitHub Copilot, OpenCode, Qwen Code, Pi.
Every other agent [acpx supports](https://acpx.sh/) works on a best-effort basis.
`acp_agents()` lists them all.

## Scope and terms

acpr is for one person using their own subscription on their own machine.
It is not meant for deployed or multi-user apps, and it does not help share a subscription.
You are responsible for following your AI provider's terms of service.

## Related

- [ellmer](https://ellmer.tidyverse.org): the chat interface acpr plugs into.
- [acpx](https://github.com/openclaw/acpx): the ACP client acpr wraps.
- [VISION.md](VISION.md): what acpr is and is not.
