# Approval panel: spikes S2/S3 review findings

Findings: `review-spikes.md` (1–16). Approvers, round 1: A1-low, A1-medium, A1-low (extra; the random pick was skill 1), A2-low, A2-medium. They read the findings, not the code.

| Id | A1-low | A1-med | A1-extra | A2-low | A2-med | Settled | Severity |
|---|---|---|---|---|---|---|---|
| 1 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Should fix |
| 2 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Should fix |
| 3 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Should fix |
| 4 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Should fix |
| 5 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Should fix |
| 6 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Should fix |
| 7 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Should fix |
| 8 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Should fix |
| 9 | DOWNGRADE:Minor | KEEP | KEEP | KEEP | KEEP | round 1, kept | Should fix (median) |
| 10 | KEEP | KEEP | KEEP | KEEP | Should fix | round 1, kept | Minor (median) |
| 11 | KEEP | KEEP | KEEP | KEEP | Should fix | round 1, kept | Minor (median) |
| 12 | KEEP | DROP | DROP | KEEP | KEEP | round 1, kept (3 KEEP, both skills) | Minor |
| 13 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Minor |
| 14 | KEEP | DROP | DROP | KEEP | Should fix | round 1, kept (3 keeps, both skills) | Minor (median) |
| 15 | DROP | DROP | DROP | DROP | DROP | withdrawn by the reviewer after round 1 (no new evidence against the drop reasons) | dropped |
| 16 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Minor |

A2-medium's votes on 10, 11 and 14 asked for a higher severity than the reviewer's; counted as keeps at that severity.

## Triage (orchestrator, 2026-12-22)

For each kept finding I read the quoted lines in the source and they match the report (read, not run; the reviewer's probes against the fake apps were not re-run by me).

- Fix: 1–14 and 16. 13 is fixed as a known-limit line in `FINDINGS.md`, not in code. 14: notes carry the error code, not the app's error text.
- 15: dropped; the reviewer answered WITHDRAW. `review-spikes.md` still lists it, unchanged.
- Run sheet step 5 (`next --count 12` on a deck that needs 10 presses) stays as written: with finding 2 fixed the series stops when the show ends and says after which press.
