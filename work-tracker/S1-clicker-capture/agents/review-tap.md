# Review: event tap (U3)

2026-12-22, diff `spike/s1-capture..spike/s1-tap` of `Spikes/clicker-capture`. No tap created, no device opened, no permission requested, no `sudo`.

**Verdict: Ready after fixes.** Nothing blocking: no path found on which the owner's keyboard stops working, a tap outlives its run, or a listen-only tap discards an event. One fault makes row 10 fail in the run sheet's own step 11 for a clicker that sends Page Down, when the laptop's keys are typed with Fn.

## Blocking

None.

## Should fix

### 1. A laptop's Page Down (Fn+Down) is not recognised as the laptop's, so row 10 says `doesn't` although the tap works

`Sources/ClickerKit/TapMatcher.swift:149`, `keyboard(_:_:at:)`:
```swift
guard let code = keyCode(of: chord.usage), knows(keyCode: code) else { return }
```
`Sources/ClickerKit/CaptureSession.swift:797` (`keyboardKey`) and `:941` (`writeTap`):
```swift
let isLearned = clearance.profile?.mapping.keys.contains { $0.usage == chord.usage } ?? false
} else if seen.swallowed != seen.clickerDowns || seen.letThrough != counts.keyboardLearned {
    (false, "the totals differ")
```
The code assumes that the key the laptop's device reports is the key the event carries. For Fn combinations it is not. A laptop without a Page Down key makes it from Fn+Down. macOS translates that **above** the device: `IOHIDKeyboardFilter::remapKey` replaces the key of the event using the keyboard's own Fn map (Apple source, `IOHIDEventSystemPlugIns/IOHIDKeyboardFilter.mm`, `main`, fetched today). The device's report still says Down Arrow (0x51); the event says Page Down (0x79). The same holds for Page Up (Fn+Up) and, depending on the Fn setting, F5.

**Scenario:** clicker learned with Page Down / Page Up. Run sheet step 11: "click, and type the same keys (arrows, Page Down) on the laptop". Every clicker press is swallowed and every laptop press arrives, yet:
- row 10 is logged as `doesn't`, "the totals differ": the fallback is recorded as failed for a reason that is not the fallback's;
- every such laptop press is held for the full 20 ms, because no report explains it. This corrects C30, which says a key of the proven keyboard waits only until its own report comes;
- "the keyboard's report wins" does not protect these keys. A clicker report arriving during those 20 ms gets the laptop's event discarded, although the laptop's own report is already there. The clicker's own event then has no report left and passes, so the app should still get one Page Down (reasoned).

**Evidence.** *Verified* (probe in a copy outside the repository, session with fakes, report 0x51 and event 0x79):

| Probe | Result |
|---|---|
| 3 clicker presses, 3 laptop Fn+Down, `tap --swallow` | clicker `swallowed: 3` of `clickerDowns: 3`; all laptop events passed; `letThrough: 3`, `keyboardLearned: 0`; row 10 `tool: false`, "the totals differ" |
| One laptop Fn+Down alone, real clock | passes after 21.7 ms |
| The same, clicker report 5 ms later | the laptop's event is discarded |

*Read in Apple's source, not observed on a device:* that the translation happens above the device. That this laptop's Fn map contains the arrows is reasoned (it has no other way to type Page Down).

**Smallest fix:**
1. Run sheet step 11: on the laptop type only learned keys that need no Fn (arrows, B, Period, Space). If the clicker has only Page Up / Page Down, row 10 needs an external keyboard with those keys, or stays unmeasured.
2. `writeTap`: if `swallowed == clickerDowns` but `letThrough > keyboardLearned`, write nil ("a learned key came from elsewhere, such as Fn+Down"), not `false`. A clicker press that leaks although its report came leaves `swallowed` below `clickerDowns`.

## Minor

### 2. The same Fn keys can fake the control run of row 4, or fail row 4

`Sources/ClickerKit/CaptureSession.swift:964`, `writeControl`:
```swift
if counts.keyboardLearned > 0 { witnessed[Record.witnessKey] = nil }
```
This is meant to drop a control run in which the witness may have seen only the laptop. For Fn+Down `keyboardLearned` stays 0, so the run counts.

**Scenarios:** (a) The witness is blind to the clicker, and the owner scrolls once with Fn+Down during `listen`: that single event becomes the proof that the witness sees the clicker, and a later silent witness under `seize` counts. (b) The owner scrolls with Fn+Down during `seize`: row 4 says `doesn't`, blaming the clicker.

*Verified* with the same probe: (a) control record `witness: 1, keyboardLearned: 0`; row 4 goes from `not run` to `look at the screen`, so the owner's "yes" would then be enough for `works` (that last step read in `Verdict.swift`, not run). (b) `witness: 1, keyboardLearned: 0`, verdict `doesn't`. The Fn mapping itself: as in finding 1.

It needs a slip: step 5 already says to use none of the clicker's keys. But nobody will think of Fn+Down as "the clicker's Page Down".

**Smallest fix:** in `writeControl` keep `witness` only if at least one event was paired with a report of the clicker (`watcher.gaps` is not empty); name Fn+arrows in steps 5 to 9.

## The four points already with the planner

- **Stuck thread, held repeats, accessibility check:** nothing to add to C28, C29, C31. The headers confirm that `kIOHIDRequestTypePostEvent` is described only for posting events.
- **20 ms wait:** C30 is right that waits add up. Finding 1 adds a case: Fn keys of the *proven* keyboard take the full wait.

## Checked and found sound

**1. Listen-only and the way to `--swallow`** (reading, plus existing tests)
- The callback returns nil only when `passes` is false; that needs `mayDiscard`, which needs a `SwallowPermit`. The same request picks `.listenOnly`, which the header calls a "passive listener". One `tapCreate`, one `.defaultTap`.
- The permit has a private initialiser and comes only from `mayCapture`, on a registry reading taken after the press. Before it: unlock check, 10 s cap, both permission checks, exits armed in `init`, a physical keyboard proven (`takesKeys`), Next down and up.

**2. The matching rule**
- Each swallow removes one clicker report, so there are never more swallows than clicker presses. Stress probe with real threads, 600 presses, reports 0 to 30 ms late: 335 clicker presses, 232 downs and 168 ups swallowed. A second run under the thread sanitizer: no race reported.
- An up is swallowed only while its key's down is marked swallowed; letting a down through, a repeat, or an extra modifier clears the mark. I found no order of events that leaves a key down in an app, provided the system delivers one event per device.
- Clocks: `IOHIDValueGetTimeStamp` is mach absolute time (header) and is converted with the timebase. The event's timestamp is read as nanoseconds or ticks, whichever is recent; otherwise the event passes. Real timestamps: live.
- Capture queue busy or stuck: the callback needs only a lock that is never held while waiting. Each wait ends by its deadline. Worst seen in the stress probe: 31 ms from the event's timestamp, on a loaded Mac. The witness and the listen-only tap never wait.

**3. Lifetime and removal**
- Every cause goes through `release()`: first the watcher is stopped, which also frees a waiting callback, then the tap is disabled and invalidated, then devices are closed. If that hangs, the watchdog ends the process.
- No use after free found: the context is held by `EventTap` until the process ends, and `create` works once per run.
- `tapEnable` occurs once, with `false`. Both disable events end the run. The clicker leaving ends a swallowing run.
- The tap runs on its own thread, whose beats come from the same run loop, so a hung callback silences them. Harness `stuck-tap`: ended after 1.85 s.

**4. C24 and the verdicts**
- `open`, `openAll`, `close`, `openOptions`, `SeizePermit`, `beginSeize`, `judgeSeize`, `seizeAgain`, `tick`, `request`, `beginRun` and all time constants are unchanged (diff).
- A blind witness under `sudo` gives `witnessAll` 0, so row 4 is not measured. A disabled witness ends the run without a row 4 result. `keyboardLearned` is always written on `seize`. Apart from finding 2, no verdict claims more than was seen.

## What I ran

| Check | Result |
|---|---|
| `swift build`, `swift test` | passed, 200 tests |
| `exit-harness` | all 28 cases as expected |
| `table` | 34 lines `not run` |
| `self-check` | passed, 0 devices opened |
| `pgrep` afterwards | nothing left. During my run a harness that I had not started was also running; I did not touch it |

## Not checked

Everything on a real tap: creation, removal while a callback runs, dialogs, real timestamps, one event per device, how the system treats a hung tap. `list` and `--help` beyond the `tap` lines were not reviewed. The seize, guard and exits belong to the other reviewer.
