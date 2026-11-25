test_that("acpr_abort attaches subclass and parent acpr_error", {
  err <- rlang::catch_cnd(acpr_abort("Missing binary.", class = "acpr_error_not_installed"))
  expect_s3_class(err, "acpr_error_not_installed")
  expect_s3_class(err, "acpr_error")
})

test_that("acpr_exit_code_class maps all documented acpx exit codes", {
  expect_identical(acpr_exit_code_class(1L), "acpr_error_agent")
  expect_identical(acpr_exit_code_class(2L), "acpr_error_usage")
  expect_identical(acpr_exit_code_class(3L), "acpr_error_timeout")
  expect_identical(acpr_exit_code_class(4L), "acpr_error_no_session")
  expect_identical(acpr_exit_code_class(5L), "acpr_error_permission_denied")
  expect_identical(acpr_exit_code_class(130L), "acpr_error_interrupted")
  expect_identical(acpr_exit_code_class(99L), "acpr_error_agent")
})

test_that("acpr_abort_exit_code includes stderr detail and actionable hint", {
  expect_error(
    acpr_abort_exit_code(5L, stderr = "all requests denied"),
    class = "acpr_error_permission_denied"
  )
  expect_error(
    acpr_abort_exit_code(3L, stderr = "exceeded 30s"),
    class = "acpr_error_timeout"
  )
  expect_error(
    acpr_abort_exit_code(4L, stderr = "no session"),
    class = "acpr_error_no_session"
  )
  expect_error(
    acpr_abort_exit_code(2L, stderr = "bad flag"),
    class = "acpr_error_usage"
  )
  expect_error(
    acpr_abort_exit_code(130L, stderr = "SIGINT"),
    class = "acpr_error_interrupted"
  )
  expect_error(
    acpr_abort_exit_code(1L, stderr = "adapter failed"),
    class = "acpr_error_agent"
  )
})
