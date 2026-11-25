.acpr_state <- new.env(parent = emptyenv())
.acpr_state$proc <- NULL
.acpr_state$port <- NULL
.acpr_state$token <- NULL
.acpr_state$deployed_warned <- FALSE
.acpr_state$profile_informed <- FALSE

acp_random_token <- function(n_bytes = 24L) {
  paste(sprintf("%02x", as.integer(stats::runif(n_bytes, 0, 256))), collapse = "")
}

acp_acpx_runtime_path <- function(call = rlang::caller_env()) {
  managed <- file.path(acp_managed_dir(), "node_modules", "acpx", "dist", "runtime.js")
  if (file.exists(managed)) {
    return(normalizePath(managed, mustWork = TRUE))
  }

  bin <- acp_path(error = TRUE, call = call)
  real_bin <- normalizePath(bin, mustWork = TRUE)
  # bin is typically .../acpx/dist/cli.js or .../node_modules/.bin/acpx
  candidates <- c(
    file.path(dirname(real_bin), "runtime.js"),
    file.path(dirname(dirname(real_bin)), "acpx", "dist", "runtime.js"),
    file.path(dirname(dirname(real_bin)), "dist", "runtime.js")
  )
  for (cand in candidates) {
    if (file.exists(cand)) {
      return(normalizePath(cand, mustWork = TRUE))
    }
  }

  acpr_abort(
    c(
      "Could not locate {.code acpx/dist/runtime.js} next to {.path {bin}}.",
      i = "Run {.fn acp_install} to install the managed {.code acpx} package."
    ),
    class = "acpr_error_not_installed",
    call = call
  )
}

acp_bridge_script <- function() {
  path <- system.file("bridge", "acpr-bridge.mjs", package = "acpr")
  if (!nzchar(path) || !file.exists(path)) {
    acpr_abort("Could not locate {.file inst/bridge/acpr-bridge.mjs} in {.pkg acpr}.", class = "acpr_error_not_installed")
  }
  path
}

acp_bridge_is_alive <- function() {
  proc <- .acpr_state$proc
  !is.null(proc) && inherits(proc, "process") && proc$is_alive() && !is.null(.acpr_state$port)
}

acp_bridge_start <- function(call = rlang::caller_env()) {
  if (acp_bridge_is_alive()) {
    return(list(
      port = .acpr_state$port,
      token = .acpr_state$token,
      url = paste0("http://127.0.0.1:", .acpr_state$port)
    ))
  }

  check_node_version(call = call)
  node <- acp_node_path()
  runtime_js <- acp_acpx_runtime_path(call = call)
  script <- acp_bridge_script()
  token <- acp_random_token()

  env <- c(
    Sys.getenv(),
    ACPR_ACPX_RUNTIME = runtime_js,
    ACPR_BRIDGE_TOKEN = token,
    ACPR_BRIDGE_PORT = "0"
  )

  proc <- processx::process$new(
    command = node,
    args = script,
    env = env,
    stdout = "|",
    stderr = "|",
    supervise = TRUE
  )

  handshake <- NULL
  deadline <- proc.time()[["elapsed"]] + 10
  while (proc.time()[["elapsed"]] < deadline) {
    lines <- proc$read_output_lines()
    if (length(lines) > 0L) {
      for (ln in lines) {
        parsed <- tryCatch(jsonlite::fromJSON(ln), error = function(e) NULL)
        if (is.list(parsed) && !is.null(parsed$port)) {
          handshake <- parsed
          break
        }
      }
      if (!is.null(handshake)) break
    }
    if (!proc$is_alive()) break
    Sys.sleep(0.05)
  }

  if (is.null(handshake)) {
    err_out <- paste(proc$read_all_error_lines(), collapse = "\n")
    try(proc$kill(), silent = TRUE)
    acpr_abort(
      c(
        "Failed to start the local {.pkg acpr} Node bridge.",
        if (nzchar(trimws(err_out))) c(x = "{trimws(err_out)}"),
        i = "Run {.fn acp_sitrep} to verify Node.js and {.code acpx}."
      ),
      class = "acpr_error_agent",
      call = call
    )
  }

  .acpr_state$proc <- proc
  .acpr_state$port <- as.integer(handshake$port)
  .acpr_state$token <- token

  list(
    port = .acpr_state$port,
    token = .acpr_state$token,
    url = paste0("http://127.0.0.1:", .acpr_state$port)
  )
}

acp_bridge_request <- function(method, path, body = NULL, query = NULL, call = rlang::caller_env()) {
  info <- acp_bridge_start(call = call)
  req <- httr2::request(paste0(info$url, path))
  req <- httr2::req_method(req, method)
  req <- httr2::req_headers(req, Authorization = paste("Bearer", info$token))
  req <- httr2::req_error(req, is_error = function(resp) FALSE)
  if (!is.null(query) && length(query) > 0L) {
    req <- do.call(httr2::req_url_query, c(list(req), query))
  }
  if (!is.null(body)) {
    req <- httr2::req_body_json(req, body, auto_unbox = TRUE, null = "null")
  }

  resp <- tryCatch(
    httr2::req_perform(req),
    error = function(e) {
      acpr_abort(
        c(
          "Could not reach the local {.pkg acpr} bridge.",
          x = "{conditionMessage(e)}",
          i = "Call {.fn acp_bridge_stop} and retry."
        ),
        class = "acpr_error_agent",
        call = call
      )
    }
  )

  status <- httr2::resp_status(resp)
  parsed <- tryCatch(
    httr2::resp_body_json(resp, simplifyVector = FALSE),
    error = function(e) list()
  )

  if (status >= 400L) {
    err_msg <- parsed$error$message %||% paste("Bridge returned HTTP", status)
    err_type <- parsed$error$type %||% "acpr_error_agent"
    acpr_abort(err_msg, class = err_type, call = call)
  }

  parsed
}

#' Inspect or stop the local `acpr` bridge
#'
#' `acpr` manages a single loopback-only Node.js bridge per R session to connect
#' `ellmer::Chat` objects to `acpx/runtime`. The bridge starts lazily on the
#' first [chat_acp()] or [models_acp()] call and stops automatically when R
#' exits or the package unloads.
#'
#' @return
#' - `acp_bridge_status()` returns a list with `running`, `pid`, `port`, `url`,
#'   and `conversations`.
#' - `acp_bridge_stop()` stops the bridge if running and returns `TRUE` if it
#'   was stopped or `FALSE` if it was not running, invisibly.
#' @name acp_bridge
#' @export
acp_bridge_status <- function() {
  if (!acp_bridge_is_alive()) {
    return(list(
      running = FALSE,
      pid = NA_integer_,
      port = NA_integer_,
      url = NA_character_,
      conversations = 0L
    ))
  }

  health <- tryCatch(
    acp_bridge_request("GET", "/health"),
    error = function(e) list(conversations = NA_integer_)
  )

  list(
    running = TRUE,
    pid = .acpr_state$proc$get_pid(),
    port = .acpr_state$port,
    url = paste0("http://127.0.0.1:", .acpr_state$port),
    conversations = as.integer(health$conversations %||% 0L)
  )
}

#' @rdname acp_bridge
#' @export
acp_bridge_stop <- function() {
  was_running <- acp_bridge_is_alive()
  proc <- .acpr_state$proc
  if (!is.null(proc) && inherits(proc, "process")) {
    try(proc$signal(15L), silent = TRUE)
    try(proc$wait(1000L), silent = TRUE)
    if (proc$is_alive()) {
      try(proc$kill(), silent = TRUE)
    }
  }
  .acpr_state$proc <- NULL
  .acpr_state$port <- NULL
  .acpr_state$token <- NULL
  invisible(was_running)
}
