# U3 PowerPoint tool: report

Status: done (2026-12-22). Nothing committed. PowerPoint was not launched and was sent no event; its sdef was read statically.

## Changed

All under `Spikes/powerpoint-engine/`:

- `Package.swift`, `Info.plist` (identifier `app.presenter.spike.powerpoint`, usage text), `.gitignore` (`__pycache__/`).
- `Sources/powerpoint-spike/`: `PowerPointEvents` (every event), `Arguments`, `Session`, `StartCommands` (probe, open, start, status), `SteppingCommands` (next, previous, burst, goto, stop, end-test, notes), `OutputCommands` (export, watch, clicks), `ClickCounter`, `Results`, `Run`, `main`.
- `Tests/PowerPointSpikeTests/`: `EventTests`, `CommandTests`, `ArgumentAndClickTests`, `FakePowerPoint`, `Fixtures/clicks/` (small hand-written XML).
- `make-dialog-decks.py`, `test_make_dialog_decks.py`, `FINDINGS.md`.

## Checks

| Check | Result |
|---|---|
| `swift build --package-path Spikes/powerpoint-engine` (after `swift package clean`) | exit 0, no warnings, `Build complete!` |
| `swift test --package-path Spikes/powerpoint-engine`, twice | exit 0 both, `Test run with 56 tests in 0 suites passed` |
| `python3 -m unittest discover Spikes/powerpoint-engine` | exit 0, `Ran 7 tests`, `OK` |
| `codesign -dv .../.build/debug/powerpoint-spike` | `Identifier=app.presenter.spike.powerpoint`, `Signature=adhoc` |
| `--help`, `table`, `clicks` on the fixture zipped in a temporary folder | exit 0 each; unknown subcommand and missing file exit 2 |
| Mutation: `go to next slide` `sPPTSnxS` to `sPPTSnxT` | exit 1; `commandMatchesTheSdef` (case "go to next slide") and 11 behaviour tests fail. Restored, same checksum, green. The builders were not edited afterwards |
| `pgrep -x "Microsoft PowerPoint"` | no process, before and after (exit 1) |
| `Spikes/engine-kit`, `.gitignore` | unchanged |

`clicks` writes a log record; `runs/` from my fixture runs was deleted, so the owner's table starts empty.

Test case counts (tests not listed have one case): `parsesAValidLine` 22, `rejectsABadLine` 23, `readMatchesTheSdef` 20, `commandMatchesTheSdef` 9, `rejectsAMissingFile` 3, `gotoTriesEachWayUntilOneWorks` 3, `showSetupSetsTheRangeAndTurnsPresenterViewOff` 3, `missingPermissionExitsWithThreeAfterOneEvent` 2, `openWaitsUntilTheDocumentIsListed` 2, `exportCountsTheNewFilesAndReadsTheirSize` 2, `startRefusesASlideOrDisplayThatDoesNotExist` 2.

Single-case tests: `enumerationNamesMatchTheSdef`, `windowBoundsAreLeftTopRightBottom`, `countsClickEffectsInPresentationOrder`, `countsFromAPptxFile`, `aFileThatIsNotAPresentationIsAnError`, `parsesTheTimeoutInSeconds`, `probeReportsAGrantedConsent`, `probeSendsNothingWhenPowerPointIsNotRunning`, `openRefusesWhileAnotherDocumentIsOpen`, `openStopsAtOnceWhenConsentIsMissing`, `startSetsTheShowUpBeforeRunningIt`, `startMovesTheShowToTheOtherDisplay`, `aShowWithoutANewWindowIsNotReportedAsAFailedMove`, `startOnTheWrongSlideIsAFailure`, `startDoesNotRepeatARunThatTimedOut`, `startRefusesWhileAShowIsRunning`, `startWithADeckOfNoSlidesSaysSo`, `statusReadsEveryPropertyAndKeepsGoingPastAnUnknownOne`, `statusWithoutAShowIsNotAFailure`, `nextSendsOneEventPerPressAndSaysWhenTheSlideStays`, `previousGoesBack`, `aNextThatTimesOutIsSentOnceAndEndsTheSeries`, `nextStopsWhenTheShowEnds`, `nextWithoutAShowSendsNothing`, `aFrontmostPowerPointIsNotCountedAsATestOfFocus`, `aStolenFocusIsReported`, `aReadThatFailsIsNotAChange`, `burstSendsAllPressesWithoutReadingInBetween`, `burstStopsAtATimeout`, `gotoTheSlideOnScreenProvesNothing`, `stopEndsTheShowAndLeavesTheDocument`, `stopThatLeavesTheWindowIsAFailure`, `notesPrintsTheStartOfTheTextAndLogsOnlyItsLength`, `notesOfTheSlideOnScreenMayBeEmpty`, `aSlideWithoutANotesBodyReportsZero`, `endTestEndsByLosingTheWindow`, `endTestEndsByState`, `endTestGivesUpAfterThirtyPresses`, `endTestDoesNotPressAgainAfterATimeout`, `endTestDoesNotTakeAQuitForAnEndOfShow`, `exportThatWritesNothingIsAFailure`, `watchPrintsNewWindowsAndTheEndOfTheShow`, `tableKeepsTheLatestVerdictOfACommandAndTheWorstAcrossCommands`, `tableReadsTheRunLogs`, `findingsHasOneLinePerTableRow`.

## Decisions where the spec was open

1. `start` sets all five settings every time: range type, starting slide, ending slide, `show with presenter` false, show type (default `speaker`), so a saved kiosk setting cannot leak in. It refuses while a show is running.
2. `--timeout` is in seconds. It replaces the event timeouts, not the 2 s wait for an effect.
3. A press that fails or times out ends the series in `next`, `previous`, `burst` and `end-test`. The position is read, nothing is resent.
4. `goto` candidates: `go to slide` on the slide show view, then on the document window's view. Only the first working one gives `works`; only the second gives `works with caveat`.
5. `end-test` window loss is the app's slide show window count reaching 0, or a window gone from screen while the count cannot be read. It samples every 10 ms and logs a sample only when something changes. A quit is not counted as an end of show.
6. `table`: a repeated subcommand replaces its earlier verdict; across subcommands the worst wins. `print steps` is kept per slide. Delete `runs/` to start over.
7. `open` goes through `NSWorkspace` (spec, "Rules for every send"), so the tool builds no `open` Apple Event, although row 1 is titled "Open by Apple Event". This path is in `main.swift` and is not executed by any test.
8. `watch --seconds` is required; `burst --count` defaults to 5.
9. `clicks` counts `clickEffect` in the main sequence only (not shape triggers), and takes the `Choice` branch of `mc:AlternateContent` so effects are not counted twice.
10. `make-dialog-decks.py`: "missing font" replaces the Latin typeface names in the theme and slides. "Missing video" inserts a linked-video picture with a 1 x 1 poster into `ppt/slides/slide1.xml`, because P1 has no video.

## Not verified

- Anything against the real app: that the events are accepted, the reply types (integers, enumerations, text), the form of the `count` events, `bounds` as a list of four numbers, `save` with the PNG and PDF values, the order in which state and window change at the end of a show.
- That the dialog decks raise the intended dialogs. The inserted video shape could raise a repair dialog instead of a missing-link one.
- The permission prompt, `NSWorkspace` open, the real window, display and focus probes as used by this tool.
- `clicks` on a deck saved by PowerPoint (only hand-written XML).
- `scripts/test.sh` was not run: it builds into `Packages/`, which this unit may not touch, and this unit changes nothing there.
- macOS 14 and 15.

## Open questions and risks

- No subcommand sets `automation security`, `start up dialog` or `update links`, so the "suppress" half of row 12 is not measured. The spec's subcommand table has none. Recommendation: decide after stage 2 shows which dialogs appear.
- While a dialog blocks replies, `watch` looks at windows only about every 2 s. `--timeout 0.5` tightens that.
- The log folder is taken from the source path at build time; moving the checkout needs a rebuild.

## Fix round 1 (2026-12-22, review findings 4 to 14)

Branch `fix/spikes-review`. Nothing committed. PowerPoint was not launched and was sent no event. The findings are in `agents/review-spikes.md`.

### Per finding

| # | Change | Test |
|---|---|---|
| 4 | `next`/`previous` read the state again just before each press, after the `--every` pause. A show found ended there gets no further press | `aPressIsTimedAgainstAStateReadJustBeforeIt` |
| 5 | `export` looks only at files of its type under its own new name (hidden files skipped), counts readable images or PDF pages and gives `works` only when that equals the slide count. Otherwise `works with caveat`, or `doesn't` (exit 1) when there is none, with the counts in the note | `exportIsNotWorksWithoutOnePictureForEverySlide` (4), `exportCountsOnlyReadablePicturesOfItsOwn` (4); `exportCountsTheNewFilesAndReadsTheirSize` now writes and expects 6 of 6 |
| 6 | Row 11 is `works` only when an event sent with PowerPoint behind had a visible effect; without one it is `look at the screen`. Theft stays `doesn't` | `gotoTriesEachWayUntilOneWorks`, `aNextThatTimesOutIsSentOnceAndEndsTheSeries`, `burstStopsAtATimeout`, `stopThatLeavesTheWindowIsAFailure`, `exportCountsOnlyReadablePicturesOfItsOwn` |
| 7 | A timeout with no observed effect is `look at the screen` (`next`, `previous`, `burst`, both places in `end-test`). With an effect it stays `works with caveat`. Nothing is resent | the timeout tests above, `aNextThatMovedButNeverRepliedIsACaveat`, `endTestThatCannotReachTheLastSlideSaysToLook`, `endTestDoesNotPressAgainAfterATimeout` |
| 8 | Any failing exit of `start` or `open` without a verdict of its own records `look at the screen` with `failed: ...`. Failed set-up events count in row 2; "could not open" is `doesn't`, counted in row 1 | `aStartThatFailsEarlyReplacesTheEarlierSuccess` (2), `aStartWithoutPermissionReplacesTheEarlierSuccess`, `anOpenThatFailsReplacesTheEarlierSuccess` |
| 9 | `goto` stops after a timed-out candidate, and a candidate whose own event failed is never credited (`look at the screen`, exit 1) | `gotoStopsAfterATimeoutAndCreditsNothing` (2), `gotoDoesNotCreditAnEventThatFailed` |
| 10 | Numbers are per subcommand: `next reply: ...; burst reply: ...` | `tableKeepsTheLatestVerdictOfACommandAndTheWorstAcrossCommands` |
| 11 | `start` waits up to 10 s for the show. Once the slide is confirmed it waits only 2 s more for a new window | `startWaitsForAShowThatIsSlowToAppear` |
| 12 | `end-test` refuses, with a message and no verdict, when the state reads done just before the first press | `endTestRefusesAShowThatIsAlreadyDone` |
| 13 | "Known limit" line in `FINDINGS.md` (layouts and masters are not read) | none, text only |
| 14 | Table notes carry the error kind and code. The app's text stays on the terminal and in the local log | `theAppsErrorTextNeverReachesTheTable` (10) |

`--help` changed on one line (`goto ... until one times out`). `FINDINGS.md` changed only by the line for finding 13.

### Before and after

- Tests written first, run against the unfixed code: exit 1; tests for findings 4 to 12 and 14 failed (69 tests).
- Fix 4 reverted alone at the end: exit 1, `a press was credited with a change it did not make: [11.5, 2.2, 2.0, 1.1, 1.0]` ms (each press really takes 10 ms), and the summary was not `slide 1 -> 6`.
- Fix 5 reverted alone at the end: exit 1, the three export tests failed with 22 issues.
- Both restored to the same checksums, then green.

### Checks

| Check | Result |
|---|---|
| `swift build --package-path Spikes/powerpoint-engine` (after clean) | exit 0, 0 warnings |
| `swift test --package-path Spikes/powerpoint-engine`, twice | exit 0 both, `Test run with 69 tests in 0 suites passed` |
| `python3 -m unittest discover Spikes/powerpoint-engine` | exit 0, `Ran 7 tests`, `OK` |
| `--help`, `table`, `clicks` on the fixture | exit 0 each |
| `pgrep -x "Microsoft PowerPoint"` | no process, before and after (exit 1) |
| `git status` | in `Spikes/powerpoint-engine`: 10 modified files, no `__pycache__`, no `runs/`. The other changes in the checkout are not mine |

### Left as it is, and not verified

- Timeouts outside the four places of finding 7 are unchanged: `stop` with the window still there and `export` with no file are still `doesn't`.
- Finding 4 is closed only when the pause covers the app's delay. With `--every 0` the state is read right after the previous change, so a position that follows later could still be taken for the next press's effect (reasoned, not run). The run sheet uses `--every 1500`.
- A refused `start` (for example, a show already running) now replaces an earlier `works` in row 2 with `look at the screen`. Running `start` again restores it.
- Whether PowerPoint's export includes hidden slides is not known. If it leaves them out, row 10 reads `works with caveat` with, for example, 5 of 6. If it writes images under other names than the one asked for, row 10 reads `doesn't` and the note says how many other files appeared.
- Nothing was run against the real app.
