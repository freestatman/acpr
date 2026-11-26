test_that("parse_acp_ndjson parses message, thought, tool_call, result, and skips blank/malformed lines", {
  lines <- c(
    "",
    '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"Thinking..."}}}}',
    '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hello "}}}}',
    '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"tool_call","title":"Read README.md","status":"completed"}}}',
    "not valid json at all",
    '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"world!"}}}}',
    '{"jsonrpc":"2.0","id":"req-1","result":{"stopReason":"end_turn"}}'
  )

  events <- parse_acp_ndjson(lines)
  types <- vapply(events, `[[`, character(1), "type")
  expect_identical(
    types,
    c("thought_chunk", "message_chunk", "tool_call", "malformed", "message_chunk", "result")
  )
  expect_identical(acp_events_text(events), "Hello world!")
  expect_identical(acp_events_thinking(events), "Thinking...")
  expect_identical(acp_events_stop_reason(events), "end_turn")
})

test_that("parse_acp_ndjson handles JSON-RPC errors and empty input", {
  empty_ev <- parse_acp_ndjson(character())
  expect_s3_class(empty_ev, "acpr_events")
  expect_length(empty_ev, 0L)
  expect_identical(acp_events_text(list()), "")
  expect_identical(acp_events_stop_reason(list()), NA_character_)

  err_line <- '{"jsonrpc":"2.0","id":"req-1","error":{"code":-32000,"message":"boom"}}'
  ev <- parse_acp_ndjson(err_line)
  expect_identical(ev[[1]]$type, "error")
  expect_identical(ev[[1]]$text, "boom")
})

test_that("parse_acp_ndjson survives unexpected JSON field types and multi-line vectors", {
  weird <- c(
    '{"error":"atomic boom"}\n{"method":"session/update","params":"bad"}',
    '{"method":"session/update","params":{"update":"bad"}}',
    '{"method":"session/update","params":{"update":{"sessionUpdate":["a","b"]}}}',
    '{"method":"session/update","params":{"update":{"sessionUpdate":123}}}',
    '{"result":{"stopReason":[]}}'
  )
  ev <- parse_acp_ndjson(weird)
  expect_length(ev, 6L)
  expect_identical(ev[[1]]$type, "error")
  expect_identical(ev[[1]]$text, "atomic boom")
  expect_identical(ev[[5]]$type, "unknown")
  expect_identical(acp_events_stop_reason(ev), NA_character_)
})
