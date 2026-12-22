# M1: fixes of the review findings

**All findings on the list are fixed, plus S4 as a comment (added during the work).** No fix conflicted with another contract. Tests: 86 pass (72 before), 1,152 parameterised cases (1,117 before). Not committed.

"Reverted" below means: the fix was taken out (or, for R7 and F7, the reviewer's mutation was put in), the full suite was run and failed in the tests named, and the source was restored. The diff checksum was the same before and after the 20 runs. Source paths are under `Packages/PresenterCore/Sources/PresenterCore/`.

## Findings

| Id | Change | Tests that fail when reverted |
|---|---|---|
| R1 | `ShowDraft+Transitions.swift:93` `move`: closes the guard, clears `isAtEnd`, sends. Used by Previous (`ShowDraft+Inputs.swift`) and by `returnTo` on stage (`ShowDraft+Commands.swift`) | `inputs`, `goCommands` (four cells), `nextBeforeThePositionReport` |
| R2 | `ShowDraft+Edits.swift:25`: a queue item on stage or starting that is in the new queue is the anchor | `currentItemRemovedAndPutBack`, `slot` ("item on stage removed and put back"), walk |
| R3, F2 | `ShowDraft+Player.swift:12`: only the count is taken from a report during a start | `playerEvents` (T, TL, BT), `reportWhileStartingKeepsTheRequestedSlide`, `interruptedStartKeepsTheRequestedSlide`, walk |
| R4 | `ShowState.swift:30` new stored field `Transition.anchorBefore`; restored in `ShowDraft+Commands.swift:64`; passed on to a second start of the same item in `ShowDraft+Transitions.swift:10`; steps back on edits in `ShowDraft+Edits.swift:21` | `anchor` (10 new rows), `cancelledStartIsNextAgain`, `goCommands`, `ladder`, `anchorRemovedDuringAStartThatIsCancelled`. The three parts were reverted separately |
| R5 | `ShowDraft+Transitions.swift:25`: `cancelPreload` before `start` when the path differs | `slot` ("changed libraryPath during another start"), `outdatedPreloadCancelledBeforeTheStart`, walk |
| R6 | `ShowDraft+Commands.swift:48`: `returnTo` into the deck that just ended keeps its mode. `goItem` still starts over with the real player | `backIntoADeckThatEndedInSafeMode` |
| R7 | Tests only | `configuredTransitionTimeout`; `backIntoADeckThatEndedInSafeMode` (previous); `resolve` ("slide below 1, on stage"; "removed loop, on stage") |
| F1 | `ShowSnapshot.swift:47`: `lastPresented` is replaced only when the deck was showing | `restore` (T, BT), `deckSeenBeforeTheOneStarting` |
| F3, S3 | `ShowStateStore.swift:27`: the name ends in a UUID; comment on `load` rewritten | `store` (`twoInOneSecond`) |
| S1, F4 | `ShowSnapshot.swift:34`: `lastToken` above 2^53 is `corrupt` | `errors` (3 rows), `store` (`impossibleToken`). `largestToken` checks that the bound itself loads and counts on |
| S2 | `Show.swift:44-48`: guard at most 60 s, timeout at most 300 s | `normalized` (5 new rows; the infinity and exact-limit rows also pass without the fix), `longDurationsShortened` (edit), `restoredShowIsNormalised` (file) |
| S4 | `ShowEffect.swift:49`: comment on `log`: carries the whole event, a backend records ids only, never titles, paths or failure reasons | Comment only |
| F6 | `Show.swift:16`: comment that ids are unique across the show and ingest must ensure it | Comment only |
| F7 | Tests only | `pendingEventsInTheOrderSent`; `effectsInOrder` (now compares `controller.state`); `restoredShowIsNormalised` |

The random walk has four new invariants: the anchor is in the queue; a queued deck on stage or starting is the anchor; the requested slide does not change during a start; no `start` with an outdated preload held. The runs for R2, R3, R4 (edits) and R5 each made the walk fail.

## Choices made

- **Position report during a start (R3).** The count is kept, because it is true whatever the slide. `isAtEnd` is dropped, because it belongs to the reported slide, not the requested one. `started` replaces the whole position.
- **`interrupted` for a starting deck (F1).** It is still that deck, at the requested slide. `state.lastPresented` is the deck the audience last saw. The app has both, with no new API. Limit: a starting deck that was also removed from the queue cannot be started by id after a restore.
- **Token bound (S1).** 2^53: at 1,000 tokens a second, over 280,000 years. No other stored counter is added to: player ids and guard tokens come from `lastToken`, and slides are only clamped.
- **Durations over the limit (S2)** become the limit. Infinity and NaN behave as before (guard off, timeout 10 s).
- **R4, "black or empty".** No operator command leads straight to an empty stage, and black only covers a start without cancelling it. So the cancelling commands are the go commands.
- **Golden files.** The version stays 1. The "a loop starting" file was deliberately regenerated to hold `anchorBefore`; the other file is unchanged. The field is optional, so files without it still load.

## Existing tests changed

- `restore` and `afterRestore`: T and BT no longer expect `lastPresented` to be overwritten.
- `asideNameTaken` is replaced by `twoInOneSecond`; the other store cases check the name's prefix.
- `queueReplacedInEveryState` compares the playback, not the whole content: in TL, `anchorBefore` steps back too.
- `ladder` and the table expect `anchorBefore`.

## Spec edits (`spec.md`)

1. Introduction: the code blocks under "Units of work" were not rewritten; the sources are right where they differ.
2. Design table: `queueAnchor`, `lastPresented`.
3. Contracts 1 (reports during a start), 3 (`isAtEnd` cleared by the core), 8 (`cancelPreload` on a changed path), 11 (no failure reasons either); "Persistence" (`interrupted`, `lastPresented`, token bound).
4. State table: the "Reading a cell" text (two terms); a sentence on the anchor in T and BT; `positionChanged(5)` in T, TL, BT; `previous` and `returnTo(A,7)` in E, G.
5. Edge cases: five new rows (safe mode after the end, Next right after Previous, remove and put back, cancelled start, one id used twice); two changed (moved-aside name, durations).

## Checks

| Command | Result |
|---|---|
| `swift test --package-path Packages/PresenterCore`, twice, each after a clean | exit 0, exit 0; `Test run with 86 tests in 0 suites passed`; 0 warnings |
| `scripts/test.sh` | exit 0; `All 1 packages passed` |
| Coverage with `--no-parallel` | exit 0; every source file 100% lines and regions (473 lines, 341 regions, 0 missed) |
| `git status --short --untracked-files=all` | the package, `spec.md` and this report; the review files in `agents/` untouched |

## Open points, not changed

Points 1 and 3 were fixed in round 2, below. Test counts and line numbers above are those of round 1.

1. **Crash during an unseen start.** Restore keeps the starting deck as the anchor. If the app then goes to the loop and the operator presses Next in queue, that deck is skipped, the same harm as R4. R4 covers only operator cancels. Restoring `anchorBefore` instead would be a small change. Reasoned, not run.
2. **Remove and put back while the deck is not on stage** (for example during the loop). The anchor stays one step back, so Next in queue plays that deck again. R2 covers only the deck on stage or starting. Reasoned, not run.
3. **Very small durations** (`1e-300`) are still accepted, as the lower limits were to stay.

## Not verified

Real players and a real effect handler, macOS 14 and 15, and a `save` racing `load` (the comment now forbids it; the code does not prevent it).

## Round 2

Open points 1 and 3 are fixed. Points 2 and 4 (the F1 limit: a starting deck removed from the queue cannot be started by id after a restore) stay as they are.

| Change | Where | Tests that fail when reverted |
|---|---|---|
| Restore after a crash during an unseen start of a queue item: the queue anchor is that start's `anchorBefore`, so the loop and then Next in queue starts that deck. `interrupted` and `lastPresented` are as in round 1 | `ShowSnapshot.swift:48` | `restore` and `afterRestore` (T, BT), `queueAfterACrashDuringAStart` (new, 5 rows: crash, restore, `goLoop`, `goNextInQueue`) |
| Lower limits in `Show.normalized()`: end guard 0.1 s, transition timeout 1 s. Zero, negative, NaN and infinity as before | `Show.swift:45-49` | `normalized` (5 new rows; `1e-300` for both and 0.99 s fail, the two exact-limit rows pass either way) |

A deck that was seen and was recovering in safe mode at the crash still counts as presented (a row in the new test).

Spec edits: the "Persistence" paragraph (anchor after such a restore); the edge case on durations (both limits, and what happens to unusable values).

Golden files: neither changed in this round.

Checks: `swift test` twice after a clean, exit 0 both times, `Test run with 87 tests in 0 suites passed`, 0 warnings, 1,162 parameterised cases. `scripts/test.sh` exit 0, `All 1 packages passed`. Coverage with `--no-parallel` exit 0, every source file 100% lines and regions (478 lines, 346 regions, 0 missed). `git status`: the same files as in round 1. The diff checksum was the same before and after the two reverts.
