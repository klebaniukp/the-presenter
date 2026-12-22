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

# Fix round (reviews), 2026-12-22

C28 to C31, C33, C34 and the six review findings are built. Nothing committed. **No tap created, no device opened, no permission requested or checked for Accessibility, no `sudo`.** Where this differs from the text above, this section holds: points 1 to 4 under "Needs a decision" are answered, and the callback's wait now counts from the event's timestamp.

## What changed

| Tag | Now | Test that fails without it |
|---|---|---|
| C28 | `block` names the thread. `tap --swallow --exit stuck` blocks the tap's own thread (`Run.swift`), all others the capture thread. The warning is printed right before the tap is created. Harness `stuck-tap` runs that command; the fault `blockTap` is gone | `stuckBlocksTheThreadOfTheTap`; harness `stuck-tap` |
| C29 | `heldLeaks` over 0 makes row 10 `doesn't`, checked before the totals. `longestHoldMs` under 2000 makes a pass `works with caveat`, "Next was not held for 2 s" | `aHeldKeyLeaksOncePerHold`, `holdingNextDecidesRowTen`, `rowRules` |
| C30 | Deadline: the earlier of now and the event's timestamp, plus 20 ms | `anOldEventWaitsLess`, `theWaitsOfSeveralEventsDoNotAddUp` |
| C31 | Both silent checks must say yes; the message names the one that said no (`Commands.swift:72-73`) | `withoutAccessibilityNothingIsSwallowed` (the refusal; the two calls were only read) |
| S1 | Giving up on the re-seize writes the results: row 9 `doesn't` with the codes, rows 4 to 7 kept | `givingUpOnTheSeizeIsAResult` |
| S2 | The clock starts when an interface that was not listed before appears. Any interface leaving resets it | `theReconnectTimeLeavesOutTheTimeAway` (8 cases) |
| M1, C33 | An exit under seize is logged as fired only if the clicker is seized at that moment, by our state **and** by the registry. Otherwise `notMeasured`, with the reason in the note | `anExitWithoutTheSeizeIsNotMeasured`, `aRemovalThatWasNotReportedYetCountsToo` |
| M2 | A failed reopen is printed and tried again after 200 ms; the fifth in a row ends the run (exit 1) with its results | `aFailedReopenIsReportedAndTriedAgain`, `aFailedReopenNeverReadsAsLostPresses` |
| T1, C34 | Run sheet steps 5, 8 and 11; the new row 10 rule below | `aLearnedKeyFromElsewhere`, `anExtraEventOfTheClickerFailsRowTen` |
| T2 | The control run keeps `witness` only if an event was paired with a clicker report | `aControlRunHasToSeeTheClicker` |

## The approvers' questions

**S2.** All three are cases of the test: refused then dropped (also for good: not measured, no longer `doesn't`), a removal seen in two steps, one interface staying listed (also while another program holds it). The time a returned clicker is refused while it is there still counts.

**M2: what row 8 shows.**

| What happened | Record | Verdict |
|---|---|---|
| Came back, opened at the first try, presses counted | true | the owner's answer |
| The same, 0 presses | true, `presses: 0` | `look at the screen`; owner "no": `doesn't`; owner "yes": `works`. `--pressed 5` shows `lost=5`. The tool was listening, so this is a real result |
| Any reopen failed, even if a later one worked | not measured, with the number of failures | `not run`, whatever the owner answers |
| Back but refused or not open at the end | not measured, with the reason | `not run` |
| Not back at the end, no press since it left | not measured | `not run` |

An older result of the line stays, as for every row.

**T1: a leaked press or a key from elsewhere?** First, held leaks, `swallowed` unlike `clickerDowns`, or fewer let through than the laptop sent: `doesn't`. If only *more* got through, each extra down is looked at:
- It is within 50 ms of a press of the same key by the clicker, or while the clicker holds it: it may be the second event of one press. `doesn't`.
- The clicker sent the key in a chord that was not learned: `doesn't`.
- Its timestamp cannot be read: `doesn't`.
- Otherwise: not measured, "a learned key came from elsewhere, such as Fn+Down on the laptop".

What it cannot tell: an Fn key typed during a click reads as `doesn't` (safe side). A second event more than 50 ms after the release would read as "from elsewhere", so not measured, never as a pass.

## Worth knowing

1. **C33 adds one registry reading to the release of a seize**, before the exit is logged and the devices are closed, because a removal may not have been reported yet. If it hangs, the watchdog ends the process after 1 s as before.
2. `seize --exit stuck` no longer gets stuck if the clicker is not seized at that moment; the run ends as not measured.
3. A repeat is counted as a held leak if the clicker's down of that key was the last one swallowed, as C29 defines it. If the laptop holds the same key at that moment, its repeat counts too. The run sheet does not ask for that.
4. After S1, rows 4 to 6 of a run that gave up include the second or so in which the clicker was back but not seized.
5. If a clicker has only Page Up and Page Down, row 10 needs an external keyboard with those keys, on which `go` is typed (run sheet step 11).
6. `openAll`, `open`, `close`, `openOptions`, `SeizePermit`, `beginSeize`, `judgeSeize`, `Exits.swift` and all time limits are unchanged. `seizeChanged` and `seizeAgain` changed only for S1 and S2; the guard is asked as before.
7. Two existing tests were adapted to C29: `twoPartRow` gives row 10 a long press, `theTotalsOfRowTen` expects the two new numbers.

`FINDINGS.md`: one sentence for C29, one piece of advice on Fn keys; the table is unchanged.

## Checks (final code)

| Check | Result |
|---|---|
| Clean `swift build` | exit 0, 0 warnings. Afterwards I only wrapped three long lines; an incremental build and everything below except `list` ran again on that, the reverts did not |
| `swift test`, twice | exit 0 both, `Test run with 219 tests in 0 suites passed` |
| `exit-harness`, twice | exit 0 both, `all 28 cases as expected`; `stuck-tap` 2.98 s both |
| `pgrep` | nothing left |
| `--help`; `table` | exit 0; 34 lines `not run`, equal to FINDINGS.md |
| `self-check`; `list` | `devices opened by this process: 0`, passed; 5 devices `refused: builtIn` |
| `scripts/test.sh` | exit 0, `All 6 packages passed` |
| Acceptance greps, with the new one | nothing; `kIOHIDOptionsTypeSeizeDevice` once, `tapCreate` once, `defaultTap` once |
| Path, serial, UUID grep | only the made-up UUID in `RecordTests.swift` |

**Reverts:** 25, each fix taken out alone, some in several parts. Every one fails a test or the harness; sources restored byte-identical (SHA-256).

## Not verified

- Everything live, as above. New: that a blocked tap thread holds back keys, for how long, and that the mouse stays free; whether the system repeats a held key whose down was swallowed; that Fn+arrow is translated above the device (read by the reviewer in Apple's source).
- `missingAccessibility` was never called. That `AXIsProcessTrusted()` does not prompt is from the header.
- That the registry shows a dropped clicker's client as gone by the time an exit fires.
- That a real clicker's removal is seen in two steps.
