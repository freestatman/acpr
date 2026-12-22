#!/usr/bin/env Rscript
# Live verification script for Codex and Antigravity (agy) through acpr.
# Run manually on a machine where codex and/or agy are installed and logged in:
#   Rscript inst/scripts/test-live-agents.R

if (requireNamespace("pkgload", quietly = TRUE) && file.exists("DESCRIPTION")) {
  pkgload::load_all(quiet = TRUE)
} else {
  library(acpr)
}

on.exit(acp_bridge_stop(), add = TRUE)

test_two_turns <- function(agent) {
  cat(sprintf("\n=== Testing %s (2 turns on a single ACP session) ===\n", agent))
  st <- acpr:::acp_auth_status(agent)
  cat(sprintf("Auth status (%s): authenticated=%s | %s\n", agent, st$authenticated, st$detail))
  if (!isTRUE(st$authenticated)) {
    cat(sprintf("SKIP %s: not authenticated locally.\n", agent))
    return(invisible(FALSE))
  }

  chat <- chat_acp(
    agent = agent,
    system_prompt = "Reply very briefly.",
    echo = "none",
    timeout = 60
  )
  on.exit(acp_chat_close(chat), add = TRUE)

  conv_id <- attr(chat, "acpr_conversation_id")
  cat(sprintf("Conversation ID: %s | Provider: %s\n", conv_id, attr(chat, "acpr_agent")))

  r1 <- chat$chat("Remember the secret word: PINEAPPLE. Reply with only OK.")
  cat("Turn 1:", trimws(as.character(r1)), "\n")

  r2 <- chat$chat("What was the secret word I asked you to remember? Reply with only the word.")
  cat("Turn 2:", trimws(as.character(r2)), "\n")

  stopifnot(identical(attr(chat, "acpr_conversation_id"), conv_id))
  stopifnot(grepl("PINEAPPLE", as.character(r2), ignore.case = TRUE))
  cat(sprintf("PASS %s: both turns stayed on the same ACP session and retained context.\n", agent))
  invisible(TRUE)
}

test_isolated_profile_check <- function(agent) {
  tmp_prof <- acpr:::acp_profile_dir()
  on.exit(acpr:::acp_auth_logout(agent, profile = tmp_prof), add = TRUE)
  st <- acpr:::acp_auth_status(agent, profile = tmp_prof)
  cat(sprintf("Isolated empty profile (%s): authenticated=%s | %s\n", agent, st$authenticated, st$detail))
  stopifnot(identical(st$authenticated, FALSE))
}

acp_sitrep()

for (ag in c("codex", "antigravity")) {
  reg <- acp_agents()
  if (isTRUE(reg$installed[reg$name == ag])) {
    test_isolated_profile_check(ag)
    test_two_turns(ag)
  } else {
    cat(sprintf("\nSKIP %s: CLI not installed.\n", ag))
  }
}
