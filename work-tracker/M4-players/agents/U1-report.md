# U1: `Player` protocol and `Item.pdfNotes`

2026-12-22, branch `feat/m4-1-protocol`. Nothing committed.

## Changed (in `Packages/PresenterCore`)

- `Sources/PresenterCore/Player.swift` (new): `PDFNotesPlacement`, `MediaTime`, `PlayerError`, `PlayerEventSink`, `Player`, as the spec gives them.
- `Sources/PresenterCore/Item.swift`: `pdfNotes: PDFNotesPlacement?`, last in the initialiser, default nil. Snapshot version stays 1.
- `Tests/PresenterCoreTests/PlayerTests.swift` (new): every `PlayerError` reason pinned, non-empty, no `/`.
- `Tests/PresenterCoreTests/PersistenceTests.swift`: stored names of `PDFNotesPlacement`; an item with each placement round-trips. The golden files are untouched.

## Run

- `swift build --package-path Packages/PresenterCore` (fresh scratch path): exit 0, `Build complete!`, 0 warnings.
- `swift test --package-path Packages/PresenterCore`: exit 0, 0 warnings, `Test run with 89 tests in 0 suites passed` (87 before).
- `scripts/test.sh`: exit 0, `All 6 packages passed`.
- Mutation (temporary custom `encode(to:)` writing `pdfNotes` when nil): exit 1, `golden(file:)` failed for `a loop starting` and `a deck showing`. Restored; `cmp` with the backup is identical, 89 tests pass again.
- `git status --short`: `M Item.swift`, `M PersistenceTests.swift`, `?? Player.swift`, `?? PlayerTests.swift`, and `?? work-tracker/M4-players/agents/` (this report).

## Differences from the spec

None. The code compiled as written.

## Not verified

- Nothing conforms to `Player` yet, so the protocol is only compiled (U2, U3).
- `PlayerError.other` passes any text through; keeping titles and paths out of it is up to whoever creates it, and no test can enforce that.
- macOS 14 and 15.
