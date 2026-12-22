# U1 report: video, sound and scripts inside PDF files (issue 62)

## Read this first: the work is already on `main`, unreviewed, under another title

Seen while finishing (git log, reflog, `gh pr list`; nothing was changed by this coder):

- While U1 was in progress, another session switched this worktree to `fix/library-lock` and committed there.
  Commit `d119f56` "fix(library): release the lock before the change streams end, and unlock explicitly" holds
  **only the six U1 code and test files**, no lock fix. Its content of `PDFActiveContent.swift` and
  `PDFActiveContentTests.swift` equals the final files.
- PR #68 ("library lock released too late") merged it into `main` at 19:47:34. So `main` has the PDF scan without
  the Opus review, and does **not** have the lock fix.
- `fix/library-lock-release` (worktree `m4-video`) holds the real lock fix on top of that `main`.
- Still uncommitted here: `work-tracker/M7-library/spec.md` and this report.

To do (orchestrator / owner): run the U1 security review on what is on `main`, tell the owner what #68 really holds,
and get the M7 lines and this report into a PR.

## What changed (`Packages/PresenterLibrary`)

- `Sources/PresenterLibrary/PDFActiveContent.swift` (new): the scan and its issues.
- `AssetWriter.swift`: scan for `.pdf` before the drawing loop, issues appended, `isComplete` includes it.
- `PageCheck.swift`: rows `pdf.media`, `pdf.scripts`, `pdf.partly-checked`, texts as in the spec.
- `LibraryLimits.swift`: `pdfAnnotations = 100_000`, `pdfScanSeconds = 10`.
- `Tests/.../PDFActiveContentTests.swift` (new, 17 test functions); `AssetWriterTests.swift`: `rawPDF` takes `catalog:`.
- `work-tracker/M7-library/spec.md`: three rows, one limits line, "Not detected" reworded.

Confinement: the CoreGraphics references are locals and parameters of synchronous calls inside `scan`, on the
`runBlocking` queue, within `withExtendedLifetime(document)`. The scan state is a local struct. Only `[Int]` and
`Bool` leave. Nothing is opened, run, fetched or logged; no string of the file reaches an issue. Nothing is on the
main actor. CoreGraphics itself may print "CoreGraphics PDF has logged an error" for a bad file.

## Detection rows and their tests

`eachThingIsFoundOnItsPageOrLeftAlone` (39 cases, two pages, expected page 2):

| Spec row | Cases |
|---|---|
| Subtype Screen, Movie, Sound, RichMedia, 3D | one each, plus hidden and `#xx`-escaped |
| Action Movie, Sound, Rendition, RichMediaExecute | one each, plus one under `/AA/U` |
| Launch / GoToR with a media file | name in upper case, file specification, `/UF`, `/Win/F`, GoToR |
| URI, relative or `file:` | relative `.mov`, `FILE:` `.wav` |
| JavaScript, other Launch | link, second in `/Next`, `/Next` array, `/AA/PO`, page `/AA/O` and `/C`, `.app`, no file |
| Nothing | web links, mailto, relative `.pdf`, GoTo, GoToR `.pdf`, Text, attachment, `/AA/F`, broken `/Annots` |

Other tests: page lists and fewer CG pages; CoreGraphics web link; `/OpenAction` and `/Names`; `/Next` cycles (3
forms); 16 against 17 actions; target of 4,096 / 4,097 / 5,000 bytes; annotation limit with a shared array; time
limit 0; cancel; wrong xref; owner password; user password, cut file, missing file; catalogue texts; through
`AssetWriter`: amber with "(slide 2)", links and scripts green, limit gives incomplete with the safe copy written.

## Checks

- `swift build --build-tests`: `Build complete!`, no warning lines.
- `swift test --package-path Packages/PresenterLibrary`, three runs, each exit 0:
  `Test run with 331 tests in 7 suites passed` (44.1 s, 42.7 s, 44.8 s). 314 without the 17 new ones; the brief's
  297 is older than this tree. These runs were on the tree with `main` as checked out at that time.
- Mutations, each failed tests, each restored byte-identical (`cmp`):
  - (i) step guard removed: `aChainThatLeadsBackEnds` "/Next 4 0 R" fails with `Caught error: .stalled` after 10.7 s.
    The test runs the scan under `runBlocking(stall: 10)`; an endless walk reports no progress. The spinning thread
    dies with the test process. The two array forms still end without the guard (the array is bounded on its own).
  - (ii) Screen not reported: 7 test functions' expectations fail.
  - (iii) web link reported: web, mail and CoreGraphics link tests and the green-entry test fail.
  - (iv) limit reported as clean: annotation, time, cancel and `AssetWriter` limit tests fail.
- Forbidden patterns (`try!`, `as!`, `fatalError`, `preconditionFailure`, force unwrap) over `Sources`: empty.
- Release measurement (`swiftc -O` of the real `PDFActiveContent.swift` with stubs for limits, probe and issue types;
  throwaway, removed): 2,000 pages, 40,000 links (6.4 MB file), 3 runs: 0.35, 0.35, 0.40 s; peak footprint 83 MB,
  max RSS 95 MB; 2,000 script pages, no media, complete.
- `git status --short` after this report: ` M work-tracker/M7-library/spec.md` and the new report file.

## Differences from the spec

1. The action bound (16) and the string bound (4,096) also give `pdf.partly-checked`. The spec says they skip the
   rest silently; the brief says to report every limit. Effect: a link with an address over 4,096 bytes turns amber.
2. `pdf.partly-checked` also when CoreGraphics has fewer pages than asked or a page has no dictionary.
3. A `Launch` whose target is too long is listed under scripts as well (nothing shows it is media).
4. End-to-end tests are in `PDFActiveContentTests.swift`, not `AssetWriterTests.swift`.
5. The "in one run" comment in `LibraryLimits.swift` is not corrected: the brief allowed only the new constants.

## Not verified

Real exporters' PDFs (Beamer `\movie`, `media9`, `movie15`, `animate`, Acrobat, Keynote, PowerPoint); object streams;
a cyclic page tree; debug-build timing; macOS 14 and 15.

## Review fixes (S1, M1, M2)

The "Read this first" section above is history: `main` with the lock fix has since been merged into this branch.

- **S1.** `/URI`: the scheme is read from the first 64 bytes (`CGPDFStringGetBytePtr`) before the length check. Any
  scheme but `file` and `run` is left alone, whatever the length. `file:`, `run:`, drive and relative addresses keep
  the 4,096 limit. Same path for `/Next` chains (tested as dictionary and array).
- **M1.** `/URI` only: cut at the first `#` or `?`; a one-letter scheme is a drive. `/F` targets are not cut
  (`clip#1.mp4` tested for Launch and GoToR).
- **`run:` is reported as media.** It has no meaning on the web, so with a media extension it names a local file and
  a false warning is very unlikely. The review names it among the silent misses; whether an exporter writes it into
  `/URI` is not verified.
- **M2.** `guard goesOn() else { return }` is the first line of the action loop. `goesOn()` also calls `progressed()`,
  and it has to: `runBlocking`'s watch throws `.stalled` when the last `progressed()` is older than `stall` (20 s
  here), and `offMain` then returns nil, so `AssetWriter` keeps only "partly checked" and the pages found are lost.
  Tested: 18 calls for one page, one annotation, 16 actions. That `runBlocking` stays alive on progress is the
  existing `BlockingTests`. Not covered: between two calls, gathering `/AA` (up to 9 lookups) and appending a `/Next`
  array (up to 16) resolve objects, and one CoreGraphics call over 20 s still loses the result (M3, unchanged).
- M3 and M4: unchanged, as told.
- **Changed outside the scanner:** `Blocking.swift`, the two closures of `BlockingProbe` are no longer `fileprivate`, so
  a test can count the calls and cancel between two actions.
- Spec: detection table row for `URI`, the target and bounds lines updated; the sentence on the action and string
  bounds now says they give `isComplete = false`, as built.
- Left: a long web link written as UTF-16 (not valid for `/URI`) still has no readable scheme and turns amber.

Checks: `swift build --build-tests` `Build complete!`, no warning lines. `swift test --package-path
Packages/PresenterLibrary` three times, exit 0, `Test run with 338 tests in 7 suites passed` (45.2 s, 42.7 s,
41.8 s). The brief says 387; I count 338 on this tree (`bc65d90` plus these changes; `origin/main` has since moved by
#71 to #73, not merged here). Mutations, each failed and restored byte-identical (`cmp`): (i) pre-read removed: long
and short web link tests; (ii) no cut: the time and query rows; (iii) cut on `/F` too: the three `#` name rows;
(iv) loop guard removed: the progress, cancel and time tests. Forbidden-pattern grep: empty.
