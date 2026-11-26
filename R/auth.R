#' Per-user isolated authentication profiles and web-portal sign-in
#'
#' These functions support isolating agent credentials per user or per Shiny
#' session (so each user brings and authenticates their own subscription without
#' sharing tokens with the host or other users) and driving the vendor CLI's
#' official web-portal sign-in flow (such as `codex login --device-auth` and
#' `agy acp --login`).
#'
#' @param id Optional character identifier for the profile directory. When
#'   `NULL`, a fresh temporary directory is created.
#' @param agent Agent name (`"codex"` or `"antigravity"` / `"agy"`).
#' @param profile Optional path to an isolated credential profile directory (for
#'   example from `acp_profile_dir()`). `NULL` uses the host user's default CLI
#'   profile.
#' @param auth An `"acpr_auth_session"` object returned by `acp_auth_start()`.
#' @param code Authorization code or full callback URL pasted by the user for
#'   OAuth code flows (such as Antigravity).
#' @param timeout Timeout in seconds to wait for initial login URL output or
#'   status probe.
#'
#' @return
#' - `acp_profile_dir()` returns the normalized path to the profile directory.
#' - `acp_profile_env()` returns a named character vector of environment
#'   variables that isolate `agent` to `profile`.
#' - `acp_auth_status()` returns a list with `authenticated` (logical), `agent`,
#'   `profile`, and `detail`.
#' - `acp_auth_start()` returns an `"acpr_auth_session"` object containing
#'   `url`, `user_code`, `flow`, `needs_code_paste`, `agent`, `profile`, and
#'   the supervised `processx` handle `proc`.
#' - `acp_auth_poll()` and `acp_auth_submit()` return a list with `status`
#'   (`"pending"`, `"authenticated"`, or `"failed"`) and `message`.
#' - `acp_auth_cancel()` and `acp_auth_logout()` return `TRUE`/`FALSE`
#'   invisibly.
#' @name acp_auth
#' @export
acp_profile_dir <- function(id = NULL) {
  if (is.null(id)) {
    dir <- tempfile("acpr-profile-")
  } else {
    if (!is.character(id) || length(id) != 1L || is.na(id) || !nzchar(trimws(id))) {
      acpr_abort("{.arg id} must be `NULL` or a non-empty character scalar.", class = "acpr_error_usage")
    }
    safe_id <- gsub("[^A-Za-z0-9._-]", "_", id)
    dir <- file.path(tools::R_user_dir("acpr", "cache"), "profiles", safe_id)
  }
  dir.create(dir, recursive = TRUE, showWarnings = FALSE, mode = "0700")
  normalizePath(dir, mustWork = TRUE)
}

#' @rdname acp_auth
#' @export
acp_profile_env <- function(agent, profile = NULL) {
  if (is.null(profile)) {
    return(character())
  }
  if (!is.character(profile) || length(profile) != 1L || is.na(profile) || !nzchar(profile)) {
    acpr_abort("{.arg profile} must be `NULL` or a non-empty directory path.", class = "acpr_error_usage")
  }
  dir.create(profile, recursive = TRUE, showWarnings = FALSE, mode = "0700")
  profile <- normalizePath(profile, mustWork = TRUE)
  norm <- acp_normalize_agent(agent)

  if (identical(norm, "codex")) {
    return(c(CODEX_HOME = profile))
  }
  if (identical(norm, "antigravity")) {
    return(c(
      HOME = profile,
      GEMINI_HOME = file.path(profile, ".gemini"),
      XDG_CONFIG_HOME = file.path(profile, ".config"),
      AGY_ACP_FORCE_FILE_STORAGE = "1"
    ))
  }
  if (identical(norm, "claude")) {
    return(c(CLAUDE_CONFIG_DIR = profile))
  }
  c(XDG_CONFIG_HOME = file.path(profile, ".config"))
}

acp_merged_env <- function(overlay = character()) {
  base <- Sys.getenv()
  if (length(overlay) == 0L) {
    return(base)
  }
  base[names(overlay)] <- unname(overlay)
  base
}

acp_strip_ansi <- function(x) {
  gsub("\033\\[[0-9;]*[A-Za-z]", "", x)
}

acp_parse_auth_output <- function(text, flow = c("device_code", "oauth_code")) {
  flow <- rlang::arg_match(flow)
  clean <- acp_strip_ansi(paste(text, collapse = "\n"))
  url_match <- regmatches(clean, regexpr("https://[^\\s\"'<>]+", clean, perl = TRUE))
  url <- if (length(url_match) == 1L && nzchar(url_match)) url_match else NULL

  user_code <- NULL
  if (identical(flow, "device_code")) {
    # Matches OpenAI device codes such as 2OK0-80SBW or ABCD-1234
    code_match <- regmatches(
      clean,
      regexpr("(?<![A-Za-z0-9-])[A-Z0-9]{4,5}-[A-Z0-9]{4,5}(?![A-Za-z0-9-])", clean, perl = TRUE)
    )
    if (length(code_match) == 1L && nzchar(code_match)) {
      user_code <- code_match
    }
  }

  list(url = url, user_code = user_code, raw = clean)
}

acp_probe_antigravity_auth <- function(agy_bin, env, timeout = 10) {
  tmp_cwd <- tempfile("acpr-auth-probe-")
  dir.create(tmp_cwd, recursive = TRUE, showWarnings = FALSE)
  on.exit(unlink(tmp_cwd, recursive = TRUE), add = TRUE)

  proc <- processx::process$new(
    command = agy_bin,
    args = c("acp", "--stdio"),
    wd = tmp_cwd,
    env = env,
    stdin = "|",
    stdout = "|",
    stderr = "|",
    supervise = TRUE
  )
  on.exit(try(proc$kill(), silent = TRUE), add = TRUE)

  init_req <- '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{}}}\n'
  new_req <- paste0(
    '{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":',
    jsonlite::toJSON(tmp_cwd, auto_unbox = TRUE),
    ',"mcpServers":[]}}\n'
  )
  proc$write_input(paste0(init_req, new_req))

  deadline <- proc.time()[["elapsed"]] + timeout
  while (proc.time()[["elapsed"]] < deadline) {
    lines <- proc$read_output_lines()
    for (ln in lines) {
      parsed <- tryCatch(jsonlite::fromJSON(ln, simplifyVector = FALSE), error = function(e) NULL)
      if (is.list(parsed) && identical(as.integer(parsed$id %||% 0L), 2L)) {
        if (!is.null(parsed$result) && is.list(parsed$result) && !is.null(parsed$result$sessionId)) {
          return(list(authenticated = TRUE, detail = "Authenticated with Antigravity"))
        }
        err_msg <- if (is.list(parsed$error)) parsed$error$message %||% "Authentication required" else "Authentication required"
        return(list(authenticated = FALSE, detail = as.character(err_msg)))
      }
    }
    if (!proc$is_alive()) break
    Sys.sleep(0.05)
  }

  list(authenticated = FALSE, detail = "Timed out checking Antigravity authentication status.")
}

#' @rdname acp_auth
#' @export
acp_auth_status <- function(agent, profile = NULL, timeout = 10) {
  norm <- acp_normalize_agent(agent)
  if (!is.character(norm) || length(norm) != 1L || is.na(norm) || !nzchar(norm)) {
    acpr_abort("{.arg agent} must be a non-empty character scalar.", class = "acpr_error_usage")
  }
  env <- acp_merged_env(acp_profile_env(norm, profile))

  if (identical(norm, "codex")) {
    bin <- acp_which("codex")
    if (!nzchar(bin)) {
      return(list(
        authenticated = FALSE,
        agent = "codex",
        profile = profile,
        detail = "codex CLI not found on PATH."
      ))
    }
    res <- tryCatch(
      processx::run(bin, c("login", "status"), env = env, error_on_status = FALSE, timeout = timeout),
      error = function(e) list(status = 1L, stdout = "", stderr = conditionMessage(e))
    )
    msg <- trimws(paste(c(res$stdout, res$stderr), collapse = "\n"))
    return(list(
      authenticated = !is.na(res$status) && res$status == 0L,
      agent = "codex",
      profile = profile,
      detail = if (nzchar(msg)) msg else if (res$status == 0L) "Logged in" else "Not logged in"
    ))
  }

  if (identical(norm, "antigravity")) {
    bin <- acp_which("agy")
    if (!nzchar(bin)) {
      return(list(
        authenticated = FALSE,
        agent = "antigravity",
        profile = profile,
        detail = "agy CLI not found on PATH."
      ))
    }
    probe <- acp_probe_antigravity_auth(bin, env = env, timeout = timeout)
    return(list(
      authenticated = isTRUE(probe$authenticated),
      agent = "antigravity",
      profile = profile,
      detail = probe$detail
    ))
  }

  list(
    authenticated = NA,
    agent = norm,
    profile = profile,
    detail = paste0("Automatic auth status check is not implemented for '", norm, "'.")
  )
}

#' @rdname acp_auth
#' @export
acp_auth_start <- function(agent, profile = NULL, timeout = 10) {
  norm <- acp_normalize_agent(agent)
  if (!norm %in% c("codex", "antigravity")) {
    acpr_abort(
      c(
        "In-app web-portal authentication is supported for {.code codex} and {.code antigravity} (got {.val {norm}}).",
        i = "Authenticate {.code {norm}} using its own CLI in a terminal."
      ),
      class = "acpr_error_unsupported"
    )
  }

  overlay <- acp_profile_env(norm, profile)
  env <- acp_merged_env(overlay)

  if (identical(norm, "codex")) {
    bin <- acp_which("codex")
    if (!nzchar(bin)) {
      acpr_abort(
        c(
          "{.code codex} CLI was not found on {.envvar PATH}.",
          i = "Install Codex CLI before starting web-portal login."
        ),
        class = "acpr_error_not_installed"
      )
    }
    flow <- "device_code"
    cmd_args <- c("login", "--device-auth")
    needs_code_paste <- FALSE
  } else {
    bin <- acp_which("agy")
    if (!nzchar(bin)) {
      acpr_abort(
        c(
          "{.code agy} (Antigravity CLI) was not found on {.envvar PATH}.",
          i = "Install Antigravity CLI before starting web-portal login."
        ),
        class = "acpr_error_not_installed"
      )
    }
    flow <- "oauth_code"
    cmd_args <- c("acp", "--login")
    needs_code_paste <- TRUE
    env[["BROWSER"]] <- "true"
  }

  proc <- processx::process$new(
    command = bin,
    args = cmd_args,
    env = env,
    stdin = "|",
    stdout = "|",
    stderr = "|",
    supervise = TRUE
  )

  collected <- character()
  parsed <- list(url = NULL, user_code = NULL, raw = "")
  deadline <- proc.time()[["elapsed"]] + timeout

  while (proc.time()[["elapsed"]] < deadline) {
    out <- c(proc$read_output_lines(), proc$read_error_lines())
    if (length(out) > 0L) {
      collected <- c(collected, out)
      parsed <- acp_parse_auth_output(collected, flow = flow)
      ready <- if (identical(flow, "device_code")) {
        !is.null(parsed$url) && !is.null(parsed$user_code)
      } else {
        !is.null(parsed$url)
      }
      if (ready) break
    }
    if (!proc$is_alive()) break
    Sys.sleep(0.05)
  }

  if (is.null(parsed$url)) {
    try(proc$kill(), silent = TRUE)
    acpr_abort(
      c(
        "Could not obtain a web-portal sign-in URL from {.code {norm}}.",
        if (nzchar(trimws(parsed$raw))) c(x = "{trimws(parsed$raw)}")
      ),
      class = "acpr_error_agent"
    )
  }

  structure(
    list(
      agent = norm,
      profile = profile,
      flow = flow,
      url = parsed$url,
      user_code = parsed$user_code,
      needs_code_paste = needs_code_paste,
      proc = proc,
      output = parsed$raw
    ),
    class = "acpr_auth_session"
  )
}

#' @rdname acp_auth
#' @export
acp_auth_submit <- function(auth, code, timeout = 15) {
  if (!inherits(auth, "acpr_auth_session")) {
    acpr_abort("{.arg auth} must be an {.cls acpr_auth_session} from {.fn acp_auth_start}.", class = "acpr_error_usage")
  }
  if (!is.character(code) || length(code) != 1L || is.na(code) || !nzchar(trimws(code))) {
    acpr_abort("{.arg code} must be a non-empty authorization code or callback URL.", class = "acpr_error_usage")
  }
  if (!auth$proc$is_alive()) {
    return(acp_auth_poll(auth))
  }

  auth$proc$write_input(paste0(trimws(code), "\n"))

  deadline <- proc.time()[["elapsed"]] + timeout
  extra <- character()
  while (proc.time()[["elapsed"]] < deadline) {
    extra <- c(extra, auth$proc$read_output_lines(), auth$proc$read_error_lines())
    if (!auth$proc$is_alive()) break
    Sys.sleep(0.1)
  }

  if (auth$proc$is_alive()) {
    return(list(status = "pending", message = "Still completing authentication..."))
  }

  status <- auth$proc$get_exit_status()
  msg <- trimws(acp_strip_ansi(paste(extra, collapse = "\n")))
  if (!is.na(status) && status == 0L) {
    list(status = "authenticated", message = if (nzchar(msg)) msg else "Signed in successfully.")
  } else {
    list(status = "failed", message = if (nzchar(msg)) msg else paste("Login exited with status", status))
  }
}

#' @rdname acp_auth
#' @export
acp_auth_poll <- function(auth) {
  if (!inherits(auth, "acpr_auth_session")) {
    acpr_abort("{.arg auth} must be an {.cls acpr_auth_session} from {.fn acp_auth_start}.", class = "acpr_error_usage")
  }

  extra <- c(auth$proc$read_output_lines(), auth$proc$read_error_lines())
  msg <- trimws(acp_strip_ansi(paste(extra, collapse = "\n")))

  if (auth$proc$is_alive()) {
    return(list(status = "pending", message = if (nzchar(msg)) msg else "Waiting for browser sign-in..."))
  }

  status <- auth$proc$get_exit_status()
  if (!is.na(status) && status == 0L) {
    list(status = "authenticated", message = if (nzchar(msg)) msg else "Signed in successfully.")
  } else {
    list(status = "failed", message = if (nzchar(msg)) msg else paste("Login exited with status", status))
  }
}

#' @rdname acp_auth
#' @export
acp_auth_cancel <- function(auth) {
  if (!inherits(auth, "acpr_auth_session")) {
    return(invisible(FALSE))
  }
  alive <- tryCatch(auth$proc$is_alive(), error = function(e) FALSE)
  if (isTRUE(alive)) {
    try(auth$proc$kill(), silent = TRUE)
    return(invisible(TRUE))
  }
  invisible(FALSE)
}

#' @rdname acp_auth
#' @export
acp_auth_logout <- function(agent, profile = NULL) {
  if (is.null(profile)) {
    acpr_abort(
      c(
        "Refusing to clear the host user's default profile without an explicit {.arg profile} directory.",
        i = "Pass an isolated {.arg profile} path, or run the agent CLI's logout command directly in a terminal."
      ),
      class = "acpr_error_usage"
    )
  }
  if (!is.character(profile) || length(profile) != 1L || is.na(profile) || !nzchar(profile)) {
    acpr_abort("{.arg profile} must be a non-empty directory path.", class = "acpr_error_usage")
  }
  if (dir.exists(profile)) {
    unlink(profile, recursive = TRUE)
    return(invisible(TRUE))
  }
  invisible(FALSE)
}

#' @export
print.acpr_auth_session <- function(x, ...) {
  cat(sprintf("<acpr_auth_session:%s> (%s)\n", x$agent, x$flow))
  cat(sprintf("  Portal URL: %s\n", x$url))
  if (!is.null(x$user_code)) {
    cat(sprintf("  Device code: %s\n", x$user_code))
  }
  if (!is.null(x$profile)) {
    cat(sprintf("  Profile: %s\n", x$profile))
  }
  invisible(x)
}
