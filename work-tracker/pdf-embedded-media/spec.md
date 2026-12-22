# Spec: video, sound and scripts inside PDF files (issue 62)

Status: proposed (planner, 2026-12-22). Extends the catalogue in `work-tracker/M7-library/spec.md`.

`lib` = `Packages/PresenterLibrary`; sources under `Sources/PresenterLibrary/`, tests under `Tests/PresenterLibraryTests/`.

## Goal and non-goals

Goal: at import, tell the operator on which pages a PDF holds media that will not play.
Non-goals: playing media, following links, any change to the players or `PresenterCore`, extracting or checking the media files.

## Current behaviour

- `AssetWriter.deck` draws each page through `PagedPlayer` and reads notes; `PageCheck.issues` builds the page rows. Nothing looks at annotation types or actions (read).
- `PDFPageSource.render` draws the page with its annotations' appearance, hiding only `Text` and `Popup` (read). It never runs an action.

## Facts (probes on this Mac, macOS 26, Swift 6.4, hand-written PDFs)

| Fact | Label |
|---|---|
| `PDFAnnotation.type` gives `Screen`, `Movie`, `Sound`, `RichMedia`, `3D`, `FileAttachment`, `Link`, `Widget` (no slash) | verified |
| PDFKit hides what an action is: a `Launch` or relative-`URI` link and a web link all come as `PDFActionURL`; JavaScript, `Movie`, `Sound`, `Rendition` actions as a plain `PDFAction`. `documentAttributes` and `outlineRoot` showed nothing of names, JavaScript or open action | verified |
| `CGPDFDocument` dictionaries give `/Subtype`, `/A/S`, `/A/F` (string or file specification), `/A/URI`, page `/AA/O`, catalogue `/OpenAction`, `/Names/JavaScript`, `/Names/EmbeddedFiles` | verified |
| It resolves indirect arrays and `#xx` escapes in names, rebuilds a wrong cross-reference table, and returns false for dangling or `null` entries of `/Annots`. A file cut short gives nil (PDFKit too) | verified |
| Owner-password encryption: opens unlocked. User password: `isUnlocked` false (import already stops with `file.password`) | verified |
| **A `CGPDFDictionaryRef` is invalid once its `CGPDFDocument` is released: the probe crashed.** The scan must hold the document (`withExtendedLifetime`) | verified |
| A `/Next` chain that points to itself resolves to the same dictionary for ever: chains must be counted | verified |
| Cost (`-O`): 500 pages with 10,000 links 0.03 s, 27 MB peak; 2,000 pages with 40,000 links 0.4 s, 87 MB; one array of 1,000,000 entries shared by 2,000 pages, 10,000,000 entries visited, 1.5 s, 63 MB | verified |
| `PDFAnnotation` of type `Screen`, `Movie`, `Sound`, `RichMedia` added to a loaded page survives `write` | verified. Tests use hand-written PDFs instead |
| Object streams and compressed cross-references are read by CoreGraphics | reasoned, not tested |
| What LaTeX (Beamer `\movie`, `\sound`, `media9`, `movie15`, `animate`), Acrobat, Keynote and PowerPoint write | not verified (no LaTeX here, no network). From memory: `\movie` writes `Movie` or `Screen`, `media9` writes `RichMedia`, `\href{run:clip.mp4}` writes `Launch`, `animate` uses form buttons with JavaScript; Keynote and PowerPoint export only a still picture, which nothing can detect |

## Design

New file `lib/PDFActiveContent.swift`, using CoreGraphics only:

```swift
/// What on the pages of a PDF would do something in a PDF reader and does nothing here.
struct PDFActiveContent: Sendable {
    var media: [Int] = []     // 1-based, ascending, each once
    var scripts: [Int] = []
    var isComplete = true     // false: a limit was reached
    /// Blocking. Calls `probe.progressed()` and checks `probe.isCancelled` at every page and annotation.
    static func scan(_ url: URL, pages: Int, limits: LibraryLimits, probe: BlockingProbe) -> PDFActiveContent
    var issues: [PreflightIssue]
}
```

`scan`: open `CGPDFDocument(url)`. If nil or not unlocked (try `unlockWithPassword("")` first), return `isComplete = false`. For pages `1...min(pages, numberOfPages)`: look at the page's `/AA` keys `O` and `C`, then every dictionary in `/Annots`.

| What | Counts as |
|---|---|
| Annotation `/Subtype` `Screen`, `Movie`, `Sound`, `RichMedia`, `3D` | media |
| Action `/S` `Movie`, `Sound`, `Rendition`, `RichMediaExecute` | media |
| Action `Launch` or `GoToR` whose file has a media extension | media |
| Action `URI` with a media extension, cut at the first `#` or `?`, and no scheme (a single letter is a drive, not a scheme), or `file:`, or `run:` | media |
| Action `JavaScript`; `Launch` of anything else | scripts |
| Everything else: web links (also to `.mp4`), `GoTo`, `GoToR` to a PDF, `FileAttachment`, form fields without such actions | nothing |

- Actions looked at: an annotation's `/A`, and under `/AA` the keys `E X D U PO PC PV PI` (not `K F V C`, which only format form fields). Follow `/Next` (dictionary or array).
- File of an action: `/F` as a string, or a dictionary's `/UF` then `/F`; for `Launch` also `/Win/F`; for `URI` `/URI`, whose scheme is read from its first 64 bytes: any other than `file` or `run` is left alone, whatever its length. Only for `/URI` is the text cut at `#` or `?` (both are legal in a file name in `/F`). Extension after the last `.`, lower case, in: `mp4 m4v mov avi mpg mpeg 3gp 3g2 wmv wma asf webm mkv flv swf ogg ogv mp3 m4a aac wav aif aiff`.
- Not looked at, on purpose: catalogue `/OpenAction`, `/Names/JavaScript`, `/Names/EmbeddedFiles`. They name no page, are common in harmless files, and the player runs none of them.
- No recursion over file content other than the counted `/Next` walk (write it as a loop with a small queue). No `!`.

### Bounds

| Bound | Value | Where |
|---|---|---|
| Pages | `limits.slides` (2,000), passed in as `pages` | existing |
| Annotations, whole document, counting repeats | 100,000 (about 0.1 s) | `LibraryLimits.pdfAnnotations` |
| Time of the scan | 10 s, checked at every page, annotation and action (so it also covers huge dictionaries) | `LibraryLimits.pdfScanSeconds` |
| Actions per annotation or page, `/AA` and `/Next` together | 16; this stops cycles | constant in the scanner |
| Target string | a file name, or a local address, is read only if `CGPDFStringGetLength <= 4096`, so a shared huge string is never copied | constant |

Reaching the annotation or time limit: stop, `isComplete = false`, keep what was found. Reaching the action or string bound skips what is beyond it and also gives `isComplete = false`.

### Wiring (`AssetWriter.deck`)

For `.pdf` only, after `pages` is known and **before** the drawing loop (so a deck that runs out of its 600 s still gets the warning):

```swift
let active = try await offMain { [limits] probe in PDFActiveContent.scan(content, pages: pages, limits: limits, probe: probe) }
    ?? PDFActiveContent(isComplete: false)
```

Append `active.issues` to `issues`; add `&& active.isComplete` to `outcome`'s `isComplete`. A stalled scan does not set `stopped` and gives no `check.timeout`: the pages are still drawn. A locked file never gets here (`preload` returns first). Images and video are untouched. `progress` is not changed.

## Contracts: new catalogue rows

Rows go into the `extension PageCheck` with the other `pdf.*` rows.

| Id | Severity | Text (slide numbers appended) | Detected by |
|---|---|---|---|
| `pdf.media` | amber | Video, sound or other media on these pages will not play. Show it as a separate item. | `active.media`, as `slides` |
| `pdf.scripts` | note | Buttons or animations that need a script or another program will not work. | `active.scripts`, as `slides` |
| `pdf.partly-checked` | amber | This PDF is too complex to be checked fully for video and sound. Test it before the show. | `!active.isComplete`; `slides` empty |

In `M7-library/spec.md`: add the rows, the two limits, and remove "video or scripts inside a PDF" from "Not detected"; put there instead "a PDF's document-level scripts; video that an exporter turned into a still picture".

## Edge cases and failure modes

| Case | Behaviour |
|---|---|
| Plain web link, internal link, text comment, form without scripts, attachment | No issue |
| Same page with several media annotations | Page listed once |
| `Screen` annotation with a `Rendition` action | `media` once |
| Page with media and a script | In both lists |
| Hidden or `NoView` annotation | Reported (flags ignored; a needless amber is cheaper than a miss) |
| Owner-password PDF | Scanned as any other |
| Damaged cross-reference table | CoreGraphics rebuilds it; if it cannot open a file PDFKit drew, `pdf.partly-checked` |
| Over 2,000 pages | First 2,000 scanned (the deck is already `assets.missing`) |
| Thousands or millions of annotations; shared arrays | Stops at 100,000; `pdf.partly-checked` |
| `/Next` cycle | Stops at 16 |
| One object that takes CoreGraphics forever to parse | `offMain` gives up after 20 s without progress; counted as abandoned work (C15) |
| Cancel | Scan returns at the next annotation; `offMain` throws |
| Page unreadable | Its annotations are still looked at if the dictionary is there |
| Entry imported before this change | Not rescanned until `recheck`; no record format change |

## Risks

1. **Real exporters may write something else** (above all LaTeX). A miss is silent. Needs sample decks.
2. CoreGraphics parses a hostile file a second time: a crash inside it takes the app down. PDFKit already parses the same file, and the two-attempt rule prevents a crash loop.
3. False alarms: `3D` and hidden media annotations are reported; templates with an unused media annotation would show amber. Expected to be rare (not verified).

## Unit of work

**U1, PDF media detection.** One unit, one pull request. sonnet/medium. No dependency. Review on Opus, since it parses untrusted input.
- Owns: `lib` `PDFActiveContent.swift` (new), `AssetWriter.swift`, `PageCheck.swift` (rows), `LibraryLimits.swift` (two limits; also correct the out-of-date "in one run" comment, per M7 "Not fixed"), `PDFActiveContentTests.swift` (new), `AssetWriterTests.swift` (end-to-end tests; `rawPDF` gets `catalog: String = ""`), and the lines of `work-tracker/M7-library/spec.md` named above.
- Acceptance (headless): `swift build` with no new warnings and `swift test` pass in `Packages/PresenterLibrary`; a PDF with a `Screen` annotation on page 2 imports as amber with "(slide 2)"; a PDF with links only stays green.

## Test plan

Fixtures are generated: `Bench.rawPDF` (object numbers of extra objects start at pages + 3) and, for the plain link, `CGContext.setURL(_:for:)` in `Bench.pdf`. `scan` is tested directly through `runBlocking`.

- Parameterised: each media subtype and each media action gives `media == [2]` on a two-page file.
- `Launch` of `.MP4` (string and file specification), relative `URI` to `.mov`, `file:` URI: media. `Launch` of `.app`, `JavaScript` on a link, on page `/AA/O`, under `/AA/PO` and second in `/Next`: scripts.
- Nothing reported: `https://x/clip.mp4`, CoreGraphics link, `GoToR` to `.pdf`, `Text`, `FileAttachment`, widget with only `/AA/F`, catalogue `/OpenAction`, `/Names` JavaScript and embedded files.
- Hostile: `/Next` to itself and `/Next` array holding its parent terminate; dangling, `null`, non-dictionary entries and `/Annots` that is not an array; a 5,000-byte target; lowered `pdfAnnotations` with one shared array, and `pdfScanSeconds = 0`, both give `isComplete` false.
- Wrong cross-reference table and owner password: still found. Owner password: fixture through `PDFDocument.write(to:withOptions:)`.
- Through `AssetWriter`: issue ids, severity, slides, badge; `isComplete` false with `pdf.partly-checked`; safe copy still written.

## Questions for the owner (work continues with the default)

1. Scripts and program launches: note, amber or nothing? **Default: note** (shown in the list, badge unchanged). Choose amber if speakers bring `animate` animations, which would sit still on stage.
2. Report file attachments? **Default: no.** They are not something shown on stage.
3. Report web links to video (YouTube, `https://…mp4`)? **Default: no.** Links are common, and the PDF player follows none of them.
4. Can you get one real PDF with video from a speaker or a LaTeX user? **Default: ship without**, and check the first real one against this spec.

## Not verified

Real Beamer (`\movie`, `media9`, `movie15`, `animate`), Acrobat, Keynote and PowerPoint exports; object streams; CoreGraphics on a cyclic page tree; debug-build timings; whether PDFKit draws a poster for media annotations.

Added after review (2026-12-22, reviewer's measurement, not re-run): one doubly compressed object in a 2.3 MB PDF held a scan thread for 320 s inside one CoreGraphics call; the check took 42.7 s with the scan against 21.4 s without, and the held thread counts towards the limit of three in M7 entry C15. No check inside the scan can stop a single CoreGraphics call. Accepted.
