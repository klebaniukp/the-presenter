# Fix round: S1, S3, S6, K8 (asset writer)

Branch `fix/m7-review-assets`, from `main` at 20e689d. Nothing committed.

## What changed

| File | Change |
|---|---|
| `PresenterLibrary/.../LibraryLimits.swift` | `slideNoteBytes`, `deckNoteBytes`, `deckSeconds` |
| `PresenterLibrary/.../AssetWriter.swift` | Cuts notes (per slide and per deck); deadline for the whole deck; `drawingQoS = .utility` for PDF pages |
| `PresenterLibrary/.../PageCheck.swift` | `shortened(_:to:)`, `hasCutNotes`, two new issue rows |
| `PresenterPlayers/.../PDFPageSource.swift` | `qos` parameter (default `.userInitiated`, unchanged); document reopened when loaded pages hold over 10,000,000 units of comment text; one page's joined comments capped at 1,000,000 scalars |
| Tests | `AssetWriterTests`, `PageCheckTests`, `PDFPageSourceTests`; `ImageCheckTests.onlyTheFirstOfSeveralPicturesIsShown` (that one test only, the file is not in my list) |

## New catalogue rows (proposed; the spec is not edited)

| id | severity | text |
|---|---|---|
| `pdf.notes-shortened` | amber | Some speaker notes are too long and are cut short in the safe-mode copy. |
| `deck.partly-checked` | amber | Preparing the deck took too long, so it was only partly prepared. Test it before the show. |

`pptx.partly-checked` is not reused: its text is about PowerPoint and file size.

## Limits and reasons

- `slideNoteBytes` 20,000 (UTF-8): long real notes are a few thousand characters.
- `deckNoteBytes` 4,000,000: 2,000 bytes on each of 2,000 slides. Once used up, later slides have no notes and are flagged.
  `manifest.json` then stays near 25 MB at worst, if every byte escaped to six (reasoned, not tested).
- `deckSeconds` 600: a page takes 26 to 77 ms at show priority; the slowest run I saw at library priority was 114 ms a page.
  At 115 ms: 500 pages = 58 s (10x margin), 2,000 pages = 230 s (2.6x).
- Manifest reader: `SafeModeManifest.read` has **no size limit** (whole file read, then decoded). What is written is always
  readable. The reader still accepts any size; bounding it is not part of this round.

## Behaviour on the deadline

Checked before each slide. No safe copy is published, the thumbnails written so far are kept, `isComplete` is false, the
report has `deck.partly-checked` (and `assets.missing` for a PDF). An image deck keeps `safe = .content`, as with
`check.timeout`. The deadline can be passed by the one slide in progress. Opening the file has its own `openSeconds` and
is not counted.

## Memory (footprint growth, in a child process)

| Input | With the fix | Without |
|---|---|---|
| 100 pages sharing a 4 MB comment (the test, bound 250 MB) | 29 to 31 MB | 424 MB without reopening; 515 MB with neither fix |
| 300 pages sharing a 5 MB comment (one-off) | 330 MB | reviewer: 5.8 GB (not rerun by me) |
| 900 pages sharing a 5 MB comment (one-off) | 331 MB, level from about page 100 | not run |

The notes limit alone is not enough: PDFKit keeps every loaded page's annotations while the document is open.

## Checks

- Clean `swift build --build-tests` of both packages: no warnings. A comment in `LibraryLimits` changed afterwards.
- Players: three runs, `Test run with 119 tests in 8 suites passed` (115 before).
- Library, 275 tests (269 before): see "Library runs" below.
- Mutations, each failing and restored byte-identical: notes limit removed (2 tests fail); deck deadline removed; library
  at show priority; thumbnails dropped when the copy fails (2 tests); player shows the last picture.
- Grep for `try!`, `fatalError`, `as!` over both `Sources` trees: empty. No force unwrap in the added lines.

## Library runs

- First set of five: 4 passed, 1 failed (run 2: the lock test below, not mine).
- Second set of five, on the final sources: all passed, `Test run with 275 tests in 6 suites passed` each time; no warnings.

## Found, not fixed (not my files)

`aLibraryNobodyHoldsLetsGoOfTheLock` is flaky. It failed once with `.inUse` (second of the first five runs). A temporary
probe (removed) reproduced it with nothing spawning: 1 refusal in 4,500 tries under CPU load, 0 in 3,000 without load.
Likely cause, read in the code and not proven: `Library.deinit` ends the change streams before the stored `store`, which
holds the lock, is released. Possible fix: `store.release()` first in that `deinit`.

A second way to the same error: a `posix_spawn` in the test process can hold a closed `flock` for a moment (a C probe:
839 refusals in 160,000 tries under constant spawning, 0 without). The suite spawned once before (`/usr/bin/zip`); my
memory test adds a second spawn. Neither overlapped the failure above.

## Not verified and risks

- Lower priority can make a check slower: 100 pages alone took 3.2 to 3.4 s at show priority, 3.4 to 11.4 s at `.utility`.
- A higher-priority task awaiting the source can raise the thread's priority. Ending a timed-out thread is issue 61.
- One page listing the same large comment many times: PDFKit itself took about 500 MB for 100 references to 5 MB when
  the annotations were read. Our join is capped; PDFKit's load is not ours to bound.
- The reopening and the join cap also act in the show's player, only for files over those limits.
- CPU use of the reviewer's 3 KB PDF after its timeout was not measured again.
- macOS 14 and 15 not tested.
