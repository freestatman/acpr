# acpr 0.0.0.9000

* Initial package scaffold, `acpx` resolution/install helpers, NDJSON event parser, `acp_exec()`, `acp_agents()`, `acp_sitrep()`, and thin `acp_session_*()` wrappers.
* The bridge now loads the runtime from the selected `acpx` installation,
  including through recognized Windows npm shims. See `?acp_bridge` for
  launcher compatibility and recovery.
