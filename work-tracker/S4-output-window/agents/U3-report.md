# S4 U3 report: capture

Status: static stage done (2026-12-22), branch `spike/s4-capture`. Not committed. No window shown, no engine launched, no Apple Event, no permission prompt. No `SCStream`, `SCShareableContent` or `SCContentFilter` was created, and `capture` has never been run.

## What changed (under `Spikes/output-window/`)

| File | What |
|---|---|
| `Sources/OutputWindowKit/CaptureRules.swift` (new) | Outputs, permission gate and `CapturePermit`, frame type, mach-tick conversion, statistics, `pictureVisible`, pass rules of rows 13 to 15, frame file names |
| `Sources/OutputWindowKit/CaptureRun.swift` (new) | `CaptureStream` protocol and the `capture` measurement |
| `Sources/output-spike/CaptureStream.swift` (new) | Permission calls, picture view, ScreenCaptureKit stream, display link, PNG writing |
| `Sources/output-spike/OutputPanel.swift` | Optional picture view, with the border and exit strip in a view above it; clicks on either reach the curtain |
| `Sources/output-spike/WindowCommands.swift` | `capture` cases; the permission gate before the session |
| `Sources/output-spike/main.swift` | `capture` case, header comment |
| `Sources/OutputWindowKit/Arguments.swift` | `capture` and the `--ask` flag, help text, exit code 3 |
| `Sources/OutputWindowKit/OutputSession.swift` | `Size.corner` and `frame(on:)` only |
| `Tests/.../CaptureTests.swift` (new), `RecordAndArgumentTests.swift` | See below |

`Exits.swift`, `SystemExits.swift`, `Placement.swift`, `Measurements.swift` and the session's initialiser, `prepareWindow`, `orderIn`, `close`, `displaysChanged` are unchanged. `git diff --stat` on the test files shows only `RecordAndArgumentTests.swift` (18 lines added, none removed).

## Checks

| Check | Result |
|---|---|
| `swift build` after deleting `.build` | exit 0, 0 warnings |
| `swift test`, twice | exit 0 both, 101 tests (73 before), 0 warnings |
| `--help` (shows `capture`) / `displays` | exit 0 / 0. `displays` lists one display (built-in) right now |
| `table` | exit 0, 49 lines `not run`, equal to `FINDINGS.md` |
| `self-check` | exit 0, `on-screen windows of this process: 0`, `crashes and Control-\ end the process at once true` |
| `scripts/test.sh` | exit 0, `All 6 packages passed` |
| grep for home paths and UUIDs | only the made-up test UUID |
| `git status`; `pgrep` for both engines; `runs/` | only the files above and this report; nothing running; no `runs/` |

New tests: 28 functions, 55 cases, in `CaptureTests.swift`; plus 3 accepted and 7 refused argument cases.

| Area | Tests (cases) |
|---|---|
| Statistics | 0, 1, 100 timings (1 each); frame without timing (1); idle frames ignored (1); gaps (4); mach ticks (1) |
| Permission | missing: exit 3, stream never reached (1); granted: nothing asked (1); `--ask`, row 16 in its own run (3) |
| Window | corner inside target (3); cover fills (1); Terminal on target refused for both outputs (2); `pictureVisible` (8) |
| Pass rules | row 13 gap (2), no frame (1); row 14 limit (2), not measured (6); row 15 (1); frame file names (1) |
| The run | whole run, both outputs (2); show above our level (1); one hidden sample (1); window elsewhere (1); running show refused (1); exit before the window (1); cut short in the 20 s (5); stream does not start (1) |

### Mutations (each fails a test; each restored, checksum equal)

| Mutation | Failing tests |
|---|---|
| (i) idle frames counted in the latency statistics | `idleFramesAreIgnored` |
| (ii) capture goes on without permission | `withoutPermissionTheStreamIsNeverReached`, `askingWritesRow16InARunOfItsOwn` |
| (iii) latency measured although the picture was hidden | `aShowAboveOurLevelLeavesTheLatencyUnmeasured`, `oneHiddenSampleLeavesTheLatencyUnmeasured`, `row14IsNotMeasured` |
| (iv) an already running show accepted | `aShowThatIsAlreadyRunningIsNotCaptured` |

### Probe in the scratch folder, outside the repository

A copy of the kit, `OutputPanel.swift`, `Displays.swift`, `SystemExits.swift` and `CaptureStream.swift`, with a throwaway `main`. No window ordered in, no ScreenCaptureKit object, no permission call.
- A made-up red/blue BGRA buffer written through the real `write` reads back red left, blue right.
- `.displayImmediately`, set as the code sets it, reads back true through the C call.
- Capture panel never ordered in, at 480×270 and 960×540: both subviews fill it, a click hits the curtain view, layers are ordered background, picture, strip.
- `machSeconds(mach_absolute_time())` and `CACurrentMediaTime()` differ by about 2 µs; a screen display link's `targetTimestamp` is 5 to 8 ms ahead of `CACurrentMediaTime()`. So they share a clock base. `displayTime` of a real frame was not seen.
- The window list at that moment had no window above level 101, so no pointer window.

The probe found nothing wrong. Reading the code found one bug, fixed: on a display where the corner is exactly 480×270 the picture and strip views would have stayed at zero size.

## Read-through

### ScreenCaptureKit and permission calls (all in `Sources/output-spike/CaptureStream.swift`)

| Line | Call | What has happened before |
|---|---|---|
| 12 | `CGPreflightScreenCaptureAccess` | Arguments parsed, display known. Never prompts |
| 14 | `CGRequestScreenCaptureAccess` | The same, and `--ask` was given. The only call here that is meant to prompt. No session or window yet |
| 66 | `SCShareableContent.excludingDesktopWindows` | See below |
| 71 | `SCContentFilter(desktopIndependentWindow:)` | the same |
| 77 | `SCStreamConfiguration` | the same |
| 88, 89 | `SCStream`, `addStreamOutput` | the same |
| 96 | `startCapture` | the same |
| 116 | `stopCapture` | a stream exists |
| 185, 190 | delegate and frame callbacks | called by a started stream |

Before line 66, in this order:
1. Preflight true. `withCapturePermission` (`CaptureRules.swift:31`) returns 3 otherwise; only it can make a `CapturePermit` (`fileprivate` initialiser, line 56), and `start` needs one.
2. The session exists (`WindowCommands.swift`, gate at line 54, then the session): refusals, row 0 gate, signals, timer and hot key armed.
3. A show that was not in the baseline was found, and stayed for the 10 s (`CaptureRun.swift`).
4. `prepareWindow` (line 78): refusals again, window made but not on screen, time limit running. So the limit also covers a `start` that hangs.

`start` is called only at `CaptureRun.swift:79`. The window is shown only by `session.orderIn()` (line 81).

`ScreenStream` and `PictureView` are made inside the gate's body (`WindowCommands.swift:61-63`); their initialisers make no ScreenCaptureKit object.

### Frames written to disk

One place: `CaptureStream.write` (lines 128 to 141, `CGImageDestination`), called twice by `save` (lines 123, 124). `save` is called only at `CaptureRun.swift:105`, after the whole 20 s, with `frameFiles(in: runs, run: id)`: `runs/<time>-<pid>-capture-first.png` and `-last.png`. An interrupted run saves nothing. `runs/` is ignored by git.

Frames are otherwise held in memory only (one copy of the first, a reference to the latest) and go to our display layer. The run logs hold numbers, not pictures.

## Choices where the spec was silent

- Frames count from 1 s after the picture appears, so stream and window start-up do not fail row 13, and the first saved frame is taken with our window over the show.
- The longest gap includes the time before the first and after the last frame of the 20 s.
- Row 14's tool result is `median ≤ 50 ms`. A median outside 0 to 5 s is "not measured: the frame times do not fit one clock".
- "The show disappeared" means the captured window itself is gone or no longer covers the target.
- `--ask` writes row 16 also when permission was there already, with the note "allowed before the request".
- `stopCapture` is not awaited, so it cannot hang the run.
- The window is ordered out before saving, and saving is done before `finish`, because the process has one second after that.
- The "Start the show" sentence is repeated in `CaptureRun.swift`: `startRequest` is private in `Measurements.swift`, which is not mine.
- The printed `note` commands include row 14 (existing behaviour); an answer there has no effect.

## Spec points to decide

1. **Row 16 and the Terminal restart.** As specified, row 16 is true only if preflight is true right after the request. The request probably returns while the prompt is still up, and preflight may stay false until Terminal restarts (not verified). Then the first `--ask` run records `doesn't` and exits 3, and run sheet step 11 ("run it again without `--ask`") never corrects it. Suggestion: after the restart, run once more **with** `--ask`; that records `passed`, with "1 earlier run failed". Implemented as written.
2. **Row 15 is close to true by construction.** The stream is configured with the window's native size, so its buffers have that size. A passing row 15 says little by itself; the owner's look at the saved frame is what counts. Implemented as written.
3. **`--ask` can prompt before the refusals**: the spec puts permission before any session, so a run that is then refused (Terminal on the target, row 0 missing) has already asked.

## Not verified (everything live)

- **Whether the code as written triggers exactly one permission prompt.** `--ask` makes one request call; whether `SCShareableContent` or the stream then raise a second alert on macOS 26 is unknown.
- That the stream starts, delivers frames, and that `status` and `displayTime` cast as written.
- That the display layer shows them, and the view's display link ticks, in a panel that is never key.
- That `contentRect × pointPixelScale` is the show window's native size, and that saved real frames have right colours.
- That holding the latest buffer does not stall a stream of queue depth 4, or let its content be reused before saving.
- That the mouse pointer or a system overlay over the picture is not listed as a window above it. If it is, row 14 is "not measured": keep the pointer off the picture.
- A `--seconds` below about 22 cuts every capture short; the default is 60.
