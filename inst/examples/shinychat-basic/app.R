library(shiny)
library(bslib)
library(shinychat)
library(ellmer)
library(acpr)

agent_choices <- c(
  "Codex (ChatGPT)" = "codex",
  "Antigravity (agy)" = "antigravity",
  "Claude Code" = "claude",
  "GitHub Copilot" = "copilot",
  "OpenCode" = "opencode",
  "Qwen Code" = "qwen",
  "Pi" = "pi",
  "Gemini CLI (gemini)" = "gemini"
)

permission_choices <- c(
  "Plain chat — deny-all (default, isolated temp dir)" = "deny-all",
  "Read workspace — approve-reads (fs on, terminal off)" = "approve-reads",
  "Unsandboxed / Full agent — approve-all (fs + terminal on)" = "approve-all"
)

schema_presets <- list(
  pkg_summary = list(
    label = "Package Summary (name, score, tags, recommended)",
    prompt = "Summarize the R package ggplot2 in one sentence, give a maturity score 1-10, 3 short tags, and whether it is recommended.",
    code = paste(
      "ellmer::type_object(",
      '  "R package summary",',
      '  name = ellmer::type_string("Package name"),',
      '  summary = ellmer::type_string("One-sentence summary"),',
      '  score = ellmer::type_integer("Maturity score from 1 to 10"),',
      '  tags = ellmer::type_array(ellmer::type_string(), "3 short tags"),',
      '  recommended = ellmer::type_boolean("Recommended for R users?")',
      ")",
      sep = "\n"
    ),
    type = function() {
      ellmer::type_object(
        "R package summary",
        name = ellmer::type_string("Package name"),
        summary = ellmer::type_string("One-sentence summary"),
        score = ellmer::type_integer("Maturity score from 1 to 10"),
        tags = ellmer::type_array(ellmer::type_string(), "3 short tags"),
        recommended = ellmer::type_boolean("Recommended for R users?")
      )
    }
  ),
  issue_triage = list(
    label = "Issue Triage (priority, category, action)",
    prompt = "Triage this report: 'App crashes when clicking Connect with a nonexistent working directory.'",
    code = paste(
      "ellmer::type_object(",
      '  "Issue triage",',
      '  priority = ellmer::type_enum(c("low", "medium", "high"), "Priority level"),',
      '  category = ellmer::type_enum(c("bug", "feature", "docs"), "Issue category"),',
      '  root_cause = ellmer::type_string("Likely root cause"),',
      '  next_step = ellmer::type_string("Recommended fix")',
      ")",
      sep = "\n"
    ),
    type = function() {
      ellmer::type_object(
        "Issue triage",
        priority = ellmer::type_enum(c("low", "medium", "high"), "Priority level"),
        category = ellmer::type_enum(c("bug", "feature", "docs"), "Issue category"),
        root_cause = ellmer::type_string("Likely root cause"),
        next_step = ellmer::type_string("Recommended fix")
      )
    }
  )
)

pick_default_agent <- function() {
  preferred <- c("codex", "antigravity", "claude", "copilot", "opencode", "pi", "qwen", "gemini")
  for (ag in preferred) {
    if (isTRUE(acp_available(ag))) {
      return(ag)
    }
  }
  "codex"
}

ui <- page_fillable(
  title = "acpr + ellmer + shinychat",
  layout_sidebar(
    sidebar = sidebar(
      width = 340,
      selectInput(
        "agent",
        "ACP Provider",
        choices = agent_choices,
        selected = pick_default_agent()
      ),
      radioButtons(
        "auth_mode",
        "Account Scope",
        choices = c(
          "Use local CLI login" = "local",
          "Sign in with my own account (isolated session)" = "isolated"
        ),
        selected = "local"
      ),
      uiOutput("auth_status_ui"),
      hr(),
      selectInput(
        "permissions",
        "Tool Permissions & Sandbox Policy",
        choices = permission_choices,
        selected = "deny-all"
      ),
      uiOutput("permission_help_ui"),
      conditionalPanel(
        condition = "input.permissions != 'deny-all'",
        textInput(
          "cwd",
          "Working Directory (cwd)",
          value = getwd(),
          placeholder = "/path/to/your/project"
        )
      ),
      checkboxInput(
        "show_activity",
        "Show agent tool activity in chat",
        value = FALSE
      ),
      textInput(
        "resume_id",
        "Resume ACP Session ID (optional)",
        value = "",
        placeholder = "Leave blank for a fresh session"
      ),
      div(
        class = "d-grid gap-2 mt-2",
        actionButton("connect_btn", "Connect / Apply Settings", class = "btn-primary btn-sm"),
        actionButton("login_btn", "Sign in via Web Portal", class = "btn-outline-secondary btn-sm")
      ),
      hr(),
      uiOutput("session_info_ui")
    ),
    navset_card_underline(
      id = "main_tabs",
      full_screen = TRUE,
      nav_panel(
        title = "Chat (chat_acp)",
        chat_ui("chat", placeholder = "Ask anything...")
      ),
      nav_panel(
        title = "Structured Output (acp_structured)",
        layout_columns(
          col_widths = c(5, 7),
          card(
            card_header("Schema & Prompt"),
            selectInput(
              "struct_preset",
              "ellmer Type Preset",
              choices = setNames(names(schema_presets), vapply(schema_presets, `[[`, character(1), "label")),
              selected = "pkg_summary"
            ),
            textAreaInput(
              "struct_prompt",
              "Prompt",
              value = schema_presets$pkg_summary$prompt,
              rows = 4
            ),
            numericInput("struct_retries", "Max validation retries", value = 1L, min = 0L, max = 3L, step = 1L),
            actionButton("run_struct_btn", "Run acp_structured()", class = "btn-primary btn-sm"),
            hr(),
            tags$div(class = "small fw-semibold mb-1", "ellmer schema definition:"),
            verbatimTextOutput("struct_schema_code")
          ),
          card(
            card_header("Validated Result (R list & JSON)"),
            uiOutput("struct_status_ui"),
            verbatimTextOutput("struct_result_out")
          )
        )
      ),
      nav_panel(
        title = "Events Explorer (acp_events)",
        card(
          card_header("One-shot ACP Event Stream -> Tidy data.frame"),
          layout_columns(
            col_widths = c(9, 3),
            textInput(
              "events_prompt",
              NULL,
              value = "Reply in two short bullet points explaining what ACP is.",
              placeholder = "Enter a one-shot prompt to inspect ACP NDJSON events..."
            ),
            actionButton("run_events_btn", "Run acp_events()", class = "btn-primary btn-sm w-100")
          ),
          uiOutput("events_summary_ui"),
          tableOutput("events_table")
        )
      ),
      nav_panel(
        title = "Environment & Sessions",
        layout_columns(
          col_widths = c(6, 6),
          card(
            card_header(
              class = "d-flex justify-content-between align-items-center",
              span("Runtime & Agents (acp_available / acp_agents / models_acp)"),
              div(
                class = "d-flex gap-1",
                actionButton("refresh_env_btn", "Refresh", class = "btn-outline-secondary btn-sm"),
                actionButton("load_models_btn", "Query Models", class = "btn-outline-primary btn-sm"),
                actionButton("stop_bridge_btn", "Stop Bridge", class = "btn-outline-danger btn-sm")
              )
            ),
            uiOutput("env_runtime_ui"),
            tableOutput("agents_table"),
            uiOutput("models_section_ui")
          ),
          card(
            card_header("Persistent CLI Sessions (acp_session_*)"),
            layout_columns(
              col_widths = c(6, 6),
              textInput("sess_name", "Session Name (optional)", value = "demo"),
              textInput("sess_cwd", "Session Directory (cwd)", value = getwd())
            ),
            div(
              class = "d-flex flex-wrap gap-1 mb-2",
              actionButton("sess_list_btn", "List", class = "btn-outline-secondary btn-sm"),
              actionButton("sess_ensure_btn", "Ensure / Resume", class = "btn-primary btn-sm"),
              actionButton("sess_status_btn", "Status", class = "btn-outline-info btn-sm"),
              actionButton("sess_cancel_btn", "Cancel", class = "btn-outline-warning btn-sm"),
              actionButton("sess_close_btn", "Close", class = "btn-outline-danger btn-sm")
            ),
            verbatimTextOutput("sess_output")
          )
        )
      )
    )
  )
)

server <- function(input, output, session) {
  # Per-Shiny-session isolated profile dir (created lazily when user picks isolated mode)
  session_profile_dir <- reactiveVal(NULL)
  get_profile <- function() {
    if (!identical(input$auth_mode, "isolated")) {
      return(NULL)
    }
    dir <- session_profile_dir()
    if (is.null(dir) || !dir.exists(dir)) {
      dir <- acp_profile_dir()
      session_profile_dir(dir)
    }
    dir
  }

  get_effective_cwd <- function() {
    if (identical(input$permissions, "deny-all")) {
      return(NULL)
    }
    wd <- trimws(input$cwd %||% "")
    if (!nzchar(wd) || !dir.exists(wd)) {
      return(NA_character_)
    }
    wd
  }

  active_agent <- reactiveVal(NULL)
  active_permissions <- reactiveVal("deny-all")
  active_cwd <- reactiveVal(NULL)
  active_client <- reactiveVal(NULL)
  auth_state <- reactiveVal(list(authenticated = NA, detail = "Not checked yet"))
  pending_auth <- reactiveVal(NULL)
  poll_timer <- reactiveTimer(2000)

  env_refresh_tick <- reactiveVal(0L)
  models_result <- reactiveVal(NULL)
  struct_result <- reactiveVal(NULL)
  events_df <- reactiveVal(NULL)
  sess_log <- reactiveVal("Use the controls above to list, ensure, check status, cancel, or close persistent acpx CLI sessions.")

  make_client <- function(agent,
                          profile,
                          permissions = "deny-all",
                          cwd = NULL,
                          resume = NULL,
                          show_activity = FALSE) {
    effective_cwd <- if (identical(permissions, "deny-all")) NULL else cwd
    resume_val <- if (!is.null(resume) && nzchar(trimws(resume))) trimws(resume) else NULL
    chat_acp(
      agent = agent,
      profile = profile,
      cwd = effective_cwd,
      permissions = permissions,
      resume = resume_val,
      show_activity = isTRUE(show_activity),
      system_prompt = "You are a helpful R and Shiny assistant."
    )
  }

  # Initialize chat_server ONCE with the initial provider so listeners never stack
  init_agent <- isolate(input$agent)
  init_client <- make_client(init_agent, profile = NULL, permissions = "deny-all")
  active_agent(init_agent)
  active_permissions("deny-all")
  active_cwd(NULL)
  active_client(init_client)
  chat_srv <- chat_server("chat", init_client, history = FALSE, session = session)

  refresh_auth_status <- function(agent, profile) {
    st <- tryCatch(
      acp_auth_status(agent, profile = profile, timeout = 8),
      error = function(e) list(authenticated = FALSE, agent = agent, detail = conditionMessage(e))
    )
    auth_state(st)
    st
  }

  observeEvent(list(input$agent, input$auth_mode), {
    refresh_auth_status(input$agent, get_profile())
  })

  output$auth_status_ui <- renderUI({
    st <- auth_state()
    if (isTRUE(st$authenticated)) {
      div(class = "alert alert-success py-2 px-2 small mb-1", paste("Authenticated:", st$detail))
    } else if (identical(st$authenticated, FALSE)) {
      div(
        class = "alert alert-warning py-2 px-2 small mb-1",
        tags$strong("Not authenticated. "),
        st$detail
      )
    } else {
      div(class = "alert alert-secondary py-2 px-2 small mb-1", st$detail)
    }
  })

  output$permission_help_ui <- renderUI({
    perm <- input$permissions
    if (identical(perm, "deny-all")) {
      div(
        class = "alert alert-light border py-2 px-2 small mb-2",
        tags$strong("Plain chat (default): "),
        "Runs in an empty temporary folder (", tags$code("cwd = NULL"), ") with ",
        tags$code("fs = FALSE"), ", ", tags$code("terminal = FALSE"), ", and ",
        tags$code("permissions = \"deny-all\""), ". All ACP tool requests are denied."
      )
    } else if (identical(perm, "approve-reads")) {
      div(
        class = "alert alert-info py-2 px-2 small mb-2",
        tags$strong("Project reader: "),
        "Enables filesystem reads (", tags$code("fs = TRUE"), ") inside ", tags$code("cwd"),
        " and auto-approves read/search tools. Terminal stays off (", tags$code("terminal = FALSE"),
        ") and file edits/commands are denied."
      )
    } else {
      div(
        class = "alert alert-warning py-2 px-2 small mb-2",
        tags$strong("Unsandboxed / Full agent: "),
        "Enables both ", tags$code("fs = TRUE"), " and ", tags$code("terminal = TRUE"),
        " with ", tags$code("permissions = \"approve-all\""), " inside ", tags$code("cwd"),
        ". The agent can read/edit files and run shell commands without prompting. ",
        "Note: ACP permission modes are protocol policies, not an OS sandbox."
      )
    }
  })

  output$session_info_ui <- renderUI({
    env_refresh_tick()
    ag <- active_agent()
    cl <- active_client()
    perm <- active_permissions()
    wd <- active_cwd()
    conv_id <- attr(cl, "acpr_conversation_id") %||% "none"
    short_id <- substr(conv_id, 1, 8)
    br <- acp_bridge_status()
    scope_label <- if (identical(input$auth_mode, "isolated")) "Isolated user profile" else "Local CLI profile"
    div(
      class = "small text-muted",
      tags$div(tags$strong("Active provider: "), tags$code(ag)),
      tags$div(tags$strong("ACP session: "), tags$code(short_id)),
      tags$div(tags$strong("Permissions: "), tags$code(perm)),
      tags$div(tags$strong("Workspace: "), tags$code(wd %||% "(empty temp dir)")),
      tags$div(tags$strong("Scope: "), scope_label),
      tags$div(
        tags$strong("Bridge: "),
        if (isTRUE(br$running)) tags$code(paste0("port ", br$port, " (", br$conversations, " active)")) else tags$code("stopped")
      )
    )
  })

  # ---- Web-portal auth (AcpAuthSession R6) ----
  start_portal_login <- function(agent, profile) {
    old <- pending_auth()
    if (!is.null(old)) {
      old$cancel()
      pending_auth(NULL)
    }

    auth <- tryCatch(
      acp_auth_start(agent, profile = profile, timeout = 12),
      error = function(e) {
        showNotification(conditionMessage(e), type = "error", duration = 8)
        NULL
      }
    )
    if (is.null(auth)) return()
    pending_auth(auth)

    body_ui <- if (identical(auth$flow, "device_code")) {
      tagList(
        p("1. Open the official sign-in portal in a new tab:"),
        tags$a(
          href = auth$url,
          target = "_blank",
          rel = "noopener noreferrer",
          class = "btn btn-primary btn-sm mb-3",
          paste("Open", auth$agent, "Sign-In Portal")
        ),
        p("2. Enter this one-time code when prompted:"),
        tags$pre(
          style = "font-size: 1.4rem; font-weight: bold; text-align: center; letter-spacing: 0.15em;",
          auth$user_code
        ),
        p(class = "text-muted small", "This dialog will detect completion automatically via AcpAuthSession$poll().")
      )
    } else {
      tagList(
        p("1. Open the official Google / Antigravity sign-in portal in a new tab:"),
        tags$a(
          href = auth$url,
          target = "_blank",
          rel = "noopener noreferrer",
          class = "btn btn-primary btn-sm mb-3",
          "Open Antigravity Google Sign-In Portal"
        ),
        p("2. Paste the authorization code (or full landing URL) below:"),
        textInput("oauth_code_input", NULL, placeholder = "Paste code or https://antigravity.google/oauth-callback?..."),
        actionButton("submit_oauth_btn", "Complete Sign-In", class = "btn-success btn-sm")
      )
    }

    showModal(modalDialog(
      title = paste("Sign in to", auth$agent),
      body_ui,
      footer = actionButton("cancel_auth_btn", "Cancel", class = "btn-outline-secondary btn-sm"),
      easyClose = FALSE
    ))
  }

  switch_to_provider <- function(agent, profile) {
    perm <- input$permissions
    wd <- get_effective_cwd()
    if (identical(wd, NA_character_)) {
      showNotification(
        paste("Working directory does not exist:", trimws(input$cwd %||% "")),
        type = "error",
        duration = 6
      )
      return(invisible(FALSE))
    }

    old <- active_client()
    new_client <- tryCatch(
      make_client(
        agent = agent,
        profile = profile,
        permissions = perm,
        cwd = wd,
        resume = input$resume_id,
        show_activity = isTRUE(input$show_activity)
      ),
      error = function(e) {
        showNotification(conditionMessage(e), type = "error", duration = 8)
        NULL
      }
    )
    if (is.null(new_client)) return(invisible(FALSE))

    chat_srv$set_client(new_client, sync = FALSE)
    chat_clear("chat", session = session)
    if (!is.null(old)) {
      acp_chat_close(old)
    }
    active_agent(agent)
    active_permissions(perm)
    active_cwd(wd)
    active_client(new_client)
    env_refresh_tick(env_refresh_tick() + 1L)
    showNotification(
      paste0("Connected to ", agent, " (", perm, ")"),
      type = "message",
      duration = 3
    )
    invisible(TRUE)
  }

  observeEvent(input$connect_btn, {
    agent <- input$agent
    profile <- get_profile()
    st <- refresh_auth_status(agent, profile)
    if (identical(st$authenticated, FALSE) && agent %in% c("codex", "antigravity")) {
      start_portal_login(agent, profile)
    } else {
      switch_to_provider(agent, profile)
    }
  })

  observeEvent(input$login_btn, {
    start_portal_login(input$agent, get_profile())
  })

  observeEvent(input$cancel_auth_btn, {
    auth <- pending_auth()
    if (!is.null(auth)) {
      auth$cancel()
      pending_auth(NULL)
    }
    removeModal()
  })

  observeEvent(input$submit_oauth_btn, {
    auth <- pending_auth()
    req(auth, nzchar(trimws(input$oauth_code_input)))
    res <- auth$submit(input$oauth_code_input)
    if (identical(res$status, "authenticated")) {
      pending_auth(NULL)
      removeModal()
      refresh_auth_status(auth$agent, auth$profile)
      switch_to_provider(auth$agent, auth$profile)
    } else {
      showNotification(res$message, type = "error", duration = 8)
    }
  })

  observe({
    poll_timer()
    auth <- isolate(pending_auth())
    if (is.null(auth) || !identical(auth$flow, "device_code")) {
      return()
    }
    res <- auth$poll()
    if (identical(res$status, "authenticated")) {
      pending_auth(NULL)
      removeModal()
      refresh_auth_status(auth$agent, auth$profile)
      switch_to_provider(auth$agent, auth$profile)
    } else if (identical(res$status, "failed")) {
      pending_auth(NULL)
      removeModal()
      showNotification(paste("Sign-in failed:", res$message), type = "error", duration = 8)
    }
  })

  # ---- Tab 2: Structured Output (acp_structured) ----
  observeEvent(input$struct_preset, {
    preset <- schema_presets[[input$struct_preset]]
    if (!is.null(preset)) {
      updateTextAreaInput(session, "struct_prompt", value = preset$prompt)
    }
  }, ignoreInit = TRUE)

  output$struct_schema_code <- renderText({
    schema_presets[[input$struct_preset]]$code
  })

  observeEvent(input$run_struct_btn, {
    wd <- get_effective_cwd()
    if (identical(wd, NA_character_)) {
      showNotification("Working directory does not exist.", type = "error")
      return()
    }
    preset <- schema_presets[[input$struct_preset]]
    withProgress(message = paste("Running acp_structured() via", input$agent, "..."), value = 0.3, {
      res <- tryCatch(
        list(
          ok = TRUE,
          value = acp_structured(
            prompt = input$struct_prompt,
            type = preset$type(),
            agent = input$agent,
            cwd = wd,
            permissions = input$permissions,
            profile = get_profile(),
            max_retries = as.integer(input$struct_retries %||% 1L),
            timeout = 60
          )
        ),
        error = function(e) list(ok = FALSE, error = conditionMessage(e))
      )
      setProgress(1)
      struct_result(res)
    })
  })

  output$struct_status_ui <- renderUI({
    res <- struct_result()
    if (is.null(res)) {
      return(div(class = "text-muted small", "Click 'Run acp_structured()' to extract schema-validated JSON using your active subscription."))
    }
    if (isTRUE(res$ok)) {
      div(class = "alert alert-success py-1 px-2 small mb-2", "Schema validation passed.")
    } else {
      div(class = "alert alert-danger py-1 px-2 small mb-2", res$error)
    }
  })

  output$struct_result_out <- renderText({
    res <- struct_result()
    if (is.null(res) || !isTRUE(res$ok)) return("")
    jsonlite::toJSON(res$value, auto_unbox = TRUE, pretty = TRUE)
  })

  # ---- Tab 3: Events Explorer (acp_events) ----
  observeEvent(input$run_events_btn, {
    req(nzchar(trimws(input$events_prompt)))
    wd <- get_effective_cwd()
    if (identical(wd, NA_character_)) {
      showNotification("Working directory does not exist.", type = "error")
      return()
    }
    withProgress(message = paste("Running acp_events() via", input$agent, "..."), value = 0.3, {
      res <- tryCatch(
        acp_events(
          input$events_prompt,
          agent = input$agent,
          cwd = wd,
          permissions = input$permissions,
          profile = get_profile(),
          timeout = 60
        ),
        error = function(e) {
          showNotification(conditionMessage(e), type = "error", duration = 8)
          NULL
        }
      )
      setProgress(1)
      events_df(res)
    })
  })

  output$events_summary_ui <- renderUI({
    df <- events_df()
    if (is.null(df)) {
      return(div(class = "text-muted small mt-2", "Run a prompt to inspect the tidy ACP event table (thought chunks, message chunks, tool calls, stop reason)."))
    }
    msg_n <- sum(df$type == "message_chunk")
    thought_n <- sum(df$type == "thought_chunk")
    tool_n <- sum(df$type %in% c("tool_call", "tool_call_update"))
    div(
      class = "alert alert-light border py-1 px-2 small mt-2 mb-2",
      sprintf("Total events: %d | message_chunk: %d | thought_chunk: %d | tool_call: %d", nrow(df), msg_n, thought_n, tool_n)
    )
  })

  output$events_table <- renderTable({
    df <- events_df()
    if (is.null(df)) return(NULL)
    df
  }, striped = TRUE, bordered = TRUE, spacing = "xs", width = "100%")

  # ---- Tab 4: Environment & Persistent Sessions ----
  observeEvent(input$refresh_env_btn, {
    env_refresh_tick(env_refresh_tick() + 1L)
  })

  observeEvent(input$stop_bridge_btn, {
    stopped <- acp_bridge_stop()
    env_refresh_tick(env_refresh_tick() + 1L)
    showNotification(if (isTRUE(stopped)) "Local acpr bridge stopped." else "Bridge was already stopped.", type = "message")
  })

  observeEvent(input$load_models_btn, {
    withProgress(message = paste("Querying advertised models for", input$agent, "..."), value = 0.4, {
      res <- tryCatch(
        list(ok = TRUE, data = models_acp(input$agent, profile = get_profile())),
        error = function(e) list(ok = FALSE, error = conditionMessage(e))
      )
      setProgress(1)
      models_result(res)
    })
  })

  output$env_runtime_ui <- renderUI({
    env_refresh_tick()
    avail <- acp_available()
    ver <- tryCatch(acp_version(), error = function(e) "not installed")
    br <- acp_bridge_status()
    div(
      class = "small mb-2",
      tags$div(tags$strong("acp_available(): "), tags$code(as.character(avail))),
      tags$div(tags$strong("acp_version(): "), tags$code(ver), " (supported: ", tags$code(acp_supported_version()), ")"),
      tags$div(
        tags$strong("Bridge: "),
        if (isTRUE(br$running)) tags$code(paste0(br$url, " (PID ", br$pid, ", ", br$conversations, " conv)")) else tags$code("stopped")
      )
    )
  })

  output$agents_table <- renderTable({
    env_refresh_tick()
    acp_agents()
  }, striped = TRUE, bordered = TRUE, spacing = "xs", width = "100%")

  output$models_section_ui <- renderUI({
    res <- models_result()
    if (is.null(res)) return(NULL)
    if (!isTRUE(res$ok)) {
      return(div(class = "alert alert-warning py-1 px-2 small mt-2", res$error))
    }
    if (nrow(res$data) == 0L) {
      return(div(class = "text-muted small mt-2", "No models advertised by this adapter."))
    }
    tagList(
      hr(),
      tags$div(class = "small fw-semibold mb-1", paste("Advertised models for", input$agent, ":")),
      tags$pre(class = "small", paste(sprintf("%s (%s)", res$data$id, res$data$name), collapse = "\n"))
    )
  })

  run_sess_action <- function(label, expr) {
    wd <- trimws(input$sess_cwd %||% "")
    if (!nzchar(wd) || !dir.exists(wd)) {
      sess_log(paste("Error: directory does not exist:", wd))
      return()
    }
    res <- tryCatch(
      jsonlite::toJSON(expr, auto_unbox = TRUE, pretty = TRUE),
      error = function(e) paste0("Error: ", conditionMessage(e))
    )
    sess_log(paste0("# ", label, "\n", res))
  }

  sess_name_val <- function() {
    nm <- trimws(input$sess_name %||% "")
    if (nzchar(nm)) nm else NULL
  }

  observeEvent(input$sess_list_btn, {
    run_sess_action("acp_sessions()", acp_sessions(input$agent, cwd = input$sess_cwd))
  })
  observeEvent(input$sess_ensure_btn, {
    run_sess_action("acp_session_ensure()", acp_session_ensure(input$agent, name = sess_name_val(), cwd = input$sess_cwd))
  })
  observeEvent(input$sess_status_btn, {
    run_sess_action("acp_session_status()", acp_session_status(input$agent, name = sess_name_val(), cwd = input$sess_cwd))
  })
  observeEvent(input$sess_cancel_btn, {
    run_sess_action("acp_session_cancel()", acp_session_cancel(input$agent, name = sess_name_val(), cwd = input$sess_cwd))
  })
  observeEvent(input$sess_close_btn, {
    run_sess_action("acp_session_close()", acp_session_close(input$agent, name = sess_name_val(), cwd = input$sess_cwd))
  })

  output$sess_output <- renderText({
    sess_log()
  })

  # ---- Cleanup on Shiny session end ----
  session$onSessionEnded(function() {
    auth <- isolate(pending_auth())
    if (!is.null(auth)) {
      try(auth$cancel(), silent = TRUE)
    }
    cl <- isolate(active_client())
    if (!is.null(cl)) {
      try(acp_chat_close(cl), silent = TRUE)
    }
    prof <- isolate(session_profile_dir())
    if (!is.null(prof) && dir.exists(prof)) {
      try(unlink(prof, recursive = TRUE), silent = TRUE)
    }
  })
}

shinyApp(ui, server)
