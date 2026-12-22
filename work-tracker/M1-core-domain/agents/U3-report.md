# U3 report: transitions, go commands, failure ladder

Status: done, not committed. Branch `feat/m1-3-transitions`.

## Changed (all new files; no earlier file touched)
Under `Packages/PresenterCore/Sources/PresenterCore/`, extracted from the spec by script:
- `ShowReducer.swift`: without the `.input`, `.showEdited`, `.preloadFailed` arms and `updatePreload()`.
- `ShowDraft+Transitions.swift`: verbatim.
- `ShowDraft+Commands.swift`: without the `.freeze` and `.confirmEnd` arms.
- `ShowDraft+Player.swift`: without the `playerEnded(playback)` line.

Under `Packages/PresenterCore/Tests/PresenterCoreTests/`:
- `StateFixtures.swift`: builders for columns N, L, S, T, TL, P, E, X and the shared `ShowState.step` helper.
- `TransitionTests.swift`: state table and the command, cover, guard and logging tests.
- `FailureLadderTests.swift`: ladder and safe-mode clamp.

No spec code needed a fix. No disagreement found between the table and the code for the cells U3 covers.

## Tests (cases)
`goCommands` 48 (6 events x 8 columns), `playerEvents` 56 (7 x 8), `ladder` 6, `safeModeClampsSlide` 2, `anchor` 5,
`resolve` 9, `returnToWhileStarting` 4, `coverOrder` 1, `guardClearedOnLeave` 1, `guardTimer` 2,
`everyStepLogsOnce` 104, `persistOnlyWhenChanged` 104.
Added beyond the listed names: `refusedCommands` 4 (no loop, no situational, empty queue, queue finished; needed for
line coverage) and `tableColumns` 8 (checks the column builders, which every table expectation is relative to).

Added beyond the listed cells:
- Column X (deck ended, no guard). U3 can reach it (`ended` on E), and no unit's test list takes its go-command and
  player-event cells.
- The `guard timeout` row (all stale) for the same eight columns.

## Checks
- `swift test --package-path Packages/PresenterCore`: exit 0, "Test run with 26 tests in 0 suites passed".
- Same with a fresh `--scratch-path`: exit 0, 0 `warning:` lines.
- `scripts/test.sh`: exit 0, "All 1 packages passed" (import guard passed).
- Coverage, spec command plus `--no-parallel`: exit 0, 100% of lines in every file listed (250/250, 0 missed).
  One region is missed: `state.preload = nil` in `ShowDraft+Transitions.swift` line 18. Nothing sets `preload` until U7.
- Mutation 1, stale id let through (removed `playback.id == id` in `ShowDraft+Player.swift`): `playerEvents`
  "stale failed" rows failed (22 issues). Restored.
- Mutation 2, ladder order (`case .item: goLoopOrEmpty()` instead of `goFallback()`): `ladder` failed in
  "by failed", "by timeout", "without safe assets" and "no loop". Restored; `swift test` exit 0 again.

## For later units
- **Coverage command in the spec is unreliable as written.** With tests in parallel it reported the 4 lines of
  the `disarmEndGuard` body as never run, although `guardClearedOnLeave` asserts the effect that code emits and
  passed. With `--no-parallel` the same lines show as run. Reasoned cause: LLVM's counters are not atomic. Use
  `swift test --enable-code-coverage --no-parallel`.
- U5: `Column.X` is built as E plus `ended`; with a guard it must also fire the guard timer. E and X on `ended` and
  the P, E rows change as the spec says.
- U7: the table tests compare the whole state, not only effects. Besides stripping preload effects in
  `ShowState.step`, `TableCase.expected` will need to account for `state.preload`.

## Not verified
- Revealing a covered stage through a go command (`defer { state.cover = .none }`, and no `alreadyThere` when it was
  covered): nothing can set a cover until U4, whose BP, BT, FP, FX rows exercise it.
- Behaviour on macOS 14 and 15 (run on the development Mac only).
