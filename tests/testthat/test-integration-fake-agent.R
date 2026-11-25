test_that("acp_exec drives scripted fake ACP agent end-to-end through acpx", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  fixture <- testthat::test_path("fixtures", "fake-agent.mjs")
  expect_true(file.exists(fixture))

  agent_cmd <- I(paste("node", shQuote(normalizePath(fixture))))
  events <- acp_exec_events("hello fake", agent = agent_cmd)
  expect_identical(acp_events_text(events), "Echo: hello fake")
  expect_identical(acp_events_thinking(events), "Considering prompt.")
  expect_identical(acp_events_stop_reason(events), "end_turn")
})
