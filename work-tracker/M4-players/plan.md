Status: implemented and reviewed (2026-12-22); nine pull requests open, none merged. "On the output display" waits for M2

# M4 Player protocol and own players

Source: `docs/WORK_PLAN.md` → Phase 1 → M4. Builds on M1 (`PresenterCore`, branch `fix/m1-review`, pull requests #8 to #23, none merged yet).

Why now: Phase 0's remaining work (the live runs of S1 to S4, and S5 to S7) needs the owner, hardware or the engines on screen. M4 does not depend on any spike result: PDF, image, video and HTML players are Presenter's own. Started so that work continues while the owner's items are open (owner's instruction, 2026-12-22). The output window that will host the players is M2 and waits for S4's live result; M4 renders into views or layers that M2 will host.
