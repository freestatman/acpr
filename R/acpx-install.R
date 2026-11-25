#' Install `acpx` for `acpr`
#'
#' Installs the tested version of the `acpx` CLI into `acpr`'s user data
#' directory using `npm`. Requires Node.js >= 22.13.0 and `npm` on `PATH`.
#'
#' @param version Version of `acpx` to install. Defaults to
#'   [acp_supported_version()].
#' @param force If `TRUE`, reinstall even if `acpx` is already installed in the
#'   managed directory.
#'
#' @return The path to the installed `acpx` executable, invisibly.
#' @export
acp_install <- function(version = acp_supported_version(), force = FALSE) {
  check_node_version()

  if (!is.character(version) || length(version) != 1L || is.na(version) || !nzchar(version)) {
    acpr_abort("{.arg version} must be a non-empty character scalar.", class = "acpr_error_usage")
  }
  if (!is.logical(force) || length(force) != 1L || is.na(force)) {
    acpr_abort("{.arg force} must be {.code TRUE} or {.code FALSE}.", class = "acpr_error_usage")
  }

  existing <- acp_managed_bin()
  if (nzchar(existing) && !isTRUE(force)) {
    cli::cli_inform(c(
      v = "{.code acpx} is already installed at {.path {existing}}.",
      i = "Pass {.code force = TRUE} to reinstall."
    ))
    return(invisible(existing))
  }

  npm <- acp_which("npm")
  if (!nzchar(npm)) {
    acpr_abort(
      c(
        "{.code npm} was not found on {.envvar PATH}.",
        i = "Install Node.js (>= {acp_min_node_version()}) with {.code npm} from {.url https://nodejs.org}."
      ),
      class = "acpr_error_not_installed"
    )
  }

  dir <- acp_managed_dir()
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  pkg_spec <- paste0("acpx@", version)

  cli::cli_inform("Installing {.code {pkg_spec}} into {.path {dir}}...")
  res <- processx::run(
    npm,
    c("install", "--no-audit", "--no-fund", "--prefix", dir, pkg_spec),
    error_on_status = FALSE
  )

  if (res$status != 0L) {
    acpr_abort(
      c(
        "Failed to install {.code {pkg_spec}} with {.code npm}.",
        x = "{trimws(res$stderr)}",
        i = "Check your network connection and {.code npm} configuration."
      ),
      class = "acpr_error_not_installed"
    )
  }

  bin <- acp_managed_bin()
  if (!nzchar(bin)) {
    acpr_abort(
      "Installation finished, but the {.code acpx} binary was not found in {.path {dir}}.",
      class = "acpr_error_not_installed"
    )
  }

  cli::cli_alert_success("Installed {.code {pkg_spec}} at {.path {bin}}.")
  invisible(bin)
}
