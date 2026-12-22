# Presenter — Discovery summary: key takeaways for the Mac-native path

*21 Dec 2026 · distils docs 01–04*

## Decisions
1. **Native macOS app in Swift**, distributed outside the Mac App Store (Developer ID + notarization). Web tech only for the LAN upload/remote UI and HTML decks.
2. **Clicker captured at HID level** (exclusive "seize"), USB and Bluetooth through the same code. Focus no longer matters: Finder, USB import, other apps can be used mid-talk.
3. **Hybrid playback**: Presenter plays PDF, video, images and HTML itself; PowerPoint and Keynote are driven in the background by Apple Events for full fidelity. Every deck also gets a pre-rendered "safe mode" copy.
4. **One presenter view** owned by Presenter for all formats; PowerPoint/Keynote presenter views off.
5. **Show controller**: queue, loop, situational, per-item end-of-deck policy, manual overrides, preloading, crash recovery.
6. **Curtain window** on the output display hides launches, dialogs and "end of show" screens.
7. **Preflight at ingest**: fonts, video codecs, dialogs, size → green/amber/red before the speaker walks on.
8. **Windows** = possible later second target via platform-neutral core + OS adapters; **browser-only** rejected for the stage machine.

## Findings that put a decision in question (from Phase 0 planning; not yet tested on a device)

- **Decision 2, clicker seize (2026-12-22).** Exclusive seize of a HID device whose primary usage is keyboard or keypad needs a privileged (administrator/root) process; the Input Monitoring permission is not enough. Most clickers present themselves as keyboards. Sources, fetched 2026-12-22: Apple Technical Note TN2187, "As of Leopard, the kIOHIDOptionsTypeSeizeDevice option requires root privileges to be used with keyboard devices" (the note is no longer updated); Apple's published IOHIDFamily source (`IOHIDLibUserClient::open`, branch `main`), which returns `kIOReturnNotPrivileged` when the client is not privileged, the device is a keyboard and the seize option is set. In Apple developer forum thread 795686 a developer reports that the seize works from a root helper installed with `SMJobBless` and fails from an `SMAppService` daemon; an Apple engineer answers that `SMAppService` can replace `SMJobBless` and suspects a privacy (TCC) block; the thread is unresolved. Not tested on macOS 26.7 or on a real clicker. Consequence if confirmed: the app needs a privileged helper for the seize (one administrator password at setup), or another route: an event tap plus listening to the device, or per-device key mapping. Spike S1 compares the three (`work-tracker/S1-clicker-capture/spec.md`).
- **Decision on the curtain (2026-12-22).** An Apple engineer states that macOS does not layer a regular app's windows above another app's full-screen Space; the recommended way is an accessory app with a non-activating panel at screen-saver level. If the engines' slideshows use a full-screen Space, the output window needs an accessory app or a helper process. Not tested. Spike S4 tests both (`work-tracker/S4-output-window/spec.md`).

## What the Mac path gives you
- The only platform that runs both PowerPoint and Keynote natively, at 100% fidelity.
- Keynote "starts on saved slide" bug solved by scripting (`start from slide 1`).
- Clicker never leaks into other apps; laptop keyboard stays free.
- Output pinned to a display by UUID, independent of Spaces and Cmd‑Tab.

## Accepted trade-offs
- Depends on PowerPoint (Microsoft 365 licence) and Keynote being installed and well-behaved.
- PowerPoint's Mac scripting is thinner than Windows COM: animation-click state probably not visible → end-of-deck detection less precise (mitigate: detect show end, optional "end guard").
- Several permissions to grant once (Input Monitoring, Automation, maybe Accessibility).
- Bluetooth clickers: sleep/reconnect lag, OS-update regressions → recommend a USB-dongle clicker as house standard.

## Biggest unknowns (Phase 0 spikes, ~1–2 weeks)
1. Can the curtain window sit above PowerPoint/Keynote slideshow windows? (Plan B: ScreenCaptureKit compositor.)
2. PowerPoint/Keynote: run on the chosen display with their presenter view off; next/prev latency; end-of-show detection; builds and video behaviour.
3. Clicker seize matrix (USB + BT, Logi Options+, Karabiner).
4. Deck→deck switch time with preloading (target < 1 s, invisible).
5. Safe-mode quality (PNG + video overlay).

## Roadmap
- **MVP**: Swift app, own player (PDF/video/images), Keynote + PowerPoint bridges, HID clicker, queue/loop/situational, unified presenter view, library + preflight, curtain, crash recovery.
- **v1.1**: LAN upload/remote, USB import panel, HTML decks, mid-talk fallback to safe mode.
- **Later**: .keyx reader, compositor (crossfades/overlays), Windows build, own PPTX renderer if needed.
