test_that("chat_acp validates arguments", {
  expect_error(chat_acp("claude", extra = 1), class = "rlib_error_dots_nonempty")
  expect_error(chat_acp("claude", permissions = "yolo"), class = "rlang_error")
  expect_error(chat_acp(NA_character_), class = "acpr_error_usage")
  expect_error(chat_acp("claude", timeout = Inf), class = "acpr_error_usage")
  expect_error(chat_acp("claude", cwd = "/nonexistent-acpr-dir-xyz"), class = "acpr_error_usage")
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

  chat <- chat_acp(
    agent = I(c("node", fixture)),
    system_prompt = "Be concise.",
    echo = "none"
  )
  expect_true(inherits(chat, "Chat"))

  st <- acp_bridge_status()
  expect_true(st$running)
  expect_gte(st$conversations, 1L)

  # Turn 1: non-streaming chat with thinking preserved and single system prompt
  ans1 <- chat$chat("hello bridge")
  expect_match(ans1, "Echo:.*hello bridge")
  expect_identical(length(gregexpr("Be concise.", ans1, fixed = TRUE)[[1]]), 1L)
  turn1 <- chat$last_turn()
  classes1 <- vapply(turn1@contents, function(x) class(x)[1], character(1))
  expect_true("ellmer::ContentThinking" %in% classes1)
  expect_true("ellmer::ContentText" %in% classes1)

  # Turn 2: prefix match reuses warm ACP session (no system prompt prefix repeated)
  ans2 <- chat$chat("second turn")
  expect_identical(as.character(ans2), "Echo: second turn")

  # Turn 3: SSE streaming
  chunks <- coro::collect(chat$stream("stream me"))
  expect_match(paste0(chunks, collapse = ""), "Echo: stream me")

  # History divergence (set_turns) forks to a fresh ACP session cleanly
  chat$set_turns(list())
  ans3 <- chat$chat("after reset")
  expect_match(ans3, "Echo:.*after reset")

  # Stopping bridge cleans up
  expect_true(acp_bridge_stop())
  expect_false(acp_bridge_status()$running)
})

test_that("chat_acp applies explicit model on initial turn and after history fork", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"), winslash = "/")
  on.exit(acp_bridge_stop(), add = TRUE)

  acp_bridge_stop()
  chat <- chat_acp(
    agent = I(c("node", fixture)),
    model = "custom-model-v1",
    echo = "none"
  )
  ans1 <- chat$chat("check model")
  expect_match(ans1, "Echo \\[custom-model-v1\\]:.*check model")

  # Forking history creates a fresh ACP session and must re-apply the model
  chat$set_turns(list())
  ans2 <- chat$chat("after fork")
  expect_match(ans2, "Echo \\[custom-model-v1\\]:.*after fork")
})

test_that("chat_acp warns when resume is used without explicit cwd and cleans up on GC", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"), winslash = "/")
  on.exit(acp_bridge_stop(), add = TRUE)

  acp_bridge_stop()
  expect_warning(
    ch <- chat_acp(agent = I(c("node", fixture)), resume = "sess-123", echo = "none"),
    "explicit `cwd`"
  )
  expect_identical(acp_bridge_status()$conversations, 1L)
  expect_true(acp_chat_close(ch))
  expect_false(acp_chat_close(ch)) # idempotent
  expect_identical(acp_bridge_status()$conversations, 0L)

  # Garbage-collecting an unclosed chat automatically frees its bridge conversation
  ch2 <- chat_acp(agent = I(c("node", fixture)), echo = "none")
  expect_identical(acp_bridge_status()$conversations, 1L)
  rm(ch2)
  invisible(gc())
  expect_identical(acp_bridge_status()$conversations, 0L)
})

test_that("models_acp checks dots and JSON-encodes multi-arg agent commands with spaces", {
  expect_error(models_acp("codex", extra = 1), class = "rlib_error_dots_nonempty")

  captured_query <- NULL
  testthat::local_mocked_bindings(
    acp_bridge_request = function(method, path, body = NULL, query = NULL, call = rlang::caller_env()) {
      captured_query <<- query
      list(data = list(list(id = "m1", name = "Model 1")))
    }
  )

  df <- models_acp(I(c("/Applications/My Agent/bin", "acp", "--stdio")))
  expect_identical(df$id, "m1")
  expect_identical(df$name, "Model 1")
  parsed_cmd <- jsonlite::fromJSON(captured_query$agentCommand)
  expect_identical(parsed_cmd, c("/Applications/My Agent/bin", "acp", "--stdio"))
})
