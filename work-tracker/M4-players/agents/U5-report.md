# U5 report: images and folders

Status: done, not committed. 2026-12-22.

## What changed (all under `Packages/PresenterPlayers`)

- `Sources/PresenterPlayers/ImagePageSource.swift`: `actor ImagePageSource` on its own serial queue, and `PagedPlayer.images(url:outputSize:options:)`.
- `Tests/PresenterPlayersTests/ImagePageSourceTests.swift`: 13 tests; all images are generated into temporary folders that each test removes.

No other file was changed.

## Checks run

| Check | Result |
|---|---|
| `swift build --package-path Packages/PresenterPlayers` | `Build complete!`, no warnings |
| Build with `--build-tests` into a separate folder | `Build complete!`, no compiler warnings |
| `swift test --package-path Packages/PresenterPlayers`, three times | exit 0 each: `Test run with 43 tests in 2 suites passed after 0.162 / 0.160 / 0.162 seconds` (30 before) |
| `grep -rn "try!\|fatalError\|as!" Packages/PresenterPlayers/Sources` | empty |
| Temporary `presenter-images-*` folders after the three runs | 0 |

Mutations of `ImagePageSource.swift`, each restored; SHA-256 is the same before and after (`95e9b9a9...`):

| Mutation | Failing tests |
|---|---|
| (i) plain string order | `numbersInNamesAreOrderedAsNumbers`, `aFolderPlaysThroughThePagedPlayer` |
| (ii) hidden files included | `hiddenFilesOtherFilesAndSubfoldersAreSkipped`, `aFolderWithNothingUsableIsEmpty` |
| (iii) EXIF orientation ignored | `exifOrientationIsHonoured` |
| (iv) a bad image fails the deck | `aBadImageFailsOnlyItsOwnSlide`, `aFolderPlaysThroughThePagedPlayer` |

The first run of mutation (iii) crashed the test process (the test sampled pixels outside the wrongly sized image) and so left 8 temporary folders, which I removed. The test now uses `#require` on the size and fails cleanly; (iii) was run again.

## Differences from the spec and choices it leaves open

1. **A truncated image is not treated as unreadable.** A probe on this Mac cut a PNG and a JPEG (random pixels, 1000 x 800) to half their bytes: ImageIO returned an image for both and reported the status as complete. Such a slide is expected to show a partial picture, not black (reasoned from the probe; what the picture looks like was not checked). Catching it would need per-format end-of-file checks; preflight (M7) is the likely place.
2. **Symbolic links inside a folder are skipped**, so no entry can lead out of the folder. A symbolic link given as the path itself (file or folder) is followed; the library path check is U8's.
3. **"Types ImageIO can read" is decided by the file name extension**: the type must be an image type that ImageIO lists. A PDF in the folder is skipped. An image without an extension is skipped in a folder but plays when given as a single file. A junk file named `.png` is a black slide.
4. `ImagePageSource.init` has one more parameter, `maxSourcePixels` (default 200,000,000), so that the limit can be tested with a small image.
5. A single file that is missing, not an image or above the limit: the first two fail as the spec says (`file missing` at open, `file cannot be read` at render, which is the start slide); so does the third.
6. An image file that disappears after the folder was opened reports `file missing` and shows black.
7. Transparent parts of an image stay transparent and show the view's black (the spec gives a white background for PDF only).
8. RGB images keep their colour space at 8 bits per channel; grey, CMYK, indexed and extended-range images are converted to sRGB. HDR is therefore flattened.

## Not verified

- Memory while decoding a huge image. `CGImageSourceCreateThumbnailAtIndex` is asked for the output size; how much ImageIO holds internally (PNG, TIFF, HEIC) was not measured.
- The default 200-megapixel limit was not run against a real image above it.
- That decoding runs off the main thread is by construction (actor with its own `DispatchSerialQueue`), not asserted by a test.
- HEIC, TIFF, GIF, WebP, BMP and SVG files (only PNG and JPEG are generated); CMYK, grey and wide-gamut images; animated images (the first frame would be shown).
- Network volumes and USB sticks, a real display, macOS 14 and 15.
- `scripts/test.sh` was not run.
