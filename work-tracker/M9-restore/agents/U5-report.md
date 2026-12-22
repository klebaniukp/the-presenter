# U5 report: crash and restart

2026-12-22, worktree `m1`, branch `test/m9-restart`. Test files only, not committed. No file under `Sources/` changed, nor `CLAUDE.md`.

One file added: `Packages/PresenterSession/Tests/PresenterSessionTests/RestartTests.swift` (16 test functions; 65 tests before, 81 now).

## Defects and gaps found (kept as tests, marked `withKnownIssue`)

### 1. `close()` can return with a save still on its way (defect)

`ShowSession.close()` (`ShowSession+Library.swift`) waits for `saver.flush()` and only then sets `stage.saver = nil`. The main actor is free in between. A player or timer event handled there is still given to the saver, and is written after `close()` has returned, while or after the library lock is let go. The comment there, "from here on the file may be another copy's", does not hold.

- Deterministic test: `nothingIsWrittenAfterClose`. A save is held, an end-guard timer runs out during `close`, and the file changes after `close` returned:
  `Expectation failed: later == atClose` ... `later → 3503 bytes`, `atClose → 3517 bytes`.
- It also happens with nothing injected. `twentyCrashes...` failed 3 times in repeated full-suite runs because a folder could not be removed after `close` (`Operation not permitted`, `show.json` left). One traced failure: `close` returned at ...958.8008, `show.json` was written at ...958.8050, `saver=false`.
- Effect (reasoned, not tested): at quit the process may end during that write (a temporary file is left, see 2), or the write lands on a file another copy now owns. The window is short.
- Possible fix (reasoned, not tested): take the saver away from `stage` before the last `flush`, or flush again after it has been taken away.
- The test cleanup therefore closes and then flushes the saver (`Run.end()`).

### 2. A save cut short by a crash leaves `show.json.new-<UUID>` for ever (gap)

Nothing removes it (searched `PresenterSession` and `PresenterCore` sources; run). The launch ignores it, whole or half written, as it should. After 20 rounds with 5 crashes inside a save, 5 such files were there. The spec says nothing about cleaning them; the brief expects "cleaned" and "no leftover files growing". Each is one show file in size. Tests: `aWriteCutShortLeavesAFileThatIsIgnored` (2), `twentyCrashes...` (1).

## Cases

A crash is a copy of `Library/` and `show.json` taken while the first session runs, after the saver is drained; a new session starts on the copy.

| Test | Asserts |
|---|---|
| `aDeckOnStageAtTheCrashIsOfferedAndTaken` (PDF; pictures; situational armed; video loop) | Loop or armed situational on stage (by picture; video: a frame exists), offer for slide N, saved file holds it; `returnTo` shows slide N by picture; offer gone, also in the file |
| `theOfferSurvivesFurtherCrashesUntilItIsAnswered` | Same offer, with the first crash's time, after two more crashes, goSituational and black |
| `aDismissedOfferDoesNotComeBack` (crash; clean close) | No offer on the next launch, none in the file |
| `aDeckThatWasStillStartingIsOffered` (goItem; returnTo slide 2) | Loop, `wasStarting`, queue anchor and last presented unchanged; taking it shows the slide |
| `aBlackOutputIsStillBlackAfterTheCrash` (loop; over a deck) | Black with the loop behind; offer only over a deck; black again reveals the loop |
| `aCleanCloseAfterTheDeckWasLeftGivesNoOffer` | Same folders: library opens, saving, no offer, same show |
| `aCleanCloseWithADeckOnStageStillOffersIt` | Offer (see Differences 1) |
| `anEntryCheckedAgainBetweenTheRunsPlaysFromItsNewFolder` (loop; deck) | `assets-2` in the show and the offer, `assets-1` deleted; with the original spoilt, safe mode shows the right slide |
| `anEntryRemovedBetweenTheRunsKeepsItsItemWithARedBadge` | Red badge, loop on stage, `isMissing`, `returnTo` ignored, survives another crash, next deck starts |
| `aDamagedLibraryDoesNotStopTheRestore` | `failed(.damaged)`, loop, offer taken, saved |
| `aShowFileCutShortGivesAFreshShowAndIsKept` (0 bytes; 1; half; all but 1) | `unreadable(.corrupt)`, empty show, black, bad bytes kept aside, a new show is saved and restored |
| `aWriteCutShortLeavesAFileThatIsIgnored` (whole; half) | A real image from inside a save (rename hook): old show restored; leftover is known issue 2 |
| `aCheckUnfinishedAtTheCrashIsResumedOnceTheStageIsUp` | Record on disk `waiting`, 1 attempt; checks asked for with the loop up and the entry still `waiting`; ends green; staging empty |
| `aSecondSessionOnTheSameFoldersPlaysAndDoesNotSave` | `inUse`, plays and takes commands, not saving; file and folder unchanged; the first goes on saving |
| `twentyCrashesInARowKeepTheShowAndTheFoldersInOrder` (seeded; 5 inside a save, 5 or more while starting) | Each round: restored, library open, saving, same show, stage, cover and offer as the spec's table says; at the end the library holds the same files as at the start |
| `nothingIsWrittenAfterClose` | Known issue 1 |

## Commands and results (final file)

| Command | Result |
|---|---|
| `swift build --build-tests --package-path Packages/PresenterSession`, `.build` removed | `Build complete! (10,82 secs)`, `warning lines: 0` |
| `swift test --package-path Packages/PresenterSession`, five times | exit 0 each, `Test run with 81 tests in 3 suites passed ... with 4 known issues.`; 4.1, 6.2, 6.1, 5.7, 5.5 s |
| The same, 30 more times (`--skip-build`) | `failed runs out of 30: 0` |
| `scripts/test.sh` | exit 0, `All 7 packages passed`, 0 lines with `warning:` |
| `git status --short` | the test file and this report |
| `ls "$HOME/Library/Application Support/Presenter"` | absent before and after |
| `PresenterRestartTests-*` in the temporary directory | 0 before, 0 after |

`PresenterSessionTests-*` folders grow by about 12 to 15 a run (795 before my loops, over 2500 after them), each with a `show.json`. They come from the existing tests (seen with `--filter LaunchTests` alone: 12); `RestartTests` alone adds none. Cause not verified. `TemporaryDirectory.*` entries appear for every `swift test` filter tried.

## The tests can fail

In a scratch copy of `Packages/`, since removed:

- No refresh at launch: `Expectation failed: run.state.show.queue.first?.safeMode == new.safeMode`, `... run.state.playback?.mode == .safeMode`, `... run.colour == .white`
- Offer kept after dismiss: `Expectation failed: second.session.offer == nil`, `... third.session.offer == nil`, `... interruption(in: third.showFile) == nil`
- Second session saves: `Expectation failed: !second.session.status.isSaving`, `... Data(contentsOf: first.showFile) == saved`

## Differences from the spec or brief

1. "Clean close gives no offer" holds only when no deck is on stage. `close` leaves the stage as it is, so a deck on it is offered at the next launch, as the spec's restore rule and question 1 have it. Both are tested.
2. The session is driven through its public surface, but the tests use `@testable`: the internal initialiser (manual clock, a hook on the write and on `resumeChecks`), `ShowFile(rename:)` for a crash inside a save, and `stage.saver.flush()` to drain the saver before a copy.
3. First sessions are closed after the copy, to clean up. No test drops every reference and relaunches on the same folders.
4. A launch that starts nothing (the loop was starting) saves nothing, so the file still says so and the next launch is black too until something changes. U3 noted this; the rounds allow for it.

## Not verified

- A real process kill or a power cut. A folder copy is not atomic and is not a kill.
- Anything visible or audible: no window; pictures are read from the player's own frame, the video's content is not read.
- How often defect 1 happens in the app.
- macOS 14 and 15.
