test_that("chat_acp validates arguments", {
  expect_error(chat_acp("claude", extra = 1), class = "rlib_error_dots_nonempty")
  expect_error(chat_acp(params = ellmer::params(temperature = 0.5)),
               "params", class = "acpr_error_unsupported")
  expect_error(chat_acp(params = ellmer::params(reasoning_effort = "")),
               "reasoning_effort", class = "acpr_error_usage")
  expect_error(chat_acp("claude", permissions = "yolo"), class = "rlang_error")
  expect_error(chat_acp(NA_character_), class = "acpr_error_usage")
  expect_error(chat_acp("claude", timeout = Inf), class = "acpr_error_usage")
  expect_error(chat_acp("claude", cwd = "/nonexistent-acpr-dir-xyz"), class = "acpr_error_usage")
})

test_that("custom adapter commands require the default credential context", {
  profile <- file.path(withr::local_tempdir(), "profile")
  for (agent in list(I("node adapter.mjs"), I(c("node", "adapter.mjs")))) {
    expect_error(chat_acp(agent, profile = profile), "named agent", class = "acpr_error_unsupported")
    expect_error(models_acp(agent, profile = profile), "named agent", class = "acpr_error_unsupported")
  }
  expect_false(dir.exists(profile))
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
    agent = I(c("node", fixture, "--check-bridge-env")),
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
  classes1 <- vapply(turn1@contents, function(x) class(x)[1], character(1))
  expect_true("ellmer::ContentThinking" %in% classes1)
  expect_true("ellmer::ContentText" %in% classes1)

  # Turn 2: prefix match reuses warm ACP session (no system prompt prefix repeated)
  ans2 <- chat$chat("second turn")
  expect_identical(as.character(ans2), "Echo: second turn")

  # Turn 3: SSE streaming
  chunks <- coro::collect(chat$stream("stream me"))
  expect_match(paste0(chunks, collapse = ""), "Echo: stream me")

  await_result <- function(promise) {
    result <- NULL
    promises::then(promise, function(value) result <<- value, function(error) result <<- error)
    deadline <- Sys.time() + 10
    while (is.null(result) && Sys.time() < deadline) later::run_now(0.1)
    if (inherits(result, "error")) stop(result)
    result
  }
  expect_identical(await_result(chat$chat_async("async reply")), "Echo: async reply")
  chunks <- await_result(coro::async_collect(chat$stream_async("async stream")))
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
  expect_match(original_reply, "User: original only", fixed = TRUE)
  expect_false(grepl("clone only", original_reply, fixed = TRUE))

  # Stopping bridge cleans up
  expect_true(acp_bridge_stop())
  expect_false(acp_bridge_status()$running)
})

test_that("models_acp returns the catalog advertised by the fake agent", {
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
  if (.Platform$OS.type != "windows") {
    expect_identical(models_acp(I(paste("node", shQuote(fixture), "--models")))$id,
                     c("fake-fast", "fake-large"))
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
  expect_error(unsupported$chat("unsupported effort"), "reasoning_effort", class = "httr2_http_400")
  model_only <- chat_acp(I(c("node", fixture, "--models")), model = "fake-large", echo = "none")
  expect_identical(ellmer::parallel_chat_text(model_only, list("one", "two"), on_error = "stop"),
                   c("Echo (fake-large): one", "Echo (fake-large): two"))
  chat <- chat_acp(I(c("node", fixture, "--models", "--effort")),
                   model = "fake-large", params = effort, echo = "none")
  expect_identical(as.character(chat$chat("first")), "Echo (fake-large, high): first")
  chat$set_turns(list())
  expect_identical(as.character(chat$chat("reset")), "Echo (fake-large, high): reset")
  chat$set_model("fake-fast")
  expect_identical(as.character(chat$chat("warm")), "Echo (fake-fast, high): warm")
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
  chat$set_system_prompt("Revised instructions")
  expect_identical(as.character(chat$chat("first")),
                   "Echo (resumed, fake-fast, high): System instructions:\nRevised instructions\n\nfirst")
  chat$set_model("no-such-model")
  expect_error(chat$chat("rejected"), "no-such-model", class = "httr2_http_400")
  chat$set_model("fake-large")
  expect_identical(as.character(chat$chat("continued")), "Echo (resumed, fake-large, high): continued")
  expect_true(acp_chat_close(chat))
  expect_identical(unique(readLines(events)), "load borrowed-session")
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
  expect_identical(chat$last_turn()@json$model, "fake-large[preview]")
  coro::collect(chat$stream("stream"))
  expect_identical(chat$last_turn()@json$model, "fake-large[preview]")
})

test_that("ellmer receives reported usage for the current turn in JSON and SSE", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  chat <- chat_acp(I(c("node", fixture, "--usage")), echo = "none")

  chat$chat("final usage")
  coro::collect(chat$stream("usage update"))
  chat$chat("no usage")
  tokens <- chat$get_tokens()
  expect_equal(tokens$input, c(8, 8, 0))
  expect_equal(tokens$output, c(7, 7, 0))
  expect_equal(tokens$cached_input, c(3, 3, 0))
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
               "cannot forward images")
  expect_error(ellmer::parallel_chat_structured(chat, list("extract"), type = type, on_error = "stop"),
               "Structured output")
  expect_error(ellmer::batch_chat(chat, list("hello"), tempfile()), "Batch requests")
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
  expect_error(ellmer::parallel_chat(chat, list("continue"), on_error = "stop"), "tool calls or results")
})
