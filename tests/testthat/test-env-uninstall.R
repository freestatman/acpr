test_that("acp_available returns FALSE when node or acpx is missing, TRUE when present", {
  testthat::local_mocked_bindings(
    acp_node_path = function() "",
    acp_path = function(error = TRUE, call = rlang::caller_env()) NULL
  )
  expect_false(acp_available())

  testthat::local_mocked_bindings(
    acp_node_path = function() "/usr/bin/node",
    acp_node_version = function(node = NULL) numeric_version("22.13.0"),
    acp_path = function(error = TRUE, call = rlang::caller_env()) "/usr/bin/acpx",
    acp_which = function(cmd) if (cmd == "codex") "/usr/bin/codex" else ""
  )
  expect_true(acp_available())
  expect_true(acp_available("codex"))
  expect_false(acp_available("claude"))
})

test_that("acp_uninstall removes only acpr managed dir and returns logical invisibly", {
  tmp_dir <- tempfile("acpr-managed-test-")
  dir.create(tmp_dir, recursive = TRUE)
  writeLines("stub", file.path(tmp_dir, "marker.txt"))

  testthat::local_mocked_bindings(
    acp_managed_dir = function() tmp_dir,
    acp_bridge_stop = function() invisible(FALSE)
  )

  expect_true(suppressMessages(acp_uninstall()))
  expect_false(dir.exists(tmp_dir))
  expect_false(suppressMessages(acp_uninstall()))
})
