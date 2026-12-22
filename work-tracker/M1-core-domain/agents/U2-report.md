# U2 report: state, events, effects (types only)

Status: done, not committed. Branch `feat/m1-2-state-types`.

## Changed (all new files)
- `Packages/PresenterCore/Sources/PresenterCore/ShowState.swift`: spec block verbatim.
- `Packages/PresenterCore/Sources/PresenterCore/ShowEvent.swift`: spec block without `ShowEvent.input`, `.showEdited`, `.preloadFailed`, `OperatorCommand.freeze`, `.confirmEnd` (later units). `InputAction` stays, as the block defines it.
- `Packages/PresenterCore/Sources/PresenterCore/ShowEffect.swift`: spec block verbatim.
- `Packages/PresenterCore/Tests/PresenterCoreTests/ShowStateTests.swift`: tests below.

Blocks were extracted from the spec by script. No code fix was needed. Fixtures.swift unchanged.

## Tests
- `phase(name:cover:content:expected:)`: 15 cases
- `currentPlayback(name:content:expected:)`: 3 cases (the `playback` test)
- `initNormalizesShow()`: 1

## Checks
- `swift test --package-path Packages/PresenterCore`: exit 0, "Test run with 12 tests in 0 suites passed"; no `warning:` lines.
- `scripts/test.sh`: exit 0, "All 1 packages passed" (import guard test passed).
- Coverage (spec command): exit 0. `ShowState.swift` 28/28 lines, `Item.swift` 13/13, `Show.swift` 27/27. `ShowEvent.swift` and `ShowEffect.swift` are not listed by llvm-cov; they contain declarations only, so reasoned: no executable lines.
- `git status`: the four files and this report.

## Not verified
- Behaviour on macOS 14 and 15 (run on the development Mac only).
- `ShowEvent`/`ShowEffect` types are only compiled; no test constructs them (U2 lists none).
