# U6 report: editing a running show

Status: done, not committed. Branch `feat/m1-6-show-edits`.

## Changed
Under `Packages/PresenterCore/`:
- `Sources/PresenterCore/ShowDraft+Edits.swift` (new): the spec's block, extracted by script, identical.
- `Sources/PresenterCore/ShowEvent.swift`: `ShowEvent.showEdited(Show)`.
- `Sources/PresenterCore/ShowReducer.swift`: the `.showEdited` arm.
- `Tests/PresenterCoreTests/ShowEditTests.swift` (new).
- `Tests/PresenterCoreTests/TransitionTests.swift`: `TableEvent.edit`; cell `untouched` (handled, nothing changes,
  cover and open guard included); row `showEdited(same show)` for all 13 columns (`edits`); two `allEvents`
  entries (same show, empty show).

The spec's code needed no fix, and no listed test disagrees with it.

## Tests added (cases)
`otherItemsEdited` 7, `currentItemRemoved` 3, `startingItemRemoved` 1, `anchorEdited` 7, `stageItemRefreshed` 10,
`editedPolicyApplies` 2, `policyEditedToHoldWithGuardOpen` 2 (through the real event; the hand-built
`policyEditedToHold` is left as it was), `situationalEditedWhileShowing` 3, `loopReplacedWhileShowing` 1,
`loopRemovedWhileShowing` 1, `returnToRemovedLastDeck` 1, `queueReplacedInEveryState` 13 (includes N, transitioning,
black, frozen, guard open), `repeatedIDsNormalised` 3, `unusableDurationsNormalised` 7, `edits` 13.
`everyStepLogsOnce` and `persistOnlyWhenChanged` grew from 234 to 260 cases each.

"Only persist and log" is checked by the `edited` helper in `ShowEditTests.swift`; `unusableDurationsNormalised`
checks it by count, because an event holding NaN does not equal itself.

## Checks
- `swift test --package-path Packages/PresenterCore` with a fresh `--scratch-path`: exit 0, 0 `warning:` lines,
  "Test run with 52 tests in 0 suites passed".
- `scripts/test.sh`: exit 0, "All 1 packages passed" (import guard tests are part of the run).
- `swift test --enable-code-coverage --no-parallel`: exit 0. `llvm-cov report` line coverage: Item 13/13,
  Show 27/27, Commands 56/56, Edits 30/30, EndOfDeck 34/34, Inputs 33/33, Player 28/28, Transitions 78/78,
  Reducer 25/25, State 28/28; TOTAL 352 lines, 0 missed. One region missed: `state.preload = nil` in
  `ShowDraft+Transitions.swift`; reachable only with U7.
- Mutation: the anchor steps forward instead of back when its item is removed. exit 1, 26 issues in
  `anchorEdited`, `currentItemRemoved`, `startingItemRemoved`, `returnToRemovedLastDeck`. Restored byte-identical
  (`cmp`); tests then exit 0, 52 passed.

## Behaviour of the spec's code worth knowing (reasoned from the code, no test of its own)
- `lastPresented` is not refreshed by an edit. A last deck that is edited after it was left and then removed is
  returned to with the copy from when it was left.
- The item on stage is refreshed by id alone, looking in the queue first, then loop, then situational. If one id is
  both a queue item and the loop or situational, the queue's copy wins whatever is on stage.

## Not verified
- Behaviour with real players (all of it is the pure reducer).
- Behaviour on macOS 14 and 15 (run on the development Mac only).

## For later units
- U7: an edit emits no preload effects yet; with `updatePreload()` before `finish` it will, so the "only persist and
  log" checks in `edited` and in the `untouched` cell need the same stripping as the other exact effect lists.
  `TableCase.expected` still has to account for `state.preload`.
- U8: a `showEdited` event with a NaN duration is not equal to itself, and `LogEntry` carries the raw event. A random
  walk that compares effects or events should not generate NaN, or should compare around it.
