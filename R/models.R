#' List models advertised by an `acpx` agent
#'
#' Queries the agent's ACP adapter through the local `acpr` bridge and returns
#' the models it advertises.
#'
#' @param agent Agent name (for example `"claude"`, `"codex"`, `"gemini"`).
#' @param cwd Optional working directory for inspection. Defaults to `"."`.
#'
#' @return A `data.frame` with columns `id` and `name`.
#' @export
models_acp <- function(agent = "claude", cwd = ".") {
  if (!is.character(agent) || length(agent) != 1L || is.na(agent) || !nzchar(agent)) {
    acpr_abort("{.arg agent} must be a non-empty character scalar.", class = "acpr_error_usage")
  }
  if (!is.character(cwd) || length(cwd) != 1L || is.na(cwd) || !dir.exists(cwd)) {
    acpr_abort("{.arg cwd} must be an existing directory: {.path {cwd}}.", class = "acpr_error_usage")
  }

  res <- acp_bridge_request(
    "GET",
    "/v1/models",
    query = list(agent = agent, cwd = normalizePath(cwd, mustWork = TRUE))
  )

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
