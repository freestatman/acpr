## Local R CMD check results (--no-manual)

0 errors | 0 warnings | 0 notes

* This is a new release.

## Notes for CRAN reviewers

* `acpr` connects R and `ellmer` to external Agent Client Protocol (ACP) coding
  agents via `acpx`, which requires Node.js (>= 22.13.0) as declared in
  `SystemRequirements`.
* `acp_install()` optionally downloads the tested `acpx` CLI via `npm` into
  `tools::R_user_dir("acpr", "data")` **only** when explicitly called by the
  user. Neither package load, tests, nor examples download files or write to the
  user's home directory.
* All automated tests run subscription-free. Agent integration tests use a
  scripted fake ACP agent (`tests/testthat/fixtures/fake-agent.mjs`) and skip
  when `acpx` is unavailable.
