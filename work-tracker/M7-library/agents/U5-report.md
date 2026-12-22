# U5: image and video checks

Status: done in the working tree of branch `feat/m7-5-media-checks`. Nothing committed or pushed.

## What changed (under `Packages/PresenterLibrary`)

| File | Content |
|---|---|
| `Sources/PresenterLibrary/ImageCheck.swift` | `checkImage(_:limits:)`, file structure checks for PNG, JPEG, BMP, WebP, HEIC; `PreflightIssue.fileDamaged` and `.image*` |
| `Sources/PresenterLibrary/VideoCheck.swift` | `checkVideo(_:limits:abandoned:)`, `issuesWithin(seconds:abandoned:_:)`, `isHeavyVideo`; `.checkTimeout` and `.video*` |
| `Sources/PresenterLibrary/BoxWalker.swift` | `FileBytes` (bounded `pread` reader), `boxStructure(of:maxBoxes:isCancelled:)` |
| `Sources/PresenterLibrary/LibraryLimits.swift` | Constants only: `structureParts`, `imageHugePixels`, `videoSize`, `softwareVideoSize`, `videoFrameRate` (60.5), `soundLeadSeconds` |
| `Tests/PresenterLibraryTests/` | `ImageCheckTests`, `VideoCheckTests`, `BoxWalkerTests`, `TestMovie` (trimmed copy), `TestPictures` |

## Catalogue rows

| Row | Detected | Tested by |
|---|---|---|
| `file.damaged` (images; video with a broken box) | yes: no size or no picture from ImageIO, not a regular file, a part smaller than its header, more than 1,000,000 parts | garbage, empty, folder, gone, FIFO; box of length 3; PNG part limit |
| `check.timeout` (video only) | yes, after `openSeconds` (30 s) | fake work that ignores cancellation, 0.2 s |
| `image.truncated` | yes for PNG, JPEG, HEIC, BMP, WebP. A cut TIFF or GIF gives `file.damaged` | each format cut at many points; JPEG, PNG, BMP, WebP, HEIC with data after the end are not truncated |
| `image.huge` | yes, over 100,000,000 pixels | header-only PNG of 108 MP; lowered limit on a real 200 x 100 image |
| `image.animated` | yes, more than one picture | two-picture GIF and TIFF |
| `video.unplayable` | yes | audio only, noise, empty, missing |
| `video.reference` | yes | reference movie made with `AVMutableMovie` |
| `video.protected` | coded (`hasProtectedContent`), **not tested**: no protected file can be made | catalogue test only |
| `video.truncated` | yes | index last, index first, fragmented, cut in the frames, one byte short and inside box headers; lying box length |
| `video.sound-first` | yes, over 0.1 s | lead 0.5 s and 0.05 s with sound, 0.5 s without |
| `video.heavy` | yes | table of sizes, rates and decoder; a real 120 fps clip |
| `video.hevc` | yes for `hvc1` | HEVC clip. `hev1`: see below |

## Checks run (last run)

- `swift build --package-path Packages/PresenterLibrary`: exit 0, `Build complete!`. A clean build with `--build-tests` in a scratch folder: exit 0, 0 warnings.
- `swift test --package-path Packages/PresenterLibrary`, three times: `Test run with 59 tests in 0 suites passed` in 1.809, 1.861 and 2.147 s (31 tests before). Once more after the last probe: passed, 2.013 s.
- 500 mutated movies: no trap, no `check.timeout`, slowest about 5 ms. 500 mutated PNGs: no trap, all within 30 s together.
- Mutations, each failed the suite, sources restored byte-identical (`shasum` compared):
  1. PNG cut check removed: 8 issues (`aCutImageIsTruncated`, `anImageCutAnywhereIsNeverCalledGood`, `aPNGWithoutEndOr...`).
  2. JPEG with data after its end called truncated: 4 issues (`dataAfterTheEndOfAnImageIsNotACut`).
  3. Reference movie not reported: 1 issue (`aReferenceMovieIsReported`).
  4. Box length taken on trust (bounds and overflow condition disabled): 30 issues, clean failure, no crash, peak memory as in the other runs. It cannot exhaust memory or trap because nothing is allocated from a length in the file, the offset is added with overflow reporting (a wrapped value only moves the walk backwards) and the walk stops at `structureParts` boxes.
  5. `image.truncated` made red: 1 issue (`catalogue`).
- `grep -rn "try!\|fatalError\|as!" Sources`: empty. No home paths or names in the files.
- Temporary files: no new entries in the temporary folder across the three runs (folders of macOS's own `TemporaryDirectory.*` left out of the comparison). Two older `presenter-library-*` folders are there, from other runs (one holds `test.zip`, one `library/items`); not mine, not touched.
- `git status --short`: `M LibraryLimits.swift`, the 8 new source and test files, this report.

## Differences from the spec

1. **`hev1` does not play on this Mac.** A file made with ffmpeg (`libx265 -tag:v hev1`) gets `isPlayable == false` from AVFoundation (macOS 26.7), so it is `video.unplayable` (red), and M4's `VideoPlayer` refuses it too. The catalogue's `video.hevc` row lists `hev1` under "It plays here". The `hev1` code is still matched, but the note is only given for a video that plays. Suggest correcting the catalogue row.
2. **One reason wins.** Reference gives only `video.reference`; protected only `video.protected`; unplayable only `video.unplayable` (no heavy, HEVC or sound-first note beside it). `video.truncated` is added beside whichever it is, so a cut file with its index at the end shows both "incomplete" and "cannot be played".
3. **No row for "unusual depth or colour"** (the brief mentions it). Nothing is reported: 16-bit, CMYK and grey images pass, and the player draws them in 8-bit RGB (tested for no issue).
4. **No duration limit exists** in the spec; only "no duration" gives `video.unplayable`. File size limits are the importer's (U3).
5. **No row for a late first frame without sound**: the player starts at it and nothing is lost, so no issue.
6. **Undecodable image** is `file.damaged`. A picture over 100 MP is not decoded here (cost); the player finds out.
7. **WebP** is also checked (RIFF size; the spec had it as not verified). Verified on a 34-byte WebP only; every cut of it came out `file.damaged`, so its `image.truncated` path has no positive test beyond "not called good".
8. **A cut TIFF that loses only its trailing colour profile gives no issue**: I compared the pixels, they are identical to the whole file (cuts of 1 to 3,000 bytes of a 52 kB file). A GIF without only its last byte likewise gives none.
9. After the `moov` or `meta` box, bytes whose "type" is not printable are taken as a device's own trailer, not as a cut box; zeros there are padding.

## Probes with ffmpeg files (temporary, not part of the tests)

- No issue: H.264 + AAC (mp4, faststart, mov, fragmented), H.264 4:4:4, ProRes, MPEG-TS.
- `video.hevc`: `hvc1`. `video.unplayable`: `hev1`, VP9 in mp4, WMV (`.wmv` and in `.mov`), MPEG-4 in AVI.
- **A cut MPEG-TS gives no issue** (no box structure to walk). Whether a `.ts` really plays in `VideoPlayer` I did not test.
- **Possible false alarm:** appended data after the last box whose bytes 5 to 8 are printable text is reported as `video.truncated`.

## Not verified

- Files from real cameras and phones (trailers, motion photos, unusual boxes), real protected files, real speaker material.
- macOS 14 and 15 (only 26.7 here): HEVC, `hev1` and playability answers may differ.
- `video.heavy` on hardware without a decoder for a codec; only the logic is tested.
- Check time and memory on multi-gigabyte videos and on images near 100 MP. (A 24 MP JPEG, PNG and HEIC took 60 to 170 ms each in a debug build.)

## Notes for U8

- `checkImage` blocks and has no deadline of its own: call it through `runBlocking`.
- For an image folder, turn one file's `file.damaged` into that slide (`page.unreadable`), and set `slides` on the `image.*` issues.
- The player refuses images over 200 MP; here they are only `image.huge`, so `page.unreadable` must come from drawing.
- **`checkVideo` returns `[]` when the task is cancelled.** Call `try Task.checkCancellation()` after it, or a cancelled check looks green.
- The three-abandoned-threads rule (C6) is not applied inside these functions.

## Notes for U9 (videos inside a PPTX)

- `checkVideo(url)` per extracted file; each has its own 30 s deadline, apart from `pptxSeconds`.
- **The extension of the extracted file matters** (probed): the same MP4 named `.bin` or without extension is `video.unplayable`; `.mp4` and `.mov` work, also swapped. Take the extension from the fixed list.
- Do the `pptx.video-format` (WMV, ASF) test first and skip `checkVideo` for those, or the deck gets two red texts for one video.
- The issues carry no slide numbers and their own ids and severities; `pptx.video` ("On slide N: ...", severity as found) is U9's wrapping.
