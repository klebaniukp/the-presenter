# M7 U7: PPTX inspector (2026-12-22)

Branch `feat/m7-7-pptx`. Nothing committed.

## Changed (all under `Packages/PresenterLibrary`)
- `Sources/PresenterLibrary/XMLScan.swift` (new): bounded XML reading (`XMLScan`, `XMLArchive`, `XMLTag`, `XMLScanError`).
- `Sources/PresenterLibrary/PPTXInspector.swift` (new): `PPTXInspector`, `PPTXFacts`, `PPTXMedia`, `PPTXLinkKind`, `PPTXError`.
- `Sources/PresenterLibrary/LibraryLimits.swift`: seven new constants (below).
- `Tests/PresenterLibraryTests/TestPPTX.swift`, `PPTXInspectorTests.swift` (new): 27 tests.

## API as built
```swift
public enum PPTXInspector {
    public static func outline(of url: URL) async throws -> PPTXOutline   // gives up after 60 s
    static func facts(in reader: ZipReader, limits: LibraryLimits = LibraryLimits(),
                      tick: @escaping () throws -> Void = {}) throws -> PPTXFacts   // blocks
}
struct PPTXFacts {
    var outline: PPTXOutline          // show order, at most `limits.slides`
    var listedSlides: Int             // above outline.slides.count if the deck has more
    var slideSize: CGSize?            // EMU (PPTXOutline has no field for it)
    var fonts: Set<String>            // theme major/minor latin, ea, cs; latin, ea, cs, sym, buFont of slides, used layouts and masters; theme overrides
    var embeddedFonts: Set<String>
    var externalLinks: [PPTXLinkKind: Set<Int>]   // video, audio, media, image, hyperlink, other; empty set: no slide
    var media: [PPTXMedia]            // embedded video and audio: part name and slides
    var brokenVideoSlides: Set<Int>   // a video neither in the file nor linked
    var hasMacros: Bool
}
```
Errors: `PPTXError` (`notPresentation`, `missingPart`, `wrongPart`, `repeatedSlide`, `unsafeTarget`, `tooManyRelationships`), `XMLScanError` (`documentType`, `encoding`, `malformed`, `tooDeep`, `tooManyElements`, `tooManyAttributes`, `tooManyNamespaces`, `attributeTooLarge`, `partTooLarge`, `totalTooLarge`), `ZipError`, or what `tick` throws. No error holds text from the deck, and the two files log nothing.

**Confinement:** `XMLReading` (the delegate) and `Deck` are private, non-`Sendable` classes. The delegate is created, used and dropped inside one synchronous `XMLScan.read` call; `XMLParser` calls it on that thread only, before `parse()` returns. The two closures are made escaping only for that call (`withoutActuallyEscaping`).

## What shaped the design (probes with `XMLParser`, macOS 26.7, verified)
| Finding | Consequence |
|---|---|
| A DOCTYPE without declarations parses, with no callback | Refusing in the declaration callback is not enough |
| `encoding="UTF-7"` is followed: `+ADw-` is read as `<` | A byte check can be bypassed unless the encoding is fixed |
| 3,000 nested elements parse | No depth limit from the parser |
| One tag with 40,000 attributes: 0.46 s; with 80,000: 2.1 s | Square growth, all before the first callback: a 32 MB part could hang |
| 100,000 elements under 10,000 namespace declarations: 0.7 s | Declarations in scope must be limited |

So one linear pass over the bytes runs before `XMLParser`: it refuses any `<!` other than comment and CDATA, and enforces depth, element count, attributes per tag, namespace declarations in scope and attribute size. Only UTF-8 and UTF-16 are accepted; UTF-16 is converted, the XML declaration is removed, and NUL bytes and a second declaration are refused. The entity-declaration callbacks stay as a second guard.

## Checks
On the final files:
- `swift build --package-path Packages/PresenterLibrary`: `Build complete!`. With `--build-tests` from an empty scratch path: exit 0, 0 `warning:` lines.
- `swift test --package-path Packages/PresenterLibrary`, three times in a row (53 tests before):
  - `run 1: exit 0  Test run with 80 tests in 2 suites passed after 3.375 seconds.`
  - `run 2: exit 0  Test run with 80 tests in 2 suites passed after 3.334 seconds.`
  - `run 3: exit 0  Test run with 80 tests in 2 suites passed after 3.388 seconds.`
- **An earlier set of three had one failure** (the third run): `runBlockingGivesUpOnStalledWork`, `BlockingTests.swift:96`. See "Found outside this unit".
- Mutation test seeds 20261222 (default), 1, 2, 3, 42, 7777, 987654321, 18446744073709551615: all pass, about 1.2 s for 500. Another seed: `PRESENTER_PPTX_SEED=<n>`.
- `grep -rn "try!\|fatalError\|as!" Packages/PresenterLibrary/Sources`: empty. No force unwraps and no logging in the two new source files.
- `presenter-library-*` folders in `$TMPDIR`: 1 before and 1 after. That one is older than this work (10:49, a record test's layout), so it is not from these tests and was left.
- `git status --short`: `M` `LibraryLimits.swift`; `??` `PPTXInspector.swift`, `XMLScan.swift`, `PPTXInspectorTests.swift`, `TestPPTX.swift`, and this report.

### Mutations (each restored byte-identical, `filecmp` and `shasum -c`)
| Mutation | Result |
|---|---|
| (i) slide order by file name | 1 issue: `slidesComeInTheOrderOfThePresentation` |
| (ii-a) the byte check no longer refuses `<!` | 23 issues: `documentTypesAndEntitiesAreRefused`, `unicodePartsAreRead` (the callbacks still catch declarations) |
| (ii-b) the callbacks' abort removed too | 27 issues, same tests |
| (iii) `..` above the root resolved | 18 issues: `targetsAreResolvedAsOpenPackagingSays`, `targetsThatLeaveTheArchiveAreRefused` |
| (iv) `AlternateContent` counted twice | 2 issues: `alternateContentCountsOnce` |
| (v) group offsets ignored | 2 issues: `groupsPlaceTheirVideos` |
| (vi) total XML budget not passed on | 2 issues: `partsAndAllPartsTogetherAreLimited` |

In (ii) the tests fail by assertion. The Mac is protected by the fixtures: fully expanded, the largest bomb is about 300 KB.

After the mutation runs I only wrapped long lines in both source files and changed two time bounds in the tests (one removed as redundant, the mutation test's raised from 30 s to 60 s for loaded machines).

### Extra read-only check (nothing launched, nothing copied into the repository)
The PowerPoint bundle holds no `.pptx` or `.potx`, only 58 `.thmx` themes (and two old binary `.ppt` files, not tried). Through a throwaway package in a temporary folder, since removed:
- As they are: 58 refused with `notPresentation` (correct: a theme's main part is not a presentation). All 11,232 XML and relationships parts passed the byte check and `XMLParser`.
- In temporary copies pointed at their `theme/presentation.xml`, with one synthetic slide per layout: **58 read, 0 failed**, 1,143 slides, 35 different font names, all plausible.

### Time and memory (release build, this Mac, generated decks)
| Deck | Time | Peak memory |
|---|---|---|
| 200 slides, 2 MB of XML | 0.12 s | 15 MB |
| 2,000 slides, 25 MB | 1.2 s | 16 MB |
| 16 slides, 470 MB of tiny elements (near the budget) | 35 to 37 s | about 390 to 500 MB |
| 16 slides, 495 MB of tags with 1,000 attributes | 27 s | about 455 MB (before the pool change below) |

All within the 60 s. An autorelease pool per part keeps Foundation's objects from piling up over a deck.

## Differences from the spec (stricter, or where it was silent)
1. The byte check above; a DOCTYPE is refused even without any declaration.
2. New limits, numbers reasoned: 1,000 attributes per tag, 1,000 namespace declarations in scope, 1 MB per attribute value, 100,000 relationships per deck, 100 videos per slide, 1,000 font names (run and embedded each), 200 bytes per font name (longer ones and those past 1,000 are dropped silently).
3. A target that leaves the archive refuses the whole deck, also in a relationships part that no slide leads to. Targets with a URI scheme, a backslash, `//` or an encoded `/` count as leaving. Hyperlink targets are never resolved.
4. "A target must name an entry of the archive": one that names none is an error only if the part is needed (slide, layout, master, theme). Refusing all of them would risk refusing real decks with dead targets (PowerPoint is said to write `Target="NULL"`: recall, not verified).
5. One slide part listed twice is refused (`repeatedSlide`).
6. A picture with `p14:media` and `a:audioFile` is a sound, not a video. `a:quickTimeFile` counts as a video.
7. In `mc:AlternateContent` only the first `Choice` is read, so two choices cannot count twice.
8. The rectangle is also nil when its width or height is zero or a fraction is above 10 (the safe-mode player's rule). Flipped groups are mirrored; rotation is only flagged.
9. Theme override parts of slides, layouts and masters add their fonts. `defaultTextStyle` in `presentation.xml` is not read, as the spec does not name it.
10. Macros are also found by an `Override` content type (`macroEnabled`, `vbaProject`, `activeX`), by a `vbaProject` relationship and by an `activeX` folder.
11. A missing embedded sound or image is not reported; only videos (`brokenVideoSlides`).

## Not verified
- Decks saved by real speakers: PowerPoint for Windows or Mac, Keynote export, Google Slides, LibreOffice. All deck tests use generated files.
- Video positions against a real export, including rotated and cropped videos and videos in placeholders (rect nil there).
- The 60 s give-up of `outline(of:)` on a hung disk (it rests on `withDeadline`, tested in U2). macOS 14 and 15. Time next to a running show.
- From memory: that the package standard allows only UTF-8 and UTF-16 (searched 2026-12-22, the rule's text was not found).

## Notes for U9
- Call `facts(in:)` with your own `ZipReader` and reuse it to extract videos (`reader.entry(named: part)`). Your `tick` carries cancel, `probe.progressed()` and the 60 s deadline.
- Look for the OLE header before opening: the reader calls such a file `damaged`.
- Suggested mapping: `notPresentation`, `missingPart` to `file.damaged`; every other `PPTXError` and all `XMLScanError` to `pptx.suspicious`; `ZipError` as in U4's notes.
- `externalLinks`: `video`, `audio`, `media` red and `image` amber (`pptx.media-linked`); `other` is `pptx.links`; ignore `hyperlink`.
- A part used on several slides should be checked once. `.wmv`, `.asf`, `.wma` are in `media`. The outline lists up to 100 videos per slide, enough for the "over 8" rule.
- Font names are raw text from a stranger: clean them before showing. Fonts of hidden slides are included.
- False-alarm risk: Microsoft's own layouts name `MS Shell Dlg 2` and `System Font Regular`, which are not real families (reasoned that CoreText will not find them).

## Found outside this unit
Not changed here, as the files are not mine. Worth a GitHub issue each.
1. **Race in `Blocking.swift` (U2), already noted by U4.** `watch` wakes the caller and only then counts the abandoned work, so `BlockingTests.swift:96` sometimes reads 0. Seen in 2 of 40 full runs with my tests, and in one of the three runs mentioned above. In 40 runs without my tests it did not show, but U4 saw it without them; 40 runs are too few to say whether the added parallel load makes it more frequent. It matters for U6, which counts abandoned threads. The fix is to count before settling.
2. **Time bound in `ZipReaderTests.swift:508` (U4)** (`time < 10 s`) failed once in 40 runs without my tests, while another process on this Mac was encoding video.
3. **`ZipReader.read` and memory (U4):** the process footprint grows by about one part's size per call. `leaks` reports 0, and a plain loop of `Data.append` does the same, so it is the allocator holding freed large blocks; in a 96-round experiment it levelled off at about 1.9 GB. In one deck the 512 MB XML budget bounds it. No change needed unless memory during a show becomes a concern.

A check against a source: the EMU range matches `ST_Coordinate` in a third-party copy of the schema (schemas.liquid-technologies.com, fetched 2026-12-22), not in the standard itself.
