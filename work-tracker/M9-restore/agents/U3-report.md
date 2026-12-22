# U3 report: launch

2026-12-22, worktree `m1`, branch `feat/m9-launch`. Built, not committed. `CLAUDE.md` not edited.

## What changed (`Packages/PresenterSession`)

| File | Change |
|---|---|
| `Sources/.../ShowSession.swift` (new) | `SessionStatus`, `ResumeOffer`, `ShowSession` with `launch`, `send`, `edit`, `offer`; first library open with its time limit, late attach, loading, saver wiring |
| `Sources/.../SessionOutput.swift` (new) | Output wrapper: `.persist` to the saver, `.log` to the session, the rest to the caller's output |
| `Sources/.../StagePlan.swift` (new) | Pure function from `RestoredShow?` to the events of the first turn |
| `Sources/.../SessionLog.swift` (U2's) | `record` takes a finished line instead of a `LogEntry` (nothing called it), so entries and launch lines go through one injectable function and tests can read them |
| `Tests/.../LaunchFixtures.swift`, `LaunchTests.swift`, `StagePlanTests.swift` (new) | 30 test functions; 20 before, 50 now |

Duplicated because a test target cannot import another package's tests: small versions of `FakePlayer`, `FakeFactory`, `FakeOutput` and `eventually` from `PlayerCoordinatorTests`, and a one-page PDF writer.

## Failure branches

All in `LaunchTests`. In each the stage comes up or is black as specified. "Log" = the test also checks the log line.

| Branch | Test |
|---|---|
| Open throws `damaged`, `newerVersion`, `notWritable`, `unknownEntry` (injected) | `aLibraryThatDoesNotOpenDoesNotStopTheShow`: loop, offer, items as saved, still saved. Log |
| The same with real folders, and the lock held by a second open library | `aRealLibraryThatDoesNotOpen` (4 rows) |
| `inUse`: not saved, file bytes unchanged | `theShowFileOfAnotherCopyIsReadAndLeftAlone`. Log |
| `inUse` with a bad or missing show file: not moved | `aBadShowFileOfAnotherCopyIsNotMoved` |
| Open stalls past 5 s, answers later | `aStalledOpenBlocksNobodyAndIsAttachedLater`: one edit, stage goes on, checks resumed once. Log |
| Open stalls, then says `inUse` | `aStalledOpenThatThenFindsAnotherCopyStopsSaving` |
| Show file missing | `noShowFileGivesABlackStage`. Log |
| Show file damaged or newer | `aShowFileThatCannotBeReadIsKeptAside` (2 rows). Log |
| Same, cannot be moved; saving fails and recovers | `aBadShowFileThatCannotBeMovedIsReplacedByTheNextSave`. Log |
| Loop file missing or broken | `aLoopThatCannotOpenPlaysItsSafeCopy` (refused, fails), `missingFilesWithTheRealPlayersEndInBlack` (`OwnPlayerFactory`) |
| Loop was starting | `aLoopThatWasStartingIsNotStartedAgain`. Log |
| Item cannot open | `aBrokenSituationalItemFallsToTheLoopAndABrokenLoopToBlack` |
| Start never answers | `checksAreResumedAfterAStartThatTimesOut` |
| Entry gone | `anItemWithoutAnEntryStaysWithARedBadge` |
| `resumeUnfinished` throwing | `checksThatCannotBeResumedDoNotTouchTheStage`. Log. The real call cannot throw; the error comes from the test's stand-in |
| `launch` twice | `aSecondLaunchDoesNothing`. Log |

**Main actor during a stalled open:** `open` holds a real thread on a semaphore, and the test records that it is not the main thread. The test itself runs on the main actor. While `open` is stuck it sends a command and gets its answer (ignored, logged), lets the 5 s pass on a manual clock, and sees `launch` return with the loop on stage and `status.library == .opening`. The gate opens only after that.

## Commands and results

| Command | Result |
|---|---|
| `swift build --build-tests --package-path Packages/PresenterSession` (`.build` removed first) | `Build complete! (14,35 secs)`, 0 lines with "warning" |
| `swift test --package-path Packages/PresenterSession`, eight times | exit 0 each, `Test run with 50 tests in 1 suite passed` |
| `scripts/test.sh` | exit 0, `All 7 packages passed`, 0 lines with "warning:" |
| `scripts/check-app.sh --no-launch` | exit 0, `OK (launch check skipped)` |
| grep for `import AppKit`, `try!`, `fatalError`, `as!` in the sources | empty |
| `~/Library/Application Support/Presenter` | absent before the first and after the last run |

Mutations, each failing tests; sources restored, `shasum -c` OK:

| Mutation | Caught by (among others) |
|---|---|
| (i) the interrupted deck started by itself | `stagePlan`, `theInterruptedDeckIsOfferedAndTaken` |
| (ii) no refresh before the stage | `aShowThatNamesAnOldAssetFolderStartsWithTheNewOne`, `theOrderOfALaunch` |
| (iii) checks resumed before the stage | `theOrderOfALaunch`, `checksAreResumedAfterAStartThatTimesOut` |
| (iii b) checks resumed while the first start is going on | `checksAreResumedAfterAStartThatTimesOut` |
| (iv) black replaced by the loop | `aBlackOutputStaysBlackOverTheLoop`, `stagePlan` |
| (v) a library failure stops the launch | `aLibraryThatDoesNotOpenDoesNotStopTheShow`, `aRealLibraryThatDoesNotOpen` |
| (vi) `showEdited` when nothing differs | `anEditSendsOneChangeAndNoneWhenNothingDiffers` |
| extra: another copy's bad file moved / its show saved over / saved after a late `inUse` | the three `inUse` tests |
| extra: `.persist` dropped; late answer not attached; starting loop repeated | `everyTransitionIsSavedAndLogged`; `aStalledOpen…`; `aLoopThatWasStarting…` |

## Differences from the spec

1. **`inUse` is not tried again within the 5 s.** The brief gives that retry to U4, the spec's launch order puts it in step 1. Until U4, a relaunch while the killed process still exits runs without library and without saving.
2. **Late attach is in U3, at its minimum:** entries, one edit, then the checks. No change stream.
3. **A pending deck that is no longer in the show is not refreshed in the state.** `showEdited` does not touch `interruption` or `lastPresented`, and only the core can set them. `offer` shows it refreshed, but `returnTo` starts the saved copy: its file plays, while its safe copy may name a deleted folder. Decks still in the show are not affected. A fix needs a small core change.
4. **Another copy's show file** is read by a private function in `ShowSession` through `ShowSnapshot.decode`, as the spec's "Saving" says, because `ShowStateStore.load` would move a bad file.
5. If the open stalls and only then says `inUse`, the show may already have been saved, and a bad file moved aside. Saving stops from there on.
6. Extra internal parameters for tests: `resumeChecks` and `note`.
7. With no loop to start, the plan sends nothing, so there is no "no loop" notice at launch.

## Notes for U4

- Subscribe to `changes()` in `openLibraryInTime`, before `library.entries` is read there.
- An item whose entry is not yet in `entries` gets the red badge on the next `edit`. Until the change stream exists that includes an item just imported; with it, the badge goes when `.changed` arrives.
- The private property `openLibrary` holds the injected open; the public method of that name needs another name for it.
- `attach` does not start saving again after `inUse`; the later open must call `startSaving()`, set `isSaving` and save the current state.
- After an `inUse` or a time-out, `launch` leaves no timer behind. The open task holds the session weakly, so a library that arrives after the session is gone is released by its `deinit`.
- A loop that was starting stays out only until something is saved with an empty stage (an edit, for example). The launch after that starts the loop again.

## Not verified

- A real crash or kill, a volume that really hangs, macOS 14 and 15.
- That loading runs off the main actor: read in the code (a global queue), no test holds the file read.
- Anything visible: no output window or curtain was involved.
