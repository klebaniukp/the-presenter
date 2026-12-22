# U6 report: video and gapless loop

Status: done, not committed. 2026-12-22.

## What changed (all new, under `Packages/PresenterPlayers`)

- `Sources/PresenterPlayers/VideoPlayer.swift`: `VideoPlayer(url:)`, a `StagePlayer`; and the private `Clip` (file checks, upright still).
- `Sources/PresenterPlayers/VideoView.swift`: layer-hosting view, video aspect-fit on black.
- `Tests/PresenterPlayersTests/TestMovie.swift`: clips written with `AVAssetWriter`, damaged copies, a silent WAV.
- `Tests/PresenterPlayersTests/VideoPlayerTests.swift`: 14 test functions.

No other source or test file changed.

## Checks run

| Check | Result |
|---|---|
| `swift build --package-path Packages/PresenterPlayers` | `Build complete!`, no warnings; the test build has none either |
| `swift test --package-path Packages/PresenterPlayers`, five in a row | exit 0 each, `44 tests in 2 suites passed` (30 before); video suite 9.184, 9.150, 9.090, 9.093, 9.129 s |
| The same, 12 more times with ten CPU-bound processes running | exit 0 each, 8.8 to 9.0 s |
| Loop gap, five runs, three loop points each | 34 35 35 / 45 38 33 / 35 36 34 / 35 35 40 / 35 38 37 ms. Largest step inside the clip 39 to 41 ms; one frame is 33 ms. Polled about every millisecond, so a few ms of each figure are the measurement |
| `grep -rn "try!\|fatalError\|as!" Packages/PresenterPlayers/Sources` | empty |
| Temporary folders, leftover processes | none |

An earlier version of `aRestartThatTakesTooLongFails` failed once in four runs under load, because the test itself was a race. It was rewritten; the 17 runs above are with the rewritten test.

Mutations of `VideoPlayer.swift`, each restored (SHA-256 `3fc65bf1...` before and after). They ran just before that test was rewritten and `aPlayerIsReleasedAfterUse` was added; the tests that caught them have not changed since.

| Mutation | Failing test |
|---|---|
| (i) `ended` sent for a looping video | `theLoopPassesItsLoopPointsWithoutEnding` |
| (ii) `ended` sent twice | `startsOnceWithARealFirstFrameAndEndsOnceOnTheLast`, `nextLeavesTheVideo`, two more |
| (iii) `started` before a frame exists | `startsOnceWithARealFirstFrameAndEndsOnceOnTheLast`, the loop test |
| (iv) audio-only file reported as started | `aBadFileFailsOnce` (audioOnly) |
| (v) `stop` during loading, event later | `stopIsSilentInEveryState`, `aLatePreloadIsHarmless` |

## API facts

| Fact | Source |
|---|---|
| The output's buffer is **not** rotated. `currentFrame()` turns it by the track's transform; a 64 x 32 clip with a quarter turn comes out 32 x 64 and upright | verified, test. Settles the spec's open point |
| `AVPlayerItemVideoOutput(pixelBufferAttributes: nil)` hands out buffers that `VTCreateCGImageFromCVPixelBuffer` converts, so nothing is converted until a still is wanted. Not every pixel format is supported | verified for H.264; the limit is from `VTUtilities.h` |
| The first still in the process took 46 and 78 ms on the main thread (two probes), later ones under 0.1 ms. Turning a 4K picture takes about 25 ms (debug build) | verified, probe |
| The same frame can be copied again while paused and after the end | verified, probe |
| `isReadyForDisplay` becomes true for a layer of zero size with no window | verified, tests (the view is never sized) |
| Looper items must not be moved in time by the client, and outputs are not copied to replicas | `AVPlayerLooper.h` |
| The looper reuses its replicas (75 for a 0.13 s clip, 13 queued for 0.8 s); 163 loops, all four frames seen in each, outputs always present | verified, probe |
| Item notifications may arrive on another thread. Everything is received on the main queue through Combine | `AVPlayerItem.h` |
| A file with its index at the front and its data cut off passes `isPlayable`. If the first frame is there: `started`, then `failedToPlayToEnd`. If not: the paused item says ready and never gives a frame or an error | verified, probe and test |

## Differences from the spec and choices it leaves open

1. **A truncated file is not always refused before `started`.** With the index at the end (the usual case) it is: "file cannot be read". With the index at the front the first frame is real, so `started` is sent and `failed` follows a moment later. A file cut before its first frame fails after 5 s with "slide not ready in time".
2. **5 s limit for the first frame**, from the moment the file is open, for start and preload. The spec leaves start to the core's timeout (10 s by default), but the last case above would leave a preload waiting for ever. Opening the file itself has no limit of its own, as in `PagedPlayer`.
3. Reasons chosen: audio only, no enabled video track, or zero or unknown duration: `.empty`. Tracks found but not playable: `.unsupported`. Not a media file, empty or damaged index: `.unreadable`. Failure during playback: `.unreadable`.
4. `next` on a queue video sends `ended` and pauses where it is. On a loop, `next`, `previous` and `goTo` start again from the beginning and send `positionChanged`.
5. While going back to the beginning, further presses are answered together by one `positionChanged`, and `next` is ignored. An end that was already on its way is dropped.
6. Restarting a **loop** sets the looper up again because of the header's rule, so the picture may flicker there; not seen on a display.
7. A video preloaded to play once and then started with `loops` is set up a second time; the file is not opened again.
8. `setOutputPixelSize` does nothing: the layer scales. The composition fallback for the loop was not needed and is not built.
9. The rotation clip is 64 x 32, not 64 x 64, so that a swapped width and height is noticed.

## Not verified

- Anything on a display or by ear: picture, tearing, sound at the loop point. The mute test checks the player's mute state on a clip without sound.
- The 5 s limit for going back in a **queue** video. It is covered for the first frame and for a loop, not for a seek that hangs.
- The zero or unknown duration, disabled track and `.unsupported` paths have no test.
- Long, 4K, HEVC, ProRes, HDR and variable-rate files; stills from HDR formats; other transforms than one quarter turn clockwise.
- macOS 14 and 15.
- Whether the Mac's display sleeps during playback: `AVPlayer` does not prevent it by default on macOS (`AVPlayer.h`), and this unit does not change that. M2 should, for all formats.
