#' Create an `ellmer::Chat` backed by an `acpx` agent
#'
#' Returns an ordinary `ellmer::Chat` object connected to any ACP-compatible
#' subscription agent supported by `acpx` (such as Antigravity via `agy`,
#' Claude Code, Codex, Gemini CLI, GitHub Copilot, OpenCode, Qwen Code, or Pi).
#' Because it returns a real `ellmer::Chat`, it works directly with
#' `shinychat`, `querychat`, `btw`, streaming, and async calls.
#'
#' By default, `chat_acp()` runs in **plain chat** mode: an empty temporary
#' working directory, client filesystem and terminal callbacks off, and
#' `permissions = "deny-all"`. Opt in to project access explicitly with `cwd`
#' and `permissions`. Printing the chat shows the active directory and policy.
#'
#' Chat methods raise `acpr_error_unsupported` for R tools, imported tool
#' history, native structured output, and image or document attachments.
#' Direct chat and stream methods preserve classed bridge errors. In v0.1,
#' ellmer's parallel and batch helpers report their own errors. Each
#' concurrent request can start an adapter process. For schema-guided
#' extraction from text, use [acp_structured()].
#'
#' @param agent Agent name (for example `"codex"`, `"antigravity"`, `"claude"`,
#'   `"gemini"`, `"copilot"`, `"opencode"`, `"qwen"`, `"pi"`), or an `AsIs` raw
#'   command (via `I("...")`, on Unix) or character vector command argv (via
#'   `I(c("node", ...))`). On Windows, use argv for custom chat commands.
#'   Use `I(list(executable))` for an executable path with no arguments.
#'   `"agy"` is accepted as an alias for `"antigravity"`.
#' @param system_prompt Optional system prompt string.
#' @param model Optional model identifier advertised by the agent. The stable
#'   label `"acpr/default"` lets the adapter choose its model.
#' @param ... Must be empty; reserved for future extensions.
#' @param cwd Working directory for the agent. `NULL` (default) creates an empty
#'   temporary directory scoped to this chat.
#' @param permissions Permission policy passed to `acpx`: `"deny-all"` (default),
#'   `"approve-reads"`, or `"approve-all"`.
#' @param profile Optional path to an isolated per-user credential profile
#'   directory (for example from [acp_profile_dir()]) for a Codex subscription
#'   sign-in. The bridge blocks inherited authentication and routing overrides
#'   and rejects conflicting protected acpx grants. It rejects explicit Claude
#'   Code profiles because it cannot verify the effect of project and managed
#'   settings before launch.
#'   When `NULL`, uses the host user's default CLI login.
#' @param resume Optional existing ACP session ID to resume on the agent side
#'   (`resumeSessionId`). The session is opened on the first turn and released
#'   locally when ACPR retires the handle.
#' @param show_activity If `TRUE`, include short status lines for the agent's
#'   own tool calls in the assistant stream. Defaults to `FALSE`.
#' @param timeout Optional per-turn timeout in seconds.
#' @param echo Passed to [ellmer::chat_openai_compatible()]. Defaults to `NULL`
#'   (uses `ellmer`'s default `"none"`/`"output"` behaviour).
#' @param params Optional [ellmer::params()]. Set `reasoning_effort` when the
#'   agent advertises that configuration option. Other parameters raise
#'   `acpr_error_unsupported`. The bridge checks adapter support when sending
#'   a turn.
#' @param chat An `ellmer::Chat` created by `chat_acp()`.
#'
#' @details
#' Clones and parallel requests replay the R-visible transcript in separate
#' sessions, which are retired after each request. The original chat keeps
#' its own native session.
#'
#' @return
#' - `chat_acp()` returns an `ellmer::Chat` R6 object.
#' - `acp_chat_close()` closes the backing bridge conversation and returns
#'   `TRUE`/`FALSE` invisibly.
#' @export
chat_acp <- function(agent = "claude",
                     system_prompt = NULL,
                     model = NULL,
                     ...,
                     cwd = NULL,
                     permissions = c("deny-all", "approve-reads", "approve-all"),
                     profile = NULL,
                     resume = NULL,
                     show_activity = FALSE,
                     timeout = NULL,
                     echo = NULL,
                     params = NULL) {
  rlang::check_dots_empty()
  permissions <- rlang::arg_match(permissions)

  if (length(params) && (!is.list(params) || !identical(names(params), "reasoning_effort"))) {
    acpr_abort("ACP chats only support {.arg params} with {.code reasoning_effort} on agents that advertise it.",
               class = "acpr_error_unsupported")
  }
  reasoning_effort <- if (length(params)) params$reasoning_effort
  if (length(params) && (!is.character(reasoning_effort) || length(reasoning_effort) != 1L ||
                       is.na(reasoning_effort) || !nzchar(reasoning_effort))) {
    acpr_abort("{.code reasoning_effort} must be a non-empty character scalar.",
               class = "acpr_error_usage")
  }
  resolved <- acp_resolve_bridge_agent(agent, profile)
  agent_name <- resolved$name
  agent_cmd <- resolved$argv

  if (!is.null(system_prompt) && (!is.character(system_prompt) || length(system_prompt) != 1L || is.na(system_prompt))) {
    acpr_abort("{.arg system_prompt} must be `NULL` or a character scalar.", class = "acpr_error_usage")
  }
  if (!is.null(model) && (!is.character(model) || length(model) != 1L || is.na(model) || !nzchar(model))) {
    acpr_abort("{.arg model} must be `NULL` or a non-empty character scalar.", class = "acpr_error_usage")
  }
  if (!is.logical(show_activity) || length(show_activity) != 1L || is.na(show_activity)) {
    acpr_abort("{.arg show_activity} must be {.code TRUE} or {.code FALSE}.", class = "acpr_error_usage")
  }
  if (!is.null(timeout) && (!is.numeric(timeout) || length(timeout) != 1L || is.na(timeout) || !is.finite(timeout) || timeout <= 0)) {
    acpr_abort("{.arg timeout} must be `NULL` or a positive finite number of seconds.", class = "acpr_error_usage")
  }
  if (!is.null(resume) && (!is.character(resume) || length(resume) != 1L || is.na(resume) || !nzchar(resume))) {
    acpr_abort("{.arg resume} must be `NULL` or a non-empty character scalar.", class = "acpr_error_usage")
  }

  agent_env <- acp_bridge_profile_env(agent_name, profile)
  if (is.null(profile)) {
    acp_warn_if_deployed()
  }

  cwd_is_temp <- is.null(cwd)
  if (cwd_is_temp) {
    cwd <- tempfile("acpr-chat-")
    registered <- FALSE
    on.exit(if (!registered) unlink(cwd, recursive = TRUE), add = TRUE)
    dir.create(cwd, recursive = TRUE, showWarnings = FALSE)
  } else {
    if (!is.character(cwd) || length(cwd) != 1L || is.na(cwd) || !dir.exists(cwd)) {
      acpr_abort("{.arg cwd} must be an existing directory: {.path {cwd}}.", class = "acpr_error_usage")
    }
    cwd <- normalizePath(cwd, mustWork = TRUE)
  }

  fs_enabled <- !identical(permissions, "deny-all")
  terminal_enabled <- identical(permissions, "approve-all")

  if (!cwd_is_temp || !identical(permissions, "deny-all")) {
    cli::cli_inform(c(
      i = "Starting {.code {agent_name}} with {.code permissions = \"{permissions}\"} in {.path {cwd}}."
    ))
  }

  info <- acp_bridge_start()
  conv <- acp_bridge_request(
    "POST",
    "/v1/conversations",
    body = list(
      agent = agent_name,
      agentCommand = agent_cmd,
      agentEnv = if (length(agent_env) == 0L) NULL else as.list(agent_env),
      cwd = cwd,
      cwdIsTemp = cwd_is_temp,
      permissions = permissions,
      fs = fs_enabled,
      terminal = terminal_enabled,
      reasoningEffort = reasoning_effort,
      resumeSessionId = resume,
      showActivity = show_activity,
      timeoutMs = if (is.null(timeout)) NULL else as.integer(round(timeout * 1000))
    )
  )
  registered <- TRUE
  constructed <- FALSE
  on.exit(if (!constructed) acp_close_conversation(conv$id), add = TRUE)

  conv_token <- conv$token
  detached_token <- conv$detachedToken
  if (is.null(echo) || identical(echo, c("none", "output", "all"))) {
    echo <- getOption("ellmer_echo", if (rlang::env_is_user_facing(environment())) "output" else "none")
  }
  request_context <- new.env(parent = emptyenv())
  new_compatible <- function(credentials, echo) {
    ellmer::chat_openai_compatible(
      base_url = paste0(info$url, "/v1"),
      name = paste0("acpx/", agent_name),
      credentials = credentials,
      model = model %||% "acpr/default",
      preserve_thinking = TRUE,
      echo = echo
    )
  }
  compatible <- new_compatible(function() {
    if (isTRUE(request_context$current$original)) {
      conv_token
    } else {
      detached_token
    }
  }, echo)
  detached_provider <- new_compatible(function() detached_token, "none")$get_provider()
  chat <- AcpChat$new(
    provider = compatible$get_provider(),
    model = compatible$get_model_object(),
    system_prompt = system_prompt,
    echo = if (identical(echo, "text")) "output" else echo,
    cwd = cwd,
    permissions = permissions,
    request_context = request_context,
    detached_provider = detached_provider
  )
  attr(chat, "acpr_conversation_id") <- conv$id
  attr(chat, "acpr_agent") <- agent_name
  acp_register_shiny_cleanup(conv$id)
  constructed <- TRUE
  chat
}

acp_unsupported_structured <- function(...) {
  acpr_abort(
    "Native structured output is unavailable for ACP chats. Use {.fn acp_structured} for schema-guided extraction.",
    class = "acpr_error_unsupported"
  )
}

acp_is_bridge_error <- function(error) {
  is.list(error) && isTRUE(error$type %in% c("acpr_error_unsupported", "acpr_error_agent"))
}

acp_translate_chat_error <- function(error, chat, pending) {
  if (!is.null(error$acpr_failed_turn) && identical(chat$last_turn(), error$acpr_failed_turn)) {
    turns <- chat$get_turns(include_system_prompt = TRUE)
    chat$set_turns(utils::head(turns, -2L))
  }
  if (inherits(error, "httr2_http")) {
    turns <- chat$get_turns(include_system_prompt = TRUE)
    n <- length(turns)
    if (length(pending) && n == length(pending) + 1L &&
        inherits(turns[[n]], "ellmer::AssistantPartialTurn") &&
        identical(utils::head(turns, -1L), pending)) {
      chat$set_turns(utils::head(pending, -1L))
    }
    body <- tryCatch(httr2::resp_body_json(error$resp), error = function(cnd) NULL)
    bridge <- body$error
    if (acp_is_bridge_error(bridge)) {
      acpr_abort("{bridge$message}", class = bridge$type, parent = error)
    }
  }
  stop(error)
}

acp_check_chat_completion <- function(turn) {
  bridge <- attr(turn, "json", exact = TRUE)$error
  if (acp_is_bridge_error(bridge)) {
    acpr_abort("{bridge$message}", class = bridge$type, acpr_failed_turn = turn)
  }
}

acp_with_chat_request <- function(context, request, expr, async) {
  scope <- function(code) {
    previous <- context$current
    on.exit(context$current <- previous)
    context$current <- request
    force(code)
  }
  if (!async) return(scope(expr))
  wrap <- function(callback) function(...) scope(callback(...))
  domain <- promises::new_promise_domain(wrapOnFulfilled = wrap, wrapOnRejected = wrap, wrapSync = scope)
  promises::with_promise_domain(domain, expr)
}

acp_chat_stream <- function(iterator, request, begin_async = NULL) {
  force(iterator)
  force(request)
  if (!is.null(begin_async)) {
    generator <- coro::async_generator(function() {
      release <- begin_async()
      on.exit({
        release()
        iterator(close = TRUE)
      })
      repeat {
        pending <- request(iterator(), async = TRUE)
        if (coro::is_exhausted(pending)) break
        value <- coro::await(pending)
        if (coro::is_exhausted(value)) break
        coro::yield(value)
      }
    })
  } else {
    generator <- coro::generator(function() {
      on.exit(iterator(close = TRUE))
      repeat {
        value <- request(iterator())
        if (coro::is_exhausted(value)) break
        coro::yield(value)
      }
    })
  }
  generator()
}

# Keep ellmer's public chat interface, checking unsupported operations before
# ellmer changes the tool list or sends an HTTP request.
AcpChat <- R6::R6Class(
  "AcpChat",
  inherit = ellmer::Chat,
  public = list(
    initialize = function(..., cwd, permissions, request_context, detached_provider) {
      super$initialize(...)
      private$safety_profile <- list(cwd = cwd, permissions = permissions)
      private$request_context <- request_context
      private$detached_provider <- detached_provider
      super$on_request_start(function(turns) request_context$current$prepare(turns))
      super$on_request_end(acp_check_chat_completion)
    },
    get_provider = function() {
      private$detached_provider
    },
    on_request_end = function(callback) {
      unregister <- super$on_request_end(callback)
      unregister()
      super$on_request_end(function(turn) {
        acp_check_chat_completion(turn)
        callback(turn)
      })
    },
    chat = function(..., echo = NULL) {
      private$request(super$chat(..., echo = echo))
    },
    chat_async = function(..., tool_mode = c("concurrent", "sequential")) {
      release <- private$begin_async()
      on.exit(release())
      pending <- private$request(super$chat_async(..., tool_mode = tool_mode), async = TRUE)
      result <- promises::finally(pending, release)
      on.exit(NULL)
      result
    },
    register_tool = function(tool) {
      acpr_abort("ACP chats do not support R tools. Use a chat without registered tools.",
                 class = "acpr_error_unsupported")
    },
    chat_structured = acp_unsupported_structured,
    chat_structured_async = acp_unsupported_structured,
    stream = function(..., type = NULL, stream = c("text", "content"), controller = NULL) {
      if (!is.null(type)) acp_unsupported_structured()
      iterator <- private$request(super$stream(..., stream = stream, controller = controller))
      acp_chat_stream(iterator, private$request)
    },
    stream_async = function(..., type = NULL, tool_mode = c("concurrent", "sequential"),
                            stream = c("text", "content"), controller = NULL) {
      if (!is.null(type)) acp_unsupported_structured()
      iterator <- private$request(super$stream_async(..., tool_mode = tool_mode, stream = stream, controller = controller))
      acp_chat_stream(iterator, private$request, begin_async = private$begin_async)
    }
  ),
  private = list(
    safety_profile = NULL,
    request_context = NULL,
    detached_provider = NULL,
    active_async = 0L,
    begin_async = function() {
      if (is.null(attr(self, "acpr_conversation_id", exact = TRUE))) {
        return(function() invisible(NULL))
      }
      if (private$active_async > 0L) {
        cli::cli_warn(paste(
          "Another async call is running on this chat.",
          "This call may lose native session context.",
          "Wait for the first call to finish before sending another."
        ))
      }
      private$active_async <- private$active_async + 1L
      function() {
        private$active_async <- private$active_async - 1L
        invisible(NULL)
      }
    },
    request = function(expr, async = FALSE) {
      pending <- NULL
      prepare <- function(turns) {
        pending <<- c(self$get_turns(include_system_prompt = TRUE), utils::tail(turns, 1L))
        acp_check_chat_contents(pending)
      }
      translate <- function(error) acp_translate_chat_error(error, self, pending)
      request <- list(original = !is.null(attr(self, "acpr_conversation_id", exact = TRUE)), prepare = prepare)
      result <- acp_with_chat_request(
        private$request_context, request, tryCatch(withVisible(expr), error = translate), async
      )
      if (async && promises::is.promise(result$value)) {
        return(promises::catch(result$value, translate))
      }
      if (result$visible) result$value else invisible(result$value)
    }
  ),
  active = list(acp_safety_profile = function() private$safety_profile)
)

#' @export
print.AcpChat <- function(x, ...) {
  profile <- x$acp_safety_profile
  cat("ACP working directory ", profile$cwd, "\nACP permissions ", profile$permissions, "\n", sep = "")
  NextMethod()
}

acp_check_chat_contents <- function(turns) {
  for (turn in turns) {
    for (content in attr(turn, "contents", exact = TRUE)) {
      if (inherits(content, c("ellmer::ContentToolRequest", "ellmer::ContentToolResult"))) {
        acpr_abort("ACP chats cannot forward R tool calls or results.",
                   class = "acpr_error_unsupported")
      }
      if (inherits(content, c("ellmer::ContentImage", "ellmer::ContentPDF", "ellmer::ContentDocument",
                              "ellmer::ContentUploaded"))) {
        acpr_abort("ACP chats cannot forward images, PDFs, or other documents. Supply text instead.",
                   class = "acpr_error_unsupported")
      }
    }
  }
}

#' @rdname chat_acp
#' @export
acp_chat_close <- function(chat) {
  acp_close_conversation(attr(chat, "acpr_conversation_id"))
}

acp_close_conversation <- function(conv_id) {
  if (is.null(conv_id) || !nzchar(conv_id) || !acp_bridge_is_alive()) {
    return(invisible(FALSE))
  }
  res <- tryCatch(
    acp_bridge_request("DELETE", paste0("/v1/conversations/", conv_id)),
    error = function(e) list(deleted = FALSE)
  )
  invisible(isTRUE(res$deleted))
}
