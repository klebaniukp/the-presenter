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

# Fix round (review)

2026-12-22, on `feat/m4-9-review-video`. V1 to V4 are fixed; not committed. Changed: `VideoPlayer.swift`, `VideoView.swift`, `VideoOverlays.swift`, `VideoPlayerTests.swift`, `TestMovie.swift`, `SafeModeTests.swift`.

## V1: a picture that starts late

**The reviewer's outline was not used, because it breaks the guarantee.** Drawn through Core Animation (`CARenderer`), the layer of such a clip is empty until its first frame is due, although `isReadyForDisplay` is true. `started` would have uncovered nothing for up to 0.5 s.

- **Start at the picture.** The track's first non-empty segment says when the picture begins. Playing once seeks there; a loop uses only the range from there to the end, so no blank moment comes back at the loop point. **Consequence:** sound before the first picture is not heard. For the usual few hundredths of a second that does not matter; a film with seconds of sound over black would lose them.
- **The buffer stays required**, so ready still means a frame of this item.
- **Found on the way: a restarted loop went black** for some 10 ms or more and could report ready while black. Every preparation now gets its own `AVQueuePlayer` and layer; the old picture stays on the view until the new one is there.
- **Found on the way: the layer says ready before it draws.** With sound, the view did not yet draw the first frame in 26 of 40 starts and 40 of 40 loop restarts. The player now needs seven ready answers in a row, 5 ms or more apart: none wrong in 160 starts and 160 restarts, half of them with ten CPU-bound processes running. Cost: about 30 ms behind the curtain; nothing for a preloaded video that plays once.
- Going back in a video that plays once now pauses during the seek, so it answers with the first frame and not a later one.
- **`currentFrame()`** is nil until `started`. After that it is never nil, unless the pixel format cannot be converted: while the player has no buffer it returns the picture the view still holds.
- Thumbnails had the same fault (an error for leads of 0.1 s and more) and now ask for the first frame's time.
- `mediaTime` counts from the clip's beginning, so such a video starts at, say, 0.1 s.

Files made with ffmpeg (transport stream copied to MP4, sound 0.05 s ahead, B-frames with and without edit list, fragmented, cut, sound longer than picture) all start, once and looped, in 0.04 to 0.18 s. That was a one-time probe, before the seven answers were added; the clips in the tests are generated.

## V2: references to other files

All references are forbidden, for playback and thumbnails, and any track that is not self-contained is refused at once with "video is only a link to another file" (`PlayerError.other`, no path). The test writes a reference movie with `AVMutableMovie.writeHeader`, and first checks that AVFoundation's defaults do read it. A fragmented MP4 (`movieFragmentInterval`; the test checks for `moof`) plays once and looped.

## V3: size of a still

A still that has to be drawn is at most 4096 per side, scaled down in proportion. Tested with frames of 64 x 64 whose header scales them 250 times in both or one direction. An upright frame larger than 4096 is still returned as decoded, because nothing is drawn for it.

## V4: many videos on one slide

Longest main-thread stall in ms, debug build, 0.5 s clips of 64 x 64 and 10 s clips of 1080p, looped and once, 3 to 5 runs each:

| Videos | All together (before) | One after the other |
|---|---|---|
| 4 | 18 to 66 | 7 to 79 |
| 8 | 28 to 360 | 4 to 56, once 276 |
| 10 | 44 to 475 | 5 to 83, and 295 and 384 |
| 20 | 128 to 2022 | not measured |

The last column mixes two rounds: 4 and 8 are with the final code, 10 is from before the seven answers were added.

- Each video starts when the one before it plays or has failed, or after 0.25 s if it stays silent.
- **Limit: 8 per slide.** The rest is not played, logged as a count, and readable as `VideoOverlays.leftOut`.
- **An ordinary deck should not reach it** (reasoned, no real decks checked): it takes nine videos on one slide, such as a video wall. The operator sees nothing on screen when it happens; M7's preflight should say it.
- Eight 1080p videos are all visible after 0.65 to 0.81 s, against 0.32 to 0.59 s when started together.

## Checks

| Check | Result |
|---|---|
| `swift build --package-path Packages/PresenterPlayers` | `Build complete!`, no warnings; test build the same |
| `swift test --package-path Packages/PresenterPlayers`, five in a row | exit 0 each, `107 tests in 8 suites passed` (100 before); 20.822, 20.769, 20.880, 20.810, 20.782 s |
| The same with ten CPU-bound processes, five times | exit 0 each, 21.7 to 22.1 s |
| `grep -rn "try!\|fatalError\|as!" Packages/PresenterPlayers/Sources` | empty |
| Temporary folders, leftover processes | none; two folders from probes that were stopped by hand were deleted |

**The video suite is over the spec's 15 s** (20.8 s): the late-picture and drawing tests need real playing time.

Two of the new tests failed at times on the way and were corrected: one compared a clock reading under load, one looked at the view before Core Animation had taken the player's changes over. The runs above are after that.

| Fix reverted | Failing test |
|---|---|
| V1 start offset | `aVideoWhosePictureStartsLateStartsWithIt`, all 8 cases |
| V1 old loop kept on the view | `theViewDrawsTheFirstFrameWhenThePlayerSaysSo` |
| V1 seven answers | the same test, **but only in 2 of 4 runs**: the fault depends on timing |
| V2 self-contained check; V2 restrictions | `aMovieThatOnlyPointsAtAnotherFileIsRefusedAtOnce`, each |
| V3 cap | `aStillIsNeverHuge`, all 3 cases |
| V4 limit; V4 one by one | `aSlideStartsItsVideosOneByOneUpToALimit`, each |
| V4 silent video | `aSilentVideoDoesNotHoldTheOthersBack` |

Sources restored byte-identical after each (SHA-256 compared).

## Not verified

- A real display, and sound by ear. `CARenderer` shows what Core Animation composes, not what a projector gets. The drawing test is skipped on a machine without Metal.
- That seven answers are enough on slower Macs, with 4K or HEVC, or on macOS 14 and 15.
- Files whose picture starts seconds late, and gaps in the middle of a video track.
- Stalls in a release build, and with overlays of mixed sizes or 4K.
- Pausing during the seek and the log line for left-out videos have no test of their own.
