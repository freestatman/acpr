await_chat_result <- function(promise, timeout = 10) {
  settled <- FALSE
  result <- NULL
  settle <- function(value) {
    result <<- value
    settled <<- TRUE
  }
  promises::then(promise, settle, settle)
  deadline <- Sys.time() + timeout
  while (!settled && Sys.time() < deadline) later::run_now(0.1)
  if (!settled) stop("Timed out waiting for the chat promise to settle.")
  if (inherits(result, "error")) stop(result)
  result
}

test_that("awaiting a chat promise requires settlement", {
  pending <- promises::promise(function(resolve, reject) NULL)
  expect_error(await_chat_result(pending, timeout = 0), "Timed out waiting")
  expect_null(await_chat_result(promises::promise_resolve(NULL), timeout = 1))
})

read_adapter_events <- function(path) {
  lapply(readLines(path), jsonlite::fromJSON)
}

test_that("chat_acp validates arguments", {
  expect_error(chat_acp("claude", extra = 1), class = "rlib_error_dots_nonempty")
  expect_error(chat_acp(params = ellmer::params(temperature = 0.5)),
               "params", class = "acpr_error_unsupported")
  expect_error(chat_acp(params = ellmer::params(reasoning_effort = "")),
               "reasoning_effort", class = "acpr_error_usage")
  expect_error(chat_acp("claude", permissions = "yolo"), class = "rlang_error")
  expect_error(chat_acp(NA_character_), class = "acpr_error_usage")
  expect_error(chat_acp(" \t "), class = "acpr_error_usage")
  expect_error(chat_acp("claude", timeout = Inf), class = "acpr_error_usage")
  expect_error(chat_acp("claude", cwd = "/nonexistent-acpr-dir-xyz"), class = "acpr_error_usage")
})

test_that("chat and discovery reject profiles without a credential-directory mapping", {
  profile <- file.path(withr::local_tempdir(), "profile")
  local_mocked_bindings(
    acp_bridge_start = function() stop("Unexpected bridge launch"),
    acp_bridge_request = function(...) stop("Unexpected bridge request")
  )
  for (agent in list("gemini", "qwen", "pi", "copilot", "agy", "codex-acp",
                     I("node adapter.mjs"), I(c("node", "adapter.mjs")), I(list("adapter")))) {
    expect_error(chat_acp(agent, profile = profile), class = "acpr_error_unsupported")
    expect_error(models_acp(agent, profile = profile), class = "acpr_error_unsupported")
  }
  expect_false(dir.exists(profile))
})

test_that("chat and discovery preserve profile identity and explicit one-element argv", {
  requests <- list()
  local_mocked_bindings(
    acp_bridge_start = function() list(url = "http://127.0.0.1:1"),
    acp_which = function(command) if (identical(command, "agy")) "/local/agy" else "",
    acp_bridge_request = function(method, path, body = NULL, query = NULL) {
      requests[[path]] <<- if (is.null(query)) body else query
      list(id = "test-chat", token = "test-token", detachedToken = "test-detached", data = list())
    }
  )
  profile <- withr::local_tempdir()
  chat_acp(c(adapter = " CoDeX "), profile = profile)
  models_acp(c(adapter = " CoDeX "), profile = profile)
  expect_identical(requests[["/v1/conversations"]]$agent, "codex")
  expect_identical(requests[["/v1/conversations"]]$agentEnv, list(CODEX_HOME = normalizePath(profile)))
  expect_identical(requests[["/v1/models"]]$agent, "codex")
  expect_identical(jsonlite::fromJSON(requests[["/v1/models"]]$agentEnv),
                   list(CODEX_HOME = normalizePath(profile)))

  chat_acp("Claude", profile = profile)
  models_acp("Claude", profile = profile)
  expect_identical(requests[["/v1/conversations"]]$agentEnv, list(CLAUDE_CONFIG_DIR = normalizePath(profile)))
  expect_identical(jsonlite::fromJSON(requests[["/v1/models"]]$agentEnv),
                   list(CLAUDE_CONFIG_DIR = normalizePath(profile)))

  chat_acp(" ./LocalAdapter")
  models_acp(" ./LocalAdapter")
  expect_identical(requests[["/v1/conversations"]]$agent, " ./LocalAdapter")
  expect_identical(requests[["/v1/models"]]$agent, " ./LocalAdapter")

  for (name in c("AgY", " agy ", "Antigravity", " antigravity ", " CoDeX ")) {
    chat_acp(name)
    models_acp(name)
    expect_identical(requests[["/v1/conversations"]]$agent, name)
    expect_identical(requests[["/v1/models"]]$agent, name)
    expect_null(requests[["/v1/conversations"]]$agentCommand)
    expect_null(requests[["/v1/models"]]$agentCommand)
  }
  for (name in c("agy", "antigravity")) {
    chat_acp(name)
    models_acp(name)
    expect_identical(requests[["/v1/conversations"]]$agentCommand, list("/local/agy", "acp", "--stdio"))
    expect_identical(jsonlite::fromJSON(requests[["/v1/models"]]$agentCommand), c("/local/agy", "acp", "--stdio"))
  }

  executable <- "C:/Program Files/ACP Agent/agent.exe"
  chat_acp(I(list(executable)))
  models_acp(I(list(executable)))
  expect_identical(requests[["/v1/conversations"]]$agentCommand, list(executable))
  expect_identical(jsonlite::fromJSON(requests[["/v1/models"]]$agentCommand, simplifyVector = FALSE),
                   list(executable))

  argv <- c(executable, "--label", "")
  chat_acp(I(argv))
  models_acp(I(argv))
  expect_identical(requests[["/v1/conversations"]]$agentCommand, as.list(argv))
  expect_identical(jsonlite::fromJSON(requests[["/v1/models"]]$agentCommand), argv)
  expect_error(chat_acp(I(as.list(argv))), class = "acpr_error_usage")
  expect_error(models_acp(I(as.list(argv))), class = "acpr_error_usage")
  expect_error(chat_acp(I(c("", "--label"))), class = "acpr_error_usage")
  expect_error(models_acp(I(c(executable, NA_character_))), class = "acpr_error_usage")
})

test_that("availability and CLI execution preserve executable spelling", {
  invoked <- NULL
  local_mocked_bindings(
    acp_path = function(...) "acpx",
    acp_node_version = function(...) numeric_version("22.13.0"),
    acp_which = function(command) if (identical(command, "LocalAdapter")) "/local/LocalAdapter" else "",
    acpx_run = function(args, ...) {
      invoked <<- args
      list(status = 0L, stdout = "", stderr = "")
    }
  )
  expect_true(acp_available("LocalAdapter"))
  expect_false(acp_available("localadapter"))
  acp_exec_events("check", agent = " CoDeX ")
  expect_identical(invoked[[match("exec", invoked) - 1L]], " CoDeX ")
})

test_that("chat and discovery isolate profile authentication and routing", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  acp_bridge_stop()
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  profile <- normalizePath(withr::local_tempdir())
  events <- file.path(profile, "adapter-events")
  withr::local_envvar(c(
    CODEX_HOME = file.path(profile, "synthetic-host-home"),
    CODEX_PATH = file.path(profile, "synthetic-launcher"),
    CODEX_SQLITE_HOME = file.path(profile, "synthetic-host-state"),
    CODEX_CONFIG = "{}",
    DEFAULT_AUTH_REQUEST = "{}",
    MODEL_PROVIDER = "synthetic-host-provider",
    CODEX_API_KEY = "synthetic-codex-key",
    CODEX_ACCESS_TOKEN = "synthetic-access-token",
    CODEX_REFRESH_TOKEN_URL_OVERRIDE = "https://refresh.invalid",
    CODEX_REVOKE_TOKEN_URL_OVERRIDE = "https://revoke.invalid",
    CODEX_APP_SERVER_LOGIN_CLIENT_ID = "synthetic-client-id",
    OPENAI_API_KEY = "synthetic-openai-key",
    OPENAI_BASE_URL = "https://gateway.invalid",
    ACPX_AUTH_CODEX_HOME = "",
    ACPX_AUTH_CODEX_API_KEY = " \t ",
    ACPX_AUTH_CODEX_REFRESH_TOKEN_URL_OVERRIDE = NA,
    ACPX_AUTH_CODEX_SQLITE_HOME = NA,
    ACPX_AUTH_CODEX_PATH = NA
  ))
  local_mocked_bindings(acp_resolve_bridge_agent = function(agent, ...) {
    profile_args <- c("CODEX_HOME", profile, "CODEX_PATH", "CODEX_SQLITE_HOME",
                      "CODEX_CONFIG", "DEFAULT_AUTH_REQUEST", "MODEL_PROVIDER",
                      "CODEX_API_KEY", "CODEX_ACCESS_TOKEN", "CODEX_REFRESH_TOKEN_URL_OVERRIDE",
                      "CODEX_REVOKE_TOKEN_URL_OVERRIDE", "CODEX_APP_SERVER_LOGIN_CLIENT_ID",
                      "OPENAI_API_KEY", "OPENAI_BASE_URL")
    list(name = agent, argv = as.list(c("node", fixture, "--models", "--resume", events,
                                     "--check-profile-env", profile_args)))
  })
  chat <- chat_acp("codex", profile = profile, resume = "borrowed-session", echo = "none")
  expect_identical(as.character(chat$chat("isolated")), "Echo (resumed, fake-fast): isolated")
  expect_identical(models_acp("codex", profile = profile)$id, c("fake-fast", "fake-large"))
  chat_cwd <- chat$acp_safety_profile$cwd
  expect_true(dir.exists(chat_cwd))
  expect_true(acp_chat_close(chat))
  expect_false(dir.exists(chat_cwd))

  acp_bridge_stop()
  withr::local_envvar(ACPX_AUTH_CODEX_REFRESH_TOKEN_URL_OVERRIDE = "https://grant.invalid")
  chat_dirs <- list.files(tempdir(), pattern = "^acpr-chat-")
  expect_error(chat_acp("codex", profile = profile), class = "acpr_error_unsupported")
  expect_identical(list.files(tempdir(), pattern = "^acpr-chat-"), chat_dirs)
  expect_error(models_acp("codex", profile = profile), class = "acpr_error_unsupported")
  expect_equal(acp_bridge_status()$conversations, 0)

  acp_bridge_stop()
  withr::local_envvar(c(
    ACPX_AUTH_CODEX_REFRESH_TOKEN_URL_OVERRIDE = NA,
    ACPX_AUTH_CODEX_SQLITE_HOME = file.path(profile, "synthetic-protected-state")
  ))
  expect_error(chat_acp("codex", profile = profile, resume = "borrowed-session"), class = "acpr_error_unsupported")
  expect_error(models_acp("codex", profile = profile), class = "acpr_error_unsupported")
  expect_equal(acp_bridge_status()$conversations, 0)

  acp_bridge_stop()
  withr::local_envvar(c(
    ACPX_AUTH_CODEX_SQLITE_HOME = NA,
    ACPX_AUTH_CODEX_PATH = file.path(profile, "synthetic-protected-launcher")
  ))
  expect_error(chat_acp("codex", profile = profile, resume = "borrowed-session"), class = "acpr_error_unsupported")
  expect_error(models_acp("codex", profile = profile), class = "acpr_error_unsupported")
  expect_equal(acp_bridge_status()$conversations, 0)
})

test_that("Claude profiles fail closed before project settings can apply", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  acp_bridge_stop()
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  project <- withr::local_tempdir()
  profile <- withr::local_tempdir()
  startup <- file.path(project, "adapter-starts")
  local_mocked_bindings(acp_resolve_bridge_agent = function(agent, ...) {
    list(name = agent, argv = list("node", fixture, "--models", "--log-startup", startup))
  })
  chat_dirs <- list.files(tempdir(), pattern = "^acpr-chat-")
  expect_error(chat_acp("claude", profile = profile),
               "project and managed settings", class = "acpr_error_unsupported")
  expect_identical(list.files(tempdir(), pattern = "^acpr-chat-"), chat_dirs)
  expect_false(file.exists(startup))
  dir.create(file.path(project, ".claude"))
  jsonlite::write_json(list(apiKeyHelper = "synthetic-helper"),
                      file.path(project, ".claude", "settings.json"), auto_unbox = TRUE)
  expect_error(chat_acp("claude", cwd = project, profile = profile), class = "acpr_error_unsupported")
  expect_false(file.exists(startup))
  expect_error(models_acp("claude", cwd = project, profile = profile), class = "acpr_error_unsupported")
  expect_false(file.exists(startup))
  expect_equal(acp_bridge_status()$conversations, 0)
  chat <- chat_acp("claude", cwd = project, echo = "none")
  expect_identical(as.character(chat$chat("unprofiled")), "Echo (fake-fast): unprofiled")
  expect_true(file.exists(startup))
  chat_starts <- length(readLines(startup))
  expect_identical(models_acp("claude", cwd = project)$id, c("fake-fast", "fake-large"))
  expect_gt(length(readLines(startup)), chat_starts)
})

test_that("acp_warn_if_deployed warns once when Connect env var is set", {
  withr::local_envvar(RSTUDIO_CONNECT_URL = "https://connect.example.com")
  old <- .acpr_state$deployed_warned
  on.exit(.acpr_state$deployed_warned <- old, add = TRUE)
  .acpr_state$deployed_warned <- FALSE

  expect_warning(acp_warn_if_deployed(), "deployed Shiny/server")
  expect_no_warning(acp_warn_if_deployed())
})

test_that("chat_acp returns a real ellmer::Chat driven end-to-end by the Node bridge and fake ACP agent", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"), winslash = "/")
  on.exit(acp_bridge_stop(), add = TRUE)

  acp_bridge_stop()
  expect_false(acp_bridge_status()$running)
  events <- file.path(withr::local_tempdir(), "session-events")

  chat <- chat_acp(
    agent = I(c("node", fixture, "--check-bridge-env", "--log-prompts", events)),
    system_prompt = "Be concise.",
    echo = "none"
  )
  expect_true(inherits(chat, "Chat"))
  expect_output(print(chat), "ACP permissions deny-all")
  callback_turn <- NULL
  unregister <- chat$on_request_end(function(turn, ...) callback_turn <<- turn)
  expect_error(chat$on_request_end(function(other) NULL), "argument.*turn")

  st <- acp_bridge_status()
  expect_true(st$running)
  expect_gte(st$conversations, 1L)

  # Turn 1: non-streaming chat with thinking preserved and single system prompt
  ans1 <- chat$chat("hello bridge")
  expect_match(ans1, "Echo:.*hello bridge")
  expect_identical(as.character(ans1), "Echo: System instructions:\nBe concise.\n\nhello bridge")
  turn1 <- chat$last_turn()
  expect_identical(callback_turn, turn1)
  unregister()
  classes1 <- vapply(attr(turn1, "contents", exact = TRUE), function(x) class(x)[1], character(1))
  expect_true("ellmer::ContentThinking" %in% classes1)
  expect_true("ellmer::ContentText" %in% classes1)

  # Turn 2: prefix match reuses warm ACP session (no system prompt prefix repeated)
  ans2 <- chat$chat("second turn")
  expect_identical(as.character(ans2), "Echo: second turn")

  # Turn 3: SSE streaming
  stream <- chat$stream("stream me")
  expect_s3_class(stream, "coro_generator_instance")
  chunks <- coro::collect(stream)
  expect_true(coro::is_exhausted(stream()))
  expect_true(coro::is_exhausted(stream(close = TRUE)))
  expect_match(paste0(chunks, collapse = ""), "Echo: stream me")

  expect_identical(await_chat_result(chat$chat_async("async reply")), "Echo: async reply")
  stream <- chat$stream_async("async stream")
  expect_s3_class(stream, "coro_generator_instance")
  chunks <- await_chat_result(coro::async_collect(stream))
  expect_true(coro::is_exhausted(stream()))
  expect_true(coro::is_exhausted(stream(close = TRUE)))
  expect_match(paste0(chunks, collapse = ""), "Echo: async stream\\s*$")

  # History divergence (set_turns) forks to a fresh ACP session cleanly
  chat$set_turns(list())
  ans3 <- chat$chat("after reset")
  expect_match(ans3, "Echo:.*after reset")

  clone <- chat$clone()
  expect_identical(as.character(chat$chat("original only")), "Echo: original only")
  clone_reply <- as.character(clone$chat("clone only"))
  expect_match(clone_reply, "User: after reset", fixed = TRUE)
  expect_match(clone_reply, "clone only", fixed = TRUE)
  expect_false(grepl("original only", clone_reply, fixed = TRUE))
  original_reply <- as.character(chat$chat("continue original"))
  expect_identical(original_reply, "Echo: continue original")

  prompts <- Filter(function(record) record$event == "prompt", read_adapter_events(events))
  sessions <- vapply(prompts, function(record) record$sessionId, character(1))
  expect_length(sessions, 9L)
  expect_identical(sessions[1:5], rep(sessions[[1]], 5L))
  expect_identical(sessions[c(6, 7, 9)], rep(sessions[[6]], 3L))
  expect_length(unique(sessions[c(1, 6, 8)]), 3L)

  # Stopping bridge cleans up
  expect_true(acp_bridge_stop())
  expect_false(acp_bridge_status()$running)
})

test_that("ordinary forks use transcript replay and preserve the original session", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  events <- file.path(withr::local_tempdir(), "session-events")
  chat <- chat_acp(I(c("node", fixture, "--models", "--log-prompts", events)), echo = "none")
  chat$chat("original seed")
  clone <- chat$clone()
  expect_match(as.character(clone$chat("clone only")), "User: original seed", fixed = TRUE)
  expect_match(ellmer::parallel_chat_text(chat, list("parallel only"), on_error = "stop"),
               "User: original seed", fixed = TRUE)
  clone$set_model("unknown-model")
  expect_error(clone$chat("rejected fork"), "unknown-model", class = "acpr_error_unsupported")
  expect_identical(as.character(chat$chat("recall")), "original seed")

  prompts <- Filter(function(event) event$event == "prompt", read_adapter_events(events))
  session_for <- function(pattern) {
    matching <- Filter(function(event) grepl(pattern, event$prompt), prompts)
    unique(vapply(matching, function(event) event$sessionId, character(1)))
  }
  original <- session_for("^original seed$")
  clone_sessions <- session_for("clone only$")
  parallel_sessions <- session_for("parallel only$")
  expect_length(original, 1L)
  expect_identical(session_for("^recall$"), original)
  expect_gt(length(clone_sessions), 0L)
  expect_gt(length(parallel_sessions), 0L)
  expect_false(any(original %in% c(clone_sessions, parallel_sessions)))
  expect_length(intersect(clone_sessions, parallel_sessions), 0L)
  expect_length(session_for("rejected fork$"), 0L)
  expect_true(acp_chat_close(chat))
  expect_error(clone$chat("closed"), class = "httr2_http_401")
})

test_that("constructing a chat fixes the option-selected echo mode", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  chat <- withr::with_options(list(ellmer_echo = "output"), chat_acp(I(c("node", fixture))))
  withr::local_options(ellmer_echo = "none")
  expect_output(reply <- withVisible(chat$chat("remember echo")), "Echo: remember echo")
  expect_false(reply$visible)
})

test_that("construction errors release only the failed chat registration", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  agent <- I(c("node", fixture))
  existing <- chat_acp(agent, echo = "none")
  count <- acp_bridge_status()$conversations
  chat_dirs <- list.files(tempdir(), pattern = "^acpr-chat-")
  expect_error(withr::with_options(list(ellmer_echo = "invalid"), chat_acp(agent)), "echo")
  cwd <- withr::local_tempdir()
  expect_error(chat_acp(agent, cwd = cwd, echo = "invalid"), "echo")
  expect_true(dir.exists(cwd))
  expect_identical(list.files(tempdir(), pattern = "^acpr-chat-"), chat_dirs)
  expect_equal(acp_bridge_status()$conversations, count)
  expect_identical(as.character(existing$chat("still open")), "Echo: still open")
})

test_that("both stream generators can be advanced and closed", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  chat <- chat_acp(I(c("node", fixture)), echo = "none")
  sync <- chat$stream("close sync")
  expect_false(coro::is_exhausted(sync()))
  expect_true(coro::is_exhausted(sync(close = TRUE)))
  expect_true(coro::is_exhausted(sync()))

  async <- chat$stream_async("close async")
  expect_identical(await_chat_result(async()), "Considering prompt.")
  expect_true(coro::is_exhausted(async(close = TRUE)))
  expect_true(coro::is_exhausted(async()))
})

test_that("original async overlap warns and both calls complete", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  release <- file.path(withr::local_tempdir(), "complete-turn")
  chat <- chat_acp(I(c("node", fixture, "--complete-turn-on", release)), echo = "none")
  chat$chat("first")

  first <- chat$chat_async("slow divergent turn")
  expect_warning(second <- chat$chat_async("overlap"), "Another async call is running on this chat")
  file.create(release)
  expect_no_warning(ellmer::parallel_chat_text(chat, list("detached"), on_error = "stop"))
  expect_match(await_chat_result(second), "overlap$")
  expect_match(await_chat_result(first), "slow divergent turn$")
  expect_error(await_chat_result(chat$chat_async("fail fork")), class = "acpr_error_agent")
  expect_no_warning(reply <- await_chat_result(chat$chat_async("after settlement")))
  expect_match(reply, "after settlement$")
})

test_that("async stream overlap clears when the stream closes", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  release <- file.path(withr::local_tempdir(), "complete-turn")
  chat <- chat_acp(I(c("node", fixture, "--complete-turn-on", release)), echo = "none")
  untouched <- chat$stream_async("not consumed")
  expect_no_warning(reply <- await_chat_result(chat$chat_async("first")))
  expect_identical(reply, "Echo: first")
  untouched(close = TRUE)

  stream <- chat$stream_async("slow divergent turn")
  expect_identical(await_chat_result(stream()), "Considering prompt.")
  expect_warning(second <- chat$chat_async("overlap"), "Another async call is running on this chat")
  expect_match(await_chat_result(second), "overlap$")
  stream(close = TRUE)
  file.create(release)
  expect_no_warning(reply <- await_chat_result(chat$chat_async("after cancellation")))
  expect_match(reply, "after cancellation$")
})

test_that("printing a chat and its clone shows the active project profile", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  on.exit(acp_bridge_stop(), add = TRUE)
  cwd <- normalizePath(withr::local_tempdir())
  chat <- suppressMessages(chat_acp(cwd = cwd, permissions = "approve-all"))
  for (copy in list(chat, chat$clone())) {
    expect_output(print(copy), paste0("ACP working directory ", cwd), fixed = TRUE)
    expect_output(print(copy), "ACP permissions approve-all", fixed = TRUE)
  }
})

test_that("clearing system instructions uses the current request on a fresh handle", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  for (clear in list(NULL, "")) {
    chat <- chat_acp(I(c("node", fixture)), system_prompt = "First instructions", echo = "none")
    chat$chat("first")
    chat$set_system_prompt(clear)
    reply <- as.character(chat$chat("after clearing"))
    expect_true(startsWith(reply, "Echo: Previous conversation:"))
    expect_match(reply, "after clearing$")
  }
})

test_that("chat and model discovery launch their supported command forms", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- file.path(withr::local_tempdir(), "fake agent.mjs")
  file.copy(testthat::test_path("fixtures", "fake-agent.mjs"), fixture)

  expect_identical(models_acp(I(c("node", fixture, "--models", "--check-bridge-env"))), data.frame(
    id = c("fake-fast", "fake-large"), name = c("Fast", "Large")
  ))
  file.copy(fixture, file.path(dirname(fixture), "adapter.mjs"))
  expect_identical(models_acp(I("node adapter.mjs --models"), cwd = dirname(fixture))$id,
                   c("fake-fast", "fake-large"))

  chat <- chat_acp(I(c("node", fixture, "--models")), echo = "none")
  expect_identical(as.character(chat$chat("argv")), "Echo (fake-fast): argv")
  if (.Platform$OS.type == "windows") {
    raw_chat <- chat_acp(I("node adapter.mjs --models"), cwd = dirname(fixture), echo = "none")
    expect_error(raw_chat$chat("raw scalar"), class = "acpr_error")
  } else {
    expect_identical(models_acp(I(paste("node", shQuote(fixture), "--models")))$id,
                     c("fake-fast", "fake-large"))
    raw_chat <- chat_acp(I(paste("node", shQuote(fixture), "--models")), echo = "none")
    expect_identical(as.character(raw_chat$chat("raw scalar")), "Echo (fake-fast): raw scalar")
    Sys.chmod(fixture, mode = "0755")
    executable_chat <- chat_acp(I(list(fixture)), echo = "none")
    expect_identical(as.character(executable_chat$chat("executable path")), "Echo: executable path")
  }
  expect_identical(models_acp(I(c("node", fixture))), data.frame(
    id = character(), name = character()
  ))
})

test_that("model discovery requires bridge control credentials", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  on.exit(acp_bridge_stop(), add = TRUE)
  info <- acp_bridge_start()
  conv <- acp_bridge_request("POST", "/v1/conversations", body = list())
  req <- httr2::request(paste0(info$url, "/v1/models"))
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  req <- httr2::req_url_query(req, agentCommand = jsonlite::toJSON(c("node", fixture)))
  req <- httr2::req_headers(req, Authorization = paste("Bearer", conv$token))
  expect_error(httr2::req_perform(req), class = "httr2_http_401")
})

test_that("model and reasoning effort are applied to each ACP session", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  effort <- ellmer::params(reasoning_effort = "high")
  unsupported <- chat_acp(I(c("node", fixture)), params = effort, echo = "none")
  expect_error(unsupported$chat("unsupported effort"), "reasoning_effort", class = "acpr_error_unsupported")
  expect_error(coro::collect(unsupported$stream("unsupported effort")), "reasoning_effort",
               class = "acpr_error_unsupported")
  expect_error(await_chat_result(unsupported$chat_async("unsupported effort")), "reasoning_effort",
               class = "acpr_error_unsupported")
  expect_error(await_chat_result(coro::async_collect(unsupported$stream_async("unsupported effort"))),
               "reasoning_effort", class = "acpr_error_unsupported")
  model_only <- chat_acp(I(c("node", fixture, "--models")), model = "fake-large", echo = "none")
  expect_identical(ellmer::parallel_chat_text(model_only, list("one", "two"), on_error = "stop"),
                   c("Echo (fake-large): one", "Echo (fake-large): two"))
  chat <- chat_acp(I(c("node", fixture, "--models", "--effort", "--thought-level")),
                   model = "fake-large", params = effort, echo = "none")
  expect_identical(as.character(chat$chat("first")), "Echo (fake-large, high): first")
  chat$set_turns(list())
  expect_identical(as.character(chat$chat("reset")), "Echo (fake-large, high): reset")
  chat$set_model("fake-fast")
  expect_identical(as.character(chat$chat("warm")), "Echo (fake-fast, high): warm")
  unsupported_value <- chat_acp(I(c("node", fixture, "--effort", "--thought-level")),
                                params = ellmer::params(reasoning_effort = "maximum"), echo = "none")
  expect_error(unsupported_value$chat("invalid"), "maximum", class = "acpr_error_unsupported")

  default <- chat_acp(I(c("node", fixture, "--models", "--agent-model-id")), echo = "none")
  same_agent <- chat_acp(I(c("node", fixture, "--models", "--agent-model-id")), echo = "none")
  expect_identical(default$get_model(), "acpr/default")
  same_agent$set_model(default$get_model())
  expect_identical(as.character(same_agent$chat("default")), "Echo (fake-fast): default")
  expect_identical(as.character(default$chat("default")), "Echo (fake-fast): default")
  default$set_model("custom")
  expect_identical(as.character(default$chat("warm")), "Echo (custom): warm")
  default$set_model("acpr/default")
  expect_identical(as.character(default$chat("restored")), "Echo (fake-fast): restored")
  default$set_model("custom")
  default$set_turns(list())
  expect_identical(as.character(default$chat("fresh")), "Echo (custom): fresh")

  hidden <- chat_acp(I(c("node", fixture, "--models", "--hidden-default")), model = "fake-large", echo = "none")
  expect_identical(as.character(hidden$chat("first")), "Echo (fake-large): first")
  hidden$set_model("acpr/default")
  expect_error(hidden$chat("unrestorable"), "fake-hidden-default", class = "acpr_error_unsupported")
})

test_that("HTTP model rejections preserve chat history and the warm owned session", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  chat <- chat_acp(I(c("node", fixture, "--models")), model = "fake-fast", echo = "none")
  chat$chat("first")
  turns <- chat$get_turns()
  chat$set_model("no-such-model")
  expect_error(chat$chat("rejected"), "no-such-model", class = "acpr_error_unsupported")
  expect_identical(chat$get_turns(), turns)
  expect_error(chat$chat("echo rejected", echo = "output"), "no-such-model", class = "acpr_error_unsupported")
  expect_identical(chat$get_turns(), turns)
  expect_error(coro::collect(chat$stream("stream rejected")), "no-such-model", class = "acpr_error_unsupported")
  expect_identical(chat$get_turns(), turns)
  expect_error(await_chat_result(coro::async_collect(chat$stream_async("async stream rejected"))),
               "no-such-model", class = "acpr_error_unsupported")
  expect_identical(chat$get_turns(), turns)
  chat$set_system_prompt("Temporary instructions")
  expect_error(chat$chat("rejected with edited instructions"), "no-such-model",
               class = "acpr_error_unsupported")
  expect_error(coro::collect(chat$stream("stream rejected with edited instructions")),
               "no-such-model", class = "acpr_error_unsupported")
  chat$set_model("fake-fast")
  expect_error(chat$chat("fail fork"), "Fake prompt rejected", class = "acpr_error_agent")
  chat$set_system_prompt(NULL)
  expect_identical(chat$get_turns(), turns)
  expect_identical(as.character(chat$chat("recall")), "first")

  compacted <- list(ellmer::UserTurn("summary"), ellmer::AssistantTurn("acknowledged"))
  chat$on_request_start(function(turns) {
    force(turns)
    chat$set_turns(compacted)
  })
  chat$set_model("no-such-model")
  expect_error(chat$chat("echo rejected after compaction", echo = "output"),
               "no-such-model", class = "acpr_error_unsupported")
  expect_identical(chat$get_turns(), compacted)
  chat$set_turns(turns)
  expect_error(coro::collect(chat$stream("stream rejected after compaction")),
               "no-such-model", class = "acpr_error_unsupported")
  expect_identical(chat$get_turns(), compacted)
  chat$set_turns(turns)
  expect_error(await_chat_result(coro::async_collect(chat$stream_async("async rejected after compaction"))),
               "no-such-model", class = "acpr_error_unsupported")
  expect_identical(chat$get_turns(), compacted)
  chat$set_model("fake-fast")
  expect_match(as.character(chat$chat("continue")), "User: summary", fixed = TRUE)
})

test_that("a disconnected divergent stream preserves the original native session", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  events <- file.path(withr::local_tempdir(), "session-events")
  release <- file.path(dirname(events), "complete-turn")
  chat <- chat_acp(I(c("node", fixture, "--resume", events, "--complete-turn-on", release)), echo = "none")
  chat$chat("first")
  turns <- chat$get_turns()
  chat$set_system_prompt("Temporary instructions")
  stream <- chat$stream("slow divergent turn")
  first_chunk <- stream()
  expect_true(is.character(first_chunk) && length(first_chunk) > 0L && any(nzchar(first_chunk)))
  stream(close = TRUE)

  count_closes <- function() {
    sum(vapply(read_adapter_events(events), function(event) identical(event$event, "close"), logical(1)))
  }
  previous_closes <- count_closes()
  file.create(release)
  deadline <- Sys.time() + 8
  while (count_closes() == previous_closes && Sys.time() < deadline) {
    Sys.sleep(0.05)
  }
  expect_gt(count_closes(), previous_closes)
  chat$set_system_prompt(NULL)
  chat$set_turns(turns)
  expect_identical(as.character(chat$chat("recall")), "first")
})

test_that("pre-finish JSON and SSE disconnects preserve the original session", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  acp_bridge_stop()
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  shim <- normalizePath(testthat::test_path("fixtures", "bridge-runtime.mjs"))
  gate <- file.path(withr::local_tempdir(), "response-gated")
  withr::local_envvar(c(ACPR_TEST_REAL_RUNTIME = acp_acpx_runtime_path(), ACPR_TEST_RESPONSE_GATE = gate))
  local_mocked_bindings(acp_acpx_runtime_path = function(...) shim)
  info <- acp_bridge_start()
  for (streaming in c(FALSE, TRUE)) {
    unlink(gate)
    events <- file.path(withr::local_tempdir(), "session-events")
    conv <- acp_bridge_request("POST", "/v1/conversations", body = list(
      agentCommand = list("node", fixture, "--resume", events),
      cwd = dirname(events)
    ))
    chat <- ellmer::chat_openai_compatible(
      base_url = paste0(info$url, "/v1"), model = "acpr/default",
      credentials = function() conv$token, echo = "none"
    )
    chat$chat("first")
    body <- jsonlite::toJSON(list(stream = streaming, messages = list(
      list(role = "system", content = "Revised instructions"),
      list(role = "user", content = "first"),
      list(role = "assistant", content = "Echo: first"),
      list(role = "user", content = "replacement")
    )), auto_unbox = TRUE)
    headers <- c(
      "POST /v1/chat/completions HTTP/1.1",
      "Host: 127.0.0.1",
      paste("Authorization: Bearer", conv$token),
      "Content-Type: application/json",
      paste("Content-Length:", nchar(body, type = "bytes")),
      "X-ACPR-Test-Hold-Response: 1", "", ""
    )
    socket <- socketConnection("127.0.0.1", port = info$port, open = "r+b", blocking = TRUE)
    tryCatch({
      writeBin(charToRaw(paste0(paste(headers, collapse = "\r\n"), body)), socket)
      flush(socket)
      deadline <- Sys.time() + 8
      while (!file.exists(gate) && Sys.time() < deadline) Sys.sleep(0.05)
      expect_true(file.exists(gate))
    }, finally = close(socket))

    records <- read_adapter_events(events)
    original <- Filter(function(event) identical(event$prompt, "first"), records)[[1L]]$sessionId
    replacement <- Filter(function(event) endsWith(event$prompt %||% "", "replacement"), records)[[1L]]$sessionId
    closed_sessions <- function() {
      ids <- Filter(function(event) identical(event$event, "close"), read_adapter_events(events))
      vapply(ids, function(event) event$sessionId, character(1))
    }
    deadline <- Sys.time() + 8
    while (!replacement %in% closed_sessions() && Sys.time() < deadline) Sys.sleep(0.05)
    expect_true(replacement %in% closed_sessions())
    expect_false(original %in% closed_sessions())
    expect_identical(as.character(chat$chat("recall")), "first")
  }
})

test_that("successful JSON and SSE replacements retire the old owned session after finish", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  acp_bridge_stop()
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  shim <- normalizePath(testthat::test_path("fixtures", "bridge-runtime.mjs"))
  events <- file.path(withr::local_tempdir(), "session-events")
  withr::local_envvar(c(ACPR_TEST_REAL_RUNTIME = acp_acpx_runtime_path(), ACPR_TEST_RESPONSE_LOG = events))
  local_mocked_bindings(acp_acpx_runtime_path = function(...) shim)

  for (streaming in c(FALSE, TRUE)) {
    unlink(events)
    chat <- chat_acp(I(c("node", fixture, "--resume", events)), echo = "none")
    chat$chat("first")
    chat$set_system_prompt("Revised instructions")
    reply <- if (streaming) {
      paste0(coro::collect(chat$stream("replacement")), collapse = "")
    } else {
      as.character(chat$chat("replacement"))
    }
    expect_match(reply, "replacement")
    response_records <- read_adapter_events(events)
    replacement_at <- which(vapply(response_records, function(event) {
      identical(event$event, "prompt") && endsWith(event$prompt, "replacement")
    }, logical(1)))[1L]
    finished <- which(vapply(response_records, function(event) identical(event$event, "finish"), logical(1)))
    replacement_finish <- finished[finished > replacement_at][1L]
    expect_false(is.na(replacement_finish))
    expect_match(as.character(chat$chat("recall")), "replacement$")

    deadline <- Sys.time() + 8
    repeat {
      records <- read_adapter_events(events)
      original <- Filter(function(event) identical(event$prompt, "first"), records)[[1L]]$sessionId
      closed <- which(vapply(records, function(event) {
        identical(event$event, "close") && identical(event$sessionId, original)
      }, logical(1)))
      if (length(closed) || Sys.time() >= deadline) break
      Sys.sleep(0.05)
    }
    replacement <- response_records[[replacement_at]]
    recall <- Filter(function(event) identical(event$prompt, "recall"), records)[[1L]]
    expect_length(closed, 1L)
    expect_true(isTRUE(closed[1L] > replacement_finish))
    expect_false(identical(replacement$sessionId, original))
    expect_identical(recall$sessionId, replacement$sessionId)
    expect_true(acp_chat_close(chat))
  }
})

test_that("resumed sessions load lazily and survive rejected model changes", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  events <- file.path(withr::local_tempdir(), "session-events")
  chat <- chat_acp(
    I(c("node", fixture, "--models", "--effort", "--resume", events)),
    resume = "borrowed-session", params = ellmer::params(reasoning_effort = "high"),
    system_prompt = "Original instructions", echo = "none"
  )
  expect_false(file.exists(events))
  chat$set_model("no-such-model")
  expect_error(chat$chat("reject first model"), "no-such-model", class = "acpr_error_unsupported")
  chat$set_model("fake-fast")
  chat$set_system_prompt("Revised instructions")
  first_prompt <- "System instructions:\nRevised instructions\n\nfirst"
  expect_identical(as.character(chat$chat("first")), paste0("Echo (resumed, fake-fast, high): ", first_prompt))
  branch <- chat$clone()
  expect_match(as.character(branch$chat("identical prefix fork")), "identical prefix fork$")
  expect_match(ellmer::parallel_chat_text(chat, list("parallel fork"), on_error = "stop"), "parallel fork$")
  turns <- chat$get_turns()
  chat$set_model("no-such-model")
  expect_error(coro::collect(chat$stream("rejected")), "no-such-model", class = "acpr_error_unsupported")
  expect_identical(chat$get_turns(), turns)
  chat$set_model("fake-large")
  expect_identical(await_chat_result(chat$chat_async("continued")), "Echo (resumed, fake-large, high): continued")
  expect_error(branch$chat("fail fork"), "Fake prompt rejected", class = "acpr_error_agent")
  expect_match(as.character(branch$chat("successful fork")), "successful fork$")
  expect_match(as.character(branch$chat("second successful fork")), "User: successful fork", fixed = TRUE)
  chat$set_model("acpr/default")
  expect_identical(as.character(chat$chat("restored")), "Echo (resumed, fake-fast, high): restored")
  expect_identical(as.character(chat$chat("recall")),
                   paste("native seed", first_prompt, "continued", "restored", sep = " | "))
  turns <- chat$get_turns()
  callback_ran <- FALSE
  chat$on_request_end(function(turn, ...) {
    callback_ran <<- TRUE
    chat$set_turns(list())
  })
  expect_error(coro::collect(chat$stream("fail borrowed stream")), "Resumed ACP turn failed after submission",
               class = "acpr_error_agent")
  expect_identical(chat$get_turns(), turns)
  expect_false(callback_ran)
  expect_error(chat$chat("do not submit"), "Reopen the native session", class = "acpr_error_agent")
  expect_true(acp_chat_close(chat))
  adapter_events <- read_adapter_events(events)
  borrowed <- Filter(function(record) record$sessionId == "borrowed-session", adapter_events)
  expect_identical(vapply(borrowed, function(record) record$event, character(1)), c("load", rep("prompt", 5)))
  expect_identical(vapply(borrowed[-1], function(record) record$prompt, character(1)),
                   c(first_prompt, "continued", "restored", "recall", "fail borrowed stream"))
})

test_that("resumed conversations issue distinct credentials and revoke both on close", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  events <- file.path(withr::local_tempdir(), "session-events")
  info <- acp_bridge_start()
  conv <- acp_bridge_request("POST", "/v1/conversations", body = list(
    agentCommand = list("node", fixture, "--resume", events),
    cwd = withr::local_tempdir(), resumeSessionId = "borrowed-session"
  ))
  complete <- function(token, prompt) {
    httr2::request(paste0(info$url, "/v1/chat/completions")) |>
      httr2::req_auth_bearer_token(token) |>
      httr2::req_body_json(list(messages = list(list(role = "user", content = prompt)))) |>
      httr2::req_error(is_error = function(resp) FALSE) |>
      httr2::req_perform()
  }
  reply <- function(response) httr2::resp_body_json(response)$choices[[1L]]$message$content
  expect_true(is.character(conv$detachedToken) && nzchar(conv$detachedToken))
  expect_false(identical(conv$token, conv$detachedToken))
  expect_match(reply(complete(conv$detachedToken, "detached")), "detached$")
  expect_false(any(vapply(read_adapter_events(events), function(record) record$event == "load", logical(1))))
  expect_identical(reply(complete(conv$token, "recall")), "native seed")
  expect_match(reply(complete(conv$detachedToken, "detached again")), "^Echo: detached again$")
  expect_true(acp_bridge_request("DELETE", paste0("/v1/conversations/", conv$id))$deleted)
  expect_equal(httr2::resp_status(complete(conv$token, "closed")), 401)
  expect_equal(httr2::resp_status(complete(conv$detachedToken, "closed")), 401)
})

test_that("completions report the confirmed model ID for an acpx alias", {
  skip_if(.Platform$OS.type == "windows", "requires a Unix executable symlink")
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  executable <- file.path(withr::local_tempdir(), "cursor-agent")
  expect_true(file.symlink(acp_node_path(), executable))
  chat <- chat_acp(I(c(executable, fixture, "--models", "--alias")), model = "fake-large", echo = "none")

  expect_identical(as.character(chat$chat("sync")), "Echo (fake-large[preview]): sync")
  expect_identical(attr(chat$last_turn(), "json", exact = TRUE)$model, "fake-large[preview]")
  coro::collect(chat$stream("stream"))
  expect_identical(attr(chat$last_turn(), "json", exact = TRUE)$model, "fake-large[preview]")
})

test_that("ellmer receives reported usage for the current turn in JSON and SSE", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  acp_bridge_stop()
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  shim <- normalizePath(testthat::test_path("fixtures", "bridge-runtime.mjs"))
  session_events <- file.path(withr::local_tempdir(), "session-events")
  withr::local_envvar(c(
    ACPR_TEST_REAL_RUNTIME = acp_acpx_runtime_path(),
    ACPR_TEST_BUILT_IN_FIXTURE = fixture,
    ACPR_TEST_SESSION_EVENTS = session_events
  ))
  local_mocked_bindings(acp_acpx_runtime_path = function(...) shim)
  chat <- chat_acp(I(c("node", fixture, "--usage")), echo = "none")

  coro::collect(chat$stream("usage update"))
  ambiguous <- attr(chat$last_turn(), "json", exact = TRUE)$usage
  expect_equal(ambiguous$total_tokens, 14230)
  expect_null(ambiguous$prompt_tokens_details)
  expect_null(ambiguous$prompt_tokens)
  chat$chat("ambiguous usage")
  ambiguous <- attr(chat$last_turn(), "json", exact = TRUE)$usage
  expect_null(ambiguous$total_tokens)
  expect_null(ambiguous$prompt_tokens_details)
  expect_null(ambiguous$prompt_tokens)
  chat$chat("no usage")
  tokens <- chat$get_tokens()
  expect_equal(tokens$input, c(0, 0, 0))
  expect_equal(tokens$output, c(47, 7, 0))
  expect_equal(tokens$cached_input, c(0, 0, 0))

  claude <- chat_acp("Claude", system_prompt = "Use short answers.", echo = "none")
  expect_identical(as.character(claude$chat("final usage")), "Echo: final usage")
  expect_equal(utils::tail(claude$get_tokens()$input, 1L), 100)
  expect_equal(utils::tail(claude$get_tokens()$cached_input, 1L), 1000)
  expect_equal(attr(claude$last_turn(), "json", exact = TRUE)$usage$total_tokens, 1107)
  expect_match(paste0(coro::collect(claude$stream("final usage")), collapse = ""), "Echo: final usage", fixed = TRUE)
  expect_equal(utils::tail(claude$get_tokens()$input, 1L), 100)
  expect_equal(utils::tail(claude$get_tokens()$cached_input, 1L), 1000)
  claude$set_system_prompt("Keep the new instructions.")
  expect_match(paste0(coro::collect(claude$stream("replay")), collapse = ""), "replay")
  session_starts <- Filter(function(event) identical(event$event, "new"), read_adapter_events(session_events))
  expect_identical(unique(vapply(session_starts, function(event) event$meta$systemPrompt, character(1))),
                   c("Use short answers.", "Keep the new instructions."))

  codex <- chat_acp(" CoDeX ", echo = "none")
  codex$chat("codex usage")
  expect_equal(attr(codex$last_turn(), "json", exact = TRUE)$usage$total_tokens, 2500)
  coro::collect(codex$stream("codex stream usage"))
  expect_equal(attr(codex$last_turn(), "json", exact = TRUE)$usage$total_tokens, 60)
  tokens <- codex$get_tokens()
  expect_equal(tokens$input, c(1500, 30))
  expect_equal(tokens$output, c(450, 9))
  expect_equal(tokens$cached_input, c(500, 20))
})

test_that("ACP chats reject unsupported ellmer features with actionable conditions", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  chat <- chat_acp(I(c("node", fixture)), echo = "none")
  tool <- ellmer::tool(function() 1, "Return one", name = "one")
  type <- ellmer::type_string()
  unsupported <- "acpr_error_unsupported"

  err <- expect_error(chat$register_tool(tool), "tool", class = unsupported)
  expect_s3_class(err, "acpr_error")
  expect_length(chat$get_tools(), 0L)
  expect_error(chat$chat_structured("hello", type = type), "structured", class = unsupported)
  expect_error(chat$chat_structured_async("hello", type = type), "structured", class = unsupported)
  expect_error(chat$stream("hello", type = type), "structured", class = unsupported)
  expect_error(chat$stream_async("hello", type = type), "structured", class = unsupported)
  image <- ellmer::content_image_url("https://example.org/image.png")
  expect_error(chat$chat("describe", image), "image", class = unsupported)
  pdf <- ellmer::content_pdf_url("data:application/pdf;base64,JVBERi0=")
  expect_error(chat$chat("read", pdf), "PDF", class = unsupported)
  prompt <- list("describe", image)
  expect_error(ellmer::parallel_chat(chat, list(prompt), on_error = "stop"),
               "cannot forward images", class = "httr2_http_400")
  expect_error(ellmer::parallel_chat_structured(chat, list("extract"), type = type, on_error = "stop"),
               "Structured output", class = "httr2_http_400")
  expect_error(ellmer::batch_chat(chat, list("hello"), tempfile()), "Batch requests", class = "rlang_error")
  expect_error(ellmer::batch_chat_text(chat, list("hello"), tempfile()), "Batch requests", class = "rlang_error")
  expect_error(ellmer::batch_chat_structured(chat, list("hello"), tempfile(), type),
               "Batch requests", class = "rlang_error")
  expect_error(ellmer::batch_chat_completed(chat, list("hello"), tempfile()),
               "Batch requests", class = "rlang_error")
  expect_identical(as.character(chat$chat("ordinary chat")), "Echo: ordinary chat")

  request <- ellmer::ContentToolRequest(id = "test-call", name = "one")
  result <- ellmer::ContentToolResult(value = 1, request = request)
  chat$set_turns(list(
    ellmer::UserTurn("use a tool"),
    ellmer::AssistantTurn(list(request)),
    ellmer::UserTurn(list(result)),
    ellmer::AssistantTurn("finished")
  ))
  expect_error(chat$chat("continue"), "tool calls or results", class = unsupported)
  expect_error(ellmer::parallel_chat(chat, list("continue"), on_error = "stop"),
               "tool calls or results", class = "httr2_http_400")

  remove_tools <- chat$on_request_start(function(turns) {
    force(turns)
    chat$set_turns(list())
  })
  expect_identical(as.character(chat$chat("clean history")), "Echo: clean history")
  remove_tools()
  upload <- ellmer::ContentUploaded(uri = "file-test", mime_type = "image/png", provider = "test")
  chat$on_request_start(function(turns) {
    force(turns)
    chat$set_turns(list(ellmer::UserTurn(list(upload)), ellmer::AssistantTurn("seen")))
  })
  expect_error(await_chat_result(chat$chat_async("edited history")), "cannot forward images",
               class = unsupported)
})
