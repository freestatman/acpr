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

acpr_abort_exit_code <- function(status,
                                 stderr = "",
                                 cmd = "acpx",
                                 call = rlang::caller_env()) {
  status <- as.integer(status)
  cls <- acpr_exit_code_class(status)
  detail <- trimws(paste(stderr, collapse = "\n"))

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
    acpr_error_no_session = "Create a session first with {.fn acp_session_new}.",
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
