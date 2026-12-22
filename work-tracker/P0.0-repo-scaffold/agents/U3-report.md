# U3 report: app target, project file, app check

Status: done. Not committed, not pushed. Branch `chore/p0.0-app-target`.

## Changed
- `App/PresenterApp.swift`, `App/Presenter.entitlements`: app with an empty window; Apple Events entitlement.
- `Presenter.xcodeproj/project.pbxproj`, `.../xcschemes/Presenter.xcscheme`: project and shared scheme.
- `scripts/check-app.sh` (executable), `scripts/list-windows.swift`: app check.
- `docs/WORK_PLAN.md`: ticked the four P0.0 checkboxes.
- `README.md`: added "Build and check".

The six code files were extracted from the spec by script and compare identical to its blocks. No fixes were needed.

## Run (2026-12-22)
| Check | Result |
|---|---|
| `plutil -lint` on pbxproj and entitlements | OK |
| `scripts/check-app.sh` | exit 0, `window: 900 x 450`, `OK` |
| `pgrep -f "build/check/.*The Presenter"` afterwards | no output (exit 1) |
| `scripts/test.sh` | exit 0, `All 6 packages passed` |
| `xcodebuild ... Debug ... build` | exit 0, `** BUILD SUCCEEDED **` |
| Hardened Runtime set to `NO` (2 places), `check-app.sh --no-launch` | exit 1, `FAIL: Hardened Runtime is off` |
| File restored (`cmp` and spec comparison identical), `--no-launch` | exit 0, `OK (launch check skipped)` |
| `git status --short --untracked-files=all` | nothing under `build/`, no Xcode user files |

Debug build output also has `note: Disabling hardened runtime with ad-hoc codesigning.` (expected per spec; put it in the PR description) and an `appintentsmetadataprocessor` warning "Metadata extraction skipped, no AppIntents.framework dependency found" (harmless).

`Presenter.xcodeproj/project.xcworkspace/` was created by xcodebuild; git does not list anything in it.

## Not verified
- macOS 14 or 15, Intel.
- Opening the project in the Xcode GUI.
- Window check with a locked or sleeping screen.
- Whether the launched app took focus.

## Fix round 1

Branch `fix/p0.0-review`, 2026-12-22. Not committed, not pushed.

### Changed
- `scripts/check-app.sh` (R1): before `open`, fails with `the built app is already running, quit it first` if any process matches the binary path.
- `Packages/PresenterCore/Tests/PresenterCoreTests/ImportGuardTests.swift` (R2): comments are replaced by line breaks before matching, and a backtick before the module name is accepted. Added the four reported spellings, two rows showing that a `/*` inside a line comment or a string does not hide a later import, and one assertion that an `import` inside a block comment is now ignored.
- `.gitignore` (S1): added `.env.*`, `*.p8`, `*.pem`, `*.key`.

R3 left as is (triaged as skip).

### Run
| Check | Result |
|---|---|
| Four new rows, before the scanner change | 4 issues, one per row |
| `scripts/test.sh` | exit 0, `All 6 packages passed`, no issues |
| `scripts/check-app.sh`, nothing running | exit 0, `window: 900 x 450`, `OK`; `pgrep` afterwards found nothing |
| `scripts/check-app.sh` with a copy started by hand | exit 1, `FAIL: the built app is already running, quit it first`; the copy was still alive, then quit; nothing left |
| `git check-ignore -v AuthKey_X.p8 a.pem a.key .env.local` | all four ignored |

### Not verified
- The original failure (old copy running plus a new build that crashes at launch) was not reproduced with the real app.
- The scanner is a pattern match, not a parser. By reasoning, not tested: an import following a nested block comment on the same line would still be missed.
