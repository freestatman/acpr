#' Situation report for `acpr`
#'
#' Checks your local environment for Node.js, `acpx`, and first-class agent
#' CLIs, printing actionable next steps for anything missing or out of date.
#'
#' @return Invisibly returns an `"acpr_sitrep"` list with elements `node`,
#'   `acpx`, and `agents`.
#' @examples
#' \dontrun{
#' acp_sitrep()
#' }
#' @export
acp_sitrep <- function() {
  min_node <- acp_min_node_version()
  node_path <- acp_node_path()
  node_ver <- acp_node_version(node_path)
  node_ok <- !is.null(node_ver) && node_ver >= numeric_version(min_node)

  acpx_bin <- acp_path(error = FALSE)
  acpx_installed <- !is.null(acpx_bin) && nzchar(acpx_bin)
  acpx_ver <- if (acpx_installed && node_ok) {
    tryCatch(acp_version(), error = function(e) NULL)
  } else {
    NULL
  }
  supported <- acp_supported_version()
  acpx_match <- !is.null(acpx_ver) && identical(acpx_ver, supported)

  agents <- acp_agents()
  tier1 <- agents[agents$tier == 1L, , drop = FALSE]

  cli::cli_h1("acpr situation report")

  cli::cli_h2("Runtime")
  if (node_ok) {
    cli::cli_alert_success("Node.js {node_ver} ({.path {node_path}})")
  } else if (!nzchar(node_path)) {
    cli::cli_alert_danger("Node.js not found on {.envvar PATH} (need >= {min_node}).")
    cli::cli_alert_info("Install Node.js from {.url https://nodejs.org}.")
  } else {
    cli::cli_alert_danger("Node.js {node_ver %||% 'unknown'} is older than {min_node} ({.path {node_path}}).")
    cli::cli_alert_info("Upgrade Node.js from {.url https://nodejs.org}.")
  }

  if (acpx_installed) {
    if (acpx_match) {
      cli::cli_alert_success("acpx {acpx_ver} ({.path {acpx_bin}})")
    } else {
      cli::cli_alert_warning(
        "acpx {acpx_ver %||% 'unknown'} found at {.path {acpx_bin}}, expected {supported}."
      )
      cli::cli_alert_info("Run {.fn acp_install} to install the tested version ({supported}).")
    }
  } else {
    cli::cli_alert_danger("acpx not found.")
    cli::cli_alert_info("Run {.fn acp_install} to install acpx {supported}.")
  }

  bridge <- acp_bridge_status()
  if (isTRUE(bridge$running)) {
    cli::cli_alert_success(
      "Local bridge running on {.url {bridge$url}} (PID {bridge$pid}, {bridge$conversations} conversation{?s})"
    )
  } else {
    cli::cli_alert_info("Local bridge not running (starts lazily on first {.fn chat_acp} call)")
  }

  cli::cli_h2("First-class agents")
  for (i in seq_len(nrow(tier1))) {
    nm <- tier1$name[[i]]
    cmd <- tier1$command[[i]]
    if (isTRUE(tier1$installed[[i]])) {
      cli::cli_alert_success("{nm} ({.code {cmd}} found on PATH)")
    } else {
      cli::cli_alert_info("{nm} ({.code {cmd}} not found on PATH)")
    }
  }

  invisible(structure(
    list(
      node = list(path = node_path, version = node_ver, ok = node_ok),
      acpx = list(
        path = acpx_bin,
        version = acpx_ver,
        supported = supported,
        installed = acpx_installed,
        matches_supported = acpx_match
      ),
      agents = agents
    ),
    class = "acpr_sitrep"
  ))
}
