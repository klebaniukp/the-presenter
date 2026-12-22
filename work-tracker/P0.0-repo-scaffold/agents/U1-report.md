# U1 report (final, 2026-12-22)

Branch: `chore/p0.0-core-package`. Nothing committed or pushed.

## Changed
Extracted by script from the spec's U1 code blocks (not retyped), no modifications:
- `Packages/PresenterCore/Package.swift`
- `Packages/PresenterCore/Sources/PresenterCore/PresenterCoreInfo.swift`
- `Packages/PresenterCore/Tests/PresenterCoreTests/PresenterCoreTests.swift`
- `Packages/PresenterCore/Tests/PresenterCoreTests/ImportGuardTests.swift`
- `scripts/test.sh` (mode 755)

## Checks (Swift 6.4, Xcode toolchain)
1. `scripts/test.sh`: exit 0, last line `All 1 packages passed`. Swift Testing: `Test run with 4 tests in 0 suites passed`; `scannerFindsImport` ran 7 cases. XCTest also prints "Executed 0 tests" (expected per spec).
2. Temporary `Bad.swift` with `import AppKit`: exit 1, printed `Bad.swift imports AppKit`, `4 tests ... failed ... with 1 issue`, `FAILED: Packages/PresenterCore`. File deleted; no trace in `git status --short --untracked-files=all`. Rerun after deletion: exit 0.
3. `git status`: new files are the five above and this report. `CLAUDE.md`, the two P0.0 tracker files, `spec.md` and the M1 spec were already modified or untracked. No `.build/` listed.

## Not verified
- Behaviour on macOS 14 or 15.
- Lint/format: the project has no such tool.
- Xcode project build: not part of U1.
