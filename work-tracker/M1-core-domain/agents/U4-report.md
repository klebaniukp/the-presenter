# U4 report: clicker inputs, black, freeze

Status: done, not committed. Branch `feat/m1-4-inputs-cover`.

## Changed
Under `Packages/PresenterCore/`:
- `Sources/PresenterCore/ShowDraft+Inputs.swift` (new): extracted from the spec by script; the one change is
  `ignore(.heldAtEnd)` in place of `reachEnd(playback, byPress: true)`, as U4 says.
- `Sources/PresenterCore/ShowEvent.swift`: `ShowEvent.input`, `OperatorCommand.freeze`.
- `Sources/PresenterCore/ShowReducer.swift`: the `.input` arm.
- `Sources/PresenterCore/ShowDraft+Commands.swift`: the `.freeze` arm.
- `Tests/PresenterCoreTests/StateFixtures.swift`: columns BP, BT, FP, FX.
- `Tests/PresenterCoreTests/TransitionTests.swift`: the shared tables now have 12 cells per row; new `inputs` rows
  (next, previous, black, freeze); cells `stays` and `under(cover, cell)`; `setCover` placement is one rule in
  `TableCase.expected`; `allEvents` gained the four new events.
- `Tests/PresenterCoreTests/InputTests.swift` (new): `coverFirstWhenHiding`, `coverLastWhenRevealing`, with literal
  effect lists.

No disagreement between the table and the code, and no spec code needed a fix.

One wording point in the spec, not a behaviour difference: the table legend says every `to …` cell emits curtain,
stop, start and a timeout. For T and BT cells that keep the same start going (T black `to A1 +black`; BT next,
previous, black, goItem(A) `to A1`), and TL black `to L1 +black`, the code emits only `setCover`. The tests assert
that (nothing underneath is touched).

## Tests (cases)
`inputs` 48 (4 events x 12 columns), `coverFirstWhenHiding` 3, `coverLastWhenRevealing` 6, `goCommands` 72,
`playerEvents` 84, `tableColumns` 12, `everyStepLogsOnce` 204, `persistOnlyWhenChanged` 204.
Go commands revealing a covered stage (untestable in U3) are covered by the BP, BT, FP, FX cells of `goCommands`.

## Checks
- `swift test --package-path Packages/PresenterCore` with a fresh `--scratch-path`: exit 0,
  "Test run with 29 tests in 0 suites passed", 0 `warning:` lines.
- `scripts/test.sh`: exit 0, "All 1 packages passed" (includes the import guard test).
- Coverage (`--no-parallel`): exit 0, TOTAL lines 285, 0 missed (100% in every source file). One region missed:
  `state.preload = nil` in `ShowDraft+Transitions.swift`; nothing sets `preload` until U7.
- Mutation: removed the `return` after the black reveal in `ShowDraft+Inputs.swift` (reveal and move). exit 1:
  `inputs` failed (next and previous in BP, BT) and `coverLastWhenRevealing` ("next under black",
  "previous under black"). Restored byte-identical (`cmp`); tests exit 0.

## Not verified
- That black, freeze and Previous cancel an open end guard: the calls are in place but nothing opens a guard yet.
  Removing `disarmEndGuard()` from them would not fail a test today; U5's `guardCancelled` is meant to cover it.
- Behaviour on macOS 14 and 15 (run on the development Mac only).

## For later units
- U5: replace `ignore(.heldAtEnd)` in `ShowDraft+Inputs.swift`; update `inputs` next in E and X (`held`).
  Column X is still E plus `ended`; with a guard it must also fire the guard timer. "X built with the guard off" in
  U4 needed no builder change, as no guard code exists yet. FX is built from X.
- U5: the `confirmEnd` row needs 12 cells and an `allEvents` entry.
- U7: as noted in the U3 report, `TableCase.expected` will need to account for `state.preload`.
