#' List models advertised by an `acpx` agent
#'
#' Queries the agent's ACP adapter through the local `acpr` bridge and returns
#' the models it advertises.
#'
#' @param agent Agent name (for example `"codex"`, `"antigravity"`, `"claude"`,
#'   `"gemini"`), or an `AsIs` custom command (via `I("...")` or
#'   `I(c("node", ...))`).
#' @param ... Must be empty; reserved for future extensions.
#' @param cwd Optional working directory for inspection. `NULL` (default) uses
#'   a temporary empty directory.
#'
#' @return A `data.frame` with columns `id` and `name`.
#' @examples
#' \dontrun{
#' if (acp_available("codex")) {
#'   models_acp("codex")
#' }
#' }
#' @export
models_acp <- function(agent = "claude", ..., cwd = NULL) {
  rlang::check_dots_empty()

  if (inherits(agent, "AsIs")) {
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

  if (is.null(cwd)) {
    cwd <- tempfile("acpr-models-")
    dir.create(cwd, recursive = TRUE, showWarnings = FALSE)
    on.exit(unlink(cwd, recursive = TRUE), add = TRUE)
  } else {
    if (!is.character(cwd) || length(cwd) != 1L || is.na(cwd) || !dir.exists(cwd)) {
      acpr_abort("{.arg cwd} must be an existing directory: {.path {cwd}}.", class = "acpr_error_usage")
    }
    cwd <- normalizePath(cwd, mustWork = TRUE)
  }

  query <- list(
    agent = agent_name,
    cwd = cwd
  )
  if (!is.null(agent_cmd)) {
    query$agentCommand <- if (length(agent_cmd) == 1L) {
      agent_cmd
    } else {
      jsonlite::toJSON(as.list(agent_cmd), auto_unbox = TRUE)
    }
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
