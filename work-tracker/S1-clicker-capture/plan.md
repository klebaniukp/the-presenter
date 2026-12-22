Status: static stage implemented and reviewed (2026-12-22), three pull requests open; the live stage waits for the owner (issues #1 and #28)

# S1 Clicker capture (spike)

Source: `docs/WORK_PLAN.md` → Phase 0 → S1; design in `docs/discovery/02-clicker-input-usb-and-bluetooth.md`.

Approach, same as S2/S3 and S4: two stages.
1. Static stage (no owner, no clicker): a throwaway tool under `Spikes/clicker-capture/` with unit tests for everything that can be tested without a device or a permission; `FINDINGS.md` with every row `not run`; a run sheet.
2. Live stage (owner): needs a clicker (issue #1: the owner chooses and buys one) and the Input Monitoring permission; fill the per-clicker table.

Decided already (CLAUDE.md, 2026-12-22): IOKit HID Manager, because CoreHID is macOS 15+ and the deployment target is macOS 14. The spike records the comparison, it does not reopen the choice without new evidence.
