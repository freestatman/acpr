test_that("acp_agents returns all 8 tier-1 agents with expected columns", {
  df <- acp_agents()
  expect_s3_class(df, "data.frame")
  expect_named(df, c("name", "tier", "command", "installed"))
  tier1 <- df$name[df$tier == 1L]
  expect_setequal(tier1, c("antigravity", "claude", "codex", "gemini", "copilot", "opencode", "qwen", "pi"))
  expect_type(df$installed, "logical")
})

test_that("acp_sitrep returns structured status without throwing when acpx is missing", {
  testthat::local_mocked_bindings(
    acp_node_path = function() "/usr/bin/node",
    acp_node_version = function(node = NULL) numeric_version("22.13.0"),
    acp_path = function(error = TRUE, call = rlang::caller_env()) NULL,
    acp_which = function(cmd) if (cmd == "claude") "/usr/local/bin/claude" else ""
  )

  out <- suppressMessages(acp_sitrep())
  expect_s3_class(out, "acpr_sitrep")
  expect_true(out$node$ok)
  expect_false(out$acpx$installed)
  expect_true(out$agents$installed[out$agents$name == "claude"])
})
