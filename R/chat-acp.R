#' Create an `ellmer::Chat` backed by an `acpx` agent
#'
#' Returns an ordinary `ellmer::Chat` object connected to any ACP-compatible
#' subscription agent supported by `acpx` (such as Antigravity via `agy`,
#' Claude Code, Codex, Gemini CLI, GitHub Copilot, OpenCode, Qwen Code, or Pi).
#' Because it returns a real `ellmer::Chat`, it works directly with
#' `shinychat`, `querychat`, `btw`, streaming, and async calls.
#'
#' By default, `chat_acp()` runs in **plain chat** mode: an empty temporary
#' working directory, client filesystem and terminal callbacks off, and
#' `permissions = "deny-all"`. Opt in to project access explicitly with `cwd`
#' and `permissions`.
#'
#' @param agent Agent name (for example `"codex"`, `"antigravity"`, `"claude"`,
#'   `"gemini"`, `"copilot"`, `"opencode"`, `"qwen"`, `"pi"`), or an `AsIs` raw
#'   command (via `I("...")`) or character vector command argv (via
#'   `I(c("node", ...))`). `"agy"` is accepted as an alias for `"antigravity"`.
#' @param system_prompt Optional system prompt string.
#' @param model Optional model identifier advertised by the agent.
#' @param ... Must be empty; reserved for future extensions.
#' @param cwd Working directory for the agent. `NULL` (default) creates an empty
#'   temporary directory scoped to this chat.
#' @param permissions Permission policy passed to `acpx`: `"deny-all"` (default),
#'   `"approve-reads"`, or `"approve-all"`.
#' @param profile Optional path to an isolated per-user credential profile
#'   directory (for example from [acp_profile_dir()]). When `NULL`, uses the
#'   host user's default CLI login.
#' @param resume Optional existing ACP session ID to resume on the agent side
#'   (`resumeSessionId`).
#' @param show_activity If `TRUE`, include short status lines for the agent's
#'   own tool calls in the assistant stream. Defaults to `FALSE`.
#' @param timeout Optional per-turn timeout in seconds.
#' @param echo Passed to [ellmer::chat_openai_compatible()]. Defaults to `NULL`
#'   (uses `ellmer`'s default `"none"`/`"output"` behaviour).
#' @param chat An `ellmer::Chat` created by `chat_acp()`.
#'
#' @return
#' - `chat_acp()` returns an `ellmer::Chat` R6 object.
#' - `acp_chat_close()` closes the backing bridge conversation and returns
#'   `TRUE`/`FALSE` invisibly.
#' @export
chat_acp <- function(agent = "claude",
                     system_prompt = NULL,
                     model = NULL,
                     ...,
                     cwd = NULL,
                     permissions = c("deny-all", "approve-reads", "approve-all"),
                     profile = NULL,
                     resume = NULL,
                     show_activity = FALSE,
                     timeout = NULL,
                     echo = NULL) {
  rlang::check_dots_empty()
  permissions <- rlang::arg_match(permissions)

  is_custom_cmd <- inherits(agent, "AsIs")
  if (is_custom_cmd) {
    agent_cmd <- unclass(agent)
    if (!is.character(agent_cmd) || length(agent_cmd) < 1L || any(is.na(agent_cmd)) || !all(nzchar(agent_cmd))) {
      acpr_abort("{.arg agent} command must be a non-empty character vector.", class = "acpr_error_usage")
    }
    agent_name <- "custom"
  } else {
    if (!is.character(agent) || length(agent) != 1L || is.na(agent) || !nzchar(agent)) {
      acpr_abort("{.arg agent} must be a non-empty character scalar.", class = "acpr_error_usage")
    }
    resolved <- acp_resolve_agent_command(agent)
    agent_name <- resolved$name
    agent_cmd <- resolved$argv
  }

  if (!is.null(system_prompt) && (!is.character(system_prompt) || length(system_prompt) != 1L || is.na(system_prompt))) {
    acpr_abort("{.arg system_prompt} must be `NULL` or a character scalar.", class = "acpr_error_usage")
  }
  if (!is.null(model) && (!is.character(model) || length(model) != 1L || is.na(model) || !nzchar(model))) {
    acpr_abort("{.arg model} must be `NULL` or a non-empty character scalar.", class = "acpr_error_usage")
  }
  if (!is.logical(show_activity) || length(show_activity) != 1L || is.na(show_activity)) {
    acpr_abort("{.arg show_activity} must be {.code TRUE} or {.code FALSE}.", class = "acpr_error_usage")
  }
  if (!is.null(timeout) && (!is.numeric(timeout) || length(timeout) != 1L || is.na(timeout) || !is.finite(timeout) || timeout <= 0)) {
    acpr_abort("{.arg timeout} must be `NULL` or a positive finite number of seconds.", class = "acpr_error_usage")
  }
  if (!is.null(resume) && (!is.character(resume) || length(resume) != 1L || is.na(resume) || !nzchar(resume))) {
    acpr_abort("{.arg resume} must be `NULL` or a non-empty character scalar.", class = "acpr_error_usage")
  }

  agent_env <- acp_profile_env(agent_name, profile)
  if (is.null(profile)) {
    acp_warn_if_deployed()
  }

  cwd_is_temp <- is.null(cwd)
  if (cwd_is_temp) {
    cwd <- tempfile("acpr-chat-")
    dir.create(cwd, recursive = TRUE, showWarnings = FALSE)
  } else {
    if (!is.character(cwd) || length(cwd) != 1L || is.na(cwd) || !dir.exists(cwd)) {
      acpr_abort("{.arg cwd} must be an existing directory: {.path {cwd}}.", class = "acpr_error_usage")
    }
    cwd <- normalizePath(cwd, mustWork = TRUE)
  }

  fs_enabled <- !identical(permissions, "deny-all")
  terminal_enabled <- identical(permissions, "approve-all")

  if (!cwd_is_temp || !identical(permissions, "deny-all")) {
    cli::cli_inform(c(
      i = "Starting {.code {agent_name}} with {.code permissions = \"{permissions}\"} in {.path {cwd}}."
    ))
  }

  info <- acp_bridge_start()
  conv <- acp_bridge_request(
    "POST",
    "/v1/conversations",
    body = list(
      agent = agent_name,
      agentCommand = if (is.null(agent_cmd)) NULL else if (length(agent_cmd) == 1L) agent_cmd else as.list(agent_cmd),
      agentEnv = if (length(agent_env) == 0L) NULL else as.list(agent_env),
      cwd = cwd,
      cwdIsTemp = cwd_is_temp,
      permissions = permissions,
      fs = fs_enabled,
      terminal = terminal_enabled,
      systemPrompt = system_prompt,
      model = model,
      resumeSessionId = resume,
      showActivity = show_activity,
      timeoutMs = if (is.null(timeout)) NULL else as.integer(round(timeout * 1000))
    )
  )

  acp_register_shiny_cleanup(conv$id)

  conv_token <- conv$token
  chat_args <- list(
    base_url = paste0(info$url, "/v1"),
    name = paste0("acpx/", agent_name),
    system_prompt = system_prompt,
    credentials = function() conv_token,
    model = model %||% agent_name,
    preserve_thinking = TRUE
  )
  if (!is.null(echo)) {
    chat_args$echo <- echo
  }

  chat <- do.call(ellmer::chat_openai_compatible, chat_args)
  attr(chat, "acpr_conversation_id") <- conv$id
  attr(chat, "acpr_agent") <- agent_name
  chat
}

#' @rdname chat_acp
#' @export
acp_chat_close <- function(chat) {
  conv_id <- attr(chat, "acpr_conversation_id")
  if (is.null(conv_id) || !nzchar(conv_id) || !acp_bridge_is_alive()) {
    return(invisible(FALSE))
  }
  res <- tryCatch(
    acp_bridge_request("DELETE", paste0("/v1/conversations/", conv_id)),
    error = function(e) list(deleted = FALSE)
  )
  invisible(isTRUE(res$deleted))
}
