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

write_test_npm_shim <- function(path, target) {
  fixture <- testthat::test_path("fixtures", "npm-acpx.cmd")
  lines <- readLines(fixture)
  writeLines(sub("node_modules\\pinned-acpx\\dist\\cli.js", target, lines, fixed = TRUE), path)
}

write_test_acpx_manifest <- function(package_dir, name = "acpx", bin = "dist/cli.js",
                                     runtime = "./dist/runtime.js") {
  jsonlite::write_json(
    list(name = name, type = "module", bin = list(acpx = bin), exports = list("./runtime" = runtime)),
    file.path(package_dir, "package.json"),
    auto_unbox = TRUE
  )
}

write_test_managed_launcher <- function(modules, cli) {
  bin_dir <- file.path(modules, ".bin")
  dir.create(bin_dir)
  if (.Platform$OS.type == "windows") {
    write_test_npm_shim(file.path(bin_dir, "acpx.cmd"), "..\\acpx\\dist\\cli.js")
  } else {
    stopifnot(file.symlink(cli, file.path(bin_dir, "acpx")))
  }
}

test_that("a global Windows npm shim selects its aliased acpx runtime", {
  prefix <- file.path(withr::local_tempdir(), ".bin")
  shim <- file.path(prefix, "acpx.cmd")
  runtime <- file.path(prefix, "node_modules", "pinned-acpx", "dist", "runtime.js")
  cli <- file.path(dirname(runtime), "cli.js")
  decoy <- file.path(prefix, "node_modules", "acpx", "dist", "runtime.js")
  dir.create(dirname(runtime), recursive = TRUE)
  dir.create(dirname(decoy), recursive = TRUE)
  file.create(cli, runtime, decoy)
  write_test_acpx_manifest(file.path(prefix, "node_modules", "pinned-acpx"))
  withr::local_options(acpr.acpx_path = shim)
  testthat::local_mocked_bindings(acp_managed_bin = function() "")

  for (fixture in c("npm-acpx.cmd", "npm-acpx-cmd-shim-9.0.2.cmd")) {
    file.copy(testthat::test_path("fixtures", fixture), shim, overwrite = TRUE)
    expect_identical(acp_acpx_runtime_path(), normalizePath(runtime, winslash = "/"))
  }

  unlink(cli)
  expect_error(acp_acpx_runtime_path(), class = "acpr_error_not_installed")
  file.create(cli)
  unlink(runtime)
  expect_error(acp_acpx_runtime_path(), class = "acpr_error_not_installed")
})

test_that("a local Windows npm shim follows its target through linked directories", {
  modules <- file.path(withr::local_tempdir(), "node_modules")
  shim <- file.path(modules, ".bin", "acpx.cmd")
  runtime <- file.path(modules, "acpx", "dist", "runtime.js")
  dir.create(dirname(shim), recursive = TRUE)
  dir.create(dirname(runtime), recursive = TRUE)
  file.create(file.path(dirname(runtime), "cli.js"), runtime)
  write_test_acpx_manifest(file.path(modules, "acpx"))
  write_test_npm_shim(shim, "..\\acpx\\dist\\cli.js")
  withr::local_options(acpr.acpx_path = shim)

  expect_identical(acp_acpx_runtime_path(), normalizePath(runtime, winslash = "/"))

  if (.Platform$OS.type != "windows") {
    store <- file.path(dirname(modules), "package-store")
    stopifnot(file.rename(modules, store), file.symlink(store, modules))
    expect_identical(acp_acpx_runtime_path(), normalizePath(runtime, winslash = "/"))
  }
})

test_that("arbitrary wrappers cannot select a neighboring runtime for the bridge", {
  prefix <- withr::local_tempdir()
  modules <- file.path(prefix, "node_modules")
  runtime <- file.path(modules, "acpx", "dist", "runtime.js")
  dir.create(dirname(runtime), recursive = TRUE)
  file.create(runtime)

  wrapper <- file.path(prefix, "acpx")
  writeLines(c("#!/bin/sh", 'exec /pinned/bin/acpx "$@"'), wrapper)
  withr::local_options(acpr.acpx_path = wrapper)
  testthat::local_mocked_bindings(acp_managed_bin = function() "")
  expect_identical(acp_path(), wrapper)
  expect_error(acp_acpx_runtime_path(), class = "acpr_error_not_installed")

  dir.create(file.path(modules, ".bin"))
  shim <- file.path(modules, ".bin", "acpx.cmd")
  file.create(file.path(dirname(runtime), "cli.js"))
  write_test_acpx_manifest(file.path(modules, "acpx"))
  write_test_npm_shim(shim, "..\\acpx\\dist\\cli.js")
  withr::local_options(acpr.acpx_path = shim)
  original <- readLines(shim)
  expect_identical(acp_acpx_runtime_path(), normalizePath(runtime, winslash = "/"))

  writeLines(c('@node "C:\\pinned\\dist\\cli.js" %*', "exit /b", original), shim)
  expect_error(acp_acpx_runtime_path(), class = "acpr_error_not_installed")
  writeLines(c(original, "rem unexpected command"), shim)
  expect_error(acp_acpx_runtime_path(), class = "acpr_error_not_installed")
})

test_that("a selected CLI and runtime must match the acpx package declarations", {
  package_dir <- withr::local_tempdir()
  dist <- file.path(package_dir, "dist")
  dir.create(dist)
  cli <- file.path(dist, "cli.js")
  runtime <- file.path(dist, "runtime.js")
  writeLines("// project wrapper", cli)
  file.create(runtime)
  withr::local_options(acpr.acpx_path = cli)
  testthat::local_mocked_bindings(acp_managed_bin = function() "")

  expect_error(acp_acpx_runtime_path(), class = "acpr_error_not_installed")
  write_test_acpx_manifest(package_dir, name = "wrapper")
  expect_error(acp_acpx_runtime_path(), class = "acpr_error_not_installed")
  write_test_acpx_manifest(package_dir, bin = "dist/wrapper.js")
  expect_error(acp_acpx_runtime_path(), class = "acpr_error_not_installed")
  write_test_acpx_manifest(package_dir, bin = "./dist/cli.js")
  expect_error(acp_acpx_runtime_path(), class = "acpr_error_not_installed")
  write_test_acpx_manifest(package_dir, runtime = "./dist/custom.js")
  expect_error(acp_acpx_runtime_path(), class = "acpr_error_not_installed")
})

test_that("bridge recovery is classed when an acpx file disappears during resolution", {
  prefix <- normalizePath(withr::local_tempdir(), winslash = "/")
  package_dir <- file.path(prefix, "pinned-acpx")
  dist <- file.path(package_dir, "dist")
  dir.create(dist, recursive = TRUE)
  cli <- file.path(dist, "cli.js")
  runtime <- file.path(dist, "runtime.js")
  manifest <- file.path(package_dir, "package.json")
  shim <- file.path(prefix, "acpx.cmd")
  write_test_npm_shim(shim, "pinned-acpx\\dist\\cli.js")

  managed <- ""
  is_valid_file <- acp_is_valid_file
  testthat::local_mocked_bindings(
    acp_managed_bin = function() managed,
    acp_is_valid_file = function(path) {
      valid <- is_valid_file(path)
      if (valid && identical(path, disappearing)) unlink(path)
      valid
    }
  )
  withr::local_options(acpr.acpx_path = shim)

  for (disappearing in c(cli, manifest, runtime)) {
    file.create(cli, runtime)
    write_test_acpx_manifest(package_dir)
    expect_error(acp_acpx_runtime_path(), "acp_install\\(\\)", class = "acpr_error_not_installed")
  }

  file.create(runtime)
  managed <- shim
  disappearing <- runtime
  override <- file.path(prefix, "wrapper")
  file.create(override)
  withr::local_options(acpr.acpx_path = override)
  expect_error(acp_acpx_runtime_path(), "acp_uninstall\\(\\)", class = "acpr_error_not_installed")
})

test_that("bridge startup replaces inherited runtime and control settings", {
  node_version <- acp_node_version()
  skip_if(is.null(node_version) || node_version < acp_min_node_version(), "Requires a supported Node.js")
  package_dir <- withr::local_tempdir()
  dist <- file.path(package_dir, "dist")
  dir.create(dist)
  cli <- file.path(dist, "cli.js")
  runtime <- file.path(dist, "runtime.js")
  file.create(cli)
  file.copy(testthat::test_path("fixtures", "selected-runtime.mjs"), runtime)
  write_test_acpx_manifest(package_dir)
  withr::local_options(acpr.acpx_path = cli)
  withr::local_envvar(
    ACPR_ACPX_RUNTIME = file.path(dist, "parent-runtime.js"),
    ACPR_BRIDGE_TOKEN = "parent-token",
    ACPR_BRIDGE_PORT = "invalid"
  )

  bridge <- AcpBridge$new()
  on.exit(bridge$stop(), add = TRUE)
  info <- bridge$start()
  expect_gt(info$port, 0L)
  expect_true(bridge$request("GET", "/health")$ok)
  models <- bridge$request("GET", "/v1/models")
  expect_identical(models$data[[1]]$id, "selected-runtime-model")

  req <- httr2::request(paste0(info$url, "/health"))
  req <- httr2::req_headers(req, Authorization = "Bearer parent-token")
  req <- httr2::req_error(req, is_error = function(resp) FALSE)
  expect_identical(httr2::resp_status(httr2::req_perform(req)), 401L)
})

test_that("bridge startup gives managed recovery for runtime import failures", {
  node_version <- acp_node_version()
  skip_if(is.null(node_version) || node_version < acp_min_node_version(), "Requires a supported Node.js")
  package_dir <- withr::local_tempdir()
  dist <- file.path(package_dir, "dist")
  dir.create(dist)
  cli <- file.path(dist, "cli.js")
  runtime <- file.path(dist, "runtime.js")
  file.create(cli, runtime)
  write_test_acpx_manifest(package_dir)
  withr::local_options(acpr.acpx_path = cli)
  bridge <- AcpBridge$new()
  on.exit(bridge$stop(), add = TRUE)

  script <- acp_bridge_script()
  remove_runtime <- TRUE
  testthat::local_mocked_bindings(
    acp_managed_bin = function() cli,
    acp_bridge_script = function() {
      if (remove_runtime) unlink(runtime)
      script
    }
  )
  reinstall <- "acp_uninstall\\(\\).*acp_install\\(\\)"
  expect_error(bridge$start(), reinstall, class = "acpr_error_not_installed")

  remove_runtime <- FALSE
  writeLines('import "./missing-dependency.js";', runtime)
  err <- expect_error(bridge$start(), reinstall, class = "acpr_error_not_installed")
  expect_match(conditionMessage(err), "missing-dependency.js", fixed = TRUE)
  expect_false(bridge$is_alive())

  file.copy(testthat::test_path("fixtures", "selected-runtime.mjs"), file.path(dist, "complete.mjs"))
  exports <- c("createAcpRuntime", "createAgentRegistry", "inspectAgentModels")
  for (invalid in exports) {
    writeLines(c(
      sprintf('export { %s } from "./complete.mjs";', paste(setdiff(exports, invalid), collapse = ", ")),
      sprintf("export const %s = null;", invalid)
    ), runtime)
    err <- expect_error(bridge$start(), reinstall, class = "acpr_error_not_installed")
    expect_match(conditionMessage(err), invalid, fixed = TRUE)
    expect_false(bridge$is_alive())
  }

  script <- file.path(package_dir, "no-handshake.mjs")
  writeLines(c(
    'await new Promise((resolve) => process.stderr.write("startup output\\n".repeat(10000), resolve));',
    'process.stderr.write("Startup failed", () => process.exit(2));'
  ), script)
  expect_error(bridge$start(), "Startup failed", class = "acpr_error_agent")
})

test_that("Unix npm symlinks resolve to the runtime beside cli.js", {
  skip_on_os("windows")
  prefix <- withr::local_tempdir()
  dist <- file.path(prefix, "lib", "node_modules", "acpx", "dist")
  bin <- file.path(prefix, "bin")
  dir.create(dist, recursive = TRUE)
  dir.create(bin)
  cli <- file.path(dist, "cli.js")
  runtime <- file.path(dist, "runtime.js")
  file.create(cli, runtime, file.path(bin, "runtime.js"))
  write_test_acpx_manifest(dirname(dist))
  link <- file.path(bin, "acpx")
  file.symlink(cli, link)
  withr::local_options(acpr.acpx_path = link)

  expect_identical(acp_acpx_runtime_path(), normalizePath(runtime, winslash = "/"))

  unlink(runtime)
  stopifnot(file.symlink(file.path(bin, "runtime.js"), runtime))
  expect_error(acp_acpx_runtime_path(), class = "acpr_error_not_installed")
})

test_that("the bridge uses the selected CLI even when a managed runtime exists", {
  modules <- file.path(withr::local_tempdir(), "node_modules")
  managed <- file.path(modules, "acpx")
  managed_dist <- file.path(managed, "dist")
  managed_cli <- file.path(managed_dist, "cli.js")
  managed_runtime <- file.path(managed_dist, "runtime.js")
  dir.create(managed_dist, recursive = TRUE)
  file.create(managed_cli, managed_runtime)
  write_test_acpx_manifest(managed)
  write_test_managed_launcher(modules, managed_cli)
  testthat::local_mocked_bindings(acp_managed_dir = function() dirname(modules))
  withr::local_options(acpr.acpx_path = NULL)
  withr::local_envvar(ACPR_ACPX = "")

  expect_identical(acp_acpx_runtime_path(), normalizePath(managed_runtime, winslash = "/"))

  package_dir <- withr::local_tempdir()
  dist <- file.path(package_dir, "dist")
  dir.create(dist)
  cli <- file.path(dist, "cli.js")
  runtime <- file.path(dist, "runtime.js")
  file.create(cli, runtime)
  write_test_acpx_manifest(package_dir)
  withr::local_options(acpr.acpx_path = cli)

  expect_identical(acp_acpx_runtime_path(), normalizePath(runtime, winslash = "/"))
})

test_that("launcher classification follows case-insensitive filesystem lookup", {
  prefix <- withr::local_tempdir()
  modules <- file.path(prefix, "NODE_MODULES")
  shim <- file.path(modules, ".BIN", "acpx.cmd")
  dist <- file.path(modules, "acpx", "dist")
  cli <- file.path(dist, "CLI.JS")
  runtime <- file.path(dist, "runtime.js")
  dir.create(dirname(shim), recursive = TRUE)
  dir.create(dist, recursive = TRUE)
  file.create(cli, runtime)
  write_test_acpx_manifest(dirname(dist))
  write_test_npm_shim(shim, "..\\acpx\\dist\\CLI.JS")

  if (!file.exists(file.path(dist, "cli.js"))) {
    file.create(file.path(dist, "cli.js"))
    withr::local_options(acpr.acpx_path = cli)
    expect_error(acp_acpx_runtime_path(), class = "acpr_error_not_installed")
    withr::local_options(acpr.acpx_path = shim)
    expect_error(acp_acpx_runtime_path(), class = "acpr_error_not_installed")
  } else {
    withr::local_options(acpr.acpx_path = shim)
    expect_identical(acp_acpx_runtime_path(), normalizePath(runtime, winslash = "/"))
    withr::local_options(acpr.acpx_path = cli)
    expect_identical(acp_acpx_runtime_path(), normalizePath(runtime, winslash = "/"))
    expect_true(acp_path_component_matches(cli, "cli.js"))
  }
})

test_that("clearing broken CLI overrides selects the managed runtime", {
  modules <- file.path(withr::local_tempdir(), "node_modules")
  runtime <- file.path(modules, "acpx", "dist", "runtime.js")
  cli <- file.path(dirname(runtime), "cli.js")
  override <- file.path(withr::local_tempdir(), "acpx.cmd")
  file.create(override, file.path(dirname(override), "runtime.js"))
  testthat::local_mocked_bindings(
    acp_managed_dir = function() dirname(modules),
    acp_which = function(cmd) override
  )
  withr::local_options(acpr.acpx_path = NULL)
  withr::local_envvar(ACPR_ACPX = "")
  expect_error(acp_acpx_runtime_path(), "acp_install\\(\\)", class = "acpr_error_not_installed")
  dir.create(dirname(runtime), recursive = TRUE)
  file.create(cli)
  write_test_acpx_manifest(file.path(modules, "acpx"))
  write_test_managed_launcher(modules, cli)
  reinstall <- "acp_uninstall\\(\\).*acp_install\\(\\)"
  expect_error(acp_acpx_runtime_path(), reinstall, class = "acpr_error_not_installed")
  withr::local_options(acpr.acpx_path = override)
  expect_error(acp_acpx_runtime_path(), reinstall, class = "acpr_error_not_installed")
  withr::local_options(acpr.acpx_path = NULL)
  file.create(runtime)
  expect_identical(acp_acpx_runtime_path(), normalizePath(runtime, winslash = "/"))

  withr::local_options(acpr.acpx_path = override)
  withr::local_envvar(ACPR_ACPX = override)
  expect_error(acp_acpx_runtime_path(), "acpr.acpx_path", class = "acpr_error_not_installed")
  withr::local_options(acpr.acpx_path = NULL)
  expect_error(acp_acpx_runtime_path(), "ACPR_ACPX", class = "acpr_error_not_installed")
  withr::local_envvar(ACPR_ACPX = "")
  expect_identical(acp_acpx_runtime_path(), normalizePath(runtime, winslash = "/"))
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

test_that("acp_path ignores directories and non-character options", {
  d <- withr::local_tempdir()
  withr::local_options(acpr.acpx_path = d)
  withr::local_envvar(ACPR_ACPX = d)
  testthat::local_mocked_bindings(
    acp_managed_bin = function() "",
    acp_which = function(cmd) ""
  )
  expect_null(acp_path(error = FALSE))

  withr::local_options(acpr.acpx_path = 123)
  expect_null(acp_path(error = FALSE))
})

test_that("acp_install rejects NA version and missing npm", {
  testthat::local_mocked_bindings(
    check_node_version = function(...) numeric_version("22.13.0"),
    acp_managed_bin = function() "",
    acp_which = function(cmd) ""
  )
  expect_error(acp_install(version = NA_character_), class = "acpr_error_usage")
  expect_error(acp_install(version = "0.22.0"), class = "acpr_error_not_installed")
})
