# Approval panel: P0.0 review findings

Round 1, 2026-12-22. Five approvers (findings text only, no code): A1-low, A1-medium, A1-low-extra (skill `review-approver-1`; the extra one was drawn at random: 1), A2-low, A2-medium (skill `review-approver-2`). Findings: R1–R3 from `review-scaffold.md`, S1–S4 from `review-security.md`.

| Finding | A1-low | A1-med | A1-extra | A2-low | A2-med | Result |
|---|---|---|---|---|---|---|
| R1 `check-app.sh` picks and kills a process it did not start; can report OK for a crashing app | KEEP | KEEP | KEEP | KEEP | KEEP | Kept, round 1, Should fix |
| R2 import guard misses four import spellings | KEEP | KEEP | KEEP | KEEP | KEEP | Kept, round 1, Minor |
| R3 missing entitlements end the script without its own message | DROP | DROP | DROP | KEEP | KEEP | Not settled in round 1 (a drop cannot settle in round 1) |
| S1 `.gitignore` misses key files (`*.p8`, `*.pem`, `*.key`, `.env.*`) | DOWNGRADE:Minor | DOWNGRADE:Minor | KEEP | KEEP | KEEP | Kept, round 1, Should fix (median) |
| S2 private details about the owner in public files | KEEP | KEEP | DOWNGRADE:Minor | KEEP | KEEP | Kept, round 1, Should fix (median) |
| S3 `check-app.sh` can kill a process it did not start | DROP | DROP | DROP | DROP | DROP | Duplicate of R1 (all five say so) |
| S4 home-directory paths reveal the user name | KEEP | KEEP | DROP | KEEP | KEEP | Kept, round 1, Minor |

No further round was run. Orchestrator's reasons:
- S3: every approver marks it a duplicate of R1, and R1's fix covers it. Merged into R1 instead of asking the reviewer to defend a duplicate.
- R3: three drops, two keeps. Triage decision (step 4) instead of a second round: skip. The script exits 1 in that case, so there is no false pass; only the message is unclear.

Approvers' questions and the answers (from `git log`): `.gitignore` was added in the first commit on `main`, not by the three pull requests; the lines in S2 and S4 are on `origin/main` too. Removing them from history needs a rewrite, which is the owner's decision.
