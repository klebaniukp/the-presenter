# Spec: spike S4, output window and curtain

Status: ready for the static stage (2026-12-22). No source changed; no window opened, no prompt raised, neither engine launched.

Labels: **header** = verified by reading the macOS 27 SDK in Xcode 27; **probe** = verified by a small program run on macOS 26.7 that opens no window; **Apple** = Apple page fetched 2026-12-22; **reported** = third-party text, not checked; **reasoned** = inferred; **live** = only the live stage can tell.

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
| `safety` | A 480×270 window on the target display, to try every exit | 0 |
| `pin --step <name>` | Full-display window; samples frame, display and stacking every 50 ms while the owner does the named action | 1–7 |
| `ladder --engine keynote\|powerpoint` | Waits for the show, then raises the window level by level until it is above | 8, 9 |
| `cover --engine … --level L` | Curtain first, then the owner starts the show and later ends it; counts samples with the engine above | 11 |
| `reveal --engine … --level L --method order\|alpha\|fade [--cycles 10]` | Hides and shows the curtain over the running show | 10 |
| `capture --engine … [--output window\|cover] [--ask]` | Captures the show window into ours; `window` is 960×540 on the other display, `cover` is full size over the show, as in production | 13–16 |
| `note <row> yes\|no ["text"]` | Records what the owner saw | all |
| `table` | Merges logs and notes into the results table | all |

Common options: `--display <uuid|D1|D2>` (required for commands that show a window), `--seconds N`, `--policy accessory|regular` (default accessory). `--step` is one of `still`, `cmdtab`, `mission`, `spaces`, `finder`, `replug`, `other`, for rows 1 to 7.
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
| Main thread stuck | A background timer calls `_exit` one second after an exit was requested, and two seconds after the time limit. When the process dies, macOS removes its windows (reasoned; row 0 checks it) |

The tool refuses (exit 2) when:
- the target is the only active display, or is mirrored: Terminal would be covered;
- the frontmost ordinary window (layer 0) is on the target display, which is where Terminal probably is. Message: "Move Terminal to the other display".

It never captures a display, changes presentation options, hides the cursor or Dock, or quits or messages another app.

### Contracts (OutputWindowKit)

```swift
public struct Display: Equatable, Sendable { public let id: UInt32; public let uuid: String; public let bounds: CGRect; public let mirrored: Bool }
public struct Window: Equatable, Sendable { public let id, pid, layer: Int; public let bounds: CGRect; public let alpha: Double } // list order = front to back

public enum Placement: Equatable, Sendable { case show(on: Display), hide(reason: String) }
public func placement(target uuid: String, displays: [Display]) -> Placement

public enum Refusal: Error, Equatable { case unknownDisplay, onlyDisplay, mirrored, terminalOnTarget }
public func safetyCheck(target: String, displays: [Display], windows: [Window]) throws(Refusal) -> Display

public enum Stacking: Equatable, Sendable { case top, below(engine: [Window], others: [Window]), notListed }
public func stacking(ours: Int, enginePID: Int?, on: Display, windows: [Window]) -> Stacking

public func showWindow(enginePID: Int, on: Display, baseline: [Window], now: [Window]) -> Window?
public func ladder(engineLayer: Int, named: [Int]) -> [Int]
public struct FrameTiming: Sendable { public let shown, received, presented: Double }   // seconds, one clock
public enum Verdict: String, Codable, Sendable { case works, caveat = "works with caveat", no = "doesn't", ask = "look at the screen", notRun = "not run" }
public func verdict(row: String, records: [Record]) -> Verdict
```

`Record` is one JSON line in `runs/` (ignored by git): time, row, run id, `Bool?` tool result, `Bool?` owner result, numbers, note. Displays are logged as `D1`/`D2`, never by UUID; other apps by layer only; no paths. The console may show names.

Rules:
- **Placement.** Target missing or mirrored: order the window **out** at once, so macOS cannot leave it on the owner's screen. Target back: look it up by UUID, set the frame again, order front. Run on both display signals; repeating it is harmless.
- **Stacking.** Consider windows in list order that overlap the target by at least 1% and have alpha > 0. Engine windows above ours mean failure. Others are reported as a caveat with their layer.
- **Show window.** The frontmost engine window that covers ≥ 95% of the target now and did not in the baseline, which is taken before the owner starts the show. This keeps a maximised editor from counting as a show. Engines are found by bundle id through `NSRunningApplication`; not running means exit 1, never launch.
- **Ladder.** Sorted and unique: status, pop-up, screen saver, the engine's layer, engine's layer + 1, shielding; nothing below the engine's layer; values clamped to shielding + 1. Each step is held for 3 s and sampled every 50 ms. A level passes only if **every** sample is `top`. The ladder stops at the first pass.
- **Losing the subject.** If the show window disappears during `ladder`, `reveal` or `capture`, the run ends as "not measured", never as a pass.
- **Coordinates.** The window list and `CGDisplayBounds` start at the top left of the main display, AppKit at the bottom left. Compare in the first system only.

### What the tool measures, what the owner judges, and the verdict

`works` needs **both** a passing tool result and the owner's `yes`. Only one of them: `look at the screen`. Either negative: `doesn't`. `caveat`: both positive, but other windows were above, or the owner's `yes` has text. No record: `not run`. Setting a property or an API call succeeding is never evidence. If a row was measured several times, the latest run counts and its owner note must be newer than the measurement.

| Id | Capability | Tool measures | Owner judges |
|---|---|---|---|
| 0 | Every exit works | Which exit fired; owner records one `yes` after all five | Window really gone |
| 1 | Fills the chosen display | Frame = display bounds; `top` | Border visible on all four sides; menu bar covered |
| 2 | Cmd-Tab | Frame, display and `top` in every sample | Never moved or vanished |
| 3 | Mission Control | same | same |
| 4 | Spaces switching, also to a full-screen app on that display | same | same |
| 5 | Finder in use; focus not taken | same, plus frontmost app unchanged when the window appears | Typing reaches Finder |
| 6 | Unplug and replug | UUID equal before and after; id change; time from "added" callback to correct frame | Laptop never covered; window returned |
| 7 | Sleep, lid closed, mirroring on/off | Placement decisions logged | Nothing stuck |
| 8K/8P | Show window found | Its layer, bounds, count of engine windows | Own Space in Mission Control or not |
| 9K/9P | Curtain above the running show | Lowest passing level, per policy | Slide really hidden |
| 10K/10P | Reveal and hide without flicker | Time from call to first matching sample | No flash, per method; slow-motion phone video |
| 11K/11P | Curtain holds while the show starts and ends | Samples with the engine above, longest run in ms | No editor, desktop or end screen seen |
| 13K/13P | Capture delivers frames, also while covered | Complete frames per second, longest gap | Picture moves |
| 14K/14P | Capture latency | Median and p95 of `presented − shown` | – (tool only) |
| 15K/15P | Capture quality | Captured pixels vs display pixels | Text sharp, colours and motion right |
| 16 | Capture permission | Preflight before and after | Which app the prompt named; any second alert |

Row 14 is the one exception to the two-part rule: `works` if the median is ≤ 50 ms (question 2).
Row 12 is unused, to keep the ids stable.
Sampling every 50 ms can miss a short flash. Rows 10 and 11 therefore depend on the owner's video, and the table says so.

**Latency.** `shown` = `displayTime`; `received` = callback time; `presented` = `targetTimestamp` of the first display-link tick after the frame was handed to the display layer. This is an estimate: it leaves out the panel and does not prove that the frame made that tick. FINDINGS must call it "estimated". Only `complete` frames count, so the deck needs a playing video. Frames go to `AVSampleBufferDisplayLayer.sampleBufferRenderer` (14.0+, safe off the main thread per the header), marked to display immediately. Stream: 60 fps, native pixels, cursor off, shadows ignored, queue depth 4.

### Decision rule for FINDINGS

- **Curtain works:** 9 and 11 work for both engines, and 10 works with at least one method. Use the highest of the two lowest passing levels.
- **Curtain works, accessory only:** the same, but it fails with `--policy regular`. Flag it for M2 (helper process or accessory app).
- **Compositor needed:** 9 or 11 fails at every level for an engine, or 10 fails with all three methods. Then 13–16 say whether Plan B is usable. If 13 fails while covered, Plan B also needs a second or virtual display, which goes back to the owner.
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
| Engine at or above shielding level | Ladder reports no pass; that is a result, not an error |
| Engine reorders itself to the front at the same level | Every sample must be `top`, so equal level fails honestly |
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
| **U1 Logic and results** | `Package.swift`, `.gitignore`, `Sources/OutputWindowKit/**`, `Tests/**` except `CaptureTests.swift`, `FINDINGS.md`, `Sources/output-spike/main.swift` with `displays`, `note`, `table` | – | Sonnet / high |
| **U2 Window, exits, pin, curtain** | `Sources/output-spike/**` except `Capture*.swift`; may extend the kit and its tests | U1 | Opus / medium: a mistake can trap the owner behind a window |
| **U3 Capture** | `Sources/output-spike/Capture*.swift`, `Tests/OutputWindowKitTests/CaptureTests.swift`, the `capture` case in `main.swift` | U2 | Sonnet / high |

**U1 tests**
- `placement`: present, missing, returned with a new id, mirrored, moved.
- `safetyCheck`: every refusal, and the accepted case with the target as main display.
- `stacking`: top; engine above; other app above; invisible window above; window on the other display; ours not listed.
- `showWindow`: maximised editor in the baseline, new window, reused window that grew, wrong display.
- `ladder`: engine at 0, 1000, shielding, and above shielding.
- `verdict`: each row type; tool only; owner only; stale owner note; `not run` for every row of an empty log.
- Argument parsing; log records contain no directory and no UUID; `|` escaped in the table.

**U2 tests** (against protocols for clock, window list and window; no real window)
- Each exit closes the window once; the time limit cannot be switched off or set above 300; failed hot-key registration shows nothing; a blocked main thread leads to the forced exit (injected function).
- Ladder stops at the first full pass; one bad sample fails a level; a vanished show is "not measured".
- Display removed: hidden before anything else happens; returned: frame set, then ordered front.

**U3 tests:** statistics for 0, 1 and 100 timings; idle frames ignored; gaps; clock conversion from mach ticks; no permission gives exit 3 without touching the stream (fake).

**Acceptance, each unit**
```
swift build --package-path Spikes/output-window
swift test --package-path Spikes/output-window
Spikes/output-window/.build/debug/output-spike displays      # lists the connected displays
Spikes/output-window/.build/debug/output-spike table         # every row "not run"
Spikes/output-window/.build/debug/output-spike self-check    # U2, U3: "on-screen windows of this process: 0"
scripts/test.sh                                              # still passes
grep -rnE "/Users/|[0-9A-F]{8}-[0-9A-F]{4}-" Spikes/output-window --include='*.swift' --include='*.md'   # only made-up test UUIDs
```
Before the live stage, a fresh reviewer reads the exit code paths of U2.

## Live run sheet (owner, about 60–75 minutes)

You need: the second display; Keynote and PowerPoint, each with a copy of a deck of at least 3 slides, one with a playing video; a phone that films in slow motion. Save your work. `T` is the tool's path, `D` the output display's alias.

**If a test window is in the way: Control-Option-Command-Q, or double-click it, or wait. It closes by itself after at most 5 minutes.**

1. Put Terminal on the display that is **not** the output. Run `T displays`; note `D` and whether separate Spaces are on.
2. `T safety --display D`, five times: leave by the key (with Finder in front), a double-click, Control-C, waiting, and closing the Terminal window. All five worked? `T note 0 yes`. **If one failed, stop here and report it.**
3. `T pin --step still --display D`. Border visible on all sides, menu bar covered? `T note 1 yes` or `no "what you saw"`. Do the same after each step below.
4. `--step cmdtab`: switch apps ten times. `--step mission`: open and close Mission Control. `--step spaces`: switch desktops, then put Safari in full screen on the output display. `--step finder`: open folders, rename a file.
5. `T pin --step replug --display D --seconds 180`: pull the cable, wait 10 s, plug it in; then again in another port if there is one. Did the window ever cover the laptop?
6. Optional, `--step other`: close the lid, sleep and wake, turn mirroring on and off.
7. Keynote: open the deck with the editor on the laptop. `T ladder --engine keynote --display D`, then start the show when asked. Note the level it reports. In Mission Control, is the show its own Space? Repeat with `--policy regular`.
8. End the show. `T cover --engine keynote --level L --display D`: start the show under the curtain, end it with Escape when asked. Film the output.
9. Start the show. `T reveal --engine keynote --level L --method order --display D`, then `alpha`, then `fade`. Film each. Watch for flashes and for an old slide in the first frame.
10. Repeat 7 to 9 with `--engine powerpoint`.
11. Capture: start the show on a slide with a playing video. `T capture --engine keynote --display D --ask`. Allow the permission, **note which app the prompt names**, restart Terminal if asked, and run it again. Then with `--output cover`. Is the text sharp and the video smooth? Repeat for PowerPoint. Note any second alert.
12. `T table`. Copy the table and your notes into `FINDINGS.md`, without client deck names.
13. Clean up: System Settings → Privacy & Security → Screen & System Audio Recording → turn Terminal off.

## Risks

1. **An engine may use a native full-screen Space.** Then a regular app's curtain may stay below at any level. Both policies are tested.
2. **A covered engine may stop drawing.** Then the reveal shows an old frame and `--output cover` captures nothing new. This affects the curtain and Plan B alike.
3. **Trapping the owner.** At shielding level the window covers almost everything, so five separate exits, a hard time limit, refusal on a single display, and row 0 before anything else.

Also: results hold for macOS 26.7 only; 14 and 15 stay untested.

## Questions

| # | Question | Recommendation |
|---|---|---|
| 1 | When can you give 60–75 minutes with the second display? | The same session as S2/S3: the decks and shows are then already set up |
| 2 | What delay is acceptable if we need the compositor? | 50 ms (3 frames at 60 Hz) as the limit; sound and picture would then have to be aligned |
| 3 | May Terminal get Screen Recording permission for the session? | Yes, and remove it in step 13. While it is on, anything run from that Terminal can record the screen |
| 4 | Is the output at events ever mirrored with another screen (for example a recorder)? | If yes, tell us now: this spike refuses mirrored outputs, and M2 would need a rule |

None blocks the static stage.

## Not verified

- Everything marked live or reported, above all the level and Space that Keynote and PowerPoint use for their shows.
- Whether the hot key and the double-click reach the tool while another app is active (row 0).
- Whether display-link timestamps and `displayTime` share one clock base; U3 converts both to seconds and checks that differences are plausible.
- Behaviour on macOS 14 and 15, and how often macOS 26 repeats the capture consent.
