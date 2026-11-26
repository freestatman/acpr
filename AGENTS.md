# acpr Agent Guide

## Commands

- Document (roxygen2): `Rscript -e 'roxygen2::roxygenise()'`
- Run tests: `Rscript -e 'testthat::test_local()'`
- Run one test file: `Rscript -e 'testthat::test_local(filter = "<name>")'`
- Check package: `Rscript -e 'rcmdcheck::rcmdcheck(args = "--no-manual", error_on = "warning")'`

## Conventions

- Follow `VISION.md` and `plan.md`.
- Imports are restricted to `cli`, `ellmer`, `httr2`, `jsonlite`, `lifecycle`, `processx`, `R6`, `rlang`.
- Use `cli::cli_abort()` via `acpr_abort()` for all user-facing errors with a subclass inheriting from `"acpr_error"`.
- Check unused dots with `rlang::check_dots_empty()` and validate enums with `rlang::arg_match()`.
- Keep all automated tests subscription-free (pure unit tests or `tests/testthat/fixtures/fake-agent.mjs`).
