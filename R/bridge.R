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
  lower <- function(x) chartr("ABCDEFGHIJKLMNOPQRSTUVWXYZ", "abcdefghijklmnopqrstuvwxyz", x)
  dir <- dirname(path)
  lower(component) == name &&
    file.exists(file.path(dir, name)) &&
    sum(lower(list.files(dir)) == name) == 1L
}

acp_npm_cmd_target <- function(path) {
  header <- c(
    "@ECHO off", "GOTO start", ":find_dp0", "SET dp0=%~dp0", "EXIT /b",
    ":start", "SETLOCAL", "CALL :find_dp0", "",
    'IF EXIST "%dp0%\\node.exe" (', '  SET "_prog=%dp0%\\node.exe"',
    ") ELSE (", '  SET "_prog=node"'
  )
  path_ext <- "PATHEXT=%PATHEXT:;.JS;=;%"
  dispatch <- "endLocal & goto #_undefined_# 2>NUL || title %COMSPEC% & "
  lines <- tryCatch(
    readLines(path),
    warning = function(w) NULL,
    error = function(e) NULL
  )
  if (!length(lines)) {
    return(NULL)
  }
  last <- length(lines)
  if (identical(lines[-last], c(header, paste0("  SET ", path_ext), ")", ""))) {
    prefix <- dispatch
  } else if (identical(lines[-last], c(header, ")", ""))) {
    prefix <- paste0(dispatch, "set ", path_ext, " & ")
  } else {
    return(NULL)
  }

  if (!startsWith(lines[[last]], prefix)) {
    return(NULL)
  }
  command <- substring(lines[[last]], nchar(prefix) + 1L)
  target <- sub('^"%_prog%"  "%dp0%\\\\([^"]+)" %\\*$', "\\1", command)
  if (identical(target, command) || grepl("^[\\\\/]|[/:<>|?*%!^]", target)) {
    return(NULL)
  }

  file.path(dirname(path.expand(path)), chartr("\\", "/", target))
}

acp_normalize_runtime_file <- function(path) {
  if (!acp_is_valid_file(path)) {
    return(NULL)
  }
  tryCatch(
    normalizePath(path, winslash = "/", mustWork = TRUE),
    error = function(e) NULL
  )
}

acp_runtime_for_launcher <- function(bin) {
  cli <- if (grepl("[.][cC][mM][dD]$", bin)) acp_npm_cmd_target(bin) else bin
  cli <- acp_normalize_runtime_file(cli)
  if (is.null(cli)) {
    return(NULL)
  }
  dist <- dirname(cli)
  if (!acp_path_component_matches(cli, "cli.js") ||
      !acp_path_component_matches(dist, "dist")) {
    return(NULL)
  }

  package_dir <- dirname(dist)
  manifest_path <- acp_normalize_runtime_file(file.path(package_dir, "package.json"))
  if (is.null(manifest_path) || !identical(dirname(manifest_path), package_dir)) {
    return(NULL)
  }
  manifest <- tryCatch(
    jsonlite::read_json(manifest_path),
    warning = function(w) NULL,
    error = function(e) NULL
  )
  if (!is.list(manifest) || anyDuplicated(names(manifest)) ||
      !identical(manifest[["name"]], "acpx")) {
    return(NULL)
  }
  entries <- manifest[["bin"]]
  exports <- manifest[["exports"]]
  if (!is.list(entries) || anyDuplicated(names(entries)) ||
      !is.list(exports) || anyDuplicated(names(exports))) {
    return(NULL)
  }
  if (!identical(entries[["acpx"]], "dist/cli.js") ||
      !identical(exports[["./runtime"]], "./dist/runtime.js")) {
    return(NULL)
  }

  runtime <- acp_normalize_runtime_file(file.path(dist, "runtime.js"))
  if (!is.null(runtime) && identical(dirname(runtime), dist)) {
    runtime
  }
}

acp_acpx_runtime_path <- function(call = rlang::caller_env(), bin = acp_path(error = TRUE, call = call)) {
  runtime <- acp_runtime_for_launcher(bin)
  if (!is.null(runtime)) {
    return(runtime)
  }

  acp_abort_runtime(bin, call = call)
}

acp_abort_runtime <- function(bin, call, runtime = NULL, detail = "") {
  managed <- acp_managed_bin()
  managed_runtime <- if (nzchar(managed)) acp_runtime_for_launcher(managed)
  managed_hint <- if (!nzchar(managed)) {
    "Install the managed copy with {.fn acp_install}."
  } else if (is.null(managed_runtime) || identical(runtime, managed_runtime)) {
    "Recreate the managed copy with {.fn acp_uninstall} followed by {.fn acp_install}."
  }

  acpr_abort(
    c(
      if (is.null(runtime)) {
        "Could not locate {.code acpx/dist/runtime.js} for the launcher at {.path {bin}}."
      } else {
        "Could not load {.path {runtime}} for the launcher at {.path {bin}}."
      },
      if (nzchar(detail)) c(x = "{detail}"),
      i = "Repair the selected installation or point the override directly to its {.file cli.js}.",
      if (!is.null(managed_hint)) c(i = managed_hint),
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
      bin <- acp_path(error = TRUE, call = call)
      runtime_js <- acp_acpx_runtime_path(call = call, bin = bin)
      script <- acp_bridge_script()
      token <- acp_random_token()

      overrides <- c(
        ACPR_ACPX_RUNTIME = runtime_js,
        ACPR_BRIDGE_TOKEN = token,
        ACPR_BRIDGE_PORT = "0"
      )
      env <- Sys.getenv()
      env_names <- names(env)
      if (.Platform$OS.type == "windows") {
        env_names <- toupper(env_names)
      }
      env <- c(env[!env_names %in% names(overrides)], overrides)

      proc <- processx::process$new(
        command = node,
        args = script,
        env = env,
        stdout = "|",
        stderr = "|",
        supervise = TRUE
      )

      handshake <- NULL
      errors <- character()
      deadline <- proc.time()[["elapsed"]] + 10
      repeat {
        remaining <- deadline - proc.time()[["elapsed"]]
        if (remaining <= 0) break
        io <- proc$poll_io(as.integer(ceiling(remaining * 1000)))
        if (io[["error"]] == "ready") {
          errors <- c(errors, proc$read_error_lines())
        }
        if (io[["output"]] == "ready") {
          for (ln in proc$read_output_lines()) {
            parsed <- tryCatch(jsonlite::fromJSON(ln), error = function(e) NULL)
            if (is.list(parsed) && (!is.null(parsed$port) || is.character(parsed$runtimeLoadError))) {
              handshake <- parsed
              break
            }
          }
          if (!is.null(handshake)) break
        }
        if (!proc$is_incomplete_output() && !proc$is_incomplete_error()) break
      }

      if (is.character(handshake$runtimeLoadError)) {
        try(proc$kill(), silent = TRUE)
        acp_abort_runtime(bin, call = call, runtime = runtime_js, detail = handshake$runtimeLoadError)
      }
      if (is.null(handshake)) {
        err_out <- trimws(paste(errors, collapse = "\n"))
        try(proc$kill(), silent = TRUE)
        acpr_abort(
          c(
            "Failed to start the local {.pkg acpr} Node bridge.",
            if (nzchar(err_out)) c(x = "{err_out}"),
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
#' @details
#' After upgrading the package, restart the R process hosting the app.
#' To reload only the bridge script, call `acp_bridge_stop()` in that R
#' session and recreate your chats. Stopping the bridge disconnects all
#' conversations in the session.
#'
#' At startup, the bridge uses the first existing `acpx` launcher selected by
#' the `acpr.acpx_path` option, the `ACPR_ACPX` environment variable, the managed
#' installation, or `PATH`, in that order. It loads the runtime from that same
#' installation. The bridge accepts a direct `dist/cli.js` path, a Unix symlink
#' to that file, or a recognized npm `.cmd` shim. npm shims can point to standard
#' global, local, or managed installs, including npm aliases.
#'
#' The package manifest must name `acpx`, declare `bin.acpx` as `dist/cli.js`
#' and export `./runtime` as `./dist/runtime.js`. The manifest and its `bin`
#' and `exports` objects must have unique keys.
#'
#' CLI-only calls can still use custom wrappers. For bridge calls, point the
#' override directly to the installation's `dist/cli.js` or clear both overrides
#' to select the managed copy. If the bridge cannot locate or load the selected
#' runtime, startup raises `acpr_error_not_installed` with repair guidance.
#' Use [acp_install()] to create a managed copy. If its launcher remains but
#' the runtime is broken, use [acp_uninstall()] followed by [acp_install()].
#'
#' @return
#' - `acp_bridge_status()` returns a list with `running`, `pid`, `port`, `url`,
#'   and `conversations`.
#' - `acp_bridge_stop()` stops the bridge if running and returns `TRUE` if it
#'   was stopped or `FALSE` if it was not running, invisibly.
#' @examples
#' acp_bridge_status()
#' \dontrun{
#' acp_bridge_stop()
#' }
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
