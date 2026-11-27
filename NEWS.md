# acpr 0.0.0.9000

* Editing system instructions starts a fresh agent session with the revised
  conversation history. Closing a chat now removes its temporary working
  directory and preserves a caller-supplied project directory.

* Initial package scaffold, `acpx` resolution/install helpers, NDJSON event parser, `acp_exec()`, `acp_agents()`, `acp_sitrep()`, and thin `acp_session_*()` wrappers.
