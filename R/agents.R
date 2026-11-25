#' List supported ACP agents
#'
#' Returns a data frame of agents known to `acpr`, their support tier (`1` for
#' first-class documented and tested agents, `2` for best-effort agents
#' supported through `acpx`), the CLI command checked on `PATH`, and whether
#' that CLI is currently installed locally.
#'
#' @return A `data.frame` with columns `name`, `tier`, `command`, and
#'   `installed`.
#' @export
acp_agents <- function() {
  registry <- data.frame(
    name = c(
      "claude", "codex", "gemini", "copilot", "opencode", "qwen", "pi",
      "cursor", "openclaw", "kiro", "kilocode", "mux"
    ),
    tier = c(
      1L, 1L, 1L, 1L, 1L, 1L, 1L,
      2L, 2L, 2L, 2L, 2L
    ),
    command = c(
      "claude", "codex", "gemini", "copilot", "opencode", "qwen", "pi",
      "cursor-agent", "openclaw", "kiro-cli", "kilocode", "mux"
    ),
    stringsAsFactors = FALSE
  )

  registry$installed <- vapply(
    registry$command,
    function(cmd) nzchar(acp_which(cmd)),
    logical(1)
  )

  registry
}
