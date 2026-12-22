# U2 Keynote tool: report

Status: done (2026-12-22). Nothing committed or pushed. Keynote was not launched, sent no event and raised no prompt.

## Changed

All under `Spikes/keynote-engine/`:

- `Package.swift`, `Info.plist`: tools 6.0, macOS 14, depends on `../engine-kit`; plist embedded with `-sectcreate`.
- `Sources/KeynoteSpikeKit/` (the logic, testable): `Keynote` (every event), `Arguments`, `Session` (send, preconditions, focus, log), `DocumentCommands`, `ShowCommands`, `EndCommands` (`end-test`, `watch`), `ExportCommand`, `Table`, `Run`.
- `Sources/keynote-spike/`: `main.swift`, `LiveEnvironment.swift` (real sender, windows, `NSWorkspace` open, run log).
- `Tests/KeynoteSpikeKitTests/`: fake Keynote plus 60 tests.
- `FINDINGS.md`: "Dictionary" from the spec, 14 rows `not run`, headings Setup, Results, Decision, Impact on the plan.

## Checks

| Check | Result |
|---|---|
| `swift build --package-path Spikes/keynote-engine` (after removing `.build`) | exit 0, `Build complete!`, 0 lines with `warning:` |
| `swift test --package-path Spikes/keynote-engine`, twice | exit 0 both, `Test run with 60 tests in 0 suites passed` (about 1.1 s) |
| `codesign -dv .../.build/debug/keynote-spike` | exit 0, `Identifier=app.presenter.spike.keynote`, `Signature=adhoc`, `Info.plist entries=5` |
| `keynote-spike --help` | exit 0, starts `keynote-spike: spike S2, drives Keynote by Apple Events and measures it.` |
| `keynote-spike table` | exit 0, header `\| Id \| Capability \| Verdict \| Numbers \| Note \|`, rows 0 to 13 `not run` |
| Run log location: a temporary line in `runs/`, `table` run from another folder, then removed | the line showed in row 0, so `runs/` is found from the tool's own path; the path is ignored by git |
| Codes in the test table against `sdef` output and `CocoaStandard.sdef`, by script | 40 pairs, 0 mismatches |
| Mutation: `KntcsteF` to `KntcsteX` in `show next` | exit 1, `Every event is built from the dictionary's codes` fails (2 cases); restored, same SHA-256, green |
| `pgrep -x Keynote` before and after | no process (exit 1) both times |
| `git status` for `Spikes/keynote-engine` and `work-tracker` | only these files, this report and `U3-report.md` (the other agent's); no `.build/` |

`scripts/test.sh` was not run: the brief rules out repository-wide commands that write, and nothing under `Packages/` changed.

Test cases per parameterised test: events 30, valid command lines 23, usage errors 26, help 4, no Keynote 12, permission 14, no document 7, probe 2, start refused 2, addressing 3, switcher 2, goto refused 3, notes 3, stop 2, end detection 3, export 2, verdict merge 5. The other 43 tests have one case each.

## Decisions where the spec was open or silent

1. **Added `freeze on|off`.** "Freeze" is a line of the S2 checklist ("try once") but no listed subcommand sets it. It has no results row.
2. **Added `export --all-stages`.** The spec says its effect on images is a live question, and the end-of-deck choice depends on it.
3. **`--via` also on `previous`, `burst`, `end-test` and `stop`** (`stop --via application` is the hidden `stop slideshow`), so whichever form works can be used everywhere.
4. **Defaults:** `start` sends `from` slide 1; `--every` is 1000 ms from press to press; `notes` reads the current slide.
5. **`end-test` reaches the last slide by starting there** (stopping a running show first), not by the unproven jump. It records a sample only when something changed; sampling is every 10 ms plus the read time.
6. **A failed or timed-out press ends the sequence**, so a hung app cannot collect queued presses.
7. **`goto` needs a running show** and tries `show`, then the slide switcher. After a `show` timeout nothing else is tried. The switcher is cancelled if a step fails.
8. **Verdicts are conservative:** what needs eyes is `look at the screen`; row 4 is never `works` by itself. Per row, the latest verdict of each command counts; `doesn't` plus `works` gives `works with caveat`; `doesn't` plus `look at the screen` stays `look at the screen`.
9. **Every subcommand except `probe` and `open` exits 3 the same way on missing consent; `open` with Keynote closed launches it and opens the deck before the first read can report it.**
10. **Library plus thin executable**, instead of one executable target.
11. `rtyp` = `utxt` (plain-text request for notes) is an Apple Event Manager code, not from the sdef.

## Not verified

Everything that needs a live Keynote. The points most likely to differ:

- That `current slide` follows a running show. If it does not, every `next` reads "no change within 2 s" and rows 4 to 6 rest on the owner's eyes.
- That the show opens a new window. `start` and `end-test` take the largest new window as the show; if Keynote reuses the editor window (play in window), only `playing` can signal the end.
- The wire forms Keynote accepts: `count` as container plus class, `show next` with no direct parameter, the export options as a plain record, the `rtyp` request. Tests check the values built, not Keynote's answer.
- `NSWorkspace` open with `activates = false`, the real environment closures (`LiveEnvironment.swift` has no tests), and which app the permission prompt names.
- macOS 14 and 15.

## Fix round 1

Findings 1, 2, 3, 14 and 16 of `review-spikes.md`, on `fix/spikes-review` (2026-12-22). Nothing committed. Keynote was not launched or sent an event; only `--help` and `table` were run.

### Changed

| Finding | Change |
|---|---|
| 1 | `end-test`: `playing` false is a sign of the end only after it read true since this start. If it never did, only the show window counts, and 30 presses without its loss give `look at the screen`, not `doesn't`. |
| 2 | `next`, `previous`, `burst`: refuse without a running show; stop when `playing` turns false, the show window goes or Keynote quits, and say after which press. A slide change is a row 5 lag only if the show is still there up to 1 s later. |
| 3 | `goto`: both candidates give `look at the screen`, with what `current slide` read. The inferred `doesn't` for `show` after a successful switcher is gone, since it rested on the same property. |
| 14 | Notes carry `error <code>, <kind>`. **Chosen:** the app's full text stays on the terminal and in the run log's `failure.message`, which `table` never prints (a test checks 11 failure sites). |
| 16 | A command's verdict and note come from the same record. A command that judged nothing adds no note to a row that has a verdict. |

`--help` has two new lines for `next`, `previous`, `burst`. `FINDINGS.md` needed no change. `burst` now reads the windows and `playing` between presses, so it is not quite back to back.

### Checks

| Check | Result |
|---|---|
| `swift build --package-path Spikes/keynote-engine` after removing `.build` | exit 0, `Build complete!`, 0 `warning:` lines |
| `swift test --package-path Spikes/keynote-engine`, five times | exit 0 each, `Test run with 72 tests in 0 suites passed`, 0 `warning:` lines |
| Before/after: all sources at `HEAD`, new tests | exit 1, `72 tests ... failed with 71 issues`; restored, same checksum over `Sources/`, green |
| `--help`, `table` | exit 0 both |
| `pgrep -x Keynote` before and after | no process |
| `git status --short` | mine: the 10 files under `Spikes/keynote-engine` and this report; the rest is other agents' work |

Failing before the fix: for finding 1, `playingThatNeverReadsTrueIsNotTheEndOfAShow` (the old code ended after press 1) and `withoutPlayingTheShowWindowAloneTellsTheEnd`; for finding 2, the 12-press K1 run (both variants), `Either sign of the end stops the series`, `aSlideThatMovesBeforePlayingTurnsFalseIsNotALag`, `aShowEndedByHandBetweenPressesStopsTheSeries`, `burstStopsWhenTheShowEnds`, `next, previous and burst need a running show`; also the tests for 3, 14 and 16.

### Risks and not verified

- **If `playing` reads false during a real show** (the case finding 1 describes), `next`, `previous`, `burst` and `goto` all refuse, and rows 4 to 6 cannot be measured. It is the only play-state property and a separate run has no window baseline. If `start` in the live run prints `playing not seen`, the check has to change before going on; the obvious change is to accept a window that covers a display.
- Which window is the show's in `next`/`burst` is a guess: those covering a whole display, else the largest. A show that swaps windows mid-show would be read as ended.
- An end that shows up more than 1 s after the slide number moved would still be recorded as a row 5 lag.
- If Keynote comes forward when a show ends, a series that ends the show records that in row 11.
- All of it is against the fake Keynote; nothing here is observed from the real app.

## Fix round 2

Closes the first risk of round 1 (2026-12-22): a `playing` that reads false during a real show no longer blocks rows 4 to 6. Nothing committed; Keynote was not launched or sent an event.

### Changed

- `next`, `previous`, `burst` and `goto` treat a show as running when `playing` reads true **or** a Keynote window covers a whole display. They refuse, with the same message as before, only when neither holds. An unreadable `playing` without such a window is now refused too (round 1 warned and went on).
- Each of them prints `show seen by: playing` or `show seen by: window covering a display` once, and logs it in a record without row or verdict.
- A series ends as before: `playing` false counts only if it read true in this command; the show window going counts in both cases. So with `playing` not seen, only the covering window can end it.
- One reading of the brief: when `playing` read true, the loss of the show window still ends the series too, as round 1 asked, not `playing` alone.
- `--help` names the two signals.

### Checks

| Check | Result |
|---|---|
| `swift build --package-path Spikes/keynote-engine` after removing `.build` | exit 0, `Build complete!`, 0 `warning:` lines |
| `swift test --package-path Spikes/keynote-engine`, three times | exit 0 each, `Test run with 75 tests in 0 suites passed`, 0 `warning:` lines |
| Before/after: round 1 sources, new tests | exit 1, `75 tests ... failed with 22 issues`; restored, same checksum, green |
| `--help`, `table` | exit 0 both |
| `pgrep -x Keynote` before and after | no process |
| `git status --short` (main checkout) | mine: files under `Spikes/keynote-engine` and this report |

Tests asked for: (a) `aWindowCoveringADisplayIsAShowWhenPlayingReadsFalse`; (b) `withoutPlayingTheSeriesStopsWhenTheCoveringWindowGoes`; (c) `With neither sign of a show nothing is sent` (now with `goto`); (d) the 12-press K1 run, still 10 presses, `show seen by: playing`.

Run from a worktree of another task: the branch is checked out only in the main checkout, so the files were edited there by absolute path. Nothing was written in the worktree.

### Risks and not verified

- Whether Keynote's show window covers the whole display is not observed. If it does not (play in window, or a display with a notch) **and** `playing` reads false, the commands still refuse.
- A Keynote editor in full screen also covers a display, so it passes the check without a show; presses then report `same slide`. The printed `show seen by` line is how to notice.
- A Keynote window that covers a display and stays after the show would hide the end when `playing` is not seen.
