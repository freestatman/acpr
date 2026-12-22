test_that("acp_agents includes antigravity as Tier-1 distinct from gemini", {
  df <- acp_agents()
  expect_true("antigravity" %in% df$name[df$tier == 1L])
  expect_true("gemini" %in% df$name[df$tier == 1L])
  expect_identical(df$command[df$name == "antigravity"], "agy")
  expect_identical(df$command[df$name == "gemini"], "gemini")
})

test_that("acp_resolve_agent_command maps antigravity and agy to agy acp --stdio when agy is installed", {
  testthat::local_mocked_bindings(
    acp_which = function(cmd) if (cmd == "agy") "/usr/local/bin/agy" else ""
  )

  r1 <- acp_resolve_agent_command("antigravity")
  expect_identical(r1$name, "antigravity")
  expect_identical(r1$argv, c("/usr/local/bin/agy", "acp", "--stdio"))

  r2 <- acp_resolve_agent_command("agy")
  expect_identical(r2$name, "antigravity")
  expect_identical(r2$argv, c("/usr/local/bin/agy", "acp", "--stdio"))

  testthat::local_mocked_bindings(
    acp_which = function(cmd) ""
  )
  r3 <- acp_resolve_agent_command("antigravity")
  expect_identical(r3$name, "antigravity")
  expect_null(r3$argv)
})

test_that("acp_profile_env isolates codex, antigravity, and claude credentials cleanly", {
  dir <- withr::local_tempdir()
  norm_dir <- normalizePath(dir, mustWork = TRUE)

  expect_identical(acp_profile_env("codex", NULL), character())

  codex_env <- acp_profile_env("codex", dir)
  expect_identical(unname(codex_env[["CODEX_HOME"]]), norm_dir)

  agy_env <- acp_profile_env("antigravity", dir)
  expect_identical(unname(agy_env[["HOME"]]), norm_dir)
  expect_identical(unname(agy_env[["GEMINI_HOME"]]), file.path(norm_dir, ".gemini"))
  expect_identical(unname(agy_env[["AGY_ACP_FORCE_FILE_STORAGE"]]), "1")

  claude_env <- acp_profile_env("claude", dir)
  expect_identical(unname(claude_env[["CLAUDE_CONFIG_DIR"]]), norm_dir)
})

test_that("acp_parse_auth_output extracts Codex device-code URL/code and Antigravity OAuth URL", {
  codex_out <- paste(
    "Follow these steps to sign in with ChatGPT using device code authorization:",
    "1. Open this link in your browser and sign in to your account",
    "   https://auth.openai.com/codex/device",
    "2. Enter this one-time code (expires in 15 minutes)",
    "   \033[1m2OK0-80SBW\033[0m",
    sep = "\n"
  )
  parsed_codex <- acp_parse_auth_output(codex_out, flow = "device_code")
  expect_identical(parsed_codex$url, "https://auth.openai.com/codex/device")
  expect_identical(parsed_codex$user_code, "2OK0-80SBW")

  agy_out <- paste(
    "Open this link in a browser to log in with Google:",
    "  https://accounts.google.com/o/oauth2/auth?client_id=abc&state=xyz",
    "Then paste the authorization code:",
    sep = "\n"
  )
  parsed_agy <- acp_parse_auth_output(agy_out, flow = "oauth_code")
  expect_identical(parsed_agy$url, "https://accounts.google.com/o/oauth2/auth?client_id=abc&state=xyz")
  expect_null(parsed_agy$user_code)
})

test_that("acp_auth_logout refuses host default and non-profile directories, and removes isolated profile", {
  expect_error(acp_auth_logout("codex", profile = NULL), class = "acpr_error_usage")

  arbitrary_dir <- withr::local_tempdir()
  expect_error(acp_auth_logout("codex", profile = arbitrary_dir), class = "acpr_error_usage")
  expect_true(dir.exists(arbitrary_dir))

  p <- acp_profile_dir()
  expect_true(dir.exists(p))
  expect_true(acp_auth_logout("codex", profile = p))
  expect_false(dir.exists(p))

  # acp_profile_env does not create directories as a side effect
  missing_dir <- file.path(withr::local_tempdir(), "does-not-exist")
  env <- acp_profile_env("codex", missing_dir)
  expect_false(dir.exists(missing_dir))
  expect_true("CODEX_HOME" %in% names(env))
})

test_that("acp_auth_start rejects unsupported agents cleanly", {
  expect_error(acp_auth_start("unknown-agent"), class = "acpr_error_unsupported")
})

test_that("acp_chat_close closes a bridge conversation cleanly", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  fixture <- normalizePath(testthat::test_path("fixtures", "fake-agent.mjs"), winslash = "/")
  on.exit(acp_bridge_stop(), add = TRUE)

  acp_bridge_stop()
  ch <- chat_acp(agent = I(c("node", fixture)), echo = "none")
  expect_identical(acp_bridge_status()$conversations, 1L)
  expect_true(acp_chat_close(ch))
  expect_identical(acp_bridge_status()$conversations, 0L)
})
