# Spec: coverage gate

Planned 2026-12-23 on branch `test/coverage-gate` (= origin/main). Paths are relative to the repository root.
Labels: *verified* = run or read by the planner; *reasoned* = inferred; *not verified*.

## Goal and non-goals

Goal: (1) behaviour tests for the measured gaps, (2) `scripts/coverage.sh` with committed floors so coverage cannot drop unnoticed.

Non-goals: CI; `Spikes/`; the app target; excluding any file from the measurement; tests for files with fewer than 8 missed lines; tests that only execute lines.

## Current behaviour (verified from the orchestrator's JSON reports)

| Package | Lines | Functions | Regions |
|---|---|---|---|
| PresenterCore | 646/647 (99.85) | 110/111 | 451/452 (99.78) |
| PresenterPlayers | 1318/1326 (99.40) | 275/283 | 707/744 (95.03) |
| PresenterSession | 852/863 (98.73) | 164/172 | 420/446 (94.17) |
| PresenterLibrary | 5363/5648 (94.95) | 1057/1150 | 3250/3539 (91.83) |
| Display, Input, Engines | no own executable lines | | |

Facts the script must respect:
- **A report contains the sources of dependencies and the test files** (verified: `PresenterDisplay.json` lists `PresenterCore` sources, `Tests/` and a generated `test_entry_point.swift`; its total says 2.8 %). Filter to `<repo>/Packages/<pkg>/Sources/`. Never use the report's `totals`.
- `summary.lines` counts closures and autoclosures on their own, so a "missed" count can be larger than the number of source lines with a zero count (AssetWriter: 21 against 15). Use `summary`.
- A file with no executable code, and `Sources/presenter-fonts/main.swift` (no test links it), are not in the report at all.
- `swift test --package-path P --show-codecov-path` prints `P/.build/.../codecov/<pkg>.json` at once, without building (verified on PresenterDisplay).
- `/usr/bin/python3` exists (verified). macOS `/bin/bash` is 3.2: no associative arrays.

## Design

### A. Script

`scripts/coverage.sh` (bash, like `scripts/test.sh`) + `scripts/coverage_report.py` (all JSON and floor logic, so it can be checked with a small made-up report) + `scripts/coverage-floors.txt`.

```
scripts/coverage.sh                      # all Packages/*/
scripts/coverage.sh PresenterLibrary     # one or more by name
COVERAGE_FILE_THRESHOLD=95 (default)     # files below this line % are listed
```

Per package: `json=$(swift test --package-path "$p" --show-codecov-path)`; `rm -f "$json"` (a stale report must never pass); `swift test --package-path "$p" --enable-code-coverage`; on a non-zero exit or a missing JSON mark the package FAILED and go on; else run `python3 -I scripts/coverage_report.py --json "$json" --root "<repo>" --package <name> --floors scripts/coverage-floors.txt --file-threshold N`.

Exit code: 0 all at or above floor; 1 a floor was missed; 2 tests failed, report missing or floor configuration wrong. 2 wins over 1. A last block repeats one line per package (lines / functions / regions % and ok/BELOW/FAILED).

`coverage_report.py`:
- Own files: `os.path.realpath(filename)` starts with `os.path.realpath(root/Packages/<pkg>/Sources) + "/"`.
- Sum `summary.{lines,functions,regions}.{covered,count}`. Percent = covered/count*100, compared unrounded, printed with 2 decimals.
- List own files whose line % is below the threshold: `path  covered/count  missed N`, most missed first.
- Note line "not in the report: <files>" for `Sources/**/*.swift` absent from it (information only; this is what keeps an untested executable or new unlinked target visible).

Floors file:
```
# package            lines  regions   ('-' = no executable lines yet)
PresenterCore        99.0   99.0
PresenterDisplay     -      -
```
Errors (exit 2): a measured package without a line; a `-` package that now has executable lines ("set a floor"); a numeric floor for a package with no lines; a malformed line. A floor line for a package directory that does not exist is an error when all packages are run.

**Floors: lines and regions both.** Regions catch an untested branch of a one-line `guard … else`, which line coverage misses (many of these files have them). Functions are printed only: closure and autoclosure counts make them noisy. Rule: line floor = lowest achieved of 3 full runs minus 0.5 points, region floor = lowest minus 1.0, both truncated to one decimal. Expected: Core 99.3/98.7, Players 98.9/94.0, Session 98.2/93.1, Library about 97.5–98.0 / about 93 (reasoned; take the real numbers). Run-to-run variation is **not verified** — step U5 measures it.

A floor is raised by hand when coverage rises; lowering one is a visible diff in a PR. Say so in the file's header comment.

README, "Build and check": one bullet for `scripts/coverage.sh`.

### B. Gaps (PresenterLibrary only)

No other package has a file with 8 or more missed lines. Line numbers are current source lines. (a) = headless test, no code change; (b) = small seam; (c) = accepted.

#### ShowSetup/Downloader.swift (130 missed: the whole real path)
Why uncovered (verified): `InstallCommandTests` injects `FakeDownloader` for `Downloading`; `WebDownloader` makes its own `URLSessionConfiguration`, so nothing can stand in below it. A loopback server cannot work: `DownloadRules.allows` demands https, host `download.microsoft.com` and no port.

(b) Seam, the only production change in this file:
```swift
struct WebDownloader: Downloading {
    /// A test puts a `URLProtocol` of its own here, so that nothing goes to the network.
    var configure: (@Sendable (URLSessionConfiguration) -> Void)? = nil
    // in download(), after the two timeouts are set:
    configure?(configuration)
```
Safe: `SetupContext.real()` still calls `WebDownloader()`; the type is internal; `DownloadRules` still checks the first address, each redirect and the answer. Update the comment "No test runs it".

Test: `configure: { $0.protocolClasses = [StubProtocol.self] }`. **`canInit` returns `true` for every request**, so no request can leave the process.

*Verified* by the planner (a scratch build of a copy of `Downloader.swift` with such a seam and stub, Swift 6.4, this Mac): all of these work through a `URLProtocol`:

| Stub does | Result |
|---|---|
| 200, two chunks "ab","cd", finish | success 200, file "abcd", mode 0600 |
| 200, finish | success, empty file |
| 404 | `.status(404)`, no file |
| 200 with `Content-Length: 30000001` | `.tooLarge`, no file |
| 200, 31 chunks of 1 MB, no length | `.tooLarge` (file may exist, never above the limit) |
| `wasRedirectedTo` https://download.microsoft.com/b, then 200 | success, `url` is `/b`, both asked |
| `wasRedirectedTo` http://… | `.refusedAddress`, second address never asked |
| `HTTPURLResponse` with url `https://example.invalid/x` | `.refusedAddress`, no file |
| plain `URLResponse` | `.refusedAddress` |
| file already at the destination | `.notWritable`, old content unchanged |
| `URLError(.notConnectedToInternet)` / `.timedOut` / `.badServerResponse` | `.offline` / `.timedOut` / `.failed(-1011)` |
| `NSError(domain: "x.y", code: 7)` | `.failed(7)` |
| finish without any response | `.failed(0)` |
| 200, one chunk, then `.networkConnectionLost` | `.offline` |
| first address `https://example.invalid/a` | `.refusedAddress`, stub never asked |

Also test: the configuration given to `configure` has request timeout 30, resource timeout 300 and no persistent cache/cookie storage (ephemeral).

Harness notes: `URLProtocol` is not `Sendable`; in `startLoading` copy `request.url` to a local before a lock closure, or Swift 6 rejects it. Tests run in parallel: register each test's script in a locked static dictionary under a unique path (`https://download.microsoft.com/<UUID>`).

(c) Accepted: `state.failure = .notWritable` after `writeAll` fails (~l.126) and the `close` failure (~l.136): need a full or failing disk; `path.map … ?? -1` nil path (l.107).

#### ShowSetup/SetupContext.swift (25 missed: `real()`, `trapInterrupts`)
(a) `real()` only builds values (verified, l.22–36). Test: `install` is non-nil; `userFontsDirectory == FontCatalogue.userFolder`; computer folder is `/Library/Fonts`; temporary is `FileManager.default.temporaryDirectory`; `downloader is WebDownloader` with `configure == nil`; `userID()` equals `(getuid(), geteuid())`; `limits`/`minimumArchiveBytes` are the defaults.
(a) `trapInterrupts`: a context built in the test with no `install` returns `[]`; one with an `InstallContext` whose folders are in a temporary folder and whose `interruption.makeFolder` made a folder: trap `[SIGWINCH]` (harmless by default; `SIGUSR2` is used by another test), `kill(getpid(), SIGWINCH)`, await `then`, expect the folder gone. Cancel the sources after.
(c) Accepted, **must not be called**: `confirm` (l.33: in a terminal `readLine()` blocks the run); `makeCatalogue` (l.25: its init stats `~/Library/Fonts`); `print` (l.27: writes to the run's stdout, nothing to assert without redirecting it globally). Do not run `real()`'s `install` or downloader.

#### PresenterLibrary/AssetWriter.swift (21)
| Lines | Group | How |
|---|---|---|
| 38 | (a) | Test: `AssetWriter().abandoned === AbandonedWork.shared` and `limits` default. It asserts that production counts held threads in the shared counter |
| 344, 394–397 | (a) | Create `work/safe.partial` before a PDF job: `safe == .none`, issue `assets.missing`, thumbnails still there |
| 380, 181 region | (a) | Create non-empty `work/thumbs` before the job: `thumbnailCount == 0`, the old file is untouched, no `.partial` left |
| 50 | (a) | Video with a good `TestMovie` clip and `limits.openSeconds = 0`: `check.timeout`, `isComplete == false`, no player made. Run 20 times to confirm it is not flaky; if it is, accept |
| 51 | (a) | `.powerpoint` job: no issues, incomplete, no player made |
| 209–210 | (a) | Video with a good clip and the existing fake `ProbePlayer` with `hangs = [1]`, small `pageSeconds`: `check.timeout` + `assets.missing`, `slideCount == 1`, player stopped |
| 99, 130–132, 305–308 (offMain stall and cancel) | (b) | Two defaulted properties: `var listImages: @Sendable (URL) -> [URL]` (default the current `(try? PagedPlayer.imageFiles(in:)) ?? []`) and `var inspectImage: @Sendable (URL, LibraryLimits) -> [PreflightIssue]` (default `checkImage`). Tests, with fake player, own `AbandonedWork`, `pageSeconds = 0.2`: each seam sleeping 1 s gives `check.timeout`, incomplete; cancelling the task while `inspectImage` sleeps throws `CancellationError` and leaves `work` empty |
| 366–367 | (b) | `var writeAsset: @Sendable (FileHandle, Data) throws -> Void` (default `try $0.write(contentsOf: $1)`), passed to `AssetFolders`. A test throws `POSIXError(.ENOSPC)` after writing part: `assets.missing`, no partial picture in `work` (disk fills during preparation) |

Seams are safe: internal type, production constructs `AssetWriter(limits:abandoned:)` only (verified, `EntryProcessor.swift:18`), defaults are the present code.
(c) Accepted: CoreGraphics/ImageIO nil results (247, 407, 415, 427, 430, 438), `?? Written()` / `?? false` / encoder failure (257, 265, 268), `open`/`fsync` of a folder or file this run just made (359, 376, 378), PDF scan stall (109).

#### PresenterLibrary/LibraryStore.swift (16)
All (a), with `chmod` and odd file types inside the test's own `LibraryPlace` (restore modes before cleanup):
- 43: `mkfifo` at the lock path → open throws `.damaged`.
- 82: lock file present, no `staging`, root `0o500` → `.notWritable`.
- 137: entry whose asset folder was deleted, item folder `0o500` → library opens, entry is `waiting`, record on disk unchanged.
- 175–176: a *directory* named `record.json.<UUID>` in an entry → entry loads, directory stays (it is not removed recursively).
- 206 (and `Library` 355–356): `items` `0o500`, `remove(id)` throws `.notWritable`, entry still listed and files present.
- 261: a leftover in `staging` that cannot be emptied (folder `0o500` with a file) → open succeeds.
- 283–286, 293: images entry with a subfolder of mode 0 inside its content, `recheck` → `file.damaged`, processor not called.

Behaviour of the chmod cases is *reasoned*, not run; if one turns out unreachable, list it as accepted with what happened.
(c) Accepted: `flock` other than would-block (44), unlock failure (105), `fsync`/`fstat` failures (197, 298, 332), `items`/`staging` unreadable after they were just opened (115), autoclosure `?? []` (170).

#### PresenterLibrary/Library.swift (12)
(a):
- 250: `copier.step` at the last `.copied` sets the staging work folder to `0o500` → `importFile` throws `.libraryNotWritable`, no entry; after restoring the mode and reopening, `staging` is empty.
- 267: `step == .willCommit`, `items` `0o500` → `.libraryNotWritable`, no entry. (`.willCommit` exists in `LibrarySystem.Step`; verified.)
- 356: covered by the `remove` test above.
- 514–515: `FakeProcessing` returns an outcome with a folder and also puts a symlink into `job.work` → `syncStagingFolder` throws → report `assets.missing`, `safeMode == nil`, `thumbnailCount == 0`.

(c) Accepted: non-`LibraryError` on open (75–76), ENOSPC while writing the record (248), duplicate ids in the generations closure (93).

#### PresenterLibrary/PPTXCheck.swift (12)
- 130 (a): add one row to `PPTXErrorCase.all`: an error of a foreign type (`CocoaError(.fileReadUnknown)`) → `pptx.suspicious`.
- 27, 29 (a): defaults test: `abandoned === AbandonedWork.shared`, default limits.
- (c) Accepted: 244–245 (the inspector names a video part only if the archive has that entry, `PPTXInspector.swift` ~l.394: *reasoned*; if a test deck can reach it, expect `pptx.partly-checked`), cancel landing just after extraction (331–332, a race), autoclosures `?? []` at 234, 240, 291, 302, 306 (keys are always present).

#### PresenterLibrary/FileCopier.swift (10)
(a):
- 28–30: defaults test (shared counter; `system.freeSpace` of the temporary folder > 0).
- 205 and the read `EINTR` branch: `write`/`read` seam fails once with `EINTR`, then calls the real one → success, checksum and content equal the source.
- 208: `write` returns 0 → `.libraryNotWritable`, nothing left.
- 121: at `.copied`, work folder `0o500` and `read` then fails with EIO → the caller still gets `.sourceUnreadable` (the failed clean-up does not replace it). Restore mode.
- 229: folder source; at the last `.copied`, `chmod 0` a source subfolder → `.sourceUnreadable`.

(c) Accepted: 230–231 (cancel during the second look; the outer cancel answers first, so what the thread hits is timing), `fstat`/`fsync` failures (164, 194, 215, 217), autoclosures in `freeSpace` (63).

#### PresenterLibrary/XMLScan.swift (9: the three declaration callbacks, l.346–358)
They are a second guard that the byte check never lets input reach (verified: comment l.344 and l.144). (b) Change `private final class XMLReading` to internal. Test per callback: make an `XMLReading`, call the callback with a throwaway `XMLParser(data: Data())`, then `#expect(throws: XMLScanError.documentType) { try reading.parse(Data("<a/>".utf8)) }`. It asserts that once a declaration is reported, the part is refused. Safe: access level only.

#### PresenterLibrary/SourceInspector.swift (8)
(a): `runImportStep` called directly: work throwing a foreign error → `.sourceUnreadable` (316); throwing `CancellationError` → `.cancelled`. Also, if not yet asserted: a parent that is a symlink loop → `.sourceUnreadable` (33).
(c) Accepted: `fdopendir`/`readdir`/`fstatat` failures (254–256, 264, 268, 276), unreachable closing braces after loops (51–52, 281–282), autoclosure (150).

### Not in any report (accepted)
`Sources/presenter-fonts/main.swift` (9 lines, wires `SetupContext.real()`, signals and `exit`; running it is running the real tool). `App/PresenterApp.swift` (Xcode app target; `scripts/check-app.sh` is the check for it).

## Contracts
Floors file and script exit codes as above. Seam names as above. Tests assert issue ids, errors and files on disk, never log text.

## Edge cases and failure modes

| Case | Handling |
|---|---|
| Tests fail | package FAILED, exit 2, no coverage judged from an old JSON |
| Placeholder package (no executable lines) | prints "no executable lines", passes only with `-` |
| New package without floor | exit 2 |
| New source file no test reaches | counted at 0 % (library target), or in "not in the report" |
| Zero count in a division | handled by the `-` path |
| Repository path with spaces | quote every path |
| Unknown package argument | exit 2 |
| Filtered run | floor lines of other packages are not an error |
| `chmod` tests run as root | they would fail; same as existing tests that use `chmod` (verified, `LibraryTests`) |
| Test leaves a `0o500` folder | always restore with `defer` |

## Risks
1. **A test reaches the network or the Mac's real folders.** Stub answers every request; never call `confirm`/`makeCatalogue` of `real()`; all paths in temporary folders. Reviewer checks this first.
2. **Flaky timing tests or floors.** Stall and deadline tests depend on time on a loaded Mac; give waits generous limits (the existing tests use 60 s for "has it got there"), and U5 takes 3 runs.
3. **Numbers depend on the Mac** (installed fonts, Metal: `VideoPlayerTests` has `.enabled(if: MTLCreateSystemDefaultDevice() != nil)`, `/usr/bin/zip`), Xcode version too. Floors are valid for this Mac; the margin covers small differences only.

## Units of work

U1–U4 touch different files and may run in parallel, each in its own worktree. U5 is last. Suggested PRs: (1) U1+U5, (2) U2, (3) U3+U4; if U1 merges first, U5 is its own small PR.

| Unit | Model | Files owned | Depends on |
|---|---|---|---|
| U1 script | sonnet/medium | `scripts/coverage.sh`, `scripts/coverage_report.py`, `scripts/coverage-floors.txt` (first values from the table above minus the margin), `README.md` | — |
| U2 downloader and context | sonnet/medium | `Sources/ShowSetup/Downloader.swift`, new `Tests/PresenterLibraryTests/DownloaderTests.swift`, new `…/SetupContextTests.swift` | — |
| U3 asset writer and XML | sonnet/high | `Sources/PresenterLibrary/AssetWriter.swift`, `XMLScan.swift`; `Tests/…/AssetWriterTests.swift` (helpers there are private), new `…/XMLReadingTests.swift` | — |
| U4 storage faults | sonnet/high | tests only: new `Tests/…/LibraryFaultTests.swift` (uses `LibraryPlace`, `FakeProcessing`), `FileCopierTests.swift`, `PPTXCheckTests.swift`, `SourceInspectorTests.swift` | — |
| U5 floors | sonnet/low | `scripts/coverage-floors.txt` | U1–U4 merged |

(`Sources/` and `Tests/` above are under `Packages/PresenterLibrary/`.)

Acceptance:
- **U1:** `scripts/coverage.sh` exits 0 on this branch and prints the table's numbers (±0.3). With a floor edited to 100: exit 1 and the package named. Missing floor line: exit 2. A package argument runs only that one. `coverage_report.py` run on a hand-made JSON in the scratch folder: a dependency's file and a test file are not counted. `shellcheck` if present.
- **U2:** `swift test --package-path Packages/PresenterLibrary` passes 3 times; `Downloader.swift` ≥ 95 % lines (planner's scratch run: 136/141 before the optional-closure form); no test calls `WebDownloader()` without the stub; `scripts/coverage.sh PresenterLibrary` (or the raw report if U1 is not merged) shows `SetupContext.swift` missing at most the 3 accepted closures.
- **U3:** same test command; every row of the AssetWriter table has an asserting test or a written reason it is accepted; `XMLScan.swift` callbacks covered; `scripts/test.sh` green.
- **U4:** same; every bullet tested or moved to accepted with the observed reason; temporary folders removed, modes restored.
- **U5:** 3 full `scripts/coverage.sh` runs; record the numbers in `progress.md`; set floors by the rule; a 4th run exits 0.

## Expected coverage after (reasoned estimate)
Library missed lines from 285 to about 80–90: about **98.3 % lines** (from 94.95 %); regions about 93–94 %. Core, Players, Session unchanged. Every accepted line is listed above.

## CI
Worth a GitHub issue (not created by this task's planner): run `scripts/test.sh`/`scripts/coverage.sh` on pull requests on a macOS runner. Without it the floor only holds when someone runs the script, so also add "run `scripts/coverage.sh` before a PR" to the task's `progress.md`/the orchestrator's briefs (CLAUDE.md is not to be edited here). Open points for the issue: runner image with a matching Xcode, tests that need Metal or a window server (*not verified*), separate floors if numbers differ.

## Not verified
- Variation of coverage between runs and between Macs.
- The `chmod`/`mkfifo` fault cases, the `openSeconds = 0` video timeout and `SIGWINCH` under the test runner (reasoned from the code).
- That SwiftPM itself clears old profile data between runs (the script removes the JSON anyway).

## Questions
1. Should the floor gate be required before every PR (a line in `.claude/rules/working-rules.md` or CLAUDE.md)? Recommended: yes, one line in `working-rules.md`; this task does not edit it without your word.
