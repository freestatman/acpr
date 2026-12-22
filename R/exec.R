#' Run a one-shot prompt through `acpx`
#'
#' Executes a stateless one-shot prompt using `acpx ... exec` and returns either
#' the final assistant text (`acp_exec()`) or the parsed ACP JSON-RPC event list
#' (`acp_exec_events()`). Pass an `"acpr_events"` object to [as.data.frame()] to
#' inspect events as a tidy table.
#'
#' By default, `acpr` runs the agent in an empty temporary directory with
#' `permissions = "deny-all"`, client filesystem access off, and terminal access
#' off. Pass an explicit `cwd` and `permissions` to grant project access.
#'
#' @param prompt Character scalar prompt text.
#' @param agent Agent name (for example `"codex"`, `"antigravity"`, `"claude"`,
#'   `"gemini"`, `"copilot"`, `"opencode"`, `"qwen"`, `"pi"`), or an `AsIs` raw
#'   command (via `I("...")`) or character vector argv (via `I(c("node", ...))`).
#'   `"agy"` is accepted as an alias for `"antigravity"`.
#' @param ... Must be empty; reserved for future extensions.
#' @param cwd Working directory for the agent. `NULL` (default) creates an empty
#'   temporary directory that is removed after the call finishes.
#' @param permissions Permission policy passed to `acpx`: `"deny-all"` (default),
#'   `"approve-reads"`, or `"approve-all"`.
#' @param model Optional model identifier passed via `--model`.
#' @param timeout Optional timeout in seconds passed via `--timeout`.
#'
#' @return
#' - `acp_exec()` returns a character scalar containing the concatenated
#'   assistant response text.
#' - `acp_exec_events()` returns an `"acpr_events"` list of `"acpr_event"`
#'   objects parsed from `acpx`'s raw ACP NDJSON stream. Use `as.data.frame()`
#'   to coerce it into a data frame with columns `seq`, `type`, `text`,
#'   `tool_title`, `tool_status`, and `stop_reason`.
#' @examples
#' \dontrun{
#' if (acp_available("codex")) {
#'   acp_exec("Explain tidy data in one sentence.", agent = "codex")
#'
#'   ev <- acp_exec_events("Explain ACP in two bullets.", agent = "codex")
#'   as.data.frame(ev)
#' }
#' }
#' @export
acp_exec <- function(prompt,
                     agent = "claude",
                     ...,
                     cwd = NULL,
                     permissions = c("deny-all", "approve-reads", "approve-all"),
                     model = NULL,
                     timeout = NULL) {
  rlang::check_dots_empty()
  events <- acp_exec_events(
    prompt = prompt,
    agent = agent,
    cwd = cwd,
    permissions = permissions,
    model = model,
    timeout = timeout
  )
  acp_events_text(events)
}

#' @rdname acp_exec
#' @export
acp_exec_events <- function(prompt,
                            agent = "claude",
                            ...,
                            cwd = NULL,
                            permissions = c("deny-all", "approve-reads", "approve-all"),
                            model = NULL,
                            timeout = NULL) {
  rlang::check_dots_empty()
  permissions <- rlang::arg_match(permissions)

  if (!is.character(prompt) || length(prompt) != 1L || is.na(prompt) || !nzchar(trimws(prompt))) {
    acpr_abort("{.arg prompt} must be a non-empty character scalar.", class = "acpr_error_usage")
  }
  is_custom_cmd <- inherits(agent, "AsIs")
  if (is_custom_cmd) {
    cmd_vec <- unclass(agent)
    if (!is.character(cmd_vec) || length(cmd_vec) < 1L || any(is.na(cmd_vec)) || !all(nzchar(cmd_vec))) {
      acpr_abort("{.arg agent} command must be a non-empty character vector.", class = "acpr_error_usage")
    }
  } else if (!is.character(agent) || length(agent) != 1L || is.na(agent) || !nzchar(agent)) {
    acpr_abort("{.arg agent} must be a non-empty character scalar.", class = "acpr_error_usage")
  }
  if (!is.null(model) && (!is.character(model) || length(model) != 1L || is.na(model) || !nzchar(model))) {
    acpr_abort("{.arg model} must be `NULL` or a non-empty character scalar.", class = "acpr_error_usage")
  }
  if (!is.null(timeout) && (!is.numeric(timeout) || length(timeout) != 1L || is.na(timeout) || !is.finite(timeout) || timeout <= 0)) {
    acpr_abort("{.arg timeout} must be `NULL` or a positive finite number of seconds.", class = "acpr_error_usage")
  }

  cwd_is_temp <- is.null(cwd)
  if (cwd_is_temp) {
    cwd <- tempfile("acpr-cwd-")
    dir.create(cwd, recursive = TRUE, showWarnings = FALSE)
    on.exit(unlink(cwd, recursive = TRUE), add = TRUE)
  } else {
    if (!is.character(cwd) || length(cwd) != 1L || is.na(cwd) || !dir.exists(cwd)) {
      acpr_abort("{.arg cwd} must be an existing directory: {.path {cwd}}.", class = "acpr_error_usage")
    }
    cwd <- normalizePath(cwd, mustWork = TRUE)
  }

  args <- c(
    "--format", "json",
    "--json-strict",
    "--cwd", cwd,
    acp_permission_args(permissions, cwd_is_temp = cwd_is_temp)
  )

  if (!is.null(model)) {
    args <- c(args, "--model", model)
  }
  if (!is.null(timeout)) {
    args <- c(args, "--timeout", as.character(timeout))
  }

  resolved <- acp_resolve_agent_command(agent)
  if (is_custom_cmd) {
    cmd_vec <- unclass(agent)
    if (length(cmd_vec) > 1L) {
      if (cwd_is_temp) {
        cfg <- list(agents = list(custom = list(argv = as.list(cmd_vec))))
        jsonlite::write_json(cfg, file.path(cwd, ".acpxrc.json"), auto_unbox = TRUE)
        args <- c(args, "custom", "exec", "--", prompt)
      } else {
        args <- c(args, "--agent", paste(shQuote(cmd_vec), collapse = " "), "exec", "--", prompt)
      }
    } else {
      args <- c(args, "--agent", cmd_vec, "exec", "--", prompt)
    }
  } else if (!is.null(resolved$argv)) {
    if (cwd_is_temp) {
      cfg <- list(agents = stats::setNames(list(list(argv = as.list(resolved$argv))), resolved$name))
      jsonlite::write_json(cfg, file.path(cwd, ".acpxrc.json"), auto_unbox = TRUE)
      args <- c(args, resolved$name, "exec", "--", prompt)
    } else {
      args <- c(args, "--agent", paste(shQuote(resolved$argv), collapse = " "), "exec", "--", prompt)
    }
  } else {
    args <- c(args, resolved$name, "exec", "--", prompt)
  }

  res <- acpx_run(
    args = args,
    cwd = cwd,
    timeout = if (is.null(timeout)) NULL else timeout + 15
  )
  parse_acp_ndjson(res$stdout)
}
