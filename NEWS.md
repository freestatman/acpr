# acpr 0.0.0.9000

* Initial package scaffold, `acpx` resolution/install helpers, NDJSON event parser, `acp_exec()`, `acp_agents()`, `acp_sitrep()`, and thin `acp_session_*()` wrappers.
* The bridge now loads the runtime from the selected `acpx` installation. At
  bridge startup, `acpr.acpx_path` takes precedence over `ACPR_ACPX`, followed by
  the managed copy and then `PATH`. If the selected installation lacks a
  runtime, repair it or switch to the managed copy. To switch, run
  `acp_install()` if the managed copy is absent and clear both overrides.
