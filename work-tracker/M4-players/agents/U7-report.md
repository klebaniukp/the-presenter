# U7 report: safe mode with video overlays

Status: done, not committed. 2026-12-22.

## What changed (all new, under `Packages/PresenterPlayers`)

- `Sources/PresenterPlayers/SafeModeManifest.swift`: the manifest type, reading it, and the rule that keeps file names inside the folder.
- `Sources/PresenterPlayers/SafeModePageSource.swift`: `PagedPlayer.safeMode(url:outputSize:options:)` and the page source.
- `Sources/PresenterPlayers/VideoOverlays.swift`: the resolved overlay and the `PageDecoration`.
- `Tests/PresenterPlayersTests/SafeModeTests.swift`: 17 test functions, its own helpers; uses `TestImages` and `TestMovie`.

No other source or test file changed. The overlay hook in `PagedPlayer` and `PageSource` was enough.

## Manifest format as built (PROVISIONAL until S6 and M7)

`manifest.json` in the safe-mode folder:

```json
{"version": 1, "slides": [{"image": "001.png", "notes": "text", "overlays": [
  {"video": "media/clip.mp4", "x": 0.1, "y": 0.2, "width": 0.5, "height": 0.4, "loops": false}]}]}
```

- Required: `version`, `slides`, `image`, and for an overlay `video`, `x`, `y`, `width`, `height`. Optional: `notes`, `overlays`, `loops` (default false). Unknown keys are ignored.
- The order of `slides` is the deck's order. Rectangles are fractions of the slide image, origin top left.
- File names are paths inside the folder. Refused: absolute, any `..` component, a symbolic link that resolves outside, anything that is not a regular file.
- There is no mute flag: the spec lists only `loops`, and sound follows the player's `isMuted`.
- Folder order with no overlays and no notes: no manifest, damaged (including one bad entry or a missing field), `version` other than 1, or an empty `slides`.

## Choices the spec leaves open

1. A listed image that is missing, refused or damaged is a black slide; numbering stays. If none of the listed images can be read the deck fails ("file cannot be read"), even if the folder holds other images.
2. "Readable" is decided in `open` by rendering slides at 1 x 1 pixel until one works.
3. `safeMode` always sets `toleratesBadStartSlide`, whatever the caller passes.
4. Overlays are run by `VideoPlayer` (its file checks, looper and deadline); the picture goes into a separate `AVPlayerLayer` on `VideoPlayer.player`. That property is commented "For tests" in `VideoPlayer.swift`, which I did not change: whoever next edits the file should correct the comment.
5. A video that cannot be played is removed; the slide stays; the deck sends nothing. A missing one is dropped when the deck opens.
6. A rectangle with no size, or with a number beyond plus or minus 10, is skipped. One that only partly leaves the slide is drawn as given.
7. A slide whose image cannot be read still plays its videos; the rectangle is then taken from the whole view (tested).
8. `stop` pauses the videos and their last pictures stay, like the slide. Leaving the slide removes them. Release removes them on the next main-actor turn.
9. A video that does not loop holds its last frame. Going to the slide already shown does not restart it.
10. No limit on the number of videos per slide.

## Differences from the spec

- `currentFrame()` does not include the videos (C5 says to compose them only if the curtain needs it; the spec does not ask). A curtain or freeze still of a safe-mode slide shows the slide image only. M2 should decide whether that is acceptable.
- Otherwise none found.

## Checks run

| Check | Result |
|---|---|
| Baseline before the change, `swift test --package-path Packages/PresenterPlayers` | `Test run with 73 tests in 4 suites passed after 9.191 seconds` |
| `swift build --package-path Packages/PresenterPlayers` | `Build complete!`, no warnings |
| Clean build with tests into a separate folder | exit 0, no `warning:` lines |
| `swift test --package-path Packages/PresenterPlayers`, three in a row, final files | exit 0 each: `90 tests in 5 suites passed` after 9.013, 9.088, 8.981 s; the safe-mode suite 2.87 to 2.89 s |
| Safe-mode suite six times with ten CPU-bound processes running | exit 0 each, 3.28 to 3.34 s; the processes were stopped by id |
| `grep -rn "try!\|fatalError\|as!" Packages/PresenterPlayers/Sources` | empty |
| Temporary test folders, leftover processes | none |

Mutations, run against the final tests; all three sources are byte-identical afterwards (SHA-256 `08142e7f`, `37eb75bc`, `6f9437bf`):

| Mutation | Failing test |
|---|---|
| (i) top left not converted | `theVideoRectangleFollowsThePicture`, and the missing-image test |
| (ii) videos of the left slide not removed | `aVideoStopsWhenItsSlideIsLeftAndStartsAgainOnTheWayBack` and three more |
| (ii-b) removed video not stopped | `aVideoStopsWhenItsSlideIsLeftAndStartsAgainOnTheWayBack` |
| (iii) every image must be readable | `aMissingOrDamagedSlideImageIsBlackAndTheDeckGoesOn` and two more |
| (iii-b) bad start slide not tolerated | `aMissingOrDamagedSlideImageIsBlackAndTheDeckGoesOn` |
| (iv) `..` check removed | `aNameThatLeadsOutOfTheFolderIsIgnored` |
| (iv-b) `..` and containment checks removed | `aNameThatLeadsOutOfTheFolderIsIgnored` |
| (v) newer version read | `aManifestThatCannotBeUsedLeavesTheFolderOrder` |
| no `deinit` clean-up | `releasingThePlayerStopsItsVideos` |
| new video ignores mute | `videosAreMutedWithThePlayer` |

A temporary probe (deleted) measured `next()` onto a slide with a video: 0.8 to 5.5 ms on the main thread, debug build, 64 x 64 clip.

## Not verified

- Anything on a display: that the video is composited over the slide as intended. The tests check that the layer is ready for display, the decoded frame, and the layer's frame; a bitmap render draws no video.
- Sound, including several videos on one slide.
- How long after the slide appears the video's first picture follows.
- Real PowerPoint or Keynote exports (S6); 4K, HEVC or long overlay videos; many videos on one slide.
- A deck `ended` or `failed` does not itself stop the videos; the coordinator's `stop` does (reasoned from the code, not run end to end with the coordinator).
- macOS 14 and 15.

## Notes for U8 (factory)

- `PagedPlayer.safeMode(url: safeModeFolder, outputSize: size)`. It touches no file until `preload` or `start`; a missing folder then fails with "file missing".
- The player trusts the folder URL it is given. The check that the folder stays inside the library is the factory's; this unit checks only names inside the manifest.
- `mediaTime` is nil for safe mode: the operator gets no time for an overlay video.
- Next on the last slide ends the deck even while its video is still playing.
- In a test, the videos are the `AVPlayerLayer` sublayers of `player.view.layer`.
