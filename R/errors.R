acpr_abort <- function(message,
                       class = NULL,
                       ...,
                       call = rlang::caller_env(),
                       .envir = parent.frame()) {
  cli::cli_abort(
    message,
    class = unique(c(class, "acpr_error")),
    call = call,
    .envir = .envir,
    ...
  )
}

acpr_exit_code_class <- function(status) {
  if (length(status) != 1L || is.na(status)) {
    return("acpr_error_agent")
  }
  status <- as.integer(status)
  switch(
    as.character(status),
    "1" = "acpr_error_agent",
    "2" = "acpr_error_usage",
    "3" = "acpr_error_timeout",
    "4" = "acpr_error_no_session",
    "5" = "acpr_error_permission_denied",
    "130" = "acpr_error_interrupted",
    "acpr_error_agent"
  )
}

acpr_extract_stdout_error <- function(stdout) {
  if (!is.character(stdout) || length(stdout) == 0L) {
    return("")
  }
  events <- parse_acp_ndjson(stdout)
  msgs <- vapply(
    events,
    function(ev) {
      if (identical(ev$type, "error") && is.character(ev$text) && length(ev$text) == 1L && nzchar(ev$text)) {
        ev$text
      } else {
        ""
      }
    },
    character(1)
  )
  msgs <- msgs[nzchar(msgs)]
  if (length(msgs) > 0L) {
    return(paste(unique(msgs), collapse = "\n"))
  }
  ""
}

acpr_abort_exit_code <- function(status,
                                 stderr = "",
                                 stdout = "",
                                 cmd = "acpx",
                                 call = rlang::caller_env()) {
  status <- if (length(status) == 1L && !is.na(status)) as.integer(status) else 1L
  cls <- acpr_exit_code_class(status)

  stderr_txt <- if (is.character(stderr) && length(stderr) > 0L) {
    trimws(paste(stderr[!is.na(stderr)], collapse = "\n"))
  } else {
    ""
  }
  stdout_err <- acpr_extract_stdout_error(stdout)
  detail <- paste(unique(c(stderr_txt, stdout_err)[nzchar(c(stderr_txt, stdout_err))]), collapse = "\n")

  summary <- switch(
    cls,
    acpr_error_usage = "{.code {cmd}} rejected the arguments (exit code 2).",
    acpr_error_timeout = "{.code {cmd}} timed out before the agent finished (exit code 3).",
    acpr_error_no_session = "No active {.code {cmd}} session was found for this directory (exit code 4).",
    acpr_error_permission_denied = "All agent permission requests were denied (exit code 5).",
    acpr_error_interrupted = "{.code {cmd}} was interrupted (exit code 130).",
    "{.code {cmd}} failed with exit code {status}."
  )

  hint <- switch(
    cls,
    acpr_error_usage = "Check the agent name, model, and options passed to {.pkg acpr}.",
    acpr_error_timeout = "Increase {.arg timeout} or retry with a smaller prompt.",
    acpr_error_no_session = "Omit {.arg resume} to start a fresh session, or create one with {.code acpx}.",
    acpr_error_permission_denied = "Pass {.code permissions = \"approve-reads\"} or {.code \"approve-all\"} if you want to allow tools.",
    acpr_error_interrupted = "Re-run the command if the interruption was unintentional.",
    "Run {.fn acp_sitrep} to verify that {.code acpx} and your agent CLI are installed and logged in."
  )

  bullets <- c(summary)
  if (nzchar(detail)) {
    bullets <- c(bullets, x = "{detail}")
  }
  bullets <- c(bullets, i = hint)

  acpr_abort(bullets, class = cls, call = call)
}
