# S4 U2 report: window, exits, pin, curtain

Status: static stage done (2026-12-22), branch `spike/s4-window-exits`. Not committed. No window shown, no engine launched, no Apple Event, no permission prompt. `safety`, `pin`, `ladder`, `cover` and `reveal` have never been run.

## What changed (under `Spikes/output-window/`)

| File | What |
|---|---|
| `Sources/OutputWindowKit/Exits.swift` | `TimeLimit` (5 to 300, no "off" value), `CloseCause`, protocols for clock and exits, `ExitGuard` (requests, time limit, watchdog) |
| `Sources/OutputWindowKit/OutputSession.swift` | The only owner of the window: refusals, row 0 gate, arming, showing, closing, placement, sampling |
| `Sources/OutputWindowKit/Run.swift` | One run: a start record per row, one result record per row |
| `Sources/OutputWindowKit/Measurements.swift` | `safety`, `pin`, `climb` (ladder), `cover`, `reveal`, `measure` |
| `Sources/OutputWindowKit/` `Arguments`, `Geometry`, `Record`, `ResultsTable`, `Stacking`, `Verdict` | New commands and options, AppKit coordinates, `fired`, `limitedLevel`, `exitResult`, `hasResult` |
| `Sources/output-spike/OutputPanel.swift` | Panel, view, levels, `self-check` |
| `Sources/output-spike/SystemExits.swift` | Real hot key, signals, timer, clock, `_exit` |
| `Sources/output-spike/Displays.swift` | Display list (moved from `main.swift`), window list, display signals |
| `Sources/output-spike/WindowCommands.swift` | Starts the commands that show a window |
| `Sources/output-spike/main.swift` | `self-check`; `note 0` adds the tool result; warning when the judged run has no result |
| `Tests/OutputWindowKitTests/` | New `Fakes`, `SessionTests`, `MeasurementTests`; arguments extended; `LogicTests` uses the two displays from `Fakes` |

## Checks

| Check | Result |
|---|---|
| `swift build` after deleting `.build` | exit 0, `Build complete!`, 0 warnings |
| `swift test`, twice | exit 0 both, `Test run with 65 tests in 0 suites passed` |
| `--help` / `displays` / `table` / `self-check` | exit 0 / 0 / 0 / 0; table 49 lines `not run`, equal to `FINDINGS.md`; `on-screen windows of this process: 0` |
| `note` on a hand-written, made-up run log | row 0: `tool: passed, closed by key`, exit 0; run without a result: warning, exit 0; no run: exit 1. `runs/` removed |
| `scripts/test.sh` | exit 0, `All 6 packages passed` |
| grep for home paths and UUIDs | only the made-up UUID in the tests |
| `git status`; `pgrep` for both engines | only the files above and this report; nothing running |

New tests and cases (tests without a number have one case):
- Exits: time limit range 8, time limit closes 3, time of day and sleep, each exit closes once 5, exit before the window is made, arming order, no hot key, blocked main thread after a request 5, blocked after the time limit, hanging log, hang after closing, proof of an exit from the log.
- Refusals and gate: refused command touches nothing 5 (each for `safety` and measuring), checked again when the window is made 5, every exit needed 8, what counts as proven, `safety` needs no proof.
- Displays: removed and returned 4, no re-show after hiding, sampling does not re-front, coordinates.
- Measurements: ladder 9 tests (one with 2 cases), pin 17, return timed, cover 3, reveal 3.
- Arguments: parsed 17, refused 34, display names; answer to a run without a result.

### Mutations (each restored, checksum equal)

| Mutation | Result |
|---|---|
| (i) range starts at 0; range ends at 3600 | exit 1 each, `aTimeLimitOutsideTheRangeDoesNotExist` |
| (i) the time limit never fires | exit 1, 7 tests |
| (ii) hot key failure ignored | exit 1, `withoutTheHotKeyNothingIsShown` |
| (iii) timer not started; `_exit` not called | exit 1 each, 11 and 5 tests |
| (iv) first safety check skipped; second skipped; mirrored refusal dropped | exit 1 each, `aRefusedCommandTouchesNothing` and others |
| Row 0 gate skipped | exit 1, `measuringNeedsEveryExitProven` |

### Probe outside the repository, without a window

A scratch program ran the kit and the real `SystemExits.swift` with a "window" that only prints.
- SIGINT, SIGHUP and SIGTERM closed it at once. The time limit of 5 s closed it at 5.1 s. A blocked main thread ended by `_exit` after 7 s, and about 1 s after SIGINT. SIGTSTP (Control-Z) did not stop the process.
- **It found a bug the unit tests cannot see:** the signal handler counted as main-actor code but runs on a background queue ("data race detected"). Fixed with `@Sendable` in `SystemExits.swift`; the warning is gone.
- The hot key registered without a prompt. That a key press arrives was not tested.

## Every place that can put a window on screen

AppKit is asked in one place only: `OutputPanel.swift:93`, `panel.orderFrontRegardless()`. It needs a `ShowPermit`, whose initialiser is `fileprivate` in `OutputSession.swift`, so only `OutputSession.swift:176` in `orderIn()` can call it. No other ordering call exists in `Sources/` (grep for `orderFront`, `makeKey`, `orderBack`, `order(`, `setIsVisible`, `addChildWindow`, `NSAlert`).

What has run before line 176, in this order:

| Step | Where |
|---|---|
| Refusals: unknown, only display, mirrored, Terminal on the target or not found | `OutputSession.swift:116` (first thing in the initialiser) |
| Row 0 gate, for everything except `safety` | `OutputSession.swift:118` |
| Signals, then the timer (time limit and watchdog), then the hot key; throws if the key fails | `OutputSession.swift:134` → `Exits.swift:105`, `108`, `109` |
| Refusals again, with the same Terminal pid | `OutputSession.swift:157` |
| Window made, with the double-click exit | `OutputSession.swift:159` |
| Time limit started, before `window` is set | `OutputSession.swift:164` |
| `orderIn` returns unless there is a window, no exit was used, and the target is usable | `OutputSession.swift:172` ff. |

A session exists only if its initialiser succeeded, so all callers have the same history:

| Caller of `orderIn()` | Command |
|---|---|
| `Measurements.swift:101` | `safety` |
| `Measurements.swift:122` | `pin` |
| `Measurements.swift:290` | `ladder` |
| `Measurements.swift:347` | `cover` |
| `Measurements.swift:437`, `441` | `reveal` (`alpha` and `fade`; `order`) |
| `OutputSession.swift:246` | the target display came back or changed |

`self-check` makes a `PanelWindow` without a session and cannot get a permit.

## Choices where the spec was silent

- The time limit counts from the making of the window, not from the start of the command: `ladder` may wait 60 s for the show first, with every other exit armed and no window.
- The limit uses the time of day **or** a clock that cannot be set, whichever is further. Setting the time back cannot extend it.
- The watchdog stays armed after the window has closed, so any process ends at most about a second after its exit. For the time limit it counts two seconds from the moment the limit is noticed; after sleep that is on waking.
- SIGTERM closes the window but proves no exit.
- Control-Z and background stops are ignored: they would freeze the process with its window up and every exit dead.
- `safety` and `pin` use the screen saver level. The spec gives them none.
- `pin`: samples do not count for 1 s after the window was hidden, shown again or moved. Rows 1 to 5 are "not measured" if the display goes away. Row 7 needs the change to have happened.
- Placement is also checked at every sample and acts only on a change. The log names the source (`callback`, `notification`, `wake`, `sampling`), so M2 can see whether the two signals are enough.
- `cover` asks for the end after 5 s of show and stops 2 s after the show has gone. An engine seen above is a `false` even if the run was cut short.
- `reveal` samples every 5 ms while timing a change, holds each state for 1 s, and fades over 0.3 s.
- Exit code 1 also means "not measured".
- Every run writes a `started` record per row, so a run ended by `_exit` can still be found.

## Spec points to decide

1. **`capture --output window` and [C6] conflict.** The 960×540 window goes on "the other display", which is where Terminal has to be. `safetyCheck` refuses any overlap of Terminal with the target, or any window at all on Terminal's display if that is passed as the target. As written, U3 cannot show it. Not solved here.
2. `ladder` compares with a baseline, so a show that is already running is never found. It says so when it starts; step 8 of the run sheet should say "end the show first".
3. `reveal` starts with the show running, so it has no baseline. A maximised editor on the target could count as the show. The run sheet keeps the editor on the laptop.

## Not verified

Everything live: that the hot key and double-click arrive while another app is in front; that macOS removes the window after `_exit`; how closing Terminal really ends the process; stacking, Spaces, levels, focus, and both activation policies; that the display callback comes on the main thread (if not, the process crashes; **corrected in the fix round:** in the debug build that froze it for 30 s or longer with its window up, and only since that fix does a crash end it at once); display changes, sleep and lid; whether the first sample, 50 ms after ordering in, is already right; whether fades show in the window list's alpha.

## Notes for U3

- Use `OutputSession` and `measure`; the calls you need are public (`prepareWindow`, `orderIn`, `pause`, `stackingNow`, `finish`, `waitForShow`, `Run.finish`, `Outcome`). Check the capture permission before making a session.
- `OutputSession.Size.centered` gives the small window. Put the display layer in the panel through `makeWindow`, and keep the strip and the double-click visible above it.
- `runWindowCommand` in `WindowCommands.swift` has the switch for rows and conditions; `capture` needs a case there as well as in `main.swift`, although the spec gives U3 only the latter.
- Closures given to dispatch queues or ScreenCaptureKit from main-actor code need `@Sendable`, see the bug above.

## Notes for the reviewer of the exit code

- Read `Exits.swift`, `OutputSession.swift` (initialiser, `prepareWindow`, `orderIn`, `close`, `displaysChanged`) and `SystemExits.swift`.
- `ExitGuard` and the fakes are `@unchecked Sendable`. The lock is never held while calling out.
- The forced exit logs on another thread for at most 0.25 s, because the main thread may be stuck inside the log.
- `safety --exit stuck` blocks for the limit plus 10 s, not for ever, so a broken watchdog would still end in a normal close.
- SIGSTOP and SIGKILL cannot be handled. A stopped process would keep its window until it is continued or killed.

## Round 2 (2026-12-22): spec change C9

Status: done, not committed. The hard rules held: no window shown, nothing launched, no prompt. This round replaces two statements above: "reveal starts with the show running" (spec point 3) and the `reveal` line numbers.

- `Measurements.swift`: `reveal` takes a baseline first, asks the owner to start the show, waits up to 60 s, and uses the same baseline for every later check. A show that was already running is never accepted. Without a show the run is "not measured" and no window is made.
- C8: the behaviour of `ladder` and `cover` already matched. Only `cover`'s prompt lacked the spec's sentence "If it is running already, end it and start it again"; all three commands now share that text.
- `Arguments.swift`: help text of `reveal`.
- `MeasurementTests.swift`: `revealing` (3 cases) starts the show after the command; new `revealAcceptsOnlyAShowStartedAfterwards` (3 cases) covers a maximised editor without a show, the editor plus a new show, and a show that ends while the editor still covers the target.
- `Exits.swift`, `SystemExits.swift`, `Placement.swift` and `OutputSession.swift` are untouched. `spec.md` shows as modified; that change is not mine.
- The callers of `orderIn()` in `Measurements.swift` are now at lines 101, 122, 295, 352, 442, 446 (`safety`, `pin`, `ladder`, `cover`, `reveal` twice). What runs before them is unchanged.

| Check | Result |
|---|---|
| `swift build` after deleting `.build` | exit 0, 0 warnings |
| `swift test`, twice | exit 0 both, 66 tests |
| Mutation: `reveal` without a baseline, so a running show is accepted | exit 1, the new test fails for all 3 methods; restored byte-identical |
| Mutation: only the later checks without the baseline | exit 1, the same test; restored byte-identical |
| `--help` / `table` / `self-check` | exit 0 each; 49 lines `not run`, equal to `FINDINGS.md`; `on-screen windows of this process: 0` |
| `scripts/test.sh` | exit 0, `All 6 packages passed` |
| grep for home paths and UUIDs | only the made-up test UUID |

Not verified: the live behaviour, as before. If the editor already covers the target and the engine reuses that window for the show, no show is found; the spec accepts this.

## Fix round (exit review), 2026-12-22

Status: all three findings of `review-exits.md` fixed, not committed. The hard rules held: no window shown, nothing launched, no prompt.

**Retraction.** This report said that a crash "stops the process, which removes the window". That was wrong for the debug build in a terminal: Swift's crash reporter stopped all threads and waited 30 s for a key, or without end after space, so every exit and the time limit were dead. The sentence is corrected in place above.

### 1. Crashes and Control-\ (blocking)

- `Exits.swift`: `SignalRules` lists what happens to each signal. `SystemExits.watchSignals` first sets SIGQUIT, SIGABRT, SIGTRAP, SIGILL, SIGSEGV, SIGBUS and SIGFPE to `SIG_DFL`. It runs in the session's initialiser, before a window can be made.
- `self-check` has a new line, `crashes and Control-\ end the process at once`. It takes the signals over itself, runs the real `watchSignals`, and reads the result back with `sigaction`, so it also works outside a terminal. It exits 1 if one is not at its default.

**Can the crash reporter come back?** Looked up in the Swift sources (`stdlib/public/runtime/Backtrace.cpp` and `CrashHandlerMacOS.cpp`, `main`; the signal part is the same in `release/6.2`) and `docs/Backtracing.rst`:
- The handlers are installed once, from a static initialiser when the runtime is loaded, so before `main`. I found no later call in these two files.
- They cover exactly the seven signals above. Dispositions belong to the process, so they hold for every thread.
- The runtime takes over a signal only if it is at its default at that moment.
- `SWIFT_BACKTRACE=enable=no` would also turn it off, but it is read at launch, so the owner would have to set it each time. Not used.
- The installed runtime is Apple's build; that it matches these sources is supported by the probe, not proven.

**Probe** (scratch folder, no window): debug build of the kit and the real `SystemExits.swift`, with `NSApplication.run()`, accessory policy, a limit of 5 s and a "window" that only prints. A Python script started it with `pty.fork()`, so stdin, stdout and stderr were a pseudo-terminal, without `SWIFT_BACKTRACE`. The trigger came 1 s after the "window" was shown. Control-\ was sent as the key's byte, 0x1C.

| Case | With the fix | Before the fix |
|---|---|---|
| (a) Control-\ | SIGQUIT at once, no prompt | prompt, ended after 31 s |
| (b) failed `precondition`, main thread | SIGTRAP at once, no prompt | not run |
| (c) failed `precondition`, background thread | SIGTRAP at once, no prompt | prompt, ended after 33 s |
| (d) failed `MainActor.assumeIsolated`, background thread | SIGTRAP at once, no prompt | not run (reviewer: 30 s) |

"At once" is within the measuring error, about 0.05 s. Not reproduced: Terminal.app itself, pressing space at the prompt, and a real window being removed. The reviewer's advice to repeat Control-\ on the real tool with a window still stands.

The probes left 5 crash logs in the system's diagnostic reports folder. Nothing was deleted there.

### 2. A display that returns with Terminal on it

`OutputSession.displaysChanged` runs `safetyCheck` before it shows the window on a returned or changed display. If it refuses, the window is hidden, the reason goes into the run and the console, and every sample asks again. So the window comes back by itself once Terminal has moved away. A repeated signal with an unchanged, visible window is not checked again.

Consequence: `pin` counts that time as hidden, and `ladder`, `cover` and `reveal` end as "the display went away".

### 3. Tests that hold the limit and the order in place

`showingAgainDoesNotRestartTheLimit`, `revealCyclesDoNotExtendTheLimit` (3 cases), `theLimitRunsBeforeTheWindowIsFirstShown`, `thereIsOnlyOneWindow`, `aHiddenPlacementKeepsTheWindowOffTheScreen`. Also new: `everySignalHasARule` (finding 1) and `aReturnedDisplayWithTerminalOnItStaysFree` (finding 2, 4 cases).

### Checks

| Check | Result |
|---|---|
| `swift build` after deleting `.build` | exit 0, 0 warnings |
| `swift test`, twice | exit 0 both, 73 tests |
| `--help` / `table` / `self-check` | exit 0 each, `self-check` also in a pseudo-terminal; 49 lines `not run`, equal to `FINDINGS.md`; `on-screen windows of this process: 0` |
| `scripts/test.sh` | exit 0, `All 6 packages passed` |
| grep for home paths and UUIDs | only the made-up test UUID |

| Fix reverted (each restored byte-identical) | Fails |
|---|---|
| SIGQUIT dropped from the list | `everySignalHasARule` |
| `SIG_DFL` no longer applied | `self-check` exits 1. **`swift test` still passes**, because `SystemExits.swift` is not in the test target |
| No check when a display returns | `aReturnedDisplayWithTerminalOnItStaysFree` |
| Every showing restarts the limit | `showingAgainDoesNotRestartTheLimit`, `revealCyclesDoNotExtendTheLimit` |
| Limit starts only after the first showing | `theLimitRunsBeforeTheWindowIsFirstShown` |
| Second window allowed | `thereIsOnlyOneWindow` |
| `orderIn` ignores a hidden placement | `aHiddenPlacementKeepsTheWindowOffTheScreen` |

Line numbers in the read-through: `OutputSession.swift` is unchanged up to line 176. The check on return is at 242 and the re-show at 255 (was 246). In `Exits.swift`, signals, timer and hot key are now at 117, 120 and 121.
