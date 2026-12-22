# U2: `PlayerCoordinator`

2026-12-22, branch `feat/m4-2-3-coordinator-paged`. Nothing committed.

## Changed (in `Packages/PresenterCore`, two new files)

- `Sources/PresenterCore/PlayerCoordinator.swift`: `PlayerFactory`, `StageOutput`, `PlayerCoordinator`, as the spec gives them. It compiled unchanged; I only added two comments and wrapped one `guard`.
- `Tests/PresenterCoreTests/PlayerCoordinatorTests.swift`: fake player, factory, output and manual sleep; every case in the U2 list; one end-to-end test with the real `ShowController` (loop, queue item, end, fallback; full call order pinned).

The reducer and all other existing files are unchanged.

## Checks

| Check | Result |
|---|---|
| `swift build --package-path Packages/PresenterCore` (fresh scratch path, also with `--build-tests`) | exit 0, `Build complete!`, no warnings |
| `swift test --package-path Packages/PresenterCore`, twice | exit 0 both, `Test run with 112 tests in 0 suites passed` (89 before) |
| The same, 20 more times in a row | no failure |
| Coverage of `PlayerCoordinator.swift` | regions 59/59, lines 111/111, functions 15/15; nothing uncovered |
| `git status --short` (mine) | `?? Sources/PresenterCore/PlayerCoordinator.swift`, `?? Tests/PresenterCoreTests/PlayerCoordinatorTests.swift`, this report |

Mutations, each restored byte-identical (compared, same SHA-1 as before):

| Mutation | Failing tests |
|---|---|
| i. events from a replaced player not dropped | `lateEventsAreDropped` |
| ii. mismatched preload forgotten without `stop` | `unusablePreloadIsStopped`, `droppedPreloadReportsNothing` |
| ii. `dropPreloaded` does not call `stop` | those two, `newPreloadStopsTheOld`, `noPlayerForAStartOrAPreload`, `preloadFailureIsReportedOnce` |
| iii. `cancelTimer` does not cancel the task | `cancelledTimersNeverFire`, `realSleepFiresAndCancels`, ladder, end to end |
| iii. fired task ignores cancellation | `cancelledTimersNeverFire`, `restartedTimerFiresOnce`, ladder, end to end |
| iv. started player not muted | `startFollowsTheCover`, `playerStartedUnderBlackIsMuted` |

Not run: `scripts/test.sh` (as instructed, U3 is being written in the same checkout).

## Differences from the spec

None in behaviour; no conflict with the M1 reducer found.

## For the planner

- **`preload()` can arrive after `start()` or after `stop()`** (tested). The preload task only gets a turn later, so a start or cancel in the same drain runs first. U3 and U6 players must treat `preload()` on a playing player as harmless (no reset) and on a stopped one as `.stopped`. The "Player semantics" table implies this but does not say it.
- **Logging:** the coordinator writes no log of its own. It forwards the core's `.log` effect (one entry per event, including those the coordinator sends) to `StageOutput`; `start`, `send`, `stop`, preload and timer effects are not logged one by one. This is what the spec code does.
- **Reasoned, not tested:** with U8's factory returning nil for primary PowerPoint and Keynote, each upcoming deck of that kind will show a "preload failed: format not supported" notice until M5 and M6 add the engines.

## Not verified

- No real player or output conforms to these protocols yet (U3, U8, M2).
- macOS 14 and 15; the build used Swift 6.4, and there is no CI with an older compiler (the isolated conformance `@MainActor ShowEffectHandler` needs a recent one).
