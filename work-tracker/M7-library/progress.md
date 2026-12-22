# Progress: M7 library

- 2026-12-22: task folder created on branch `feat/m7-library` (from `feat/m4-9-review`). Planner started (Opus medium).
- 2026-12-22: spec written by the planner (`spec.md`, 388 lines; units U1–U10 in five waves). I read the outline and every unit against the task: each has files, dependencies and headless tests; no change in PresenterCore; one small change in PresenterPlayers (the safe-mode manifest becomes public, version 1 unchanged). Not re-run by me: the planner's probes (deflate and CRC without a dependency, XMLParser and entity bombs, cut-off images, PowerPoint's fonts being invisible to CoreText, PDF page timing).
- Six defaults flagged for the owner: https://github.com/klebaniukp/the-presenter/issues/42. None blocks.
- Starting U1 (Sonnet low), then U2 (Sonnet high).
- 2026-12-22: U1 (manifest public, Sonnet low) accepted in 1 round. My re-run: players 114 tests pass, no warnings. Not re-run by me: the coder's key-rename mutation and `scripts/test.sh` (run by the coder). Next: U2 (types, record, helpers; Sonnet high).
