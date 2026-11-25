test_that("acp_path follows precedence order and ignores empty ACPR_ACPX", {
  tmp_opt <- withr::local_tempfile()
  tmp_env <- withr::local_tempfile()
  writeLines("#!/bin/sh", tmp_opt)
  writeLines("#!/bin/sh", tmp_env)

  withr::local_options(acpr.acpx_path = tmp_opt)
  withr::local_envvar(ACPR_ACPX = tmp_env)
  expect_identical(acp_path(), tmp_opt)

  withr::local_options(acpr.acpx_path = NULL)
  expect_identical(acp_path(), tmp_env)

  withr::local_envvar(ACPR_ACPX = "")
  res <- acp_path(error = FALSE)
  expect_true(is.null(res) || nzchar(res))
})

test_that("acp_path raises acpr_error_not_installed when nothing is found", {
  withr::local_options(acpr.acpx_path = NULL)
  withr::local_envvar(ACPR_ACPX = "")
  testthat::local_mocked_bindings(
    acp_managed_bin = function() "",
    acp_which = function(cmd) ""
  )
  expect_error(acp_path(error = TRUE), class = "acpr_error_not_installed")
  expect_null(acp_path(error = FALSE))
})

test_that("check_node_version errors on missing or old node and passes on >= 22.13.0", {
  expect_error(check_node_version(node = ""), class = "acpr_error_node_version")

  testthat::local_mocked_bindings(
    acp_node_version = function(node = NULL) numeric_version("20.11.0")
  )
  expect_error(check_node_version(node = "/usr/bin/node"), class = "acpr_error_node_version")

  testthat::local_mocked_bindings(
    acp_node_version = function(node = NULL) numeric_version("22.13.0")
  )
  expect_identical(check_node_version(node = "/usr/bin/node"), numeric_version("22.13.0"))
})
