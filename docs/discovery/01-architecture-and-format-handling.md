# Presenter — Discovery: architecture, format handling, show control

*Discovery date: 27 Nov 2026 · Status: research only, no code*

---

## 1. TL;DR — recommendation

1. **Build a native macOS app (Swift / AppKit + SwiftUI), distributed outside the Mac App Store (Developer ID + notarization).** A web app cannot fix the #1 problem (clicker only works when the presentation app has focus), cannot play Keynote files at all, and cannot pin output to a display independent of Spaces/focus.
2. **Capture the clicker at the hardware (HID) level, not through window focus.** The app "seizes" the clicker's USB receiver exclusively, so its button presses go only to Presenter — no matter whether Finder, Safari or anything else is frontmost. The laptop keyboard stays a normal keyboard. This solves the focus problem *and* the "I need to use Finder during a talk" requirement in one go.
3. **Hybrid rendering, chosen per file:**
   - **Own player** for PDF, images, video, HTML, and as a "safe mode" for pre-rendered decks.
   - **Engine bridge** for `.pptx` and `.key`: Presenter remote-controls PowerPoint and Keynote in the background via Apple Events (AppleScript/ScriptingBridge). They render with 100% fidelity (animations, transitions, video, fonts), but Presenter owns input, timing, the presenter view and the switching. Focus on PowerPoint/Keynote is never needed.
4. **One unified presenter view owned by Presenter**, identical for every format (current/next slide, notes, timers, queue, big override buttons). PowerPoint's and Keynote's own presenter views are switched off.
5. **A show controller (state machine)** above everything: queue, loop/background item, situational item, manual overrides, end-of-deck policy, preloading of the next item, crash recovery.
6. **"Curtain" output window**: Presenter keeps its own borderless window on the output display above everything and only "opens the curtain" once PowerPoint/Keynote is actually showing slide 1 — the audience never sees an editor window, desktop, dialog or the "End of slide show" screen.
7. **Ingest**: local library with preflight (fonts, media, size), USB mount detection, and an embedded LAN web page for uploads/remote control from the second PC.

---

## 2. Why PowerPoint & Keynote fail in your workflow (root causes)

| Symptom | Root cause | What fixes it |
|---|---|---|
| Clicker stops working when you click on another window | Clickers are HID keyboards. They send Right/Left, PgDn/PgUp, B, F5/Shift‑F5, Esc. macOS sends keystrokes to the **frontmost app's key window**, so clicking Finder sends the next clicker press to Finder. This is OS input routing, not a PowerPoint bug — any focus-based app (including a browser) inherits it. | Read the clicker below the focus system (IOHIDManager, exclusive "seize") and forward commands to the engine by Apple Events. |
| Keynote starts on the slide the file was saved on | Keynote plays from the *selected* slide (Option + Play forces slide 1). | Start via script: `start <doc> from slide 1` — always deterministic. |
| Desktop/Spaces juggling | Native full screen creates its own Space; switching Spaces and focus interact unpredictably. | Never use native full screen. Borderless window, high window level, joins all Spaces, pinned to a display by its UUID. |
| Ugly transitions between decks (editor flashes, "End of slide show", dialogs) | Each deck is a separate app session started by hand. | Curtain window + preloading the next item in the background. |

---

## 3. Native app vs web app

| Requirement | Web app (browser) | Native macOS app |
|---|---|---|
| Clicker works when app is not focused | ❌ Browser only receives keys when its tab is focused | ✅ IOHIDManager / CGEventTap with Input Monitoring permission |
| Clicker never leaks into Finder; laptop keyboard stays free | ❌ | ✅ Seize the clicker device exclusively (`kIOHIDOptionsTypeSeizeDevice`) |
| Play `.key` faithfully | ❌ Needs Keynote | ✅ Keynote bridge (Keynote is free on every Mac) |
| Play `.pptx` with animations/video/transitions | ⚠️ Only via third-party JS renderer, partial fidelity | ✅ PowerPoint bridge (full) or own renderer (partial) |
| Pin output to a specific display regardless of Spaces / Cmd‑Tab | ⚠️ Fullscreen API only, fragile | ✅ Window level + collection behaviour, display UUID |
| Detect USB stick, read local fonts, preflight files | ⚠️ / ❌ | ✅ |
| Drive PowerPoint/Keynote | ❌ | ✅ Apple Events |

**Verdict: native.** Web technology is still used *inside* the app: WKWebView for HTML decks, and a small embedded web UI for LAN upload/remote control.

**Swift vs Electron/Tauri:** every critical capability (HID seize, Apple Events, window levels, AVFoundation, PDFKit, ScreenCaptureKit, CoreText font checks) is a native macOS API. Electron/Tauri would need native modules for all of them, adding a bridging layer without benefit. → **Swift**.

---

## 4. Input: clicker handling

**Layered approach**

1. **Primary — HID seize.** "Learn clicker" button: operator presses any clicker button, Presenter records the device (vendor/product ID, serial). It opens the device with `IOHIDDeviceOpen(..., kIOHIDOptionsTypeSeizeDevice)`, which gives exclusive access — the system and other apps no longer receive its events. Requires **Input Monitoring** permission (macOS 10.15+).
2. **Fallback — global event tap** (`CGEventTap`, Accessibility permission) for clickers that can't be seized (e.g. Bluetooth clickers routed through vendor software such as Logi Options+, which injects virtual events).
3. **Optional — phone/tablet as backup clicker** via the LAN web UI.

**Mapping & safety**
- Per-device mapping table: button → action (Next, Previous, Black, Back to loop…). Clickers' F5/Esc/"B" buttons are remapped so a speaker can't accidentally kill the show.
- Debounce / double-fire guard (some receivers send duplicates), configurable lockout (~250 ms).
- Operator keyboard shortcuts are separate and work only with modifiers or in Presenter's control window.
- Multiple clickers supported simultaneously (speaker + stage manager).

**Known risks to test:** Karabiner-Elements (DriverKit) breaks seize semantics; Logitech Spotlight/Logi Options+; Bluetooth clickers; stage receivers like DSAN Perfect Cue. Test matrix in §12.

---

## 5. Format handling

### 5.1 PDF — own player (low risk)
- PDFKit renders pages at the output display's native resolution; pre-render next page(s) → instant switching.
- Notes: none by default; support Beamer-style "notes on second screen" split pages and PDF annotations as notes.
- End-of-deck = last page reached + Next.

### 5.2 Images & video — own player (low risk)
- AVFoundation (AVPlayerLayer) for MP4/MOV/ProRes, hardware-decoded, gapless loop. Best format for the **loop/background item**: a video loop is the most robust option.
- Images as single-slide items or folders as decks.

### 5.3 HTML — own player via WKWebView (medium risk)
- Local folder/zip or URL, rendered in WKWebView in the output window.
- Navigation: framework adapters where known (e.g. reveal.js `Reveal.next()`, `isLastSlide()`, speaker notes API); generic fallback = synthetic ArrowRight/ArrowLeft key events dispatched into the page.
- End-of-deck: adapter-specific; generic heuristic = "Next produced no visible change" (snapshot diff) → operator confirm.
- Presenter view: WKWebView snapshots for thumbnails.

### 5.4 PowerPoint (.pptx / .ppt / .ppsx)

**Strategy A — PowerPoint bridge (recommended default when PowerPoint is installed)**
- Open the file in PowerPoint via Apple Events, set slide show settings (start slide 1, presenter view off, target monitor), `run slide show`, then send `go to next slide` / `go to previous slide` to the slide show view. These commands target the slide show view directly → **no focus needed**.
- Read current slide index, slide count and notes text → feed Presenter's own presenter view.
- End-of-deck detection: on Windows/VBA, `SlideShowView.Next` on the last slide ends the slide show in speaker mode; on Mac we detect the slide show window disappearing / state "done", or intercept: *current slide == last slide AND Next pressed* → close curtain, end deck, advance queue.
- Fidelity: 100% — it *is* PowerPoint (animations, morph, transitions, embedded video, embedded fonts).
- Costs/risks: needs a Microsoft 365/Office licence; PowerPoint launch takes seconds (hidden by preload + curtain); AppleScript dictionary on Mac is thinner than VBA on Windows (counting remaining animation clicks may not be possible → test); modal dialogs (repair file, missing fonts, macros, "update links") must be detected and handled before showtime → preflight.

**Strategy B — pre-rendered "safe mode" (always generated at ingest)**
- Export each slide to PNG at output resolution (via PowerPoint itself, or headless via Aspose.Slides / LibreOffice when PowerPoint isn't available).
- Parse the PPTX XML (`ppt/slides/*.xml`, `ppt/media/*`) for video shapes and their positions → overlay AVPlayer at those coordinates, so videos still play.
- Loses build animations and native transitions (approximate slide transitions with a crossfade).
- Uses: thumbnails for the presenter view, instant fallback if PowerPoint crashes mid-talk (jump to the same slide in safe mode), and machines without PowerPoint.

**Strategy C — own full PPTX renderer (not for v1)**
- Commercial SDKs (Aspose.Slides C++/.NET/Java, Syncfusion .NET) render slides to images/PDF/SVG with high static fidelity, but none is a live animation playback engine. Open-source JS renderers are partial; ONLYOFFICE's engine is AGPL. Rebuilding PowerPoint's animation/morph engine is a multi-year effort. Revisit only if PowerPoint dependency becomes a business problem.

### 5.5 Keynote (.key)

The `.key` format is proprietary (IWA: protobuf + Snappy inside a package). **Only Keynote renders it faithfully** — but Keynote is free and installed on every Mac, so the bridge is the natural path.

**Strategy A — Keynote bridge (recommended)**
- Keynote's AppleScript: `start <document> from slide 1` (fixes the "starts on saved slide" bug), `show next`, `show previous`, `stop`, `playing`, `current slide` / `slide number`, `presenter notes of slide N`, `export`.
- Community-reported caveats to verify in the spike: `show next` must be addressed to the document, and doesn't work when the show plays "in a window"; `current slide` can lag right after start; `show next` plays the next build (desired — same as a clicker press).
- Same curtain + preload approach as PowerPoint.

**Strategy B — pre-render at ingest**
- Keynote can export PDF, PowerPoint, Movie, HTML, Images (scriptable). Export Images → thumbnails for presenter view; export PDF → safe-mode fallback.
- Keynote's HTML export keeps most builds and plays best in WebKit (= our WKWebView), but embedded video/audio reportedly doesn't play. Possible "Keynote-free" path for simple decks; not a default.

**Strategy C — Keynote Interchange Format (.keyx) — new, watch closely**
- Apple has published a documented, JSON-based format: a ZIP of JSON files + media assets (`.keyx`), with JSON Schemas, intended for external tools, scripts and AI agents.
- Version 1.0 (beta) **excludes transitions and builds**, and movies set to "start on click" just play when the slide appears. So it's not a playback path yet — but it's a clean way to read slide structure, text and notes without Keynote, and future versions may close the gap.

### 5.6 Format summary

| Format | v1 playback | Fidelity | Presenter-view data | Fallback |
|---|---|---|---|---|
| PDF | Own (PDFKit) | 100% | Page thumbnails; Beamer notes | — |
| Video / images | Own (AVFoundation) | 100% | Thumbnail, timecode | — |
| HTML | Own (WKWebView) | 100% of the browser render | Snapshots; reveal.js notes | — |
| PPTX | PowerPoint bridge | 100% | Exported PNGs + notes from XML/AppleScript | Safe mode (PNG + video overlay) |
| KEY | Keynote bridge | 100% | Exported images + notes via AppleScript (or .keyx) | Safe mode (exported PDF) |

---

## 6. Fonts, media and file preflight

Missing fonts are the #1 fidelity risk with USB-stick decks, and the font-warning dialog is itself a show risk (a modal can steal the screen).

Preflight at ingest (target: under a few seconds per deck):
- **PPTX**: unzip, collect fonts from theme (`a:latin`/`a:ea`/`a:cs`) and runs; check against installed fonts (CoreText); detect embedded fonts (`ppt/fonts/*`). List linked (not embedded) media, macros, external links, huge media.
- **Keynote**: open off-screen in Keynote at ingest, catch the missing-font warning, export thumbnails; optionally read `.keyx` if provided.
- **Fix-ups**: install a font the speaker brings for the session (user scope, so PowerPoint/Keynote see it); transcode problematic video (e.g. WMV) to H.264.
- Result: a green/amber/red badge per item in the queue *before* the speaker walks on stage. Optional "rehearse" mode: step through on the laptop screen only.

---

## 7. Displays and windows

- **Output window**: borderless `NSWindow` on the chosen screen, elevated window level, collection behaviour "can join all Spaces + stationary + ignores Cmd‑Tab cycle". Stays on the projector whatever you do on the laptop (Finder, Spaces, Mission Control).
- **Remember displays by UUID** (not by position), handle hot-plug: if the projector cable is re-seated, output returns to the right screen automatically.
- **Your setup** (laptop screen mirrored to confidence monitor + second external as output) works as is: Presenter's presenter view lives on the laptop/mirror, output on the other external.
- **Engines on the right display**: PowerPoint has per-presentation "show on monitor" settings; Keynote uses its presenter display settings. Must be verified in the spike, including what happens when the engine wants its own presenter display.
- **Curtain**: Presenter's output window sits above the engine's slideshow while it launches/ends, showing loop/black/last frame, and drops away when slide 1 is up. Needs verification that our window level can go above Keynote/PowerPoint slideshow windows.
- **Plan B — compositor**: run engines on a (virtual) display and capture them with ScreenCaptureKit into Presenter's output window. Gives total control (true crossfades between decks, overlays, lower thirds) at the cost of ~1–2 frames latency and complexity (virtual displays need private API). Keep as a fallback if the curtain approach hits window-level limits.

---

## 8. Presenter view (unified, owned by Presenter)

On the laptop screen (mirrored to the confidence monitor):
- Current slide, next slide/build, speaker notes (scalable font), slide X/Y, elapsed + countdown + wall clock.
- **Queue strip**: now / next speaker, status badges, what happens at end of deck.
- **Big override buttons**: Back to Loop · Situational · Next in Queue · Black · Freeze.
- Clicker indicator: last press time, which device, connection lost warning.
- Optional per-item "native presenter view" mode for speakers who insist on PowerPoint/Keynote's own view.
- Optional separate "speaker confidence" layout (big next slide + timer) for a stage monitor.

Data sources per format are listed in §5.6.

---

## 9. Show control: queue, loop, situational

**Items**: Loop (always present), Situational (optional, armed/disarmed), Queue (ordered list).

**State machine**: `Loop` ⇄ `Situational` ⇄ `Presenting(item)` with `Transition` and `Black` states; every state change goes through the curtain.

**End-of-deck policy (per item, with a global default):**
- Next in queue (auto-advance) → if queue empty → fallback
- Fallback = Situational if armed, otherwise Loop
- Hold on last slide / go black (for Q&A)
- Optional "end guard": the first Next on the last slide shows a subtle indicator on the presenter view; a second Next (or operator confirm) actually ends the deck — prevents speakers accidentally leaving the stage on black.

**Manual overrides** always available: go Loop / Situational / Next / any item / Black / Freeze, plus "return to presentation at slide N" (e.g. after going to loop during a break).

**Preloading**: next queue item is opened in the background (engine started, document opened, slideshow armed) → near-zero switch time.

**Persistence & recovery**: show state (queue, current item, slide, timers) saved continuously; if Presenter, PowerPoint or Keynote crashes, relaunch returns to the same slide — or switches to safe mode for that deck.

---

## 10. Ingest: USB and LAN

- **USB**: because the clicker is captured at HID level, using Finder during a talk no longer affects the stage — the optional requirement is solved by design. In addition: detect mounts, offer an "Import from USB" panel in Presenter, always **copy into a local library** (never play from the stick), checksum, preflight, generate thumbnails, then eject.
- **LAN**: embedded HTTP server advertised via Bonjour, PIN-protected; drag-and-drop upload from the second PC, live queue view, reorder, optional phone remote/stage-manager view.

---

## 11. Permissions & distribution

| Permission | Why |
|---|---|
| Input Monitoring | Read/seize the clicker HID device |
| Accessibility | Only for the event-tap fallback |
| Automation (Apple Events) | Control PowerPoint and Keynote |
| Removable volumes / Files | USB import |
| Local network | LAN upload/remote |

The Mac App Store sandbox makes exclusive HID access and scripting other apps impractical → **direct distribution, Developer ID signed + notarized**, with auto-update (e.g. Sparkle). Rule: never update during a show.

---

## 12. Risks & spike plan (Phase 0, ~1–2 weeks)

1. **Clicker seize matrix**: Logitech R400/R500/R800/Spotlight, Kensington, Norwii, DSAN Perfect Cue, generic 2.4 GHz; with and without Logi Options+ and Karabiner installed.
2. **PowerPoint bridge**: start on chosen display with presenter view off; next/previous latency; read slide index and notes; detect end-of-show; behaviour with animations, embedded video, morph; handling of repair/macros/font dialogs.
3. **Keynote bridge**: `start from slide 1`, `show next` with builds, `current slide` lag, display targeting, presenter display suppression, video playback.
4. **Curtain**: can Presenter's window reliably sit above Keynote/PowerPoint slideshow windows and reveal without flicker? If not → evaluate ScreenCaptureKit compositor.
5. **Switch time**: measure deck→deck switch with preloading (target < 1 s, invisible to audience).
6. **Safe mode**: quality of PNG export + video overlay for typical speaker decks.
7. **.keyx**: what Keynote 15 actually exports, notes availability.

---

## 13. Landscape (existing products)

- **Preseria / SlideDog** — event presentation management; desktop app for switching between PowerPoint, PDF and video; SlideDog playlist app is Windows-centric.
- **Slideshow City (Summitware), Slidecrew, CTI** — conference presentation management: cloud upload, speaker-ready-room kiosks, sync to stage laptops.
- **ProPresenter, Presentable** — import PowerPoint/Keynote as images; animations/effects lost.
- **Phone-remote apps** (PPTControl, Clicker, Power Remote) — control PowerPoint/Keynote remotely but don't solve queue/loop/fidelity.

**Gap Presenter fills**: Mac-native, live-fidelity Keynote *and* PowerPoint, focus-independent clicker capture, loop/situational fallback logic and a unified presenter view — for a single operator running a stage.

---

## 14. Suggested phases

- **Phase 0 — spikes** (§12).
- **MVP**: Swift app; own player for PDF/video/images; Keynote + PowerPoint bridges; HID clicker; queue/loop/situational state machine; unified presenter view; local library + preflight; curtain; crash recovery.
- **v1.1**: LAN upload & remote, USB import panel, HTML decks with adapters, safe-mode fallback switching mid-talk.
- **Later**: .keyx reader, compositor mode (crossfades, overlays), own PPTX renderer if needed, multi-room/networked redundancy.

---

## Sources

- Keynote AppleScript (`start … from slide`, `show next`, caveats): https://macscripter.net/t/inconsistency-advancing-keynote-slide/72749 · https://discussions.apple.com/thread/252519277 · https://lists.apple.com/archives/applescript-users/2005/Nov/msg00543.html
- Keynote Option-key start on slide 1: https://discussions-jp-prz.apple.com/thread/254753741
- PowerPoint Mac AppleScript slide show control: https://lists.apple.com/archives/applescript-users/2009/Sep/msg00334.html · https://lists.apple.com/archives/applescript-users/2006/Apr/msg00432.html
- PowerPoint `SlideShowView.Next` end-of-show behaviour (VBA): https://msdn.microsoft.com/en-us/library/office/ff762123(v=office.14)
- HID exclusive access (`kIOHIDOptionsTypeSeizeDevice`): https://opensource.apple.com/source/headerdoc/headerdoc-8.0/testsuite/sources/tdefenum.h.auto.html · https://developer.apple.com/forums/thread/795686 · Karabiner DriverKit caveat: https://gist.github.com/akemin-dayo/0e7291b85efc107427b5b12e6d6608bd
- Input Monitoring requirement (macOS 10.15+): https://docs.google.com/presentation/d/1nEaiPUduh1vjks0rDVRTcJaEULbSWWh1tVdG2HF_XSU/htmlpresent
- Keynote export formats incl. HTML with builds: https://support.apple.com/guide/keynote/tana0d19882a/mac · https://help.apple.com/keynote/mac/7.2/en.lproj/tana0d19882a.html · HTML export media limitations: https://discussions.apple.com/thread/8077841 · https://discussions.apple.com/thread/251465266
- Keynote Interchange Format (.keyx): https://developer.apple.com/documentation/keynoteinterchangeformat · release notes: https://developer.apple.com/documentation/keynoteinterchangeformat/keynote-interchange-format-release-notes
- Aspose.Slides rendering: https://docs.aspose.com/slides/cpp/convert-presentation/ · Syncfusion vs Aspose: https://www.syncfusion.com/blogs/post/syncfusion-powerpoint-library-vs-aspose-slides
- Landscape: Preseria https://platform.softwareone.com/product/preseria/PCP-9576-3253 · SlideDog https://apps.apple.com/us/app/slidedog/id1395436863 · Slideshow City https://www.softwareadvice.co.uk/software/545060/Slideshow-City · Presentable https://apps.apple.com/app/id636279585 · r/ProAudiovisual thread on the same problem https://redlib.ssps.io/r/ProAudiovisual/comments/ep9j6w/macos_audiovideopresentation_queuing_software/feicacm/
