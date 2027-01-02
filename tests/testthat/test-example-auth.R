test_that("authentication helpers are public in the R package", {
  exports <- getNamespaceInfo(asNamespace("acpr"), "exports")
  for (fn in c("acp_auth_status", "acp_auth_start", "acp_auth_poll",
               "acp_auth_submit", "acp_auth_cancel")) {
    expect_true(exists(fn, exports, inherits = FALSE), info = fn)
  }
})

test_that("example blocks unauthenticated connect, then reconnects on device login", {
  skip_if_not_installed("shiny")
  helper <- system.file("examples/auth-ui.R", package = "acpr")
  expect_true(nzchar(helper))
  if (!nzchar(helper)) return(invisible())
  env <- new.env(parent = globalenv())
  sys.source(helper, envir = env)
  login <- new.env()
  login$signed_in <- FALSE
  connected <- character()
  cancelled <- 0L
  started <- 0L
  status <- function(agent) list(authenticated = login$signed_in)
  start <- function(agent) {
    started <<- started + 1L
    list(agent = agent, flow = "device_code",
         url = "https://auth.openai.com/codex/device", user_code = "TEST-1234",
         needs_code_paste = FALSE)
  }
  poll <- function(auth) {
    list(status = if (login$signed_in) "authenticated" else "pending")
  }
  cancel <- function(auth) { cancelled <<- cancelled + 1L; TRUE }
  shiny::testServer(env$example_auth_server, args = list(
    agent = function() "codex", on_ready = function(agent) connected <<- c(connected, agent),
    status_fn = status, start_fn = start, poll_fn = poll, cancel_fn = cancel
  ), {
    request_connect()
    expect_length(connected, 0L)
    expect_false(state()$authenticated)
    session$setInputs(sign_in = 1)
    expect_equal(started, 1L)
    expect_false(is.null(pending()))
    session$setInputs(cancel_login = 1)
    expect_equal(cancelled, 1L)
    expect_null(pending())
    session$setInputs(sign_in = 2)
    login$signed_in <- TRUE
    session$elapse(1000)
    session$flushReact()
    expect_identical(connected, "codex")
    expect_null(pending())
  })
})

test_that("unsupported status permits CLI fallback without starting vendor login", {
  skip_if_not_installed("shiny")
  helper <- system.file("examples/auth-ui.R", package = "acpr")
  expect_true(nzchar(helper))
  if (!nzchar(helper)) return(invisible())
  env <- new.env(parent = globalenv())
  sys.source(helper, envir = env)
  connected <- character()
  shiny::testServer(env$example_auth_server, args = list(
    agent = function() "claude", on_ready = function(agent) connected <<- c(connected, agent),
    status_fn = function(agent) list(authenticated = NA),
    start_fn = function(...) stop("unexpected login")
  ), {
    request_connect()
    expect_identical(connected, "claude")
    expect_true(is.na(state()$authenticated))
  })
})

test_that("both packaged Shiny examples start disconnected for a logged-out Codex", {
  skip_if_not_installed("shiny")
  skip_if_not_installed("shinychat")
  skip_if_not_installed("bslib")
  withr::local_envvar(ACPR_AGENT = "codex")
  testthat::local_mocked_bindings(acp_auth_status = function(agent, ...) {
    list(agent = agent, authenticated = FALSE)
  })
  # Exercise each actual server rather than only the shared auth module.
  for (name in c("chat", "playground")) {
    env <- new.env(parent = globalenv())
    app <- source(system.file(paste0("examples/", name, "/app.R"), package = "acpr"),
                  local = env)$value
    shiny::testServer(app$serverFuncSource(), {
      if (name == "chat") expect_null(client) else expect_null(conn())
    })
  }
})

test_that("OAuth code completion reconnects only after verified CLI status", {
  skip_if_not_installed("shiny")
  helper <- system.file("examples/auth-ui.R", package = "acpr")
  env <- new.env(parent = globalenv())
  sys.source(helper, envir = env)
  login <- new.env()
  login$signed_in <- FALSE
  login$connected <- character()
  login$code <- NULL
  shiny::testServer(env$example_auth_server, args = list(
    agent = function() "antigravity",
    on_ready = function(agent) login$connected <- c(login$connected, agent),
    status_fn = function(agent) list(authenticated = login$signed_in),
    start_fn = function(agent) list(agent = agent, flow = "oauth_code",
      url = "https://accounts.google.com/o/oauth2/auth", needs_code_paste = TRUE),
    poll_fn = function(auth) list(status = "pending"),
    submit_fn = function(auth, code, timeout) {
      login$code <- code
      login$signed_in <- TRUE
      list(status = "authenticated")
    },
    cancel_fn = function(auth) TRUE
  ), {
    request_connect()
    expect_length(login$connected, 0L)
    session$setInputs(sign_in = 1)
    session$setInputs(oauth_code = "TEST-ONLY", submit_code = 1)
    expect_identical(login$code, "TEST-ONLY")
    expect_identical(login$connected, "antigravity")
    expect_null(pending())
  })
})
