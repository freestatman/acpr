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
      "antigravity", "claude", "codex", "gemini", "copilot", "opencode", "qwen", "pi",
      "cursor", "openclaw", "kiro", "kilocode", "mux"
    ),
    tier = c(
      1L, 1L, 1L, 1L, 1L, 1L, 1L, 1L,
      2L, 2L, 2L, 2L, 2L
    ),
    command = c(
      "agy", "claude", "codex", "gemini", "copilot", "opencode", "qwen", "pi",
      "cursor-agent", "openclaw", "kiro-cli-chat", "kilo", "mux"
    ),
    stringsAsFactors = FALSE
  )

  registry$installed <- vapply(
    seq_len(nrow(registry)),
    function(i) {
      nm <- registry$name[[i]]
      cmd <- registry$command[[i]]
      if (identical(nm, "antigravity")) {
        nzchar(acp_which("agy")) || nzchar(acp_which("agy_acp_server.par"))
      } else {
        nzchar(acp_which(cmd))
      }
    },
    logical(1)
  )

  registry
}

acp_normalize_agent <- function(agent) {
  if (inherits(agent, "AsIs")) {
    return(agent)
  }
  if (identical(agent, "agy")) {
    return("antigravity")
  }
  agent
}

acp_resolve_agent_command <- function(agent) {
  if (inherits(agent, "AsIs")) {
    cmd <- unclass(agent)
    if (!is.character(cmd) || !length(cmd) || anyNA(cmd) || !all(nzchar(cmd))) {
      acpr_abort("{.arg agent} command must be a non-empty character vector.", class = "acpr_error_usage")
    }
    return(list(name = "custom", argv = cmd))
  }
  if (!is.character(agent) || length(agent) != 1L || is.na(agent) || !nzchar(agent)) {
    acpr_abort("{.arg agent} must be a non-empty character scalar.", class = "acpr_error_usage")
  }

  norm <- acp_normalize_agent(agent)
  if (identical(norm, "antigravity")) {
    agy_bin <- acp_which("agy")
    if (nzchar(agy_bin)) {
      return(list(name = "antigravity", argv = c(agy_bin, "acp", "--stdio")))
    }
    return(list(name = "antigravity", argv = NULL))
  }

  list(name = norm, argv = NULL)
}

acp_wire_command <- function(command) {
  if (length(command) > 1L) as.list(unname(command)) else unname(command)
}

acp_bridge_profile_env <- function(agent, profile) {
  if (identical(agent, "custom") && !is.null(profile)) {
    acpr_abort("An isolated {.arg profile} requires a named agent. Custom adapter commands have no known credential location.",
               class = "acpr_error_unsupported")
  }
  acp_profile_env(agent, profile)
}
