# Presenter — Initial work plan

*21 Dec 2026 · based on docs/discovery/00–04*

Estimates assume one developer working with Claude Code. They are rough and will be revised after Phase 0.

| Phase | Goal | Rough duration |
|---|---|---|
| 0 | Repo set-up + de-risking spikes | 1–2 weeks |
| 1 | MVP: run a real event end-to-end | 6–8 weeks |
| 2 | v1.1: LAN, USB, HTML, mid-talk safe-mode | 3–4 weeks |
| 3 | Later: compositor, .keyx, Windows, etc. | open |

---

## Phase 0 — Setup and spikes

**Goal:** prove or disprove the risky assumptions before building the app. Each spike lives in `Spikes/<name>/`, is throwaway, and ends with a `FINDINGS.md` (setup, results, numbers, decision, impact on the plan).

### P0.0 Repo scaffold
- [x] Git repo, `.gitignore` for Xcode/Swift, this `docs/` folder, `CLAUDE.md`.
- [x] Xcode project (or XcodeGen `project.yml`) with the app target and empty local Swift packages listed in `CLAUDE.md`.
- [x] Hardened Runtime on, App Sandbox off, `NSAppleEventsUsageDescription` set, Apple Events entitlement.
- [x] CI-free for now; `swift test` runs for `PresenterCore`.
- **Done when:** app launches showing an empty window; `swift test` passes on an empty test.

### S1 Clicker capture (HID seize, USB + Bluetooth)
- [ ] CLI/mini-app that lists HID devices (vendor/product, transport, usage page/usage), "learn" mode, seizes the learned device, prints normalised actions (Next/Prev/Black/other).
- [ ] Compare **CoreHID** vs **IOKit HID Manager**; choose one and the minimum macOS version.
- [ ] Test matrix: every clicker in the house kit + at least one BT Classic, one BLE, one dual-mode, one media-key remote; with/without Logi Options+ and Karabiner installed.
- [ ] Measure: press-to-callback latency, wake-from-sleep behaviour for BT, reconnect + re-seize after BT drop.
- [ ] Verify seized presses do **not** reach Finder/TextEdit; laptop keyboard unaffected.
- [ ] Event-tap fallback works when seize fails.
- **Done when:** FINDINGS has a pass/fail table per clicker and a chosen API.

### S2 Keynote engine
- [ ] Open a .key via Apple Events, `start … from slide 1` regardless of saved slide, `show next` / `show previous` (builds advance one at a time), `stop`.
- [ ] Read current slide number, slide count, presenter notes; measure lag of `current slide` after start/next.
- [ ] Get the slideshow onto a chosen display with Keynote's presenter display **off**; document how (Keynote settings vs scripting).
- [ ] Detect end of show; behaviour when Next is sent on the last build of the last slide.
- [ ] Embedded video/audio playback, Magic Move, action builds.
- [ ] Export images + PDF via script (for safe mode); measure time per deck.
- [ ] Commands work while Keynote is **not** frontmost.
- **Done when:** FINDINGS lists each capability as works / works with caveat / doesn't, with latencies.

### S3 PowerPoint engine
- Same checklist as S2 for PowerPoint for Mac: `run slide show` from slide 1, `go to next slide` / `go to previous slide` on the slide show view, slide index/count, notes, target monitor, presenter view off, end-of-show detection.
- [ ] Check whether animation click state (click index/count) is available on Mac; if not, define the end-of-deck heuristic.
- [ ] Catalogue modal dialogs (repair, macros, missing fonts, update links, sign-in) and whether they can be detected/suppressed before showtime.
- [ ] Export slides as PNG via script; measure time.
- **Done when:** FINDINGS as in S2 + list of dialogs and mitigations.

### S4 Output window + curtain
- [ ] Borderless window on a display chosen by UUID; survives Cmd‑Tab, Mission Control, Spaces switching, Finder use, display unplug/replug.
- [ ] Can the curtain window sit **above** a running Keynote / PowerPoint slideshow? Which window level is needed? Reveal/hide without flicker?
- [ ] If not: prototype ScreenCaptureKit capture of the engine's slideshow window into our output window; measure latency and quality → decide Plan B.
- **Done when:** decision "curtain works" or "compositor needed", with evidence.

### S5 Preload + switch time
- [ ] With engines preloaded (document open, slideshow armed), measure time from "end of deck A" to "slide 1 of deck B visible" for PPTX→KEY, KEY→PPTX, PDF→PPTX, etc.
- **Done when:** numbers recorded; target < 1 s audience-visible gap (curtain covers the rest).

### S6 Safe mode quality
- [ ] PPTX: PNG export + parse slide XML for video shapes/positions → AVPlayer overlay at those coordinates. Compare against the real show on 5–10 real decks.
- [ ] KEY: image/PDF export; video positions if obtainable (or via .keyx).
- **Done when:** visual comparison noted; go/no-go on safe mode as crash fallback.

### S7 .keyx exploration (low priority)
- [ ] Export a deck to `.keyx` from current Keynote; check what notes/media/structure are available.

### Phase 0 gate
- [ ] Update `docs/discovery/00-summary-mac-path-takeaways.md` with spike outcomes and any changed decisions.
- [ ] Re-estimate Phase 1.

---

## Phase 1 — MVP

**Goal:** run a real event: loop + situational + queue of PPTX/KEY/PDF/video decks, clicker that works regardless of focus, unified presenter view, crash recovery.

### M1 Core domain (`PresenterCore`, platform-neutral)
- [x] Models: `Item` (id, kind, source file, library path, safe-mode assets, preflight result), `Show` (loop, situational + armed flag, queue, per-item end-of-deck policy, global defaults).
- [x] `ShowController` state machine: `loop`, `situational`, `presenting(item, position)`, `transitioning(from,to)`, `black`, `frozen`.
- [x] Inputs: `next`, `previous`, `black`, operator commands (goLoop, goSituational, goNextInQueue, goItem(id), returnTo(item, slide), freeze), player events (`ended`, `failed`, `positionChanged`).
- [x] End-of-deck policies: nextInQueue → fallback; fallback = situational if armed else loop; hold; black; optional end guard (second Next or operator confirm within N seconds).
- [x] Preload policy: which item to preload next.
- [x] Persistence: show state serialised (Codable/JSON) on every transition.
- **Acceptance:** table-driven unit tests cover every transition and policy; 100% of state machine paths tested; no AppKit/IOKit imports.

### M2 Displays and output (`PresenterDisplay`)
- [ ] Display registry: list displays, stable IDs (UUID), names; remember output + presenter display choice.
- [ ] Output window per S4 findings; content host for players; curtain layer (black / loop frame / last frame).
- [ ] Hot-plug: output returns to the remembered display automatically; operator alert if missing.
- **Acceptance:** output stays put through Cmd‑Tab, Spaces, Finder use and cable replug (manual test script in `docs/test-scripts/`).

### M3 Input (`PresenterInput`)
- [ ] Device manager per S1 choice: enumerate, hot-plug, learn, seize, re-seize after reconnect.
- [ ] Profiles: per-device mapping of keyboard + consumer usages → actions; built-in presets for house clickers; editable in settings.
- [ ] Debounce / double-fire guard (configurable, default ~250 ms).
- [ ] Event-tap fallback + operator warning.
- [ ] Status stream: connected, transport, last press, battery (if available).
- [ ] Permissions onboarding for Input Monitoring (and Accessibility if fallback used).
- **Acceptance:** with Finder frontmost, clicker drives the show; clicker presses never reach other apps; BT clicker reconnect re-seizes within 2 s.

### M4 Player protocol + own players (`PresenterPlayers`)
- [x] `Player` protocol (load, preload, start(at:), next, previous, goTo, stop, position, count, notes, thumbnails, isAtEnd, events).
- [x] `PDFPlayer` (PDFKit, pre-render next page, Beamer split-notes option).
- [x] `VideoPlayer` (AVFoundation, loop flag, gapless loop for the Loop item).
- [x] `ImagePlayer` (single image or folder as deck).
- [x] `SafeModePlayer` (images + video overlays from ingest).
- **Acceptance:** PDF/video/image items play on the output display, next/prev instant (< 50 ms for pre-rendered pages).

Open: "on the output display" in the acceptance line. There is no output window before M2, so M4 is tested headless; the 50 ms is measured up to handing the picture to the view's layer (`SwitchTimeTests`), not to the screen.

### M5 Keynote engine (`PresenterEngines`)
- [ ] `KeynoteEngine: Player` per S2 findings; dedicated actor/queue, timeouts, retries.
- [ ] Start from slide 1 always; display targeting; presenter display off.
- [ ] Position/notes polling or events; end detection; error → `failed` event.
- [ ] Preload support.
- **Acceptance:** a queue of 3 Keynote decks plays start to finish with clicker only, while operator uses Finder; no Keynote UI ever visible on output.

### M6 PowerPoint engine
- [ ] `PowerPointEngine: Player` per S3; same requirements as M5.
- [ ] End-of-deck heuristic as decided in S3.
- [ ] Dialog guard: detect blocking dialogs → `failed` → ShowController falls back to safe mode / curtain.
- **Acceptance:** same as M5 with PPTX decks incl. animations and embedded video.

### M7 Library, ingest and preflight (`PresenterLibrary`)
- [x] Import via drag-and-drop / file panel; copy into library folder, checksum, never play from source location. (The library side; drag-and-drop and the file panel come with M8.)
- [ ] Generate thumbnails + safe-mode assets (via engines' export for PPTX/KEY, PDFKit for PDF, AVAssetImageGenerator for video). (Done for PDF, images and video; PPTX and Keynote wait for the engines, M5 and M6.)
- [ ] Preflight: PPTX fonts (theme + runs) vs installed (CoreText), embedded fonts, linked media, macros, external links; video codec check (flag HEVC/WMV etc.), file size; Keynote: open off-screen and catch warnings. (All but Keynote's own warnings, which wait for M5: a Keynote deck stays unchecked.) (2026-12-22: video, sound and scripts inside PDF files are now detected too; `work-tracker/pdf-embedded-media/`.)
- [x] Badge: green/amber/red + human-readable issues. (Shown to the operator in M8.)
- [ ] Optional font install (user scope) and video transcode to H.264. (Follow-up issues: both change something for the user and need UI.) (2026-12-22: a command-line font check and Aptos install for a show computer exist, `docs/SHOW_COMPUTER.md`; the install has not been run for real.)
- **Acceptance:** importing a 50 MB PPTX completes preflight + thumbnails in reasonable time (target < 30 s) without blocking the UI; issues show in the queue.

Open: the acceptance line. The time is measured with a generated 50 MB deck and covers the file checks only; a real deck with its thumbnails needs the PowerPoint export (M6). There is no UI yet, so "without blocking the UI" is tested only for the main actor, and "show in the queue" waits for M8.

### M8 Operator UI + presenter view (`App`)
- [ ] Control window: library, show setup (loop, situational, queue), drag to reorder, per-item end-of-deck policy, preflight badges.
- [ ] Presenter view (laptop/mirror display): current + next slide/build, notes (scalable), slide X/Y, elapsed/countdown/wall clock, queue strip, clicker status.
- [ ] Big override buttons: Loop · Situational · Next in queue · Black · Freeze; operator shortcuts with modifiers.
- [ ] Rehearse mode: step through an item on the laptop only.
- **Acceptance:** an operator can run a full show from this UI without touching PowerPoint or Keynote.

### M9 Persistence, recovery, watchdog
- [ ] Restore last show state on launch; "resume at slide N" prompt. (2026-12-22: the headless part is built in `Packages/PresenterSession`: restore at launch, refresh from the library, the resume offer as data, saving on every transition. The prompt itself waits for M8; nothing uses the layer yet. Notes: `work-tracker/M9-restore/`.)
- [ ] Engine watchdog: detect PowerPoint/Keynote crash or hang → curtain → safe mode at the same slide → try to relaunch engine in background.
- [ ] Presenter crash → relaunch (login item / launch agent optional) restores output within seconds.
- **Acceptance:** killing PowerPoint mid-deck keeps the audience on the correct slide (safe mode) with < 2 s disruption.

### M10 Hardening and packaging
- [ ] Unified logging + "export logs" button.
- [ ] Show-day checklist screen (permissions, displays, clickers, engines running, preflight all green).
- [ ] Developer ID signing, notarization, DMG; Sparkle auto-update (disabled while a show is running).
- [ ] Full dress rehearsal: mixed queue of ≥ 10 real decks, loop + situational, operator using Finder throughout.
- **Acceptance:** dress rehearsal passes with zero audience-visible glitches; issues logged and fixed.

---

## Phase 2 — v1.1

- [ ] **LAN upload + remote** (`PresenterRemote`): embedded HTTP/WebSocket server, Bonjour, PIN; drag-and-drop upload from the Windows PC straight into the library + preflight; live queue view and reorder; phone as backup clicker / stage-manager view.
- [ ] **USB import panel**: detect mounts, list presentation files, import (copy + preflight), eject.
- [ ] **HTML player**: WKWebView, reveal.js adapter (next/prev/isLastSlide/notes), generic arrow-key fallback, snapshot thumbnails.
- [ ] **Mid-talk safe-mode switch**: operator button + automatic on engine failure, and switch back to the engine at the same slide.
- [ ] Speaker confidence-monitor layout (big next slide + timer).

## Phase 3 — later / backlog
- ScreenCaptureKit compositor mode (true crossfades between decks, overlays/lower thirds).
- `.keyx` reader for notes/structure without Keynote.
- Windows build: PowerPoint COM engine + Raw Input clicker, reusing `PresenterCore`.
- Own PPTX renderer (only if PowerPoint dependency becomes a problem).
- Multi-room / networked redundant playback machine.

---

## Suggested first Claude Code prompts
1. "Read CLAUDE.md and docs/. Do P0.0: scaffold the repo and packages as described. Don't implement features yet."
2. "Do spike S1 in Spikes/hid-clicker: a minimal macOS app that lists HID devices, has a learn mode, seizes the learned device and logs normalised actions. Write FINDINGS.md with a test checklist I'll fill in on real hardware."
3. "Do spike S2 in Spikes/keynote-engine …" (then S3, S4 …)
4. After the Phase 0 gate: "Implement M1 in PresenterCore with table-driven tests."
