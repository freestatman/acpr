make_fake_agent_cwd <- function(fixture) {
  dir <- tempfile("acpr-fake-proj-")
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  cfg <- list(
    agents = list(
      fake = list(
        argv = list("node", normalizePath(fixture, winslash = "/"))
      )
    )
  )
  jsonlite::write_json(cfg, file.path(dir, ".acpxrc.json"), auto_unbox = TRUE)
  dir
}

test_that("acp_exec drives scripted fake ACP agent end-to-end through acpx (cross-platform .acpxrc.json)", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  fixture <- testthat::test_path("fixtures", "fake-agent.mjs")
  expect_true(file.exists(fixture))

  proj <- make_fake_agent_cwd(fixture)
  on.exit(unlink(proj, recursive = TRUE), add = TRUE)

  events <- acp_exec_events("hello fake", agent = "fake", cwd = proj)
  expect_identical(acp_events_text(events), "Echo: hello fake")
  expect_identical(acp_events_thinking(events), "Considering prompt.")
  expect_identical(acp_events_stop_reason(events), "end_turn")

  # Leading-dash prompts are passed after `--` and not parsed as flags
  dash_out <- acp_exec("- list 3 items", agent = "fake", cwd = proj)
  expect_identical(dash_out, "Echo: - list 3 items")
})

test_that("acp_exec surfaces JSON-RPC stdout error message when fake agent fails", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  fixture <- testthat::test_path("fixtures", "fake-agent.mjs")
  proj <- make_fake_agent_cwd(fixture)
  on.exit(unlink(proj, recursive = TRUE), add = TRUE)

  withr::local_envvar(FAKE_AGENT_MODE = "error")
  err <- rlang::catch_cnd(acp_exec("trigger error", agent = "fake", cwd = proj))
  expect_s3_class(err, "acpr_error_agent")
  expect_match(conditionMessage(err), "Simulated fake agent error", fixed = TRUE)
})
