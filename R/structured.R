acp_type_to_schema <- function(type, call = rlang::caller_env()) {
  if (is.list(type) && !inherits(type, "S7_object")) {
    return(type)
  }

  if (inherits(type, "ellmer::TypeJsonSchema")) {
    return(attr(type, "json"))
  }

  desc <- attr(type, "description")

  if (inherits(type, "ellmer::TypeBasic")) {
    schema <- list(type = attr(type, "type"))
    if (!is.null(desc)) schema$description <- desc
    return(schema)
  }

  if (inherits(type, "ellmer::TypeEnum")) {
    schema <- list(
      type = "string",
      enum = as.list(attr(type, "values"))
    )
    if (!is.null(desc)) schema$description <- desc
    return(schema)
  }

  if (inherits(type, "ellmer::TypeArray")) {
    schema <- list(
      type = "array",
      items = acp_type_to_schema(attr(type, "items"), call = call)
    )
    if (!is.null(desc)) schema$description <- desc
    return(schema)
  }

  if (inherits(type, "ellmer::TypeObject")) {
    props <- attr(type, "properties") %||% list()
    prop_schemas <- lapply(props, acp_type_to_schema, call = call)
    req_names <- names(props)[vapply(props, function(p) isTRUE(attr(p, "required")), logical(1))]
    schema <- list(
      type = "object",
      properties = prop_schemas,
      required = as.list(req_names),
      additionalProperties = isTRUE(attr(type, "additional_properties"))
    )
    if (!is.null(desc)) schema$description <- desc
    return(schema)
  }

  acpr_abort(
    c(
      "{.arg type} must be an {.pkg ellmer} type specification (e.g. {.fn ellmer::type_object}) or a JSON Schema list.",
      i = "Got object of class {.cls {class(type)}}."
    ),
    class = "acpr_error_usage",
    call = call
  )
}

acp_extract_json <- function(text) {
  txt <- trimws(paste(as.character(text), collapse = "\n"))
  if (!nzchar(txt)) {
    return(NULL)
  }

  direct <- tryCatch(jsonlite::parse_json(txt, simplifyVector = FALSE), error = function(e) NULL)
  if (!is.null(direct)) {
    return(direct)
  }

  # Try extracting from ```json ... ``` or ``` ... ``` fenced blocks
  fence_pat <- "```(?:json)?\\s*\\r?\\n([\\s\\S]*?)\\r?\\n```"
  m <- regexec(fence_pat, txt, perl = TRUE)
  matches <- regmatches(txt, m)[[1L]]
  if (length(matches) >= 2L) {
    cand <- trimws(matches[[2L]])
    parsed <- tryCatch(jsonlite::parse_json(cand, simplifyVector = FALSE), error = function(e) NULL)
    if (!is.null(parsed)) {
      return(parsed)
    }
  }

  # Fallback: slice from first { or [ to last matching } or ]
  start_obj <- regexpr("\\{", txt)
  end_obj <- utils::tail(gregexpr("\\}", txt)[[1L]], 1L)
  if (start_obj > 0L && end_obj > start_obj) {
    cand <- substr(txt, start_obj, end_obj)
    parsed <- tryCatch(jsonlite::parse_json(cand, simplifyVector = FALSE), error = function(e) NULL)
    if (!is.null(parsed)) {
      return(parsed)
    }
  }

  start_arr <- regexpr("\\[", txt)
  end_arr <- utils::tail(gregexpr("\\]", txt)[[1L]], 1L)
  if (start_arr > 0L && end_arr > start_arr) {
    cand <- substr(txt, start_arr, end_arr)
    parsed <- tryCatch(jsonlite::parse_json(cand, simplifyVector = FALSE), error = function(e) NULL)
    if (!is.null(parsed)) {
      return(parsed)
    }
  }

  NULL
}

acp_validate_schema <- function(value, schema, path = "$") {
  errors <- character()
  expected <- schema$type %||% NULL

  if (!is.null(schema$enum)) {
    enum_vals <- unlist(schema$enum)
    if (!is.character(value) || length(value) != 1L || !(value %in% enum_vals)) {
      return(sprintf("%s must be one of: %s", path, paste(enum_vals, collapse = ", ")))
    }
    return(errors)
  }

  if (identical(expected, "string")) {
    if (!is.character(value) || length(value) != 1L || is.na(value)) {
      return(sprintf("%s must be a string", path))
    }
  } else if (identical(expected, "boolean")) {
    if (!is.logical(value) || length(value) != 1L || is.na(value)) {
      return(sprintf("%s must be a boolean", path))
    }
  } else if (identical(expected, "integer")) {
    if (!is.numeric(value) || length(value) != 1L || is.na(value) || !is.finite(value) || value != trunc(value)) {
      return(sprintf("%s must be an integer", path))
    }
  } else if (identical(expected, "number")) {
    if (!is.numeric(value) || length(value) != 1L || is.na(value) || !is.finite(value)) {
      return(sprintf("%s must be a number", path))
    }
  } else if (identical(expected, "array")) {
    if (!is.list(value) || !is.null(names(value))) {
      return(sprintf("%s must be an array", path))
    }
    items_schema <- schema$items
    if (!is.null(items_schema)) {
      for (i in seq_along(value)) {
        errors <- c(errors, acp_validate_schema(value[[i]], items_schema, paste0(path, "[", i, "]")))
      }
    }
  } else if (identical(expected, "object")) {
    if (!is.list(value) || is.null(names(value))) {
      return(sprintf("%s must be an object", path))
    }
    if (anyDuplicated(names(value))) {
      return(sprintf("%s contains duplicate fields", path))
    }
    req_keys <- unlist(schema$required %||% list())
    present <- names(value) %||% character()
    missing_keys <- setdiff(req_keys, present)
    if (length(missing_keys) > 0L) {
      errors <- c(errors, sprintf("%s missing required field(s): %s", path, paste(missing_keys, collapse = ", ")))
    }
    props <- schema$properties %||% list()
    if (identical(schema$additionalProperties, FALSE)) {
      extra_keys <- setdiff(present, names(props))
      if (length(extra_keys) > 0L) {
        errors <- c(errors, sprintf("%s contains unexpected field(s): %s", path, paste(extra_keys, collapse = ", ")))
      }
    }
    for (nm in intersect(present, names(props))) {
      val <- value[[nm]]
      if (is.null(val) && !(nm %in% req_keys)) {
        next
      }
      errors <- c(errors, acp_validate_schema(val, props[[nm]], paste0(path, ".", nm)))
    }
  }

  errors
}

#' Extract structured data from an `acpx` agent using `ellmer` types
#'
#' Prompts an ACP agent to return strictly valid JSON matching an `ellmer` type
#' specification (such as [ellmer::type_object()]) or a JSON Schema list,
#' validates the parsed result in R, and retries with validation feedback up to
#' `max_retries` times on the same warm ACP session.
#'
#' Validation covers primitive types, string enums, array items, object
#' properties, required fields and `additionalProperties = FALSE`. Optional
#' object fields may be null. Other JSON Schema constraints, such as numeric
#' bounds and string patterns, are not enforced.
#'
#' @param prompt Character scalar prompt text.
#' @param type An `ellmer` type specification (e.g. [ellmer::type_object()],
#'   [ellmer::type_array()], [ellmer::type_from_schema()]) or a plain JSON
#'   Schema list.
#' @param agent Agent name (for example `"codex"`, `"antigravity"`, `"claude"`),
#'   or an `AsIs` custom command.
#' @param ... Must be empty; reserved for future extensions.
#' @param system_prompt Optional additional system instructions.
#' @param cwd Working directory for the agent (`NULL` = empty temp directory).
#' @param permissions Permission policy: `"deny-all"` (default),
#'   `"approve-reads"`, or `"approve-all"`.
#' @param model Optional model identifier.
#' @param timeout Optional per-turn timeout in seconds.
#' @param max_retries Non-negative integer maximum validation retries (default
#'   `1L`).
#'
#' @return A validated R object parsed from the agent's JSON response.
#' @examples
#' \dontrun{
#' if (acp_available("codex")) {
#'   spec <- ellmer::type_object(
#'     name = ellmer::type_string(),
#'     score = ellmer::type_integer()
#'   )
#'   acp_structured("Rate ggplot2 from 1 to 10.", type = spec, agent = "codex")
#' }
#' }
#' @export
acp_structured <- function(prompt,
                           type,
                           agent = "claude",
                           ...,
                           system_prompt = NULL,
                           cwd = NULL,
                           permissions = c("deny-all", "approve-reads", "approve-all"),
                           model = NULL,
                           timeout = NULL,
                           max_retries = 1L) {
  rlang::check_dots_empty()
  permissions <- rlang::arg_match(permissions)

  if (!is.character(prompt) || length(prompt) != 1L || is.na(prompt) || !nzchar(trimws(prompt))) {
    acpr_abort("{.arg prompt} must be a non-empty character scalar.", class = "acpr_error_usage")
  }
  if (!is.numeric(max_retries) || length(max_retries) != 1L || is.na(max_retries) || !is.finite(max_retries) || max_retries < 0 || max_retries != trunc(max_retries)) {
    acpr_abort("{.arg max_retries} must be a non-negative integer.", class = "acpr_error_usage")
  }

  schema <- acp_type_to_schema(type)
  schema_json <- jsonlite::toJSON(schema, auto_unbox = TRUE, pretty = TRUE)

  json_rules <- paste0(
    "You MUST reply with ONLY a single valid JSON value matching this JSON Schema. ",
    "Do not include explanations or prose outside the JSON.\n\n",
    "JSON Schema:\n",
    schema_json
  )
  full_sys <- if (is.null(system_prompt) || !nzchar(trimws(system_prompt))) {
    json_rules
  } else {
    paste0(trimws(system_prompt), "\n\n", json_rules)
  }

  chat <- chat_acp(
    agent = agent,
    system_prompt = full_sys,
    model = model,
    cwd = cwd,
    permissions = permissions,
    timeout = timeout,
    echo = "none"
  )
  on.exit(acp_chat_close(chat), add = TRUE)

  current_prompt <- prompt
  last_errors <- character()

  for (attempt in seq_len(as.integer(max_retries) + 1L)) {
    reply <- as.character(chat$chat(current_prompt))
    parsed <- acp_extract_json(reply)

    if (is.null(parsed)) {
      last_errors <- "Response did not contain valid JSON."
    } else {
      last_errors <- acp_validate_schema(parsed, schema)
      if (length(last_errors) == 0L) {
        return(parsed)
      }
    }

    current_prompt <- paste0(
      "Your previous response did not match the required JSON Schema:\n- ",
      paste(last_errors, collapse = "\n- "),
      "\n\nReturn ONLY a corrected valid JSON value matching the schema."
    )
  }

  acpr_abort(
    c(
      "Agent response failed structured output validation after {as.integer(max_retries) + 1L} attempt{?s}.",
      stats::setNames(last_errors, rep("x", length(last_errors))),
      i = "Try simplifying the schema, increasing {.arg max_retries}, or clarifying {.arg prompt}."
    ),
    class = "acpr_error_structured"
  )
}
