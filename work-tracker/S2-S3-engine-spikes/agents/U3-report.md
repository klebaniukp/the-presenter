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
