# Progress: M4 players

- 2026-12-22: task folder created on branch `feat/m4-players` (from `fix/m1-review`). Planner started (Opus medium).
- 2026-12-22: spec written by the planner (`spec.md`, 401 lines; units U0–U8). I read the design, the player semantics, the hosting contract, the units and the questions against the task: every unit has files, dependencies and headless acceptance checks. Changes in PresenterCore are additive (two new files, one optional `Item` field; the reducer is untouched). Not re-run by me: the planner's probes (PDF rotation and crop, EXIF, headless video frames, the 33–35 ms loop point).
- U0 done by me: merged `fix/p0.0-review` into this branch so that `Packages/PresenterPlayers` exists; `scripts/test.sh` passes for all 6 packages. Until pull request #10 merges, M4 pull requests also show its files.
- Six defaults flagged for the owner: https://github.com/klebaniukp/the-presenter/issues/32. None blocks.
- Starting U1 (Sonnet low) on `feat/m4-1-protocol`.
- 2026-12-22: U1 (protocol and item option, Sonnet low) accepted in 1 round. My re-run: `swift test --package-path Packages/PresenterCore` 89 tests pass, no warnings; `scripts/test.sh` all 6 packages pass; I read the `Item.swift` diff. Not re-run by me: the coder's golden-file mutation. Nothing conforms to `Player` yet. Next: U2 (coordinator, core) and U3 (paged player, players package) in parallel; they own different packages.
