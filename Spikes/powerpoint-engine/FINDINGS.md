# S3: PowerPoint engine spike

Status: tool built and tested against a fake PowerPoint; **nothing has been run against the real app**. Every result below is `not run`.

## Setup

| | |
|---|---|
| PowerPoint | Microsoft PowerPoint for Mac 16.114.1 |
| macOS | 26.7 on the development Mac (14 and 15 not tested) |
| Tool | `Spikes/powerpoint-engine`, `powerpoint-spike`, bundle identifier `app.presenter.spike.powerpoint` |
| Test decks | `P1.pptx`, `P2.pptx` and the dialog decks: see "Test decks" in `work-tracker/S2-S3-engine-spikes/spec.md`. None are committed |
| Run sheet | "Stage 2 run sheet" in the same spec |

Build, then use the binary as `T` of the run sheet, from the folder with the copies of the decks:

```
swift build --package-path Spikes/powerpoint-engine
T="$PWD/Spikes/powerpoint-engine/.build/debug/powerpoint-spike"
"$T" --help
```

Dialog decks: `python3 Spikes/powerpoint-engine/make-dialog-decks.py <P1.pptx> <output folder>` (the source is not changed).

Each run writes a log to `Spikes/powerpoint-engine/runs/` (ignored by git); `"$T" table` merges them into the table under "Results". A verdict is replaced when the same subcommand is run again; delete `runs/` to start over.

## Dictionary

Read from `sdef` of PowerPoint 16.114.1 (2026-12-22). "In the dictionary" never means "works".

| Checklist line | In the dictionary | Note |
|---|---|---|
| Open | `open` (standard suite); `presentation` has `read only`, `password` | The tool opens through `NSWorkspace` without activating |
| Run | `run slide show` on `slide show settings`, result `slide show window` | |
| Start at slide 1 | `starting slide`, `ending slide`, `range type` = `slide show range` | The tool sets all three. Whether `starting slide` alone is honoured is open |
| Show type | `show type`: `slide show type speaker`, `… window`, `… kiosk`, `… presenter` | |
| Presenter view off | `show with presenter` (boolean) | |
| Target monitor | **None** | `swap displays` exists only for the `presenter tool`. `slide show window` has settable `bounds` |
| Next / previous | `go to next slide`, `go to previous slide` | Declared for `slide show view` |
| Go to slide N | `go to slide` … `number` | Declared for `view`, not `slide show view` |
| The show view | `slideshow view` of `slide show window` | |
| State | `slide state`: running, paused, black screen, white screen, done | |
| Position | `slide index` of `slide`; `current show position`; `slide number` | Three different numbers |
| Slide count | count of `slide` elements of `presentation` | |
| Notes | `notes page` of `slide`, its `place holder` of type body, `text frame`, `text range`, `content` | |
| Animation clicks | **None** for the current click; `print steps` on `slide` | Microsoft describes PrintSteps as the number of slides needed to print the builds, which is not the same as clicks. `clicks` counts click effects in the PPTX XML |
| Time on slide | `slide elapsed time`, `presentation elapsed time` | |
| Video | `get player from`; `play player`, `pause player`, `stop player`; `player state` | Not exercised by the tool; row 13 is visual |
| End the show | `exit slide show` | |
| Export | `save` … `in` … `as`, with `save as PNG`, `save as PDF` and others | `save` declares `as` as `saveable file format`, not this enumeration, so acceptance is open. No size option |
| Dialogs: detect | **No** application-level property. `window` has `modal` and `sheet` | Detected from outside: timeout plus a new window |
| Dialogs: suppress | `automation security`, `start up dialog`, `update links` | There is no `display alerts`. No subcommand sets these |

What the dictionary does not offer, and the design has to live with:

- No command or property chooses a display.
- No click index or click count. The `effect` and `timing` classes do not expose the trigger either.
- No way to suppress alerts.

Known limit: `clicks` reads only the slide parts, so click animations on slide layouts and masters are not counted. Whether PowerPoint waits for a click on those is not verified.

## Results

| Id | Capability | Verdict | Numbers | Note |
|---|---|---|---|---|
| 0 | Permission granted and attributable | not run |  |  |
| 1 | Open by Apple Event | not run |  |  |
| 2 | Start from slide 1 regardless of the saved slide | not run |  |  |
| 3 | Chosen display, presenter view off | not run |  |  |
| 4 | Next / previous, one build at a time; bursts | not run |  |  |
| 5 | Slide number (with a hidden slide), count, lag after start and next | not run |  |  |
| 6 | Go to slide N during a show | not run |  |  |
| 7 | Notes | not run |  |  |
| 8 | Stop | not run |  |  |
| 9 | End of show: Next on the last build; how it is detected | not run |  |  |
| 10 | Export PNG and PDF, time | not run |  |  |
| 11 | Works while not frontmost; focus not stolen | not run |  |  |
| 12 | Dialogs: detect, suppress | not run |  |  |
| 13 | Video, audio, Magic Move / Morph, action builds (visual) | not run |  |  |
| 14 | PowerPoint only: click count (XML vs `print steps` vs real) | not run |  |  |

## Dialogs

Not run. For each dialog deck note: did a dialog appear, its text, did Apple Events still get replies, what `watch` printed.

| Deck | Dialog | Replies while open | Seen by `watch` |
|---|---|---|---|
| truncated (repair) | not run | | |
| missing font | not run | | |
| missing video | not run | | |
| `.pptm` with macros (optional) | not run | | |

## Decision

Not made. Stage 2 decides between:

- **A (preferred if the XML counts match):** `isAtEnd` = last visible slide and clicks sent since entering it are at least the expected clicks. After Previous or a jump the count is unknown, so `isAtEnd` is false and the engine reports `ended`.
- **B:** no `isAtEnd`; detect `slide show state done` or the window closing. The audience may briefly see PowerPoint's end screen; `end-test` measures for how long.

## Impact on the plan

None until stage 2 has been run.
