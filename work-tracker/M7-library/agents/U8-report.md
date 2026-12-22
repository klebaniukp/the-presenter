# U8: thumbnails, safe-mode copies and page checks

Status: done in the working tree of branch `feat/m7-8-assets`. Nothing committed or pushed.

## What changed (under `Packages/PresenterLibrary`)

| File | Content |
|---|---|
| `Sources/PresenterLibrary/AssetWriter.swift` | `AssetWriter.process(_ job:) async throws(CancellationError) -> ProcessingOutcome`; `DrawingPlayer` (what is asked of `PagedPlayer` and `VideoPlayer`); writing of `safe/`, manifest and `thumbs/` |
| `Sources/PresenterLibrary/PageCheck.swift` | facts per slide and the `page.*`, `pdf.*`, `image.*` issues; `PageCheck.filePassword`, `.assetsMissing` and the other issue texts |
| `Sources/PresenterLibrary/LibraryLimits.swift` | constants only: `safeSide` 3840, `safeQuality` 0.9, `thumbnailSide` 480, `thumbnailQuality` 0.8, `slowPageSeconds` 2, `widePageRatio` 2.3, `whiteLevel` 250 |
| `Tests/.../AssetWriterTests.swift`, `PageCheckTests.swift` | 31 tests (59 before, 90 now) |

## How a run works

- The main actor makes, mutes, preloads, asks and stops the player. PDF and image pages are drawn on the page
  sources' own queues, the video still by the image generator. Scaling, JPEG encoding and writing run in
  `runBlocking` (utility queue); folder making, renaming and removal run off the main actor. `VideoPlayer.preload`
  does its own preparation and first-frame polling on the main actor.
- One drawing per slide at 3840; the thumbnail is scaled from it. Time of that drawing is what `page.slow` uses.
- `safe/` and `thumbs/` are filled as `safe.partial/` and `thumbs.partial/`, synced, then renamed. Cancellation or a crash leaves no `safe/` or `thumbs/`. Folders 0700, files 0600, each
  file synced.
- **How the outcome tells a complete set:** `safe == .folder` only with every slide and the manifest written
  (`safeSlideCount == slideCount`); otherwise `.none` and no `safe/`. `thumbnailCount` is the number of thumbnails
  from slide 1 on; less than `slideCount` means partial (page limit, disk, hung page).
- `report.isComplete` is false after a timeout or when not all pages were looked at (over 2,000).
- Every player is stopped once on every path, cancellation included.

## Catalogue rows

| Row | Detected | Tested by |
|---|---|---|
| `file.damaged` | PDF: `preload` throws and `slideCount` is nil | noise as `deck.pdf` |
| `file.password` | PDF: `.passwordProtected` | generated PDF with a user password |
| `check.timeout` | open over 30 s, page or notes over 20 s, image check over 20 s, `checkVideo`'s own, a video's `.tooSlow` | hung open (PDF, video) and hung page, injected. The `.tooSlow`, notes and image-check branches: **no test** |
| `assets.missing` | PDF or video that opened and ends without a safe copy: over 2,000 pages, 4 GB per entry, 2 GB free, write error, hung page, no readable page | page limit (lowered), no free space (injected), entry limit (lowered), hung page, all pages unreadable |
| `page.slow` | drawing over 2 s | pure threshold (2 and 2.01 s); injected delay with the threshold lowered to 1 s |
| `page.unreadable` | no picture, or an image file that `checkImage` calls damaged; red if all slides | PDF page with a zero-size MediaBox at the start and in the middle; all pages; damaged image in a folder; all images |
| `pdf.wide` | more than half of the pages at least 2.3 : 1, no notes side (half a pixel of rounding allowed) | generated 460 x 200; pure thresholds |
| `pdf.blank` | every thumbnail all >= 250, all pages looked at | empty pages; one with a full stop is not blank |
| `pdf.comments` | `notes(for:)` non-nil with no notes side | raw PDF with a Text annotation |
| `image.truncated`, `.huge`, `.animated` | `checkImage` per file, gathered into one issue with slide numbers | folder with a cut JPEG, GIF of two, lowered pixel limit |
| `video.*` | `checkVideo` (U5); if it found nothing red and the player refuses, `video.unplayable` | noise file; refusing player injected |

PDF notes: each of the four sides checked, no pixel near the notes half's colour in the 3840 JPEG or the
thumbnail, the text in the manifest. The written folder plays in `PagedPlayer.safeMode` with the same corner
colours.

## Timing (debug build, this Mac)

- 30-page generated PDF (60 ellipses and 20 text lines a page): **1.4, 1.8 and 1.6 s** in three runs, about 50 ms
  a page. `safe/` 32.8 MB (about 1.1 MB a page), `thumbs/` 1.6 MB.
- 100 simple pages: 2.6 to 3.4 s. Longest wait of the main actor 3 to 11 ms (a slow run with 6.3 s: 9.5 ms).

## Checks run

- `swift build --package-path Packages/PresenterLibrary`: `Build complete!`. A clean `--build-tests` in a scratch
  folder: exit 0, 0 `warning:` lines (before the last test-helper edit; the later test builds showed none).
- `swift test --package-path Packages/PresenterLibrary`, last six runs in a row, each exit 0,
  `Test run with 90 tests in 1 suite passed`: 12.074, 12.312, 11.718, 12.172, 11.497, 11.844 s. 59 tests before.
  **Not every earlier run passed:** of the three runs just before these, the third failed on the `Blocking.swift`
  race below, and earlier runs of the serialized suite failed 2 of 8 on the two flaky tests below.
- Mutations, each failed the suite, sources restored byte-identical (sha256 compared):
  1. notes side not passed to the player (notes half in the safe JPEG): `theNotesHalfIs...`;
  2. no `stop()` on the failure path: `aCancelledRunLeavesNoSet`, `aRunCancelledWhileThePlayerIsBusyStopsIt`;
  3. a cancelled run returned as a complete outcome: the same two;
  4. `page.slow` made a note: `aSlideIsSlowOverTwoSeconds`, `aSlowPageIsReported`, `theTextsAreThoseOfTheCatalogue`;
  5. image folder copied into `safe/`: `imagesGetThumbnailsAndNoCopy`, `imageProblemsNameTheirSlides`,
     `aDamagedFileIsRed`, `aFullDiskLeavesNoAssets`.
- `grep -rn "try!\|fatalError\|as!" Packages/PresenterLibrary/Sources`: empty. No home paths or names in the files.
- Temporary files: none left by these tests. Two `presenter-library-*` folders are in the temporary folder: one was
  there before the first run, the other holds `test.zip` (another unit's tests, running at the same time).
- `scripts/test.sh`: not run, as told.

## Differences from the spec and choices

1. **Image check and drawing:** an image file `checkImage` calls damaged counts as unreadable even if it is drawn.
2. **An unreadable slide is written black** (safe copy and thumbnail), so the numbering holds. With no readable
   slide there is no safe copy, so the show falls back to loop or situational instead of an all-black deck.
3. **Over 2,000 pages or a hung page:** thumbnails up to there are kept; no safe copy.
4. **Images are `.content` whenever the folder opens**, also after a timeout; they get no `assets.missing`.
5. **Small pictures are not enlarged** to 480 (thumbnails) or 3840.
6. **The suite is `.serialized`:** with its player tests in parallel the main actor waited 31 to 58 ms in the
   100-page test (3 to 8 ms alone). U10's player tests will run beside it and may bring this back.
7. **Not done here:** the three-abandoned-threads rule (C6, U6); progress throttling (U6).

## Missing in the players' API

Nothing blocks. The players do not say which file a slide of an image folder is, so `AssetWriter.imageFiles`
repeats the filter and order of the private `ImagePageSource.images(in:)`; the two must stay the same.

## Flaky tests that are not of this unit (for the orchestrator)

Both also fail with `--skip AssetWriterTests` (3 of 25 runs: twice the first, once the second). Other agents'
test runs were loading the machine for part of this time.

- `BlockingTests` (`abandoned.count == 1`, `sawCancel`): in `Blocking.swift` the waiter is resumed by
  `answer.settle` **before** `abandoned.abandon()` (and `task.cancel()`) run, so a test can read the old value.
  Seen in `runBlockingGivesUpOnStalledWork`, `withDeadlineReturnsAlthoughTheWorkNeverDoes` and
  `aCheckThatHangsEndsWithATimeout`. Not changed (not
  my file); counting and cancelling before the waiter is resumed would fix it (reasoned).
- `VideoCheckTests` fragmented MP4 (`aGoodVideoGivesNoIssue`, `aCutVideoIsTruncated`): `TestMovie`'s writer fails
  with AVFoundation -11800 / -16341. Cause not looked into.

## Not verified

- Real decks, real photos and videos; how often `pdf.wide` or `page.slow` are false alarms.
- A truly full disk, a stalled disk, a power cut; macOS 14 and 15; a release build.
- Memory on large decks. A video with a real track transform as the still.
- The main actor during a video's processing (measured for PDF only).

## Notes for U10

- `AssetWriter().process(job)` covers `.pdf`, `.images`, `.video`; other kinds return an unchecked empty outcome.
  It does not conform to `EntryProcessing`; `EntryProcessor` calls it.
- `job.content` for images must be a folder (U3 stores it so, also for one image). `job.work` must exist and be new.
- Safe copy on disk is `job.work/safe`, thumbnails `job.work/thumbs/0001.jpg`.
- `FileCopier.freeSpace(at:)` (U3, not on this branch) is the same as `AssetWriter.freeSpace(at:)`: keep one.
- U6's disk-full case can use `PageCheck.assetsMissing`; do not declare a second `assets.missing` or `file.password`.
- A cancelled run throws; partial folders are removed, but a write that was still running may leave a `*.partial`
  folder, so remove the whole work folder.
