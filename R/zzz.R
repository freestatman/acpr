.onUnload <- function(libpath) {
  try(acp_bridge_stop(), silent = TRUE)
}
