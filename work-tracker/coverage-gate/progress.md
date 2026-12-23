# Progress

## 2026-12-23

- Measured by the orchestrator at origin/main (own sources only, line coverage): Core 646/647, Players 1318/1326, Session 852/863, Library 5363/5648. Display, Input, Engines have no executable lines.
- Planner (Sonnet, medium) wrote `spec.md`. Orchestrator's check of the spec: read it against the task; re-checked four of its "verified" claims by grep (the one `AssetWriter(` call site, `Step.willCommit`, the downloader's own session configuration, `private final class XMLReading`).
- Open question for the owner: should `scripts/coverage.sh` be required before every PR (one line in `.claude/rules/working-rules.md`)? Until answered, the orchestrator runs it before each PR without changing the rules file.
- U1 (Sonnet, medium): `scripts/coverage.sh`, `scripts/coverage_report.py`, `scripts/coverage-floors.txt`, README line. Orchestrator read both scripts in full and re-ran: full run exit 0 (Core 99.85/99.78, Library 94.94/91.78, Players 99.40/94.89, Session 98.73/94.17, lines/regions); floor set to 100 gives exit 1 naming the package; removed floor line gives exit 2; unknown package gives exit 2. Not re-run by the orchestrator: the made-up report check, the forced test failure, the stale floor line check. Players regions differ between runs on the same code (94.76, 95.16, 94.89): U5 sets the final floors.
- U2, U3, U4 started in parallel in separate worktrees (branches `test/coverage-downloader`, `test/coverage-assets`, `test/coverage-storage`).
- U2 (PR #83), U3 (PR #84), U4 (PR #85): orchestrator read the production diffs and re-ran PresenterLibrary twice on each branch (411, 406, 411 tests, all passed). Own coverage read: Downloader 137/141, SetupContext 28/31, AssetWriter 389/393, XMLScan 297/297. U4's per-file figures are the coder's.
- Combined run of all four branches (local branch `tmp/coverage-all`, `scripts/coverage.sh`, exit 0): Library 98.48 lines / 94.75 regions (was 94.95 / 91.83); Core 99.85 / 99.78; Players 99.40 / 95.16; Session 98.73 / 94.17.
- Reviews (Opus, medium, reviewed at 3ce6858): `agents/review-script-downloader.md` no findings; `agents/review-assets-storage.md` one Should fix. Fewer than 3 findings, so no approval panel.
- Triage: the Should fix (cancel test passes when cancelling does nothing) is real: the orchestrator read the test and the 5 s give-up in `ImportFixtures.swift`. Sent to the U3 coder as a fix round. The reviewers' mutation runs and loaded runs were not re-run by the orchestrator.
- Found on the way: issue #86 (library lock sometimes still held just after release; coder's stress run, not reproduced by the orchestrator). Existing tests that failed in the reviewer's loaded runs are filed as a second issue.
