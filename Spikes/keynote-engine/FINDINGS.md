# S2 Keynote: findings

Status: stage 1 (the tool) is built. Stage 2 (the live run) is not done: nothing below the "Dictionary" section has been observed. "In the dictionary" never means "works".

## Dictionary

Keynote 14.5, read with `sdef` on 2026-12-22 (**sdef**). Copied from `work-tracker/S2-S3-engine-spikes/spec.md`.

| Checklist line | In the dictionary (sdef) | Note |
|---|---|---|
| Open a .key | `open` (standard suite) | No option to suppress warnings |
| Start from slide 1 | `start` with optional `from` (type `slide`); direct parameter is a `document` | Confirms discovery |
| Next / previous | `show next` "Advance one build or slide."; `show previous` "Go to the previous slide." | The texts differ: previous may skip builds. Live |
| Addressed to the document | `document` responds to `show next` / `show previous`; so does `application`, through separate "classic" handlers | Neither command declares a direct parameter. Try both forms |
| Stop | `stop` (document); hidden `stop slideshow` (application) | |
| Is it playing | `playing` (application, hidden, read-only) | Marked deprecated: it is in the "Compatibility Suite", "Deprecated Keynote application properties and verbs." It is the only play-state property. No per-document value |
| Current slide | `current slide` on `document`: "The currently selected slide, or the slide that would display if the presentation was started." | The text describes the editor, not a running show. Whether it follows the show is live and critical |
| Slide number | `slide number` on `slide`: "index of the slide in the document" | Looks like file order. `skipped` is a separate property |
| Slide count | count of `slide` elements (`count`, standard suite) | |
| Notes | `presenter notes` on `slide`, `rich text` | Request plain text |
| Go to slide N in a show | Hidden `show` (direct parameter `slide`), or `show slide switcher`, `move slide switcher forward`/`backward`, `accept slide switcher` | The switcher may be visible to the audience |
| Display, presenter display off, play in window | **None** | The binary contains names such as `prefersPlayInWindow` and `KNMacPlaybackScreenConfigurationController` (verified with `strings`), so the features exist but are not scriptable |
| End of show | Only `playing` | Also watch the window disappear |
| Builds left or build count | **None** | No basis for `isAtEnd` with builds, except exporting with `all stages` |
| Video / audio control in a show | **None** (`movie` has `movie volume`, `repetition method`; no play command) | Action builds and Magic Move are visual checks |
| Export | `export` … `to` … `as` … `with properties`. `export format`: `HTML`, `QuickTime movie`, `PDF`, `slide images`, `Microsoft PowerPoint`, `Keynote 09` | |
| Export options | `image format` (`JPEG`, `PNG`, `TIFF`), `compression factor`, `skipped slides`, `all stages`, `PDF image quality` | `skipped slides` true so image N = slide N. `all stages` says "print each stage of builds"; whether it affects images is live |
| Surprises | `auto play`, `auto loop`, `auto restart` on `document` | A deck that plays on opening is a preflight item. Read all three after opening |
| Freeze | hidden `frozen` (application, settable) | Undocumented; try once |

## Setup

To be filled in by the live run: macOS and Keynote version, displays, Keynote's own display and presenter settings that worked, which app the permission prompt named, the decks used (made-up K1 and K2; no client deck names).

Build and run (from the repository root):

```
swift build --package-path Spikes/keynote-engine
Spikes/keynote-engine/.build/debug/keynote-spike --help
```

The steps are the "Stage 2 run sheet" in the spec. Run logs go to `Spikes/keynote-engine/runs/` (ignored by git); `keynote-spike table` merges them into the table below.

## Results

Verdicts: `works`, `works with caveat`, `doesn't`, `look at the screen`, `not run`.

| Id | Capability | Verdict | Numbers | Note |
|---|---|---|---|---|
| 0 | Permission granted and attributable | not run | | |
| 1 | Open by Apple Event | not run | | |
| 2 | Start from slide 1 regardless of the saved slide | not run | | |
| 3 | Chosen display, presenter view off | not run | | |
| 4 | Next / previous, one build at a time; bursts | not run | | |
| 5 | Slide number (with a hidden slide), count, lag after start and next | not run | | |
| 6 | Go to slide N during a show | not run | | |
| 7 | Notes | not run | | |
| 8 | Stop | not run | | |
| 9 | End of show: Next on the last build; how it is detected | not run | | |
| 10 | Export PNG and PDF, time | not run | | |
| 11 | Works while not frontmost; focus not stolen | not run | | |
| 12 | Dialogs: detect, suppress | not run | | |
| 13 | Video, audio, Magic Move / Morph, action builds (visual) | not run | | |

Row 13 has no subcommand: it is judged on the screen. `freeze on|off` has no row; what it did goes here.

## Decision

Open until the live run. From the dictionary alone, only end-of-deck option B is possible for Keynote (no `isAtEnd`; detect that the show ended), unless `export` with `all stages` gives a build count.

## Impact on the plan

Open until the live run.
