test_that("Node bridge honors the chat completions contract with the fake agent", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  test_dir <- withr::local_tempdir()
  withr::local_envvar(c(
    ACPR_TEST_ACPX_RUNTIME = acp_acpx_runtime_path(),
    ACPR_TEST_RESPONSE_GATE_DIR = test_dir,
    ACPR_BRIDGE_TOKEN = "legacy-injected"
  ))
  runtime_fixture <- normalizePath(testthat::test_path("fixtures", "acpx-registry.mjs"))
  local_mocked_bindings(acp_acpx_runtime_path = function(...) runtime_fixture)
  bridge <- AcpBridge$new()
  on.exit(bridge$stop(), add = TRUE)
  info <- bridge$start()

  result <- processx::run(
    acp_node_path(),
    c("--test", testthat::test_path("fixtures", "bridge-contract.mjs")),
    env = c(
      "current",
      ACPR_TEST_URL = info$url,
      ACPR_TEST_TOKEN = info$token,
      ACPR_TEST_DIR = test_dir
    ),
    timeout = 180000,
    error_on_status = FALSE
  )
  expect_equal(result$status, 0L, info = paste(result$stdout, result$stderr))
})

test_that("bridge stop interrupts an active turn and cleans all owned directories", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  bridge <- AcpBridge$new()
  on.exit(bridge$stop(), add = TRUE)
  info <- bridge$start()
  root <- withr::local_tempdir()
  register <- function(name, owned) {
    cwd <- file.path(root, name)
    dir.create(cwd)
    bridge$request("POST", "/v1/conversations", body = list(
      agent = "fake",
      agentCommand = list(acp_node_path(), normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))),
      agentEnv = list(FAKE_AGENT_MODE = "hold-turn"),
      cwd = cwd,
      cwdIsTemp = owned
    ))
  }
  active <- register("active", TRUE)
  register("idle", TRUE)
  register("project", FALSE)

  sse_fixture <- normalizePath(testthat::test_path("fixtures", "sse-event.mjs"))
  client <- processx::process$new(acp_node_path(), c("--input-type=module", "-e", '
    import { pathToFileURL } from "node:url";
    const [url, token, fixture] = process.argv.slice(1);
    const { readFirstSseEvent } = await import(pathToFileURL(fixture).href);
    const res = await fetch(url, {
      method: "POST",
      headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" },
      body: JSON.stringify({ messages: [{ role: "user", content: "Hold" }], stream: true })
    });
    const event = await readFirstSseEvent(res.body.getReader());
    process.stdout.write(event.choices[0].delta.reasoning_content + "\\n");
  ', paste0(info$url, "/v1/chat/completions"), active$token, sse_fixture), stdout = "|")
  on.exit(client$kill(), add = TRUE)
  expect_equal(unname(client$poll_io(10000)["output"]), "ready")
  first_chunk <- client$read_output_lines(n = 1L)
  expect_match(first_chunk, "Considering prompt. PID [0-9]+")
  pid <- sub(".*PID ([0-9]+).*", "\\1", first_chunk)
  bridge$stop()
  probe <- processx::run(acp_node_path(), c("-e", '
    try {
      process.kill(Number(process.argv[1]), 0);
      process.exitCode = 1;
    } catch (error) {
      if (error.code !== "ESRCH") throw error;
    }
  ', pid), error_on_status = FALSE)
  expect_equal(probe$status, 0L, info = probe$stderr)
  expect_false(dir.exists(file.path(root, "active")))
  expect_false(dir.exists(file.path(root, "idle")))
  expect_true(dir.exists(file.path(root, "project")))
})

test_that("public chat rejects failed resumed answers after partial output", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  acp_bridge_stop()
  on.exit(acp_bridge_stop(), add = TRUE)
  withr::local_envvar(c(FAKE_AGENT_MODE = "session"))
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  resumed_chat <- function(cwd) {
    chat_acp(
      I(c(acp_node_path(), fixture)),
      resume = "existing-session", cwd = cwd, echo = "none", timeout = 15
    )
  }

  ordinary <- resumed_chat(withr::local_tempdir())
  ordinary$chat("First")
  expect_error(ordinary$chat("Fail this turn"), "Start a new chat")
  expect_length(ordinary$get_turns(), 2L)

  echoed <- resumed_chat(withr::local_tempdir())
  echoed$chat("First")
  expect_error(echoed$chat("Fail this turn", echo = "output"))
  expect_false(identical(echoed$last_turn()@reason, "success"))
  expect_error(echoed$chat("Retry"), "Start a new chat")

  cwd <- withr::local_tempdir()
  streamed <- resumed_chat(cwd)
  streamed$chat("First")
  iterator <- streamed$stream("Fail after partial output")
  observed <- tryCatch(iterator(), finally = file.create(file.path(cwd, "release-failure")))
  expect_identical(observed, "Partial answer.")
  expect_error(coro::collect(iterator))
  expect_false(identical(streamed$last_turn()@reason, "success"))
  expect_error(streamed$chat("Retry"), "Start a new chat")
})

test_that("public streams interrupt failed replacement and local turns", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  acp_bridge_stop()
  on.exit(acp_bridge_stop(), add = TRUE)
  withr::local_envvar(c(FAKE_AGENT_MODE = "session"))
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))

  for (resume in list("existing-session", NULL)) {
    cwd <- withr::local_tempdir()
    chat <- chat_acp(
      I(c(acp_node_path(), fixture)),
      resume = resume, system_prompt = "Original instructions",
      cwd = cwd, echo = "none", timeout = 15
    )
    first <- jsonlite::fromJSON(as.character(chat$chat("First")))
    original_turns <- chat$get_turns()
    if (!is.null(resume)) chat$set_system_prompt("Edited instructions")

    iterator <- chat$stream("Fail after partial output")
    observed <- tryCatch(iterator(), finally = file.create(file.path(cwd, "release-failure")))
    expect_identical(observed, "Partial answer.")
    expect_error(coro::collect(iterator))
    expect_true(inherits(chat$last_turn(), "ellmer::AssistantPartialTurn"))

    chat$set_system_prompt("Original instructions")
    chat$set_turns(original_turns)
    retry <- jsonlite::fromJSON(as.character(chat$chat("Continue")))
    if (is.null(resume)) {
      expect_false(identical(retry$sessionId, first$sessionId))
    } else {
      expect_identical(retry$sessionId, resume)
      expect_identical(retry$prompt, "Continue")
    }
  }
})

test_that("overlapping public async calls reseed a divergent clone", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  acp_bridge_stop()
  on.exit(acp_bridge_stop(), add = TRUE)
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"))
  cwd <- withr::local_tempdir()
  admission <- file.path(cwd, "clone-admitted")
  withr::local_envvar(c(
    FAKE_AGENT_MODE = "session",
    ACPR_TEST_ACPX_RUNTIME = acp_acpx_runtime_path(),
    ACPR_TEST_CLONE_ADMISSION_FILE = admission
  ))
  runtime_fixture <- normalizePath(testthat::test_path("fixtures", "acpx-registry.mjs"))
  local_mocked_bindings(acp_acpx_runtime_path = function(...) runtime_fixture)
  chat <- chat_acp(
    I(c(acp_node_path(), fixture)),
    system_prompt = "Original instructions", cwd = cwd, echo = "none", timeout = 20
  )
  first <- as.character(chat$chat("First"))
  clone <- chat$clone()
  clone$set_system_prompt("Clone instructions")
  chat$set_model("model-b")
  results <- new.env(parent = emptyenv())
  completion_order <- character()
  capture <- function(promise, name) {
    record <- function(value) {
      completion_order <<- c(completion_order, name)
      results[[name]] <- value
    }
    promise$then(onFulfilled = record, onRejected = record)
  }
  wait_for <- function(ready) {
    deadline <- Sys.time() + 15
    while (!ready() && Sys.time() < deadline) later::run_now(0.05)
    expect_true(ready())
  }

  capture(chat$chat_async("Hold original async"), "original")
  wait_for(function() file.exists(file.path(cwd, "async-turn-held")))
  capture(clone$chat_async("Continue clone"), "clone")
  wait_for(function() file.exists(admission))
  expect_length(ls(results), 0L)
  file.create(file.path(cwd, "release-turn"))

  wait_for(function() length(ls(results)) == 2L)
  expect_identical(completion_order, c("original", "clone"))
  expect_identical(readLines(paste0(admission, ".preparation")), "after")
  if (inherits(results$original, "error")) stop(results$original)
  if (inherits(results$clone, "error")) stop(results$clone)
  original <- jsonlite::fromJSON(results$original)
  divergent <- jsonlite::fromJSON(results$clone)
  expect_identical(original$prompt, "Hold original async")
  expect_identical(original$model, "model-b")
  expect_identical(divergent$model, "default")
  expect_false(identical(divergent$sessionId, original$sessionId))
  expect_identical(divergent$prompt, paste0(
    "System instructions:\nClone instructions\n\nPrevious conversation:\n",
    "User: First\n\nAssistant: ", first, "\n\nContinue clone"
  ))
})
