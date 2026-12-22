test_that("acp_exec validates arguments and builds plain-chat flags by default", {
  expect_error(acp_exec("hi", extra = 1), class = "rlib_error_dots_nonempty")
  expect_error(acp_exec("hi", permissions = "yolo"), class = "rlang_error")

  captured <- NULL
  ndjson <- paste(
    '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hi there"}}}}',
    '{"jsonrpc":"2.0","id":"req-1","result":{"stopReason":"end_turn"}}',
    sep = "\n"
  )
  testthat::local_mocked_bindings(
    acpx_run = function(args, cwd = NULL, stdin = NULL, timeout = NULL, env = NULL, call = rlang::caller_env()) {
      captured <<- list(args = args, cwd = cwd, stdin = stdin)
      list(stdout = ndjson, stderr = "", status = 0L)
    }
  )

  out <- acp_exec("hello", agent = "claude")
  expect_identical(out, "Hi there")
  expect_true("--format" %in% captured$args && "json" %in% captured$args)
  expect_true("--json-strict" %in% captured$args)
  expect_true("--deny-all" %in% captured$args)
  expect_true("--no-fs" %in% captured$args)
  expect_true("--no-terminal" %in% captured$args)
  expect_false(dir.exists(captured$cwd))
})

test_that("acp_exec preserves explicit cwd and passes model and permissions", {
  proj_dir <- withr::local_tempdir()
  captured <- NULL
  ndjson <- '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"ok"}}}}'

  testthat::local_mocked_bindings(
    acpx_run = function(args, cwd = NULL, stdin = NULL, timeout = NULL, env = NULL, call = rlang::caller_env()) {
      captured <<- list(args = args, cwd = cwd)
      list(stdout = ndjson, stderr = "", status = 0L)
    }
  )

  ev <- acp_exec_events("check", agent = "codex", cwd = proj_dir, permissions = "approve-reads", model = "gpt-5.4")
  expect_length(ev, 1L)
  expect_true(dir.exists(proj_dir))
  expect_true("--approve-reads" %in% captured$args)
  expect_false("--no-fs" %in% captured$args)
  expect_true("--no-terminal" %in% captured$args)
  expect_true(all(c("--model", "gpt-5.4") %in% captured$args))
  expect_true(all(c("--cwd", normalizePath(proj_dir)) %in% captured$args))
  expect_true("--" %in% captured$args)
})

test_that("acp_exec enforces --no-fs and --no-terminal under deny-all even with explicit cwd", {
  proj_dir <- withr::local_tempdir()
  captured <- NULL
  ndjson <- '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"ok"}}}}'

  testthat::local_mocked_bindings(
    acpx_run = function(args, cwd = NULL, stdin = NULL, timeout = NULL, env = NULL, call = rlang::caller_env()) {
      captured <<- list(args = args, cwd = cwd)
      list(stdout = ndjson, stderr = "", status = 0L)
    }
  )

  acp_exec("check", agent = "codex", cwd = proj_dir, permissions = "deny-all")
  expect_true("--deny-all" %in% captured$args)
  expect_true("--no-fs" %in% captured$args)
  expect_true("--no-terminal" %in% captured$args)

  acp_exec("check", agent = I(c("node", "fake-agent.mjs")))
  expect_true("custom" %in% captured$args)
})

test_that("acp_exec rejects NA_character_ and infinite timeout", {
  expect_error(acp_exec(NA_character_), class = "acpr_error_usage")
  expect_error(acp_exec("hi", agent = NA_character_), class = "acpr_error_usage")
  expect_error(acp_exec("hi", timeout = Inf), class = "acpr_error_usage")
})
