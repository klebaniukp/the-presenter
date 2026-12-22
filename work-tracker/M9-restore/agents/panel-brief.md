# Approval panel brief: show session layer (2026-12-22)

You vote on a reviewer's findings. You read the findings, never the code. You give no verdict on the change.

- Findings with quoted evidence: `work-tracker/M9-restore/agents/review-session.md` (findings 1 to 7).
- Changed files: new package `Packages/PresenterSession` (`ShowSession.swift`, `ShowSession+Library.swift`, `SessionOutput.swift`, `StagePlan.swift`, `ShowSaver.swift`, `SessionPlaces.swift`, `SessionLog.swift`, tests) and in `Packages/PresenterCore` the saved interruption, `dismissResume` and `showEdited(_, resumable:)`.
- Acceptance: at launch the stage always comes up (library open bounded at 5 s, in-use retried, late open attached), the saved show is restored and refreshed from the library, the interrupted deck is offered as data and never started by itself, black stays black; while running, library changes reach the show as one edit and never disturb the stage; every transition is saved atomically, newest state only; an entry in use cannot be removed; `close` is bounded; a second running copy plays but never writes the first copy's show file.
- Project rules that matter: live-show paths never block, crash or show a modal; prefer degrading; no speculative hardening; do what was asked. Nothing uses this layer yet: the app's UI (M8) will.

Vote per finding: `KEEP`, `DOWNGRADE:<Blocking|Should fix|Minor>` or `DROP`, one line of reason, optional question for the reviewer.
Write nothing to the repository. Answer in your final message only, one line per finding.
