test_that("acp_supported_version returns pinned acpx version string", {
  expect_identical(acp_supported_version(), "0.22.0")
})
