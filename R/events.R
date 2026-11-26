new_acpr_event <- function(type,
                           text = NULL,
                           stop_reason = NULL,
                           tool_title = NULL,
                           tool_status = NULL,
                           raw = NULL) {
  structure(
    list(
      type = type,
      text = text,
      stop_reason = stop_reason,
      tool_title = tool_title,
      tool_status = tool_status,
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
    tool_title <- as_scalar_string_or_null(upd$title)
    tool_status <- as_scalar_string_or_null(upd$status)

    type <- switch(
      kind,
      agent_message_chunk = "message_chunk",
      agent_thought_chunk = "thought_chunk",
      tool_call = "tool_call",
      tool_call_update = "tool_call_update",
      plan = "plan",
      "unknown"
    )
    return(new_acpr_event(
      type,
      text = content_text,
      tool_title = tool_title,
      tool_status = tool_status,
      raw = parsed
    ))
  }

  new_acpr_event("unknown", raw = parsed)
}

parse_acp_ndjson <- function(lines) {
  if (!is.character(lines) || length(lines) == 0L) {
    return(structure(list(), class = c("acpr_events", "list")))
  }
  lines <- lines[!is.na(lines)]
  if (length(lines) == 0L) {
    return(structure(list(), class = c("acpr_events", "list")))
  }
  lines <- unlist(strsplit(lines, "\r?\n", perl = TRUE), use.names = FALSE)
  lines <- lines[!is.na(lines) & nzchar(trimws(lines))]
  if (length(lines) == 0L) {
    return(structure(list(), class = c("acpr_events", "list")))
  }
  structure(lapply(lines, parse_acp_event), class = c("acpr_events", "list"))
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

#' @export
as.data.frame.acpr_events <- function(x, row.names = NULL, optional = FALSE, ...) {
  n <- length(x)
  if (n == 0L) {
    return(data.frame(
      seq = integer(),
      type = character(),
      text = character(),
      tool_title = character(),
      tool_status = character(),
      stop_reason = character(),
      stringsAsFactors = FALSE
    ))
  }

  get_chr <- function(field) {
    vapply(
      x,
      function(ev) {
        val <- ev[[field]]
        if (is.character(val) && length(val) == 1L && !is.na(val)) val else NA_character_
      },
      character(1)
    )
  }

  data.frame(
    seq = seq_len(n),
    type = get_chr("type"),
    text = get_chr("text"),
    tool_title = get_chr("tool_title"),
    tool_status = get_chr("tool_status"),
    stop_reason = get_chr("stop_reason"),
    stringsAsFactors = FALSE
  )
}

#' @export
print.acpr_event <- function(x, ...) {
  detail <- x$text %||% x$tool_title %||% x$stop_reason %||% ""
  if (nzchar(detail) && nchar(detail) > 60L) {
    detail <- paste0(substr(detail, 1L, 57L), "...")
  }
  cat(sprintf("<acpr_event:%s>%s\n", x$type, if (nzchar(detail)) paste0(" ", detail) else ""))
  invisible(x)
}

#' @export
print.acpr_events <- function(x, ...) {
  n <- length(x)
  types <- table(vapply(x, function(e) e$type %||% "unknown", character(1)))
  summary_str <- if (n == 0L) "empty" else paste(sprintf("%s=%d", names(types), as.integer(types)), collapse = ", ")
  cat(sprintf("<acpr_events> [%d] (%s)\n", n, summary_str))
  invisible(x)
}

#' Convert ACP events into a tidy data frame
#'
#' Converts an `"acpr_events"` list (from [acp_exec_events()]) or raw ACP
#' NDJSON lines into a tidy `data.frame` with columns `seq`, `type`, `text`,
#' `tool_title`, `tool_status`, and `stop_reason`. When `agent` is provided,
#' runs `x` as a one-shot prompt via [acp_exec_events()] and returns its events
#' as a `data.frame`.
#'
#' @param x An `"acpr_events"` object, a character vector of raw ACP NDJSON
#'   lines, or a prompt string (when `agent` is supplied).
#' @param agent Optional agent name. When non-`NULL`, `x` is executed as a
#'   prompt via [acp_exec_events()] and `...` are forwarded to it.
#' @param ... Additional arguments passed to [acp_exec_events()] when `agent`
#'   is supplied.
#'
#' @return A `data.frame` with columns `seq`, `type`, `text`, `tool_title`,
#'   `tool_status`, and `stop_reason`.
#' @export
acp_events <- function(x, agent = NULL, ...) {
  if (inherits(x, "acpr_events")) {
    rlang::check_dots_empty()
    return(as.data.frame(x))
  }
  if (!is.null(agent)) {
    ev <- acp_exec_events(prompt = x, agent = agent, ...)
    return(as.data.frame(ev))
  }
  if (is.character(x)) {
    rlang::check_dots_empty()
    return(as.data.frame(parse_acp_ndjson(x)))
  }
  acpr_abort(
    "{.arg x} must be an {.cls acpr_events} object or character vector.",
    class = "acpr_error_usage"
  )
}
