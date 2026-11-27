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
    timeout = 60000,
    error_on_status = FALSE
  )
  expect_equal(result$status, 0L, info = paste(result$stdout, result$stderr))
})
