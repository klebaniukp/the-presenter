# Spec: spikes S2 (Keynote) and S3 (PowerPoint)

Status: ready for stage 1 (2026-12-22). Planner report; no source changed, neither app launched.

Labels: **sdef** = verified 2026-12-22 by reading the output of `sdef` for the installed app (Keynote 14.5, PowerPoint 16.114.1); **verified** = another executed check, named; **reasoned** = inferred; **live** = only stage 2 can tell. "In the dictionary" never means "works".

## Goal and non-goals

Goal: numbers and verdicts on whether The Presenter can drive both apps by Apple Events without focus, in the terms the core needs (`started`, position, `isAtEnd`, `ended`, `failed`).

Non-goals: the real `KeynoteEngine`/`PowerPointEngine` (M5/M6), the curtain (S4), deck-to-deck timing (S5), safe-mode quality (S6). No code is shared with `Packages/`.

## Current behaviour

No `Spikes/` folder exists. `scripts/test.sh` only globs `Packages/*`, so spikes need their own test commands. `scripts/list-windows.swift` already reads window owner, layer and bounds without Screen Recording permission; reuse that approach.

The player contract is not on this branch; it was read from `work-tracker/M1-core-domain/spec.md` on `feat/m1-3-transitions`. What the spikes must answer for it:

| Contract | Question for the spikes |
|---|---|
| `started` = requested slide really visible | Which signal is true only then: command reply, position read, or the slideshow window appearing? |
| `Position.slide` is 1-based, file order, hidden slides included | Which property gives that number when slides are hidden? |
| `isAtEnd` = the next Next ends the deck; false if unknown | Can we know that builds are used up? |
| `ended` / `failed` | What changes when the show ends, crashes or meets a dialog, and how fast do we see it? |
| `goTo(slide:)` during a show | Is there any command for it? |

## Dictionary findings

### Five that matter most

1. **Neither dictionary can choose a display (sdef).** Keynote has nothing about displays, presenter display or "play in window". PowerPoint's `slide show settings` has no monitor property. This contradicts discovery 01 §7 ("PowerPoint has per-presentation 'show on monitor' settings") as far as scripting goes. Possible substitute in PowerPoint only: `slide show window` has settable `bounds`, `left position`, `top`, `width`, `height`.
2. **Keynote's `playing` is hidden and marked deprecated (sdef):** it is on the `application` in the "Compatibility Suite", whose description is "Deprecated Keynote application properties and verbs.", with `hidden="yes"`. It is the only play-state property. Discovery lists it as an ordinary property.
3. **PowerPoint exposes no click index or click count (sdef; confirms discovery).** The `effect` and `timing` classes do not expose the trigger either, so clicks cannot be counted from `timeline`. Two substitutes: `print steps` on `slide` (sdef), and counting click effects in the PPTX XML (our own parser).
4. **PowerPoint's `go to slide` is declared for the class `view`, not `slide show view` (sdef).** `go to next slide`, `go to previous slide`, `go to first slide`, `go to last slide` and `exit slide show` are declared for `slide show view`. Jumping during a show is unproven and the core needs it (`returnTo` → `goTo`).
5. **PowerPoint cannot suppress alerts (sdef):** there is no `display alerts` property. Only `automation security` (value `msoAutomationSecurityForceDisable`), `start up dialog` and `update links` touch the subject.

### S2 Keynote

| Checklist line | In the dictionary (sdef) | Note |
|---|---|---|
| Open a .key | `open` (standard suite) | No option to suppress warnings |
| Start from slide 1 | `start` with optional `from` (type `slide`); direct parameter is a `document` | Confirms discovery |
| Next / previous | `show next` "Advance one build or slide."; `show previous` "Go to the previous slide." | The texts differ: previous may skip builds. **Live** |
| Addressed to the document | `document` responds to `show next` / `show previous`; so does `application`, through separate "classic" handlers | Neither command declares a direct parameter. Try both forms |
| Stop | `stop` (document); hidden `stop slideshow` (application) | |
| Is it playing | `playing` (application, hidden, read-only) | Finding 2. No per-document value |
| Current slide | `current slide` on `document`: "The currently selected slide, or the slide that would display if the presentation was started." | The text describes the editor, not a running show. Whether it follows the show is **live** and critical |
| Slide number | `slide number` on `slide`: "index of the slide in the document" | Looks like file order. `skipped` is a separate property |
| Slide count | count of `slide` elements (`count`, standard suite) | |
| Notes | `presenter notes` on `slide`, `rich text` | Request plain text |
| Go to slide N in a show | Hidden `show` (direct parameter `slide`), or `show slide switcher`, `move slide switcher forward`/`backward`, `accept slide switcher` | The switcher may be visible to the audience |
| Display, presenter display off, play in window | **None** | The binary contains names such as `prefersPlayInWindow` and `KNMacPlaybackScreenConfigurationController` (verified with `strings`), so the features exist but are not scriptable |
| End of show | Only `playing` | Also watch the window disappear |
| Builds left or build count | **None** | No basis for `isAtEnd` with builds, except exporting with `all stages` |
| Video / audio control in a show | **None** (`movie` has `movie volume`, `repetition method`; no play command) | Action builds and Magic Move are visual checks |
| Export | `export` … `to` … `as` … `with properties`. `export format`: `HTML`, `QuickTime movie`, `PDF`, `slide images`, `Microsoft PowerPoint`, `Keynote 09` | |
| Export options | `image format` (`JPEG`, `PNG`, `TIFF`), `compression factor`, `skipped slides`, `all stages`, `PDF image quality` | Use `skipped slides` true so image N = slide N. `all stages` says "print each stage of builds"; whether it affects images is **live** |
| Surprises | `auto play`, `auto loop`, `auto restart` on `document` | A deck that plays on opening is a preflight item. Read all three after opening |
| Freeze | hidden `frozen` (application, settable) | Undocumented; try once |

### S3 PowerPoint

| Checklist line | In the dictionary (sdef) | Note |
|---|---|---|
| Open | `open` (standard suite); `presentation` has `read only`, `password` | |
| Run | `run slide show` on `slide show settings`, result `slide show window` | Confirms discovery |
| Start at slide 1 | `starting slide`, `ending slide`, `range type` = `slide show range` | Set all three. Whether `starting slide` alone is honoured is **live** |
| Show type | `show type`: `slide show type speaker`, `… window`, `… kiosk`, `… presenter` | |
| Presenter view off | `show with presenter` (boolean) | This is the real name |
| Target monitor | **None** | Finding 1. `swap displays` exists, for the `presenter tool` of a `presenter view window`, which is not declared as an element of the application |
| Next / previous | `go to next slide`, `go to previous slide` | Confirms discovery |
| Go to slide N | `go to slide` … `number`, declared for `view` | Finding 4 |
| The show view | `slideshow view` of `slide show window` (property spelled as one word; the class is `slide show view`) | |
| State | `slide state`: `slide show state running`, `… paused`, `… black screen`, `… white screen`, `… done` | Confirms that a "done" state exists |
| Position | `slide` → `slide index`; `current show position`; `slide number` | Three different numbers. Expect `slide index` to be file order (**live**, with a hidden slide) |
| Slide count | count of `slide` elements of `presentation` | |
| Notes | `notes page` of `slide` → `place holder` with `placeholder type` = `placeholder type body placeholder` → `text frame` → `text range` → `content`; also `notes text` of `presenter tool` | |
| Animation clicks | **None** for the current click; `print steps` on `slide` | Microsoft describes PrintSteps as "the number of slides you'd need to print to simulate the builds" (fetched 2026-12-22). Not the same as clicks; compare live |
| Time on slide | `slide elapsed time`, `presentation elapsed time` | |
| Video | `get player from` … `for`; `play player`, `pause player`, `stop player`; `player state` | Better than discovery expected |
| End the show | `exit slide show` | |
| Export | `save` … `in` … `as` (standard suite). `EPPSaveAsFileType` has `save as PNG`, `save as JPG`, `save as PDF`, `save as movie` | `save` declares its `as` type as `saveable file format`, not this enumeration, so acceptance is **live**. No size option exists, so the PNG resolution is whatever PowerPoint picks |
| Dialogs: detect | **No** application-level property. `window` has `modal` and `sheet`, but a dialog may block replies | Detect from outside: timeout plus a new window |
| Dialogs: suppress | `automation security`, `start up dialog`, `update links` | Finding 5 |

### Outside the dictionaries (verified 2026-12-22)

- `NSAppleScript` "must be used only from the main thread" (Apple, Thread Safety Summary, archived). It is ruled out by the project rule about the main thread.
- `NSAppleEventDescriptor.sendEvent(options:timeout:)` ran on a background queue in a test program addressed to a bundle identifier that does not exist; it returned -600 and launched nothing.
- The flag `kAEDoNotPromptForUserConsent` (`0x00020000`) makes a send fail with -1744 rather than prompt. `AEDeterminePermissionToAutomateTarget` checks or requests consent, needs the target running, and must stay off the main thread (SDK header).
- A SwiftPM tool can carry an Info.plist: linking with `-sectcreate __TEXT __info_plist` built, and `codesign -dv` showed the identifier from the plist with an ad-hoc signature.
- Both apps are sandboxed (entitlements), so opening and exporting outside their containers may raise a file-access dialog. **Live.**
- This Mac has no code-signing identity (`security find-identity`: 0 valid).

## Design

### Transport: raw `NSAppleEventDescriptor`, also recommended for M5/M6

| Option | Verdict |
|---|---|
| `NSAppleScript` | No: main thread only |
| ScriptingBridge | No: has a timeout, but lazy proxy objects hide which line sends an event, so per-command latency is unclear |
| Raw descriptors | **Yes:** one call is one event, with its own timeout, options and error code. Cost: four-character codes written by hand, covered by tests |

An 8-character sdef code splits into event class and id: `KnstplaY` = `Knst` + `plaY`. A property read is `core`/`getd` with an object specifier of form `prop`.

Rules for every send:
1. On one serial queue per engine, never the main thread.
2. Options: wait for reply, never interact, do not prompt for consent. Only `probe` may prompt.
3. Target by process id from `NSRunningApplication`; the app must already run. `open` uses `NSWorkspace` with `activates = false`.
4. Default timeouts: 2 s for commands and reads, 30 s for open and start, 300 s for export; `--timeout` overrides.
5. **A timed-out command is never repeated.** The app may still execute it, and a second Next would skip a slide. Read the position instead.

### Layout: one shared package, two tools

```
Spikes/engine-kit/         library EngineKit + tests
Spikes/keynote-engine/     executable keynote-spike + tests + FINDINGS.md
Spikes/powerpoint-engine/  executable powerpoint-spike + tests + FINDINGS.md + make-dialog-decks.py
```

Packages rather than scripts, because descriptors and parsing need unit tests. The tools depend on `../engine-kit` by path. Swift tools version 6.0, macOS 14, Swift Testing (as in `Packages/`), no third-party dependencies.

### Contracts: EngineKit

```swift
public struct AEFailure: Error, Equatable {
    public enum Kind: Equatable { case timeout, notRunning, notPermitted, needsConsent, other }
    public let kind: Kind; public let code: Int; public let message: String
}   // -1712 timeout, -600 notRunning, -1743 notPermitted, -1744 needsConsent

public protocol EventSending: Sendable {          // faked in tests
    func send(_ event: AppleEvent, timeout: Duration) throws(AEFailure) -> AEValue
}
public struct AppleEvent: Sendable, Equatable {   // pure value; becomes a descriptor only in the sender
    public var name: String                       // "show next", used in the results
    public var eventClass: String, eventID: String
    public var direct: AEValue?; public var params: [String: AEValue]
}
public indirect enum AEValue: Sendable, Equatable {
    case none, int(Int), real(Double), bool(Bool), text(String), enumCode(String), type(String)
    case file(URL), object(ObjectSpecifier), list([AEValue]), record([String: AEValue])
}
public indirect enum ObjectSpecifier: Sendable, Equatable {
    case application
    case index(cls: String, Int, of: ObjectSpecifier)
    case property(String, of: ObjectSpecifier)
    case every(cls: String, of: ObjectSpecifier)
}
public struct Sample: Sendable { public let command: String; public let reply: Duration; public let failure: AEFailure? }
public struct Stats: Equatable { public let n, failures: Int; public let min, median, p95, max: Duration }  // successes only
public enum Verdict: String { case works, caveat = "works with caveat", no = "doesn't", ask = "look at the screen", notRun = "not run" }
public struct ResultRow { public let id: String; public let capability: String; public let verdict: Verdict; public let numbers: String; public let note: String }
public struct WindowInfo: Equatable, Sendable { public let id, pid, layer: Int; public let bounds: CGRect; public let displayID: UInt32? }
```

Enumeration codes such as PowerPoint's `0x00cc0018` are numbers, not letters; `enumCode` accepts both spellings.

EngineKit also provides:
- a sender that owns the queue;
- `WindowProbe`: windows of a process from `CGWindowListCopyWindowInfo`, matched to a display by largest overlap;
- `FocusProbe`: frontmost app before and after each command;
- `waitUntil(poll: 10 ms, timeout:)` for lag measurements;
- a Markdown table writer;
- a JSON Lines log per run in `Spikes/<name>/runs/` (ignored by git). It records file names, never full paths.

The clock is `ContinuousClock`. Each sample records **reply time** (send to reply) and, where relevant, **effect lag** (send until the position or window changes).

### Subcommands

Common to both tools:

| Command | Does | Rows |
|---|---|---|
| `probe [--ask]` | App version, running state, consent state. Only `--ask` can prompt | 0 |
| `open <deck>` | Opens without activation; time until the document is listed; new windows | 1 |
| `start [--from N]` | Starts; time to reply, to slideshow window, to correct position; the display it landed on | 2, 3 |
| `status` | One read of every position and state property, with the time of each | 5 |
| `next [--count N] [--every ms]`, `previous` | One event per press; reply time, effect lag, focus | 4, 11 |
| `burst --count 5` | Sends without pauses; are all presses honoured? | 4 |
| `goto N` | Tries each candidate in turn and prints which one worked | 6 |
| `notes [N]` | Notes text length and first 40 characters | 7 |
| `end-test` | Goes to the last slide, sends Next until the show ends; records position, state and windows every 10 ms | 9 |
| `export --as png\|pdf --out <dir>` | Time, file count, pixel size | 10 |
| `watch --seconds N` | Prints changes of windows and state; for dialogs and crashes | 9, 12 |
| `stop` | Stops the show, leaves the document open | 8 |
| `table` | Merges the logs into the results table | all |

Keynote only: `next --via document|application`; `status` also reads `auto play`, `auto loop`, `auto restart`.
PowerPoint only: `start --type speaker|window|kiosk --move-to <display>`, which sets `bounds` after starting; `clicks <deck>`, which counts clicks per slide from the XML, without PowerPoint.

Exit codes: 0 done, 1 command failed, 2 usage error, 3 permission missing.

### Results table (same ids in both FINDINGS)

| Id | Capability |
|---|---|
| 0 | Permission granted and attributable |
| 1 | Open by Apple Event |
| 2 | Start from slide 1 regardless of the saved slide |
| 3 | Chosen display, presenter view off |
| 4 | Next / previous, one build at a time; bursts |
| 5 | Slide number (with a hidden slide), count, lag after start and next |
| 6 | Go to slide N during a show |
| 7 | Notes |
| 8 | Stop |
| 9 | End of show: Next on the last build; how it is detected |
| 10 | Export PNG and PDF, time |
| 11 | Works while not frontmost; focus not stolen |
| 12 | Dialogs: detect, suppress |
| 13 | Video, audio, Magic Move / Morph, action builds (visual) |
| 14 | PowerPoint only: click count (XML vs `print steps` vs real) |

### End-of-deck options that stage 2 decides between

- **PowerPoint A (preferred if XML counts match):** `isAtEnd` = last visible slide and clicks sent since entering it ≥ expected clicks. After Previous or a jump the count is unknown, so `isAtEnd` is false and the engine reports `ended`.
- **PowerPoint B:** no `isAtEnd`; detect `slide show state done` or the window closing. The audience may briefly see PowerPoint's end screen, for as long as detection takes. `end-test` measures that.
- **Keynote:** only B is possible from the dictionary, unless `export` with `all stages` gives a build count.

### Permission and signing

- The Hardened Runtime needs the entitlement `com.apple.security.automation.apple-events`. The spike tools are ad-hoc signed without that runtime, so they should not need it (reasoned).
- Each tool embeds an Info.plist with a bundle identifier (`app.presenter.spike.keynote`, `app.presenter.spike.powerpoint`) and `NSAppleEventsUsageDescription`, through `-sectcreate` in `unsafeFlags`.
- A tool started from a terminal is expected to have its consent recorded against **the terminal app**, not itself (not verified; `probe --ask` settles it). That is acceptable for a spike, but the permission then covers everything run from that terminal, so the run sheet removes it afterwards.
- The real app will prompt under its own name. Its bundle identifier is still open in issue #3. Ad-hoc signatures change with each build, so consent may be asked again (reasoned).

## Edge cases and failure modes

| Case | Handling |
|---|---|
| App not running | `notRunning`; the tool never launches it, except in `open` |
| Consent missing or refused | Exit 3 and print the System Settings path; no retry |
| Timeout on Next | Record it, read the position, do not resend |
| Reply arrives but nothing changes | Effect lag reported as "no change within 2 s", not as success |
| Next with builds left | Position does not change; expected. `next` prints "same slide", and the owner confirms the build |
| Several documents open | `open` requires zero other documents and refuses otherwise |
| Deck has zero slides or no notes | Report 0 or an empty string, not an error |
| Dialog blocks replies | Timeout plus window difference goes in row 12 |
| App quits mid-show | `notRunning` and window gone; record the time to notice |
| Unknown or missing property in the reply | `other` with the code; `status` continues with the next property |
| Owner's own work | The tools never quit an app, save, or close documents. They open only copies in the test folder |

## Test decks (owner makes them; none are committed)

| Deck | Contents |
|---|---|
| `K1.key` | 6 slides: 1 plain; 2 with 3 click builds; 3 and 4 joined by Magic Move; 5 **skipped**; 6 with 2 click builds. Notes `note 1` … `note 6`. Save with slide 4 selected |
| `K2.key` | 3 slides: embedded video; audio; an action build |
| `P1.pptx` | Same as K1: animations on click, Morph between 3 and 4, slide 5 **hidden**. Save with slide 4 selected |
| `P2.pptx` | Embedded video that starts on click; one that starts automatically |
| Dialog decks | Generated from P1 by `make-dialog-decks.py`: truncated file (repair), missing font name, link to a missing video. Optional, if the owner has one: a `.pptm` with macros |

`make-dialog-decks.py` uses only Python's standard library, edits a **copy**, and is tested on a tiny zip fixture. Whether each file really raises its dialog is live. Generating P1 itself is rejected: a small XML mistake would cause a repair dialog and spoil the results.

## Units of work

Each unit is one pull request, stacked in order. Commit messages carry no attribution lines (`.claude/rules/working-rules.md`).

| Unit | Owns | Depends on | Model / effort |
|---|---|---|---|
| **U1 EngineKit** | `Spikes/engine-kit/**`; one `.gitignore` line for `Spikes/*/runs/` | – | Opus / medium: queue, timeouts and descriptor encoding decide whether the numbers are true |
| **U2 Keynote tool** | `Spikes/keynote-engine/**` | U1 | Sonnet / high |
| **U3 PowerPoint tool** | `Spikes/powerpoint-engine/**` | U1; can run in parallel with U2 | Sonnet / high |

**No unit may launch either app, send it an event, run `osascript` against it, or run a tool subcommand other than `--help`, `table` and `clicks`.** Check `pgrep -x Keynote` and `pgrep -x "Microsoft PowerPoint"` before and after: unchanged.

**U1 tests**
- Descriptor encoding: nested specifier for slide 3 of document 1, property read, record parameter, numeric enumeration code.
- Error mapping for the four codes plus an unknown one.
- Fake sender: normal, slow, timing out, failing. A timed-out command is sent exactly once.
- Real sender against the bundle identifier `app.presenter.does.not.exist` gives `notRunning`, off the main thread.
- Statistics for 0, 1, 2 and 20 samples; table output, with `|` escaped; display matching with a window across two displays and one off-screen; log records contain no directory path.

**U2 / U3 tests**
- Every command builds the expected `AppleEvent`. Codes are checked against a table of names and codes copied from this Mac's sdef into the test, so no test needs the app installed.
- Argument parsing: valid, unknown subcommand, bad number, missing file.
- Each subcommand's logic against the fake sender, including `end-test` ending by window loss, by state, and not at all (gives up after 30 presses).
- U3: `clicks` on fixture XML with none, 3 click effects, "with previous" and "after previous" (not counted), a hidden slide, and slide order taken from `presentation.xml`. `make-dialog-decks.py` leaves the source unchanged.
- FINDINGS.md: "Dictionary" filled from this spec, results table with every row `not run`, and headings Setup, Results, Dialogs (U3), Decision, Impact on the plan.

**Acceptance (each unit)**
```
swift build --package-path Spikes/<name>
swift test --package-path Spikes/<name>
codesign -dv Spikes/<name>/.build/debug/<tool>    # U2, U3: shows the identifier from the plist
python3 -m unittest discover Spikes/powerpoint-engine    # U3
scripts/test.sh                                   # still passes
```

## Stage 2 run sheet (owner, 30–45 minutes per engine)

Use Terminal.app, a second display if possible, and copies of the decks in one empty folder. Save your work and close all Keynote and PowerPoint documents first. `T` stands for the tool's path. PowerPoint uses the same steps with P1/P2.

1. Open the app by hand and leave it with no document. Run `T probe --ask`. macOS asks whether an app may control Keynote or PowerPoint. **Note which app the prompt names.** Allow it.
2. Click Finder, and keep Finder in front for steps 3–9.
3. `T open K1.key`. Did the app jump to the front? Did a dialog appear?
4. `T start`. Is slide 1 showing, not 4? On which display? Is there a presenter view? Run `T stop`, change the app's own display and presenter settings, and repeat until the show is on the second display without a presenter view. **Write down the settings that worked.** PowerPoint: also try `T start --type window --move-to 2`.
5. `T next --count 12 --every 1500`. Does each build take exactly one press? Is slide 5 left out?
6. `T stop`, `T start`, `T burst --count 5`, then `T previous --count 3`. Are builds undone, or are whole slides skipped back?
7. `T goto 4`, `T notes 2`, `T status`. Does anything extra appear on the slide?
8. `T end-test`. What does the audience see after the last press: black, "end of show", or the editor? For how long?
9. `T export --as png --out out`, then `--as pdf`. Is a file-access dialog shown?
10. Repeat open, start and next with K2 / P2: video, sound, action build, Magic Move / Morph.
11. PowerPoint only: `T clicks P1.pptx`. Then, for each dialog deck, run `T watch --seconds 30` in a second Terminal window and `T open <deck>` in the first. Write down the dialog's text and close it.
12. `T table`. Paste the table and your notes into the GitHub issue; check that they name no client deck.
13. Clean up: System Settings → Privacy & Security → Automation → turn off the entries for Terminal.

If anything hangs, press Escape in the slideshow, then Control-C in Terminal.

## Risks

1. **Display choice is not scriptable in either app.** If the apps' settings do not persist, or depend on which cable is connected, the hybrid design needs the compositor (Plan B) or a set-up step before each show. Step 4 is therefore the most valuable of stage 2.
2. **`isAtEnd` and `goTo` may be impossible, mostly in Keynote.** The core tolerates an unknown `isAtEnd`. Without `goTo`, returning to slide N means restarting from N behind the curtain.
3. **Dialogs and sandbox prompts block silently.** They can only be seen from outside, as a timeout plus a window. If timeouts are ambiguous, M6's dialog guard will be slow or raise false alarms.

Also: Apple's help site already has a guide for Keynote 15.2, so results for 14.5 need a re-run after an upgrade. Results come from macOS 26.7 only (issue #2).

## Questions

| # | Question | Recommendation |
|---|---|---|
| 1 | When can you give 60–90 minutes for stage 2, with a second display? | Keynote and PowerPoint in separate sessions, PowerPoint first: only about 1 deck in 15 is Keynote (owner) |
| 2 | Is it acceptable to allow Terminal to control both apps for the session? | Yes, and remove it in step 13 |
| 3 | Can you provide two or three real speaker decks for a last check? They stay on this Mac | Yes, after the made-up decks pass |
| 4 | Do you have a macro deck (`.pptm`)? | Skip that dialog if not |

None of these blocks stage 1.

## Not verified

- Every "live" item above; no Apple Event was sent to either app.
- Which app the permission prompt names, and whether the embedded Info.plist matters when the tool is started from a terminal.
- That the tools need no entitlement without the Hardened Runtime.
- Whether `save … as` accepts PowerPoint's PNG and PDF values, and the image size.
- Whether PowerPoint's window `bounds` can be set in a full-screen show.
- Whether hidden Keynote commands (`show`, `frozen`) still work in 14.5.
- Whether the generated dialog decks raise the intended dialogs.
- Whether Keynote or PowerPoint have settings outside scripting that fix the display permanently.
