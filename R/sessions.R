acp_session_cli_run <- function(agent, cmd_args, cwd = ".", env = NULL, call = rlang::caller_env()) {
  if (!is.character(agent) || length(agent) != 1L || is.na(agent) || !nzchar(agent)) {
    acpr_abort("{.arg agent} must be a non-empty character scalar.", class = "acpr_error_usage", call = call)
  }
  if (!is.character(cwd) || length(cwd) != 1L || is.na(cwd) || !dir.exists(cwd)) {
    acpr_abort("{.arg cwd} must be an existing directory: {.path {cwd}}.", class = "acpr_error_usage", call = call)
  }
  cwd <- normalizePath(cwd, mustWork = TRUE)

  resolved <- acp_resolve_agent_command(agent)
  args <- c("--format", "json", "--cwd", cwd)
  if (inherits(agent, "AsIs")) {
    args <- c(args, "--agent", unclass(agent), cmd_args)
  } else if (!is.null(resolved$argv)) {
    args <- c(args, "--agent", paste(shQuote(resolved$argv), collapse = " "), cmd_args)
  } else {
    args <- c(args, resolved$name, cmd_args)
  }

  acpx_run(args = args, cwd = cwd, env = env, call = call)
}

acp_session_run <- function(agent, subargs, cwd = ".", call = rlang::caller_env()) {
  res <- acp_session_cli_run(agent, c("sessions", subargs), cwd = cwd, call = call)
  txt <- trimws(res$stdout)
  if (!nzchar(txt)) {
    return(list())
  }
  jsonlite::fromJSON(txt, simplifyVector = FALSE)
}

acp_check_session_name <- function(name, call = rlang::caller_env()) {
  if (!is.null(name) && (!is.character(name) || length(name) != 1L || is.na(name) || !nzchar(name))) {
    acpr_abort("{.arg name} must be `NULL` or a non-empty character scalar.", class = "acpr_error_usage", call = call)
  }
}

#' Manage persistent `acpx` sessions
#'
#' Thin wrappers around `acpx <agent> sessions ...`, `status`, `cancel`, and
#' `prompt` for listing, creating, ensuring/resuming, prompting, checking
#' status, cancelling, closing, and inspecting local persistent sessions.
#'
#' @param agent Agent name (for example `"codex"`, `"antigravity"`, `"claude"`),
#'   or an `AsIs` raw command via `I("...")`.
#' @param prompt Character scalar prompt text for `acp_session_prompt()`.
#' @param ... Must be empty; reserved for future extensions.
#' @param name Optional named session identifier within `cwd`.
#' @param cwd Directory scoping the session. Defaults to `"."`.
#' @param limit Maximum number of history entries to return (positive integer).
#' @param permissions Permission policy passed to `acpx`: `"deny-all"` (default),
#'   `"approve-reads"`, or `"approve-all"`.
#' @param profile Optional path to an isolated per-user credential profile
#'   directory (for example from [acp_profile_dir()]).
#' @param model Optional model identifier passed via `--model`.
#' @param timeout Optional timeout in seconds passed via `--timeout`.
#' @param no_wait If `TRUE`, enqueue the prompt and return immediately when
#'   another turn is already running (`--no-wait`).
#'
#' @return Parsed JSON response from `acpx` as a list. `acp_session_close()`
#'   returns its result invisibly. `acp_session_prompt()` returns the
#'   concatenated assistant response text as a character scalar.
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
  acp_check_session_name(name)
  subargs <- if (is.null(name)) "new" else c("new", "--name", name)
  acp_session_run(agent, subargs, cwd = cwd)
}

#' @rdname acp_sessions
#' @export
acp_session_ensure <- function(agent = "claude", name = NULL, cwd = ".") {
  acp_check_session_name(name)
  subargs <- if (is.null(name)) "ensure" else c("ensure", "--name", name)
  acp_session_run(agent, subargs, cwd = cwd)
}

#' @rdname acp_sessions
#' @export
acp_session_status <- function(agent = "claude", name = NULL, cwd = ".") {
  acp_check_session_name(name)
  cmd_args <- if (is.null(name)) "status" else c("status", "-s", name)
  res <- acp_session_cli_run(agent, cmd_args, cwd = cwd)
  txt <- trimws(res$stdout)
  if (!nzchar(txt)) list() else jsonlite::fromJSON(txt, simplifyVector = FALSE)
}

#' @rdname acp_sessions
#' @export
acp_session_cancel <- function(agent = "claude", name = NULL, cwd = ".") {
  acp_check_session_name(name)
  cmd_args <- if (is.null(name)) "cancel" else c("cancel", "-s", name)
  res <- acp_session_cli_run(agent, cmd_args, cwd = cwd)
  txt <- trimws(res$stdout)
  if (!nzchar(txt)) list() else jsonlite::fromJSON(txt, simplifyVector = FALSE)
}

#' @rdname acp_sessions
#' @export
acp_session_close <- function(agent = "claude", name = NULL, cwd = ".") {
  acp_check_session_name(name)
  subargs <- if (is.null(name)) "close" else c("close", name)
  invisible(acp_session_run(agent, subargs, cwd = cwd))
}

#' @rdname acp_sessions
#' @export
acp_session_history <- function(agent = "claude", name = NULL, cwd = ".", limit = 20L) {
  if (!is.numeric(limit) || length(limit) != 1L || is.na(limit) || !is.finite(limit) || limit < 1 || limit != trunc(limit)) {
    acpr_abort("{.arg limit} must be a positive integer.", class = "acpr_error_usage")
  }
  acp_check_session_name(name)
  subargs <- c("history", if (!is.null(name)) name, "--limit", as.character(as.integer(limit)))
  acp_session_run(agent, subargs, cwd = cwd)
}

#' @rdname acp_sessions
#' @export
acp_session_prompt <- function(prompt,
                               agent = "claude",
                               ...,
                               name = NULL,
                               cwd = ".",
                               permissions = c("deny-all", "approve-reads", "approve-all"),
                               profile = NULL,
                               model = NULL,
                               timeout = NULL,
                               no_wait = FALSE) {
  rlang::check_dots_empty()
  permissions <- rlang::arg_match(permissions)
  acp_check_session_name(name)

  if (!is.character(prompt) || length(prompt) != 1L || is.na(prompt) || !nzchar(trimws(prompt))) {
    acpr_abort("{.arg prompt} must be a non-empty character scalar.", class = "acpr_error_usage")
  }
  if (!is.character(agent) || length(agent) != 1L || is.na(agent) || !nzchar(agent)) {
    acpr_abort("{.arg agent} must be a non-empty character scalar.", class = "acpr_error_usage")
  }
  if (!is.character(cwd) || length(cwd) != 1L || is.na(cwd) || !dir.exists(cwd)) {
    acpr_abort("{.arg cwd} must be an existing directory: {.path {cwd}}.", class = "acpr_error_usage")
  }
  if (!is.null(model) && (!is.character(model) || length(model) != 1L || is.na(model) || !nzchar(model))) {
    acpr_abort("{.arg model} must be `NULL` or a non-empty character scalar.", class = "acpr_error_usage")
  }
  if (!is.null(timeout) && (!is.numeric(timeout) || length(timeout) != 1L || is.na(timeout) || !is.finite(timeout) || timeout <= 0)) {
    acpr_abort("{.arg timeout} must be `NULL` or a positive finite number of seconds.", class = "acpr_error_usage")
  }
  if (!is.logical(no_wait) || length(no_wait) != 1L || is.na(no_wait)) {
    acpr_abort("{.arg no_wait} must be {.code TRUE} or {.code FALSE}.", class = "acpr_error_usage")
  }

  cwd <- normalizePath(cwd, mustWork = TRUE)
  resolved <- acp_resolve_agent_command(agent)
  args <- c(
    "--format", "json",
    "--json-strict",
    "--cwd", cwd,
    acp_permission_args(permissions, cwd_is_temp = FALSE)
  )
  if (!is.null(model)) {
    args <- c(args, "--model", model)
  }
  if (!is.null(timeout)) {
    args <- c(args, "--timeout", as.character(timeout))
  }

  prompt_args <- c(
    "prompt",
    if (!is.null(name)) c("-s", name),
    if (isTRUE(no_wait)) "--no-wait",
    "--",
    prompt
  )

  if (inherits(agent, "AsIs")) {
    args <- c(args, "--agent", unclass(agent), prompt_args)
  } else if (!is.null(resolved$argv)) {
    args <- c(args, "--agent", paste(shQuote(resolved$argv), collapse = " "), prompt_args)
  } else {
    args <- c(args, resolved$name, prompt_args)
  }

  overlay <- acp_profile_env(resolved$name, profile)
  run_env <- if (length(overlay) > 0L) acp_merged_env(overlay) else NULL

  res <- acpx_run(
    args = args,
    cwd = cwd,
    timeout = if (is.null(timeout)) NULL else timeout + 15,
    env = run_env
  )
  acp_events_text(parse_acp_ndjson(res$stdout))
}
