test_that("MCP tools execute in the calling R session for chat and streaming", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"), winslash = "/")
  on.exit(acp_bridge_stop(), add = TRUE)
  chat <- chat_acp(I(c("node", fixture)), echo = "none", timeout = 20)
  calls <- 0L
  double_it <- function(x) {
    calls <<- calls + 1L
    2 * x
  }
  chat$register_tool(ellmer::tool(
    double_it, "Double a number", arguments = list(x = ellmer::type_number())
  ))
  prompt <- "Call the double_it R tool with x = 21 and report the result."
  answer <- chat$chat(prompt)
  expect_match(answer, "Tool returned .*42")
  expect_identical(calls, 1L)
  chunks <- coro::collect(chat$stream(prompt))
  expect_match(paste0(chunks, collapse = ""), "Tool returned .*42")
  expect_identical(calls, 2L)
  follow_up <- chat$chat("keep going")
  expect_identical(as.character(follow_up), "Echo: keep going")
  chat$set_tools(list())
  without_tools <- chat$chat(prompt)
  expect_match(without_tools, "No MCP server")
  expect_identical(calls, 2L)
})
