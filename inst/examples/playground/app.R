# acpr playground: interactive tour of the acpr 0.1.0 public API.
#
#   * Chat               chat_acp() + shinychat, optional double_it R tool
#   * Structured output  acp_structured() with ellmer type specifications
#   * Events             as.data.frame(acp_exec_events())
#   * Environment        acp_available(), acp_agents(), acp_bridge_status()
#
# Uses your local CLI logins (e.g. `agy`, `codex`, `claude`, `copilot`).
# Override the startup agent with ACPR_AGENT, e.g. ACPR_AGENT=antigravity.
#
#   shiny::runApp(system.file("examples/playground", package = "acpr"))

library(shiny)
library(bslib)
library(shinychat)
library(acpr)
source(system.file("examples/auth-ui.R", package = "acpr"), local = TRUE)

# ---- Static configuration ---------------------------------------------------

agent_labels <- c(
  codex = "Codex (ChatGPT)",
  antigravity = "Antigravity (agy)",
  claude = "Claude Code",
  gemini = "Gemini CLI",
  copilot = "GitHub Copilot",
  opencode = "OpenCode",
  qwen = "Qwen Code",
  pi = "Pi"
)

agent_table <- acp_agents()
installed_agents <- intersect(
  names(agent_labels),
  agent_table$name[agent_table$installed]
)
agent_choices <- stats::setNames(
  names(agent_labels),
  ifelse(
    names(agent_labels) %in% installed_agents,
    agent_labels,
    paste(agent_labels, "(not installed)")
  )
)

env_agent <- Sys.getenv("ACPR_AGENT", unset = "")
default_agent <- if (nzchar(env_agent) && env_agent %in% names(agent_labels)) {
  env_agent
} else if (length(installed_agents) > 0L) {
  installed_agents[[1]]
} else {
  "claude"
}

permission_choices <- c(
  "Plain chat (deny-all)" = "deny-all",
  "Read project (approve-reads)" = "approve-reads",
  "Full agent (approve-all)" = "approve-all"
)

permission_help <- list(
  "deny-all" = list(
    class = "alert-light border",
    text = "Empty temporary folder, client filesystem and terminal off, ACP permission requests denied."
  ),
  "approve-reads" = list(
    class = "alert-info",
    text = "Filesystem reads inside the working directory are approved. Terminal and edits are denied."
  ),
  "approve-all" = list(
    class = "alert-warning",
    text = "The agent can read/edit files and run shell commands in the working directory without asking. Permission modes are policies, not an OS sandbox."
  )
)

# Stored as R code so the schema displayed in the UI is exactly what runs.
schema_presets <- list(
  pkg_summary = list(
    label = "Package summary",
    prompt = "Summarize the R package ggplot2: one sentence, a maturity score from 1 to 10, three short tags, and whether you recommend it.",
    code = 'ellmer::type_object(
  "R package summary",
  name = ellmer::type_string("Package name"),
  summary = ellmer::type_string("One-sentence summary"),
  score = ellmer::type_integer("Maturity score from 1 to 10"),
  tags = ellmer::type_array(ellmer::type_string(), "Three short tags"),
  recommended = ellmer::type_boolean("Recommended for R users?")
)'
  ),
  issue_triage = list(
    label = "Issue triage",
    prompt = "Triage this report: 'App crashes when clicking Connect with a nonexistent working directory.'",
    code = 'ellmer::type_object(
  "Issue triage",
  priority = ellmer::type_enum(c("low", "medium", "high"), "Priority level"),
  category = ellmer::type_enum(c("bug", "feature", "docs"), "Issue category"),
  root_cause = ellmer::type_string("Likely root cause"),
  next_step = ellmer::type_string("Recommended fix")
)'
  )
)

# ---- Helpers ----------------------------------------------------------------

alert <- function(class, ...) {
  div(class = paste("alert py-2 px-2 small mb-2", class), ...)
}

try_notify <- function(expr, prefix = NULL) {
  tryCatch(expr, error = function(e) {
    showNotification(paste0(prefix, conditionMessage(e)), type = "error", duration = 8)
    NULL
  })
}

blank_to_null <- function(x) {
  x <- trimws(x %||% "")
  if (nzchar(x)) x else NULL
}

# ---- UI ---------------------------------------------------------------------

sidebar_ui <- sidebar(
  width = 330,
  selectInput("agent", "Agent", choices = agent_choices, selected = default_agent),
  layout_columns(
    col_widths = c(8, 4),
    selectizeInput(
      "model", "Model",
      choices = c("Agent default" = ""),
      options = list(create = TRUE, placeholder = "Agent default")
    ),
    actionButton("load_models_btn", "Load", class = "btn-outline-secondary btn-sm mt-4")
  ),
  selectInput("permissions", "Permissions", choices = permission_choices),
  uiOutput("permission_help_ui"),
  conditionalPanel(
    "input.permissions != 'deny-all'",
    textInput("cwd", "Working directory", value = getwd())
  ),
  checkboxInput("r_tool", "Enable double_it R tool", value = FALSE),
  conditionalPanel(
    "input.r_tool",
    helpText("Runs in this R session even with deny-all. Apply settings to start a new chat.")
  ),
  accordion(
    open = FALSE,
    accordion_panel(
      "Advanced",
      textAreaInput("system_prompt", "System prompt", value = "You are a helpful R and Shiny assistant.", rows = 2),
      checkboxInput("show_activity", "Show native agent activity in chat", value = FALSE),
      numericInput("timeout", "Per-turn timeout (seconds)", value = 120, min = 10, step = 10),
      textInput("resume_id", "Resume ACP session ID", placeholder = "Blank for a fresh session")
    )
  ),
  example_auth_ui("auth"),
  actionButton("connect_btn", "Connect / apply settings", class = "btn-primary btn-sm w-100"),
  hr(class = "my-1"),
  uiOutput("connection_ui")
)

structured_tab <- nav_panel(
  "Structured output",
  layout_columns(
    col_widths = c(5, 7),
    card(
      card_header("Schema and prompt"),
      selectInput(
        "struct_preset", "ellmer type",
        choices = stats::setNames(names(schema_presets), vapply(schema_presets, `[[`, "", "label"))
      ),
      textAreaInput("struct_prompt", "Prompt", value = schema_presets[[1]]$prompt, rows = 4),
      numericInput("struct_retries", "Max validation retries", value = 1L, min = 0L, max = 3L, step = 1L),
      actionButton("run_struct_btn", "Run acp_structured()", class = "btn-primary btn-sm"),
      verbatimTextOutput("struct_schema_code")
    ),
    card(
      card_header("Validated result"),
      uiOutput("struct_status_ui"),
      verbatimTextOutput("struct_result_out")
    )
  )
)

events_tab <- nav_panel(
  "Events",
  card(
    card_header("One-shot prompt via as.data.frame(acp_exec_events())"),
    layout_columns(
      col_widths = c(9, 3),
      textInput(
        "events_prompt", NULL,
        value = "Explain the Agent Client Protocol in two short bullet points.",
        width = "100%"
      ),
      actionButton("run_events_btn", "Run acp_exec_events()", class = "btn-primary btn-sm w-100")
    ),
    uiOutput("events_summary_ui"),
    tableOutput("events_table")
  )
)

environment_tab <- nav_panel(
  "Environment",
  card(
    card_header(
      class = "d-flex justify-content-between align-items-center",
      "Runtime, bridge, and installed agents",
      div(
        class = "d-flex gap-1",
        actionButton("refresh_env_btn", "Refresh", class = "btn-outline-secondary btn-sm"),
        actionButton("stop_bridge_btn", "Stop bridge", class = "btn-outline-danger btn-sm")
      )
    ),
    uiOutput("env_runtime_ui"),
    tableOutput("agents_table")
  )
)

ui <- page_sidebar(
  title = "acpr playground",
  fillable = TRUE,
  sidebar = sidebar_ui,
  navset_card_underline(
    id = "main_tabs",
    full_screen = TRUE,
    nav_panel(
      "Chat",
      uiOutput("tool_demo"),
      chat_ui("chat", placeholder = "Ask anything...")
    ),
    structured_tab,
    events_tab,
    environment_tab
  )
)

# ---- Server -----------------------------------------------------------------

server <- function(input, output, session) {
  conn <- reactiveVal(NULL)
  chat_srv <- NULL
  env_tick <- reactiveVal(0L)
  bump_env <- function() env_tick(isolate(env_tick()) + 1L)

  current_cwd <- function() {
    if (!isTRUE(input$permissions %in% c("approve-reads", "approve-all"))) {
      return(NULL)
    }
    wd <- trimws(input$cwd %||% "")
    if (nzchar(wd) && dir.exists(wd)) normalizePath(wd) else NA_character_
  }

  check_cwd <- function() {
    wd <- current_cwd()
    if (identical(wd, NA_character_)) {
      showNotification(paste("Working directory does not exist:", input$cwd), type = "error")
      req(FALSE)
    }
    wd
  }

  # ---- Connection -----------------------------------------------------------

  connect <- function(agent = input$agent %||% default_agent) {
    wd <- check_cwd()
    model <- blank_to_null(input$model)
    perms <- input$permissions %||% "deny-all"
    timeout <- input$timeout %||% 120

    client <- try_notify(
      chat_acp(
        agent = agent,
        system_prompt = blank_to_null(input$system_prompt),
        model = model,
        cwd = wd,
        permissions = perms,
        resume = blank_to_null(input$resume_id),
        show_activity = isTRUE(input$show_activity),
        timeout = timeout
      ),
      prefix = paste0("Could not start ", agent, ": ")
    )
    if (is.null(client)) {
      return(invisible(FALSE))
    }

    # Keep the receipt scoped to this client, even when reconnecting.
    receipt <- NULL
    if (isTRUE(input$r_tool)) {
      receipt <- reactiveVal("Waiting for an R call")
      double_it <- function(x) {
        if (!is.numeric(x) || length(x) != 1L || !is.finite(x) || !is.finite(2 * x)) {
          stop("Supply one finite number whose double is finite.")
        }
        result <- 2 * x
        receipt(sprintf("Last R call: double_it(%s) = %s", x, result))
        result
      }
      client$register_tool(ellmer::tool(
        double_it, "Double a number in the active R session",
        arguments = list(x = ellmer::type_number("Number to double"))
      ))
    }

    if (is.null(chat_srv)) {
      chat_srv <<- chat_server("chat", client, history = FALSE)
    } else {
      chat_srv$set_client(client, sync = FALSE)
      chat_clear("chat")
    }
    old <- isolate(conn())
    if (!is.null(old)) acp_chat_close(old$client)

    conn(list(
      client = client, agent = agent, model = model,
      permissions = perms, cwd = wd, receipt = receipt
    ))
    bump_env()
    showNotification(paste0("Connected to ", agent, " (", perms, ")"), duration = 3)
    invisible(TRUE)
  }

  auth <- example_auth_server("auth", function() input$agent %||% default_agent, connect)
  isolate(auth$request_connect())

  observeEvent(input$connect_btn, auth$request_connect())

  output$tool_demo <- renderUI({
    receipt <- conn()$receipt
    if (is.null(receipt)) return(NULL)
    div(
      class = "d-flex flex-wrap align-items-center gap-2 border-bottom pb-2 small",
      actionButton("insert_tool_prompt", "Insert example prompt", class = "btn-outline-primary btn-sm"),
      tags$code(textOutput("tool_receipt", inline = TRUE)),
      span(class = "text-muted", "Requires an agent with MCP support.")
    )
  })

  output$tool_receipt <- renderText({
    receipt <- conn()$receipt
    req(!is.null(receipt))
    receipt()
  })

  observeEvent(input$insert_tool_prompt, {
    req(!is.null(conn()$receipt))
    update_chat_user_input(
      "chat", value = "Call the double_it R tool with x = 21 and report the result.",
      focus = TRUE
    )
  })

  output$permission_help_ui <- renderUI({
    help <- permission_help[[input$permissions %||% "deny-all"]]
    alert(help$class, help$text)
  })

  output$connection_ui <- renderUI({
    env_tick()
    cn <- conn()
    br <- acp_bridge_status()
    row <- function(label, value) tags$div(tags$strong(label), tags$code(value))
    if (is.null(cn)) {
      return(alert("alert-warning", "Not connected. Choose an installed agent and click Connect."))
    }
    div(
      class = "small text-muted",
      row("Agent: ", cn$agent),
      row("Model: ", cn$model %||% "agent default"),
      row("Permissions: ", cn$permissions),
      row("Workspace: ", cn$cwd %||% "empty temp dir"),
      row("Conversation: ", substr(attr(cn$client, "acpr_conversation_id") %||% "none", 1, 8)),
      row("Bridge: ", if (isTRUE(br$running)) paste0("port ", br$port, ", ", br$conversations, " open") else "stopped")
    )
  })

  # ---- Models ---------------------------------------------------------------

  observeEvent(input$agent, {
    updateSelectizeInput(session, "model", choices = c("Agent default" = ""), selected = "")
  }, ignoreInit = TRUE)

  observeEvent(input$load_models_btn, {
    models <- withProgress(
      message = paste("Asking", input$agent, "for advertised models..."),
      try_notify(models_acp(input$agent))
    )
    req(models)
    if (nrow(models) == 0L) {
      showNotification("This agent does not advertise any models.", type = "warning")
      return()
    }
    choices <- c("Agent default" = "", stats::setNames(models$id, models$name))
    updateSelectizeInput(session, "model", choices = choices, selected = "")
    showNotification(paste("Loaded", nrow(models), "models. Pick one, then click Connect."), duration = 4)
  })

  # ---- Structured output ----------------------------------------------------

  struct_result <- reactiveVal(NULL)

  observeEvent(input$struct_preset, {
    updateTextAreaInput(session, "struct_prompt", value = schema_presets[[input$struct_preset]]$prompt)
  }, ignoreInit = TRUE)

  output$struct_schema_code <- renderText(schema_presets[[input$struct_preset]]$code)

  observeEvent(input$run_struct_btn, {
    wd <- check_cwd()
    preset <- schema_presets[[input$struct_preset]]
    res <- withProgress(message = paste("Running acp_structured() with", input$agent), {
      tryCatch(
        list(ok = TRUE, value = acp_structured(
          prompt = input$struct_prompt,
          type = eval(parse(text = preset$code)),
          agent = input$agent,
          model = blank_to_null(input$model),
          cwd = wd,
          permissions = input$permissions,
          max_retries = as.integer(input$struct_retries %||% 1L),
          timeout = input$timeout
        )),
        error = function(e) list(ok = FALSE, error = conditionMessage(e))
      )
    })
    struct_result(res)
  })

  output$struct_status_ui <- renderUI({
    res <- struct_result()
    if (is.null(res)) {
      div(class = "text-muted small", "Run a preset to get schema-validated JSON back as an R list.")
    } else if (isTRUE(res$ok)) {
      alert("alert-success", "Schema validation passed.")
    } else {
      alert("alert-danger", res$error)
    }
  })

  output$struct_result_out <- renderText({
    res <- struct_result()
    req(isTRUE(res$ok))
    jsonlite::toJSON(res$value, auto_unbox = TRUE, pretty = TRUE)
  })

  # ---- Events ---------------------------------------------------------------

  events_df <- reactiveVal(NULL)

  observeEvent(input$run_events_btn, {
    req(nzchar(trimws(input$events_prompt)))
    wd <- check_cwd()
    df <- withProgress(message = paste("Running acp_exec_events() with", input$agent), {
      try_notify(as.data.frame(acp_exec_events(
        input$events_prompt,
        agent = input$agent,
        model = blank_to_null(input$model),
        cwd = wd,
        permissions = input$permissions,
        timeout = input$timeout
      )))
    })
    events_df(df)
  })

  output$events_summary_ui <- renderUI({
    df <- events_df()
    if (is.null(df)) {
      return(div(class = "text-muted small mt-2", "Run a prompt to inspect thought chunks, message chunks, tool calls, and the stop reason."))
    }
    counts <- table(df$type)
    alert("alert-light border mt-2", paste0(names(counts), ": ", counts, collapse = " | "))
  })

  output$events_table <- renderTable(events_df(), striped = TRUE, spacing = "xs", width = "100%", na = "")

  # ---- Environment ----------------------------------------------------------

  observeEvent(input$refresh_env_btn, bump_env())

  observeEvent(input$stop_bridge_btn, {
    stopped <- acp_bridge_stop()
    conn(NULL)
    bump_env()
    showNotification(if (isTRUE(stopped)) "Bridge stopped." else "Bridge was already stopped.", duration = 3)
  })

  output$env_runtime_ui <- renderUI({
    env_tick()
    ver <- tryCatch(acp_version(), error = function(e) "not found")
    br <- acp_bridge_status()
    div(
      class = "small mb-2",
      tags$div(tags$strong("acp_available(): "), tags$code(acp_available())),
      tags$div(
        tags$strong("acpx: "), tags$code(ver),
        " (tested: ", tags$code(acp_supported_version()), ")"
      ),
      tags$div(
        tags$strong("Bridge: "),
        tags$code(if (isTRUE(br$running)) paste0(br$url, " (pid ", br$pid, ", ", br$conversations, " conv)") else "stopped")
      )
    )
  })

  output$agents_table <- renderTable({
    env_tick()
    acp_agents()
  }, striped = TRUE, spacing = "xs", width = "100%")
}

shinyApp(ui, server)
