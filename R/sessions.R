acp_session_run <- function(agent, subargs, cwd = ".", call = rlang::caller_env()) {
  if (!is.character(agent) || length(agent) != 1L || is.na(agent) || !nzchar(agent)) {
    acpr_abort("{.arg agent} must be a non-empty character scalar.", class = "acpr_error_usage", call = call)
  }
  if (!is.character(cwd) || length(cwd) != 1L || is.na(cwd) || !dir.exists(cwd)) {
    acpr_abort("{.arg cwd} must be an existing directory: {.path {cwd}}.", class = "acpr_error_usage", call = call)
  }
  cwd <- normalizePath(cwd, mustWork = TRUE)

  args <- c("--format", "json", "--cwd", cwd)
  if (inherits(agent, "AsIs")) {
    args <- c(args, "--agent", unclass(agent), "sessions", subargs)
  } else {
    args <- c(args, agent, "sessions", subargs)
  }

  res <- acpx_run(args = args, cwd = cwd, call = call)
  txt <- trimws(res$stdout)
  if (!nzchar(txt)) {
    return(list())
  }
  jsonlite::fromJSON(txt, simplifyVector = FALSE)
}

#' Manage persistent `acpx` sessions
#'
#' Thin wrappers around `acpx <agent> sessions ...` for listing, creating,
#' closing, and inspecting local persistent sessions.
#'
#' @param agent Agent name (for example `"claude"`, `"codex"`), or an `AsIs`
#'   raw command via `I("...")`.
#' @param name Optional named session identifier within `cwd`.
#' @param cwd Directory scoping the session. Defaults to `"."`.
#' @param limit Maximum number of history entries to return (positive integer).
#'
#' @return Parsed JSON response from `acpx` as a list. `acp_session_close()`
#'   returns its result invisibly.
#' @name acp_sessions
#' @export
acp_sessions <- function(agent = "claude", cwd = ".") {
  if (!is.character(cwd) || length(cwd) != 1L || is.na(cwd) || !dir.exists(cwd)) {
    acpr_abort("{.arg cwd} must be an existing directory: {.path {cwd}}.", class = "acpr_error_usage")
  }
  norm_cwd <- normalizePath(cwd, mustWork = TRUE)
  acp_session_run(agent, c("list", "--local", "--filter-cwd", norm_cwd), cwd = norm_cwd)
}

#' @rdname acp_sessions
#' @export
acp_session_new <- function(agent = "claude", name = NULL, cwd = ".") {
  subargs <- "new"
  if (!is.null(name)) {
    if (!is.character(name) || length(name) != 1L || is.na(name) || !nzchar(name)) {
      acpr_abort("{.arg name} must be `NULL` or a non-empty character scalar.", class = "acpr_error_usage")
    }
    subargs <- c(subargs, "--name", name)
  }
  acp_session_run(agent, subargs, cwd = cwd)
}

#' @rdname acp_sessions
#' @export
acp_session_close <- function(agent = "claude", name = NULL, cwd = ".") {
  subargs <- "close"
  if (!is.null(name)) {
    if (!is.character(name) || length(name) != 1L || is.na(name) || !nzchar(name)) {
      acpr_abort("{.arg name} must be `NULL` or a non-empty character scalar.", class = "acpr_error_usage")
    }
    subargs <- c(subargs, name)
  }
  invisible(acp_session_run(agent, subargs, cwd = cwd))
}

#' @rdname acp_sessions
#' @export
acp_session_history <- function(agent = "claude", name = NULL, cwd = ".", limit = 20L) {
  if (!is.numeric(limit) || length(limit) != 1L || is.na(limit) || !is.finite(limit) || limit < 1 || limit != trunc(limit)) {
    acpr_abort("{.arg limit} must be a positive integer.", class = "acpr_error_usage")
  }
  subargs <- "history"
  if (!is.null(name)) {
    if (!is.character(name) || length(name) != 1L || is.na(name) || !nzchar(name)) {
      acpr_abort("{.arg name} must be `NULL` or a non-empty character scalar.", class = "acpr_error_usage")
    }
    subargs <- c(subargs, name)
  }
  subargs <- c(subargs, "--limit", as.character(as.integer(limit)))
  acp_session_run(agent, subargs, cwd = cwd)
}
