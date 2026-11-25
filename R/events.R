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

as_scalar_string_or_null <- function(x) {
  if (is.character(x) && length(x) == 1L && !is.na(x)) x else NULL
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
    msg <- if (is.list(parsed$error)) {
      as_scalar_string_or_null(parsed$error$message)
    } else {
      as_scalar_string_or_null(parsed$error)
    }
    return(new_acpr_event("error", text = msg, raw = parsed))
  }

  if (is.list(parsed$result) && !is.null(parsed$result$stopReason)) {
    reason <- as_scalar_string_or_null(parsed$result$stopReason)
    if (!is.null(reason)) {
      return(new_acpr_event("result", stop_reason = reason, raw = parsed))
    }
  }

  method <- as_scalar_string_or_null(parsed$method) %||% ""
  if (identical(method, "session/request_permission")) {
    return(new_acpr_event("permission_request", raw = parsed))
  }

  if (identical(method, "session/update")) {
    params <- if (is.list(parsed$params)) parsed$params else list()
    upd <- if (is.list(params$update)) params$update else list()
    kind <- as_scalar_string_or_null(upd$sessionUpdate) %||% ""
    content_text <- if (is.list(upd$content)) {
      as_scalar_string_or_null(upd$content$text)
    } else {
      NULL
    }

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
  if (!is.character(lines) || length(lines) == 0L) {
    return(list())
  }
  lines <- lines[!is.na(lines)]
  if (length(lines) == 0L) {
    return(list())
  }
  lines <- unlist(strsplit(lines, "\r?\n", perl = TRUE), use.names = FALSE)
  lines <- lines[!is.na(lines) & nzchar(trimws(lines))]
  if (length(lines) == 0L) {
    return(list())
  }
  lapply(lines, parse_acp_event)
}

acp_events_text <- function(events) {
  chunks <- vapply(
    events,
    function(ev) {
      if (identical(ev$type, "message_chunk") && is.character(ev$text) && length(ev$text) == 1L && !is.na(ev$text)) {
        ev$text
      } else {
        ""
      }
    },
    character(1)
  )
  paste0(chunks, collapse = "")
}

acp_events_thinking <- function(events) {
  chunks <- vapply(
    events,
    function(ev) {
      if (identical(ev$type, "thought_chunk") && is.character(ev$text) && length(ev$text) == 1L && !is.na(ev$text)) {
        ev$text
      } else {
        ""
      }
    },
    character(1)
  )
  paste0(chunks, collapse = "")
}

acp_events_stop_reason <- function(events) {
  reasons <- vapply(
    events,
    function(ev) {
      if (identical(ev$type, "result") && is.character(ev$stop_reason) && length(ev$stop_reason) == 1L && !is.na(ev$stop_reason)) {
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
