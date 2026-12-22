# U2, starting and on stage: report

2026-12-22, branch `feat/m1-repreload-stage`, not committed. Status: done. Everything under "Checks" was run.

## What changed

- `ShowState.swift`: `Playback.loaded` (optional, internal) and `Playback.isOutdated` (public, computed).
- `ShowDraft+Transitions.swift`: `begin` records in `loaded` what the player is made from.
- `ShowDraft+Edits.swift`: last in `replaceShow`, an unseen primary start whose inputs changed begins again at the same slide.
- `work-tracker/M4-players/spec.md`: one line under C13 pointing to the spec here.

No new event, effect or command. An item on stage gets no effect except `persist` and `log`: a waiting player may still be prepared again if the same edit changes that item too (U1).

**Stale answers** from the abandoned start are told apart by `PlaybackID`: a restart takes a new one. The coordinator drops events of a player that is not the current one, and the core ignores events and start timers with another id (`stale`, log only). Both checks existed before.

## Tests (117 before, 127 after)

Added in `ShowEditTests`:

| Test | Rows | Covers |
|---|---|---|
| `editLeavesThePlayerAlone` | 29 | On stage, under black, under freeze, guard open, ended, loop, situational, safe mode, and starts that must not restart. Edit twice, revert, remove and put back. Whole effect list is `[persist, log]` |
| `editRestartsAnUnseenStart` | 10 | Every restart row of the spec, plus freeze, the situational item, notes marked, twice, reverted. Whole state and whole effect list. Then the same edit again (log only), and five stale answers |
| `nextStartUsesTheNewVersion` | 6 | Loop and deck left and back, Previous on an ended deck, safe mode after a failure, a failure with no safe mode left, a restarted start that fails |
| `removedItemKeepsItsMark` | 3 | Removed while on stage, starting, or already outdated |
| `outdatedItemIsAlreadyThere` | 2 | `goLoop` and `goItem` for the item on stage: log only |
| `startingItemPutBackChanged`, `restartedStartStillCountsAsUnseen` | - | Removed and put back changed during a start; then `goLoop` clears the anchor |

Added elsewhere:
- `PlayerCoordinatorTests`: `editedItemStartsAgainWhileStarting` (order of calls, late events, both timers cancelled) and `editedItemOnStageIsNotTouched`.
- `PersistenceTests.outdatedDeckIsSavedAndRestored`: key `loaded`, version 1, restore gives the edited item and no mark.
- `InvariantTests`: a primary start is never outdated; `isOutdated` equals a comparison made from the start effects alone; an edit during a start is quiet or exactly one plain restart, never of a safe-mode start; tags "outdated on stage" and "restart by edit". Seeds stay at 300, as U1 left them.

Changed:
- `stageItemRefreshed`: also expects `isOutdated`.
- The hand-built `Playback` values in `TransitionTests` and `FailureLadderTests` now carry `loaded`.
- `Fixtures.swift`: `noSafe`.

Removed: the T, TL and BT rows of `stageItemRefreshed`. They expected a changed starting item to be left alone. Their replacements are the rows "a deck", "the loop" and "under black" of `editRestartsAnUnseenStart`.

## Checks

| Check | Result |
|---|---|
| `swift build --build-tests`, empty build folder | exit 0, 0 warnings, "Build complete! (7,77 secs)" |
| `swift test` PresenterCore, three times | exit 0 each, "Test run with 127 tests in 0 suites passed" |
| Coverage command | `ShowState.swift`, `ShowDraft+Edits.swift`, `ShowDraft+Transitions.swift` 100 % of lines; total 99.84 % (`Player.swift` misses its one known line) |
| `swift test` PresenterPlayers, once | exit 0, "Test run with 119 tests in 8 suites passed" |
| Import grep over `Sources` | no match |

Mutations. Each compiled and failed; the SHA-256 of every source file was the same before and after:

| Mutation | Failing tests |
|---|---|
| (i) on-stage edit restarts the player | `editLeavesThePlayerAlone`, `editedItemOnStageIsNotTouched`, `invariants` and 4 more |
| (i) on-stage edit sends `goTo` | `editLeavesThePlayerAlone`, `editedItemOnStageIsNotTouched`, `invariants`, `removedItemKeepsItsMark`, `stageItemRefreshed` |
| (ii) mark never cleared | `editLeavesThePlayerAlone`, `invariants`, `outdatedDeckIsSavedAndRestored`, `stageItemRefreshed` |
| (iii) unseen start not restarted | `editRestartsAnUnseenStart`, `editedItemStartsAgainWhileStarting`, `invariants` and 2 more |
| (iv) safe-mode start restarted, in primary or in safe mode (two runs) | `editLeavesThePlayerAlone`, `invariants` |
| (v) stale player event accepted by the core | `editRestartsAnUnseenStart`, `invariants`, `playerEvents`, `afterRestore` |
| (v) stale start timer accepted by the core | `editRestartsAnUnseenStart`, `afterRestore` |
| (v) stale event sent on by the coordinator | `editedItemStartsAgainWhileStarting`, `lateEventsAreDropped` |

The golden files pass with their text unchanged.

## Differences from the spec

1. The code is the contract as written. The spec says a removed item is "never outdated". Exactly: removal does not mark it, but an item that was already outdated stays marked, because its player still shows the old version.
2. Files outside U2's list: `Fixtures.swift` (`noSafe`) and `PersistenceTests.swift` (one test, for the saved key).
3. `scripts/test.sh` was not run as a whole: `PresenterLibrary` belongs to other agents now.

## Not verified

- `PresenterLibrary` against this change.
- That an older build reads a file containing `loaded` (the spec reasons that it does).
- A real curtain: a restart sends `showCurtain(.asSeen)` while the curtain is up (already listed for M2).
- Real files or engines: the coordinator tests use fake players.

## Review fix

2026-12-22, on top of 9db302c, not committed. Finding: Minor 1 in `review-core.md`.

`ShowDraft+EndOfDeck.swift`, `playerEnded`: whether the deck is a video now comes from `playback.loaded?.kind`, else from the item. New test `EndOfDeckTests.kindEditedOnStage`, two rows with exact effects: a deck edited into a video still opens the end guard; a video edited into a deck still goes on to the next item.

### Reads of player inputs in the reducer and coordinator

Found by searching `Show*.swift` and `PlayerCoordinator.swift` for `kind`, `libraryPath`, `pdfNotes`, `safeMode`, `directory`, `slideCount`, `mode`, `playerInputs` and every `.item`.

| Read | About | Result |
|---|---|---|
| `EndOfDeck`, `playerEnded`: `item.kind` | The running player | **Changed** to `loaded` |
| `Transitions`, `recover`: `failed.item.safeMode != nil`, then `begin(failed.item, .safeMode)` | The next start, which uses the new assets | Left; the spec asks for it |
| `Transitions`, `begin`: `item.safeMode?.slideCount`, `item.playerInputs` (`loaded`, held preload) | The start being made | Left |
| `Inputs`, Previous on an ended deck: `begin(playback.item)` | The next start | Left; the spec asks for it |
| `Commands`, `resolve` and `go`: `playback.item` for a removed item | The next start | Left |
| `Edits`, restart of an unseen start: `transition.to.item` | The next start | Left |
| `playback.mode`, `failed.mode`, `transition.to.mode` (`recover`, Previous, `go`, the restart) | The running player | Left; `mode` belongs to the playback, is constant, and no edit reaches it |
| `ShowState`, `isOutdated`: `item.playerInputs` | Compares both on purpose | Left |
| `Preload`, `updatePreload`: `libraryPath`, `playerInputs` | The waiting item | Left |
| `PlayerCoordinator`, `takePreloaded`: `held.item` | The copy the held player was made from | Left |

Reads that describe the item, not the player, and stay: `endPolicy(for: playback.item)` (`reachEnd`, `playerEnded`, `confirmEnd`: an edited policy applies at once), `item.id` (anchor, commands, notices), and the item copies in `lastPresented` and in a restored `interrupted` (used for a later start). Nothing in the reducer reads `title`.

**What remains:** a player in safe mode has no kind in `loaded`, so there the edited item's kind still decides, as before. A video playing in safe mode and edited into a deck would get the end guard, and the reverse. Closing it needs the kind stored with the playback; not done, as it is beyond the fix asked for.

### Checks

| Check | Result |
|---|---|
| `swift build --build-tests`, empty build folder | exit 0, 0 warnings, "Build complete! (7,61 secs)" |
| `swift test` PresenterCore, three times | exit 0 each, "Test run with 128 tests in 0 suites passed" (127 before) |
| Coverage | `ShowDraft+EndOfDeck.swift` 100 % of lines; total 99.84 % |
| Mutation: the old line put back | exit 1, both rows of `kindEditedOnStage` fail and nothing else; restored, same SHA-256 |

`PresenterPlayers` was not run again.
