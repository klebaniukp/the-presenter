# Review: asset writer seams and storage fault tests (2026-12-23)

Verdict: **Ready after fixes** (CHANGES REQUESTED): one test does not test what it says. Production code: no findings.
Everything was run in a scratch copy of `Packages/`, not in the worktree.

## Blocking
None.

## Should fix

### 1. The cancel test passes when the cancel does nothing
`Packages/PresenterLibrary/Tests/PresenterLibraryTests/AssetWriterTests.swift:1043-1064`, `aRunCancelledWhileAnImageIsReadLeavesNothing`

    var stuck = writer(players) // the page time is far off: only the cancel can end the wait
    ...
    stuck.inspectImage = { _, _ in
        gate.wait()
        return []
    }
    ...
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }

The comment is untrue: `Gate.wait()` (`ImportFixtures.swift`) gives up by itself, `semaphore.wait(timeout: .now() + 5)`.
After those 5 s the run goes on, meets a later `checkCancellation()` and throws the same `CancellationError`, with the
same empty folder and one stop.

Failure scenario: someone breaks the cancel handler of `runBlocking`. Cancelling a check then waits for a hung disk
until the stall limit (20 s by default) instead of returning at once. This test stays green.

Evidence: **verified**. With the body of `onCancel` in `runBlocking` (`Blocking.swift`) emptied, the test passed, after
5.078 s instead of 0.006 s.

Smallest fix, after the `#expect(throws:)`: `#expect(stuck.abandoned.count == 1)` (the thread is still held, so the
caller did not wait for it). **Verified**: passes on the present code, fails with the emptied handler.

## Minor
None.

## 1. Production behaviour
Unchanged (read in the code, and see the runs below).
- `listImages`: the default is the replaced expression. `inspectImage`: the default is `checkImage`, called with the same
  file and limits. `writeAsset`: the default is the replaced `write(contentsOf:)`; `synchronize`, `close` and the
  `unlink` on error stay outside the seam.
- The first two still run inside the same `offMain` call, so queue, stall limit and abandoned-thread count are the same.
  `writeAsset` runs where the write ran, inside `AssetFolders.add`. The closures are `@Sendable` and capture nothing.
- `XMLScan.swift`: only the access level of `XMLReading` changed.

## 2. Would the tests fail with the behaviour broken?
14 production changes were tried, each with the named test or suite: 13 caught, 1 survived (finding 1).

| Production change | Caught by |
|---|---|
| `listImages` default returns nothing | existing `imageProblemsNameTheirSlides` |
| `inspectImage` default finds nothing | existing `imageProblemsNameTheirSlides` |
| Hung still: `check.timeout` left out | `aHungStillOfAVideoEndsTheCheck` |
| Lock file may be a pipe | `aPipeInPlaceOfTheLockFileIsRefused` |
| Half record removed recursively | `aFolderNamedAsHalfARecordIsLeft` |
| Entry dropped if its recovered record cannot be saved | `anEntryThatCannotBeSavedAtOpenIsStillThere` |
| `evict` error swallowed | `anEntryThatCannotBeTakenOutStays` |
| Error while walking a folder ignored | `anImageFolderThatCannotBeLookedThroughIsNotChecked` |
| Link among the assets skipped | `assetsThatCannotBeSyncedAreNotKept` |
| Second look: unreadable reported as changed | `aSourceThatCannotBeReadAgainAfterTheCopy` |
| `EINTR` on read is an error | `anInterruptedReadOrWriteIsTriedAgain` |
| Foreign error of an import step mapped wrongly | `anImportStepAnswersWithImportErrorsOnly` |
| `ELOOP` of the parent mapped wrongly | `aParentFolderThatLinksToItselfCannotBeRead` |
| Cancel ignored by `runBlocking` | **not caught**, finding 1 |

The other new tests were read, not mutated. Each asserts a result that a named change would alter (reasoned, not run).

## 3. Flakes, hangs, leftovers
- The 5 timing tests: 40 of 40 runs passed with 42 busy processes on 14 cores.
- Full package suite, 4 runs with 28 busy processes: none of the new tests in this review's scope failed. No
  `presenter-library-*` folder was left in a private `TMPDIR`.
- `aHungStillOfAVideoEndsTheCheck` has the tightest limit (0.2 s) and would fail if the main actor were busy that long.
  The longest wait measured in the loaded runs was 0.066 s, so this is not reported as a finding.
- Every gate is opened by a `defer` and gives up after 5 s. Every `chmod` is undone by a `defer`; `LibraryPlace` also
  gives back all folder modes before it removes the place.

## 4. Outside the test's own folder
Nothing is written outside it. `theCopierOfTheAppCountsHeldThreadsWithAllOthers` asks for the free space of the system
temporary folder (read only). `theCheckOfTheAppCountsHeldThreadsWithAllOthers` avoids the user's font folder.

## Noted, not caused by this change
In the 4 loaded full runs these existing tests failed: `fontsThatPowerPointBringsAreThere` (4 of 4),
`aPowerPointDeckIsCheckedAndGetsNoCopy` (2), `eachKindIsImportedCheckedAndPlayed` (2). The cause was not looked into;
`aPowerPointDeckIsCheckedAndGetsNoCopy` ended after 30 s, which suggests a time limit (reasoned).
`theDefaultListNamesTheSixteenShowFonts` failed only because the scratch copy has no `scripts/` folder.

## Not checked
Other Macs, macOS 14 and 15, running as root. `scripts/test.sh` was not run. `Downloader` and `SetupContext` are another
review's.
