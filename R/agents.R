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
  registry <- acp_agent_registry()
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

acp_agent_registry <- function() {
  data.frame(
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
    if (!is.character(cmd) || !length(cmd) || anyNA(cmd) || !nzchar(cmd[[1L]])) {
      acpr_abort("{.arg agent} requires a non-empty executable and non-missing arguments.",
                 class = "acpr_error_usage")
    }
    return(list(name = "custom", argv = cmd))
  }
  norm <- acp_normalize_agent(agent)
  if (!is.character(norm) || length(norm) != 1L || is.na(norm) || !nzchar(norm)) {
    acpr_abort("{.arg agent} must be a non-empty character scalar.", class = "acpr_error_usage")
  }

  if (identical(norm, "antigravity")) {
    agy_bin <- acp_which("agy")
    if (nzchar(agy_bin)) {
      return(list(name = "antigravity", argv = c(agy_bin, "acp", "--stdio")))
    }
    return(list(name = "antigravity", argv = NULL))
  }

  list(name = norm, argv = NULL)
}

acp_resolve_bridge_agent <- function(agent) {
  if (inherits(agent, "AsIs") && is.list(agent)) {
    if (length(agent) != 1L || !is.character(agent[[1L]]) || length(agent[[1L]]) != 1L ||
        is.na(agent[[1L]]) || !nzchar(agent[[1L]])) {
      acpr_abort("Use {.code I(list(executable))} for one executable or {.code I(c(executable, args))} for argv.",
                 class = "acpr_error_usage")
    }
    return(list(name = "custom", argv = list(unname(agent[[1L]]))))
  }
  if (!inherits(agent, "AsIs") && is.character(agent) && length(agent) == 1L && !is.na(agent)) {
    canonical <- chartr("ABCDEFGHIJKLMNOPQRSTUVWXYZ", "abcdefghijklmnopqrstuvwxyz",
                        trimws(as.character(agent), whitespace = "[\\h\\v\uFEFF]"))
    if (!nzchar(canonical)) {
      acpr_abort("{.arg agent} must be a non-empty character scalar.", class = "acpr_error_usage")
    }
    canonical <- acp_normalize_agent(canonical)
    if (canonical %in% acp_agent_registry()$name) agent <- canonical
  }
  resolved <- acp_resolve_agent_command(agent)
  command <- unname(resolved$argv)
  resolved$argv <- if (length(command) > 1L) as.list(command) else command
  resolved
}

acp_bridge_profile_env <- function(agent, profile) {
  if (!is.null(profile) && !agent %in% c("codex", "claude")) {
    acpr_abort("An isolated {.arg profile} is supported for Codex and Claude Code subscription sign-ins.",
               class = "acpr_error_unsupported")
  }
  acp_profile_env(agent, profile)
}
