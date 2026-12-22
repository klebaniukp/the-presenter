# Spec: spike S1, clicker capture

Status: ready for the static stage (2026-12-22). No source changed; no device opened, seized or tapped, no permission requested.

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
| Listing | Vendor, product, transport, usages, `Built-In`, location and the full `Elements` tree can be read from the I/O Registry for keyboards and mice without opening anything and without a prompt | probe |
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
| Tap permission | Listen-only: Input Monitoring. Modifying: Accessibility. **Creating a tap without permission returns nil and shows a dialog** (WWDC19, 701) | Apple |
| Tap disabled | "If a tap becomes unresponsive or a user requests taps be disabled", the callback gets `kCGEventTapDisabledByTimeout` / `…ByUserInput`; it can be re-enabled. The timeout's length is not documented | header |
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
Sources/clicker-spike/    IOKit, CoreGraphics; as thin as possible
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
| `listen <alias>` | Prints actions; control run for the witness | Shared |
| `seize <alias> [--stuck]` | Seizes, prints actions, re-seizes after a reconnect | **Exclusive** |
| `tap <alias> [--swallow]` | Listen-only tap; with `--swallow`, the fallback | Shared, plus tap |
| `note <row> [--run id] yes\|no [--pressed N] ["text"]` | The owner's answer for one run; for rows 0 and 3 also checks from outside that the run's client or tap is gone | No |
| `table` | Results table | No |

`latency` is not a command: every `listen`, `seize` and `tap` run records it. Common options: `--seconds N`, `--env none|options|karabiner` (default `none`; a label for the condition, checked by the owner). Aliases are `C1`, `C2`….
Exit codes: 0 done, 1 failed, 2 usage or refused, 3 permission missing. Without permission every opening command exits 3 **before** the first open, so only `access --ask` can prompt.

### Safety: the tool cannot take the keyboard away

**1. Guard** (`mayCapture`, pure, checked before **every** seize or swallowing tap, including each re-seize). A *group* is all interfaces with the same vendor, product, transport and location: one physical thing. Product names are shown but never used. Refuse if:

| Refusal | Rule |
|---|---|
| `builtIn` | Any interface of the group has `Built-In` set |
| `transport` | Not USB, Bluetooth or BluetoothLowEnergy (compare without spaces or case). Covers FIFO, SPI, Virtual (Karabiner's device), missing |
| `touchpad` | Any interface has usage Digitizer/TouchPad (0x0D/0x05) |
| `pointerOnly` | The learned presses came from an interface with primary usage Mouse or Pointer, or from the Button page |
| `noKeyboardProof` | No proven keyboard in this run |
| `isYourKeyboard` | The proven keyboard is in this group. **This is the shared-dongle rule** (Unifying, Bolt): one receiver, one group |
| `notConfirmed` | The clicker was not pressed in this run, or the press came from another group |
| `ambiguous` | More than one group matches the learned profile |

**2. Keyboard proof.** Every `learn`, `exits`, `listen`, `seize` and `tap` starts with: "Type `go` and press Return on the keyboard you will keep." The tool has all keyboards open **shared** and records which **group** sent G, O, Return, never any other key. Exactly one group must match. This replaces counting keyboards, which the mouse above would fool. Then: "Press Next on the clicker once" (`notConfirmed`). Then everything except the clicker and the proven keyboard is closed.

**3. The proven keyboard is watched.** If it disappears, everything is released at once (`keyboardLost`).

**4. Smallest scope.** Only `IOHIDDeviceOpen` on single devices; `IOHIDManagerOpen` is never called. Only interfaces that sent a learned press are seized; other interfaces of the clicker are listed as "not captured". A shared open never carries the seize option.

**5. Time limit.** Default 60 s, allowed 5–300 s, no way to turn it off. The larger of wall clock and steady clock counts. A seize or `--swallow` is limited to **10 s** until row 0 is proven (next point). Seconds left are printed every 10 s.

**6. Prove the exits first.** `seize` and `tap --swallow` refuse until all six `shared` lines of row 0 pass. The next lines, `seized/time` and `seized/stuck`, run at 10 s and unlock longer runs. The `tap` lines `tap/time` and `tap/stuck` do the same for `--swallow`.

**7. Exits.**

| Exit | How |
|---|---|
| Time, Control-C, terminate, hang-up | `ExitGuard`: SIGINT, SIGTERM, SIGHUP on a background queue. Close devices, disable and release the tap, log, exit |
| Main, HID or tap thread stuck | Each beats every 250 ms. A background timer calls `_exit` if one is silent for 2 s, or if release takes more than 1 s |
| Crash, Control-\\ | SIGQUIT, SIGABRT, SIGTRAP, SIGILL, SIGSEGV, SIGBUS, SIGFPE set to `SIG_DFL` first thing in `main`. Otherwise Swift's crash reporter holds the process, and the seize, for 30 s (found in S4) |
| Control-Z | SIGTSTP, SIGTTIN, SIGTTOU ignored: a stopped process would keep its seize |

The last resort is always process death; the kernel then releases the seize. The mouse is never captured, so the Terminal window can always be closed.

**8. Root.** Only `seize` may run under `sudo`; every other command refuses as root. The guard is the same: as root the system would also allow seizing the owner's keyboard. Log files are given back to the owner (`fchown` to `SUDO_UID`, opened with `O_NOFOLLOW`).

**9. Tap rules.** `tap` is listen-only by default. With `--swallow` an event is discarded only if **all** hold: key down or up; its key code belongs to a learned usage; no modifier beyond the learned ones; and an unused press or release of that usage from the clicker arrived within 50 ms of the event's timestamp. If the HID report has not come yet, the callback waits up to 20 ms, then **lets the event through**. In doubt it always passes on. When the system disables the tap, the tool never re-enables it: it logs the reason and ends.

### Contracts (ClickerKit)

```swift
public struct Usage: Hashable, Codable, Sendable { public let page, id: UInt32 }
public struct Interface: Equatable, Sendable {
  public let registryID: UInt64; public let vendor, product, location: Int?; public let transport: String?
  public let builtIn: Bool; public let primary: Usage?; public let usages: [Usage]; public let elements: [Usage]; public let name: String? }
public struct GroupKey: Hashable, Codable, Sendable { public let vendor, product, location: Int?; public let transport: String? }
public func groups(_ all: [Interface]) -> [GroupKey: [Interface]]

public struct KeyEvent: Equatable, Sendable { public let interface: UInt64; public let usage: Usage; public let value: Int; public let ticks: UInt64 }
public enum Edge: String, Codable, Sendable { case down, up }
public struct KeyDecoder { public mutating func decode(_ e: KeyEvent) -> (Chord, Edge)? }   // tracks modifiers and held keys
public struct Chord: Hashable, Codable, Sendable { public let usage: Usage; public let modifiers: Set<UInt32> }

public enum Action: String, Codable, Sendable { case next, previous, black, other }
public struct Profile: Codable, Sendable { public let alias: String; public let vendor, product: Int?; public let transport: String?
  public let mapping: [Chord: Action]; public let holdNext: [Chord] }
public enum LearnProblem: Error, Equatable { case nothingPressed, twoDevices, sameKey(Action, Action), refused(Refusal) }
public func learn(_ presses: [Action: [(GroupKey, Chord)]], proof: GroupKey, all: [Interface]) throws(LearnProblem) -> Profile
public func suggestion(for: Chord) -> Action?

public func keyboardProof(_ typed: [(GroupKey, Usage)]) -> GroupKey?       // nil unless exactly one group typed G, O, Return
public func mayCapture(profile: Profile, all: [Interface], proof: GroupKey?, confirmedBy: UInt64?) throws(Refusal) -> [Interface]
public struct TapMatcher { public mutating func hid(_: Chord, _: Edge, at: Double); public mutating func event(keyCode: Int, _: Edge, modifiers: Set<UInt32>, at: Double) -> TapDecision }
public enum TapDecision: Equatable, Sendable { case swallow, pass, wait }   // wait → after 20 ms: pass
public func reacquire(_: Reacquire, _: Arrival) -> ReacquireStep            // state machine, below
public struct Condition: Hashable, Codable, Sendable { public let clicker, transport, route, env: String }   // "C1/USB/root/none"
public func verdict(row: String, condition: Condition, records: [Record]) -> Verdict     // as in S4
```

JSON: `mapping` is stored as an array of pairs. `Record` as in S4: one JSON line with time, row, run id, condition, `Bool?` tool result, `Bool?` owner result, numbers, note. Never logged: serial number, `PhysicalDeviceUniqueID`, Bluetooth address, or any key that is not from the clicker. The tool does not read the first three at all.

**Raw values to actions**
- Non-zero value = down, zero = up. A second down without an up is a repeat: counted, no action. Actions fire on **down**.
- Ignore keyboard usages 0–3 (none and error codes) and 0xFFFFFFFF. Usages 0xE0–0xE7 are modifiers and part of the chord, never an action. Whether array fields deliver 0xFFFFFFFF or the usage as the value is live; `list --elements` and the raw log line show it.
- Suggested meaning (used only as a hint when learning; the owner's press decides):

| Page | Usage → action |
|---|---|
| Keyboard 0x07 | PageDown 4E, Right 4F, Down 51, Space 2C, Return 28 → next. PageUp 4B, Left 50, Up 52 → previous. B 05, Period 37 → black. F5 3E, Escape 29, Tab 2B → other |
| Consumer 0x0C | Next track B5, Volume up E9, Forward 225 → next. Previous track B6, Volume down EA, Back 224 → previous. Play/Pause CD, Home 223 → other |

- Key codes for the tap: PageUp 74, PageDown 79, Left 7B, Right 7C, Down 7D, Up 7E, B 0B, Period 2F, F5 60, Escape 35, Tab 30, Space 31, Return 24 (all hex, header). Consumer usages have none, so the fallback cannot swallow media keys: `tap` says so and the row is `doesn't`.

**Learning.** Three presses per button from one group. A button that alternates (F5, then Escape) gets all its chords. The same chord on two buttons is an error that names both. The proven keyboard's presses are ignored. If "hold" sends a chord that is not Next's, it is stored in `holdNext` and mapped to `other`.

**Reacquire.** `held → lost` (device removed) `→ found` (one matching group arrives; the guard runs again, with the new registry id) `→ held`. The proof stays valid while the proven keyboard is present; the first confirming press is not repeated, because vendor, product, transport and learned chords must match and `ambiguous` still refuses. Open is tried up to 5 times, 200 ms apart, then "not re-seized". The time limit runs on.

**Queues.** Opened devices use one serial dispatch queue (`IOHIDDeviceSetDispatchQueue`, activate; on release `IOHIDDeviceClose`, cancel, and drop the reference only in the cancel handler, as the header demands). The tap has its own thread and run loop. Discovery uses an independent `IOHIDManager` that is never opened.

### Rows, evidence, verdict

One table line per row **and condition**. Conditions are `clicker/transport/route/env`, with route `user`, `root`, `tap`, `mapping` or `shared`. The rules of S4 apply: the latest run **with a tool result** counts; an unmeasured run never replaces a result; older opposite results are mentioned; a result under one condition never changes another line; the owner's note belongs to one run.

| Row | Question | Tool measures | Owner judges |
|---|---|---|---|
| 0 | Exits (six `shared`; `seized/time`, `seized/stuck`; `tap/time`, `tap/stuck`) | The named exit fired; from a new process, no client of that pid under the device (tap: not in `CGGetEventTapList`) | It ended when it should; the clicker works in TextEdit again |
| 1 | Identity | Vendor, product, transport, interfaces, usages | It is this clicker, on this connection |
| 2 | Learn | Profile without error | Buttons named correctly |
| 3 | Seize | Open result and code, **for `user` and for `root`**; client with option 1 visible in the registry | – (tool only) |
| 4 | Other apps get nothing | ≥ 10 presses by HID, 0 seen by the witness | Nothing moved in TextEdit or Finder |
| 5 | Laptop keyboard unaffected | Key downs from the proven keyboard during the run > 0 (a count only) | The typed sentence is complete |
| 6 | Actions correct | Counted actions; equals `--pressed N` | Each press gave the right action, once |
| 7 | Latency | Median, p95, maximum of callback − timestamp; interval between double fires under 250 ms | – (tool only): `works` if p95 ≤ 20 ms and at least 30 presses (question 5) |
| 8 | Sleep and wake | Whether the device left the registry; presses counted after the pause | First press after waking counted? `--pressed N` gives the lost ones |
| 9 | Drop and reconnect | Arrival → held, in ms. Pass ≤ 2 s (M3's target) | First press after reconnecting stayed out of TextEdit |
| 10 | Tap fallback | Clicker presses seen by HID, swallowed, let through; keyboard events swallowed must be 0; system disables | Same keys typed on the laptop while clicking still arrive |
| 11 | Key mapping (manual, question 3) | `listen` still sees the original usage | Nothing happened in TextEdit, Finder, Keynote |

Verdicts: `works` = tool true and owner yes; `works with caveat` = the same, with text or uncaptured interfaces; `doesn't` = either negative; `look at the screen` = no answer yet; `not run`. Rows 3 and 7 need no owner.

**Witness.** `seize` and `listen` also run a listen-only session tap that counts events with learned key codes. Zero means nothing unless the witness can see the clicker at all, so row 4 needs an earlier `listen` run of the same clicker, transport and env whose witness count was above 0; otherwise "not measured". It runs in the owner's own process; under `sudo` its permission is live, and the owner's answer then decides with the note "no witness". For media keys there is no witness either.

**Decision rule for FINDINGS.** Route **A** is chosen if rows 3 (`root`), 4, 5, 6 and 9 pass for every clicker bought and the owner accepts a privileged helper. If row 3 passes as `user` for every clicker, the original plan stands without a helper. Otherwise **C** if row 11 passes, otherwise **B** if row 10 passes. If none: not decided, name the missing lines. Clickers that fail under every route go on a "not supported" list.

## Edge cases and failure modes

| Case | Handling |
|---|---|
| Clicker = keyboard + consumer interface | One group; each interface that sent a learned press is captured. One may need root and the other not: row 3 lists both, and a partial seize is `doesn't` |
| Clicker with air mouse | Mouse in the same interface: seized with it, the pointer stops during the run (caveat). Separate interface: not captured |
| Receiver shared with a keyboard | Typing the proof on that keyboard → `isYourKeyboard`. If that keyboard is paired but unused, the seize takes it too; harmless, since another keyboard is proven. FINDINGS advises: never share a receiver |
| Clicker on both dongle and Bluetooth | Two profiles, `C1` and `C2` |
| Two identical clickers | `ambiguous`: refuse, "unplug one" |
| Long press sends another key | `holdNext`, see above |
| Clicker repeats by itself | Down/up pairs under 250 ms apart are counted; no debounce in the spike |
| Clicker unplugged while a key is down | Clear held keys; no action |
| BLE clicker leaves to sleep | Normal: `lost`, wait for arrival |
| Karabiner or Options+ holds the device | `exclusiveAccess`: close at once, print the other client's name, offer `tap` |
| Karabiner re-sends keys from its virtual keyboard | The proof then finds the virtual device: allowed as **proof**, never as a target |
| Permission missing or withdrawn | Exit 3 before opening; mid-run open errors end the run as "not measured" |
| Mac sleeps mid-run | Wall clock ends the run on wake; the seize lasts until then |
| Secure input (password field) | Taps get no keys (reasoned); not tested |

## Units of work

One branch and small pull request per unit, stacked. No attribution lines in commits.

**What a coder may run:** `swift build`, `swift test`, and the tool's `--help`, `list`, `self-check`, `table`, and `note` on made-up runs in tests. **Nothing else**: not `access`, `learn`, `exits`, `listen`, `seize` or `tap`, no `sudo`, no `hidutil property --set`. `list` was checked: it reads the registry only (probe). Tests use fakes; they never import IOKit, open a device, create a tap or call a request or check function. Reports contain no serial numbers and no list of the owner's devices.

| Unit | Owns | Depends on | Model / effort |
|---|---|---|---|
| **U1 Logic and results** | `Package.swift`, `.gitignore`, `FINDINGS.md`, `Sources/ClickerKit/**` except the files of U2 and U3, their tests, `main.swift` with `table` and `note` (without outside checks) | – | Sonnet / high |
| **U2 Registry, exits, capture** | `Sources/ClickerKit/{Exits,CaptureSession}.swift`, `Sources/clicker-spike/{Registry,SystemExits,HIDCapture,Commands}.swift`, `main.swift`, tests `ExitTests`, `SessionTests`. Commands `list`, `self-check`, `access`, `learn`, `exits`, `listen`, `seize`; outside check in `note` | U1 | Opus / medium: a mistake can take the keyboard |
| **U3 Tap** | `Sources/ClickerKit/TapMatcher.swift`, `Sources/clicker-spike/EventTap.swift`, `TapMatcherTests`; `tap`, the witness; the `tap` branches of `Commands.swift`, `main.swift` and `note`. Not the exit files | U2 | Opus / medium: it can swallow keys |
| **U4 CoreHID attempt** | Only after live row 3, see above | live stage | Sonnet / medium |

**U1 tests.** Groups: a mouse with two keyboard interfaces, a clicker with two interfaces, missing location. Guard: every refusal; `Built-In` on only one interface of a group; the built-in keyboard with vendor absent; a dongle that is also the keyboard; two matches; an accepted USB, Bluetooth and BLE clicker. Proof: one group; two groups; incomplete word. Decoder: down/up, repeat, modifier chord, usages 0–3 and 0xFFFFFFFF, consumer keys, unplugged while held. Learning: all problems, alternating button, hold. Reacquire: normal, ambiguous on return, five failures, guard refuses on return. Latency statistics for 0, 1 and 100 values; ticks to ms with 125/3. Verdict and conditions: `user` fails and `root` passes gives two lines; an unmeasured run does not hide a result; row 4 without a control run. Records contain no path; `|` is escaped.

**U2 tests** (fakes for clock, exits, device opener, registry). Nothing is opened without permission. The guard is asked before every exclusive open. `exclusiveAccess` leads to close. A shared open never has the seize option. Release happens once for each cause; proven keyboard lost → release. A limit of 0, 4 or 301 is refused; 10 s cap before the proof. A silent HID queue or main thread → forced exit. Root refused for all but `seize`. Row 0 is false if another exit fired or the client is still listed.

**U3 tests.** Swallowed only with a matching HID press; press from the laptop alone passes; both at once: only one is swallowed; HID report 10 ms late: swallowed; 25 ms late: passed; key up follows its key down; extra modifier passes; disabled by the system → ends, never re-enabled; the default is listen-only.

**Acceptance, each unit**
```
swift build --package-path Spikes/clicker-capture
swift test --package-path Spikes/clicker-capture
Spikes/clicker-capture/.build/debug/clicker-spike table       # every line "not run"
Spikes/clicker-capture/.build/debug/clicker-spike list        # U2: built-in keyboard and trackpad: "refused: builtIn"
Spikes/clicker-capture/.build/debug/clicker-spike self-check  # U2: "devices opened by this process: 0"
scripts/test.sh                                               # still passes
grep -rn "IOHIDManagerOpen(" Spikes/clicker-capture/Sources   # nothing
grep -rn "kIOHIDOptionsTypeSeizeDevice" Spikes/clicker-capture/Sources   # U2: exactly one place, behind the guard
grep -rnE "/Users/|SerialNumber|PhysicalDeviceUniqueID" Spikes/clicker-capture --exclude-dir=.build --exclude-dir=runs   # nothing
```
Before the live stage a fresh reviewer reads the guard, the exits and the tap rules (Opus, high at most).

## Live run sheet (owner, about 60 minutes for the first clicker, 25 for each further one)

You need the clicker, its cable or pairing, and TextEdit with an empty document. Save your work; quit Karabiner and Logi Options+. `T` is the tool's path. **If anything seems stuck: Control-C, or close the Terminal window with the mouse, or wait. Every run ends by itself after at most 5 minutes, at first after 10 seconds.** After each run, use the `note` line it prints.

1. `T access --ask`. Allow **Terminal** in System Settings → Privacy & Security → Input Monitoring, restart Terminal, run `T access`.
2. `T list`. Plug in or pair the clicker, `T list` again: a new group. The Mac's own keyboard must say `refused: builtIn`. **If not, stop.**
3. `T learn C1`. Answer rows 1 and 2.
4. Exits, clicker open but not seized: `T exits C1 --exit time --seconds 5`, then `stuck`, `crash`, `control-c`, `terminate` (the tool prints the `kill` line for a second window), `hangup` (close the window). `T note 0 yes|no` after each. **If one says `doesn't`, stop.**
5. Control run: `T listen C1`, TextEdit in front, 10 presses. The cursor should move; that is expected here.
6. Seize without root: `T seize C1 --seconds 10`. "Not privileged" is the expected answer for a keyboard clicker; it is a result, not a fault.
7. If you agreed to question 1: `sudo T seize C1 --seconds 10`, then with `--stuck`. After each, does the clicker work in TextEdit again? Answer row 0.
8. `sudo T seize C1` (use it without `sudo` if step 6 worked): 30 presses with TextEdit in front while you type a sentence on the laptop, then 10 with Finder in front. Rows 4, 5, 6, with `--pressed 40`.
9. Reconnect: the same with `--seconds 180`. Unplug the dongle, or switch the clicker or Bluetooth off, wait 10 s, connect again, press 5 times. Row 9.
10. Sleep (Bluetooth): `T listen C1 --seconds 300`. Leave the clicker alone for 4 minutes, then press 5 times. Row 8.
11. Fallback: allow Terminal under **Accessibility**, restart it. `T tap C1`, then `T tap C1 --swallow` twice at 10 s for row 0, then for 60 s: click, and type the same keys (arrows, Page Down) on the laptop. Row 10.
12. Optional, question 3. Key mapping; fill in the numbers from `T list`:
    `hidutil property --matching '{"VendorID":V,"ProductID":P}' --set '{"UserKeyMapping":[{"HIDKeyboardModifierMappingSrc":0x70000004E,"HIDKeyboardModifierMappingDst":0x70000006F}]}'` (Page Down → F20). **Check that V and P are the clicker's.** `T listen C1`, press Next in TextEdit, Finder and Keynote. Undo: the same command with `"UserKeyMapping":[]`, then unplug the clicker; a restart also clears it.
13. Repeat 3, 5 to 8 with `--env options` and `--env karabiner`, if you agreed to install them. Only then the next clicker.
14. `T table` → `FINDINGS.md`. Remove Terminal from Input Monitoring and Accessibility.

Optional: film clicker and screen together in slow motion. That is the only way to see the delay **before** the Mac receives the press.

## Risks

1. **The root rule changes the product**, not just the spike: a privileged helper, or a weaker route.
2. **Taking away the owner's keyboard.** Answered by the keyboard proof, the guard, exits proven first, 10 s first runs, and process death as the last resort. As root only our guard protects the keyboard.
3. **The fallback can guess wrong** if clicker and laptop send the same key within 50 ms. It prefers letting a press through, so a clicker press may reach the front app.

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
- Whether CoreHID can seize a keyboard without root.
