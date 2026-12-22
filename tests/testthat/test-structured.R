test_that("acp_type_to_schema converts ellmer types to valid JSON Schema lists", {
  spec <- ellmer::type_object(
    "Summary",
    name = ellmer::type_string("Package name"),
    count = ellmer::type_integer("Item count"),
    score = ellmer::type_number("Score", required = FALSE),
    active = ellmer::type_boolean("Active flag"),
    level = ellmer::type_enum(c("low", "high"), "Level"),
    tags = ellmer::type_array(ellmer::type_string(), "Tags")
  )

  schema <- acp_type_to_schema(spec)
  expect_identical(schema$type, "object")
  expect_setequal(unlist(schema$required), c("name", "count", "active", "level", "tags"))
  expect_identical(schema$properties$name$type, "string")
  expect_identical(schema$properties$count$type, "integer")
  expect_identical(schema$properties$level$enum, list("low", "high"))
  expect_identical(schema$properties$tags$type, "array")
  expect_identical(schema$properties$tags$items$type, "string")
})

test_that("acp_extract_json handles raw JSON and markdown fenced JSON", {
  expect_identical(acp_extract_json('{"a": 1}')$a, 1L)
  fenced <- "Here is the answer:\n```json\n{\"name\": \"acpr\", \"ok\": true}\n```\nDone."
  parsed <- acp_extract_json(fenced)
  expect_identical(parsed$name, "acpr")
  expect_true(parsed$ok)
})

test_that("acp_validate_schema catches missing required keys, wrong types, unexpected fields, and invalid enums", {
  schema <- acp_type_to_schema(ellmer::type_object(
    name = ellmer::type_string(),
    n = ellmer::type_integer(),
    tier = ellmer::type_enum(c("a", "b")),
    note = ellmer::type_string(required = FALSE)
  ))

  expect_length(acp_validate_schema(list(name = "x", n = 2L, tier = "a"), schema), 0L)
  expect_length(acp_validate_schema(list(name = "x", n = 2L, tier = "a", note = NULL), schema), 0L)
  expect_gt(length(acp_validate_schema(list(name = "x", n = 2L, tier = "a", extra = 1), schema)), 0L)
  expect_gt(length(acp_validate_schema(list(name = "x"), schema)), 0L)
  expect_gt(length(acp_validate_schema(list(name = "x", n = 1.5, tier = "a"), schema)), 0L)
  expect_gt(length(acp_validate_schema(list(name = "x", n = 2L, tier = "z"), schema)), 0L)
})

test_that("acp_structured retries on invalid JSON and returns validated R list", {
  attempts <- 0L
  fake_chat <- list(
    chat = function(msg) {
      attempts <<- attempts + 1L
      if (attempts == 1L) {
        '{"name": "acpr"}'
      } else {
        '```json\n{"name": "acpr", "score": 9}\n```'
      }
    }
  )

  testthat::local_mocked_bindings(
    chat_acp = function(...) fake_chat,
    acp_chat_close = function(chat) invisible(TRUE)
  )

  spec <- ellmer::type_object(
    name = ellmer::type_string(),
    score = ellmer::type_integer()
  )
  out <- acp_structured("rate acpr", type = spec, agent = "codex", max_retries = 1L)
  expect_identical(attempts, 2L)
  expect_identical(out$name, "acpr")
  expect_identical(out$score, 9L)

  # Exhausted retries raise classed acpr_error_structured
  attempts <- 0L
  always_bad <- list(chat = function(msg) "not json at all")
  testthat::local_mocked_bindings(
    chat_acp = function(...) always_bad,
    acp_chat_close = function(chat) invisible(TRUE)
  )
  expect_error(
    acp_structured("rate acpr", type = spec, agent = "codex", max_retries = 1L),
    class = "acpr_error_structured"
  )
})

test_that("validation distinguishes JSON arrays, objects and scalars", {
  array_schema <- list(type = "array", items = list(type = "integer"))
  closed <- list(type = "object", properties = list(), additionalProperties = FALSE)
  for (txt in c('1', '{"x":1}', '{}', '[[1]]')) {
    expect_gt(length(acp_validate_schema(acp_extract_json(txt), array_schema)), 0L)
  }
  for (txt in c('[]', '[1,2]')) {
    expect_length(acp_validate_schema(acp_extract_json(txt), array_schema), 0L)
    expect_gt(length(acp_validate_schema(acp_extract_json(txt), closed)), 0L)
  }
  expect_length(acp_validate_schema(acp_extract_json('{}'), closed), 0L)
  expect_gt(length(acp_validate_schema(acp_extract_json('{"x":1}'), closed)), 0L)
  expect_gt(length(acp_validate_schema(acp_extract_json('{"x":1,"x":2}'), list(type = "object"))), 0L)
})
