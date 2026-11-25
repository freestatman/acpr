# acpr Phase 0 & Phase 1 (Core Package) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver the Phase 0 technical spikes (fake ACP agent, `acpx/runtime` + `ellmer::chat_openai_compatible()` feasibility report) and the Phase 1 `acpr` R package core (`acp_install()`, `acp_version()`, `acp_sitrep()`, `acp_agents()`, `acp_exec()`, `acp_exec_events()`, thin `acp_session_*()` wrappers, NDJSON event parser, classed CLI errors, and GitHub Actions CI) passing `R CMD check`.

**Architecture:** `acpr` is a thin R wrapper over `acpx` (Node >= 22.13, pinned to `0.22.0`). Phase 1 owns the R-side CLI runner (`processx`), raw ACP JSON-RPC NDJSON parsing (`jsonlite`), exit-code-to-condition mapping (`cli`/`rlang`), agent registry, diagnostics, and a zero-subscription test harness built around a scripted fake ACP agent (`tests/testthat/fixtures/fake-agent.mjs`) driven through `acpx --agent`.

**Tech Stack:** R (>= 4.1.0), `ellmer`, `cli`, `rlang`, `processx`, `jsonlite`, `httr2`, `lifecycle`; Suggests: `testthat (>= 3.0.0)`, `withr`, `shiny`, `shinychat`; Node.js (>= 22.13.0) + `acpx@0.22.0` for integration tests.

**Spec:** `plan.md` and `VISION.md`

## Global Constraints

- Package name: `acpr`; GitHub repo: `freestatman/acpr`; License: MIT (`Freeman Wang`).
- Imports limited to `cli`, `ellmer`, `httr2`, `jsonlite`, `lifecycle`, `processx`, `rlang`. No tidyverse-wide dependencies.
- Pinned `acpx` version: `"0.22.0"`. Minimum Node.js version: `"22.13.0"`.
- Public naming: `acp_*()` for acpx operations; `...` checked with `rlang::check_dots_empty()`; string enums validated with `rlang::arg_match()`.
- Permission vocabulary reuses `acpx` verbatim: `"deny-all"`, `"approve-reads"`, `"approve-all"`.
- Default safety profile: `cwd = NULL` creates an empty temp directory; `permissions = "deny-all"` passes `--deny-all --no-fs --no-terminal --non-interactive-permissions deny`.
- Every user-facing error is a classed `cli::cli_abort()` condition inheriting from `"acpr_error"` that states what failed and the next step.
- All automated tests run without any paid AI subscription, using either pure unit tests or the scripted fake ACP agent.
- No writes outside `tempdir()` or `tools::R_user_dir("acpr", "data")` without explicit user intent; no network calls at package load time.

## Review Focus

- `acpx` emitting empty lines, non-JSON stderr warnings, or truncated/malformed JSON lines on stdout: `parse_acp_ndjson()` must skip blank lines and handle malformed lines without crashing mid-stream.
- Missing `node` or `node` older than `22.13.0` on `PATH`: `check_node_version()` must raise `acpr_error_node_version` with the detected version and upgrade guidance, never a raw `processx` or `numeric_version` error.
- `acp_exec()` called with `cwd = NULL` vs explicit `cwd = "."`: `cwd = NULL` must create a fresh empty temp subdirectory and clean it up after execution, while explicit `cwd` must never be deleted and must pass `--cwd <path>`.
- `acpx` exiting with each documented status code (`1`, `2`, `3`, `4`, `5`, `130`): `acpx_run()` must map every code to its exact `acpr_error_*` subclass and include stderr context.
- `acp_path()` resolution precedence (`options(acpr.acpx_path)` > `ACPR_ACPX` env var > `R_user_dir("acpr", "data")` managed install > `PATH`): an empty string in `ACPR_ACPX` must fall through rather than being treated as a valid path.

---

### Task 1: Package Skeleton, Documentation Config, and `AGENTS.md`

**Files:**
- Create: `DESCRIPTION`
- Create: `NAMESPACE`
- Create: `LICENSE`
- Create: `LICENSE.md`
- Create: `NEWS.md`
- Create: `R/acpr-package.R`
- Create: `tests/testthat.R`
- Create: `tests/testthat/test-package.R`
- Create: `AGENTS.md`
- Modify: `README.md` (replace `OWNER/acpr` with `freestatman/acpr`)

**Interfaces:**
- Consumes: none
- Produces: loadable `acpr` R package skeleton with `testthat` edition 3, roxygen2 markdown config, `acp_supported_version()` returning `"0.22.0"`.

- [ ] **Step 1: Create `DESCRIPTION`, `LICENSE`, `LICENSE.md`, `NEWS.md`, `NAMESPACE`, `tests/testthat.R`, `AGENTS.md`, and update `README.md`**

Create standard r-lib `DESCRIPTION` with `Package: acpr`, `Version: 0.0.0.9000`, `Authors@R: person("Freeman", "Wang", email = "shuaichengwang@gmail.com", role = c("aut", "cre"))`, `License: MIT + file LICENSE`, `Depends: R (>= 4.1.0)`, `Imports: cli, ellmer, httr2, jsonlite, lifecycle, processx, rlang`, `Suggests: shiny, shinychat, testthat (>= 3.0.0), withr`, `Config/testthat/edition: 3`, `Roxygen: list(markdown = TRUE)`.

- [ ] **Step 2: Write failing test in `tests/testthat/test-package.R`**

```r
test_that("acp_supported_version returns pinned acpx version string", {
  expect_identical(acp_supported_version(), "0.22.0")
})
```

- [ ] **Step 3: Run test to verify it fails**

Run: `Rscript -e 'testthat::test_local(filter = "package")'`
Expected: FAIL with `could not find function "acp_supported_version"`

- [ ] **Step 4: Implement `R/acpr-package.R` with package docs and `acp_supported_version()`**

Define `#' @keywords internal` `"_PACKAGE"`, import `rlang` `%||%` and `lifecycle::deprecated`, and export `acp_supported_version()` returning `"0.22.0"`. Run `roxygen2::roxygenise()`.

- [ ] **Step 5: Run test to verify it passes**

Run: `Rscript -e 'roxygen2::roxygenise(); testthat::test_local(filter = "package")'`
Expected: PASS (1 test passed, 0 failures)

- [ ] **Step 6: Commit**

```bash
git add DESCRIPTION NAMESPACE LICENSE LICENSE.md NEWS.md README.md AGENTS.md R/acpr-package.R man/ tests/testthat.R tests/testthat/test-package.R
git commit -m "chore: scaffold acpr package skeleton"
```

---

### Task 2: Classed Error Conditions and Exit-Code Mapping

**Files:**
- Create: `R/errors.R`
- Create: `tests/testthat/test-errors.R`

**Interfaces:**
- Consumes: `cli::cli_abort()`, `rlang::caller_env()`
- Produces:
  - `acpr_abort(message, class = NULL, ..., call = rlang::caller_env())`: throws error with class `c(class, "acpr_error")`.
  - `acpr_exit_code_class(status)`: maps integer exit code (`1` -> `"acpr_error_agent"`, `2` -> `"acpr_error_usage"`, `3` -> `"acpr_error_timeout"`, `4` -> `"acpr_error_no_session"`, `5` -> `"acpr_error_permission_denied"`, `130` -> `"acpr_error_interrupted"`, other non-zero -> `"acpr_error_agent"`).
  - `acpr_abort_exit_code(status, stderr = "", cmd = "acpx", call = rlang::caller_env())`: raises the mapped classed error with actionable next-step bullet.

- [ ] **Step 1: Write failing tests in `tests/testthat/test-errors.R`**

```r
test_that("acpr_abort attaches subclass and parent acpr_error", {
  err <- rlang::catch_cnd(acpr_abort("Missing binary.", class = "acpr_error_not_installed"))
  expect_s3_class(err, "acpr_error_not_installed")
  expect_s3_class(err, "acpr_error")
})

test_that("acpr_exit_code_class maps all documented acpx exit codes", {
  expect_identical(acpr_exit_code_class(1L), "acpr_error_agent")
  expect_identical(acpr_exit_code_class(2L), "acpr_error_usage")
  expect_identical(acpr_exit_code_class(3L), "acpr_error_timeout")
  expect_identical(acpr_exit_code_class(4L), "acpr_error_no_session")
  expect_identical(acpr_exit_code_class(5L), "acpr_error_permission_denied")
  expect_identical(acpr_exit_code_class(130L), "acpr_error_interrupted")
  expect_identical(acpr_exit_code_class(99L), "acpr_error_agent")
})

test_that("acpr_abort_exit_code includes stderr detail and actionable hint", {
  expect_error(
    acpr_abort_exit_code(5L, stderr = "all requests denied"),
    class = "acpr_error_permission_denied"
  )
  expect_error(
    acpr_abort_exit_code(3L, stderr = "exceeded 30s"),
    class = "acpr_error_timeout"
  )
  expect_error(
    acpr_abort_exit_code(4L, stderr = "no session"),
    class = "acpr_error_no_session"
  )
})
```

- [ ] **Step 2: Run test to verify it fails**

Run: `Rscript -e 'testthat::test_local(filter = "errors")'`
Expected: FAIL with `could not find function "acpr_abort"`

- [ ] **Step 3: Implement `R/errors.R`**

Implement internal helpers `acpr_abort()`, `acpr_exit_code_class()`, and `acpr_abort_exit_code()` using `cli::cli_abort()`. Each exit code message includes what failed, trimmed stderr (if non-empty), and a concrete next-step `i` bullet.

- [ ] **Step 4: Run test to verify it passes**

Run: `Rscript -e 'testthat::test_local(filter = "errors")'`
Expected: PASS (3 tests passed, 0 failures)

- [ ] **Step 5: Commit**

```bash
git add R/errors.R tests/testthat/test-errors.R
git commit -m "feat: add classed acpr error conditions and exit-code mapping"
```

---

### Task 3: Node & `acpx` Resolution, Version Checks, and `acp_install()`

**Files:**
- Create: `R/acpx-resolve.R`
- Create: `R/acpx-install.R`
- Create: `tests/testthat/test-acpx-resolve.R`

**Interfaces:**
- Consumes: `acp_supported_version()`, `acpr_abort()`
- Produces:
  - `acp_min_node_version()` -> `"22.13.0"`
  - `acp_managed_dir()` -> `file.path(tools::R_user_dir("acpr", "data"), "acpx")`
  - `acp_node_path()` -> path to `node` or `""`
  - `acp_node_version(node = acp_node_path())` -> `package_version` or `NULL`
  - `check_node_version(min = acp_min_node_version(), node = acp_node_path(), call = rlang::caller_env())` -> raises `acpr_error_node_version` if missing or `< min`
  - `acp_path(error = TRUE, call = rlang::caller_env())` -> resolves `options(acpr.acpx_path)` > `ACPR_ACPX` > managed dir bin > `Sys.which("acpx")`; errors with `acpr_error_not_installed` when `error = TRUE` and not found
  - `acp_version()` (exported) -> character scalar version string from `acpx --version`
  - `acp_install(version = acp_supported_version(), force = FALSE)` (exported) -> installs `acpx@<version>` via `npm` into `acp_managed_dir()`, returns path to installed binary invisibly.

- [ ] **Step 1: Write failing tests in `tests/testthat/test-acpx-resolve.R`**

```r
test_that("acp_path follows precedence order and ignores empty ACPR_ACPX", {
  tmp_opt <- withr::local_tempfile()
  tmp_env <- withr::local_tempfile()
  writeLines("#!/bin/sh", tmp_opt)
  writeLines("#!/bin/sh", tmp_env)

  withr::local_options(acpr.acpx_path = tmp_opt)
  withr::local_envvar(ACPR_ACPX = tmp_env)
  expect_identical(acp_path(), tmp_opt)

  withr::local_options(acpr.acpx_path = NULL)
  expect_identical(acp_path(), tmp_env)

  withr::local_envvar(ACPR_ACPX = "")
  res <- acp_path(error = FALSE)
  expect_true(is.null(res) || nzchar(res))
})

test_that("acp_path raises acpr_error_not_installed when nothing is found", {
  withr::local_options(acpr.acpx_path = NULL)
  withr::local_envvar(ACPR_ACPX = "")
  testthat::local_mocked_bindings(
    acp_managed_bin = function() "",
    acp_which = function(cmd) ""
  )
  expect_error(acp_path(error = TRUE), class = "acpr_error_not_installed")
  expect_null(acp_path(error = FALSE))
})

test_that("check_node_version errors on missing or old node and passes on >= 22.13.0", {
  expect_error(check_node_version(node = ""), class = "acpr_error_node_version")

  testthat::local_mocked_bindings(
    acp_node_version = function(node = NULL) numeric_version("20.11.0")
  )
  expect_error(check_node_version(node = "/usr/bin/node"), class = "acpr_error_node_version")

  testthat::local_mocked_bindings(
    acp_node_version = function(node = NULL) numeric_version("22.13.0")
  )
  expect_identical(check_node_version(node = "/usr/bin/node"), numeric_version("22.13.0"))
})
```

- [ ] **Step 2: Run test to verify it fails**

Run: `Rscript -e 'testthat::test_local(filter = "acpx-resolve")'`
Expected: FAIL with `could not find function "acp_path"`

- [ ] **Step 3: Implement `R/acpx-resolve.R` and `R/acpx-install.R`**

Implement `acp_min_node_version()`, `acp_managed_dir()`, `acp_managed_bin()` (handling `.cmd` on Windows), `acp_which()`, `acp_node_path()`, `acp_node_version()`, `check_node_version()`, `acp_path()`, exported `acp_version()`, and exported `acp_install(version = acp_supported_version(), force = FALSE)`. Run `roxygen2::roxygenise()`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `Rscript -e 'roxygen2::roxygenise(); testthat::test_local(filter = "acpx-resolve")'`
Expected: PASS (3 tests passed, 0 failures)

- [ ] **Step 5: Commit**

```bash
git add R/acpx-resolve.R R/acpx-install.R man/ NAMESPACE tests/testthat/test-acpx-resolve.R
git commit -m "feat: add Node/acpx resolution, version checks, and acp_install()"
```

---

### Task 4: Raw ACP JSON-RPC NDJSON Event Parser

**Files:**
- Create: `R/events.R`
- Create: `tests/testthat/test-events.R`

**Interfaces:**
- Consumes: `jsonlite::fromJSON()`
- Produces:
  - `parse_acp_ndjson(lines)` -> list of classed `"acpr_event"` lists, each with `type` (`"message_chunk"`, `"thought_chunk"`, `"tool_call"`, `"tool_call_update"`, `"plan"`, `"permission_request"`, `"result"`, `"error"`, `"unknown"`), `text` (character or `NULL`), `stop_reason` (character or `NULL`), and `raw` (parsed JSON object or raw line string for `"malformed"`).
  - `acp_events_text(events)` -> single character string concatenating all `"message_chunk"` `text` entries in order (`""` if none).
  - `acp_events_thinking(events)` -> single character string concatenating all `"thought_chunk"` `text` entries in order (`""` if none).
  - `acp_events_stop_reason(events)` -> character scalar stop reason from the last `"result"` event, or `NA_character_`.

- [ ] **Step 1: Write failing tests in `tests/testthat/test-events.R`**

```r
test_that("parse_acp_ndjson parses message, thought, tool_call, result, and skips blank/malformed lines", {
  lines <- c(
    "",
    '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"Thinking..."}}}}',
    '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hello "}}}}',
    '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"tool_call","title":"Read README.md","status":"completed"}}}',
    "not valid json at all",
    '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"world!"}}}}',
    '{"jsonrpc":"2.0","id":"req-1","result":{"stopReason":"end_turn"}}'
  )

  events <- parse_acp_ndjson(lines)
  types <- vapply(events, `[[`, character(1), "type")
  expect_identical(
    types,
    c("thought_chunk", "message_chunk", "tool_call", "malformed", "message_chunk", "result")
  )
  expect_identical(acp_events_text(events), "Hello world!")
  expect_identical(acp_events_thinking(events), "Thinking...")
  expect_identical(acp_events_stop_reason(events), "end_turn")
})

test_that("parse_acp_ndjson handles JSON-RPC errors and empty input", {
  expect_identical(parse_acp_ndjson(character()), list())
  expect_identical(acp_events_text(list()), "")
  expect_identical(acp_events_stop_reason(list()), NA_character_)

  err_line <- '{"jsonrpc":"2.0","id":"req-1","error":{"code":-32000,"message":"boom"}}'
  ev <- parse_acp_ndjson(err_line)
  expect_identical(ev[[1]]$type, "error")
  expect_identical(ev[[1]]$text, "boom")
})
```

- [ ] **Step 2: Run test to verify it fails**

Run: `Rscript -e 'testthat::test_local(filter = "events")'`
Expected: FAIL with `could not find function "parse_acp_ndjson"`

- [ ] **Step 3: Implement `R/events.R`**

Implement `parse_acp_ndjson()`, `parse_acp_event()`, `acp_events_text()`, `acp_events_thinking()`, and `acp_events_stop_reason()`. Map `session/update` `sessionUpdate` values (`agent_message_chunk`, `agent_thought_chunk`, `tool_call`, `tool_call_update`, `plan`), `session/request_permission` -> `permission_request`, `result$stopReason` -> `result`, `error` -> `error`.

- [ ] **Step 4: Run test to verify it passes**

Run: `Rscript -e 'testthat::test_local(filter = "events")'`
Expected: PASS (2 tests passed, 0 failures)

- [ ] **Step 5: Commit**

```bash
git add R/events.R tests/testthat/test-events.R
git commit -m "feat: add raw ACP JSON-RPC NDJSON event parser"
```

---

### Task 5: CLI Runner (`acpx_run`), `acp_exec()`, and `acp_exec_events()`

**Files:**
- Create: `R/acpx-run.R`
- Create: `R/exec.R`
- Create: `tests/testthat/test-exec.R`

**Interfaces:**
- Consumes: `acp_path()`, `check_node_version()`, `acpr_abort_exit_code()`, `parse_acp_ndjson()`, `acp_events_text()`
- Produces:
  - `acpx_run(args, cwd = NULL, stdin = NULL, timeout = NULL, env = NULL, call = rlang::caller_env())` -> list(`stdout`, `stderr`, `status`) from `processx::run()`; maps non-zero status via `acpr_abort_exit_code()`.
  - `acp_permission_args(permissions, cwd_is_temp = FALSE)` -> character vector of CLI flags (`--deny-all`, `--approve-reads`, `--approve-all`, plus `--no-fs`, `--no-terminal` when `permissions == "deny-all"` and `cwd_is_temp`, plus `--non-interactive-permissions deny`).
  - `acp_exec(prompt, agent = "claude", ..., cwd = NULL, permissions = c("deny-all", "approve-reads", "approve-all"), model = NULL, timeout = NULL)` (exported) -> character scalar assistant text.
  - `acp_exec_events(prompt, agent = "claude", ..., cwd = NULL, permissions = c("deny-all", "approve-reads", "approve-all"), model = NULL, timeout = NULL)` (exported) -> list of `"acpr_event"` objects.

- [ ] **Step 1: Write failing tests in `tests/testthat/test-exec.R`**

```r
test_that("acp_exec validates arguments and builds plain-chat flags by default", {
  expect_error(acp_exec("hi", extra = 1), class = "rlib_error_dots_nonempty")
  expect_error(acp_exec("hi", permissions = "yolo"), class = "rlang_error")

  captured <- NULL
  ndjson <- paste(
    '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hi there"}}}}',
    '{"jsonrpc":"2.0","id":"req-1","result":{"stopReason":"end_turn"}}',
    sep = "\n"
  )
  testthat::local_mocked_bindings(
    acpx_run = function(args, cwd = NULL, stdin = NULL, timeout = NULL, env = NULL, call = rlang::caller_env()) {
      captured <<- list(args = args, cwd = cwd, stdin = stdin)
      list(stdout = ndjson, stderr = "", status = 0L)
    }
  )

  out <- acp_exec("hello", agent = "claude")
  expect_identical(out, "Hi there")
  expect_true("--format" %in% captured$args && "json" %in% captured$args)
  expect_true("--json-strict" %in% captured$args)
  expect_true("--deny-all" %in% captured$args)
  expect_true("--no-fs" %in% captured$args)
  expect_true("--no-terminal" %in% captured$args)
  expect_false(dir.exists(captured$cwd)) # temp dir cleaned up after exec
})

test_that("acp_exec preserves explicit cwd and passes model and permissions", {
  proj_dir <- withr::local_tempdir()
  captured <- NULL
  ndjson <- '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"ok"}}}}'

  testthat::local_mocked_bindings(
    acpx_run = function(args, cwd = NULL, stdin = NULL, timeout = NULL, env = NULL, call = rlang::caller_env()) {
      captured <<- list(args = args, cwd = cwd)
      list(stdout = ndjson, stderr = "", status = 0L)
    }
  )

  ev <- acp_exec_events("check", agent = "codex", cwd = proj_dir, permissions = "approve-reads", model = "gpt-5.4")
  expect_length(ev, 1L)
  expect_true(dir.exists(proj_dir))
  expect_true("--approve-reads" %in% captured$args)
  expect_false("--no-fs" %in% captured$args)
  expect_true(all(c("--model", "gpt-5.4") %in% captured$args))
})
```

- [ ] **Step 2: Run test to verify it fails**

Run: `Rscript -e 'testthat::test_local(filter = "exec")'`
Expected: FAIL with `could not find function "acp_exec"`

- [ ] **Step 3: Implement `R/acpx-run.R` and `R/exec.R`**

Implement `acpx_run()` using `processx::run()` with `error_on_status = FALSE`, checking `check_node_version()` and `acp_path()`, and calling `acpr_abort_exit_code()` on non-zero exit.
Implement `acp_permission_args()`, `acp_exec()`, and `acp_exec_events()` with `rlang::check_dots_empty()`, `rlang::arg_match()`, and `withr::defer(unlink(tmp_cwd, recursive = TRUE))` when `cwd` is `NULL`. When `agent` starts with a command/space or `agent_cmd` is needed internally, support both built-in agent names and `--agent <cmd>` (via `I("...")` or internal helper for fake-agent testing). Run `roxygen2::roxygenise()`.

- [ ] **Step 4: Run test to verify it passes**

Run: `Rscript -e 'roxygen2::roxygenise(); testthat::test_local(filter = "exec")'`
Expected: PASS (2 tests passed, 0 failures)

- [ ] **Step 5: Commit**

```bash
git add R/acpx-run.R R/exec.R man/ NAMESPACE tests/testthat/test-exec.R
git commit -m "feat: add acpx_run(), acp_exec(), and acp_exec_events()"
```

---

### Task 6: Agent Registry (`acp_agents()`) and Diagnostics (`acp_sitrep()`)

**Files:**
- Create: `R/agents.R`
- Create: `R/sitrep.R`
- Create: `tests/testthat/test-agents-sitrep.R`

**Interfaces:**
- Consumes: `acp_node_path()`, `acp_node_version()`, `acp_min_node_version()`, `acp_path()`, `acp_version()`, `acp_supported_version()`, `acp_which()`
- Produces:
  - `acp_agents()` (exported) -> `data.frame` with columns `name` (character), `tier` (integer: `1L` for `claude`, `codex`, `gemini`, `copilot`, `opencode`, `qwen`, `pi`; `2L` for others like `cursor`), `command` (character: binary checked on PATH), `installed` (logical).
  - `acp_sitrep()` (exported) -> prints `cli` status report (Node, acpx, Tier-1 agents) and invisibly returns a `"acpr_sitrep"` list with fields `node`, `acpx`, `agents`.

- [ ] **Step 1: Write failing tests in `tests/testthat/test-agents-sitrep.R`**

```r
test_that("acp_agents returns all 7 tier-1 agents with expected columns", {
  df <- acp_agents()
  expect_s3_class(df, "data.frame")
  expect_named(df, c("name", "tier", "command", "installed"))
  tier1 <- df$name[df$tier == 1L]
  expect_setequal(tier1, c("claude", "codex", "gemini", "copilot", "opencode", "qwen", "pi"))
  expect_type(df$installed, "logical")
})

test_that("acp_sitrep returns structured status without throwing when acpx is missing", {
  testthat::local_mocked_bindings(
    acp_node_path = function() "/usr/bin/node",
    acp_node_version = function(node = NULL) numeric_version("22.13.0"),
    acp_path = function(error = TRUE, call = rlang::caller_env()) NULL,
    acp_which = function(cmd) if (cmd == "claude") "/usr/local/bin/claude" else ""
  )

  out <- suppressMessages(acp_sitrep())
  expect_s3_class(out, "acpr_sitrep")
  expect_true(out$node$ok)
  expect_false(out$acpx$installed)
  expect_true(out$agents$installed[out$agents$name == "claude"])
})
```

- [ ] **Step 2: Run test to verify it fails**

Run: `Rscript -e 'testthat::test_local(filter = "agents-sitrep")'`
Expected: FAIL with `could not find function "acp_agents"`

- [ ] **Step 3: Implement `R/agents.R` and `R/sitrep.R`**

Implement `acp_agents()` and `acp_sitrep()` using `cli::cli_h1()`, `cli::cli_alert_success()`, `cli::cli_alert_warning()`, `cli::cli_alert_danger()`, `cli::cli_alert_info()`. Run `roxygen2::roxygenise()`.

- [ ] **Step 4: Run test to verify it passes**

Run: `Rscript -e 'roxygen2::roxygenise(); testthat::test_local(filter = "agents-sitrep")'`
Expected: PASS (2 tests passed, 0 failures)

- [ ] **Step 5: Commit**

```bash
git add R/agents.R R/sitrep.R man/ NAMESPACE tests/testthat/test-agents-sitrep.R
git commit -m "feat: add acp_agents() registry and acp_sitrep() diagnostics"
```

---

### Task 7: Thin Sessions API (`acp_sessions()`, `acp_session_new()`, `acp_session_close()`, `acp_session_history()`)

**Files:**
- Create: `R/sessions.R`
- Create: `tests/testthat/test-sessions.R`

**Interfaces:**
- Consumes: `acpx_run()`, `jsonlite::fromJSON()`
- Produces:
  - `acp_sessions(agent = "claude", cwd = ".")` (exported) -> calls `acpx --format json --cwd <cwd> <agent> sessions list --local` and returns parsed list/data.frame.
  - `acp_session_new(agent = "claude", name = NULL, cwd = ".")` (exported) -> calls `acpx --format json --cwd <cwd> <agent> sessions new [--name <name>]` and returns parsed JSON record.
  - `acp_session_close(agent = "claude", name = NULL, cwd = ".")` (exported) -> calls `acpx --format json --cwd <cwd> <agent> sessions close [<name>]` and returns parsed result invisibly.
  - `acp_session_history(agent = "claude", name = NULL, cwd = ".", limit = 20L)` (exported) -> calls `acpx --format json --cwd <cwd> <agent> sessions history [<name>] --limit <limit>` and returns parsed history list.

- [ ] **Step 1: Write failing tests in `tests/testthat/test-sessions.R`**

```r
test_that("session functions construct exact acpx subcommands and parse JSON", {
  calls <- list()
  testthat::local_mocked_bindings(
    acpx_run = function(args, cwd = NULL, ...) {
      calls[[length(calls) + 1L]] <<- args
      list(stdout = '{"acpxRecordId":"rec-1","created":true}', stderr = "", status = 0L)
    }
  )

  res_new <- acp_session_new("claude", name = "work", cwd = ".")
  expect_identical(res_new$acpxRecordId, "rec-1")
  expect_true(all(c("claude", "sessions", "new", "--name", "work") %in% calls[[1]]))

  acp_session_close("claude", name = "work", cwd = ".")
  expect_true(all(c("claude", "sessions", "close", "work") %in% calls[[2]]))

  acp_session_history("codex", name = "work", cwd = ".", limit = 10L)
  expect_true(all(c("codex", "sessions", "history", "work", "--limit", "10") %in% calls[[3]]))

  acp_sessions("claude", cwd = ".")
  expect_true(all(c("claude", "sessions", "list", "--local") %in% calls[[4]]))
})
```

- [ ] **Step 2: Run test to verify it fails**

Run: `Rscript -e 'testthat::test_local(filter = "sessions")'`
Expected: FAIL with `could not find function "acp_session_new"`

- [ ] **Step 3: Implement `R/sessions.R`**

Implement `acp_sessions()`, `acp_session_new()`, `acp_session_close()`, `acp_session_history()` with input validation (`is.character`, `limit` positive integer) and JSON parsing. Run `roxygen2::roxygenise()`.

- [ ] **Step 4: Run test to verify it passes**

Run: `Rscript -e 'roxygen2::roxygenise(); testthat::test_local(filter = "sessions")'`
Expected: PASS (1 test passed, 0 failures)

- [ ] **Step 5: Commit**

```bash
git add R/sessions.R man/ NAMESPACE tests/testthat/test-sessions.R
git commit -m "feat: add thin acp_session_*() wrappers"
```

---

### Task 8: Phase 0 Spikes — Scripted Fake ACP Agent, Live `acpx` Integration Test, and `design/00-spikes.md`

**Files:**
- Create: `tests/testthat/fixtures/fake-agent.mjs`
- Create: `tests/testthat/test-integration-fake-agent.R`
- Create: `design/00-spikes.md`

**Interfaces:**
- Consumes: `acp_install()`, `acp_exec()`, `acp_exec_events()`, `acp_events_text()`, `acp_events_thinking()`, `ellmer::chat_openai_compatible()`
- Produces:
  - Zero-dependency Node.js ACP v1 stdio fake agent (`tests/testthat/fixtures/fake-agent.mjs`) implementing JSON-RPC 2.0 `initialize`, `session/new`, `session/prompt` (streaming `agent_thought_chunk`, `agent_message_chunk`, and `end_turn` — plus `FAKE_AGENT_MODE=error|permission` modes).
  - End-to-end integration test driving `fake-agent.mjs` through real `acpx@0.22.0` via `acp_exec()` and `acp_exec_events()`.
  - Spike report `design/00-spikes.md` documenting results of Phase 0 spikes (a) `acpx/runtime` vs CLI spawning, (b) `ellmer::chat_openai_compatible()` streaming + `preserve_thinking`, (c) fake ACP agent through `acpx`, (d) prefix-fingerprint conversation mapping, (e) tool-bridge feasibility.

- [ ] **Step 1: Write failing integration test in `tests/testthat/test-integration-fake-agent.R`**

```r
test_that("acp_exec drives scripted fake ACP agent end-to-end through acpx", {
  skip_if(is.null(acp_path(error = FALSE)), "acpx not installed")
  fixture <- testthat::test_path("fixtures", "fake-agent.mjs")
  expect_true(file.exists(fixture))

  agent_cmd <- I(paste("node", shQuote(normalizePath(fixture))))
  events <- acp_exec_events("hello fake", agent = agent_cmd)
  expect_identical(acp_events_text(events), "Echo: hello fake")
  expect_identical(acp_events_thinking(events), "Considering prompt.")
  expect_identical(acp_events_stop_reason(events), "end_turn")
})
```

- [ ] **Step 2: Run test to verify it fails (after ensuring `acpx@0.22.0` is installed via `acp_install()` if needed)**

Run: `Rscript -e 'pkgload::load_all(); if (is.null(acp_path(error = FALSE))) acp_install(); testthat::test_local(filter = "integration-fake-agent")'`
Expected: FAIL because `fixtures/fake-agent.mjs` does not exist yet

- [ ] **Step 3: Implement `tests/testthat/fixtures/fake-agent.mjs` and run Phase 0 spikes**

Write minimal zero-dependency Node.js JSON-RPC 2.0 ACP stdio agent in `tests/testthat/fixtures/fake-agent.mjs` handling `initialize`, `session/new`, `session/prompt`, `session/cancel`.
Run the real `acpx/runtime` import check and `ellmer::chat_openai_compatible()` streaming/thinking spike against a tiny ephemeral Node HTTP server in a scratch check, and record all findings and the go/no-go decision in `design/00-spikes.md`.

- [ ] **Step 4: Run integration test and full suite**

Run: `Rscript -e 'testthat::test_local()'`
Expected: PASS (all tests pass, 0 failures, 0 skipped)

- [ ] **Step 5: Commit**

```bash
git add tests/testthat/fixtures/fake-agent.mjs tests/testthat/test-integration-fake-agent.R design/00-spikes.md
git commit -m "feat: add scripted fake ACP agent, e2e test, and Phase 0 spike report"
```

---

### Task 9: GitHub Actions CI Workflows and `R CMD check` Verification

**Files:**
- Create: `.github/workflows/R-CMD-check.yaml`
- Create: `.github/workflows/pkgdown.yaml`
- Create: `.github/workflows/test-coverage.yaml`
- Create: `.Rbuildignore`

**Interfaces:**
- Consumes: full `acpr` package
- Produces: CRAN-clean `R CMD check` (0 errors, 0 warnings, 0 notes) and standard `r-lib/actions` workflows (macOS, Windows, Ubuntu with Node 22).

- [ ] **Step 1: Create `.Rbuildignore` and `.github/workflows/{R-CMD-check,pkgdown,test-coverage}.yaml`**

Exclude `^\.github$`, `^plan\.md$`, `^VISION\.md$`, `^AGENTS\.md$`, `^design$`, `^docs$`, `^\.worktrees$`, `^\.superpowers$`, `^README\.Rmd$` in `.Rbuildignore`. Configure `R-CMD-check.yaml` using `r-lib/actions/setup-r@v2`, `actions/setup-node@v4` (Node 22), `npm install -g acpx@0.22.0`, and `r-lib/actions/check-r-package@v2`.

- [ ] **Step 2: Run full `rcmdcheck::rcmdcheck()`**

Run: `Rscript -e 'res <- rcmdcheck::rcmdcheck(args = "--no-manual", error_on = "warning"); print(res)'`
Expected: 0 errors, 0 warnings, 0 notes

- [ ] **Step 3: Commit**

```bash
git add .Rbuildignore .github/workflows/
git commit -m "ci: add r-lib GitHub Actions workflows and .Rbuildignore"
```
