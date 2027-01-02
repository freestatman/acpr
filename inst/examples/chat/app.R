# Minimal acpr + shinychat app.
#
# Uses your local CLI login for one agent. Pick the agent with the
# ACPR_AGENT environment variable (default: the first installed Tier 1 agent, or Claude).
#
#   shiny::runApp(system.file("examples/chat", package = "acpr"))

library(shiny)
library(shinychat)
library(acpr)
source(system.file("examples/auth-ui.R", package = "acpr"), local = TRUE)

agents <- acp_agents()
agent <- Sys.getenv("ACPR_AGENT", unset = "")
if (!nzchar(agent)) {
  installed <- agents$name[agents$installed & agents$tier == 1L]
  agent <- if (length(installed) > 0L) installed[[1]] else "claude"
}

ui <- bslib::page_fillable(
  title = paste("acpr chat:", agent),
  example_auth_ui("auth"),
  actionButton("connect", "Connect"),
  chat_ui("chat", placeholder = paste("Ask", agent, "anything..."))
)

server <- function(input, output, session) {
  # Plain chat: empty temp directory, ACP permission requests denied.
  # The bridge conversation is closed automatically when the session ends.
  client <- NULL
  chat_srv <- NULL
  connect <- function(a) {
    next_client <- tryCatch(chat_acp(a, system_prompt = "Be concise."), error = function(e) {
      showNotification("Could not connect. Check the provider CLI and acpx installation.", type = "error")
      NULL
    })
    if (is.null(next_client)) return(invisible(FALSE))
    if (is.null(chat_srv)) {
      chat_srv <<- chat_server("chat", next_client, history = FALSE)
    } else {
      chat_srv$set_client(next_client, sync = FALSE)
      chat_clear("chat")
    }
    if (!is.null(client)) acp_chat_close(client)
    client <<- next_client
    invisible(TRUE)
  }
  auth <- example_auth_server("auth", function() agent, connect)
  isolate(auth$request_connect())
  observeEvent(input$connect, auth$request_connect())
  session$onSessionEnded(function() if (!is.null(client)) acp_chat_close(client))
}

shinyApp(ui, server)
