test_that("Node bridge honors the chat completions contract with the fake agent", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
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
