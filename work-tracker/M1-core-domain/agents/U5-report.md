# U5 report: end-of-deck policies and end guard

Status: done, not committed. Branch `feat/m1-5-end-of-deck`.

## Changed
Under `Packages/PresenterCore/`:
- `Sources/PresenterCore/ShowDraft+EndOfDeck.swift` (new): the spec's block, extracted by script, unchanged.
- `Sources/PresenterCore/ShowEvent.swift`: `OperatorCommand.confirmEnd`.
- `Sources/PresenterCore/ShowDraft+Commands.swift`: the `.confirmEnd` arm.
- `Sources/PresenterCore/ShowDraft+Player.swift`: the `playerEnded(playback)` line.
- `Sources/PresenterCore/ShowDraft+Inputs.swift`: `reachEnd(playback, byPress: true)` in place of `ignore(.heldAtEnd)`.
- `Tests/PresenterCoreTests/EndOfDeckTests.swift` (new).
- `Tests/PresenterCoreTests/StateFixtures.swift`: column G (E, then Next); X now also fires the guard timer;
  `guardRanOut()` helper.
- `Tests/PresenterCoreTests/TransitionTests.swift`: 13 cells per row (G added); `confirmEnd` row and `allEvents`
  entry; new cells `opensGuard`, `endedGuard`, `guardRanOut`, `confirms`; next in E and X and `ended` in P and E
  updated; `guard timeout` addresses the open token (else the last one issued, which in X is the expired guard);
  `tableColumns` also checks `endGuard` and `lastToken`; one comment that had become false (`guarded(token:)`).

No spec code needed a fix, and no table cell disagrees with the code.

## Tests in U5 (cases)
`policies` 32 (16 cells x Next, `ended`), `guard` 4 (opened by Next or `ended` x confirmed by Next or `confirmEnd`),
`guardCancelled` 11, `endedNeverConfirmsGuard` 3 (P, E, G), `video` 3, `endedUnderCover` 8 (4 cover/reveal pairs x
guard on, off), `policyEditedToHold` 1, `blackPolicy` 2.
State table: `inputs` 52, `goCommands` 91 (includes `confirmEnd`), `playerEvents` 91, `tableColumns` 13,
`everyStepLogsOnce` 234, `persistOnlyWhenChanged` 234.
Beyond the listed cases, in `guardCancelled`: a go command, the guard opened by `ended`, and one negative row (a
position still at the end keeps the guard).

## Checks
- `swift test --package-path Packages/PresenterCore`: exit 0, "Test run with 37 tests in 0 suites passed".
- Same with a fresh `--scratch-path`: exit 0, 0 `warning:` lines.
- `scripts/test.sh`: exit 0, "All 1 packages passed" (import guard tests are part of the run).
- `swift test --enable-code-coverage --no-parallel`: exit 0. `llvm-cov report` line coverage: Item 13/13,
  Show 27/27, Commands 56/56, EndOfDeck 34/34, Inputs 33/33, Player 28/28, Transitions 78/78, Reducer 24/24,
  State 28/28; TOTAL 321 lines, 0 missed. One region missed: `state.preload = nil` in
  `ShowDraft+Transitions.swift`; nothing sets `preload` until U7.
- Mutation (i-a): removed `if playback.endGuard != nil, !isVideo { return }` in `playerEnded`. exit 1, 9 issues:
  `endedNeverConfirmsGuard` (G) and `playerEvents` (`ended` in G).
- Mutation (i-b): i-a plus removing the `hasEnded` stale check on `.ended` in `ShowDraft+Player.swift`, so that a
  literally repeated `ended` confirms. exit 1, 18 issues: `endedNeverConfirmsGuard` (P, E, G) and `playerEvents`.
- Mutation (ii): `goFallback()` -> `goLoopOrEmpty()` for an empty queue under `nextInQueue`. exit 1, 6 issues:
  `policies` "nextInQueue lastSituationalArmed" byNext and byEnded.
- Restored byte-identical (`cmp`) after (i) and after (ii); tests then exit 0, 37 passed.

## Readings of the spec to confirm (code and tests follow the spec's code)
- Policy table note "from P on `ended` ... hold and black leave `A4 ended`": read as "A4 ended" instead of "A10",
  with the `black` policy still blacking the output (`A4 ended +black`). The code does that; the other reading
  (no black on `ended`) would contradict it.
- "Deck ends under black or freeze: Next after revealing applies it": with the guard on, that Next opens the guard
  and a second one applies (as in column X). This holds for a video too: one that ran out under a cover is not left
  on reveal, and the later press is guarded, although a video that runs out uncovered leaves at once.

## Not verified
- Behaviour with real players (all of it is the pure reducer).
- Behaviour on macOS 14 and 15 (run on the development Mac only).

## For later units
- U6: an edit does not close an open guard. With the policy edited to `hold`, Next is ignored (`heldAtEnd`) and the
  guard stays until its timer or `confirmEnd`.
- U7: `TableCase.expected` still needs to account for `state.preload`. `EndOfDeckTests` runs the reducer only through
  `ShowState.step`/`after`, so stripping preload effects there covers its exact effect lists.
- U8: the random walk's guard event must carry the open token (see `TableEvent.guardTimeout`).
