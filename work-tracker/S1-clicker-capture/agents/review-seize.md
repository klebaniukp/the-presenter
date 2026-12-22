# Review: guard, seize, exits, unlock, harness (S1)

2026-12-22, branch `spike/s1-tap`, diff `fix/p0.0-review..spike/s1-tap -- Spikes/clicker-capture`. The event tap was not reviewed here. Reviewed against the committed spec (C1 to C27); C28 to C32 were being added while I worked and are not covered.

**Verdict: Ready after fixes. Nothing blocking.** I found no path to an exclusive open that skips the guard, and none where a seize outlives its limit by design. Two defects give row 9 (reconnect) a wrong result. One small gap lets an exit "under seize" pass although nothing was seized when it fired.

No device command was run: no `learn`, `exits`, `listen`, `seize`, `tap`, `access` or `sudo`. Real devices, the kernel's release and `sudo` stay untested.

"Probe" below means a throwaway test in a copy of the package outside the repository. It drives the real `CaptureSession` with the project's own fakes (`World.swift`).

## Blocking

None.

## Should fix

### S1. Five failed re-seizes leave row 9 empty instead of "doesn't"

`Sources/ClickerKit/CaptureSession.swift:710` and `:848-851`

```swift
end(.failed("not seized again: \(failed.map(\.text).joined(separator: ", "))"))
```
```swift
if case .exit = cause {
    if !wasRunning { world.say("The run itself had not begun.") }
    if clearance.exit == nil { wasRunning ? writeResults() : writeUnseenMapping() }
}
```

Results are written only if an *exit* ended the run (time, Control-C and so on). Giving up after five failed opens ends it with `.failed`, so nothing is written.

- **Scenario:** in run sheet step 9 the clicker comes back, but another program grabs it first, or the open fails five times (about a second). The run ends. Row 9 has no record and stays "not run". Rows 4 to 7 of that run are lost too.
- **Why it matters:** the spec says for row 9: "Came back but not re-seized: false, without a time". This is the clearest failure of reconnecting, and the table hides it as "nobody tried".
- **Evidence, verified (probe):** 12 presses, clicker leaves, returns, every open fails. Result: `row9=[] verdict=no record rows=["3"]`, last events `close 7, close 100, done 1`. The existing test `fiveFailedOpensEndTheRun` checks the closing, not the record.
- **Smallest fix:** before `end(.failed(...))` on line 710, write row 9 with `tool: false` and the codes (only without `--exit`). Add the row to that test.

### S2. The reconnect time can include the time the clicker was away

`Sources/ClickerKit/CaptureSession.swift:678-680` and `:685`

```swift
guard let group = matching(profile, groups(all)).keys.first else { return }
let arrival = arrivedAt ?? world.clock.steady
arrivedAt = arrival
```
```swift
cameBackUnseized = refusal != .interfaceMissing
```

`arrivedAt` is set as soon as *any* interface of the clicker is in the registry. It is not cleared if the clicker then disappears completely. `cameBackUnseized` is not cleared either. The limit for row 9 is 2000 ms.

| Scenario | Result in the probe |
|---|---|
| A clicker with two interfaces is unplugged and the registry loses them one after the other; away 10 s, then re-seized at once | `reacquireMs` 9999.99, verdict **doesn't** |
| Control: both interfaces go at once, otherwise the same | 0 ms, "look at the screen" (correct) |
| The clicker returns, the guard refuses it once, it drops again, 20 s later it is re-seized at once | 20000 ms, verdict **doesn't** |
| It returns, is refused, then leaves for good | "came back but was not seized", verdict **doesn't** |

- **Why it matters:** row 9 is one of the rows a route must pass, so a wrong "doesn't" can reject the seize route.
- **Evidence:** the wrong numbers are **verified (probe)**. That a real unplug is seen in two steps is **reasoned, not run**; the project's own test `theOtherInterfaceIsClosedAndWaitedFor` already assumes it.
- **Smallest fix:** when no matching group is present, set `arrivedAt = nil` and `cameBackUnseized = false` before returning on line 678. For the first scenario that is enough if the last interface's removal is seen as a change of its own.

## Minor

### M1. An exit "under seize" can pass although nothing was seized when it fired

`Sources/ClickerKit/CaptureSession.swift:828-829`; `Sources/ClickerKit/ExitResult.swift:41-44`

```swift
if case .exit(let exit) = cause {
    write("0", fired: exit)
```
```swift
let seen = run.contains { flagged($0, Record.seenAtStartKey) }
if !started || !seen || end?.fired == nil { return .notMeasured }
return results.contains(true) && answer == true ? .passed : .noAnswer
```

The run proves that our client was there at the *start*. Nothing records whether it was still there when the exit fired.

- **Scenario:** `seize C1 --exit time`; the clicker drops out after a few seconds; time runs out while the tool waits for it. "Nothing is left" is trivially true, the owner says yes, and the line counts as proven. With the other three lines it unlocks seizes of up to 300 s.
- **Evidence, verified (probe):** just before the exit only the laptop's keyboard was open (shared), yet the result was `proof Optional(true) state passed`, the same as in the control run where the clicker was still seized.
- **Why only minor:** it needs a drop within a 10 s run, the exit code is the same one the six shared lines prove, and the watchdog still applies. It follows the letter of C17, so the spec needs the sentence too.
- **Smallest fix:** in `release()`, if the run is exclusive and `holding != .held`, log `endedOtherwise` instead of `fired`. The run is then "not measured" and has to be repeated.

### M2. `listen` gives up silently if the clicker cannot be reopened

`Sources/ClickerKit/CaptureSession.swift:540-542`

```swift
if openAll(targets.map { .shared($0.registryID) }, in: group).allSatisfy({ $0 == nil }) {
    world.say("The clicker is back.")
}
```

There is no `else`. A failed shared open on return is neither reported nor tried again; only another connect or disconnect would trigger a new try. (The seize path does retry.)

- **Scenario:** run sheet step 10 (sleep, `--seconds 300`). The clicker wakes, one open fails, and the owner's 5 presses are not seen.
- **Evidence, verified (probe):** one failed open, then 100 s without another try and without a message. Row 8 was logged as `tool: true` with `presses: 0`, which reads as "all presses lost after waking".
- **Smallest fix:** print the failure code and try again after 200 ms, or end the run as failed.

## The five questions

**1. Can anything reach an exclusive open without the guard? No such path found.**
- `IOHIDDeviceOpen` is called in one place (`HIDCapture.swift:47`). The seize option comes only from `openOptions` for `.exclusive(SeizePermit)`. The permit's initialiser is private; both ways to make one come from `mayCapture`: `granted(profile:…)` directly, `granted(by: step)` through `reacquire`, whose step cannot be made outside the kit.
- Both callers use a registry reading taken in the same turn of the capture queue. Every retry reads again and asks again.
- Stale permit: registry entry ids are not reused while the Mac runs (known IOKit behaviour, reasoned), so a replaced device gives `noDevice`, not another device.
- Shared receiver: `mayCapture` refuses if the proven keyboard is in **any** group with the clicker's vendor, product and transport, also at another location. That is stricter than the spec.
- The built-in keyboard and trackpad are refused three ways: `Built-In`, transport, touchpad usage. `self-check` on this Mac: 9 devices, 22 interfaces, no hole.
- The profile file grants nothing. It names shapes and keys; the guard, a typed proof and a press in this run are still needed.
- Accepted by the spec, not a finding: on return, a device with the same vendor, product, transport and shape is seized without a new press. The proven keyboard is still excluded.

**2. Can a seize outlive `--seconds` + 2 s? Not by design.**
- The limit starts before the first exclusive open and works once. After the request there is 1 s for the release, a tick of 0.1 s and at most 0.25 s for the log, then `_exit`. A silent thread ends the process after 2 s.
- An open that finishes after the end is closed at once. A failed open is closed and its reference dropped. Read in Apple's published source: after "exclusive access" the client does stay attached, and close plus dropping the reference detaches it.
- Signals are armed before anything is opened. Before that, the default action ends the process. The 60 s preparation opens shared only.
- Root: files are given back with `fchown`; the profile and logs are read without following links, regular files only, with a size limit.
- Not provable here: that the kernel lets go when a thread hangs *inside* an IOKit call, and how `sudo` passes signals on. The `seized-root` lines exist for that.

**3. Is the unlock rule sound? Yes, except M1.** Only the latest started run counts, in every condition where a shared line was ever started. User lines do not unlock root: the route name contains `user` or `root`. A run that stops before `started` writes nothing to row 0 and changes no line; if the start cannot be logged, nothing is opened.

**4. Does the harness run the same code? Yes, from `preflight` on:** `preflight`, `runSession`, `SystemExits`, `CaptureSession`, `RunLog`, real signals and a real terminal. It does not run `HIDCapture`, `SystemRegistry`, `runCapture` (reading profile and logs, permission check), `hidutil`, `note 0` or anything as root. `list` and `self-check` read single registry properties, never the serial number, and neither opens nor asks for anything. `list` prints product names, which can contain a person's name: do not paste its output into the public repository.

**5. Ordinary defects:** S1, S2, M1, M2. No race found: the session's state is used on the capture queue only, and what the watchdog shares with it is behind a lock. Loops run over devices, presses of one run (at most 300 s) and log lines; none grows without a bound.

## What I ran

| Check | Result |
|---|---|
| `swift build`, `swift test` | Build complete; 200 tests passed |
| `self-check` | Passed; "devices opened by this process: 0" |
| `list` | Built-in devices `refused: builtIn` |
| `table` | 34 lines, all "not run" |
| `exit-harness`, once | All 28 cases as expected; no process left over |
| `runs/` | Did not exist before or after |
| Probes A to H | As quoted above |

## Not checked

- Anything on a real device, under `sudo`, or on macOS 14 and 15.
- The event tap, its matcher and the witness.
- Whether macOS 26.7 runs exactly the published Apple source I read.
