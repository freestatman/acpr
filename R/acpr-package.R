#' @keywords internal
"_PACKAGE"

## usethis namespace: start
#' @importFrom lifecycle deprecated
#' @importFrom rlang %||%
## usethis namespace: end
NULL

#' Supported `acpx` version
#'
#' Returns the pinned version of `acpx` tested with this release of `acpr`.
#'
#' @return A character scalar version string (for example, `"0.22.0"`).
#' @export
acp_supported_version <- function() {
  "0.22.0"
}
