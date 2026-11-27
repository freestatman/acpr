.acpr_state <- new.env(parent = emptyenv())
.acpr_state$bridge <- NULL
.acpr_state$deployed_warned <- FALSE

acp_random_token <- function(n_bytes = 24L) {
  paste(sprintf("%02x", as.integer(stats::runif(n_bytes, 0, 256))), collapse = "")
}

acp_path_component_matches <- function(path, name) {
  component <- basename(path)
  if (component == name) {
    return(TRUE)
  }
  lowercase <- chartr("ABCDEFGHIJKLMNOPQRSTUVWXYZ", "abcdefghijklmnopqrstuvwxyz", component)
  lowercase == name &&
    identical(path, normalizePath(file.path(dirname(path), name), winslash = "/", mustWork = FALSE))
}

acp_acpx_runtime_path <- function(call = rlang::caller_env()) {
  bin <- acp_path(error = TRUE, call = call)
  launcher <- normalizePath(bin, winslash = "/", mustWork = TRUE)
  bin_dir <- dirname(launcher)
  parent_dir <- dirname(bin_dir)
  runtime_dir <- if (acp_path_component_matches(launcher, "cli.js")) {
    bin_dir
  } else if (acp_path_component_matches(bin_dir, ".bin") &&
             acp_path_component_matches(parent_dir, "node_modules")) {
    file.path(parent_dir, "acpx", "dist")
  } else {
    file.path(bin_dir, "node_modules", "acpx", "dist")
  }
  runtime <- file.path(runtime_dir, "runtime.js")
  if (acp_is_valid_file(runtime)) {
    return(normalizePath(runtime, mustWork = TRUE))
  }

  acpr_abort(
    c(
      "Could not locate {.code acpx/dist/runtime.js} next to {.path {bin}}.",
      i = "Repair the selected {.code acpx} installation.",
      i = "If you do not have a managed copy, install one with {.fn acp_install}.",
      i = "To select the managed copy, clear any {.code acpr.acpx_path} option and {.envvar ACPR_ACPX} environment variable."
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

AcpBridge <- R6::R6Class(
  "AcpBridge",
  public = list(
    initialize = function() {
      private$proc <- NULL
      private$port <- NULL
      private$token <- NULL
    },

    is_alive = function() {
      !is.null(private$proc) &&
        inherits(private$proc, "process") &&
        private$proc$is_alive() &&
        !is.null(private$port)
    },

    url = function() {
      if (self$is_alive()) paste0("http://127.0.0.1:", private$port) else NA_character_
    },

    start = function(call = rlang::caller_env()) {
      if (self$is_alive()) {
        return(list(
          port = private$port,
          token = private$token,
          url = self$url()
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

      private$proc <- proc
      private$port <- as.integer(handshake$port)
      private$token <- token

      list(
        port = private$port,
        token = private$token,
        url = self$url()
      )
    },

    request = function(method, path, body = NULL, query = NULL, call = rlang::caller_env()) {
      info <- self$start(call = call)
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
    },

    status = function() {
      if (!self$is_alive()) {
        return(list(
          running = FALSE,
          pid = NA_integer_,
          port = NA_integer_,
          url = NA_character_,
          conversations = 0L
        ))
      }

      health <- tryCatch(
        self$request("GET", "/health"),
        error = function(e) list(conversations = NA_integer_)
      )

      list(
        running = TRUE,
        pid = private$proc$get_pid(),
        port = private$port,
        url = self$url(),
        conversations = as.integer(health$conversations %||% 0L)
      )
    },

    stop = function() {
      was_running <- self$is_alive()
      proc <- private$proc
      if (!is.null(proc) && inherits(proc, "process")) {
        try(proc$signal(15L), silent = TRUE)
        try(proc$wait(1000L), silent = TRUE)
        if (proc$is_alive()) {
          try(proc$kill(), silent = TRUE)
        }
      }
      private$proc <- NULL
      private$port <- NULL
      private$token <- NULL
      invisible(was_running)
    },

    print = function(...) {
      if (self$is_alive()) {
        cat(sprintf("<AcpBridge> running on %s (pid %d)\n", self$url(), private$proc$get_pid()))
      } else {
        cat("<AcpBridge> stopped\n")
      }
      invisible(self)
    }
  ),
  private = list(
    proc = NULL,
    port = NULL,
    token = NULL,
    finalize = function() {
      try(self$stop(), silent = TRUE)
    }
  )
)

acp_bridge <- function() {
  if (is.null(.acpr_state$bridge)) {
    .acpr_state$bridge <- AcpBridge$new()
  }
  .acpr_state$bridge
}

acp_bridge_is_alive <- function() {
  !is.null(.acpr_state$bridge) && .acpr_state$bridge$is_alive()
}

acp_bridge_start <- function(call = rlang::caller_env()) {
  acp_bridge()$start(call = call)
}

acp_bridge_request <- function(method, path, body = NULL, query = NULL, call = rlang::caller_env()) {
  acp_bridge()$request(method = method, path = path, body = body, query = query, call = call)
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
  if (is.null(.acpr_state$bridge)) {
    return(list(
      running = FALSE,
      pid = NA_integer_,
      port = NA_integer_,
      url = NA_character_,
      conversations = 0L
    ))
  }
  .acpr_state$bridge$status()
}

#' @rdname acp_bridge
#' @export
acp_bridge_stop <- function() {
  if (is.null(.acpr_state$bridge)) {
    return(invisible(FALSE))
  }
  .acpr_state$bridge$stop()
}
