Status: static stage implemented and reviewed (2026-12-22), three pull requests open; the live stage waits for the owner (issue #24)

# S4 Output window + curtain (spike)

Source: `docs/WORK_PLAN.md` → Phase 0 → S4; design in `docs/discovery/01-architecture-and-format-handling.md`.

Approach, same as S2/S3: two stages.
1. Static stage (no owner needed): a throwaway tool under `Spikes/output-window/` with unit tests for everything that can be tested without looking at a screen; `FINDINGS.md` with every row `not run`; a run sheet.
2. Live stage (owner): run the sheet with a second display, Keynote and PowerPoint; fill `FINDINGS.md`; decide "curtain works" or "compositor needed".
