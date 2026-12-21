# Presenter — Discovery addendum: Windows vs macOS vs browser-only

*5 Dec 2026 · complements 01 (architecture) and 02 (clicker input)*

## Verdict
- **macOS stays the primary platform.** It is the only OS that can run *both* PowerPoint and Keynote natively, and Keynote support is a core requirement.
- **Windows would be better for a PowerPoint-only operation**, mainly because PowerPoint's Windows automation is much richer. It fails on Keynote.
- **A pure browser app** can do the show-control logic, PDF, HTML and video well, but has to give up focus-independent clicker capture, Keynote, full-fidelity PPTX, driving PowerPoint/Keynote, USB detection and reliable screen pinning. Several of these can be worked around with extra hardware or a small native helper — at which point it is no longer "pure browser".

## Windows: what gets better, what breaks
| Area | Windows | macOS |
|---|---|---|
| PowerPoint control | ✅✅ COM automation with slide-show events (begin, next slide, next click, end) and `GetClickIndex` / `GetClickCount`, so the app knows exactly how many animation clicks remain → precise end-of-deck detection | ✅ AppleScript: next/previous/slide index work; animation-click state likely not exposed (spike) |
| PowerPoint fidelity | ✅✅ Reference implementation; some features/add-ins are Windows-first | ✅ Very good, minor gaps |
| Keynote | ❌ No Keynote app. Options: Keynote for iCloud in a browser (internet + Apple ID, presenter notes not visible while playing, videos reported not to play from Windows browsers, soundtrack/narration don't play) or pre-convert on a Mac (PPTX/PDF/video, lossy) | ✅✅ Native, scriptable |
| Per-device clicker capture | ✅ Raw Input identifies the source device of each key press; blocking it system-wide needs a low-level hook combo or a third-party filter driver (e.g. Interception) — doable, a bit messier | ✅ HID seize, clean |
| Display pinning, topmost window | ✅ Good (topmost windows, no Spaces) | ✅ Good (window level + collection behaviour) |
| Event-industry fit | ✅ Most AV / speaker-ready-room setups are Windows | ⚠️ Smaller, but your own setup is Mac |

**Option for later:** keep the show controller, queue logic, presenter-view UI and preflight in a platform-neutral core, with platform "engine adapters" (Keynote/PowerPoint-Mac adapter, PowerPoint-COM adapter). A Windows build then supports PPTX/PDF/HTML/video natively and accepts Keynote only as pre-converted files.

## Browser-only: what you'd forfeit
| # | Capability | In a browser | Workaround (and its cost) |
|---|---|---|---|
| 1 | **Clicker works when the app isn't focused** — the #1 pain point | ❌ Keyboard events go only to the focused tab. WebHID cannot read keyboards (keyboard/mouse collections are blocked by design), and clickers are keyboards. | (a) Dedicated playback machine where nobody touches anything except the browser (kiosk). (b) **Network clicker**: phone remote, or a small box (e.g. Raspberry Pi) that holds the clicker's dongle and sends button presses to the web app over the LAN/WebSocket — focus-independent, but extra hardware. |
| 2 | Keynote files | ❌ Can't render .key | Pre-convert on a Mac (PDF/images/HTML export — loses builds or video), or Keynote for iCloud (internet, limited) |
| 3 | PPTX with animations, transitions, embedded video, morph | ⚠️ Needs a JS/WASM renderer or server-side conversion — partial fidelity | Convert to images + video overlay ("safe mode"); or PowerPoint for the web (cloud upload, internet, Microsoft account) |
| 4 | Driving real PowerPoint/Keynote | ❌ Impossible from a browser | — |
| 5 | Speaker's fonts | ⚠️ Only fonts embedded in the deck or loaded as web fonts; reading installed fonts needs the Chromium-only Local Font Access API | Preflight + font upload |
| 6 | Output pinned to a chosen display | ⚠️ Window Management API (Chromium only, permission prompt, fullscreen needs a user gesture; Esc or OS events can drop fullscreen) | Kiosk-mode browser launched with fixed window position |
| 7 | USB stick detection / import | ❌ No mount events; manual file picker or drag-drop only | Fine with your second-PC LAN upload workflow |
| 8 | Video codecs | ⚠️ Browser codecs only (H.264, VP9/AV1, HEVC in Safari); WMV/old AVI fail | Transcode at ingest (server-side) |
| 9 | Crash isolation / system control | ⚠️ A browser update, popup, permission prompt or tab crash can hit the stage | Dedicated machine, locked browser version |

**What a browser does well:** queue/loop/situational logic, presenter view in a second window, PDF (pdf.js), HTML decks, video playback, LAN upload and multi-device remote control, cross-platform (Mac/Windows/Linux).

**Middle ground (if cross-platform matters):** web UI + small native helper per OS (clicker capture, file system/USB, driving PowerPoint/Keynote, conversions), or a desktop shell (Tauri/Electron) wrapping the web UI with native plugins. This keeps most code shared, but the hard parts (input, engines, windows) are still native per OS — the same work as in 01, just packaged differently.

## Recommendation
1. Build Mac-first, native (as in 01).
2. Structure the code so the show controller and UI are platform-neutral, with OS-specific adapters for input, displays and engines.
3. Treat Windows as a possible second target (PowerPoint/PDF/HTML/video + pre-converted Keynote), not as a replacement.
4. Treat browser-only as unsuitable for the stage machine; use web tech for the remote/upload/stage-manager UI.

## Sources
- WebHID blocks keyboards: https://wicg.github.io/webhid · https://github.com/WICG/webhid/issues/12 · https://codereview.chromium.org/258733002/
- Window Management API: https://developer.chrome.com/docs/capabilities/web-apis/window-management · https://www.w3.org/TR/2024/WD-window-management-20240607/
- Keynote on Windows / iCloud: https://discussions.apple.com/thread/7271139 · https://support.apple.com/bn-in/guide/keynote-icloud/gilb26d091f8/1.0/icloud/1.0 · https://discussions.apple.com/thread/255042628 · https://support.apple.com/en-mo/105051
- PowerPoint click state: https://learn.microsoft.com/en-us/OFFICE/VBA/API/powerpoint.slideshowview.getclickindex · https://learn.microsoft.com/en-us/previous-versions/office/developer/office-2010/ff762793(v=office.14)
