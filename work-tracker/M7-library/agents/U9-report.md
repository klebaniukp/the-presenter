# M7 U9: PPTX preflight and the font catalogue (2026-12-22)

Branch `feat/m7-9-pptx-check`. Nothing committed or pushed.

## Decide before M8 relies on the badge

**A deck with PowerPoint's default theme will probably be amber.** `Office Theme.thmx` inside the installed PowerPoint
uses `Aptos Display` for headings (verified, read from the file). I found no font file of that name in the app (its
`DFonts` has `Aptos`, `Aptos Light`, `Aptos Narrow` and others, no `Display`), and the catalogue reports it missing on
this Mac (theme check below), so such a deck would say "These fonts are missing and text may shift: Aptos Display."
How PowerPoint
gets it is not verified; I assume it downloads it into Office's own cache, which the spec says not to read.
I kept the spec's rule. Suggested test: open a default deck in PowerPoint with the network off; if the headings are
right, treat `Aptos Display` as brought by PowerPoint.

## What changed (under `Packages/PresenterLibrary`)

| File | Content |
|---|---|
| `Sources/PresenterLibrary/PPTXCheck.swift` (new) | `PPTXCheck.check(_:)`, the catalogue texts, the error mapping |
| `Sources/PresenterLibrary/FontCatalogue.swift` (new) | `FontCatalogue(folders:).has(name)` |
| `Sources/PresenterLibrary/LibraryLimits.swift` | `xmlTotalBytes` 128 MB, `pptxVideos` 50, `pptxVideoSeconds` 300 |
| `Tests/PresenterLibraryTests/PPTXCheckTests.swift`, `FontCatalogueTests.swift` (new) | 44 more tests (212 before, 256 now) |

No existing test depended on the old 512 MB.

## Catalogue rows

| Row | Detected | Tested by |
|---|---|---|
| `file.damaged` | `notPresentation`, `missingPart`, ZIP `damaged`, `wrongChecksum`, `lessThanDeclared`, `unreadable`, also from a video part | not a ZIP, empty, no content types, no slide part, wrong CRC; damaged video part beside a good one |
| `check.timeout` | `pptxSeconds` in `tick`; a read with no progress for 30 s | `pptxSeconds` 0. The stall path has no test here (only its mapping) |
| `pptx.locked-or-old`, `pptx.old-format` | first 4 bytes `D0CF11E0`, then the extension | five extensions |
| `pptx.suspicious` | every other ZIP, XML and path error | DOCTYPE, target leaving the archive, mapping table |
| `pptx.partly-checked` | XML part, total and element limits; more slides than are read; videos: count, time, size, no room, other extension | each |
| `pptx.empty` | no visible slide, only when all slides were read | no slides, all hidden, unread slides |
| `pptx.font-missing` | not in CoreText's list, the macOS or PowerPoint font folder, or `embeddedFontLst` | family, display name, case, generated font in a folder, no PowerPoint, control characters, more than 10 |
| `pptx.font-embedded` | embedded and not installed | yes |
| placeholders (C11) | never reported, used or embedded | yes |
| `pptx.media-linked` | external video, audio, media (red), image (amber), broken video (red) | each, and combined |
| `pptx.links`, `pptx.macros` | other external relationship (not hyperlink); U7's flag | yes |
| `pptx.video-format` | `.wmv`, `.asf`, `.wma` by extension (nothing extracted); ASF header after extraction, before `checkVideo` | each |
| `pptx.video` | `checkVideo` per extracted part | unplayable, sound-first (amber), reference movie, good movie, two slides checked once, slow |
| `pptx.many-videos`, `pptx.hidden` | over 8 on a slide; `show="0"` | 8 and 9; one and three |

Every case of `ZipError`, `XMLScanError` and `PPTXError` is mapped by a switch without `default` and listed in a test.

Test fonts: a copy of `/System/Library/Fonts/Geneva.ttf`, read only, written to a temporary folder with a new name
table ("Presenter Test Face"), so no Mac has it installed.

## Differences from the spec

1. **The catalogue also reads `/System/Library/Fonts`.** CoreText's list leaves out `Courier` and `Times`, which every
   Mac has; reading the folder adds them (0.4 s, once per run).
2. **CoreText's match-by-name call is not used, on purpose.** It finds `Courier`, but in a probe it did not return for
   `Osaka`, a font macOS offers as a download; I stopped my probe after about a minute. Whether it started a download
   is not verified (no new font asset seen under `/System/Library/AssetsV2`, `Osaka` not listed afterwards). A font
   name in a stranger's deck must not be able to do that.
3. `ZipError.notWritable` and `.entryTooLarge` give `pptx.partly-checked`, not `pptx.suspicious`: both only come from
   extracting a video (full disk, or above 4 GB).
4. `PPTXCheck` has a fifth field, `videoCheck` (default `checkVideo`), so tests can cancel during a video check and see
   the file name.
5. A hung disk is caught by a 30 s stall watchdog (`copyStallSeconds`), since `tick` cannot run inside a blocked read.
   Worst case before the videos: 60 s plus 30 s.
6. A video check cut short by the 300 s for all videos gives `pptx.partly-checked`, not "took too long".
7. `isComplete` is false for every case where the deck or a part was not looked at.
8. Texts: "1 hidden slide is skipped."; the font list ends with a full stop; one `pptx.video` issue per distinct
   finding, "On slides 1, 2: ..."; one `pptx.media-linked` issue with all the slides concerned.
9. The number 8 is written again in `PPTXCheck` (`VideoOverlays.limit` of the players is internal).

## Gaps and risks

- **Font names in other scripts are reported as missing.** Only the names CoreText gives are known, and on this Mac
  they are the English ones: "游ゴシック" and "ＭＳ Ｐゴシック" are not found although PowerPoint brings both fonts.
- Videos beyond 100 on one slide are not checked (U7 does not list them); the deck is amber for `many-videos` only.
- Videos on layouts and masters are judged by extension only (C14).
- A video check cut short by the common limit counts in `AbandonedWork` (the three-strikes rule), as `withDeadline`
  counts every miss.

## Measurements (release build, throwaway package outside the repository, removed; 14 cores, other load on the Mac)

XML decks, about 124.5 million bytes of XML in 5 slides, result green and complete:

| Deck | Time, load 30 to 43 | Time, load about 50 | Peak memory |
|---|---|---|---|
| 4 million tiny elements a slide | 10 to 13 s | 32 s | 104 to 198 MB over all three |
| tags with 1,000 attributes | 8 to 12 s | 33 s | |
| text runs naming a font | 5.5 to 7 s | 49 s | |

- The same reading without `PPTXCheck`, on the calling thread at normal priority (load 43): 10.0, 7.0 and 5.2 s.
- The check works at utility priority, so a busy Mac slows it a lot: 49 s is close to the 60 s deadline. These decks
  are five times U7's 2,000-slide deck, so an honest deck is unlikely to get there. The spec's "about 10 s" holds only
  on a moderately loaded Mac; a quiet Mac was not available.
- 48 MB deck with three embedded 16 MB H.264 1080p videos: 1.8, 3.1 and 3.6 s (load about 50); peak footprint 19 MB
  (46 MB resident).

## Theme fonts inside the installed PowerPoint (read only, nothing launched)

58 theme files, all read; 35 font names in their themes, masters and layouts; placeholders among them:
`MS Shell Dlg 2`, `System Font Regular`. **11 reported missing**, in 25 of the 58 files (number of files in brackets):
Neue Haas Grotesk Text Pro (10), Arial Nova Light (4), Aptos Display (1), Felix Titling (2), JasmineUPC (2),
Oswald SemiBold (2), Raleway (2), Trade Gothic Next Light (2), Univers Condensed (2), Univers Condensed Light (2),
Walbaum Display (2). That they are fonts PowerPoint fetches when needed is my assumption, not verified; if so they are
rightly reported for a Mac that is offline at a venue, and wrongly otherwise.

## Checks run (final code)

- `swift build --build-tests` from an empty scratch path: exit 0, 0 `warning:` lines.
- `swift test --package-path Packages/PresenterLibrary`, the last eight full runs, all exit 0:
  `Test run with 256 tests in 4 suites passed after N seconds` with N = 17.3, 13.9, 13.0, 13.0, 12.6, 13.1, 12.9, 12.7
  (load 16 to 40; each was followed by a run without my tests, also all passing, 212 tests).
- **Earlier runs on the same code did not all pass** (load 23 to 40): 3 of 10 failed in existing timing tests,
  `aHundredPagesNeverHoldTheMainActor` (twice; 55 ms against 50 in the one I printed), `progressKeepsTheStallWatchdogAway` and
  `aCheckStoppedByCloseIsNotCountedAsACrash`. Not my files; F1 and F2 cover the first (issue 51), the other two should
  be added there.
- My two cancel tests first failed in 4 of 5 full runs: the check took 5.5 to 5.9 s to reach the test's gate under
  load, and the shared helpers give up after 5 s. They now wait up to 60 s on their own conditions.
- Mutations (each failed `PPTXCheckTests`, source restored byte-identical by sha256):
  1. extracted video kept when something is found: 4 tests;
  2. file named from the archive's entry: `theExtractedFileHasOurName...`, `aDamagedVideoPart...`;
  3. `pptx.many-videos` made a note: `theTextsAreThoseOfTheCatalogue`;
  4. Windows-media test moved after `checkVideo`: `aWindowsVideoUnderAnotherNameIsOnlyThat`;
  5. placeholders reported: `placeholderNamesAreNeverReported`;
  6. no cancellation check after `checkVideo`: `aCheckCancelledDuringAVideoCheckDoesNotLookGreen`.
- `grep` for `try!`, `fatalError`, `as!` over `Sources`: empty. No force unwraps, logging or main-actor code in the
  two new source files. No home paths.
- Temporary files: none left. One `presenter-library-*` folder from 10:49, before this work, was left alone.
- `scripts/test.sh`: not run, as told.

## Not verified

- Decks from real speakers; anything about how PowerPoint shows them.
- macOS 14 and 15. A really full disk, a hung disk, a video near 4 GB.
- The ASF header bytes match `ffmpeg`'s WMV and WMA output (checked once, outside the tests); no real speaker's file.

## Notes for U10

- `try await PPTXCheck().check(job)` returns `(report, slideCount)`; add `safe: .none`, no thumbnails. `job.work` must
  exist and is left empty. Cancellation throws `CancellationError`.
- The first check of a run also reads the fonts (about 1 s).
- `TestPPTX` names the fonts "Major Latin" and "Minor Latin": an end-to-end deck that should be green needs real ones.
- In tests, give waits on the check a generous limit (utility priority).
