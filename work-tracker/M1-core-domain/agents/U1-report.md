# U1 report: Models (final)

## Changed
All under `Packages/PresenterCore/`:
- `Sources/PresenterCore/Item.swift`: extracted by script from spec.md, unchanged.
- `Sources/PresenterCore/Show.swift`: extracted by script from spec.md, unchanged.
- `Tests/PresenterCoreTests/Fixtures.swift`: `Item.L/S/A/B/C` (all with safe mode), `Show.fixture`.
- `Tests/PresenterCoreTests/ShowTests.swift`: the U1 tests.

## Checks
- `swift test --package-path Packages/PresenterCore`: exit 0, "Test run with 9 tests in 0 suites passed", no warnings.
  - `itemAfterAnchor` 5 cases, `endPolicy` 2, `normalized` 7, `codableRoundTrip` 2, `itemIDEncodesAsPlainString` 1.
- `scripts/test.sh`: exit 0, "All 1 packages passed" (includes the import guard).
- Coverage (spec's Test plan command): Item.swift 13 lines, 0 missed (100%); Show.swift 27 lines, 0 missed (100%).
- `git status`: the four files and this report; also `decisions.md`, `progress.md`, `spec.md` in the tracker, which were not touched by U1.

## Deviations
None.

## Not verified
- Running on macOS 14 or 15 (tests ran on the macOS 26 development Mac, deployment target 14).
