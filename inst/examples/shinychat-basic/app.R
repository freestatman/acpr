library(shiny)
library(bslib)
library(shinychat)
library(acpr)

ui <- page_fillable(
  title = "acpr + ellmer + shinychat",
  layout_sidebar(
    sidebar = sidebar(
      selectInput(
        "agent",
        "Agent",
        choices = c("claude", "codex", "gemini", "copilot", "opencode", "qwen", "pi"),
        selected = "claude"
      ),
      helpText(
        "Connects to your local AI subscription CLI via acpx. ",
        "Runs in plain-chat mode (empty temp folder, deny-all) by default."
      )
    ),
    chat_ui("chat", placeholder = "Ask anything...")
  )
)

server <- function(input, output, session) {
  client <- reactive({
    chat_acp(
      agent = input$agent,
      system_prompt = "You are a helpful R and Shiny assistant."
    )
  })

  observeEvent(client(), {
    chat_server("chat", client(), session = session)
  })
}

shinyApp(ui, server)
