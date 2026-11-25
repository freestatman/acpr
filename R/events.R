new_acpr_event <- function(type, text = NULL, stop_reason = NULL, raw = NULL) {
  structure(
    list(
      type = type,
      text = text,
      stop_reason = stop_reason,
      raw = raw
    ),
    class = "acpr_event"
  )
}

parse_acp_event <- function(line) {
  parsed <- tryCatch(
    jsonlite::fromJSON(line, simplifyVector = FALSE),
    error = function(e) NULL
  )
  if (!is.list(parsed)) {
    return(new_acpr_event("malformed", raw = line))
  }

  if (!is.null(parsed$error)) {
    msg <- parsed$error$message %||% NULL
    return(new_acpr_event("error", text = msg, raw = parsed))
  }

  if (!is.null(parsed$result) && is.list(parsed$result) && !is.null(parsed$result$stopReason)) {
    return(new_acpr_event(
      "result",
      stop_reason = as.character(parsed$result$stopReason),
      raw = parsed
    ))
  }

  method <- parsed$method %||% ""
  if (identical(method, "session/request_permission")) {
    return(new_acpr_event("permission_request", raw = parsed))
  }

  if (identical(method, "session/update")) {
    upd <- parsed$params$update %||% list()
    kind <- upd$sessionUpdate %||% ""
    content_text <- if (is.list(upd$content)) upd$content$text %||% NULL else NULL

    type <- switch(
      kind,
      agent_message_chunk = "message_chunk",
      agent_thought_chunk = "thought_chunk",
      tool_call = "tool_call",
      tool_call_update = "tool_call_update",
      plan = "plan",
      "unknown"
    )
    return(new_acpr_event(type, text = content_text, raw = parsed))
  }

  new_acpr_event("unknown", raw = parsed)
}

parse_acp_ndjson <- function(lines) {
  if (length(lines) == 0L) {
    return(list())
  }
  if (length(lines) == 1L && grepl("\n", lines, fixed = TRUE)) {
    lines <- strsplit(lines, "\r?\n", perl = TRUE)[[1L]]
  }
  lines <- lines[nzchar(trimws(lines))]
  if (length(lines) == 0L) {
    return(list())
  }
  lapply(lines, parse_acp_event)
}

acp_events_text <- function(events) {
  chunks <- vapply(
    events,
    function(ev) {
      if (identical(ev$type, "message_chunk") && is.character(ev$text)) ev$text else ""
    },
    character(1)
  )
  paste0(chunks, collapse = "")
}

acp_events_thinking <- function(events) {
  chunks <- vapply(
    events,
    function(ev) {
      if (identical(ev$type, "thought_chunk") && is.character(ev$text)) ev$text else ""
    },
    character(1)
  )
  paste0(chunks, collapse = "")
}

acp_events_stop_reason <- function(events) {
  reasons <- vapply(
    events,
    function(ev) {
      if (identical(ev$type, "result") && is.character(ev$stop_reason)) {
        ev$stop_reason
      } else {
        NA_character_
      }
    },
    character(1)
  )
  reasons <- reasons[!is.na(reasons)]
  if (length(reasons) == 0L) NA_character_ else reasons[[length(reasons)]]
}
