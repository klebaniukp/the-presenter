# U4: storage fault tests

Status: done. Tests only; no file under `Sources/` changed. Nothing committed.

## Changed (under `Packages/PresenterLibrary/Tests/PresenterLibraryTests/`)
- `LibraryFaultTests.swift` (new): 10 tests for `LibraryStore` and `Library` faults.
- `FileCopierTests.swift`: 5 tests (app defaults; `EINTR` on read and write; `write` returning 0; a copy that cannot
  be removed; a package that cannot be read again after the copy).
- `PPTXCheckTests.swift`: 1 row in `PPTXErrorCase.all` (foreign error type); 1 test of the defaults.
- `SourceInspectorTests.swift`: 2 tests (parent folder is a link loop; foreign error and `CancellationError` in
  `runImportStep`).

Every "(a)" bullet of the five sections has an asserting test. None was moved to "accepted".

## Run (2026-12-23, this Mac, Swift 6.4)
- Baseline before the changes: 393 tests passed.
- `swift test --package-path Packages/PresenterLibrary`: 411 tests. Passed 3 times in a row, and again in a 4th and a
  coverage run later. No compiler warning found for the four files.
- The new tests (19 with the parameterised error test), filtered by name: 20 of 20 passed.
- Temporary folders: with no other test process running, `presenter*` folders in the system temporary directory were
  0 before and 0 after a full run.
- One full run (with coverage) failed in an existing test, see below. The other full runs passed.

## Coverage (lines, covered/count; one `--enable-code-coverage` run)
| File | Before | After |
|---|---|---|
| `LibraryStore.swift` | 264/280 | 273/280 |
| `Library.swift` | 592/607 | 602/607 |
| `PPTXCheck.swift` | 386/398 | 389/398 |
| `FileCopier.swift` | 207/217 | 214/217 |
| `SourceInspector.swift` | 288/296 | 290/296 |

Regions after: 185/203, 332/341, 210/220, 124/131, 171/187.

Source lines `llvm-cov show` still marks as not run (`summary` also counts autoclosures such as `?? []` on their own):
- `LibraryStore`: 105-106 (unlock failure, accepted), 222 (closing brace of `unpublish`).
- `Library`: 75-76 (non-`LibraryError` on open, accepted), 248 (`ENOSPC` on the record, accepted).
- `PPTXCheck`: 244-245 (video part not in the archive), 331-332 (cancel just after extraction, a race, accepted).
  244-245 is unreachable: a video part name is taken from an entry the reader found (`PPTXInspector.swift` l.197-198
  and l.273), so `entry(named:)` finds it again. Read in the code, no test.
- `FileCopier`: 231 (cancel during the second look, accepted).
- `SourceInspector`: 52, 282 (closing braces), 150 (static autoclosure), 254-256 (`fdopendir` failure), all accepted.

Regions still not run that the spec does not name (no missed line of their own, left alone): `LibraryStore` l.35
(`realpath` of the root), 78 (`library.json` not written), 212/219/221 (`publish`/`unpublish` with the entry gone),
226/232 (`isContentPlain` with the entry gone or an odd type), 286 (no enumerator), 344; `PPTXCheck` l.87, 306, 309,
330, 400; `SourceInspector` l.37, 44, 99, 196, 215, 242, 243, 260, 280.

## Where the spec differs from the code
- LibraryStore 175-176: the half-record name is `item.json.<UUID>` (`LibraryPaths.recordName`), not
  `record.json.<UUID>`. The test uses the constant.
- The `chmod` and `mkfifo` cases, marked "reasoned" in the spec, all behaved as the spec expected.

## Found on the way: an existing test is flaky (suggest a GitHub issue)
- `aCopyOfTheDescriptorDoesNotKeepTheLock(isClosed: false)` in `LibraryTests.swift` failed once with `.inUse` in a
  full run while other test processes were running on the Mac.
- Checked in a scratch copy of the package (not committed): 3,000 rounds of open, drop the last reference,
  `LibraryStore(root:)` at once, with busy tasks beside it: the lock was still held 7 times. No new test or `chmod`
  was involved. So the lock is not always free right after the reference is dropped.
- Cause, reasoned and not tested: the thread or task inside `Library.open` (`uncancelled`) still holds the returned
  library for a moment after the caller has resumed.
- Not fixed: it needs a change outside this unit.

## Not verified
- Behaviour on another Mac or macOS version, or run as root (the `chmod` tests would fail).
- Whether the new tests make the flaky test above fail more often (they add some load).
- `scripts/coverage.sh` (unit U1) was not used; the numbers are from SwiftPM's JSON report.
