test_that("acp_session_ensure, status, cancel, and prompt construct exact acpx commands", {
  calls <- list()
  testthat::local_mocked_bindings(
    acpx_run = function(args, cwd = NULL, ...) {
      calls[[length(calls) + 1L]] <<- args
      if ("prompt" %in% args) {
        out <- paste(
          '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Resumed reply"}}}}',
          '{"jsonrpc":"2.0","id":"r1","result":{"stopReason":"end_turn"}}',
          sep = "\n"
        )
        return(list(stdout = out, stderr = "", status = 0L))
      }
      list(stdout = '{"acpxRecordId":"rec-2","status":"idle","cancelled":true}', stderr = "", status = 0L)
    }
  )

  ens <- acp_session_ensure("codex", name = "dev", cwd = ".")
  expect_identical(ens$acpxRecordId, "rec-2")
  expect_true(all(c("codex", "sessions", "ensure", "--name", "dev") %in% calls[[1]]))

  st <- acp_session_status("codex", name = "dev", cwd = ".")
  expect_identical(st$status, "idle")
  expect_true(all(c("codex", "status", "-s", "dev") %in% calls[[2]]))

  can <- acp_session_cancel("codex", name = "dev", cwd = ".")
  expect_true(isTRUE(can$cancelled))
  expect_true(all(c("codex", "cancel", "-s", "dev") %in% calls[[3]]))

  reply <- acp_session_prompt("continue work", agent = "codex", name = "dev", cwd = ".", no_wait = TRUE)
  expect_identical(reply, "Resumed reply")
  expect_true(all(c("codex", "prompt", "-s", "dev", "--no-wait", "--", "continue work") %in% calls[[4]]))
})
