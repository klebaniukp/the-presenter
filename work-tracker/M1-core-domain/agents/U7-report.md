# U7 report: preload policy

Status: done, not committed. Branch `feat/m1-7-preload`.

## Changed
Under `Packages/PresenterCore/`:
- `Sources/PresenterCore/ShowDraft+Preload.swift` (new): the spec's block, extracted by script, identical.
- `Sources/PresenterCore/ShowEvent.swift`: `ShowEvent.preloadFailed(ItemID, reason:)`.
- `Sources/PresenterCore/ShowReducer.swift`: the `.preloadFailed` arm and `draft.updatePreload()` before `finish`.
- `Tests/PresenterCoreTests/PreloadTests.swift` (new).
- `Tests/PresenterCoreTests/StateFixtures.swift`: the shared treatment below.
- `Tests/PresenterCoreTests/TransitionTests.swift`: one line in `check`, `ignoringPreload` on both sides.

No spec code needed a fix; no listed test disagrees with it.

## Preload effects in the earlier tests (decided once, in `StateFixtures.swift`)
- `ShowState.step` (and so `after`) returns the reducer's answer without `.preload` and `.cancelPreload`. All other
  effects, `.persist` and `.log` included, are compared exactly as before. The state handed on is the real one.
- `ShowState.fullStep` returns everything; the preload tests use it.
- `ignoringPreload` is used only by the state table's whole-state comparison. `state.preload` is asserted exactly in
  `PreloadTests`, including all 13 columns.
No other assertion changed and no test was removed.

## Tests added (cases)
`candidate` 15, `columnSlots` 13, `preloadAfterStarted` 2 (the table's "(pre B)" cells, full effect list), `slot` 19,
`oneAtATime` 1, `failure` 7, `failedPreloadIsNotRetried` 1.

## Checks
- Before (HEAD, exported to a temporary folder): exit 0, 52 tests, 994 cases. After: exit 0, 59 tests, 1052 cases.
  No test dropped, none with fewer cases.
- `swift test --package-path Packages/PresenterCore` with a fresh `--scratch-path`: exit 0, 0 `warning:` lines,
  "Test run with 59 tests in 0 suites passed".
- `scripts/test.sh`: exit 0, "All 1 packages passed" (import guard is part of the run).
- `swift test --enable-code-coverage --no-parallel`: exit 0. `llvm-cov report`: TOTAL regions 286, 0 missed; lines
  375, 0 missed; every source file 100% of both (`ShowDraft+Preload.swift` 21 regions, 21 lines). The
  `state.preload = nil` region in `ShowDraft+Transitions.swift` is now covered.
- Mutation (a stale preload is never cancelled: the `cancelPreload` line removed): exit 1, 39 issues in
  `slot(testCase:)` and `oneAtATime`. Restored byte-identical (`cmp`); tests then exit 0, 59 passed.

## Behaviour of the spec's code worth knowing
Tested:
- `preloadFailed` changes no state, so the failed item is not requested again while it stays the candidate. If the
  candidate changes and later comes back, it is requested again.
- A failed slot is still cancelled when the candidate changes.
- With the stage empty (`content == .empty`) nothing is preloaded or cancelled; the slot stays.

Reasoned from the code, no test:
- A second `preloadFailed` for the same slot gives a second notice. "Notice once" relies on the handler sending the
  event once per `preload` effect.
- Possible gap for M4: while a start is in progress the slot is not updated. If the preloaded item's `libraryPath` is
  edited then, and that item is started before anything shows, `begin` drops the slot by id with no `cancelPreload`,
  and contract 8 ("uses the preloaded player when the item id matches") would use the player loaded from the old path.
  The handler should also compare `libraryPath`, or `begin` needs a change.

## Not verified
- Behaviour with real players (all of it is the pure reducer).
- Behaviour on macOS 14 and 15 (run on the development Mac only).

## For later units
- M4 (effect handler): `cancelPreload` must be harmless for a preload that already failed; a `start` for the
  preloaded id consumes it with no `cancelPreload`; see the two notes above.
- U8: the random walk should track the preload from `fullStep`-like raw effects (`ShowController` passes them all),
  with `start` of the same item consuming it, as `oneAtATime` does. "The slot equals `preloadCandidate`" holds only
  while content is `.showing`. `ShowState.step` in the tests hides the preload effects. `preloadFailed` is not in
  `allEvents` / `TableEvent`; add it to the walk's events.
- U9: the spec's `restore` expects no preload; `preload` is part of the stored state, so restore has to clear it.
