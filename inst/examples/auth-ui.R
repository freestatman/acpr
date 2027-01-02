# Shared, personal/local example authentication UI; the vendor CLI owns login.
example_auth_ui <- function(id) {
  ns <- shiny::NS(id)
  shiny::tagList(
    shiny::uiOutput(ns("status")),
    shiny::actionButton(ns("sign_in"), "Sign in via browser", class = "btn-outline-primary btn-sm"),
    shiny::actionButton(ns("refresh"), "Check login", class = "btn-outline-secondary btn-sm")
  )
}

example_auth_server <- function(id, agent, on_ready,
                                status_fn = acpr::acp_auth_status,
                                start_fn = acpr::acp_auth_start,
                                poll_fn = acpr::acp_auth_poll,
                                submit_fn = acpr::acp_auth_submit,
                                cancel_fn = acpr::acp_auth_cancel) {
  shiny::moduleServer(id, function(input, output, session) {
    state <- shiny::reactiveVal(NULL)
    pending <- shiny::reactiveVal(NULL)
    supported <- function(a) a %in% c("codex", "antigravity", "agy")
    refresh_status <- function(a = agent()) {
      st <- tryCatch(status_fn(a), error = function(e) list(authenticated = FALSE))
      state(st)
      st
    }
    request_connect <- function() {
      a <- agent()
      st <- refresh_status(a)
      if (identical(st$authenticated, FALSE)) return(invisible(FALSE))
      on_ready(a)
      invisible(TRUE)
    }
    stop_pending <- function() {
      auth <- shiny::isolate(pending())
      if (!is.null(auth)) {
        try(cancel_fn(auth), silent = TRUE)
        pending(NULL)
      }
    }
    output$status <- shiny::renderUI({
      st <- state()
      a <- agent()
      if (!supported(a)) {
        return(shiny::div(class = "small text-muted",
          "Browser sign-in is not implemented for this provider. Sign in using its own CLI, then connect."))
      }
      if (is.null(st)) return(shiny::div(class = "small text-muted", "Check local CLI login."))
      if (isTRUE(st$authenticated)) return(shiny::div(class = "text-success small", "CLI signed in."))
      shiny::div(class = "text-warning small", "CLI not signed in or unavailable. Sign in via browser, or check the CLI installation.")
    })
    shiny::observeEvent(agent(), {
      if (!is.null(pending())) {
        stop_pending()
        shiny::removeModal(session = session)
      }
      refresh_status()
    }, ignoreInit = TRUE)
    shiny::observeEvent(input$refresh, refresh_status())
    shiny::observeEvent(input$sign_in, {
      a <- agent()
      if (!supported(a)) {
        shiny::showNotification("Use the provider's own CLI to sign in, then connect.", type = "warning")
        return()
      }
      stop_pending()
      auth <- tryCatch(start_fn(a), error = function(e) NULL)
      if (is.null(auth)) {
        shiny::showNotification("Could not start browser sign-in. Check the provider CLI and try again, or sign in from a terminal.", type = "error")
        return()
      }
      pending(auth)
      ns <- session$ns
      shiny::showModal(shiny::modalDialog(
        title = paste("Sign in to", a),
        shiny::p("Open the official provider page in your browser. Use only your own account."),
        shiny::tags$a(href = auth$url, target = "_blank", rel = "noopener noreferrer",
                      class = "btn btn-primary", "Open sign-in page"),
        if (!is.null(auth$user_code)) shiny::tagList(
          shiny::p("Enter this one-time device code on the provider page:"),
          shiny::tags$pre(auth$user_code)
        ),
        if (isTRUE(auth$needs_code_paste)) shiny::tagList(
          shiny::p("Paste the authorization code returned by the provider:"),
          shiny::passwordInput(ns("oauth_code"), "Authorization code"),
          shiny::actionButton(ns("submit_code"), "Complete sign-in")
        ),
        shiny::p(class = "text-muted small", "Waiting for provider confirmation. This is a local CLI login."),
        footer = shiny::actionButton(ns("cancel_login"), "Cancel"),
        easyClose = FALSE
      ), session = session)
    })
    finish <- function(result) {
      if (identical(result$status, "pending")) return(invisible())
      stop_pending()
      shiny::removeModal(session = session)
      if (identical(result$status, "authenticated")) {
        if (!request_connect()) {
          shiny::showNotification("Login finished, but CLI status could not be verified. Check login and reconnect.", type = "warning")
        }
      } else {
        refresh_status()
        shiny::showNotification("Sign-in did not complete. Try again or use the provider CLI.", type = "warning")
      }
    }
    shiny::observeEvent(input$submit_code, {
      auth <- pending()
      if (is.null(auth) || !isTRUE(auth$needs_code_paste) ||
          is.null(input$oauth_code) || !nzchar(trimws(input$oauth_code))) return()
      code <- input$oauth_code
      shiny::updateTextInput(session, "oauth_code", value = "")
      result <- tryCatch(submit_fn(auth, code, timeout = 0.2),
                        error = function(e) list(status = "failed"))
      finish(result)
    })
    shiny::observe({
      auth <- pending()
      if (is.null(auth)) return()
      shiny::invalidateLater(500, session)
      result <- tryCatch(poll_fn(auth), error = function(e) list(status = "failed"))
      finish(result)
    })
    shiny::observeEvent(input$cancel_login, {
      stop_pending()
      shiny::removeModal(session = session)
      refresh_status()
    })
    session$onSessionEnded(stop_pending)
    list(request_connect = request_connect, refresh = refresh_status)
  })
}
