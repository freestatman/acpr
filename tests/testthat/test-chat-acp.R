test_that("chat_acp validates arguments", {
  expect_error(chat_acp("claude", extra = 1), class = "rlib_error_dots_nonempty")
  expect_error(chat_acp(params = ellmer::params(temperature = 0.5)),
               "params", class = "acpr_error_unsupported")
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
  expect_identical(as.character(ans1), "Echo: System instructions:\nBe concise.\n\nhello bridge")
  turn1 <- chat$last_turn()
  classes1 <- vapply(attr(turn1, "contents"), function(x) class(x)[1], character(1))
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

test_that("models_acp returns the catalog advertised by the fake agent", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- file.path(withr::local_tempdir(), "fake agent.mjs")
  file.copy(testthat::test_path("fixtures", "fake-agent.mjs"), fixture)

  expect_identical(models_acp(I(c("node", fixture, "--models"))), data.frame(
    id = c("fake-fast", "fake-large"), name = c("Fast", "Large")
  ))
  expect_identical(models_acp(I(c("node", fixture))), data.frame(
    id = character(), name = character()
  ))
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
  expect_identical(as.character(chat$chat("ordinary chat")), "Echo: ordinary chat")
})
