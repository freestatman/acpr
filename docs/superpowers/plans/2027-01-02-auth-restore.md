# Restore local sign-in implementation plan

Goal: restore R and example-app login without changing the host login or broadening the single-user architecture.
Spec: docs/superpowers/specs/2027-01-02-auth-restore-design.md
- [x] Add regression tests for public exports and example module: blocked when unauthenticated, sign-in then reconnect, cancellation, unknown status fallback.
- [x] Export/document the existing status/start/poll/submit/cancel API.
- [x] Build one shared example-only Shiny authentication module, wire both apps to it, keep the native CLI auth state and explicit terminal fallback.
- [x] Run focused tests and full subscription-free test suite; regenerate docs and inspect the diff. No live account sign-in.
