# U2 report: registry, exits, capture (final)

2026-12-22, branch `spike/s1-capture`. Nothing committed. **No device was opened, seized or tapped, no permission was requested, nothing ran under `sudo`.** Everything on a real clicker is untested.

## Needs an answer before the live stage

1. **The real signal and timer code has never run in a session.** Tests use fakes; `self-check` only reads the signal settings back. My brief forbade any other program. While re-reading I found a closure that would have trapped on the capture queue at the first typed line; no test could have shown it (fixed). Recommendation: allow a small harness with the real `SystemExits` and fake devices before step 4 of the run sheet, or have the reviewer read `SystemExits.swift` and `Commands.swift` for this.
2. **The registry does not list single keys.** The spec says the full `Elements` tree can be read. On macOS 26.7 `Elements` is a flat list of collections and reports, without key usages (seen on every device here). Effects: `InterfaceShape` is coarser, so two interfaces that differ only in their keys give `interfaceUnclear` (a refusal, never a wrong seize); `list --elements` cannot show how array fields behave. A finer shape would need the report descriptor.
3. **Two time limits.** Keyboard proof and first press have their own 60 s (only shared opens); then `--seconds` starts, before the clicker is opened for the run. One limit for both would make the run sheet's `--seconds 5` impossible. A run can therefore last 6 minutes, not the 5 the run sheet promises. Confirm, and correct the run sheet.
4. **U3 cannot stay out of U2's files.** The tap needs its own thread in `Watched` (`Exits.swift`), its release in `CaptureSession.release()`, and its counts in `writeResults()`. I built no hooks in advance.

## What changed (under `Spikes/clicker-capture/`)

| File | Holds |
|---|---|
| `Sources/ClickerKit/Exits.swift` (new) | `TimeLimit`, `EndCause`, `SignalRules`, `ExitGuard`: exists only armed |
| `Sources/ClickerKit/Preflight.swift` (new) | Root, lock, mapping, permission, in this order; makes the `Clearance` a session needs |
| `Sources/ClickerKit/CaptureSession.swift` (new) | The whole run; `SeizePermit`, `openOptions` |
| `Sources/ClickerKit/Outside.swift` (new) | Clients and `heldByOther`, mapping output, `note 0` check, `guardHoles` |
| `Sources/clicker-spike/Registry.swift` (new) | Registry reading, process start, `hidutil --get` |
| `Sources/clicker-spike/SystemExits.swift` (new) | Real clocks, signals, timers |
| `Sources/clicker-spike/HIDCapture.swift` (new) | The only file that opens a device |
| `Sources/clicker-spike/Commands.swift` (new) | The commands |
| `Sources/clicker-spike/main.swift` | Crash signals first; commands wired; `note 0` check. `tap`: "not built yet" |
| `Sources/ClickerKit/Record.swift` (U1's) | Two number keys; `readSafely`, used for logs and profile (no symlink, regular file, size limit). An unsafe or oversized log is an error, because it could hold the failed run that locks |
| `FINDINGS.md` (U1's) | One sentence on what is built |
| `Tests/ClickerKitTests/{World,ExitTests,SessionTests}.swift` (new) | Fakes and 66 tests |

`Outside.swift`, `Preflight.swift` and `World.swift` are not in the spec's file list.

## Every open call

`IOHIDManagerOpen`: none. `IOHIDDeviceOpen`: **one**, `HIDCapture.swift:46`; the seize constant once, line 45. The only caller is `CaptureSession.open` (`CaptureSession.swift:287`), which refuses once an end is requested. The options come from `openOptions`: 0 for a shared request, the seize option only for a request that carries a `SeizePermit`.

| Kind | Reached from (`CaptureSession.swift`) |
|---|---|
| Shared | 317 keyboards for the proof; 375 clicker candidates for the press; 419 `learn`; 502 `exits`, `listen`; 524 `listen` after a return |
| **Exclusive, first** | 543, with permits from 535, which calls `mayCapture` on a registry reading made just before |
| **Exclusive, again** | 599, with permits from 597, which takes them from the `ReacquireStep` whose guard has just passed on a fresh reading |

- `SeizePermit` has a private initialiser and names one interface.
- A session needs a `Clearance` (lock and permission passed) and arms the exits in its `init`, before `start` opens anything.
- `started` is written between guard and open; if that fails, nothing is opened.
- The seize waits until the pressed key is **up**: a key seized while down would stay down for every other app.
- `IOHIDRequestAccess` is called once, for `access --ask` (`Commands.swift:70`).

## What I ran

| Check | Result |
|---|---|
| Clean `swift build` | exit 0, 0 warnings |
| `swift test`, twice | exit 0 both, 158 tests |
| `--help` | exit 0 |
| `table` | exit 0, 34 lines, all `not run`, equal to FINDINGS.md |
| `self-check` | exit 0: 9 devices, 22 interfaces, all refused without a proven keyboard; signals as ruled; limit 5 to 300 s, default 60 s; `devices opened by this process: 0` |
| `list` | exit 0: 9 devices; 5 `refused: builtIn` (keyboard and trackpad among them), 2 `refused: transport`, 2 not refused by themselves |
| `access` | **Not run**: the spec forbids it to coders, the brief allowed it; I followed the stricter one |
| `scripts/test.sh` | exit 0, all 6 packages |
| `CGEvent`, `IOHIDManagerOpen(` in Sources | nothing |
| Path, serial, UUID grep | only the made-up UUID in U1's `RecordTests.swift` |
| `git status` | 14 changed or new files and this report; no `runs/`, no `.build/` |

Also run: `hidutil property --get UserKeyMapping` twice (allowed), and `list` once with a temporary print of the raw element list, removed again. One acceptance run overlapped with a mutation run and was thrown away; the results above are from a clean repeat.

**Mutations** (sources byte-identical afterwards, SHA-256):

| Mutation | Fails |
|---|---|
| (i) guard skipped before the first seize; before a re-seize; asked on an old reading | 2; 7; 1 tests |
| (ii) `started` after the open | `theStartIsLoggedBeforeTheOpen`, `aStartThatCannotBeLoggedOpensNothing` |
| (iii) locked run proceeds | `aLockedRunIsRefusedWithExitCode2` and 1 more |
| (iv) seize option on a shared open | `aSharedOpenNeverCarriesTheSeizeOption` and many more |
| (v) no release when the keyboard is lost | `withoutTheProvenKeyboardEverythingIsReleased` and 3 more |
| (vi) SIGBUS left out | `everySignalHasARule` |
| (vii) limit above 300 accepted | `aTimeLimitOutsideTheRangeDoesNotExist` |
| 11 of my own (failed or late open kept, half a seize kept, watchdog rules, permission, root, virtual keyboard, key still down, wall clock ignored) | 10 fail a test |

The one that survives ignores a failed start log: the run has already ended there, and `open` refuses by itself. Two others survived at first and got tests.

## Choices the spec did not fix

1. `exclusiveAccess` in row 3 is "not measured", like `heldByOther`; `notPrivileged` is `doesn't`.
2. The shared commands also refuse `ambiguous`, `interfaceMissing`, `interfaceUnclear` and `isYourKeyboard`.
3. `listen` needs a readable mapping at the start: a clicker that is asleep or absent is refused (exit 2).
4. Row 8 is written only if there was a pause of 60 s or the clicker left the registry.
5. Row 11 is `doesn't` if the clicker sends keys but never the learned one.
6. Actions mapped to `other` (from holding Next) are printed, not counted as presses.
7. After the release the process has 5 s to finish its log, then it is ended.
8. Five failed opens on return end the run.
9. Exit codes: a run cut short by a lost keyboard or a failed open 1; ended before it began 1.

## Not verified

- Everything live: opening, seizing, callbacks, prompts, release, `sudo`, hang-up, the watchdog on a really stuck thread, `note 0` on a real run, arrivals through the manager.
- That a failed exclusive open is fully undone by close and dropping the reference: read in Apple's published source (`main`), not run.
- Whether `IOHIDCheckAccess` stays silent here (Apple's documentation says so).
- macOS 14 and 15.

## Notes for U3

- See point 4 above. The tap thread must beat, or be watched, like `main` and `capture`.
- Row 4 already carries `keyboardLearned`. Add `witness` and `witnessAll` only when a witness ran; the control count goes on `listen`'s row 7 record.
- `preflight` refuses `.tap`; add its kind to `Clearance`. `locked` already covers `--swallow`.
- `note 0` counts HID clients only; `exitCheck(clientsLeft:)` must also count taps for `tap/…`.
- Closures that run on the capture queue must not be formed in a `@MainActor` function.

# Round 2: C21 to C23 (2026-12-22)

**The exit harness passes, all 26 cases, twice in a row. It found no fault in the exit code.** No device was opened, no tap created, no permission requested, nothing run under `sudo`.

## Built

- **C21**: `Sources/SpikeRun/` holds the one copy of the wiring: `SystemExits.swift` (moved, made public) and `Run.swift` (`runSession`, `readLines`, `say`). `clicker-spike` and the new `exit-harness` both call `runSession`. A test (`onlyTheToolItselfCanReachADevice`) allows `ClickerKit`, `SpikeRun` and `exit-harness` only the imports `ClickerKit`, `Foundation` and `SpikeRun`, and no `dlopen` or `dlsym`.
- **C22**: `Interface.descriptor` and `InterfaceShape.descriptor` (SHA-256, read as a single property). A profile without the key does not decode: learn again. `list --elements` shows its first 8 characters; `self-check` counts the readable ones.
- **C23**: the two messages in `CaptureSession.swift`, and two tests for the two limits.

## The harness, clean build, two runs

| Case | Ended by | Exit logged | Seconds, run 1 / run 2 |
|---|---|---|---|
| `time` shared; seize | exit 0 | time | 5.09 / 5.09; 5.09 / 5.10 |
| `control-c` shared; seize | exit 0 | control-c | 0.00 / 0.01, both |
| `terminate`; `hangup` | exit 0 | the same | 0.00 / 0.01; 0.00 / 0.00 |
| the three during the proof | exit 1 | none, no row 0 | 0.00 / 0.00 |
| `stuck-capture` shared; seize (from the open; it gets stuck 1 s later) | exit 1 | stuck | 2.88 / 2.99; 2.88 / 2.98 |
| `stuck-main` | exit 1 | stuck | 1.97 / 1.85 |
| `stuck-close` | exit 1 | stuck | 1.09 / 1.07 |
| `crash` (from the open; it strikes 1 s later) | SIGABRT | crash | 1.05 / 1.06 |
| `trap` | SIGTRAP | none | 0.00 / 0.00 |
| `control-backslash` | SIGQUIT | none | 0.00 / 0.00 |
| SIGILL, SIGSEGV, SIGBUS, SIGFPE | that signal | none | 0.00 / 0.00 |
| `control-z` (from the key) | exit 0 | time | 4.69 / 4.68 |
| `typed-proof` | exit 0 | time | 5.08 / 5.08 |
| `typed-skip` | exit 0, profile stored | none | 0.13 / 0.13 |
| `return` shared; seize | exit 0 | time | 5.09 / 5.08; 5.08 / 5.07 |
| `reporter` (control) | "Press space" seen, then killed | – | 0.09 / 0.08 |

**My first run failed 20 of 26 cases. That was the harness, not the tool.** The made-up clicker presents itself as a keyboard, so the tool also opens it during the proof; the harness pressed Next one open too early and no run ever began. Only the harness was changed.

## Other checks

| Check | Result |
|---|---|
| Clean `swift build` | exit 0, 0 warnings |
| `swift test`, twice | exit 0 both, 164 tests |
| `--help`, `table`, `list --elements` | exit 0; 34 lines `not run`, equal to FINDINGS.md; 9 devices, 22 interfaces, 22 descriptors, all different |
| `self-check` | exit 0; 22 of 22 descriptors readable; `devices opened by this process: 0` |
| `scripts/test.sh` | exit 0 |
| Imports of IOKit, CoreGraphics, ApplicationServices, AppKit, Carbon in the three targets | none |
| `CGEvent`, `IOHIDManagerOpen(`, `IOHIDDeviceCopyMatchingElements`, reading all properties at once | none in Sources |
| Path, serial, UUID grep | only the made-up UUID in `RecordTests.swift` |
| `pgrep`; temporary folders; `runs/` | nothing left; none left; not created |

**Mutations**, each restored byte-identical (hash compared):

| Mutation | Fails |
|---|---|
| (i) SIGTRAP left out of the reset | harness `trap`; `everySignalHasARule` |
| (ii) main thread not watched | harness `stuck-main`; 2 tests |
| (iii) shape ignores the descriptor | `theDescriptorTellsWhichKeyboardInterfaceIsSeized` and 4 more |
| typed input handled on the wrong queue (the fault that led to C21) | harness `typed-proof`, `typed-skip`, both `hangup` cases |
| typed text not discarded | harness `typed-proof` |
| Control-Z not ignored | harness `control-z` |
| main thread's beats sent from the capture queue | harness `stuck-main` |
| old profile accepted; "60 s" not said; IOKit imported in `SpikeRun` | one test each |

## Deviations from the spec

1. **Lower time bounds for the stuck cases.** The spec says 2 to 4 s after the thread got stuck. The watchdog counts from the last beat, up to 0.25 s earlier, so just under 2 s is correct behaviour. The harness accepts 1.7 to 4 s for `stuck-main`, and 2.7 to 5 s from the open for `stuck-capture`. The exit code is unchanged. The spec's table should say so.
2. **A third process between parent and tool.** It owns the terminal and puts the tool in its own foreground group, as a shell does. The reason (reasoned from the POSIX rule on orphaned process groups, not tested the other way): a tool that leads its own session would not be stopped by Control-Z even with the default action, so the case would prove nothing. The process group killed at the end is the tool's, with its crash reporter. For `hangup`, this process passes SIGHUP on to the tool.
3. **Four extra cases** (SIGILL, SIGSEGV, SIGBUS, SIGFPE), so that every signal in the reset has a harness case. These are raised, not caused by a real fault.

## What the harness cannot show

- That the kernel releases a real seize; that real HID callbacks arrive on the capture queue (`HIDCapture.swift` is not in the harness); anything under `sudo`; macOS 14 and 15.
- Closing a real Terminal window: the harness closes a pseudo-terminal and passes the signal on itself.
- After a forced end or a crash the made-up devices are not closed by the tool; that the system does it for real ones is the owner's `exits` and `note 0`.
- The harness has its own copy of what comes before `runSession`: `endCrashesAtOnce` and `preflight` with made-up records. The same calls in `main.swift` and `Commands.swift` are not run by it.

Also not covered by a test: the hashing in `Registry.swift` (tests never touch the real registry). Checked only by `list`: 22 interfaces, 22 different digests.
