#' List models advertised by an `acpx` agent
#'
#' Queries the agent's ACP adapter through the local `acpr` bridge and returns
#' the models it advertises.
#'
#' @inheritParams chat_acp
#' @param agent Agent name or command as in [chat_acp()]. On Windows, simple
#'   scalar commands supplied via `I("...")` are split on whitespace. Use
#'   explicit argv for paths or arguments containing spaces.
#' @param cwd Optional working directory for inspection. Defaults to `"."`.
#' @param profile Optional path to an isolated per-user credential profile
#'   directory (for example from [acp_profile_dir()]) for a Codex subscription
#'   sign-in. The bridge blocks inherited authentication and routing overrides
#'   and rejects conflicting protected acpx grants. It rejects explicit Claude
#'   Code profiles because it cannot verify the effect of project and managed
#'   settings before launch.
#'
#' @return A `data.frame` with columns `id` and `name`.
#' @export
models_acp <- function(agent = "claude", cwd = ".", profile = NULL) {
  resolved <- acp_resolve_bridge_agent(agent, profile)
  if (!is.character(cwd) || length(cwd) != 1L || is.na(cwd) || !dir.exists(cwd)) {
    acpr_abort("{.arg cwd} must be an existing directory: {.path {cwd}}.", class = "acpr_error_usage")
  }

  query <- list(
    agent = resolved$name,
    cwd = normalizePath(cwd, mustWork = TRUE)
  )
  if (!is.null(resolved$argv)) {
    query$agentCommand <- jsonlite::toJSON(resolved$argv, auto_unbox = TRUE)
  }
  overlay <- acp_bridge_profile_env(resolved$name, profile)
  if (length(overlay) > 0L) {
    query$agentEnv <- jsonlite::toJSON(as.list(overlay), auto_unbox = TRUE)
  }

  res <- acp_bridge_request("GET", "/v1/models", query = query)

  items <- res$data %||% list()
  if (length(items) == 0L) {
    return(data.frame(id = character(), name = character(), stringsAsFactors = FALSE))
  }

  data.frame(
    id = vapply(items, function(x) as.character(x$id %||% ""), character(1)),
    name = vapply(items, function(x) as.character(x$name %||% x$id %||% ""), character(1)),
    stringsAsFactors = FALSE
  )
}
