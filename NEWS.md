# acpr 0.0.0.9000

* Initial package scaffold, `acpx` resolution/install helpers, NDJSON event parser, `acp_exec()`, `acp_agents()`, `acp_sitrep()`, and thin `acp_session_*()` wrappers.
* The bridge now loads the runtime from the selected `acpx` installation. At
  bridge startup, `acpr.acpx_path` takes precedence over `ACPR_ACPX`, followed by
  the managed copy and then `PATH`. For a custom wrapper, point the override
  directly to the installation's `cli.js`. To switch to the managed copy, clear
  both overrides. Run `acp_install()` if the managed copy is absent. If its
  launcher remains but the runtime is missing or fails to load, run
  `acp_uninstall()` followed by `acp_install()`.
