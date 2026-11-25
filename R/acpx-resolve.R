acp_min_node_version <- function() {
  "22.13.0"
}

acp_managed_dir <- function() {
  file.path(tools::R_user_dir("acpr", "data"), "acpx")
}

acp_managed_bin <- function() {
  bin <- if (.Platform$OS.type == "windows") "acpx.cmd" else "acpx"
  path <- file.path(acp_managed_dir(), "node_modules", ".bin", bin)
  if (file.exists(path)) path else ""
}

acp_which <- function(cmd) {
  unname(Sys.which(cmd))
}

acp_node_path <- function() {
  acp_which("node")
}

acp_node_version <- function(node = acp_node_path()) {
  if (!is.character(node) || length(node) != 1L || !nzchar(node)) {
    return(NULL)
  }
  res <- tryCatch(
    processx::run(node, "--version", error_on_status = FALSE, timeout = 5),
    error = function(e) NULL
  )
  if (is.null(res) || res$status != 0L) {
    return(NULL)
  }
  ver_str <- sub("^v", "", trimws(res$stdout))
  tryCatch(numeric_version(ver_str), error = function(e) NULL)
}

check_node_version <- function(min = acp_min_node_version(),
                               node = acp_node_path(),
                               call = rlang::caller_env()) {
  if (!is.character(node) || length(node) != 1L || !nzchar(node)) {
    acpr_abort(
      c(
        "Node.js (>= {min}) is required by {.pkg acpr} but was not found on {.envvar PATH}.",
        i = "Install Node.js from {.url https://nodejs.org} and restart R."
      ),
      class = "acpr_error_node_version",
      call = call
    )
  }

  ver <- acp_node_version(node)
  if (is.null(ver)) {
    acpr_abort(
      c(
        "Could not determine Node.js version from {.path {node}}.",
        i = "Ensure Node.js (>= {min}) is installed and executable."
      ),
      class = "acpr_error_node_version",
      call = call
    )
  }

  if (ver < numeric_version(min)) {
    acpr_abort(
      c(
        "Node.js {ver} is too old; {.code acpx} requires Node.js >= {min}.",
        i = "Upgrade Node.js from {.url https://nodejs.org} and restart R."
      ),
      class = "acpr_error_node_version",
      call = call
    )
  }

  ver
}

acp_path <- function(error = TRUE, call = rlang::caller_env()) {
  candidates <- c(
    getOption("acpr.acpx_path", default = ""),
    Sys.getenv("ACPR_ACPX", unset = ""),
    acp_managed_bin(),
    acp_which("acpx")
  )

  for (cand in candidates) {
    if (is.character(cand) && length(cand) == 1L && nzchar(cand) && file.exists(cand)) {
      return(cand)
    }
  }

  if (isTRUE(error)) {
    acpr_abort(
      c(
        "Could not find the {.code acpx} CLI.",
        i = "Run {.fn acp_install} to install the tested version ({acp_supported_version()}), or set {.envvar ACPR_ACPX}."
      ),
      class = "acpr_error_not_installed",
      call = call
    )
  }

  NULL
}

#' Installed `acpx` version
#'
#' Returns the version reported by the resolved `acpx` executable.
#'
#' @return A character scalar version string.
#' @export
acp_version <- function() {
  check_node_version()
  bin <- acp_path(error = TRUE)
  res <- processx::run(bin, "--version", error_on_status = FALSE, timeout = 10)
  if (res$status != 0L) {
    acpr_abort_exit_code(res$status, stderr = res$stderr, cmd = "acpx")
  }
  trimws(res$stdout)
}
