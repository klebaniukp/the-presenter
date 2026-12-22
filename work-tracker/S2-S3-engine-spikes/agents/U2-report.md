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
