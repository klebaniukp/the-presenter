# S4 U3 review: capture (safety, truth of the numbers)

Date: 2026-12-22. Scope: `git diff spike/s4-window-exits..HEAD -- Spikes/output-window`. Fresh context, read-only. `capture` was not run, no window was shown, no ScreenCaptureKit object was created and no permission was requested.

**Verdict: Ready after fixes.** Safety: no Blocking finding. Numbers: three Should fix (rows 13 and 14 can record a wrong verdict), three Minor.

Paths are relative to `Spikes/output-window/Sources/`.

## Blocking

None.

## Should fix

### 1. Row 14 says `works` on a single frame

`OutputWindowKit/CaptureRules.swift:154-161`

```swift
} else if let median = statistics.medianLatency, let p95 = statistics.p95Latency {
    if plausibleLatency.contains(median) {
        latency = Outcome(
            median * 1000 <= latencyLimitMs,
```

There is no minimum number of timed frames, and row 14 is the one row where the tool decides alone, without the owner's answer.

Scenario: `--output cover`. The engine stops drawing once it is covered (risk 2 in the spec) and one frame arrives in 20 s. Row 13 correctly fails, but row 14 becomes a pass, so the table claims a measured, acceptable Plan B latency.

Evidence, **verified**: I compiled the kit outside the repository and gave `captureOutcomes` one frame with 20 ms latency, 20 s, 400 visible samples. Result: row 13 false (gap 19.9 s); row 14 true with `medianMs 20, p95Ms 20, timedFrames 1`; `verdict` for `14K` printed `works`. The existing test `row14ComparesTheMedianWithItsLimit` also expects a pass from one frame.

Smallest fix: "not measured: too few timed frames" below a stated minimum (for example 100 in 20 s), and give that test enough frames.

### 2. Row 14 also passes when our layer failed to draw the frames

`output-spike/CaptureStream.swift:207-208`, `215` and `225-226`

```swift
if renderer.status == .failed { renderer.flush() }
renderer.enqueue(sample)
...
if let shown { waiting.append((frames.count, shown)) }
...
frames[index].timing = FrameTiming(shown: shown, received: frames[index].received, presented: time)
```

Every frame gets a "presented" time at the next display-link tick, whether or not the layer accepted it. A failed renderer is flushed and forgotten: neither the count nor the error reaches the log. The visibility check does not help, because `pictureVisible` only looks at the window's place in the window list, not at its content.

Scenario: the layer rejects the frames, so our window shows black. The owner answers `no` on row 13, but row 14 needs no answer and says `works`, with a latency for a picture that never appeared. This is a first-ever run of this path, so the failure would also be hard to diagnose.

Evidence: code path **verified** by reading; the SDK header says a failed renderer does not render until `flush` is called. That the layer fails in practice is **reasoned, not run**.

Smallest fix: check `renderer.status` again after `enqueue`; do not add a failed frame to `waiting`; count failures, and make row 14 "not measured: the layer rejected N frames" if there is any.

### 3. A video that ends during the run records `doesn't` for row 13

`OutputWindowKit/CaptureRun.swift:74`

```swift
run.say("Show found: layer \(show.layer). Go to the slide with the video; the copy appears in 10 s.")
```

and `CaptureRules.swift:141-142`: `statistics.longestGap <= longestAllowedGap`.

ScreenCaptureKit sends a `complete` frame only when the picture changes. Row 13 therefore needs movement until the end of the measurement: 10 s to find the slide, the stream's start, 1 s settling and 20 s measuring, so more than 31 s after the show is found. Neither the tool nor the run sheet ("one with a playing video") says how long the video has to be.

Scenario: an ordinary 15 s clip started 5 s after the show is found ends at 20 s; measuring runs from about 11 s to 31 s. The gap is about 11 s and row 13 is `doesn't`, although the capture worked. In the `cover` line this has a consequence: the decision rule says "If the `cover` line of 13 fails, Plan B also needs a second or virtual display".

Evidence: **verified** for the rule (frames at 60 per second that stop after 9 of 20 s: row 13 false, gap 11 017 ms) and for the meaning of `idle` ("new frame was not generated because the display did not change", SDK header). The live timing is reasoned.

Smallest fix: words only, in line 74 and in run sheet steps "You need" and 11: the video must play for at least 40 s, or loop. Keep it playing until the copy disappears.

## Minor

### 4. "Nothing can prompt without `--ask`" promises too much

`OutputWindowKit/CaptureRules.swift:29` `/// made by `makeRun`; without `ask` nothing can prompt.`; `Arguments.swift`, usage: `only --ask may prompt for it (row 16)`.

Our own code keeps the promise: the only request call is behind `--ask`, and every ScreenCaptureKit call is behind a true preflight (verified by reading). But the spec itself records that macOS 15+ can show a further "bypass the system private window picker" alert when an app that already has the permission captures. That alert could appear in a run without `--ask`, at `CaptureStream.swift:66` or `96`. Not Blocking: the permission was already given, our window is not on screen at that moment, and the time limit is already running. Whether macOS 26.7 shows it: **not verified**.

Smallest fix: say "without `--ask` the tool requests nothing; macOS may still show its own capture alert", so that the owner expects it and notes it for row 16.

### 5. Row 15 cannot fail in practice (the coder's note is confirmed)

`output-spike/CaptureStream.swift:73-79`

```swift
let native = PixelSize(
    width: Int((filter.contentRect.width * scale).rounded()),
...
configuration.width = native.width
```

The buffers are compared with the size the stream was configured to produce. The SDK header says: "The width and height of the sample buffer is what is defined in the SCStreamConfiguration". If `pointPixelScale` came back as 1 on a Retina display, a half-resolution capture would still pass. The owner's look at the saved frame is the only real check, and the verdict does require it, so this is Minor. **Verified** by reading code and header.

Smallest fix: take `native` for the comparison from an independent source, the show window's bounds in the window list times the target display's pixel scale; or say in the row's note that the tool result proves nothing.

### 6. A failed second save says that nothing was saved

`output-spike/CaptureStream.swift:123-124` writes the first file, then the second; `CaptureRun.swift:111-113`:

```swift
run.say("The frames could not be saved: \(error)")
unsaved = "no frame saved"
```

If the second write fails (full disk), `…-first.png` with the owner's slide exists, while the console and row 15 say no frame was saved, and the "delete them after the session" line is not printed. The file is still in the ignored `runs/`, and run sheet step 13 deletes every `.png` there. **Verified** by reading.

Smallest fix: print "Look in runs/ and delete any .png" in that branch too.

## Answers to the questions

### A. Safety

| Question | Answer |
|---|---|
| 1. Can the picture weaken an exit? | No. `hitTest` returns the curtain view for every point in the window, so the double-click still arrives; the strip view is added after the picture and lies above it. Mouse events, level, collection behaviour, `canBecomeKey` and `canBecomeMain` are unchanged. Verified by reading; `self-check` passes, but it builds the panel without a picture |
| 2. Another way to show the window? | No. The only call is `session.orderIn()` (`CaptureRun.swift:81`), after the refusals, armed exits and `prepareWindow`, which starts the limit. `orderIn` does nothing after an exit, so an exit during `await stream.start` cannot be undone |
| 2. Kept alive, blocked, crash after close? | None found. Waiting for the stream is asynchronous, so the main thread stays free. `stopCapture` is not awaited. Late callbacks find `closed` set and add nothing; `waiting` and `frames` change together under one lock, so no index can be stale. Saving PNGs blocks the main thread, but after `orderOut`, and the watchdog is still armed |
| 3. Prompt without `--ask`? | Not from our code. See finding 4 for the system's own alert |
| 4. Frames on disk | At most two per run, only after the whole 20 s, only in `runs/`, named by run id. `git check-ignore` confirms that such a `.png` is ignored |
| 5. Only the one window? | Yes: `SCContentFilter(desktopIndependentWindow:)` with the id of the show found. No display filter anywhere |

### B. Numbers

- **Clock and unit: correct.** The header calls `displayTime` "mach absolute time"; it is converted with the timebase to seconds, the same base as `CACurrentMediaTime()` and the display link. Not seen with a real frame; the 0 to 5 s check catches a gross mismatch only.
- **Which end is measured:** neither the hand-over nor the glass, but the *target time of the first display-link tick after the hand-over*. If the frame misses that refresh, the true value is higher, so treat it as a lower estimate. The table says "Capture latency (estimated)" and the spec explains it: honest enough.
- **Late ticks: no problem.** I suspected that a busy main thread would deliver ticks with a target time in the past and make latency look too small. Refuted by a probe (screen display link, no window, main thread blocked 0, 5, 12 and 30 ms every 50 ms): the target was never in the past.
- **Idle and incomplete frames** are excluded. The kept latest buffer is used only for the saved PNG, never for a time.
- **A stalled stream** cannot look fast in row 13, whose gap includes the start and the end. In row 14 it can: finding 1.
- **No frame:** rows 14 and 15 are "not measured", row 13 fails. **Hidden in any sample:** row 14 is "not measured". Both correct.
- **Row 16: confirmed as reasoned, not run.** If preflight stays false until Terminal restarts, the first `--ask` run writes `doesn't`. The run sheet now has a second `--ask` run after the restart, which replaces it with a remark about the earlier failure. No code change needed.
- **Tests that cannot fail:** none found among the rule tests. The whole-run test for row 15 passes by construction, because the fake returns the same size on both sides.

## What was run

- `swift build`: complete. `swift test --package-path Spikes/output-window`: 101 tests passed.
- `self-check`: all ok, exit 0. `table`: 49 lines `not run`. `--help`.
- Two scratch probes outside the repository: the rules with made-up frames; display-link timing without a window.
- SDK headers read: `SCStream.h`, `CADisplayLink.h`, `NSView.h`, `AVSampleBufferVideoRenderer.h`.

Not checked: everything live (stream start, real frames, whether the layer draws, system alerts), and behaviour on macOS 14 and 15.
