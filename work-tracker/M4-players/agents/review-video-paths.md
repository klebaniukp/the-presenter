# Review: video, overlays and file paths (M4 U6 to U8)

2026-12-22, fresh context, read-only. **Verdict: Not ready.** One blocking defect (V1), one should-fix (V2), two minor (V3, V4).

Probes ran on this Mac (macOS 26) against a copy of the package outside the repository, with generated files and no window. "Verified" below means such a probe ran the real code.

## Blocking

### V1. A good video whose picture starts slightly after time zero never plays
`VideoPlayer.swift:212` (and `:207`), verified.

```swift
guard videoView.playerLayer.isReadyForDisplay, let buffer = currentBuffer else { return false }
...
return output?.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil)
```

The player waits, paused at time 0, for a decoded frame *at time 0*. If the first frame belongs to 0.02 s, none ever comes. After 5 s the player fails.

**Scenario:** a speaker's MP4 was remuxed from a transport stream, or its sound starts a moment before its picture. When its turn comes, the stage waits 5 s and then the operator sees "slide not ready in time". The file is healthy. As a loop it fails the same way; as a safe-mode overlay the video is silently missing (overlay case reasoned: same player).

| File | Video starts at | Result |
|---|---|---|
| generated, offset 0 | 0 | `started` |
| generated, offset 0.02, 0.1, 0.5 s, played once and looped | 0.02 to 0.5 s | `failed` after 5.0 s, all six |
| ffmpeg: H.264 + AAC via MPEG-TS to MP4, stream copy | 0.023 s | `failed` |
| ffmpeg: sound 0.05 s before picture | 0.05 s | `failed` |
| ffmpeg: plain, cut, fragmented, no edit list | | `started` |

Separate probe, 0.02 s offset: paused, the item is ready, the layer **is** ready for display, and only the buffer is missing. After `play()` frames arrive normally. All test clips start at 0 (`TestMovie.swift:105-113`), so no test can notice.

**Smallest fix:** treat the buffer as optional: wait for `isReadyForDisplay` and `currentItem?.status == .readyToPlay`, then `firstFrame = currentBuffer`. Tried in the copy: every file above starts, and the existing video and safe-mode tests pass, including the file cut before its first frame. Cost: `currentFrame()` is nil until such a video's first frame. Not checked on a display: whether a restarted loop can report ready from the previous picture. Add a test clip with an offset.

## Should fix

### V2. A movie inside the library can play media from a file outside it
`VideoPlayer.swift:333` (same at `:128` for thumbnails, reasoned), verified.

```swift
let asset = AVURLAsset(url: url)
```

A QuickTime file may hold only an index that points at another file. Apple's default blocks only references to *remote* media (`AVAsset.h`: `DefaultPolicy = ForbidLocalReferenceToRemote`); local ones are followed. The library path check sees only the outer file.

**Proof:** a 1,388-byte `lib/ref.mov` pointing at `outside/secret.mov`. The factory accepted it, the player sent `started`, and `currentFrame()` was the outside file's picture. With the outside file deleted: `failed`, "slide not ready in time".

**Scenarios:**
1. Ordinary: a speaker exports a "reference movie". It plays while the USB stick is in, and fails on stage once the stick is out.
2. Hostile: a file shows a movie from the operator's disk to the audience. The attacker must know its path and it must be media, so this is unlikely. Nothing is sent anywhere.

**Smallest fix:** pass `AVURLAssetReferenceRestrictionsKey` with `.forbidAll`. Tried in the copy: outside media is no longer shown and existing tests pass. But `isPlayable` stays true, so it fails only after 5 s. For an immediate "cannot be read", also refuse a track whose `.isSelfContained` is false (the probe read false for this file).

## Minor

### V3. A crafted track transform makes one still cost 1 GB and about 1 s on the main thread
`VideoPlayer.swift:357-361`, verified.

```swift
let limits: ClosedRange<CGFloat> = 1...16384 // sizes come from the file; NaN is outside too
... let context = CGContext(data: nil, width: Int(shown.width.rounded()), height: Int(shown.height.rounded()),
```

A 64 x 64 clip whose header scales it 250 times gave a 16000 x 16000 still. Each `currentFrame()` call took 0.98 s on the main thread (three calls). 16000 x 16000 x 4 bytes is about 1 GB (calculated). Hostile or damaged files only. Nothing in the app calls `currentFrame()` yet; M2's curtain and freeze will. **Fix:** cap the still at 4096 per side, as `PixelSize` does, scaling down.

### V4. Many videos on one safe-mode slide block the main thread
`VideoOverlays.swift:57`, verified.

```swift
for overlay in slides[page] ?? [] {
```

n is the number of overlays the manifest lists for a slide; there is no limit. Each gets its own player, all started together.

| Looping videos on the slide | Longest main-thread stall | All visible after |
|---|---|---|
| 1 | 3 ms | 21 ms |
| 3 | 25 to 39 ms | 64 to 84 ms |
| 10 | 93 to 109 ms | 0.22 s |
| 20 | 0.21 s | 0.70 to 0.75 s |
| 50 | 1.7 s | 5.3 s |
| 200 | 4.6 s | none within 6.5 s |

Debug build, 64 x 64 clips. During a stall clicker presses wait. The app's own ingest (M7) will write the manifest, so this needs a slide with ten or more videos. **Fix:** play at most a handful (for example 4), log the rest.

## Checked and sound

**Video**
- Event order: 300 random runs of start, late preload, `next`, `previous`, `goTo` and stop on a 0.2 s clip, a third looping. No event out of order, none after `stop`, no `ended` from a loop. 63 runs ended, 230 restarted. Verified.
- Release: in the same 300 runs every player and its `AVQueuePlayer` was freed. Observers hold the player weakly and are dropped on end, failure, stop and loop rebuild.
- Callbacks reach state on the main queue only. No force unwrap, `try!` or unchecked cast in the reviewed files.
- Very short loops (0.5 s down to 1.7 ms) start without trouble; a clip with zero duration is refused before the looper, which would raise.
- Mute sits on the one `AVQueuePlayer`, so it covers loop copies and rebuilt loops; overlays take the current state when created.
- Overlays are stopped on leaving a slide, `stop` and release (code read, existing tests pass).
- The overlay picture really appears, although the same player also feeds a hidden second layer: an off-screen Core Animation render showed it in 12 of 12 samples.

**Paths** (about 28 names, three spellings of the root, factory and manifest)
- Nothing outside was opened: `..`, absolute, percent-encoded, full-width dots, combining characters after `/`, NUL bytes, `~`, `file://`, other letter case, trailing slash, link chains, links at any level, empty, 40,000-character paths (at most 4 ms).
- The refusal log line is a fixed string and names no path.
- A playlist (`#EXTM3U`) named `.m3u8`, `.mov` or `.mp4` is refused, and a local web server saw no request.
- Overlay rectangles beyond plus or minus 10 are refused.

**Theoretical, no change asked**
- *Swapped link:* the path is checked when the player is made and the file opened later (for a preloaded deck, possibly much later). Using the gap needs write access to the library, which already allows more.
- *Hard links* are followed and cannot be told from ordinary files. Creating one also needs write access on the same disk.
- *Manifest size:* it is read whole with no limit, off the main thread. Only the app writes it.
- *Type by extension:* the item's kind picks the framework, which then reads the contents. A decoder crash stays the known risk 1 of the spec.

## Tests

`swift test` on the unchanged package: 100 tests in 8 suites passed (9.2 s). Gap that matters: no clip with a late first frame (V1). No other test found that cannot fail.

## Not checked

A real display, sound, macOS 14 and 15, long, 4K, HEVC or HDR files, a release build, a network volume. The paged player and the PDF and image sources belong to the other reviewer.
