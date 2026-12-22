acp_is_deployed_env <- function() {
  nzchar(Sys.getenv("RSTUDIO_CONNECT_URL", "")) ||
    nzchar(Sys.getenv("CONNECT_SERVER", "")) ||
    nzchar(Sys.getenv("SHINY_SERVER_VERSION", "")) ||
    (!interactive() && nzchar(Sys.getenv("SHINY_PORT", "")))
}

acp_warn_if_deployed <- function() {
  if (isTRUE(.acpr_state$deployed_warned)) {
    return(invisible(FALSE))
  }
  if (acp_is_deployed_env()) {
    .acpr_state$deployed_warned <- TRUE
    cli::cli_warn(c(
      "{.pkg acpr} detected a deployed Shiny/server environment.",
      i = "{.pkg acpr} is designed for one person using their own AI subscription locally.",
      i = "Check your AI provider's terms of service before serving subscription-backed agents to other users."
    ))
    return(invisible(TRUE))
  }
  invisible(FALSE)
}

acp_register_shiny_cleanup <- function(fin_env) {
  if (!requireNamespace("shiny", quietly = TRUE)) {
    return(invisible(FALSE))
  }
  session <- shiny::getDefaultReactiveDomain()
  if (is.null(session)) {
    return(invisible(FALSE))
  }
  session$onSessionEnded(function() {
    if (is.environment(fin_env)) {
      try(acp_close_conversation_env(fin_env), silent = TRUE)
    } else if (is.character(fin_env) && nzchar(fin_env) && acp_bridge_is_alive()) {
      try(
        acp_bridge_request("DELETE", paste0("/v1/conversations/", fin_env)),
        silent = TRUE
      )
    }
  })
  invisible(TRUE)
}
