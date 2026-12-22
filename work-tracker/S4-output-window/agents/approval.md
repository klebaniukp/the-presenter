# Approval panel: S4 exit-code review findings

Findings: `review-exits.md` (1–3), reviewed at commit `f757257`. Approvers, round 1: A1-low, A1-medium, A1-low (extra; the random pick was skill 1), A2-low, A2-medium. They read the findings, not the code.

| Id | A1-low | A1-med | A1-extra | A2-low | A2-med | Settled | Severity |
|---|---|---|---|---|---|---|---|
| 1 | DOWNGRADE:Should fix | KEEP | KEEP | KEEP | KEEP | round 1, kept | Blocking (median) |
| 2 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Should fix |
| 3 | KEEP | KEEP | KEEP | Should fix | Should fix | round 1, kept | Minor (median) |

Questions from approvers on finding 1 (settled, so not sent back to the reviewer; passed to the coder as checks instead): does the fix cover a real trap, also on a background thread after `NSApplication` exists; does a test or `self-check` fail if the fix is removed; can the owner end a frozen process from Terminal with a key press.

## Triage (orchestrator, 2026-12-22)

I read the quoted lines for findings 1 and 2 in the source (`SystemExits.swift` `watchSignals`: only SIGINT, SIGTERM, SIGHUP and the stop signals are handled; `OutputSession.swift`: a returned display calls `orderIn()` without `safetyCheck`). Read, not run; the reviewer's probe was not re-run by me.

- Fix all three. 1 before any live run, with a windowless probe for a real trap on the main thread and on a background thread, and a check that fails if the fix is removed.
- The reviewer's order for the live runs (exits that end by themselves first) goes into the run sheet.
