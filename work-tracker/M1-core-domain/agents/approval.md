# Approval panel: M1 review findings

Findings: `review-reducer.md` (R1–R7), `review-models-persistence.md` (F1–F7), `review-security.md` (S1–S4). Approvers, round 1: A1-low, A1-medium, A2-low, A2-medium, A2-low (extra; the random pick was skill 2). They read the findings, not the code. K = KEEP, D = DROP, SF = Should fix, Mi = Minor (a severity in a cell is that approver's DOWNGRADE, or a request for a higher one).

| Id | A1-low | A1-med | A2-low | A2-med | A2-extra | Settled | Severity |
|---|---|---|---|---|---|---|---|
| R1 | K | K | K | K | K | round 1, kept | Should fix |
| R2 | K | K | K | K | K | round 1, kept | Should fix |
| R3 | K | K | K | K | K | round 1, kept | Should fix |
| R4 | K | K | K | K | K | round 1, kept | Should fix |
| R5 | K | Mi | K | K | K | round 1, kept | Should fix (median) |
| R6 | K | K | K | K | K | round 1, kept | Minor |
| R7 | K | K | K | K | SF | round 1, kept | Minor (median) |
| F1 | K | Mi | K | K | K | round 1, kept | Should fix (median) |
| F2 | K | D | K | K | K | round 1, kept; duplicate of R3 | Should fix |
| F3 | K | K | K | K | K | round 1, kept | Minor |
| F4 | K | D | K | SF | SF | round 1, kept; duplicate of S1 | Minor (lower middle) |
| F5 | D | K | K | K | K | round 1, kept | Minor |
| F6 | K | K | K | K | K | round 1, kept | Minor |
| F7 | K | K | K | K | K | round 1, kept | Minor |
| S1 | Mi | Mi | K | K | K | round 1, kept | Should fix (median) |
| S2 | Mi | Mi | K | Mi | K | round 1, kept | Minor (median) |
| S3 | K | D | K | K | K | round 1, kept; duplicate of F3 | Minor |
| S4 | D | D | K | K | K | round 2, kept as revised by the reviewer (documentation only): both A1 approvers changed to KEEP | Minor |

## Triage (orchestrator, 2026-12-22)

I read each report's quoted lines and sequences; I did not re-run the reviewers' scratch sequences myself before the fix round. Each fix must come with a test that fails without it, which is the check I re-run.

- Fix in code: R1, R2, R3 (with F2), R4, R5, R6, F1, F3 (with S3), S1 (with F4), S2.
- Fix by tests: R7 (four rows), F7 (three tests).
- F5: no code now. Restore not reporting situational, cover or the save date is recorded for M9; the stored file already holds all three.
- F6: a stated rule (item ids are unique across loop, situational and queue) in the source; enforcing it belongs to ingest (M7).
- R3 and R4 change behaviour the approved spec states or implies: the spec's cells are corrected in the same change, and R4 and the new duration limits (S2) are added to the owner's open questions (issue #6) as defaults he can overrule.
- S4: fix as revised: one comment on the `log` effect saying that logs carry ids, never titles, paths or failure reasons.

Round 2 deviation: only the two A1 approvers were asked again. The three A2 approvers had voted KEEP at Minor and the revision kept Minor, so their votes could not change the outcome.
