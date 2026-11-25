acpx_run <- function(args,
                     cwd = NULL,
                     stdin = NULL,
                     timeout = NULL,
                     env = NULL,
                     call = rlang::caller_env()) {
  check_node_version(call = call)
  bin <- acp_path(error = TRUE, call = call)

  timeout_sec <- if (is.null(timeout)) Inf else as.numeric(timeout)
  stdin_file <- NULL
  if (!is.null(stdin)) {
    stdin_file <- tempfile("acpr-stdin-", fileext = ".txt")
    on.exit(unlink(stdin_file), add = TRUE)
    writeBin(charToRaw(paste(stdin, collapse = "\n")), stdin_file)
  }

  res <- processx::run(
    command = bin,
    args = as.character(args),
    wd = cwd,
    stdin = stdin_file %||% "",
    timeout = timeout_sec,
    env = env,
    error_on_status = FALSE
  )

  if (isTRUE(res$timeout)) {
    acpr_abort_exit_code(3L, stderr = res$stderr, cmd = "acpx", call = call)
  }

  if (res$status != 0L) {
    acpr_abort_exit_code(res$status, stderr = res$stderr, cmd = "acpx", call = call)
  }

  res
}

acp_permission_args <- function(permissions = c("deny-all", "approve-reads", "approve-all"),
                                cwd_is_temp = FALSE) {
  permissions <- rlang::arg_match(permissions)
  args <- c(
    paste0("--", permissions),
    "--non-interactive-permissions", "deny"
  )
  if (identical(permissions, "deny-all") && isTRUE(cwd_is_temp)) {
    args <- c(args, "--no-fs", "--no-terminal")
  }
  args
}
