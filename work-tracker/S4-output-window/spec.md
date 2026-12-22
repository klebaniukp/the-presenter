# Spec: spike S4, output window and curtain

Status: ready for the static stage (2026-12-22). No source changed; no window opened, no prompt raised, neither engine launched.

Labels: **header** = verified by reading the macOS 27 SDK in Xcode 27; **probe** = verified by a small program run on macOS 26.7 that opens no window; **Apple** = Apple page fetched 2026-12-22; **reported** = third-party text, not checked; **reasoned** = inferred; **live** = only the live stage can tell.

## Changes after U1 (2026-12-22)

Reported in `agents/U1-report.md`. Each changed place carries its tag, for example **[C1]**. C1 to C6 change U1's code and must be done before U2 starts.

| Tag | Change | Sections |
|---|---|---|
| C1 | One table line per row **and condition** (policy, method, action, output, level); the owner's note belongs to one run; the common level must be measured, not inferred | Tool, Contracts, Conditions and evidence, Decision rule, Run sheet |
| C2 | Engine above the level limit: exactly one level is tried, the limit | Rules (ladder) |
| C3 | Row 0 is six exits, each proven separately; other commands refuse until then | Getting out, Conditions and evidence, Run sheet |
| C4 | Row 8 asks one yes/no question; the Space is a separate answer | Measures table, Run sheet |
| C5 | Other apps' windows above ours: the ladder goes on looking for a clean level, and otherwise passes with a caveat | Rules (stacking, ladder) |
| C6 | `safetyCheck` looks at every window of the frontmost **app**, and refuses if it finds none | Getting out, Contracts |

This replaces three earlier rules: "a level passes only if every sample is `top`", "the latest run of a row counts", and "the owner's note must be newer than the measurement".

## Goal and non-goals

Goal: evidence for one decision, "curtain works" or "compositor needed", plus the window level, collection behaviour and reveal method that M2 should use.

Non-goals: the real `PresenterDisplay` (M2), driving the engines (S2/S3; here the owner starts and ends shows by hand), deck-to-deck timing (S5), virtual displays. No code is shared with `Packages/`.

## Current behaviour

- No output-window code exists. `scripts/list-windows.swift` already reads window owner, layer and bounds without Screen Recording permission; use the same approach.
- `Spikes/engine-kit` has similar helpers (`WindowProbe`, `ResultsTable`, `RunLog`), but only on `fix/spikes-review`, not on this branch. **S4 is self-contained**: copy the few lines needed. This avoids stacking on an unmerged branch.
- `scripts/test.sh` covers `Packages/*` only, so the spike has its own test command.

## Facts about the APIs

| Topic | Fact | Label |
|---|---|---|
| Level order | normal 0 < floating 3 < modal panel 8 < Dock 20 < main menu 24 < status 25 < pop-up 101 < overlay 102 < help 200 < dragging 500 < **screen saver 1000** < assistive 1500 < **`CGShieldingWindowLevel()` 2147483628** < cursor 2147483630 < maximum 2147483631 | probe |
| Level values | "may be changed or adjusted in future releases": read them through `CGWindowLevelForKey` and `CGShieldingWindowLevel()`, never hard-code them | header |
| `canJoinAllSpaces`, `stationary` | Stationary is "Unaffected by exposé. Stays visible and stationary, like desktop window". Above normal level the default is `transient`, "hidden by exposé", so `stationary` must be set explicitly | header |
| `ignoresCycle` | The default for levels other than normal; set it anyway | header |
| `fullScreenAuxiliary` | Window "can be shown with the fullscreen window" | header |
| `canJoinAllApplications` | macOS 13+. Can join "other apps' sets and full screen spaces when eligible"; meant for "system overlays". Mutually exclusive with `primary` and `auxiliary` | header |
| Over another app's full-screen Space | An Apple engineer: "macOS doesn't layer **regular** foreground apps above other apps' full-screen Spaces"; use the accessory activation policy, an `NSPanel` with `.nonactivatingPanel`, and level `.screenSaver`, because 3 and 25 "sit below full-screen content". Tested by him on macOS 26 with Safari and QuickTime, not with Keynote or PowerPoint ([thread 826308](https://developer.apple.com/forums/thread/826308)) | Apple |
| UUID functions | `CGDisplayCreateUUIDFromDisplayID` (nil for a bad id) and `CGDisplayGetDisplayIDFromUUID` (0 for an unknown UUID). They live in **ColorSync**: `import ColorSync`. The round trip is correct for both displays | header, probe |
| UUID stability | Whether the UUID survives unplug, another port or a dock, and whether two identical monitors differ | live / not verified |
| Reconfiguration callback | `CGDisplayRegisterReconfigurationCallback`: called once per display **before** the change (`beginConfigurationFlag`, no details) and once per added, removed and online display **after** it. It needs an event loop. Calls with a removed display's id fail, so keep an id → UUID map from before | header |
| AppKit notification | `NSApplication.didChangeScreenParametersNotification`. Its order relative to the callback is not documented in the header; handle both, idempotently | header |
| Display id of an `NSScreen` | The `CGDirectDisplayID` property is macOS 26+. On 14 use `deviceDescription["NSScreenNumber"]`; it gave the right display for both screens | header, probe |
| `screensHaveSeparateSpaces` | On this Mac it returned **false before `NSApplication.shared` existed and true after**. Create the application first | probe |
| Window list order | `CGWindowListCopyWindowInfo(.optionOnScreenOnly)` is "ordered from front to back". Layer and bounds were readable without Screen Recording permission | header, probe |
| Hot key | `RegisterEventHotKey` for Control-Option-Command-Q returned success with no permission and no prompt. That the key arrives while another app is in front | probe; live |
| ScreenCaptureKit | macOS 12.3+. `SCContentFilter(desktopIndependentWindow:)` captures one window only, so our own output cannot feed back. `pointPixelScale`, `contentRect`, `captureResolution`, `ignoreShadowsSingleWindow` are 14.0+; HDR capture is 15.0+; `includedWindows` is 15.2+ | header |
| Frame time | `SCStreamFrameInfo.displayTime`: mach time "when the frame was displayed by the window server". `status` separates `complete` from `idle` (display did not change) | header |
| Capture permission | Screen Recording. `CGPreflightScreenCaptureAccess()` never prompts and returns false here; `CGRequestScreenCaptureAccess()` prompts, once | header, probe |
| Repeated consent, macOS 15+ | The system can show a further "bypass the system private window picker" alert. An Apple engineer names two ways round it: the system picker, or the Persistent Content Capture entitlement ([thread 765103](https://developer.apple.com/forums/thread/765103)). Apple describes that entitlement as for **VNC apps**, on request, macOS 14.4+ | Apple |
| How often it returns | Monthly in macOS 15, says the press. Behaviour in 26 | reported; not verified |
| Hiding from capture | A forum post says ScreenCaptureKit ignores `sharingType = .none` from 15.4. Not needed here: we capture a single window | reported |

Two consequences for the product:
1. **Activation policy.** The Presenter is planned as a regular app. If an engine's slideshow uses a native full-screen Space, a regular app's curtain may stay underneath. The spike therefore tests both policies. If only accessory works, M2 needs either an accessory app or a small helper process that owns the output window.
2. **Plan B brings a permission** that macOS 15+ may ask about again, possibly just before a show.

## Design

### Tool

Package `Spikes/output-window`: tools version 6.0, Swift 6 mode, `.macOS(.v14)`, Swift Testing, no dependencies.

```
Sources/OutputWindowKit/    logic; imports CoreGraphics and Foundation only
Sources/output-spike/       AppKit, ColorSync, Carbon, ScreenCaptureKit; as thin as possible
Tests/OutputWindowKitTests/
FINDINGS.md   .gitignore (runs/)
```

| Command | Does | Rows |
|---|---|---|
| `displays` | Lists displays: alias (`D1`, `D2`), UUID, name, bounds, pixels, Hz, built-in, main, mirrored; separate Spaces on or off | – |
| `self-check` | Builds the panel, **never orders it in**, prints level, behaviour, `canBecomeKey` and the ladder, and confirms that this process has no on-screen window | – |
| `safety --exit key\|mouse\|time\|control-c\|hangup\|stuck` | A 480×270 window on the target display, to prove the named exit **[C3]** | 0 |
| `pin --step <name>` | Full-display window; samples frame, display and stacking every 50 ms while the owner does the named action | 1–7 |
| `ladder --engine keynote\|powerpoint` | Waits for the show, then raises the window level by level until it is above. With `--level L`, tries only that level **[C1]** | 8, 9 |
| `cover --engine … --level L` | Curtain first, then the owner starts the show and later ends it; counts samples with the engine above | 11 |
| `reveal --engine … --level L --method order\|alpha\|fade [--cycles 10]` | Hides and shows the curtain over the running show | 10 |
| `capture --engine … [--output window\|cover --level L] [--ask]` | Captures the show window into ours; `window` is 960×540 on the other display, `cover` is full size over the show, as in production | 13–16 |
| `note <row> [--run <id>] yes\|no ["text"]` | Records what the owner saw in one run: the row's latest, unless `--run` names another. Prints the condition it was filed under. Refused if the row has no run. Rows 8K/8P also need `--space own\|shared\|unsure` **[C1, C4]** | all |
| `table` | Merges logs and notes into the results table | all |

Common options: `--display <uuid|D1|D2>` (required for commands that show a window), `--seconds N`, `--policy accessory|regular` (default accessory). `--step` is one of `still` (row 1), `cmdtab` (2), `mission` (3), `spaces`, `fullscreen` (4), `finder` (5), `replug`, `replug-port` (6), `sleep`, `lid`, `mirror` (7). Every measuring command ends by printing the exact `note` commands for its run.
Exit codes: 0 done, 1 failed, 2 usage or refused for safety, 3 permission missing.

### The window

`NSPanel` subclass, `[.borderless, .nonactivatingPanel]`, `canBecomeKey` and `canBecomeMain` false, `constrainFrameRect` returns its input. Behaviour: `canJoinAllSpaces`, `stationary`, `ignoresCycle`, `fullScreenAuxiliary`, `canJoinAllApplications`. `hidesOnDeactivate` false, `canHide` false, `animationBehavior` none, `isReleasedWhenClosed` false. Frame is `NSScreen.frame`, not `visibleFrame`. Shown with `orderFrontRegardless()`. (Type-checked for macOS 14 in Swift 6 mode; not shown.)

Content: a flat dark colour, a one-pixel white border (so cropping is visible), and a strip that is always present: `S4 test · closes in 42 s · Control-Option-Command-Q, or double-click`.

### Getting out: mandatory, built before anything else is shown

| Exit | How |
|---|---|
| Key | Control-Option-Command-Q through `RegisterEventHotKey`. If registration fails, no window is shown |
| Mouse | Double-click on the window (the panel must accept mouse events while visible) |
| Time | Default 60 s, allowed 5–300 s. No option turns it off. Uses wall-clock time, so sleep does not extend it |
| Control-C | `DispatchSource` signals for SIGINT, SIGTERM and SIGHUP on a background queue; closing Terminal also closes the window |
| Main thread stuck | A background timer calls `_exit` one second after an exit was requested, and two seconds after the time limit. When the process dies, macOS removes its windows (reasoned; row 0 checks it). `safety --exit stuck` blocks the main thread on purpose |

**Proof of each exit [C3].** `safety` logs the window's id at the start and `fired`, the exit that really ran, before it closes. `note 0` runs in a new process, after the first has ended: it looks for that window id in the window list and writes the tool result. The result is true only if `fired` is the exit named by `--exit` **and** the window is no longer listed. If the key does nothing and the time limit closes the window, the `key` line is therefore `doesn't`.

`pin`, `ladder`, `cover`, `reveal` and `capture` refuse (exit 2) until all six `accessory` lines of row 0 are `works` or `works with caveat`. With `--policy regular` they also need `regular/key` and `regular/mouse`; the other four exits do not depend on the activation policy (reasoned).

The tool refuses (exit 2) when:
- the target is the only active display, or is mirrored: Terminal would be covered;
- **[C6]** any visible layer-0 window of the frontmost app overlaps the target, or that app has no such window. The owner has just pressed Return, so the frontmost app is the Terminal. Read it (`NSWorkspace.frontmostApplication`) at the start, before the panel exists. There is no minimum size: refusing too often is harmless, and a small window of another app no longer matters. Message: "Move all Terminal windows to the other display".

It never captures a display, changes presentation options, hides the cursor or Dock, or quits or messages another app.

### Contracts (OutputWindowKit)

```swift
public struct Display: Equatable, Sendable { public let id: UInt32; public let uuid: String; public let bounds: CGRect; public let mirrored: Bool }
public struct Window: Equatable, Sendable { public let id, pid, layer: Int; public let bounds: CGRect; public let alpha: Double } // list order = front to back

public enum Placement: Equatable, Sendable { case show(on: Display), hide(reason: String) }
public func placement(target uuid: String, displays: [Display]) -> Placement

public enum Refusal: Error, Equatable { case unknownDisplay, onlyDisplay, mirrored, terminalOnTarget, terminalNotFound }
public func safetyCheck(target: String, displays: [Display], windows: [Window], terminalPID: Int?) throws(Refusal) -> Display

public enum Stacking: Equatable, Sendable { case top, below(engine: [Window], others: [Window]), notListed }
public func stacking(ours: Int, enginePID: Int?, on: Display, windows: [Window]) -> Stacking

public func showWindow(enginePID: Int, on: Display, baseline: [Window], now: [Window]) -> Window?
public func ladder(engineLayer: Int, named: [Int]) -> [Int]
public enum LevelResult: Equatable, Sendable { case clean, othersAbove(Int), failed }        // [C5] Int = samples affected
public func levelResult(_ samples: [Stacking]) -> LevelResult                                // no samples = failed
public func ladderResult(_ steps: [(level: Int, result: LevelResult)]) -> (level: Int, result: LevelResult)?   // nil = all failed
public enum Exit: String, Codable, CaseIterable, Sendable { case key, mouse, time, controlC = "control-c", hangup, stuck }
public func safetyResult(expected: Exit, fired: Exit?, windowListed: Bool) -> Bool           // [C3]
public struct FrameTiming: Sendable { public let shown, received, presented: Double }   // seconds, one clock
public enum Verdict: String, Codable, Sendable { case works, caveat = "works with caveat", no = "doesn't", ask = "look at the screen", notRun = "not run" }
public struct Condition: Hashable, Codable, Sendable { public let name: String; public let level: Int? }   // [C1] "accessory/order", 1000
public func verdict(row: String, condition: Condition, records: [Record]) -> Verdict
```

`Record` is one JSON line in `runs/` (ignored by git): time, row, run id, condition, `Bool?` tool result, `Bool?` owner result, `space` (row 8 notes only), numbers, note. An owner's record carries the run id and condition of the run it judges **[C1]**. Displays are logged as `D1`/`D2`, never by UUID; other apps by layer only; no paths. The console may show names.

Rules:
- **Placement.** Target missing or mirrored: order the window **out** at once, so macOS cannot leave it on the owner's screen. Target back: look it up by UUID, set the frame again, order front. Run on both display signals; repeating it is harmless.
- **Stacking.** Consider windows in list order that overlap the target by at least 1% and have alpha > 0. **[C5]** A sample fails if an engine window is above ours, if ours is not listed, or if our frame or alpha is wrong. A sample with only other apps' windows above is a pass that counts towards `othersAbove`, which makes the verdict a caveat. This holds for every row that samples stacking. Reason: the question is whether we can cover the engine; a passing notification must not turn that into "compositor needed", but the audience would see it, so it must not disappear from the table.
- **Show window.** The frontmost engine window that covers ≥ 95% of the target now and did not in the baseline, which is taken before the owner starts the show. This keeps a maximised editor from counting as a show. Engines are found by bundle id through `NSRunningApplication`; not running means exit 1, never launch.
- **Ladder.** Candidates: status, pop-up, screen saver, the engine's layer, engine's layer + 1, shielding. Drop those below the engine's layer, **then** limit each to shielding + 1 (just below the cursor level), remove duplicates, sort. Each level is held for 3 s and sampled every 50 ms.
  - **[C2]** If the engine is above the limit, exactly one level is left: the limit itself. It is tried and sampled like any other, so the verdict comes from an observation, not from arithmetic. We expect `doesn't`. The result carries `engineLayer`, and the note says "engine above the highest level we use".
  - **[C5]** The ladder stops at the first **clean** level (every sample `top`). It does not stop at a level with only other apps above, because a higher one may cover those too, such as menu bar items. Without a clean level, the result is the lowest level with only others above, as a caveat. If every level fails, the tool result is false.
  - `--level L` uses the same sampling for one level, limited in the same way.
- **Losing the subject.** If the show window disappears during `ladder`, `reveal` or `capture`, the run ends as "not measured" (no tool result), never as a pass.
- **Coordinates.** The window list and `CGDisplayBounds` start at the top left of the main display, AppKit at the bottom left. Compare in the first system only.

### What the tool measures, what the owner judges, and the verdict

#### Conditions and evidence [C1, C3]

**One table line per row and condition.** A run under one condition never changes the line of another.

| Rows | Condition | Lines always shown, `not run` until measured |
|---|---|---|
| 0 | policy/exit | `accessory/` with each of the six exits; `regular/key`, `regular/mouse` |
| 1–7 | policy/step | `accessory/` with each step; `regular/fullscreen` |
| 8, 9 | policy; plus the level if `--level` was given | `accessory`, `regular` |
| 10 | policy/method, plus the level | `accessory/order`, `accessory/alpha`, `accessory/fade` |
| 11 | policy, plus the level | `accessory` |
| 13–15 | policy/output, plus the level for `cover` | `accessory/window`, `accessory/cover` |
| 16 | none | one line |

The table gets a `Condition` column, printed as `accessory/order @1000`. A line without a level is a placeholder and disappears once the same condition has a line with one; in rows 8 and 9 it is the full ladder and stays. Other conditions appear when measured.

**Which run a line shows.** The latest run with a tool result for that row and condition. A run that ended as "not measured" does not replace an older result; the note then says "a later run gave no result". If older runs of the same condition had the opposite result, the note says how many. A condition with only unmeasured runs is `not run`.

**What counts within that run.** Each run writes exactly one record with a tool result per row; steps and samples have none. The numbers come from that record only, and the owner's answer only from notes on that run (the latest one, if several). Numbers from different records or runs are never merged.

**Verdict of a line:**
- `works`: tool result true **and** owner's `yes`.
- `works with caveat`: the same, but other apps were above, or the `yes` has text.
- `doesn't`: either one is negative.
- `look at the screen`: the owner has not answered.
- Row 14 is the exception: the tool alone decides, `works` if the median is ≤ 50 ms (question 2).

Setting a property, or an API call that succeeds, is never evidence.

**There is no overall verdict per row in the table**, because no single observation would support one. For the decision, read them like this:
- Row 0 passes when all six `accessory` lines pass.
- Rows 1–7 pass for a policy when each measured step passes. An unmeasured step is named as untested.
- Rows 9 and 11 pass **for a policy and level**.
- Row 10 passes for a policy and level when **at least one** method passes; name the methods.
- `works with caveat` counts as a pass, and the caveat is repeated in the decision. `look at the screen` and `not run` are neither pass nor failure.

`runs/` describes one output display. For another display, start with an empty `runs/` folder.

| Id | Capability | Tool measures | Owner judges |
|---|---|---|---|
| 0 | Each exit works, six lines **[C3]** | Exit that fired is the one named; window no longer listed | It closed when you used that exit, at once (`time`: after 5 s; `stuck`: about 7 s) |
| 1 | Fills the chosen display | Frame = display bounds; `top` | Border visible on all four sides; menu bar covered |
| 2 | Cmd-Tab | Frame, display and stacking in every sample | Never moved or vanished |
| 3 | Mission Control | same | same |
| 4 | Spaces switching, also to a full-screen app on that display | same | same |
| 5 | Finder in use; focus not taken | same, plus frontmost app unchanged when the window appears | Typing reaches Finder |
| 6 | Unplug and replug | UUID equal before and after; id change; time from "added" callback to correct frame | Laptop never covered; window returned. `replug-port`: the same in another port |
| 7 | Sleep, lid closed, mirroring on/off | Placement decisions logged | Nothing stuck |
| 8K/8P | The tool found the real slideshow window **[C4]** | A show window on the target; its layer, bounds, count of engine windows. False if the show covers another display instead; not measured if no show appears in 60 s | `yes`: the slideshow was on the display and at the size the tool printed. `no`: it was not. **Separately** `--space`: `own` if Mission Control shows the slideshow as its own thumbnail in the Spaces bar, `shared` if not, `unsure` otherwise. The Space goes into the note and never changes the verdict |
| 9K/9P | Curtain above the running show | Level found by the ladder, engine's layer, `othersAbove` | Slide really hidden |
| 10K/10P | Reveal and hide without flicker | Time from call to first matching sample | No flash, per method; slow-motion phone video |
| 11K/11P | Curtain holds while the show starts and ends | Samples with the engine above, longest run in ms | No editor, desktop or end screen seen |
| 13K/13P | Capture delivers frames, also while covered | Complete frames per second, longest gap | Picture moves |
| 14K/14P | Capture latency | Median and p95 of `presented − shown` | – (tool only) |
| 15K/15P | Capture quality | Captured pixels vs display pixels | Text sharp, colours and motion right |
| 16 | Capture permission | Preflight before and after | Which app the prompt named; any second alert |

Row 12 is unused, to keep the ids stable.
Sampling every 50 ms can miss a short flash. Rows 10 and 11 therefore depend on the owner's video, and the table says so.

**Latency.** `shown` = `displayTime`; `received` = callback time; `presented` = `targetTimestamp` of the first display-link tick after the frame was handed to the display layer. This is an estimate: it leaves out the panel and does not prove that the frame made that tick. FINDINGS must call it "estimated". Only `complete` frames count, so the deck needs a playing video. Frames go to `AVSampleBufferDisplayLayer.sampleBufferRenderer` (14.0+, safe off the main thread per the header), marked to display immediately. Stream: 60 fps, native pixels, cursor off, shadows ignored, queue depth 4.

### Decision rule for FINDINGS

A **configuration** is a policy and a level L. It passes if, **for both engines**, rows 9, 10 and 11 pass at that policy and at L itself **[C1]**. Row 9 is met at L by a ladder that ended at L or by a `--level L` run. Passing at a lower level does not prove L, so L (the higher of the two ladder results) is measured for the other engine too.

- **Curtain works:** a configuration passes with `accessory`. For `regular`, add one of: "also regular" (it passes too), "**accessory only**" (its full ladder is `doesn't` for an engine), or "regular not settled". Accessory only is flagged for M2: helper process or accessory app.
- **Compositor needed:** with `accessory`, for at least one engine, one of these is `doesn't`: the full ladder of row 9; rows 9 or 11 at L and again at shielding level; or all three methods of row 10 at L. Then 13–16 say whether Plan B is usable. If the `cover` line of 13 fails, Plan B also needs a second or virtual display, which goes back to the owner.
- **Not decided:** anything else. Name the missing lines.
- `capture` is run in any case if time allows: its result is needed for Phase 3.

## Edge cases and failure modes

| Case | Handling |
|---|---|
| One display only | Refuse. Tests cover it |
| Target is the main display (menu bar, Dock) | Allowed. **On this Mac the external display is the main one today**, so this is the normal case. Row 1 checks that the menu bar is covered |
| Mirrored target | Refuse at start; hide if it happens during a run |
| Lid closed | The built-in display disappears. If only the target is left, hide, because Terminal has moved there |
| Target removed while the window is on it | Hide at once; keep the process and time limit running; show again on return |
| Replug reports several callbacks | Idempotent placement; one log line per actual change |
| Same monitor returns with another UUID | Stay hidden, print both aliases, row 6 `doesn't` |
| Resolution or arrangement changes | Same placement path; frame set again |
| Engine at or above shielding level | At shielding or shielding + 1 a level may still pass, by sampling. Above that, only the limit is tried **[C2]**; a failed ladder is a result, not an error |
| Engine reorders itself to the front at the same level | One sample with the engine above fails the level |
| Engine stops drawing while covered | Row 13 with `--output cover`; also watch in row 10 for a stale first frame |
| Show appears on the wrong display | `showWindow` returns nil; after 60 s print where engine windows are, exit 1 |
| No Screen Recording permission | Exit 3 before any ScreenCaptureKit call; only `--ask` may prompt |
| Stream stopped by the system or user | Log the error code, close the window, exit 1 |
| "Displays have separate Spaces" off | Printed by `displays` and recorded in FINDINGS; not changed by the tool |

## Units of work

One branch and pull request per unit, stacked. No attribution lines in commits. No absolute home paths, user names or display UUIDs in any committed file.

**No unit may show a window, launch an engine, or run any subcommand except `--help`, `displays`, `self-check`, `note` and `table`.** Tests never create an `NSWindow`, never call ScreenCaptureKit and never call `CGRequestScreenCaptureAccess`.

| Unit | Owns | Depends on | Model / effort |
|---|---|---|---|
| **U1 Logic and results** | `Package.swift`, `.gitignore`, `Sources/OutputWindowKit/**`, `Tests/**` except `CaptureTests.swift`, `FINDINGS.md`, `Sources/output-spike/main.swift` with `displays`, `note`, `table`. **Then C1 to C6**, except the live parts of C3 (the exits, the check of the window list in `note 0`) and reading the frontmost app, which are U2 | – | Sonnet / high |
| **U2 Window, exits, pin, curtain** | `Sources/output-spike/**` except `Capture*.swift`; may extend the kit and its tests | U1 | Opus / medium: a mistake can trap the owner behind a window |
| **U3 Capture** | `Sources/output-spike/Capture*.swift`, `Tests/OutputWindowKitTests/CaptureTests.swift`, the `capture` case in `main.swift` | U2 | Sonnet / high |

**U1 tests**
- `placement`: present, missing, returned with a new id, mirrored, moved.
- `safetyCheck`: every refusal, and the accepted case with the target as main display. **[C6]** The frontmost app has two windows and only the second is on the target: refused. A small window of another app is in front: ignored. No window, or no pid: `terminalNotFound`.
- `stacking`: top; engine above; other app above; invisible window above; window on the other display; ours not listed.
- `showWindow`: maximised editor in the baseline, new window, reused window that grew, wrong display.
- `ladder`: engine at 0, 1000, shielding, shielding + 1 and shielding + 2; the last two give only the limit **[C2]**.
- `levelResult` and `ladderResult` **[C5]**: all top; one engine sample; not listed; others only; no samples; others only at 25 then clean at 1000 gives 1000; others only everywhere gives the lowest with a caveat; all failed.
- `safetyResult` **[C3]**: each exit as named; time limit fired instead of the key; nothing fired; window still listed.
- `verdict`: each row type; tool only; note on another run is ignored; `not run` for every line of an empty log.
- Conditions **[C1]**: accessory passes, then regular fails: two lines, both kept. `order` passes, then `fade` fails: the same. Same condition at two levels: two lines. Pass, then an unmeasured run: the pass stays, with the remark. Fail, then pass: `works`, with "1 earlier run failed". Numbers come from the result record only. A note without a run is refused; `--run` files under that run's condition.
- Row 8 **[C4]**: `--space` is required, is refused on other rows, and does not cause a caveat.
- Argument parsing; log records contain no directory and no UUID; `|` escaped in the table.

**U2 tests** (against protocols for clock, window list and window; no real window)
- Measuring commands refuse until row 0 is proven for the policy in use **[C3]**.
- Each exit closes the window once; the time limit cannot be switched off or set above 300; failed hot-key registration shows nothing; a blocked main thread leads to the forced exit (injected function).
- Ladder stops at the first clean level; one engine sample fails a level; a vanished show is "not measured".
- Display removed: hidden before anything else happens; returned: frame set, then ordered front.

**U3 tests:** statistics for 0, 1 and 100 timings; idle frames ignored; gaps; clock conversion from mach ticks; no permission gives exit 3 without touching the stream (fake).

**Acceptance, each unit**
```
swift build --package-path Spikes/output-window
swift test --package-path Spikes/output-window
Spikes/output-window/.build/debug/output-spike displays      # lists the connected displays
Spikes/output-window/.build/debug/output-spike table         # every line "not run"
Spikes/output-window/.build/debug/output-spike self-check    # U2, U3: "on-screen windows of this process: 0"
scripts/test.sh                                              # still passes
grep -rnE "/Users/|[0-9A-F]{8}-[0-9A-F]{4}-" Spikes/output-window --exclude-dir=.build --include='*.swift' --include='*.md'   # only made-up test UUIDs
```
Before the live stage, a fresh reviewer reads the exit code paths of U2.

## Live run sheet (owner, about 75–90 minutes)

You need: the second display; Keynote and PowerPoint, each with a copy of a deck of at least 3 slides, one with a playing video; a phone that films in slow motion. Save your work. `T` is the tool's path, `D` the output display's alias.

**If a test window is in the way: Control-Option-Command-Q, or double-click it, or wait. It closes by itself after at most 5 minutes.**

1. Put Terminal on the display that is **not** the output. Run `T displays`; note `D` and whether separate Spaces are on.
2. **[C3]** `T safety --exit key --display D`, with Finder in front; then with `mouse`, `control-c`, `hangup` (close the Terminal window, open a new one), and with `time` and `stuck` using `--seconds 5` (do nothing). After **each** one: `T note 0 yes` if it closed as named, otherwise `no`. Repeat `key` and `mouse` with `--policy regular`. **If one says `doesn't`, stop here and report it.** The other commands refuse until this is done.
3. `T pin --step still --display D`. Border visible on all sides, menu bar covered? Each command prints the `note` lines to use. **Answer before you start the next run.**
4. `--step cmdtab`: switch apps ten times. `--step mission`: open and close Mission Control. `--step spaces`: switch desktops. `--step fullscreen`: put Safari in full screen on the output display; repeat with `--policy regular`. `--step finder`: open folders, rename a file.
5. `T pin --step replug --display D --seconds 180`: pull the cable, wait 10 s, plug it in. `--step replug-port`: the same into another port, if there is one. Did the window ever cover the laptop?
6. Optional: `--step sleep`, `--step lid`, `--step mirror` (turn mirroring on and off).
7. **Ladders [C1].** Open the Keynote deck with the editor on the laptop. `T ladder --engine keynote --display D`, and start the show when asked. When it ends, leave the show running and open Mission Control. **[C4]** `T note 8K yes --space own` if the slideshow has its own thumbnail in the Spaces bar at the top, `--space shared` if not. Then answer 9K: was the slide really hidden? End the show and repeat with `--policy regular`. Do the same for PowerPoint (8P, 9P).
8. **Common level L** = the higher of the two `accessory` levels. For the engine whose ladder ended lower: `T ladder --engine … --level L --display D`, and answer row 9.
9. For each engine: `T cover --engine … --level L --display D`. Start the show under the curtain and end it with Escape when asked. Film the output.
10. For each engine, with the show running: `T reveal --engine … --level L --method order --display D`, then `alpha`, then `fade`. Film and answer each. Watch for flashes and for an old slide in the first frame. If both ladders passed with `regular`, repeat 8 to 10 with `--policy regular`. If row 9 or 11 fails at L, try it once more at shielding level (`self-check` prints it).
11. Capture: start the show on a slide with a playing video. `T capture --engine keynote --display D --ask`. Allow the permission, **note which app the prompt names**, restart Terminal if asked, and run it again. Then with `--output cover --level L`. Is the text sharp and the video smooth? Repeat for PowerPoint. Note any second alert.
12. `T table`. Copy the table and your notes into `FINDINGS.md`, without client deck names.
13. Clean up: System Settings → Privacy & Security → Screen & System Audio Recording → turn Terminal off.

## Risks

1. **An engine may use a native full-screen Space.** Then a regular app's curtain may stay below at any level. Both policies are tested.
2. **A covered engine may stop drawing.** Then the reveal shows an old frame and `--output cover` captures nothing new. This affects the curtain and Plan B alike.
3. **Trapping the owner.** At shielding level the window covers almost everything, so several separate exits, a hard time limit, refusal on a single display, and row 0 proven before anything else runs.

Also: results hold for macOS 26.7 only; 14 and 15 stay untested.

## Questions

| # | Question | Recommendation |
|---|---|---|
| 1 | When can you give 75–90 minutes with the second display? | The same session as S2/S3: the decks and shows are then already set up |
| 2 | What delay is acceptable if we need the compositor? | 50 ms (3 frames at 60 Hz) as the limit; sound and picture would then have to be aligned |
| 3 | May Terminal get Screen Recording permission for the session? | Yes, and remove it in step 13. While it is on, anything run from that Terminal can record the screen |
| 4 | Is the output at events ever mirrored with another screen (for example a recorder)? | If yes, tell us now: this spike refuses mirrored outputs, and M2 would need a rule |

None blocks the static stage.

## Not verified

- Everything marked live or reported, above all the level and Space that Keynote and PowerPoint use for their shows.
- Whether the hot key and the double-click reach the tool while another app is active (row 0).
- Whether display-link timestamps and `displayTime` share one clock base; U3 converts both to seconds and checks that differences are plausible.
- Behaviour on macOS 14 and 15, and how often macOS 26 repeats the capture consent.
