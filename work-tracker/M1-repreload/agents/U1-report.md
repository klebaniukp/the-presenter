# U1, waiting player: report

2026-12-22, branch `feat/m1-repreload`, not committed. Status: done. Everything under "Checks" was run.

## What changed

- `Item.swift`: `PlayerInputs` and `Item.playerInputs(for:)`, as in the contract.
- `ShowState.swift`: `PreloadSlot.inputs` (optional, internal).
- `ShowDraft+Preload.swift`: the slot is built with the inputs, so its existing comparison now sees them.
- `ShowDraft+Transitions.swift`: `begin` cancels a held preload whose inputs differ from the item's.
- `PlayerCoordinator.swift`: `takePreloaded` compares `playerInputs(for: .primary)`; `PlayerFactory`'s comment gains the spec's sentence.
- `work-tracker/M1-core-domain/spec.md`, contract 8: "player inputs" instead of "`libraryPath`".

Nothing of U2 was built or needed. `PresenterPlayers` is untouched.

## Tests (112 before, 117 after)

Added:
- `PreloadTests.waitingPlayerFollowsItsItem`: 13 rows, every edit row of the spec's U1 table, each with the exact full effect list.
- `PlayerTests.playerInputsCompared` (12 rows) and `playerInputsValues`.
- `PlayerCoordinatorTests.editedItemIsPreparedAgainAndThenUsed` (the K1 sequence) and `editedItemThatWillNotOpen` (failure rule: old player gone, one notice, cold start); `Harmless.safeAssets`.

Changed:
- `PreloadTests.outdatedPreloadCancelledBeforeTheStart`: now a table. The old case is its first row; the spec's two "then start" rows are added. It also checks that the slot is nil.
- `PreloadTests.slot` helper: includes the inputs.
- `InvariantTests`: three slot comparisons through one `slot` helper; `variant` also changes `pdfNotes` (10 %) and `kind` (5 %); an edit on a showing or empty stage may emit only preload, cancelPreload, persist and log; `seeds` 150 to 300.

Removed: no row. `Show.replacing` moved from `ShowEditTests.swift` to `Fixtures.swift`.

## Checks

| Check | Result |
|---|---|
| `swift build --build-tests`, from an empty build folder | exit 0, 0 warnings, "Build complete! (8,52 secs)" |
| `swift test` PresenterCore, three times | exit 0 each, "Test run with 117 tests in 0 suites passed" |
| Coverage command | the five changed source files 100 % of lines; total 99.84 % (`Player.swift` misses its one known line) |
| `swift test` PresenterPlayers, once | exit 0, "Test run with 119 tests in 8 suites passed" |
| Import grep | no match, as before |

Mutations. Each compiled, failed, and was restored (SHA-256 of the files equal before and after):

| Mutation | Failing tests |
|---|---|
| (i) always "same", in `updatePreload` | `waitingPlayerFollowsItsItem`, `slot`, `invariants` |
| (i) always "same", in `begin` | `outdatedPreloadCancelledBeforeTheStart`, `slot`, `invariants` |
| (i) always "same", in the coordinator | `unusablePreloadIsStopped` |
| (ii) title included | `waitingPlayerFollowsItsItem`, `playerInputsCompared`, `playerInputsValues`, `matchingPreloadIsReused` |
| (iii) old player kept when the new one fails | `editedItemThatWillNotOpen`, `editedItemIsPreparedAgainAndThenUsed`, `newPreloadStopsTheOld`, `droppedPreloadReportsNothing`, `noPlayerForAStartOrAPreload` |

Old snapshot: version stays 1. `golden` passes with its file text unchanged; that file has a preload slot without `inputs`. `restore` round-trips every state column, most of which now hold `inputs`.

## Differences from the spec

1. Two test files outside U1's list were touched: `Fixtures.swift` (item variants `moved`, `noted`, `newSafe`, `cosmetic`, `of(kind)`, shared by three test files) and `ShowEditTests.swift` (only the `replacing` helper moved out, to avoid a copy). U2 builds on both.
2. The walk items that need `isOutdated` or a restart (a primary start is never outdated; the two new tags) are left to U2.
3. `scripts/test.sh` was not run as a whole: `PresenterLibrary` belongs to other agents now.

## Not verified

- `PresenterLibrary` against this change.
- That an older build reads a file containing `inputs` (the spec reasons that it does).
- Real files or a real stage: the coordinator tests use fake players.
- Until U2, an item edited while it is starting or on stage keeps its old player, with no mark.
