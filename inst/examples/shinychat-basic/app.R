library(shiny)
library(bslib)
library(shinychat)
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

pick_default_agent <- function() {
  reg <- acp_agents()
  preferred <- c("codex", "antigravity", "claude", "copilot", "opencode", "pi", "qwen", "gemini")
  for (ag in preferred) {
    idx <- which(reg$name == ag)
    if (length(idx) == 1L && isTRUE(reg$installed[[idx]])) {
      return(ag)
    }
  }
  "codex"
}

ui <- page_fillable(
  title = "acpr + ellmer + shinychat",
  layout_sidebar(
    sidebar = sidebar(
      width = 320,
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
      div(
        class = "d-grid gap-2 mt-2",
        actionButton("connect_btn", "Connect / Switch Provider", class = "btn-primary btn-sm"),
        actionButton("login_btn", "Sign in via Web Portal", class = "btn-outline-secondary btn-sm")
      ),
      hr(),
      uiOutput("session_info_ui"),
      helpText(
        "Runs in plain-chat mode (empty temp folder, deny-all) by default. ",
        "Each chat stays pinned to one ACP provider and session until you explicitly switch."
      )
    ),
    chat_ui("chat", placeholder = "Ask anything...")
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

  active_agent <- reactiveVal(NULL)
  active_client <- reactiveVal(NULL)
  auth_state <- reactiveVal(list(authenticated = NA, detail = "Not checked yet"))
  pending_auth <- reactiveVal(NULL)
  poll_timer <- reactiveTimer(2000)

  make_client <- function(agent, profile) {
    chat_acp(
      agent = agent,
      profile = profile,
      system_prompt = "You are a helpful R and Shiny assistant."
    )
  }

  # Initialize chat_server ONCE with the initial provider so listeners never stack
  init_agent <- isolate(input$agent)
  init_client <- make_client(init_agent, profile = NULL)
  active_agent(init_agent)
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

  # Check auth status on startup and whenever agent/mode selection changes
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

  output$session_info_ui <- renderUI({
    ag <- active_agent()
    cl <- active_client()
    conv_id <- attr(cl, "acpr_conversation_id") %||% "none"
    short_id <- substr(conv_id, 1, 8)
    scope_label <- if (identical(input$auth_mode, "isolated")) "Isolated user profile" else "Local CLI profile"
    div(
      class = "small text-muted",
      tags$div(tags$strong("Active provider: "), tags$code(ag)),
      tags$div(tags$strong("ACP session: "), tags$code(short_id)),
      tags$div(tags$strong("Scope: "), scope_label)
    )
  })

  start_portal_login <- function(agent, profile) {
    old <- pending_auth()
    if (!is.null(old)) {
      acp_auth_cancel(old)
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
        p(class = "text-muted small", "This dialog will detect completion automatically.")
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
    old <- active_client()
    new_client <- make_client(agent, profile = profile)
    chat_srv$set_client(new_client, sync = FALSE)
    chat_clear("chat", session = session)
    if (!is.null(old)) {
      acp_chat_close(old)
    }
    active_agent(agent)
    active_client(new_client)
    showNotification(paste("Connected to", agent), type = "message", duration = 3)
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
      acp_auth_cancel(auth)
      pending_auth(NULL)
    }
    removeModal()
  })

  observeEvent(input$submit_oauth_btn, {
    auth <- pending_auth()
    req(auth, nzchar(trimws(input$oauth_code_input)))
    res <- acp_auth_submit(auth, input$oauth_code_input)
    if (identical(res$status, "authenticated")) {
      pending_auth(NULL)
      removeModal()
      refresh_auth_status(auth$agent, auth$profile)
      switch_to_provider(auth$agent, auth$profile)
    } else {
      showNotification(res$message, type = "error", duration = 8)
    }
  })

  # Auto-poll device-code flows (Codex) while modal is open
  observe({
    poll_timer()
    auth <- isolate(pending_auth())
    if (is.null(auth) || !identical(auth$flow, "device_code")) {
      return()
    }
    res <- acp_auth_poll(auth)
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

  session$onSessionEnded(function() {
    auth <- isolate(pending_auth())
    if (!is.null(auth)) {
      try(acp_auth_cancel(auth), silent = TRUE)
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
