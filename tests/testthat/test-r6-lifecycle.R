test_that("AcpBridge R6 instance manages isolated lifecycle without touching package singleton", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  acp_bridge_stop()

  br <- AcpBridge$new()
  on.exit(br$stop(), add = TRUE)

  expect_s3_class(br, "AcpBridge")
  expect_false(br$is_alive())
  expect_false(br$status()$running)

  info <- br$start()
  expect_true(br$is_alive())
  expect_true(br$status()$running)
  expect_false(acp_bridge_status()$running) # singleton untouched

  health <- br$request("GET", "/health")
  expect_true(isTRUE(health$ok))

  expect_true(br$stop())
  expect_false(br$is_alive())
  expect_false(br$stop())
})

test_that("AcpAuthSession R6 supports submit, idempotent poll, and cancel on live processes", {
  node <- acp_node_path()
  skip_if(!nzchar(node), "node not found")

  # 1. OAuth code submission flow via stdin
  p_submit <- processx::process$new(
    node,
    c("-e", "process.stdin.once('data', d => { console.log('GOT:' + d.toString().trim()); process.exit(0); });"),
    stdin = "|",
    stdout = "|",
    stderr = "|",
    supervise = TRUE
  )
  auth1 <- AcpAuthSession$new(
    agent = "antigravity",
    profile = NULL,
    flow = "oauth_code",
    url = "https://accounts.google.com/o/oauth2/auth?example=1",
    user_code = NULL,
    needs_code_paste = TRUE,
    proc = p_submit,
    output = ""
  )
  expect_s3_class(auth1, "AcpAuthSession")
  expect_true(auth1$is_alive())
  expect_identical(auth1$poll()$status, "pending")

  res <- auth1$submit("SECRET_CODE_123")
  expect_identical(res$status, "authenticated")
  expect_match(res$message, "GOT:SECRET_CODE_123", fixed = TRUE)
  # Idempotent poll after completion
  expect_identical(acp_auth_poll(auth1)$status, "authenticated")

  # 2. Cancel flow kills running process cleanly
  p_cancel <- processx::process$new(
    node,
    c("-e", "setTimeout(() => {}, 30000);"),
    stdin = "|",
    stdout = "|",
    stderr = "|",
    supervise = TRUE
  )
  auth2 <- AcpAuthSession$new(
    agent = "codex",
    profile = NULL,
    flow = "device_code",
    url = "https://auth.openai.com/codex/device",
    user_code = "ABCD-1234",
    needs_code_paste = FALSE,
    proc = p_cancel,
    output = ""
  )
  expect_true(auth2$is_alive())
  expect_true(acp_auth_cancel(auth2))
  expect_false(auth2$is_alive())
  expect_false(auth2$cancel())
  expect_identical(auth2$poll()$status, "cancelled")
})
