# Spec: spike S1, clicker capture

Status: U1, U2 and U3 built (2026-12-22). **Next: the U3 fix round (C28 to C31, plus what the review of guard, exits and tap finds). The live stage starts only after that, with the exit harness passing.** No device opened, seized or tapped, no permission requested.

Labels: **header** = read in the installed macOS 27 SDK; **source** = read in Apple's published IOHIDFamily / IOKitUser / xnu code, `main` on 2026-12-22 (the admin rule is also in tags 2238.100.59 and 2238.120.5; which version macOS 26.7 runs is not known); **probe** = small program or read-only command run on macOS 26.7; **Apple** = Apple page fetched 2026-12-22; **reasoned** = inferred; **live** = only the live stage can tell.

## Read this first: a finding against a settled decision

**Seizing a clicker that presents itself as a keyboard needs root.** Input Monitoring is not enough. Most clickers present themselves that way.

- Apple TN2187: "As of Leopard, the kIOHIDOptionsTypeSeizeDevice option requires root privileges to be used with keyboard devices" (**Apple**).
- The kernel client refuses with `kIOReturnNotPrivileged` (0xe00002c1) when the client is not an administrator process and the device's **primary** usage is Generic Desktop Keyboard or Keypad (**source**, `IOHIDLibUserClient::open`). An interface whose primary usage is consumer control or mouse is not affected.
- Forum [thread 795686](https://developer.apple.com/forums/thread/795686): an app that seizes Bluetooth "keyboard" remotes does it from a root helper. By the poster's report it works with `SMJobBless` and fails with `kIOReturnNotPermitted` from an `SMAppService` daemon. An Apple engineer replies that `SMAppService.daemon` "can fully replace `SMJobBless`" and suspects a TCC block on a development Mac. No resolution in the thread (re-fetched by the orchestrator, 2026-12-22).

Not yet seen on a real device. It would mean that M3 needs one of three routes, so the spike measures all three:

| Route | Needs | Blocks other apps | Weakness |
|---|---|---|---|
| **A. Seize as root** | A privileged helper in the product; `sudo` in the spike | At the source | Installing a helper, and the `SMAppService` problem above |
| **B. Event tap** plus listening to the device | Accessibility and Input Monitoring | Only events matched in time to the clicker | Events carry no device, so matching is a guess |
| **C. Key mapping per device** (`hidutil`, `UserKeyMapping`) plus listening | Input Monitoring. "No special privileges are required to use key remapping" (**Apple**, TN2450) | Turns Page Down into, say, F20, which apps ignore | Outlives the process; whether listening still sees the original key is **live** |

This does not block the static stage. The orchestrator should flag it for `docs/discovery/00-summary-mac-path-takeaways.md`, as CLAUDE.md asks.

## Changes after U1 (2026-12-22)

Answers to `agents/U1-report.md`; the point's number is in brackets. Each changed place carries its tag. "Kit" is `Sources/ClickerKit/`. Everything marked U1 is one fix round, done **before U2 starts**.

| Tag | Change | Sections | Code and tests |
|---|---|---|---|
| C1 (1) | The profile records **which interface** sent each press, by its shape. `seize` opens exactly those, all or none. New refusals `interfaceMissing`, `interfaceUnclear`; `pointerOnly` is exact | Safety 1 and 4, Contracts, Learning | U1: `Device`, `Learning`, `Guard`, `Reacquire`; `GroupTests`, `LearningTests`, `GuardTests`, `ReacquireTests` |
| C2 (2) | Hold presses are their own argument. A hold chord that is another button's keeps that button's action (U1's reading, confirmed) | Contracts, Learning | U1: `Learning`; `LearningTests` |
| C3 (3) | `alias` is a required argument of `learn`, without a default | Contracts | U1: `Learning`; `LearningTests` |
| C4 (4) | Row 0 routes and the unlock list. `--exit` replaces `--stuck`; exits under seize are proven per `user` and `root`, now also Control-C and hang-up, because `sudo` stands in between | Tool, Safety 5 and 6, Rows, Run sheet | U1: `Arguments`, `ResultsTable`, new `Unlock.swift`; `ArgumentTests`, `VerdictTests`, new `UnlockTests`. U2, U3: asking it before every open |
| C5 (5) | `fired` confirmed. A pass also needs our client **seen at the start**, otherwise "gone" proves nothing | Evidence for row 0, Contracts | U1: `Record` (keys), new `ExitResult.swift`, new `ExitResultTests`. U2: the check in `note 0` |
| C6 (6) | Two identical devices without a location: acceptable. With C1 they give `interfaceUnclear` | Safety 1, Edge cases | U1: `GuardTests`, `GroupTests` |
| C7 (7) | A seize needs a proof from a **physical** keyboard, and is refused while another program holds any interface of the clicker's group | Safety 1 and 2, Edge cases, Run sheet | U1: `Device` (`heldByOther`), `Guard`; `Fakes`, `GuardTests`. U2: filling `heldByOther` from the registry |
| C8 (8) | `listen --mapped`; the tool reads the mapping back itself and refuses if flag and reality differ | Tool, Rows, Run sheet | U1: `Arguments`; `ArgumentTests`. U2: the reading |
| C9 (9) | U1's reacquire types confirmed, with a typed confirmation. The guard is asked, on a fresh registry reading, before every open and every retry | Contracts, Reacquire | U1: `Reacquire`; `ReacquireTests`. U2: the caller's duties |
| C10 (10) | Verdict readings confirmed, except row 4 without a witness: caveat, not `works` | Rows | U1: `Verdict`; `VerdictTests` |
| C11 (11) | No blank condition cells: rows 4 to 9 always show their routes. An empty table has 34 lines | Rows | U1: `ResultsTable`, `FINDINGS.md`; `VerdictTests` |
| C12 | Row 4: a silent witness also has to prove that it works **in this process** | Rows (witness) | U1: `Record` (keys), `Verdict`; `VerdictTests`. U3: the counting |
| C13 | Row 10 claimed that the tool sees which keyboard events were swallowed. It cannot; it compares totals | Rows | U3 |
| C14 | Decision rule: "row 3 passes as `user`" alone did not support "the plan stands". Every route now needs all its rows, for every clicker | Decision rule | U1: `FINDINGS.md` |
| C15 | A line with only unmeasured runs shows why | Rows | U1: `Verdict` (`Evidence.remarks`); `VerdictTests` |
| C16 | Reading `runs/<alias>.json` as root: no symlink, regular file, at most 64 KB; a file without interfaces means "learn again" | Safety 8 | U1: `Learning`; `LearningTests` (decoding). U2: opening the file |

## Changes after U1 round 2 (2026-12-22)

C17 to C19 close the gap named in round 2 of `agents/U1-report.md`: an exit run that nobody answered left an older pass in force. C4's sentence "if a later run fails, the lock is back" was not true for such a run; it is replaced.

| Tag | Change | Sections | Code and tests |
|---|---|---|---|
| C17 | An exit run logs its **start before it opens** the clicker. A line counts only if its **latest started run** is complete and passed; anything else locks | Safety 6, Evidence for row 0, Contracts | U1: `Record` (key `started`), `ExitResult.swift` (`exitRunState`), `Unlock.swift`; `ExitResultTests`, `UnlockTests` (one case turns round, see the tests). U2: writing the records in this order |
| C18 | "Latest run" means the run that **started** last, in the table, for `note` and for the lock. Today a late note on an old run makes that run the newest, because the row 0 tool result is written at the time of the note | Rows, Evidence for row 0 | U1: `Verdict.swift` (`Evidence`, `ownerNote`); `VerdictTests` |
| C19 | A refusal names each line, the run, the reason and the one command that settles it | Safety 6, Contracts | U1: `locked` returns reasons, `lockMessage`; `UnlockTests`. U2: printing it, exit 2 |
| C20 | The coder's choices, decided one by one (below) | – | None for U1. U3: always writes `keyboardLearned` when a witness runs |

**C20, "Choices the spec did not fix":**
1. `--exit` without `--seconds` runs 10 s, a longer value is a usage error: **confirmed**. It never reaches the lock.
2. Two matching clickers give `ambiguous`: **confirmed**. Every order of these checks refuses.
3. Clicker absent: `notConfirmed` for a press, `interfaceMissing` for a return: **confirmed**. The second one waits for the next arrival.
4. `learn` refuses `noKeyboardProof` and `virtualKeyboard`: **confirmed**, it follows from C7.
5. `keyboardLearned` above 0 makes row 4 not measured, whatever the witness or the owner saw: **confirmed**. The key press may have been the keyboard's.
6. The added names and the `ClickerKit.Confirmation` prefix in tests: **confirmed**.

## Changes after U2 (2026-12-22)

Answers to "Needs an answer before the live stage" in `agents/U2-report.md`; the point's number is in brackets.

| Tag | Change | Sections | Code and tests |
|---|---|---|---|
| C21 (1) | An **exit harness**: the real signals, timers, watchdog, typed input and wiring, with made-up devices, in a pseudo-terminal. It unlocks nothing | Tool, Exit harness, Units, Acceptance | U2 fix round: `Package.swift`; new target `Sources/SpikeRun/` with `SystemExits.swift` (moved) and `Run.swift` (the wiring and `readLines`, moved out of `Commands.swift`); new `Sources/exit-harness/`; `Commands.swift` |
| C22 (2) | The interface shape gets a digest of the report descriptor instead of the element list. **Correction:** our fact "the full `Elements` tree can be read" was checked with `ioreg`, not with the way the tool reads | API facts, Contracts, Learning, Edge cases | U2 fix round: `Device.swift`, `Registry.swift`, `Commands.swift` (`list`, `self-check`); `Fakes`, `GroupTests`, `GuardTests`, `LearningTests` |
| C23 (3) | Two limits confirmed: 60 s to prepare, shared only, then `--seconds`. The true maximum is a little over 6 minutes, and is now stated | Safety 5, Run sheet | U2 fix round: `CaptureSession.swift`, two messages only (below); `SessionTests` (one test) |
| C24 (4) | U3's exact edits in U2's files, and the tests that must stay green | Units (U3) | U3 |
| C25 | The coder's other choices, decided one by one (below) | – | None |

**C25, deviations and "Choices the spec did not fix":**
- New files `Outside.swift`, `Preflight.swift`, `World.swift`, and U2's edits in `Record.swift` and `FINDINGS.md`: **confirmed**; the first three belong to U2.
- An unsafe or oversized log is an error, not skipped: **confirmed**. It could hold the failed run that locks.
- 1. `exclusiveAccess` in row 3 is not measured, `notPrivileged` is `doesn't`: **confirmed**. The first says who holds the clicker, not what a seize can do. FINDINGS repeats the note for env `options` and `karabiner`.
- 2. Shared commands also refuse `ambiguous`, `interfaceMissing`, `interfaceUnclear`, `isYourKeyboard`: **confirmed**.
- 3. `listen` needs a readable mapping, so the clicker must be awake: **confirmed**, added to the run sheet.
- 4. Row 8 only after a pause of 60 s or if the clicker left the registry: **confirmed**.
- 5. Row 11 is `doesn't` if keys arrive but never the learned one: **confirmed**.
- 6. Actions mapped to `other` are printed, not counted: **confirmed**.
- 7. After the release the process has 5 s to finish its log: **confirmed**, nothing is open by then.
- 8. Five failed opens on return end the run: **confirmed**, that is C9.
- 9. Exit codes: **confirmed**.
- The seize waits until the pressed key is up: **confirmed**. A key seized while down would stay down for every other app.
- `access` stays forbidden to coders: **confirmed**. The stricter text was right.

## Changes after U3 (2026-12-22)

Answers to "Needs a decision before the live stage" in `agents/U3-report.md`; the point's number is in brackets. C26 and C27 are at the end of this file.

| Tag | Change | Sections | Code and tests (U3 fix round) |
|---|---|---|---|
| C28 (1) | `tap --swallow --exit stuck` blocks the **tap's own thread**, not the capture thread. The owner is warned first | Safety 7, Exit harness, U3 tests, Run sheet 11 | `CaptureSession.swift` (`block` takes the thread to block; the warning), `SpikeRun/Run.swift` (does it), `exit-harness` (`Cases.swift`, `Child.swift`), `SessionTests` |
| C29 (2) | A held Next that leaks makes row 10 `doesn't`. A run in which Next was never held is at most `works with caveat` | Rows, Decision rule, U3 tests, Run sheet 11 | `TapMatcher.swift` (two counts), `CaptureSession.swift` (`writeTap`), `Record.swift`, `Verdict.swift`, `TapMatcherTests`, `SessionTests`, `VerdictTests` |
| C30 (3) | The 20 ms count from the **event's timestamp**, not from when the callback starts. As built, waits can add up | Safety 9, U3 tests | `TapMatcher.swift` (`decide`, one line), `TapMatcherTests` |
| C31 (4) | A swallowing tap needs a yes from **two** silent checks. **Correction:** C24 named only one, and no document says that it is the right one | API facts, Units (C24 table), U3 tests, Acceptance, Not verified | `Commands.swift` (`hasAccessibility`), `Preflight.swift` (message only) |
| C32 | Two edits outside C24's table and the control-run choice (below) | Run sheet 5 | None |

**C28.** A callback that never returns is the one fault that holds the keys of **every** keyboard, so this is what the live run has to show. A stuck capture thread is already covered by `shared/stuck`, `seized-…/stuck` and the harness.
- Bound: the watchdog ends the process 1.75 to about 2.4 s after the thread gets stuck (2 s of silence from the last beat, which is up to 0.25 s old; then up to 0.1 s for the tick and 0.25 s for the log). Process death removes the tap (reasoned, live). The owner is told "up to about 3 seconds".
- The system also disables a tap that does not answer (`kCGEventTapDisabledByTimeout`, header), but **neither the header nor Apple's page gives the time**. So it may come sooner or later than our watchdog, and we do not count on it. If it comes first, keys work again earlier; the stuck thread cannot report it, and the run still ends by the watchdog.
- Whether held keys arrive afterwards or are lost is unknown (live). The mouse is not in the tap's event mask, so it should go on working (reasoned).
- Before the tap is created the tool prints: "In a moment no keyboard will work for up to about 3 seconds. Do not type. The mouse works. The run ends by itself."
- The harness case `stuck-tap` is now triggered by `--exit stuck` itself, so it runs the same code as the live command. Its separate fault `blockTap` goes.

**C29.** A leak is a leak: during a talk, a held Next would move the slides in the front app.
- The current `repeats` cannot decide it: it also counts a key held on the **laptop**, which must pass. New count `heldLeaks`: a repeat of a key whose last down was swallowed. At most one per hold, because from then on the key counts as seen. `repeats` stays, as information.
- `heldLeaks` > 0: row 10 is `doesn't`, note "N times a held key reached other apps". This is checked before the totals.
- New number `longestHoldMs`: the longest time from down to up of a learned key by the clicker's reports. Below 2000, or missing, a passing row 10 is `works with caveat`, note "Next was not held for 2 s".
- The tap itself does not change: a repeat still passes. Swallowing it would mean guessing whose key is held. If `heldLeaks` is the **only** reason for `doesn't`, FINDINGS says so: route B then fails as built here, and a rule for repeats would be a new design question for M3, not proven impossible.

**C30.** Read in the code: the callback waits only with `--swallow`, only for a learned key, only for an event that is no repeat, has a clear timestamp and has no report within 50 ms. The witness and the listen-only tap never wait. A key of the proven keyboard waits only until its own report comes. The full 20 ms is reached by a learned key from a device we do not listen to, such as a second keyboard or a program.
- **What is wrong:** the deadline is "now + 20 ms", taken when the callback starts. Callbacks run one after the other, so several such events in a row each wait 20 ms, and all keys behind them wait too.
- **Fix:** the deadline is the earlier of now and the event's timestamp, plus 20 ms. An event that already waited in the queue uses up its time there. Then our waiting holds back **no** event, learned or not, for more than 20 ms after its own timestamp, however many come (reasoned: events come in the order of their timestamps). An event that is already late is still matched with a report that is there; it only does not wait.

**C31.** What the sources say:
- Headers: `CGPreflightPostEventAccess` and `CGPreflightListenEventAccess` check "whether the current process already has" access; the `CGRequest…` pair is "potentially prompting". `AXIsProcessTrustedWithOptions` prompts only if `kAXTrustedCheckOptionPrompt` is set; `AXIsProcessTrusted()` takes no options and mentions no prompt.
- Apple (WWDC19, 701): `IOHIDCheckAccess` checks without a prompt. A tap that modifies events "requires authorization for accessibility features".
- Source: `IOHIDCheckAccess(kIOHIDRequestTypePostEvent)` asks about **posting** events, a permission of its own, not about Accessibility.
- Reported (forum threads 744440, 758554, 129383; search summaries only, the pages could not be opened): Apple's support engineer names the listen and post checks for taps; another answer names `AXIsProcessTrusted()`; and one report has the two disagree on macOS 15.

No document says which of the two decides for a discarding tap. So `hasAccessibility` is true only if **both** `IOHIDCheckAccess(kIOHIDRequestTypePostEvent)` is granted **and** `AXIsProcessTrusted()` is true, besides Input Monitoring as before. A wrong no costs only a refused run (exit 3); the message names the check that said no. A wrong yes from both is still possible: a dialog appears, creation fails and the run ends with everything closed. Never used: `AXIsProcessTrustedWithOptions`, `CGRequestPostEventAccess`, `CGRequestListenEventAccess`.

**C32.**
- `handle` passes key ups to `count`: **confirmed**. The rule needs them, and below the matcher `count` still looks at downs only.
- `devicesChanged` ends a swallowing run when the clicker leaves: **confirmed**. It is C24's own rule; the file table had left it out.
- `listen` leaves out `witness` if the laptop sent a learned key: **confirmed**. Row 4 then has no control run, so step 5 has to be repeated.

## Goal and non-goals

Goal: per clicker, a pass/fail table; and for M3, the capture route, with evidence.

Non-goals: `PresenterInput` (M3), a privileged helper, debounce (only measured here), battery status, settings. No code is shared with `Packages/`.

## Current behaviour

No input code exists. The pattern is `Spikes/output-window` on `spike/s4-capture`; this spike is self-contained and **copies** from it (read with `git show`, do not check out): `ExitGuard`, `TimeLimit`, `SignalRules` (`OutputWindowKit/Exits.swift`), the signal and timer parts of `output-spike/SystemExits.swift` without the hot key, and the record and table approach.

## Facts about the APIs

| Topic | Fact | Label |
|---|---|---|
| `IOHIDManagerOpen` | "Will open both current and **future** devices". With the seize option, exclusive access to **all** matching devices. Never used here | header, Apple |
| `kIOHIDManagerOptionIndependentDevices` | Open, close, queue and callbacks are not passed on to the devices | header |
| Discovery without opening | With an independent manager that is never opened, matching callbacks arrive (11 vendor-page devices on this Mac) | probe |
| Listing | Vendor, product, transport, usages, `Built-In`, location and `ReportDescriptor` can be read from the I/O Registry, one property at a time, for keyboards and mice, without opening anything and without a prompt. The descriptor was there for all 22 interfaces of this Mac | probe |
| `Elements` depends on how it is read **[C22]** | Read as a single property it is a flat list of top-level collections and reports, without keys (keyboard: 13 entries). Only a read of **all** properties at once, as `ioreg` does, gives the nested tree with the keys (the same keyboard: 298). That also reads the serial number, so the tool does not do it | probe |
| **Reading elements through IOHIDDevice prompts** | `IOHIDDeviceOpen` **and** `IOHIDDeviceCopyMatchingElements` open a connection, which calls `IOHIDRequestAccess` if the device has `RequiresTCCAuthorization` (keyboards, mice, touchpads). So `list` must use the registry only | source |
| Implicit prompt | Without an earlier request "the request will be made on the process's behalf in IOHIDManagerOpen/IOHIDDeviceOpen" | header |
| `IOHIDCheckAccess` | Checks "without triggering the approval prompt" (WWDC19, session 701). `IOHIDRequestAccess` prompts. Values: granted, denied, unknown | Apple, header |
| Seize | "Will prevent the system and other clients from receiving events" | header |
| Already seized by another | Open returns `kIOReturnExclusiveAccess` (0xe00002c5), **but the client stays attached** and gets events once the other lets go. Close it at once | source |
| Release at process exit | `clientDied` → `clientClose` → `terminate` → `close`, and `handleClose` clears the seize | source; live (row 0) |
| Seeing a seize from outside | Under the device, each `IOHIDLibUserClient` shows `IOUserClientCreator` ("pid N, name") and `DebugState` with `ClientOptions` and `ClientOpened`. A second process can check that ours is gone | probe (keys exist); live (seize value 1) |
| Timestamps | "OS AbsoluteTime": mach ticks, 125/3 ns each on this Mac. Taken when the report reaches the kernel, so **radio and clicker delay are not included** | header, probe; second part reasoned |
| Transport | "USB", "Bluetooth", "BluetoothLowEnergy", also "FIFO", "SPI", "Virtual" and others. Here the built-in keyboard and trackpad are `FIFO` with `Built-In` = 1; on external devices the key is **absent**, not 0 | header, probe |
| Counting keyboards misleads | One gaming mouse here shows three interfaces, **two with primary usage keyboard** | probe |
| Tap options | `listenOnly` or `defaultTap` (can discard). HID-level taps are root only; use the session tap | header, Apple |
| Tap permission | Listen-only: Input Monitoring. Modifying: Accessibility. **Creating a tap without permission returns nil and shows a dialog** (WWDC19, 701). Which silent check matches a modifying tap is not documented: we ask two **[C31]** | Apple |
| Tap disabled | "If a tap becomes unresponsive or a user requests taps be disabled", the callback gets `kCGEventTapDisabledByTimeout` / `…ByUserInput`; it can be re-enabled. The timeout's length is not documented, neither there nor on Apple's page for the event type (fetched 2026-12-22) **[C28]** | header, Apple |
| Tap removal | "Releasing the CFMachPortRef will release the tap". At process death the port goes too | header; second part reasoned, live |
| Does a CGEvent name its device? | No field for it: there is keyboard type, source process, user data and state id. Keyboard type is a type, not an identity | header |
| CoreHID | Every declaration is macOS 15+. `seizeDevice()`: freed only when the client is deinitialised; errors include `notPrivileged`, `exclusiveAccess`. The page says nothing about root | header, Apple |

### CoreHID or IOKit

| | IOKit HID | CoreHID |
|---|---|---|
| Availability | 14 | 15 |
| Swift 6 | C callbacks, manual queue and cancel | Actor and async streams |
| Release of a seize | Explicit `IOHIDDeviceClose` | Only by dropping the client |
| Seized by someone else | Error code | `deviceSeized` / `deviceUnseized` notifications |
| Keyboard seize without root | No (source, Apple) | **Not verified**; probably the same kernel rule |

**Recommendation: IOKit only, and no CoreHID path now.** Only one CoreHID answer could change a decision: does it seize a keyboard without root? If live row 3 confirms the root rule, add a 30-line attempt as follow-up U4, behind `#available(macOS 15, *)` and the same guard.

## Design

### Tool

Package `Spikes/clicker-capture`: tools version 6.0, Swift 6 mode, `.macOS(.v14)`, Swift Testing, no dependencies.

```
Sources/ClickerKit/       logic; Foundation only, no IOKit
Sources/SpikeRun/         [C21] real signals, timers, typed input, wiring of a run; no IOKit
Sources/clicker-spike/    IOKit, CoreGraphics; as thin as possible
Sources/exit-harness/     [C21] the same run with made-up devices; no IOKit
Tests/ClickerKitTests/
FINDINGS.md   .gitignore (runs/)
```

| Command | Does | Opens a device |
|---|---|---|
| `list [--elements]` | Groups, interfaces, transport, usages, other clients, and the guard's answer for each | No (registry) |
| `self-check` | Guard against every real device; signal handling read back; time limit bounds; "devices opened by this process: 0" | No |
| `access [--ask]` | Prints Input Monitoring state; `--ask` requests it | No, `--ask` prompts |
| `learn <alias>` | Keyboard proof, then Next ×3, Previous ×3, Black ×3 (`skip` allowed), then optionally hold Next for 2 s. Writes `runs/<alias>.json` | Shared |
| `exits <alias> --exit time\|control-c\|terminate\|hangup\|stuck\|crash` | Proves an exit while the clicker is open **shared** | Shared |
| `listen <alias> [--mapped]` | Prints actions; control run for the witness. `--mapped`: row 11 **[C8]** | Shared |
| `seize <alias> [--exit time\|stuck\|control-c\|hangup]` | Seizes, prints actions, re-seizes after a reconnect. With `--exit`: proves that exit under seize, row 0 only **[C4]** | **Exclusive** |
| `tap <alias> [--swallow [--exit time\|stuck]]` | Listen-only tap; with `--swallow`, the fallback **[C4]** | Shared, plus tap |
| `note <row> [--run id] yes\|no [--pressed N] ["text"]` | The owner's answer for one run; for row 0 also checks from outside that the run's process, client and tap are gone **[C5]** | No |
| `table` | Results table | No |

`latency` is not a command: every `listen`, `seize` and `tap` run records it. Common options: `--seconds N`, `--env none|options|karabiner` (default `none`; a label for the condition, checked by the owner). Aliases are `C1`, `C2`….
Exit codes: 0 done, 1 failed, 2 usage or refused, 3 permission missing. Without permission every opening command exits 3 **before** the first open, so only `access --ask` can prompt.

### Safety: the tool cannot take the keyboard away

**1. Guard** (`mayCapture`, pure, checked before **every** seize or swallowing tap, including each re-seize). The registry is read again for each check. A *group* is all interfaces with the same vendor, product, transport and location: one physical thing. Product names are shown but never used. Refuse if:

| Refusal | Rule |
|---|---|
| `builtIn` | Any interface of the group has `Built-In` set |
| `transport` | Not USB, Bluetooth or BluetoothLowEnergy (compare without spaces or case). Covers FIFO, SPI, Virtual (Karabiner's device), missing |
| `touchpad` | Any interface has usage Digitizer/TouchPad (0x0D/0x05) |
| `pointerOnly` | **[C1]** An interface that sent a learned press has primary usage Mouse or Pointer, or a learned chord is on the Button page |
| `noKeyboardProof` | No proven keyboard in this run, or it is no longer present |
| `virtualKeyboard` | **[C7]** The proven keyboard is not physical: neither `Built-In` nor on USB, Bluetooth or BluetoothLowEnergy |
| `isYourKeyboard` | The proven keyboard is in this group. **This is the shared-dongle rule** (Unifying, Bolt): one receiver, one group |
| `heldByOther` | **[C7]** Another process has an exclusive open on any interface of the group |
| `notConfirmed` | The clicker was not pressed in this run, or the press came from an interface that sent no learned press |
| `interfaceMissing` | **[C1]** An interface that sent a learned press is not there |
| `interfaceUnclear` | **[C1]** Two interfaces of the group have the shape of one that sent a learned press |
| `ambiguous` | More than one group matches the learned profile |

**[C6]** Two identical devices without a location fall into one group. That is acceptable: `ambiguous` cannot fire, but each shape is then there twice, so `interfaceUnclear` does. The proven keyboard stays protected because it can only be in the merged group (`isYourKeyboard`) or in another one, which is never opened exclusively.

**[C7] Why two rules for Karabiner.** Karabiner holds the physical keyboards and types through a virtual one, so the proof names the virtual one and says nothing about a keyboard behind the clicker's receiver. `virtualKeyboard` stops every seize in that state. It relies on the transport the virtual device states, which another program chooses, so `heldByOther` checks the point itself: if a keyboard on the receiver types only through a virtual device, somebody holds the receiver. The marker is an `IOHIDLibUserClient` of another process with `ClientOptions` bit 0 set; an open client whose options cannot be read counts as held. A holder that uses no such client is not seen here, but then the kernel answers `exclusiveAccess` and does not give us the seize (source).

**2. Keyboard proof.** Every `learn`, `exits`, `listen`, `seize` and `tap` starts with: "Type `go` and press Return on the keyboard you will keep." The tool has all keyboards open **shared** and records which **group** sent G, O, Return, never any other key. Exactly one group must match. **[C7]** `learn`, `seize` and `tap --swallow` need a physical keyboard; `exits`, `listen` and the listen-only `tap` open shared only and accept a virtual one. This replaces counting keyboards, which the mouse above would fool. Then: "Press Next on the clicker once" (`notConfirmed`). Then everything except the clicker and the proven keyboard is closed.

**3. The proven keyboard is watched.** If it disappears, everything is released at once (`keyboardLost`).

**4. Smallest scope.** Only `IOHIDDeviceOpen` on single devices; `IOHIDManagerOpen` is never called. **[C1]** Only interfaces that sent a learned or hold press are seized, **all of them or none**: if one open fails, the others are closed. The clicker's other interfaces are listed as "not captured"; that an interface *declares* a learned usage is not a reason to seize it. A shared open never carries the seize option.

**5. Time limit.** Default 60 s, allowed 5–300 s, no way to turn it off. The larger of wall clock and steady clock counts. A seize or `--swallow` is limited to **10 s** until its own exits are proven (next point); a longer `--seconds` is then refused, not shortened. Seconds left are printed every 10 s.

**[C23] The true total.** Two limits, one after the other:
1. *Preparation*: 60 s for the keyboard proof and the first press. **Shared opens only**; nothing is seized or swallowed. It cannot be extended.
2. *The run*: `--seconds`. It starts **before** the clicker is opened for the run, and works once. Every exclusive open, and every swallowing tap, lies inside it.

At its end the release normally takes milliseconds; if it hangs, the process is ended after 1 to 2 s, and the kernel releases. So: held exclusively for at most `--seconds` + 2 s, 302 s at most; a run lasts at most 60 + `--seconds` + 7 s, just over 6 minutes. The tool says "You have 60 s" with the first prompt, and "Open … for N s" when the second limit starts.

**6. Prove the exits first [C4].** Pure function `locked`, asked before the first open. **[C17]** A line is "proven" only if its **latest started run** is `passed` (table below). An older pass never counts once a newer run has started.

| To run | These lines of row 0 must be proven |
|---|---|
| `learn`, `exits`, `listen`, `tap` without `--swallow` | None: shared opens only |
| `seize`, `tap --swallow`, up to 10 s, with or without `--exit` | All six `shared/…`: `time`, `control-c`, `terminate`, `hangup`, `stuck`, `crash`. They prove the tool's own exit code, so any clicker, transport and env will do. **[C17]** But every condition in which such a line was ever started must have a passed latest run |
| `seize` over 10 s as the user | The above, and `seized-user/` `time`, `stuck`, `control-c`, `hangup` for **this** clicker, transport and env |
| `seize` over 10 s as root | The above six, and `seized-root/` `time`, `stuck`, `control-c`, `hangup` for this clicker, transport and env. `seized-user` lines do not count: with `sudo` the signals take another way |
| `tap --swallow` over 10 s | The above six, and `tap/time`, `tap/stuck` for this clicker, transport and env |

`--exit` runs are always limited to 10 s. After a change to the exit code, start with an empty `runs/`.

**State of an exit run [C17].** The first match counts:

| State | The run's records | Seen by | Way out |
|---|---|---|---|
| `failed` | Tool result false, or the owner said `no` | Tool or owner | Run it again. If it fails again, stop and report |
| `noEnd` | Started, but no record of how it ended: killed, hung, or still running | Tool | Wait until it has ended, run it again |
| `notMeasured` | Our client was never seen, or the run ended for a reason that is no exit | Tool | Run it again |
| `noAnswer` | Started, seen and ended, but no tool result from `note 0` or no owner's answer | Tool | `note 0`, once |
| `passed` | Seen at the start, the named exit fired, nothing left (`note 0`), owner said `yes` | Tool and owner | – |

What the tool sees alone: which exit fired, that its client was there, that process, client and tap are gone. What only the owner adds: it ended **when it should**, and the clicker works in TextEdit again. So a run needs one note, and `noEnd` and `notMeasured` need none.

A run that the guard refuses, or that stops before the start record, held nothing and changes no line. Runs without `--exit` are no evidence for a named exit; if one is still holding the clicker, `heldByOther` stops the next. Order is by the Mac's clock: do not set it back between runs.

**What a refusal prints [C19]**, one block per line, for example:

```
refused: these exits are not proven by their latest run
  shared/stuck      C1/USB/none  run <id>: no answer yet. Did it end as it should?
                    clicker-spike note 0 --run <id> yes|no
  seized-root/time  C1/USB/none  run <id>: did not log how it ended. Wait until it has ended, then:
                    sudo clicker-spike seize C1 --exit time
  shared/hangup     never run:
                    clicker-spike exits C1 --exit hangup
```

**7. Exits.**

| Exit | How |
|---|---|
| Time, Control-C, terminate, hang-up | `ExitGuard`: SIGINT, SIGTERM, SIGHUP on a background queue. Close devices, disable and release the tap, log, exit |
| Main, HID or tap thread stuck | Each beats every 250 ms. A background timer calls `_exit` if one is silent for 2 s, or if release takes more than 1 s. **[C28]** `--exit stuck` blocks the capture thread, but with `tap --swallow` the tap's own thread: then no keyboard works for up to about 2.4 s |
| Crash, Control-\\ | SIGQUIT, SIGABRT, SIGTRAP, SIGILL, SIGSEGV, SIGBUS, SIGFPE set to `SIG_DFL` first thing in `main`. Otherwise Swift's crash reporter holds the process, and the seize, for 30 s (found in S4) |
| Control-Z | SIGTSTP, SIGTTIN, SIGTTOU ignored: a stopped process would keep its seize |

The last resort is always process death; the kernel then releases the seize. The mouse is never captured, so the Terminal window can always be closed.

**8. Root.** Only `seize` may run under `sudo`; every other command refuses as root. The guard is the same: as root the system would also allow seizing the owner's keyboard. Log files are given back to the owner (`fchown` to `SUDO_UID`, opened with `O_NOFOLLOW`). **[C16]** The profile is read the same way: no symlink, a regular file, at most 64 KB. It is input, not permission: the guard decides anew.

**9. Tap rules.** `tap` is listen-only by default. With `--swallow` an event is discarded only if **all** hold: key down or up; its key code belongs to a learned usage; no modifier beyond the learned ones; and an unused press or release of that usage from the clicker arrived within 50 ms of the event's timestamp. If the HID report has not come yet, the callback waits until at most 20 ms after the event's timestamp **[C30]**, then **lets the event through**. System repeats never wait and always pass **[C29]**. In doubt it always passes on. When the system disables the tap, the tool never re-enables it: it logs the reason and ends.

### Contracts (ClickerKit)

```swift
public struct Usage: Hashable, Codable, Sendable { public let page, id: UInt32 }
public struct Interface: Equatable, Sendable {
  public let registryID: UInt64; public let vendor, product, location: Int?; public let transport: String?
  public let builtIn, heldByOther: Bool; public let primary: Usage?; public let usages: [Usage]; public let elements: [Usage]
  public let descriptor: String?; public let name: String? }                  // [C22] SHA-256 of ReportDescriptor, hex; nil = not readable
public struct GroupKey: Hashable, Codable, Sendable { public let vendor, product, location: Int?; public let transport: String? }
public func groups(_ all: [Interface]) -> [GroupKey: [Interface]]
public struct InterfaceShape: Hashable, Codable, Sendable {                 // [C1] survives a replug; no registry id, no location
  public let primary: Usage?; public let usages: Set<Usage>; public let descriptor: String?; public init(of: Interface) }   // [C22]

public struct KeyEvent: Equatable, Sendable { public let interface: UInt64; public let usage: Usage; public let value: Int; public let ticks: UInt64 }
public enum Edge: String, Codable, Sendable { case down, up }
public struct KeyDecoder { public mutating func decode(_ e: KeyEvent) -> (Chord, Edge)? }   // tracks modifiers and held keys
public struct Chord: Hashable, Codable, Sendable { public let usage: Usage; public let modifiers: Set<UInt32> }

public enum Action: String, Codable, Sendable { case next, previous, black, other }
public struct Profile: Codable, Sendable { public let alias: String; public let vendor, product: Int?; public let transport: String?
  public let mapping: [Chord: Action]; public let holdNext: [Chord]
  public let senders: Set<InterfaceShape> }                                 // [C1] every interface that sent a press; never empty
public struct Press: Equatable, Sendable { public let interface: UInt64; public let chord: Chord }   // [C1] a key down
public enum LearnProblem: Error, Equatable { case nothingPressed, twoDevices, sameKey(Action, Action), refused(Refusal) }
public func learn(_ presses: [Action: [Press]], hold: [Press], proof: GroupKey, all: [Interface], alias: String) throws(LearnProblem) -> Profile   // [C1-C3]
public func suggestion(for: Chord) -> Action?

public func keyboardProof(_ typed: [(GroupKey, Usage)]) -> GroupKey?       // nil unless exactly one group typed G, O, Return
public enum Confirmation: Equatable, Sendable { case pressed(by: UInt64), returned(InterfaceShape) }   // [C9] `returned` only from reacquire
public func mayCapture(profile: Profile, all: [Interface], proof: GroupKey?, confirmed: Confirmation?) throws(Refusal) -> [Interface]
public enum ExitRunState: Equatable, Sendable { case failed, noEnd, notMeasured, noAnswer, passed }        // [C17]
public func exitRunState(_ run: [Record]) -> ExitRunState                                                // the row 0 records of one run
public struct Lock: Equatable, Sendable { public let route: String; public let condition: Condition?; public let run: String?; public let state: ExitRunState? }   // [C19] nil = never run
public func locked(_ command: Command, asRoot: Bool, clicker: String, transport: String, records: [Record]) -> [Lock]   // [C4, C17] empty = go
public func lockMessage(_ locks: [Lock], alias: String) -> String                                        // [C19]
public func exitResult(expected: Exit, fired: Exit?, endedOtherwise: Bool, seenAtStart: Bool, stillThere: Bool) -> Bool?   // [C5]
public struct TapMatcher { public mutating func hid(_: Chord, _: Edge, at: Double); public mutating func event(keyCode: Int, _: Edge, modifiers: Set<UInt32>, at: Double) -> TapDecision }
public enum TapDecision: Equatable, Sendable { case swallow, pass, wait }   // wait → after 20 ms: pass
public enum Reacquire: Equatable, Sendable { case held, lost(failures: Int), found(failures: Int), notReseized }   // [C9]
public enum Arrival: Sendable { case removed, arrived(profile: Profile, all: [Interface], proof: GroupKey?, confirmed: InterfaceShape), opened, openFailed }
public struct ReacquireStep: Equatable, Sendable { public let state: Reacquire; public let open: [Interface]; public let retryAfterMs: Int?; public let refusal: Refusal? }
public func reacquire(_: Reacquire, _: Arrival) -> ReacquireStep
public struct Condition: Hashable, Codable, Sendable { public let clicker, transport, route, env: String }   // "C1/USB/root/none"
public func verdict(row: String, condition: Condition, records: [Record]) -> Verdict     // as in S4
```

JSON: `mapping` is stored as an array of pairs. `Record` as in S4: one JSON line with time, row, run id, condition, `Bool?` tool result, `Bool?` owner result, `Exit?` fired **[C5]**, numbers, note. Never logged: serial number, `PhysicalDeviceUniqueID`, Bluetooth address, or any key that is not from the clicker. The tool does not read the first three at all.

**Raw values to actions**
- Non-zero value = down, zero = up. A second down without an up is a repeat: counted, no action. Actions fire on **down**.
- Ignore keyboard usages 0–3 (none and error codes) and 0xFFFFFFFF. Usages 0xE0–0xE7 are modifiers and part of the chord, never an action. Whether array fields deliver 0xFFFFFFFF or the usage as the value is live; the lines that `learn` prints show it **[C22]**.
- Suggested meaning (used only as a hint when learning; the owner's press decides):

| Page | Usage → action |
|---|---|
| Keyboard 0x07 | PageDown 4E, Right 4F, Down 51, Space 2C, Return 28 → next. PageUp 4B, Left 50, Up 52 → previous. B 05, Period 37 → black. F5 3E, Escape 29, Tab 2B → other |
| Consumer 0x0C | Next track B5, Volume up E9, Forward 225 → next. Previous track B6, Volume down EA, Back 224 → previous. Play/Pause CD, Home 223 → other |

- Key codes for the tap: PageUp 74, PageDown 79, Left 7B, Right 7C, Down 7D, Up 7E, B 0B, Period 2F, F5 60, Escape 35, Tab 30, Space 31, Return 24 (all hex, header). Consumer usages have none, so the fallback cannot swallow media keys: `tap` says so and the row is `doesn't`.

**Learning.** Three presses per button from one group. A button that alternates (F5, then Escape) gets all its chords. The same chord on two buttons is an error that names both. The proven keyboard's presses are ignored.
- **[C1]** Each press carries the registry id of the interface that sent it. `learn` looks it up in `all` and stores its shape: primary usage, set of top-level usages, digest of the report descriptor **[C22]**. Vendor, product and transport are in the profile; the location is not, because another port changes it. A press from an id that is not in `all` is `refused(.interfaceMissing)`; two interfaces of the group with that shape are `refused(.interfaceUnclear)`. That a device describes itself the same way after a reconnect is reasoned; if not, the answer is `interfaceMissing`, never a wrong seize.
- **[C2]** `hold` holds the downs sent while Next is held. Next's own chords are dropped. Any other chord goes into `holdNext`. If it is also Previous's or Black's it **keeps that button's action**, since the two cannot be told apart, and the row 2 record's note says so; otherwise it maps to `other`. Interfaces that sent hold presses are senders too, or their keys would reach other apps.

- **[C22]** The descriptor is what the device itself says about its keys, so two interfaces that differ only in their keys now differ in shape. `Registry.swift` reads it as a single property and hashes it there; the kit sees only the digest. Without a descriptor the shape is coarser, and two such interfaces are `interfaceUnclear`: a refusal. A profile stored with the old shape does not decode: "learn again". No code asks an `IOHIDDevice` for its elements, **also not after the permission is granted**: nothing needs it, and the keys show themselves when they are pressed. `list --elements` therefore shows collections and the digest's first 8 characters; how array fields behave is seen in the lines `learn` prints.

**Reacquire [C9].** `held → lost` (a captured interface removed; the caller closes the others) `→ found` (the guard passed; opening) `→ held`. A failed open goes back to `lost` and is tried again after 200 ms; the fifth failure is `notReseized`, which is final for the run. A guard refusal stays in `lost` and waits for the next arrival, so a clicker whose second interface comes later is `interfaceMissing` first and opened when complete. The time limit runs on.

The guard is asked inside `reacquire` for **every** `arrived`, retries included, and `open` is filled only then. The caller must: read the registry anew for each `arrived`; open only the interfaces of the step; report `opened` only if all opened, otherwise close them all and report `openFailed`; close at once anything that finishes opening in another state than `found`. The proof stays valid while the proven keyboard is present. The press is not repeated: `returned` carries the shape of the interface that was pressed, which must be one of the senders. For the first seize the session itself checks that the press was a chord of Next.

**Queues.** Opened devices use one serial dispatch queue (`IOHIDDeviceSetDispatchQueue`, activate; on release `IOHIDDeviceClose`, cancel, and drop the reference only in the cancel handler, as the header demands). The tap has its own thread and run loop. Discovery uses an independent `IOHIDManager` that is never opened.

### Exit harness [C21]

**Why.** The tests replace signals, timers and threads with fakes, and `self-check` only reads settings back. A closure on the wrong queue would have ended the tool at the first typed line, and no check could have shown it. The harness runs what will run live, except the devices.

**Structure.** `Run.swift` in `SpikeRun` holds everything `runCapture` does after `preflight`: `SystemExits`, the session, ticks, typed input, `done`, `dispatchMain`. It takes the registry, the opener, the log and `mappingSet` as arguments. `clicker-spike` passes the real ones, `exit-harness` made-up ones. There is one copy of the wiring; `exit-harness` must not have its own. `SpikeRun` and `exit-harness` never import IOKit, CoreGraphics or ApplicationServices, and `exit-harness` does not depend on `clicker-spike`, so it **cannot** open a device, create a tap or ask for a permission.

**Use.** `exit-harness` without arguments runs every case one after the other, prints one line each, and exits 0 only if all are as expected. For each case it starts itself as a child:
- in its own pseudo-terminal (`openpty`; `posix_spawn` with `POSIX_SPAWN_SETSID`; the child first takes the terminal with `TIOCSCTTY`). This is necessary: Control-C, Control-\\, Control-Z and hang-up are then real, and Swift's crash reporter appears only in a terminal;
- the parent keeps reading the terminal, otherwise a full buffer blocks the child;
- after 20 s it kills the child's **process group**, which includes a crash reporter, and the case has failed. It never signals any other process.

A probe on macOS 26.7 confirmed the method for Control-C, Control-\\, Control-Z, hang-up, terminate and a trap, with and without the crash reporter.

The child's made-up registry has a laptop keyboard and a clicker. Its opener notes each open and close in a file, "types" G, O, Return, and presses Next. The log goes to a new temporary folder, never to `runs/`; the harness has no option for another folder, so it cannot unlock anything. Records that `preflight` needs for a seize exist only in the child's memory.

| Case | Trigger | Expected |
|---|---|---|
| `time` | None, `--seconds 5` | Ends 5 to 6 s after the run began; `fired: time`; every open closed |
| `control-c`, `terminate`, `hangup` | Byte 0x03; SIGTERM; terminal closed | Ends within 1 s; that exit fired; every open closed |
| the same three, during the keyboard proof | As above, before the first press | Ends within 1 s; everything closed; no row 0 record |
| `stuck-capture` | `--exit stuck` | Forced end: exit code 1, 2 to 4 s after it got stuck; `fired: stuck` |
| `stuck-main` | The main thread is blocked | The same, and `stuck` logged |
| `stuck-tap` | **[C28]** `tap --swallow --exit stuck`: the tap's thread is blocked | Forced end 2.7 to 5 s from the open (it gets stuck 1 s after the open, as in C26); `fired: stuck` |
| `stuck-close` | The opener never returns from close | Forced end 1 to 2 s after the request |
| `crash` | `--exit crash` | Ended by SIGABRT within 1 s; `fired: crash` logged; no "Press space" |
| `trap` | A Swift runtime trap on the capture queue | Ended by a signal within 1 s; no "Press space" |
| `control-backslash` | Byte 0x1C | Ended by SIGQUIT within 1 s; no "Press space" |
| `control-z` | Byte 0x1A | Goes on, and ends by its time limit |
| `typed-proof`, `typed-skip` | `go` and Return typed during the proof; `skip` while learning | No trap; `skip` moves on to the next step; at the end the typed text is not left in the terminal's input |
| `return` | The clicker leaves the registry and comes back | Closed, then opened again; the time limit still ends the run |
| `reporter` (control) | As `trap`, but the child leaves the crash signals as they were | "Press space" **is** seen; the parent then kills it. If it is not seen, the other "no Press space" lines prove nothing and the harness says so |

`time`, `control-c` and `stuck-capture` run for `exits` (shared) and for `seize` (made-up exclusive opens).

**What it does not prove:** that the kernel releases a real seize, that real HID callbacks arrive on the right queue, anything about `sudo`, or anything on macOS 14 and 15. **It unlocks nothing.** The owner's runs of `exits` and `seize --exit` with the real clicker still gate every seize (C4, C17). It is a condition for starting the live stage, and it is repeated after every change to the exit code, `SpikeRun` or `CaptureSession.swift`.

### Rows, evidence, verdict

One table line per row **and condition**. Conditions are `clicker/transport/route/env`, with route `user`, `root`, `tap`, `mapping` or `shared`, and in row 0 the routes below. The rules of S4 apply: the latest run **with a tool result** counts; an unmeasured run never replaces a result; older opposite results are mentioned; a result under one condition never changes another line; the owner's note belongs to one run. **[C18]** "Latest" is the run that started last: a run's time is that of its first record, never that of a note or of a tool result that `note` wrote.

**[C4, C11] Lines always shown, `not run` until measured** (34 in an empty table, no blank condition):

| Row | Routes |
|---|---|
| 0 | `shared/` with the six exits; `seized-user/` and `seized-root/` with `time`, `stuck`, `control-c`, `hangup`; `tap/time`, `tap/stuck` |
| 1, 2, 8 | `shared` |
| 3, 4, 5, 6, 9 | `user`, `root` |
| 7 | `shared`, `user`, `root` |
| 10 | `tap` |
| 11 | `mapping` |

**[C15]** A line with only unmeasured runs stays `not run`, and its note says "last run gave no result: …" with that run's note, for example `heldByOther`.

**Evidence for row 0 [C5, C17].** An exit run writes up to three records without a tool result:
1. `started`, after the guard and the owner's press, **before** the open that the exit is about (for `tap/…` before the tap is created). If it cannot be written, nothing is opened (exit 1). The tool also prints the `note` command for this run now, because after `crash` it no longer can.
2. `seenAtStart`: its own client is under the device (for `seized-…` with option bit 0, after a successful open; for `tap/…` its tap is in the tap list).
3. The end: `fired`, before releasing, or `endedOtherwise`. `crash` logs it just before the deliberate abort, for `stuck` the watchdog logs it. If the release then hangs, the watchdog adds `stuck`, and the later record counts.

`note 0`, a new process, then checks that the process is gone and no client or tap of its pid (part of the run id) is left, and writes the tool result, followed by the owner's answer:
- not measured, if our client was not seen at the start, or the run ended for another reason, such as a lost keyboard;
- true, if the exit that fired is the named one and nothing is left;
- false otherwise, also if no exit was logged at all.

**[C17]** The table keeps showing an older result when the latest run is `noEnd`, `notMeasured` or `noAnswer`, as for every row. Its note then gives the reason and adds "unlocks nothing": the table reports what was observed, the lock asks whether that is still current.

| Row | Question | Tool measures | Owner judges |
|---|---|---|---|
| 0 | Exits, one line each | The named exit fired; from a new process, nothing of ours is left (above) | It ended when it should; the clicker works in TextEdit again |
| 1 | Identity | Vendor, product, transport, interfaces, usages | It is this clicker, on this connection |
| 2 | Learn | Profile without error | Buttons named correctly |
| 3 | Seize | Open result and code, **for `user` and for `root`**; our client visible with option bit 0, open and not marked as seized by another | – (tool only). A guard refusal is not a result |
| 4 | Other apps get nothing | ≥ 10 presses by HID, 0 seen by a witness that works (below) | Nothing moved in TextEdit or Finder |
| 5 | Laptop keyboard unaffected | Key downs from the proven keyboard during the run > 0 (a count only) | The typed sentence is complete |
| 6 | Actions correct | Counted actions; equals `--pressed N`. **[C10]** Without `--pressed`: `look at the screen` | Each press gave the right action, once |
| 7 | Latency | Median, p95, maximum of callback − timestamp; interval between double fires under 250 ms | – (tool only): `works` if p95 ≤ 20 ms. **[C10]** Under 30 presses: not measured (question 5) |
| 8 | Sleep and wake | Whether the device left the registry; presses counted after the pause | First press after waking counted? `--pressed N` gives the lost ones |
| 9 | Drop and reconnect | Arrival → held, in ms, the slowest if there are several. Pass ≤ 2 s (M3's target). **[C10]** Never came back: not measured. Came back but not re-seized: false, without a time | First press after reconnecting stayed out of TextEdit |
| 10 | Tap fallback | **[C13]** Totals for the learned keys: swallowed = the clicker's downs by HID; let through = the proven keyboard's downs by HID; no disable by the system. An event does not name its device, so a swapped pair would not be noticed. **[C29]** `heldLeaks` = 0, otherwise `doesn't`; Next held for 2 s at least once, otherwise a caveat | Same keys typed on the laptop while clicking still arrive |
| 11 | Key mapping (manual, question 3) | **[C8]** The mapping was set at start and end; `listen` still saw ≥ 5 presses with the learned usage | Nothing happened in TextEdit, Finder, Keynote |

Verdicts: `works` = tool true and owner yes; `works with caveat` = the same, with text or uncaptured interfaces; `doesn't` = either negative; `look at the screen` = no answer yet; `not run`. Rows 3 and 7 need no owner.

**[C10]** In row 4, a run **without any witness** (no permission, media keys) rests on the owner alone: with `yes` it is `works with caveat`, note "no witness", never `works`.

**Witness [C12].** `seize` and `listen` also run a listen-only session tap. It counts events with learned key codes (`witness`) and all key downs (`witnessAll`); only counts are kept. Zero learned events mean something only if **both** hold, otherwise row 4 is not measured:
1. It can see this clicker: an earlier `listen` run of the same clicker, transport and env had `witness` > 0.
2. It works in **this** process: `witnessAll` > 0 in the same run, from the sentence the owner types for row 5. A witness under `sudo` may be blind although the one in the control run was not.

The sentence must not contain learned keys: the owner types `asdf asdf` without the space if Space was learned. If the proven keyboard sent a learned key during the run, row 4 is not measured. For media keys there is no witness.

**Key mapping [C8].** Every `listen` reads the mapping of the clicker's vendor and product with `hidutil property --matching … --get UserKeyMapping` (read-only, no permission: probe), at start and end. With `--mapped`, no mapping means refused (exit 2). Without it, an existing mapping means refused, "undo it first": otherwise it would spoil the control run. A `--mapped` run writes row 11 only, route `mapping`.

**Decision rule for FINDINGS.** **[C14]** A route is usable if **all** its rows pass **for every clicker bought** (env `none`), taking the first that fits:

| Order | Route | Rows |
|---|---|---|
| 1 | The original plan: seize without a helper | 3, 4, 5, 6, 9 as `user` |
| 2 | A: seize as root | 3, 4, 5, 6, 9 as `root`, and the owner accepts a privileged helper |
| 3 | C: key mapping | 11 |
| 4 | B: event tap | 10 |

**[C29]** If route B fails only because of `heldLeaks`, FINDINGS says that a rule for repeats was not tried.

`works with caveat` passes, and the caveat is repeated; `look at the screen` and `not run` do not. If none fits: not decided, name the missing lines. A clicker that fails under every route goes on a "not supported" list. Lines with env `options` or `karabiner` do not change the route; they become advice.

## Edge cases and failure modes

| Case | Handling |
|---|---|
| Clicker = keyboard + consumer interface | One group; each interface that sent a learned press is captured, or none **[C1]**. One may need root and the other not: row 3 is then `doesn't` for `user`, and its note names both codes |
| Clicker with air mouse | Mouse in the same interface: seized with it, the pointer stops during the run (caveat). Separate interface: not captured |
| Receiver shared with a keyboard | Typing the proof on that keyboard → `isYourKeyboard`. If that keyboard is paired but unused, the seize takes it too; harmless, since another keyboard is proven. FINDINGS advises: never share a receiver |
| Clicker on both dongle and Bluetooth | Two profiles, `C1` and `C2` |
| Two interfaces of one clicker that differ only in their keys | Told apart by the descriptor **[C22]** |
| Two identical clickers | `ambiguous`, or `interfaceUnclear` without a location **[C6]**: refuse, "unplug one" |
| Long press sends another key | `holdNext`, see above |
| Clicker repeats by itself | Down/up pairs under 250 ms apart are counted; no debounce in the spike |
| Clicker unplugged while a key is down | Clear held keys; no action |
| BLE clicker leaves to sleep | Normal: `lost`, wait for arrival |
| Karabiner or Options+ holds the clicker | `heldByOther` before opening, or `exclusiveAccess` at the open: close at once, print the other client's name, offer `tap` **[C7]** |
| Karabiner types through its virtual keyboard | `virtualKeyboard`: no `learn`, seize or swallowing. The comparison runs need the laptop's keyboard excluded in Karabiner **[C7]** |
| Permission missing or withdrawn | Exit 3 before opening; mid-run open errors end the run as "not measured" |
| Mac sleeps mid-run | Wall clock ends the run on wake; the seize lasts until then |
| Secure input (password field) | Taps get no keys (reasoned); not tested |

## Units of work

One branch and small pull request per unit, stacked. No attribution lines in commits.

**What a coder may run:** `swift build`, `swift test`, `exit-harness` **[C21]**, and the tool's `--help`, `list`, `self-check`, `table`, and `note` on made-up runs in tests. **Nothing else**: not `access`, `learn`, `exits`, `listen`, `seize` or `tap`, no `sudo`, no `hidutil property --set`. `list` was checked: it reads the registry only (probe). `hidutil property --get` is allowed. Tests use fakes; they never import IOKit, open a device, create a tap or call a request or check function. Reports contain no serial numbers and no list of the owner's devices.

| Unit | Owns | Depends on | Model / effort |
|---|---|---|---|
| **U1 Logic and results**, then the fix round C1–C16 | `Package.swift`, `.gitignore`, `FINDINGS.md`, `Sources/ClickerKit/**` except the files of U2 and U3, their tests, `main.swift` with `table` and `note` (without outside checks) | – | Sonnet / high |
| **U2 Registry, exits, capture** | `Sources/ClickerKit/{Exits,CaptureSession}.swift` (reuse `Exit` from `Arguments.swift`), `Sources/clicker-spike/{Registry,SystemExits,HIDCapture,Commands}.swift`, `main.swift`, tests `ExitTests`, `SessionTests`; the `heldByOther`, mapping and row 0 checks. Commands `list`, `self-check`, `access`, `learn`, `exits`, `listen`, `seize`; outside check in `note` | U1 | Opus / medium: a mistake can take the keyboard |
| **U2 fix round** | C21 to C23: the files named there | U2 | Opus / medium |
| **U3 Tap** | `Sources/ClickerKit/TapMatcher.swift`, `Sources/clicker-spike/EventTap.swift`, `TapMatcherTests`; `tap`, the witness, rows 4 and 10 counts; the `tap` branches of `Commands.swift`, `main.swift` and `note`; **and exactly the edits below [C24]** | U2 fix round | Opus / medium: it can swallow keys |
| **U3 fix round** | C28 to C31: the files named there, plus the review's findings | U3 | Opus / medium |
| **U4 CoreHID attempt** | Only after live row 3, see above | live stage | Sonnet / medium |

**U3's edits in U2's files [C24].** Everything not listed stays as it is.

| File | U3 may | U3 may not |
|---|---|---|
| `Exits.swift` | Add `case tap` to `Watched`; give `ExitGuard.armed` the list of threads to watch, `main` and `capture` always, `tap` only for a run with a tap or witness | Change `tick`, `request`, `beginRun`, `released`, `beat`, any constant, `TimeLimit`, `SignalRules`, `EndCause`. A tap that the system disabled ends the run as `.failed("…")` |
| `SpikeRun/SystemExits.swift` | Add the tap thread with its run loop, and beats on it | Change signals, timer, the other beats, `exitProcess` |
| `SpikeRun/Run.swift` | Pass the tap through | Anything else |
| `CaptureSession.swift` | Add an optional `tap` (protocol, implemented in `EventTap.swift`) to `Surroundings`; in `release()` **one** call that disables and removes the tap, before the devices are closed and after the exit is logged; a `beginTap`; in `hasBegun` include the tap in "seen at the start"; hand presses of clicker and keyboard to matcher and witness in `count` and `keyboardKey`; add `witness`, `witnessAll` and row 10 in `writeResults`; replace `isExclusive` by a new `takesKeys` (seize **or** swallowing tap) where a physical keyboard is demanded and where row 3 is not meant | Change `open`, `openAll`, `close`, `openOptions`, `SeizePermit`, `beginSeize`, `judgeSeize`, `seizeAgain`, or the proof |
| `Preflight.swift` | Add the kind `tap(swallow:exit:)`, the 10 s cap for its `--exit`, and for `--swallow` the check for Accessibility (**corrected in [C31]**: `IOHIDCheckAccess` with `kIOHIDRequestTypePostEvent` **and** `AXIsProcessTrusted()`; both only check). Missing: exit 3, before any tap is created | Change the order or the other branches |
| `Outside.swift` | Nothing: `clientsLeft` already takes clients **and** taps; the caller adds the taps for `tap/…` | – |
| `World.swift`, `exit-harness` | Add a made-up tap; the cases `stuck-tap`, and `time` for `tap --swallow` | Loosen an existing case |

Rules for the swallowing tap: it needs the guard's answer (`mayCapture`, fresh reading) like a seize, in a `SwallowPermit` that only this answer makes; the option that can discard events appears at **one** place, for such a permit; `started` is logged before the tap is created; it is created after `beginRun`. If the clicker leaves, the run ends: no swallowing without a clicker. The witness is always listen-only; if it cannot be created the run goes on without the key `witness`, but if its thread gets stuck the watchdog ends the run.

**These must stay green, assertions unchanged:** all of `SessionTests` (above all `thereIsOnePlaceThatOpensADevice`, `aSharedOpenNeverCarriesTheSeizeOption`, `onlyTheClickerIsSeizedAndOnlyAfterItsKeyIsUp`, `withoutTheProvenKeyboardEverythingIsReleased`), `ExitTests`, `UnlockTests`, `ExitResultTests`, `GuardTests`, `ReacquireTests`, and every harness case. One allowed change: tests that go through `Watched.allCases` take the threads watched in their run, and gain a case for `tap`.

**U1 tests.** Groups: a mouse with two keyboard interfaces, a clicker with two interfaces, missing location. Guard: every refusal; `Built-In` on only one interface of a group; the built-in keyboard with vendor absent; a dongle that is also the keyboard; two matches; an accepted USB, Bluetooth and BLE clicker. Proof: one group; two groups; incomplete word. Decoder: down/up, repeat, modifier chord, usages 0–3 and 0xFFFFFFFF, consumer keys, unplugged while held. Learning: all problems, alternating button, hold. Reacquire: normal, ambiguous on return, five failures, guard refuses on return. Latency statistics for 0, 1 and 100 values; ticks to ms with 125/3. Verdict and conditions: `user` fails and `root` passes gives two lines; an unmeasured run does not hide a result; row 4 without a control run. Records contain no path; `|` is escaped.

**U1 fix round tests**
- C1: a second interface that declares a learned usage but never sent it is **not** returned; two senders: both; one sender missing; two with its shape; same clicker at another location accepted; a press from the mouse interface: `pointerOnly`; a press from a non-sender: `notConfirmed`; `returned` with a foreign shape: `notConfirmed`. Profile round trip; a file without `senders` does not decode.
- C2: hold = Next's chord, Previous's, a new one; a hold press from another interface makes it a sender.
- C4: `locked` for every line of the table; `seized-user` does not unlock root; another clicker, transport or env does not unlock; a later failure locks again; 10 s and 11 s; `--exit` with 11 s refused.
- C5: every branch of `exitResult`.
- C17: every state of `exitRunState`, and each non-passed state as the latest run after a pass locks (`shared/…`, `seized-…` and `tap/…`), also when it is the latest run of **another** clicker's `shared` line (the case "not answered with another clicker" now locks); a pass after it unlocks; a tool result without an owner's answer, and the reverse, lock.
- C18: run A passes, run B starts, then A is noted again: B stays the latest in lock, table and `note`; `note 0` without `--run` goes to B.
- C19: each reason names line, run and command; `sudo` only for `seized-root`.
- C7: virtual proof (transport `Virtual`, missing); built-in without transport accepted as proof; held by another on a second interface of the group.
- C9: guard asked on each of five retries; second interface arrives later.
- C10 to C12, C15: row 4 without witness and `yes` gives the caveat; `witness` 0 with `witnessAll` 0 or absent: not measured, and an older result stays; empty table: 34 lines, no empty condition; the reason of an unmeasured run is shown.

**U2 tests** (fakes for clock, exits, device opener, registry). Nothing is opened without permission. The guard is asked before every exclusive open. `exclusiveAccess` leads to close. A shared open never has the seize option. Release happens once for each cause; proven keyboard lost → release. A limit of 0, 4 or 301 is refused; 10 s cap before the proof. A silent HID queue or main thread → forced exit. Root refused for all but `seize`. Row 0: see C5 and C17: the start record is written before the open, a failed write opens nothing, a killed run leaves `noEnd`. If the second of two opens fails, the first is closed. A stale open is closed. The guard gets a fresh registry reading each time. A mapping without `--mapped`, and the reverse, are refused.

**U3 tests.** Swallowed only with a matching HID press; press from the laptop alone passes; both at once: only one is swallowed; HID report 10 ms late: swallowed; 25 ms late: passed; key up follows its key down; extra modifier passes; disabled by the system → ends, never re-enabled; the default is listen-only. **[C24]** The tap is stopped once for every cause, before the devices are closed; a tap thread that is silent for 2 s ends the process; a swallowing tap without a guard's answer cannot be made; clicker gone → ended; no Accessibility → exit 3 and no tap; a run without tap does not watch the tap thread.

**U3 fix round tests.** C28: `--exit stuck` asks to block `tap` for `tap --swallow` and `capture` for every other command; the warning is printed before the tap is created; harness `stuck-tap`. C29: swallowed down, then repeats: `heldLeaks` 1 and row 10 false; a key held on the laptop only: 0 and no effect; held 2 s without a leak: `works`; not held: caveat. C30: an event whose timestamp is 20 ms old does not wait; one 15 ms old waits 5 ms at most; five learned events without a report, 1 ms apart: the last passes no later than 20 ms after its timestamp; a report 10 ms late still swallows. C31: `accessibility` false: exit 3 and no tap (exists); the two calls themselves are checked by reading.

**U2 fix round tests.** C22: two keyboard interfaces with different descriptors: only the sender is seized; the same descriptor twice, or none: `interfaceUnclear`; a changed descriptor on return: `interfaceMissing`; an old profile file: learn again. C23: at 60 s without proof the run ends with nothing ever opened exclusively; with the longest run every exclusive open and its close lie within `--seconds`.

**Acceptance, each unit**
```
swift build --package-path Spikes/clicker-capture
swift test --package-path Spikes/clicker-capture
Spikes/clicker-capture/.build/debug/clicker-spike table       # every line "not run"
Spikes/clicker-capture/.build/debug/clicker-spike list        # U2: built-in keyboard and trackpad: "refused: builtIn"
Spikes/clicker-capture/.build/debug/clicker-spike self-check  # U2: "devices opened by this process: 0"
Spikes/clicker-capture/.build/debug/exit-harness              # from the U2 fix round on: exit 0, twice in a row; afterwards no exit-harness or swift-backtrace process of it is left, and runs/ is unchanged
grep -rnE "import (IOKit|CoreGraphics|ApplicationServices|AppKit|Carbon)" Spikes/clicker-capture/Sources/{ClickerKit,SpikeRun,exit-harness}   # nothing
scripts/test.sh                                               # still passes
grep -rn "IOHIDManagerOpen(" Spikes/clicker-capture/Sources   # nothing
grep -rn "kIOHIDOptionsTypeSeizeDevice" Spikes/clicker-capture/Sources   # U2: exactly one place, behind the guard
grep -rnE "AXIsProcessTrustedWithOptions|CGRequest(Post|Listen)EventAccess" Spikes/clicker-capture/Sources   # nothing [C31]
grep -rnE "/Users/|SerialNumber|PhysicalDeviceUniqueID" Spikes/clicker-capture --exclude-dir=.build --exclude-dir=runs   # nothing
```
Before the live stage a fresh reviewer reads the guard, the exits and the tap rules (Opus, high at most).

## Live run sheet (owner, about 60 minutes for the first clicker, 25 for each further one)

**If a `shared` exit line can no longer be repeated** (its latest run did not pass and the clicker has since been learned on another transport, or is gone), it blocks every seize. This errs on the safe side. The only way to clear it is to empty `runs/` and prove the exits again (added by the orchestrator after U1 round 3, 2026-12-22).

You need the clicker, its cable or pairing, and TextEdit with an empty document. Save your work; quit Karabiner and Logi Options+. `T` is the tool's path. **If anything seems stuck: Control-C, or close the Terminal window with the mouse, or wait. Every run ends by itself.** You have 60 seconds to type `go` and press Next; until then nothing is taken from any other app. Then the run lasts the `--seconds` you gave: at first at most 10 seconds, never more than 5 minutes. In total that is just over 6 minutes at most **[C23]**. After each run, use the `note` line it prints.

0. The coder or reviewer has run `exit-harness` on this build, and all cases passed **[C21]**. If not, do not start.
1. `T access --ask`. Allow **Terminal** in System Settings → Privacy & Security → Input Monitoring, restart Terminal, run `T access`.
2. `T list`. Plug in or pair the clicker, `T list` again: a new group. The Mac's own keyboard must say `refused: builtIn`. **If not, stop.**
3. `T learn C1`. Answer rows 1 and 2.
4. Exits, clicker open but not seized: `T exits C1 --exit time --seconds 5`, then `stuck`, `crash`, `control-c`, `terminate` (the tool prints the `kill` line for a second window), `hangup` (close the window). `T note 0 yes|no` after each, before the next run **[C17]**. **If one says `doesn't`, stop.**
5. Wake the clicker first (press a button): `listen` refuses while it is asleep. Control run: `T listen C1`, TextEdit in front, 10 presses, then type `asdf asdf` on the laptop. The cursor should move; that is expected here. Use none of the clicker's keys on the laptop, otherwise repeat this step **[C32]**. That includes Fn+arrows, which arrive as Page Up, Page Down, Home and End **[C34]**: do not scroll with them here or in steps 6 to 9.
6. Seize without root: `T seize C1 --seconds 10`. "Not privileged" is the expected answer for a keyboard clicker; it is a result, not a fault. If it **works**, leave out `sudo` in steps 7 to 9.
7. If you agreed to question 1 **[C4]**: `sudo T seize C1 --exit time --seconds 10`, then `--exit stuck`, `control-c`, `hangup`. After each: does the clicker work in TextEdit again? `T note 0 yes|no`. **If one says `doesn't`, stop.** Until all four pass, longer runs are refused.
8. `sudo T seize C1`: 30 presses with TextEdit in front while you type `asdf asdf` again and again on the laptop (no key the clicker uses, no Fn+arrow **[C34]**), then 10 presses with Finder in front. Answer rows 4, 5 and 6, the last with `--pressed 40`.
9. Reconnect: the same with `--seconds 180`. Unplug the dongle, or switch the clicker or Bluetooth off, wait 10 s, connect again, press 5 times. Row 9.
10. Sleep (Bluetooth): `T listen C1 --seconds 300`. Leave the clicker alone for 4 minutes, then press 5 times. Row 8.
11. Fallback: allow Terminal under **Accessibility**, restart it. **Do not remove that permission while a `tap` run is going on**: people report that the keyboard can then hang. `T tap C1`, then `T tap C1 --swallow --exit time --seconds 10`, `T note 0`.
    - `T tap C1 --swallow --exit stuck`. **On purpose, no keyboard works for up to about 3 seconds, the laptop's included.** Do not type; the mouse should work; the run ends by itself **[C28]**. Then check that the laptop's keyboard and the clicker work in TextEdit, and `T note 0`. **If one says `doesn't`, stop.**
    - `T tap C1 --swallow` with TextEdit in front: click, and type the clicker's learned keys on the laptop, but only those that need no Fn: arrows, B, Period, Space **[C34]**. If the clicker sends only Page Up and Page Down, connect a keyboard that has these keys, type `go` on that one and use it for this step; without one, row 10 stays not measured. Then **hold Next for 3 seconds, once** **[C29]**; first check that System Settings → Keyboard → key repeat is not off. Press nothing in the last second of the run. Row 10.
12. Optional, question 3. Key mapping; fill in the numbers from `T list`:
    `hidutil property --matching '{"VendorID":V,"ProductID":P}' --set '{"UserKeyMapping":[{"HIDKeyboardModifierMappingSrc":0x70000004E,"HIDKeyboardModifierMappingDst":0x70000006F}]}'` (Page Down → F20). **Check that V and P are the clicker's.** `T listen C1 --mapped`, press Next in TextEdit, Finder and Keynote, row 11. Undo: the same command with `"UserKeyMapping":[]`, then unplug the clicker; a restart also clears it.
13. Repeat 3, 5 to 8 with `--env options` and `--env karabiner`, if you agreed to install them. For Karabiner, first exclude the laptop's keyboard in its device settings, otherwise the tool refuses (`virtualKeyboard`); with the clicker still handled by Karabiner `heldByOther` is the expected answer, then exclude the clicker too and repeat. Only then the next clicker.
14. `T table` → `FINDINGS.md`. Remove Terminal from Input Monitoring and Accessibility.

Optional: film clicker and screen together in slow motion. That is the only way to see the delay **before** the Mac receives the press.

## Risks

1. **The root rule changes the product**, not just the spike: a privileged helper, or a weaker route.
2. **Taking away the owner's keyboard.** Answered by the keyboard proof, the guard, exits proven first, 10 s first runs, and process death as the last resort. As root only our guard protects the keyboard.
3. **The fallback can guess wrong** if clicker and laptop send the same key within 50 ms. It prefers letting a press through, so a clicker press may reach the front app. A held Next is expected to reach it **[C29]**.

Also: results hold for macOS 26.7 only; and a clicker sold later may behave differently from the ones tested.

## Questions for the owner

| # | Question | Recommendation |
|---|---|---|
| 1 | May the tool run with `sudo` for the seize tests? | Yes, after the review, for `seize` only. Without it route A cannot be tested |
| 2 | Is a privileged helper acceptable in the product (administrator password once at setup)? | Decide after the results; tell us now if it is a clear no |
| 3 | Test key mapping (step 12)? | Yes: it may avoid both root and Accessibility, and unplugging undoes it |
| 4 | Which clickers to buy? | (a) a USB-dongle clicker with its own receiver, the likely house standard; (b) a Bluetooth Classic one; (c) a BLE one; (d) one with a media-key mode. A dual-mode dongle + Bluetooth model can cover two. Shops rarely say Classic or BLE, so buy returnable and check with `list`. Candidates named in our discovery notes, not checked for current specifications: Logitech R500 (dongle + Bluetooth), Satechi R2 (Bluetooth, media mode), Microsoft Presenter+ |
| 5 | Latency limit, Mac side only | p95 ≤ 20 ms |
| 6 | May we install Logi Options+ and Karabiner for step 13? | Options+ only if a Logitech clicker is bought; Karabiner last, and uninstall it afterwards |

None blocks the static stage; 4 blocks the live stage.

## Not verified

- Everything marked live, above all the root rule on macOS 26.7 and whether `sudo` from Terminal inherits Terminal's Input Monitoring permission.
- Whether macOS 14 and 15 differ. Apple's texts describe the root rule since 10.5 and the permission since 10.15; the source read is a recent version.
- Whether `CGGetEventTapList` works without permission; it is used in `note` in the live stage only.
- Whether `UserKeyMapping` leaves the values seen by `listen` unchanged, and whether F20 is ignored by PowerPoint and Keynote.
- Whether event and HID timestamps are close enough for the 50 ms rule; `tap` logs the differences.
- Which permission check decides for a tap that can discard events, and whether the two we ask can both be wrong **[C31]**.
- How long the system waits before it disables a tap that does not answer, whether keys held back by it arrive later, and whether the mouse stays free **[C28]**.
- Whether the system repeats a held clicker key whose down was swallowed **[C29]**.
- Whether CoreHID can seize a keyboard without root.
- What transport Karabiner's virtual keyboard states, whether its hold on a device shows in `ClientOptions`, and what its device setting is called. If neither shows, the kernel's `exclusiveAccess` is what is left.
- Whether a clicker describes its interfaces identically after a reconnect, and whether every clicker's descriptor is readable (it was for all devices here).
- Whether `sudo` passes Control-C and the hang-up on to the tool (rows `seized-root/…`).

## Changes after U2 round 2 (orchestrator, 2026-12-22)

- **C26, stuck cases, lower bound.** The watchdog counts from the last beat, which can be up to 0.25 s before the thread got stuck, so the forced end may come just under 2 s after it. The harness accepts 1.7 to 4 s for `stuck-main` and 2.7 to 5 s from the open for `stuck-capture` (the thread gets stuck 1 s after the open). This replaces "2 to 4 s" in C21's table.
- **C27, harness shape, confirmed as built.** A small process between the parent and the tool owns the terminal, as a shell does, and passes hang-up on. SIGILL, SIGSEGV, SIGBUS and SIGFPE have their own cases (raised, not caused by a real fault): 26 cases in all.

## Changes after the reviews (orchestrator, 2026-12-22)

- **C33, an exit under seize needs a seize at that moment** (review finding M1; extends C17). A `seize --exit` run counts as `passed` only if the clicker was held exclusively when the exit fired. If it had dropped out before, the run is `notMeasured` and unlocks nothing; the note says so and the run is repeated.
- **C34, laptop keys for the tap rows** (review findings T1, T2; corrects C30). macOS translates Fn+arrow keys above the device, so the laptop's report and its event name different keys; such a key is not recognised as the laptop's and takes the full 20 ms wait. Run sheet steps for rows 4 and 10 use only laptop keys that need no Fn. The control run of row 4 counts only if at least one event was paired with a clicker report.
