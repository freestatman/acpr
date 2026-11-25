test_that("session functions construct exact acpx subcommands and parse JSON", {
  calls <- list()
  testthat::local_mocked_bindings(
    acpx_run = function(args, cwd = NULL, ...) {
      calls[[length(calls) + 1L]] <<- args
      list(stdout = '{"acpxRecordId":"rec-1","created":true}', stderr = "", status = 0L)
    }
  )

  res_new <- acp_session_new("claude", name = "work", cwd = ".")
  expect_identical(res_new$acpxRecordId, "rec-1")
  expect_true(all(c("claude", "sessions", "new", "--name", "work") %in% calls[[1]]))

  acp_session_close("claude", name = "work", cwd = ".")
  expect_true(all(c("claude", "sessions", "close", "work") %in% calls[[2]]))

  acp_session_history("codex", name = "work", cwd = ".", limit = 10L)
  expect_true(all(c("codex", "sessions", "history", "work", "--limit", "10") %in% calls[[3]]))

  acp_sessions("claude", cwd = ".")
  expect_true(all(c("claude", "sessions", "list", "--local", "--filter-cwd") %in% calls[[4]]))

  expect_error(acp_session_history("claude", limit = 1.5), class = "acpr_error_usage")
  expect_error(acp_session_history("claude", limit = Inf), class = "acpr_error_usage")
  expect_error(acp_session_new(NA_character_), class = "acpr_error_usage")
})
