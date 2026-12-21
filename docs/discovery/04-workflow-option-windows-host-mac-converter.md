# Presenter — Workflow option: Windows runs the show, Mac converts Keynote → PowerPoint

*5 Dec 2026 · follows 03-platform-options-windows-vs-browser.md · Status: considered, not chosen (Mac-native path selected, see 00)*

## Proposal
Swap roles: the Windows laptop becomes the stage machine (PowerPoint + Presenter app); the Mac becomes the ingest/conversion station that exports Keynote decks to .pptx and sends them over the LAN.

## Verdict
Workable — and attractive if Keynote decks are a minority — but it trades Keynote fidelity for better PowerPoint control. It does not by itself fix the original pain points: plain PowerPoint on Windows has the same clicker-focus problem, so the Presenter app is still needed (Windows build).

## What you gain
- PowerPoint COM automation on Windows: slide-show events + animation click count/index → exact end-of-deck detection, reliable queue advance.
- One playback engine (PowerPoint) for most decks → simpler stage machine, fewer moving parts.
- No macOS Spaces/full-screen quirks; Windows is the norm in event AV.
- Mac conversion is scriptable (Keynote `export` via AppleScript) → can be automated as a watch-folder pipeline.

## What you lose / risk with Keynote → PPTX export
- **Transitions & builds**: Keynote and PowerPoint have different animation systems. Magic Move has no direct equivalent; a long-time user estimates roughly half of Keynote transitions don't export. Action builds/motion paths may degrade.
- **Layout glitches**: text in grouped objects shrinking, chart axes displaced, curved shadows and custom chart formats lost.
- **Fonts**: Mac-only fonts (e.g. Helvetica Neue, SF family, many Apple-bundled fonts) are usually absent on Windows → substitution and reflow. The Windows machine needs the fonts installed.
- **Video**: Keynote decks often contain HEVC (iPhone) or ProRes .mov; PowerPoint expects H.264 MP4, and HEVC is reported as incompatible.
- **Speaker trust**: the speaker rehearsed the Keynote original; what's on screen is a converted copy.

## Mitigations (build into the Mac-side ingest)
1. Automatic export per Keynote deck: .pptx (primary) + PDF (fallback) + slide images (reference).
2. Transcode embedded HEVC/ProRes video to H.264 MP4 before/after export.
3. Font report: fonts used vs fonts installed on the Windows stage machine (synced list); offer to install.
4. Visual diff: render the exported .pptx and compare slide-by-slide against Keynote's own images; flag slides that differ (red/amber/green).
5. Flag decks using Magic Move / complex builds → speaker review or keep in Keynote.
6. **Keynote escape hatch**: keep the Mac on a second input of the video switcher with Keynote (+ Presenter Mac build later) for fidelity-critical Keynote decks.

## Decision rule
| Keynote share of decks | Recommendation |
|---|---|
| Rare (< ~10%), mostly simple | Windows stage + Mac converter is fine |
| Regular, or speakers rely on Magic Move/builds | Mac stage (PowerPoint + Keynote bridges), Windows as upload station — the plan in 01 |
| Mixed, high-stakes | Windows stage for PPTX + Mac on a switcher input for Keynote decks |

## Sources
- Keynote → PowerPoint export gaps: https://discussions.apple.com/thread/250488729 · https://discussions.apple.com/thread/252978897 · https://www.apple.com/keynote/compatibility/
- HEVC not compatible with PowerPoint: https://learn.microsoft.com/en-us/answers/questions/5918655/playback-mov-mp4-in-powerpoint-osx-version
- Keynote HEVC/ProRes → H.264 option: https://support.apple.com/en-ge/guide/keynote/tan12af068f9/mac
- Keynote video in PPTX on PC: https://discussions.apple.com/thread/915728
