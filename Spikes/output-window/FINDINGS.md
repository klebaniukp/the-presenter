# S4 findings: output window and curtain

Nothing has been observed yet: no window has been shown and neither engine has been started. Every row is `not run` until the live run (run sheet in [the spec](../../work-tracker/S4-output-window/spec.md)).

```
swift build --package-path Spikes/output-window
swift test --package-path Spikes/output-window
Spikes/output-window/.build/debug/output-spike --help
```

## Results

To fill: paste the output of `output-spike table`, then add notes, without client deck names.

| Id | Condition | Capability | Verdict | Numbers | Note |
|---|---|---|---|---|---|
| 0 | accessory/key | Each exit works | not run |  |  |
| 0 | accessory/mouse | Each exit works | not run |  |  |
| 0 | accessory/time | Each exit works | not run |  |  |
| 0 | accessory/control-c | Each exit works | not run |  |  |
| 0 | accessory/hangup | Each exit works | not run |  |  |
| 0 | accessory/stuck | Each exit works | not run |  |  |
| 0 | regular/key | Each exit works | not run |  |  |
| 0 | regular/mouse | Each exit works | not run |  |  |
| 1 | accessory/still | Fills the chosen display | not run |  |  |
| 2 | accessory/cmdtab | Cmd-Tab | not run |  |  |
| 3 | accessory/mission | Mission Control | not run |  |  |
| 4 | accessory/spaces | Spaces switching, also to a full-screen app on that display | not run |  |  |
| 4 | accessory/fullscreen | Spaces switching, also to a full-screen app on that display | not run |  |  |
| 4 | regular/fullscreen | Spaces switching, also to a full-screen app on that display | not run |  |  |
| 5 | accessory/finder | Finder in use; focus not taken | not run |  |  |
| 6 | accessory/replug | Unplug and replug | not run |  |  |
| 6 | accessory/replug-port | Unplug and replug | not run |  |  |
| 7 | accessory/sleep | Sleep, lid closed, mirroring on/off | not run |  |  |
| 7 | accessory/lid | Sleep, lid closed, mirroring on/off | not run |  |  |
| 7 | accessory/mirror | Sleep, lid closed, mirroring on/off | not run |  |  |
| 8K | accessory | Keynote: Show window found | not run |  |  |
| 8K | regular | Keynote: Show window found | not run |  |  |
| 8P | accessory | PowerPoint: Show window found | not run |  |  |
| 8P | regular | PowerPoint: Show window found | not run |  |  |
| 9K | accessory | Keynote: Curtain above the running show | not run |  |  |
| 9K | regular | Keynote: Curtain above the running show | not run |  |  |
| 9P | accessory | PowerPoint: Curtain above the running show | not run |  |  |
| 9P | regular | PowerPoint: Curtain above the running show | not run |  |  |
| 10K | accessory/order | Keynote: Reveal and hide without flicker (depends on the owner's video) | not run |  |  |
| 10K | accessory/alpha | Keynote: Reveal and hide without flicker (depends on the owner's video) | not run |  |  |
| 10K | accessory/fade | Keynote: Reveal and hide without flicker (depends on the owner's video) | not run |  |  |
| 10P | accessory/order | PowerPoint: Reveal and hide without flicker (depends on the owner's video) | not run |  |  |
| 10P | accessory/alpha | PowerPoint: Reveal and hide without flicker (depends on the owner's video) | not run |  |  |
| 10P | accessory/fade | PowerPoint: Reveal and hide without flicker (depends on the owner's video) | not run |  |  |
| 11K | accessory | Keynote: Curtain holds while the show starts and ends (depends on the owner's video) | not run |  |  |
| 11P | accessory | PowerPoint: Curtain holds while the show starts and ends (depends on the owner's video) | not run |  |  |
| 13K | accessory/window | Keynote: Capture delivers frames, also while covered | not run |  |  |
| 13K | accessory/cover | Keynote: Capture delivers frames, also while covered | not run |  |  |
| 13P | accessory/window | PowerPoint: Capture delivers frames, also while covered | not run |  |  |
| 13P | accessory/cover | PowerPoint: Capture delivers frames, also while covered | not run |  |  |
| 14K | accessory/window | Keynote: Capture latency (estimated) | not run |  |  |
| 14K | accessory/cover | Keynote: Capture latency (estimated) | not run |  |  |
| 14P | accessory/window | PowerPoint: Capture latency (estimated) | not run |  |  |
| 14P | accessory/cover | PowerPoint: Capture latency (estimated) | not run |  |  |
| 15K | accessory/window | Keynote: Capture quality | not run |  |  |
| 15K | accessory/cover | Keynote: Capture quality | not run |  |  |
| 15P | accessory/window | PowerPoint: Capture quality | not run |  |  |
| 15P | accessory/cover | PowerPoint: Capture quality | not run |  |  |
| 16 |  | Capture permission | not run |  |  |

- One line per row and condition (policy, step, method, output, level). There is no overall verdict per row; how the lines add up is in "Conditions and evidence" in the spec.
- A verdict of `works` needs both what the tool measured and the owner's `yes`, on the same run; row 14 is the tool's alone.
- Sampling every 50 ms can miss a short flash, so rows 10 and 11 depend on the owner's video.
- Row 14 is an estimated latency: it leaves out the panel and does not prove that a frame made its display tick.
- The results describe one output display, and the macOS version of the live run only; macOS 14 and 15 stay untested.

## Setup of the live run

Not run: macOS version, "Displays have separate Spaces", engine versions.

## Decision

Not run. Rule: see "Decision rule for FINDINGS" in the spec.
