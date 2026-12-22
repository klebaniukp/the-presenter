# U3 report: event tap (final)

2026-12-22, branch `spike/s1-tap`. Nothing committed. **No event tap was created, no device opened, no permission requested, nothing run under `sudo`.** `tap`, `learn`, `exits`, `listen`, `seize`, `access` were never run. Everything on a real tap is untested.

## Needs a decision before the live stage

1. **`tap --swallow --exit stuck` does not make the tap's thread stick.** It blocks the capture thread, like every `--exit stuck`; the spec does not say which. So row 0 `tap/stuck` shows that the watchdog removes a real tap, not what happens when the tap's own thread hangs. Only the harness case `stuck-tap` covers that, with a made-up tap. Recommendation: block the tap's thread for this one command. While it hangs, keys may be held back for all apps for up to about 2 s (reasoned).
2. **Holding Next leaks.** The system repeats a held key without a new report from the device, so the rule cannot match the repeats and they pass. The key's up then passes too, because apps have seen the key. Row 10 counts them as `repeats` but does not fail for them. Recommendation: tell the owner to hold Next once in step 11.
3. **The callback does wait.** The brief says it never blocks; the spec says up to 20 ms, then pass. Built as the spec says: only for a learned key, only with `--swallow`, only without a report.
4. **The Accessibility check may ask the wrong question.** C24 names `kIOHIDRequestTypePostEvent`. Whether that answer always agrees with what a discarding tap needs is not verified. If it says yes wrongly, creating the tap shows a dialog, and the run ends with everything closed.

## Every tap creation

One call: `Sources/clicker-spike/EventTap.swift:44`, `CGEvent.tapCreate`, session tap, key down and key up only. `CGEventTapCreate` does not occur. The option comes from `tapOption`: `.listenOnly`, or `.defaultTap` for a request that carries a `SwallowPermit`. `.defaultTap` occurs once (line 72). The only caller is `startTap` (`CaptureSession.swift:593`):

| Reached from (`CaptureSession.swift`) | Option | After |
|---|---|---|
| 588, witness of `seize` and `listen` (not with `--exit`, not `--mapped`) | listen-only | Input Monitoring check, exits armed, clicker open |
| 567, `tap` | listen-only | the same |
| 567, `tap --swallow` | **can discard** | exit lines proven, Input Monitoring and Accessibility checked, exits armed, physical keyboard proven, Next pressed and up, guard's answer on a fresh reading (554), `started` logged, time limit running, clicker open shared |

- `SwallowPermit` has a private initialiser; only `granted`, which calls `mayCapture`, makes one.
- `tapEnable` occurs once, with `false`. A tap the system disables ends the run.
- `SpikeRun`, `exit-harness` and `ClickerKit` import neither IOKit nor CoreGraphics (grep empty, and a test). The harness uses a made-up tap on the real tap thread.

## Why the laptop's keys pass

An event names no device, so the code never claims to know whose it is. It guarantees this:
1. The callback returns nil in one case: a tap with a permit, not stopped, decision `swallow`. A listen-only tap always returns the event unchanged.
2. Each swallowed event uses up one report **of the clicker**: same learned key, same edge, within 50 ms, no extra modifier. Never more events than clicker reports.
3. The proven keyboard's reports also claim events: the nearer report wins, on a tie the keyboard's. The same key on both at once: one is swallowed, one passes.
4. If a clicker event passed because its report was late, that report swallows nothing afterwards.
5. An up is swallowed only if its own down was, so no key stays down in an app.
6. No report, a repeat, or an unclear timestamp: pass.

**What is left:** if the laptop's report has not arrived and the clicker sent the same key within 50 ms, the laptop's event can be swallowed. The clicker's own identical event then passes instead, if the system delivers one per device (reasoned, live). This is risk 3 of the spec.

## What changed in U2's files, against C24

| File | Change |
|---|---|
| `Exits.swift` | `Watched.tap`; `armed(hasTap:)`; `main` and `capture` are always watched |
| `SystemExits.swift` | Tap thread, run loop, beats |
| `Run.swift` | Passes the tap through |
| `Preflight.swift` | Kind `tap`, 10 s cap, Accessibility check last (default: not allowed), `takesKeys`, `hasTap`; also refuses `--exit` without `--swallow` |
| `CaptureSession.swift` | `Surroundings.tap`; `beginTap`, `startWitness`, `startTap`, `tapDisabled` (545-625); `hasBegun` (740); `count`, `keyboardKey` (763, 789); `release` (835); rows 4, 7, 10; `takesKeys` at 264, 358, 398 |
| `Commands.swift`, `main.swift`, `World.swift`, `exit-harness` | As listed in C24 |

Two spots C24 does not name, both needed: `handle` now also passes key ups to `count` (the rule needs them), and `devicesChanged` ends a swallowing run when the clicker leaves. `open`, `openAll`, `close`, `openOptions`, `SeizePermit`, `beginSeize`, `judgeSeize`, `seizeAgain` and all time limits are unchanged.

New: `TapMatcher.swift`, `EventTap.swift`, `TapMatcherTests.swift`. `FINDINGS.md`: one sentence. Existing assertions are unchanged; `aSilentThreadForcesTheEnd` takes its threads per run and gained `tap`, as C24 allows.

## What I ran (final code)

| Check | Result |
|---|---|
| Clean `swift build` | exit 0, 0 warnings |
| `swift test`, twice | exit 0 both, `Test run with 200 tests in 0 suites passed` (was 164) |
| `exit-harness`, twice | exit 0 both, `all 28 cases as expected`; `time, tap` 5.08 / 5.08 s; `stuck-tap` 1.95 / 1.87 s |
| `pgrep` for the three names | nothing left |
| `--help` | exit 0 |
| `table` | 34 lines `not run`, equal to FINDINGS.md (`diff` empty) |
| `self-check` | `devices opened by this process: 0`, `self-check passed` |
| `scripts/test.sh` | exit 0, `All 6 packages passed` |
| Path, serial, UUID grep | only the made-up UUID in `RecordTests.swift` |

**Mutations**, sources restored byte-identical (SHA-256 over all files):

| Mutation | Fails |
|---|---|
| (i) listen-only callback discards; listen-only tap created with the discarding option | 2 tests each |
| (ii) permit without the guard; Accessibility not asked | 2; 1 |
| (iii) extra modifier; no report after the wait; window ignored; up without its down; keyboard's report ignored; late report reused | 1; 4; 1; 2; 4; 1 |
| (iv) tap stays when the keyboard is lost; removed after the devices; late tap stays; swallowing goes on without the clicker | 1 each; the second also harness `time, tap` |
| (v) `keyboardLearned` missing on `listen`; on `seize` | 1; 2 |
| (vi) watchdog ignores the tap thread | harness `stuck-tap`, 2 tests |
| (vi) tap beats sent from the capture queue | harness `stuck-tap` only |

One mutation survived at first: a virtual keyboard accepted at the proof for `--swallow`. The guard still refused it later, so no tap was created. I tightened the test, and it now fails.

## Choices the spec did not fix

1. If the laptop sent a learned key during `listen`, the `witness` count is left out: it may have seen only the laptop, and would wrongly count as the control run for row 4.
2. Row 10 is not measured without a clicker press or without a learned key typed on the laptop. A press in the last moments of a run can make the totals differ and give `doesn't`: stop pressing before the end.
3. The header calls event timestamps "roughly, nanoseconds". The code takes whichever of nanoseconds and ticks makes the event recent; if neither does, the event passes.
4. A learned media key gives row 10 `doesn't`, and there is then no witness. A keyboard key outside the spec's code list gives "not measured".
5. A disabled witness also ends the run. A disabled swallowing tap gives row 10 `doesn't`.
6. `tap` writes row 7 under its own route `tap`, so the table gains a line once it has run.
7. If the system's tap list cannot be read, `note 0` counts the tap as still there.
8. Modifier keys the clicker sends (such as Shift) are not swallowed, only the key itself.

## Not verified

- Everything live: creating, listing, disabling and removing a tap; the dialog; real timestamps and the 50 ms and 20 ms limits; whether events arrive once per device; how long the system holds keys back when a tap hangs.
- The witness under `sudo`: whether it can be created, sees anything, or prompts.
- `EventTap.swift` itself is covered only by the build, text checks and reading. `note 0` for a `tap/…` run was not run.
- macOS 14 and 15.
