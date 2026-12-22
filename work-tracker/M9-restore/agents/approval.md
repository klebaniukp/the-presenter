# Approval panel: show session layer (2026-12-22)

Five approvers (Sonnet): skill 1 at low and medium; skill 2 at low, medium and one extra low (random pick: 2). They read `review-session.md`, not the code.

| # | Finding | Round 1 votes | Settled | Severity |
|---|---|---|---|---|
| 1 | second copy overwrites the first copy's show file | 5 KEEP | round 1, kept | Should fix |
| 2 | `close` not bounded when the library hangs | 5 KEEP | round 1, kept | Should fix |
| 3 | late writes after `close` | 3 KEEP (all skill 2), 2 DROP | reviewer WITHDREW: the app's process ends at quit, so no held write can land (reasoned, not run); look again if M2/M8 keeps the app alive after `close` | dropped |
| 4 | deck removed from the queue while on stage is not refreshed | 4 KEEP, 1 DOWNGRADE:Should fix (upwards) | round 1, kept | Minor (median) |
| 5 | gap between the check and the delete in `remove` | 3 KEEP (all skill 2), 2 DROP | reviewer WITHDREW after measuring: 35 removals during five 1.8 GB imports took at most 12.6 ms | dropped |
| 6 | two copies save over a library that did not open | 4 KEEP, 1 DROP | round 1, kept | Minor: correct the comment, record as accepted, no lock file |
| 7 | resume offer gets the older version of a deck | 5 KEEP | round 1, kept | Minor |

No second voting round: the two unsettled findings were withdrawn by the reviewer.

Triage (orchestrator): 1, 2, 4, 7 fix; 6 comment and a risk line in the spec; 3 and 5 nothing, with the reviewer's condition on 3 recorded in the spec's risks.

Approvers' questions passed to the fix: after `close` gives up on the library, can the next launch still open it (2)? Does refreshing the on-stage item leave the loaded player untouched, and is the stale copy corrected by a restart (4)? Does leaving out `lastPresented` when ids match keep the saved item correct (7)?
