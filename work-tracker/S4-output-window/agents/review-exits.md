# S4 review: can the tool trap the owner?

Reviewed: `Spikes/output-window` at `f757257` (2026-12-22), exits and window paths only. No window was shown, no engine started, no Apple Event sent. The working tree changed during the review (another agent), so all checks ran on copies compared with HEAD.

## Verdict: Not ready. One small fix first, then ready for the live `safety` runs

The ordering is sound: every path to the window goes through one call, after the refusals, the exits and the time limit. The hole is outside that logic. **If the debug build crashes or the owner presses Control-\ in Terminal, Swift's crash reporter freezes the process for 30 s, and with it every exit and the time limit.** The window is then neither closed nor closable from the window or the hot key.

## Findings

### 1. Blocking: a crash or Control-\ switches off every exit at once, for 30 s or without end

`Sources/output-spike/SystemExits.swift:47` and `:49`:

```swift
for number in [SIGTSTP, SIGTTIN, SIGTTOU] { signal(number, SIG_IGN) }
for number in [SIGINT, SIGTERM, SIGHUP] {
```

SIGQUIT (Control-\) and the crash signals are not handled. The design assumes that a crash ends the process and so removes the window. The coder's report says so for the display callback: "if not, the process stops, which removes the window". For the debug build in a terminal this is wrong. The Swift runtime stops all threads, prints a backtrace and asks `Press space to interact, D to debug, or any other key to quit (30s)`.

**Scenario.** A full-display window is up. The owner presses Control-\ instead of Control-C, or a runtime check fails (for example `MainActor.assumeIsolated` in the display callback, `Displays.swift:54`, just after a cable was pulled). The hot key, double-click, Control-C, time limit and watchdog are all dead. If he presses space in Terminal, there is no time limit at all until he quits the crash prompt or kills the process. The promise on the run sheet, "closes by itself after at most 5 minutes", then does not hold.

**Evidence, verified** on macOS 26.7 in a pseudo-terminal, with no `SWIFT_BACKTRACE` set. The probe used the real `SystemExits.swift`, the real kit and `NSApplication.run()`, with a "window" that only prints and a limit of 5 s:

| Case | Result |
|---|---|
| Control-\ | frozen 30 s; the 5 s limit fired only at 31.6 s |
| Failed `MainActor.assumeIsolated` on a background thread | process ended after 30.1 s; no exit fired |
| Same, Control-C pressed 10 s into the freeze | no effect, ended after 29.8 s |
| Same, space pressed 10 s into the freeze | still alive after 80 s, killed by the test |
| Same, release build | ended at once |
| The real `output-spike self-check` (debug, no window), Control-\ | ended after 30.2 s, same prompt |

`FINDINGS.md` tells the owner to run the debug build. Reasoned, not run: that the window stays visible while its process is frozen (the process is alive, so macOS has no reason to remove it).

**Smallest fix.** In `watchSignals`, give these signals their default action again, so that the process dies at once:

```swift
for number in [SIGQUIT, SIGABRT, SIGTRAP, SIGILL, SIGSEGV, SIGBUS, SIGFPE] { signal(number, SIG_DFL) }
```

Verified in the same probe: Control-\ and the failed check then ended the process in 0.1 s or less, with no prompt. Before the live stage, repeat the Control-\ test on the real tool.

### 2. Should fix: when a display returns, the window is shown without checking where Terminal is

`Sources/OutputWindowKit/OutputSession.swift:244`:

```swift
if case .show(let display) = next {
    window.setFrame(frame(on: display))
    if wanted { orderIn() }
}
```

This is the only path to the window that skips `safetyCheck`. `placement` looks at displays only, not at Terminal.

**Scenario.** `pin --step lid`: the owner closes the lid, and macOS moves Terminal to the output display, as the comment in `Placement.swift:11` expects. He opens the lid. If macOS leaves Terminal there, the full-display window comes back on top of it. He is not trapped: hot key, double-click and time limit still work, and so does Control-C if Terminal has the focus. But it is exactly what the refusals exist to prevent.

**Evidence.** Verified with the project's fakes: target alone, Terminal moved to it, second display back. Result: window on screen, while `safetyCheck` for the same state refuses. Not verified: whether macOS moves Terminal back by itself when the lid opens.

**Smallest fix.** Before showing again after a `hide`, run `safetyCheck`; if it refuses, stay hidden and log the reason.

### 3. Minor: no test fails if the time limit can be extended

The code is correct today: `Exits.swift:115` is `if state.started == nil { state.started = now }`. The tests do not hold it in place.

**Verified by mutation.** I removed the `nil` check and called `startLimit()` in every `orderIn()`, so each new showing restarts the limit. All 65 tests still passed. With `reveal --method order`, that mistake would remove the limit for as long as cycles run. These changes also survived, one at a time:
- `startLimit()` moved to after `orderFront`
- a second window allowed (`window == nil` dropped in `prepareWindow`)
- `orderIn()` ignoring a hidden placement (`case .show = current` dropped)

**Smallest fix.** One test that hides and shows the window repeatedly and expects it to close at the original limit; one that calls `prepareWindow` twice; one that calls `orderIn()` while the target is missing.

## Answers to the six questions

1. **Paths to the window.** Verified by reading and grep: the only ordering call is `OutputPanel.swift:93`, reached only from `OutputSession.swift:176`. Refusals, signals, timer and hot key come before it in the initialiser; the second refusal check and `startLimit()` in `prepareWindow`. An error thrown after showing goes through `measure`, which closes. After an exit, `orderIn` refuses, and the process is forced out within about a second. Exception: finding 2 for refusals on a return.
2. **Exits.**
   - Hot key: a hot-key event posted into the probe's own queue closed the "window" within 2 ms, so handler, target and loop fit together (verified). A real key press is live only. Success of `RegisterEventHotKey` does not prove delivery: the header says several apps can register the same key.
   - With a blocked main thread, hot key and double-click do nothing until the time limit; the probe ended at limit + 2 s (verified). Control-C does work then.
   - Double-click: the panel accepts mouse events (`self-check`), and the view accepts the first click. Arrival is live only.
   - Time limit: 5 to 300 s, no other value possible; the further of two clocks; sleep counts (verified by tests). It starts when the window is made. Longest life about 302 s, except in finding 1.
   - Signals: `SIG_IGN` is set, as the `dispatch_source_create` man page requires. Control-C and a closed terminal closed it at once; Control-Z was ignored and the limit still fired (verified in a pseudo-terminal). Control-\ is finding 1.
   - Watchdog: its own queue, armed before the window, never cancelled. It fired with the main thread blocked (verified).
3. **Left behind after death.** Nothing found: no presentation options, cursor, display capture, power or settings calls (verified by grep). Activation policy, hot key and activity belong to the process (reasoned). Nothing depends on cleanup that a forced exit skips.
4. **Refusals.** Only display, mirrored display, Terminal on the target or not on screen: all refused, twice.
   - If another app is in front when the tool starts (`sleep 3; output-spike …`, then a click on Finder), that app's windows are checked instead of Terminal's: accepted with Terminal on the target (verified). So start it with Return in Terminal, without a delay. The same applies over SSH.
   - A mirror set formed later, or a removed display, hides the window on the callback or within one 50 ms sample. Whether it flashes on the laptop first is live only.
5. **Level and focus.**
   - The highest level is 2147483629, one below the cursor (verified by `self-check`).
   - The panel can be neither key nor main, and nothing activates the app, so typing should stay with the app in front (reasoned; live).
   - Only Control-Option-Command-Q is taken, until the process ends.
   - The output is the **main** display on this Mac, so Force Quit and system dialogs may open underneath (reasoned). Do not count on Force Quit; use Terminal.
   - Lock screen: not verified. The time limit runs on either way.
6. **Tests.** They catch a missing limit, a dead double-click, a slow watchdog, one clock only, no closing and no hiding (verified by mutation). Gaps are in finding 3. `SystemExits.swift` has no automated test, which is why finding 1 was missed.

## What only the live `safety` runs can prove, least risky first

Fix finding 1 first. Keep a second Terminal window on the laptop with `pkill -9 output-spike` typed in. The run sheet starts with `key`; I suggest this order, because the first runs end without the owner doing anything:

1. `time --seconds 5`: a real window appears, and closes by itself.
2. `stuck --seconds 5`: macOS removes the window after `_exit`. If the watchdog failed, it would close after about 15 s.
3. `control-c --seconds 15`.
4. `key --seconds 15`, with Finder clicked to the front after the window appears.
5. `mouse --seconds 15`, also with Finder in front.
6. `hangup --seconds 15`: closing the Terminal window really ends it.
7. `key` and `mouse` with `--policy regular`.
8. Then the first full-display window: `pin --step still --seconds 10`. Check that Terminal stays usable and typing is not taken.
9. Last: `replug`, then `sleep`, `lid`, `mirror`. Watch whether the window ever touches the laptop display.

## Checked and not checked

- Run: `swift build`; `swift test` (65 passed); `--help`, `displays`, `self-check`, `table` (all exit 0); 20 mutations, one of them combined; 2 scenario tests; the windowless probe (9 kinds of ending); SDK headers for hot keys, display callbacks and activation policy.
- Not checked: anything with a real window, real key presses or clicks, real display changes, macOS 14 and 15, measurement results.
