test_that("acp_events converts acpr_events list and NDJSON into a tidy data.frame", {
  lines <- c(
    '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"Plan"}}}}',
    '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"tool_call","title":"Read DESCRIPTION","status":"completed"}}}',
    '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Done"}}}}',
    '{"jsonrpc":"2.0","id":"1","result":{"stopReason":"end_turn"}}'
  )
  ev <- parse_acp_ndjson(lines)
  expect_s3_class(ev, "acpr_events")

  df <- acp_events(ev)
  expect_s3_class(df, "data.frame")
  expect_named(df, c("seq", "type", "text", "tool_title", "tool_status", "stop_reason"))
  expect_identical(nrow(df), 4L)
  expect_identical(df$type, c("thought_chunk", "tool_call", "message_chunk", "result"))
  expect_identical(df$tool_title[[2]], "Read DESCRIPTION")
  expect_identical(df$tool_status[[2]], "completed")
  expect_identical(df$text[[3]], "Done")
  expect_identical(df$stop_reason[[4]], "end_turn")

  # Also accepts raw NDJSON character vector directly
  df2 <- acp_events(lines)
  expect_identical(df2, df)
})
