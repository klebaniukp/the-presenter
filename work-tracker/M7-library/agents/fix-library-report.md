# M7 fix round: library findings L1 and L2 (2026-12-22)

Branch `fix/m7-review-library`. Nothing committed. Findings: `review-library.md` 1 and 2, `review-security.md` 4.

## Changed (under `Packages/PresenterLibrary`)
- `Sources/PresenterLibrary/Library.swift`: a recheck keeps better assets (`keepsAssets`, `finish`, `publish`); the queue pauses instead of refusing (`pauseIfThreadsAreHeld`, `goOn`).
- `Sources/PresenterLibrary/Blocking.swift`: `AbandonedWork.count` is what is still held; `isFull(limit:whenOneReturns:)`.
- `Sources/PresenterLibrary/LibraryStore.swift`: the new issue `assets.kept`.
- `BlockingTests.swift`, `LibraryTests.swift`, `LibraryRecoveryTests.swift`.

## L1: a recheck never takes away a good safe-mode copy
**Rule.** If the new outcome has no safe-mode copy and the record has one, the record keeps its assets, thumbnails included. `open` deletes only folders that the record does not name, so the files stay. The same holds for thumbnails alone, when nothing new was made. The rule is in the one place that all paths use: no room, time-out, pictures that could not be moved, a record that could not be saved, a check that could not begin.

**Notes side.** `setPDFNotes` empties the assets in the record itself, so there is nothing to keep, with or without room (tested with the real `AssetWriter`).

**Exception.** Images are their own safe-mode copy. If the check says `file.damaged`, their content is not what was imported, so that mark is not kept. A PDF's old pictures are kept also then.

**Badge (decision).** The colour comes from the new check, as always. `assets.missing` would be untrue, so it is replaced by a new note, `assets.kept`: "No new safe-mode copy could be made, so the earlier one is still used. If the disk is nearly full, make room and check again." A note does not change the colour:

| Recheck | Badge |
|---|---|
| All pages looked at, no room for the pictures | green, with the note |
| Could not begin | unchecked, with the note |
| Took too long | red `check.timeout`, with the note; the copy still takes over |

`assets.kept` is a new row for the catalogue in the spec. A later recheck that succeeds removes it.

## L2: the limit counts what is still held
**Count.** It goes up when a caller gives up and down when that work returns. Work that was given up on before it began is taken off too; otherwise a stall on a busy Mac would count for ever.

**Cancelled work counts too, until it returns (goes beyond the finding).** Lowering the count alone would have broken the rule for video: `checkVideo` puts a deadline around a blocking read. At the deadline the read is only cancelled, the outer work returns at once, and the count would fall to 0 with the thread still hanging. It also closes the gap under "Not checked" in `review-library.md`: a hung check that the operator cancels. Work that listens is counted only until its next piece.

**Refused entries (decision).** Nothing is refused any more. At the limit the queue pauses: entries stay `waiting`, in order, with their report and assets unchanged and no attempt counted. When a thread returns the queue goes on by itself. If none does before the app ends, the entry is `waiting` on the disk and `resumeUnfinished` takes it in the next run. Cancel, remove and `setPDFNotes` work as for any waiting entry.

**What the operator sees.** While paused, a new file shows "waiting" and an unchecked badge, not red. No text says why; only the log does. If M8 should show the reason, that needs a new issue or a library state.

The spec text "After 3 abandoned threads in one run, new checks end with red `check.timeout` without starting" (Concurrency), C6 and U6 are out of date with this. I have not edited the spec.

## Tests
- L1: `aRecheckWithoutRoomKeepsTheSafeCopy` (real `AssetWriter`, injected low space, next run, player factory, renewed copy, other notes side), `anImageRecheckThatCannotBeginKeepsItsSafeMode`, `whateverStopsARecheckTheAssetsStay` (five causes). `aLinkInsideTheContentIsNotHandedToTheCheck` now runs for both kinds of safe-mode copy and expects the new behaviour.
- L2: `afterThreeStalledImportsThatEndedTheNextFileIsChecked`, `whileThreeThreadsAreHeldChecksWaitAndThenGoOn` (replaces `afterThreeAbandonedThreadsNoCheckStarts`, which asserted the old red badge), `aCheckThatWaitedForThreadsIsMadeInTheNextRun`.
- Count: `whatReturnsWhileItIsGivenUpOnIsCountedAsHeldFirst` (hooked; stall, deadline, cancel), `theCountComesBackToZeroWhateverEndsFirst` (300 at once), `aThreadInsideWorkPastItsDeadlineIsStillHeld`, `aFullCountCallsOnceWhenOneReturns`.
- Tests that need work to have begun now repeat with more time if the Mac was too busy to begin it. Two early versions of the new tests failed once each for that reason before I changed them.

## Checks
- Clean build with tests: exit 0, `Build complete!`, 0 warnings.
- `swift test --package-path Packages/PresenterLibrary`, five times in a row, each exit 0 (269 tests before, 278 now): `Test run with 278 tests in 6 suites passed after` 22.593, 30.301, 22.111, 22.991, 22.111 seconds. The Mac was loaded (load average about 25).
- `grep -rn 'try!\|fatalError\|as!' Packages/PresenterLibrary/Sources`: empty.
- One more full run left no new temporary folder. There are 25 older `presenter-library-*` folders, 24 of them from 17:38 to 17:46; I did not find out which run left them, and did not delete them.

### Mutations (all restored byte-identical)
| Mutation | Failing tests |
|---|---|
| (i) old assets dropped when the outcome has none | `aRecheckWithoutRoomKeepsTheSafeCopy`, `anImageRecheckThatCannotBeginKeepsItsSafeMode`, `whateverStopsARecheckTheAssetsStay`, and the link test |
| (ii) count never lowered | `afterThreeStalledImportsThatEndedTheNextFileIsChecked` and 9 more |
| (iii) refused entries stored as `done` | `whileThreeThreadsAreHeldChecksWaitAndThenGoOn`, `aCheckThatWaitedForThreadsIsMadeInTheNextRun` |
| `setPDFNotes` keeps the assets | `changingTheNotesGivesUpTheSafeCopyFirst` and 2 more |
| no note; changed images kept | one or more each |
| new folder with thumbnails only is moved in beside the kept one | `whateverStopsARecheckTheAssetsStay` (survived at first; the test is now stricter) |
| cancelled work not counted; work that never began not taken off | `aThreadInsideWorkPastItsDeadlineIsStillHeld` and others; `theCountComesBackToZeroWhateverEndsFirst` |
| no limit; queue never goes on | `whileThreeThreadsAreHeldChecksWaitAndThenGoOn` |

## Not verified
- A disk that is really full, a real stick that stops answering, a real AVFoundation or PDFKit call that hangs.
- With the fixes of the two other coders: this branch was tested alone. `count` now goes down, which matters if one of them reads it.
- `scripts/test.sh`, macOS 14 and 15, a release build.

# Lock release

Branch `fix/m7-review-assets`, with the three fix rounds merged. Not committed.

## Cause
Two separate causes, each measured by itself. The probe (temporary, removed) opened a library, subscribed, let go of the last reference, waited for the end of the stream and opened again, in 4 lanes with a folder each, with 12 busy `yes` processes. With "spawning", one more thread of the same process started `/usr/bin/true` over and over.

| Code | Refused with `.inUse`, no spawning | Refused, with spawning |
|---|---|---|
| before | 82 of 4,000; 178 of 8,000 | 691 of 8,000 (1,821 spawns) |
| lock released first in `deinit` | 0 of 8,000 | 497 of 8,000 (1,491 spawns) |
| and unlocked explicitly (final) | 0 of 24,000 | 0 of 24,000 (5,064 spawns) |

1. `Library.deinit` ended the streams in its body; the store, and the lock with it, went only afterwards. Whoever woke at the end of the stream could be faster.
2. The lock belongs to the open file, not to one descriptor. A program that is being started has a copy for a moment, so closing ours did not end the lock. `O_CLOEXEC` was set already, on every descriptor of the store (`Descriptor.init`); it does not cover that moment.

## Change
- `Library.swift`: `deinit` calls `store.release()` before it ends the streams, the order `close` had already. Reasoned from the code: imports and checks hold the library, so none is going on in `deinit`.
- `LibraryStore.swift`: `release()` calls `flock(LOCK_UN)` before it closes. That ends the lock for every copy. It covers `close` too.

## Tests (deterministic, no hook in the sources)
- `aLibraryNobodyHoldsLetsGoOfTheLock`, tightened: the reader runs inside the call that ends the stream, and tries the lock there. Needs macOS 15 (task executor), so it is skipped on 14.
- `aCopyOfTheDescriptorDoesNotKeepTheLock` (new; after `close` and after letting go): a duplicate of the lock's descriptor stays open.
- Old order put back: the first failed 20 of 20 runs. Unlock taken out: the second failed 20 of 20. Fixed code: 20 of 20 passed. Sources restored byte-identical.
- A first version of the order test used an actor with its own executor and passed on the old order too. It was replaced.

## Checks
- `swift test --package-path Packages/PresenterLibrary`, 10 times in a row: 297 tests in 6 suites passed each time, 41.2 to 41.6 seconds.
- `swift test --package-path Packages/PresenterPlayers`, 3 times: 119 tests in 8 suites passed each time, 20.8 to 21.1 seconds.
- No failure and no warning in the 13 runs. They ran without the extra load. Forbidden patterns: none. No `yes` left.

## Do the checks' fix and the count fit?
Yes, by reading; no test runs the two together with real hung videos.
- `PPTXCheck` never reads the count. It hands `abandoned` on, and stops at the first video that times out or stalls, so one deck leaves about one held piece of work (two for a moment, while the outer deadline gives up and the inner read is cancelled). The library reads the count between checks and pauses at 3.
- Now that the count goes down, a deck whose video answers late no longer counts against the next ones. Stopping at the first is still right: it bounds what one deck can hold.
- Two comments are out of date, not changed here: `PPTXCheck.swift`, "after `abandonedThreads` of them the library checks nothing until a restart" (now: until one returns), and `LibraryLimits.swift`, `abandonedThreads`, "after this many in one run" (now: while this many are held).

## Not verified
- macOS 14 and 15, a release build, `scripts/test.sh`, two real app processes.
- If opening fails after the lock was taken (a damaged folder), the lock is only closed, not unlocked, so a program being started at that moment could still hold it briefly.
