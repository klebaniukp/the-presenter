# Approval panel: S1 reviews of units 2 and 3

Findings: `review-seize.md` (S1, S2, M1, M2) and `review-tap.md` (1 and 2, voted as T1 and T2). Approvers, round 1: A1-low, A1-medium, A2-low, A2-medium, A1-low (extra; the random pick was skill 1). They read the findings, not the code.

| Id | A1-low | A1-med | A2-low | A2-med | A1-extra | Settled | Severity (median) |
|---|---|---|---|---|---|---|---|
| S1 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Should fix |
| S2 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Should fix |
| M1 | KEEP | KEEP | Should fix | Should fix | KEEP | round 1, kept | Minor |
| M2 | KEEP | KEEP | Should fix | Should fix | KEEP | round 1, kept | Minor |
| T1 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Should fix |
| T2 | KEEP | KEEP | KEEP | KEEP | KEEP | round 1, kept | Minor |

No DROP vote, so no second round. Approvers' questions, passed to the coder as requirements:
- S2: the reset must also cover the refused-then-dropped cases, a removal seen in two steps, and one interface staying listed while the clicker is away.
- M2: say what verdict row 8 shows from a record with `tool: true, presses: 0`; it must not become `doesn't` from a reopen that failed.
- T1: writing "not measured" when more learned keys got through than the keyboard sent must not hide a real leaked clicker press (for example one press producing two events).

## Triage (orchestrator, 2026-12-22)

Fix all six, together with the planner's C28–C31. Both A2 approvers rated M1 higher because a false exit proof counts towards unlocking long seizes; it is fixed either way, with a sentence added to the spec (C33). I did not re-run the reviewers' probes; each fix comes with a test that fails without it.
