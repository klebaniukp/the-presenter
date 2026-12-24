# The Presenter — project guide for Claude Code

The Presenter (module and target names keep the short form `Presenter`) is a **native macOS stage-playback app for live events**. One operator runs a stage: a background **loop** item, an optional **situational** item, and a **queue** of speaker decks (PPTX, Keynote, PDF, HTML, video). Speakers advance slides with a clicker; when a deck ends, the show moves to the next queued item or falls back to situational/loop. The operator can override at any time and use the Mac freely (Finder, USB sticks) without breaking the speaker's clicker.

Read before starting any work:
1. `docs/discovery/00-summary-mac-path-takeaways.md` — decisions in one page
2. `docs/WORK_PLAN.md` — phases, milestones, acceptance criteria
3. `docs/discovery/01-architecture-and-format-handling.md` — full architecture
4. `docs/discovery/02-clicker-input-usb-and-bluetooth.md` — input design
5. `docs/discovery/03-…` and `04-…` — platform options considered (context only)

## Settled decisions (don't relitigate without new evidence)
- **Swift**, AppKit for windows/output + SwiftUI for operator UI. No Electron/Tauri.
- **Distribution outside the Mac App Store**, open source, downloaded from GitHub. No App Sandbox (needs HID seize + Apple Events to other apps). Hardened Runtime with the Apple Events entitlement. **Not Developer ID signed or notarized for now** (owner, 2026-12-24: no paid Apple Developer account yet): builds are ad-hoc signed, so a downloaded build shows a Gatekeeper warning and must be approved by hand, or built from source. Developer ID signing and notarization stay the target if an account is bought.
- **Bundle identifier**: `app.presenter.ThePresenter`, final (owner, 2026-12-24).
- **Clicker input at HID level**: exclusive seize (`kIOHIDOptionsTypeSeizeDevice` or CoreHID equivalent), USB and Bluetooth through the same code path; `CGEventTap` only as fallback. Never rely on window focus for clicker input. Anything that needs administrator rights (a privileged helper for the seize, see issue #28) sits behind a flag that users can turn off; without it the app falls back to a route that needs none (owner, 2026-12-24).
- **Hybrid playback**: own players for PDF (PDFKit), images/video (AVFoundation), HTML (WKWebView). PowerPoint and Keynote are **remote-controlled engines** via Apple Events — never focus-dependent keystroke injection.
- **Every deck gets a pre-rendered safe-mode copy** (slide images + video overlay metadata) at ingest.
- **One presenter view owned by Presenter**; engines' own presenter views are disabled.
- **Output window**: borderless NSWindow, elevated level, joins all Spaces, pinned to a display by UUID. Never use native full screen.
- **Curtain**: Presenter's output window hides engine launches/dialogs/"end of show". Plan B if window levels fail: ScreenCaptureKit compositor.
- **Platform-neutral core**: show state machine, queue, models, policies live in a Swift package with **no AppKit/IOKit imports**, so a Windows port stays possible.

## Architecture / module layout (target)
```
Presenter.xcodeproj (or XcodeGen project.yml)
Packages/
  PresenterCore/        # platform-neutral: models, ShowController state machine, policies, persistence format. Pure Swift, fully unit-tested.
  PresenterInput/       # HID device manager, learn mode, profiles, seize, event-tap fallback → emits InputAction
  PresenterDisplay/     # display registry (UUID), output window, curtain, hot-plug
  PresenterPlayers/     # Player protocol + PDFPlayer, ImagePlayer, VideoPlayer, HTMLPlayer, SafeModePlayer
  PresenterEngines/     # KeynoteEngine, PowerPointEngine (Apple Events adapters conforming to Player)
  PresenterLibrary/     # ingest, library storage, checksums, preflight, thumbnail/safe-mode generation
  PresenterSession/     # show session: restore at launch, saving the show, link between the show and the library (headless)
  PresenterRemote/      # (v1.1) embedded HTTP/WebSocket server, Bonjour, web UI assets
App/                    # SwiftUI operator UI, presenter view, settings, permissions onboarding
Spikes/                 # throwaway Phase 0 prototypes, one folder per spike, each with FINDINGS.md
docs/
```

Central abstraction (refine in M1/M4): every playable item is driven through one `Player` protocol — load/preload, start(at:), next, previous, goTo, stop, current position, slide count, notes, thumbnails, `isAtEnd`, and an event stream (positionChanged, ended, failed). Engines and own players both conform; `ShowController` only talks to `Player`.

## Working rules
- Work milestone by milestone as in `docs/WORK_PLAN.md`; each milestone ends with its acceptance criteria met and the plan's checkbox ticked.
- **Phase 0 spikes come first.** Spikes are throwaway; put code in `Spikes/<name>/` and record results in `Spikes/<name>/FINDINGS.md` (what worked, what didn't, numbers, decision). If a finding contradicts a settled decision, update `docs/discovery/00-summary-mac-path-takeaways.md` and flag it.
- Apple Events to PowerPoint/Keynote are **slow and can hang**: never call them on the main thread; use a dedicated serial queue/actor per engine, explicit timeouts, and treat every call as fallible.
- Live-show code paths must **never block, crash or show a modal** on the output display. Prefer degrading (safe mode, black, loop) over failing.
- Every input action and state transition is logged (os_log / unified logging, subsystem `app.presenter`) with timestamps — needed for show debugging.
- `PresenterCore` changes need unit tests. State machine behaviour is specified as table-driven tests.
- Keep secrets/certs out of the repo.
- Target macOS: **deployment target macOS 14 (Sonoma)**, supported 14, 15 and 26; Apple Silicon first (owner, 2026-12-22). Clicker input therefore uses the **IOKit HID Manager**; CoreHID is macOS 15+ only (verified 2026-12-22 in the Xcode 27 SDK: every CoreHID declaration is `@available(macOS 15, *)`) and may only be used behind an availability check. The development Mac runs macOS 26.7, so behaviour on 14 and 15 is not tested until a machine or VM with those versions exists.

## Domain vocabulary
- **Item**: anything playable (deck, PDF, video, HTML, image set).
- **Loop**: always-available background item. **Situational**: optional fallback item, armed/disarmed.
- **Queue**: ordered list of speaker items.
- **End-of-deck policy**: what happens after Next on the last slide (next in queue / fallback / hold / black), with optional **end guard** (second press or operator confirm).
- **Engine**: external app driven remotely (PowerPoint, Keynote). **Own player**: rendered by Presenter.
- **Safe mode**: pre-rendered images (+ video overlays) of a deck, used as thumbnails and crash fallback.
- **Curtain**: Presenter's output window covering the output display during transitions.
- **Preflight**: ingest checks (fonts, codecs, links, macros, dialogs) → green/amber/red badge.

## Owner's answers (2026-12-22)
- **macOS**: support macOS 15 (Sequoia) and, if it does not limit the design, macOS 14 (Sonoma). See "Target macOS" above for the one known limit (no CoreHID on 14).
- **Clickers**: no house kit yet; the owner will choose and buy one. The per-clicker test matrix in spike S1 waits for that hardware.
- **PowerPoint**: Microsoft PowerPoint for Mac 16.114.1 is installed on the development Mac (verified 2026-12-22 from the app bundle; it requires macOS 14.0+).
- **Keynote**: about 1 deck in 15 is Keynote (owner). Keynote 14.5 is installed on the development Mac (verified 2026-12-22; requires macOS 14.0+).
- **Product name**: The Presenter.

## Process
- Task notes live in `work-tracker/<task>/` and **are committed** in this repository (owner, 2026-12-22). Rules: `.claude/rules/working-rules.md`.
- Every change goes through a branch and a small pull request to `main`. Pull requests are opened by Claude. While the project is in its early build phase Claude also merges them, after its own checks and review (owner, 2026-12-24); the owner will say when that ends. Follow-ups and problems found on the way become GitHub issues.
- When something needs the owner (a decision, hardware, a permission prompt), flag it — a GitHub issue plus a line in the task's `progress.md` — and carry on with other work items. Stop only when the owner's input blocks everything that is left (owner, 2026-12-22).
- Every part ships with tests. `swift test` must pass for each package a change touches.
