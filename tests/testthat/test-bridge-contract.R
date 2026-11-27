test_that("Node bridge honors the chat completions contract with the fake agent", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  withr::local_envvar(c(
    ACPR_TEST_ACPX_RUNTIME = acp_acpx_runtime_path(),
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
      ACPR_TEST_DIR = withr::local_tempdir()
    ),
    timeout = 90000,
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

  client <- processx::process$new(acp_node_path(), c("--input-type=module", "-e", '
    const [url, token] = process.argv.slice(1);
    const res = await fetch(url, {
      method: "POST",
      headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" },
      body: JSON.stringify({ messages: [{ role: "user", content: "Hold" }], stream: true })
    });
    const first = await res.body.getReader().read();
    process.stdout.write(new TextDecoder().decode(first.value));
  ', paste0(info$url, "/v1/chat/completions"), active$token), stdout = "|")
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
