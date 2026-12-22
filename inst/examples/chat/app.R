# Minimal acpr + shinychat app.
#
# Uses your local CLI login for one agent. Pick the agent with the
# ACPR_AGENT environment variable (default: the first installed Tier 1 agent, or Claude).
#
#   shiny::runApp(system.file("examples/chat", package = "acpr"))

library(shiny)
library(shinychat)
library(acpr)

agents <- acp_agents()
agent <- Sys.getenv("ACPR_AGENT", unset = "")
if (!nzchar(agent)) {
  installed <- agents$name[agents$installed & agents$tier == 1L]
  agent <- if (length(installed) > 0L) installed[[1]] else "claude"
}

ui <- bslib::page_fillable(
  title = paste("acpr chat:", agent),
  chat_ui("chat", placeholder = paste("Ask", agent, "anything..."))
)

server <- function(input, output, session) {
  # Plain chat: empty temp directory, ACP permission requests denied.
  # The bridge conversation is closed automatically when the session ends.
  chat_server("chat", chat_acp(agent, system_prompt = "Be concise."))
}

shinyApp(ui, server)
