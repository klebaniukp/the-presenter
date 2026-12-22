# M7 security review: `PresenterLibrary`

Reviewer: Opus, fresh context, 2026-12-22. Read at `main`, commit f2330c4. Question: can a hostile or broken file or folder, or a tampered library, crash or hang the app, use up memory or disk, reach outside the library root, or mislead the operator?

**Verdict: Ready after fixes.** No way was found to read, write or delete outside the library, and the ZIP and XML readers held against every probe. What is left is memory and time: tiny files can make a check take gigabytes, or hold the check queue for hours.

`verified` = I ran a probe or read the deciding lines; the finding says which. Probes ran in a private copy of `Packages/`, release build, on a Mac with 38.6 GB of memory (macOS 26, Darwin 25.6). "Peak" is the physical footprint of the test process, sampled every 20 ms.

| # | Severity | Finding |
|---|---|---|
| 1 | Should fix | A 5 MB PDF makes the library hold gigabytes of speaker notes, and gets a green badge |
| 2 | Should fix | A 180 KB PowerPoint deck makes the video check take 3.5 GB; a movie that packs to 700 KB takes 13.8 GB |
| 3 | Should fix | A PDF or image deck has no time limit as a whole, so one file can hold up all other checks for hours |
| 4 | Should fix | Stalls that have ended still count as held threads: after three, no file is checked until restart |
| 5 | Minor | One PowerPoint deck can pass the limit of three abandoned threads by itself |
| 6 | Minor | A 3 KB PDF leaves a thread at full load until the app quits, above the priority the spec assumes |

## Should fix

### 1. A small PDF makes the library hold gigabytes of speaker notes

**Where:** `PresenterLibrary/AssetWriter.swift:127-143`

```swift
guard let text = try await within(limits.pageSeconds, { await player.notes(for: slide) }) else {
...
notes = text
...
if writesSafe { manifest.append(SafeModeManifest.Slide(image: name, notes: notes)) }
```

The text comes from `PresenterPlayers/PDFPageSource.swift:74-75`, which joins the contents of the page's text comments without a limit. `LibraryLimits` has none for notes either.

**Input:** a PDF whose pages all point to one shared comment object with 5 MB of text. The text is in the file once. The library gets a copy per page and keeps every copy until the last page, then encodes them all into one `manifest.json`.

**Proof (verified, real `EntryProcessor`):**

| Pages | File | Peak memory | `manifest.json` | Badge |
|---|---|---|---|---|
| 50 | 5.0 MB | 1.1 GB | 250 MB | green |
| 300 | 5.0 MB | 5.8 GB | 1.5 GB | green |

- The page limit is 2,000. At the same rate that is near 38 GB (reasoned, not run).
- The operator sees only the note "Comments in the PDF are shown only as speaker notes", which does not change the colour.
- Safe mode reads the whole manifest when it takes over from a failed deck. Reading back a 250 MB one took 0.27 s with a peak of 1.1 GB (verified).

**Against the accepted limits:** Risk 1 accepts memory used *inside* Apple's frameworks. This memory is held by our own array and encoder.

**Smallest fix:** a limit in `LibraryLimits` for the notes of one slide (for example 20,000 characters), applied before `manifest.append`. 2,000 slides then hold about 40 MB.

### 2. A tiny movie makes the video check take many gigabytes

**Where:** `PresenterLibrary/VideoCheck.swift:66-75`

```swift
let (tracks, isPlayable, duration, isProtected) =
    try await asset.load(.tracks, .isPlayable, .duration, .hasProtectedContent)
...
let (isEnabled, segments) = try await track.load(.isEnabled, .segments)
```

**Input:** a valid short clip whose edit list (`moov/trak/edts/elst`) has millions of equal 12-byte entries. It packs about 700 to 1, and it is an ordinary, intact box, so `boxStructure` calls the file whole.

**Proof (verified):**

| Entries | Movie | Packed | Peak memory | Result of `checkVideo` |
|---|---|---|---|---|
| 1 million | 12 MB | 18 KB | 0.3 GB | no issue |
| 10 million | 120 MB | 175 KB | 3.5 GB | no issue |
| 40 million | 480 MB | 700 KB | 13.8 GB, 6.3 GB still held 5 s later | no issue |

- **Through the public path:** a **180 KB** `.pptx` with the 10-million movie, given to `Library.importFile`, reached a peak of 3.5 GB. The video gave no issue; the badge was amber only for the test deck's two made-up fonts.
- The ZIP rules allow 1 GB unpacked whatever the ratio, so a movie twice the largest one tested still passes them. That this ends the app on a Mac with 8 or 16 GB is reasoned, not run.

**Against the accepted limits:** Risk 1 and issue 61 (helper process) accept memory inside AVFoundation, and most of this is there. In a separate run with 10 million entries, the first `load` alone rose by 1.9 GB and asking for `.segments` by another 1.2 GB. I report it because it is worse than the text suggests (180 KB is enough, and nothing is said to the operator) and because a cheap check stops it before the helper process exists.

**Smallest fix:** `boxStructure` already reads the length of every top-level box. Give `moov` a size limit, and above it return a red issue **without** opening the file in AVFoundation, neither in `checkVideo` nor in the `AssetWriter` player that follows. Memory was about 29 bytes per byte of edit list, so 16 MB would mean about 0.5 GB. The index of a two-hour video at 60 frames a second should be around 8 MB (reasoned; check it with real files before choosing the number).

**Not probed:** the same trick through the tables of a fragmented movie (`moof`), which a limit on `moov` would not cover.

### 3. A PDF or image deck has no time limit as a whole

**Where:** `PresenterLibrary/AssetWriter.swift:107` and `119`

```swift
for slide in 1...max(1, pages) {
...
    guard let drawn = try await within(limits.pageSeconds, { await player.image(for: slide, maxPixelSize: side) })
```

Only single steps are limited: 20 s for one page, up to 2,000 pages. Checks run one at a time (`Library.swift`, `startNextJob`: `while job == nil`), and nothing there limits a check either.

**Input:** a PDF whose pages all use one drawing that repeats itself through nested forms. Each page stays below 20 s.

**Proof (verified):** files of 1.7 to 2.6 KB with 2, 4 and 8 such pages took 2.0, 2.5 and 4.3 s and came back **green**. The time grows by about 0.4 s per page and nothing stops it.

**What happens (reasoned from the lines above):** at 0.4 s a page, 2,000 pages take about 15 minutes with a green badge. At 19 s a page they take over 10 hours. Until then every deck imported later stays `waiting`, unchecked and without a safe-mode copy, unless the operator finds and cancels the one that holds the queue. An honest, very heavy PDF does the same on a smaller scale.

**Against the accepted limits:** the spec gives PowerPoint decks 60 s plus 300 s for videos, because "one deck must not hold up the queue". It says nothing about PDF and images.

**Smallest fix:** a limit in `LibraryLimits` for the whole deck, checked at the top of the loop. When it is reached, set `isTimedOut` and leave the loop, as a hung page does already; thumbnails made so far are kept.

### 4. Stalls that have ended still count as held threads

**Where:** `PresenterLibrary/Library.swift:422` (`startNextJob`) and `Blocking.swift:20-21`

```swift
guard abandoned.count < limits.abandonedThreads else {
    // Each of them still holds a thread, and may hold much memory.
    record.report = PreflightReport(issues: [.checkTimeout], isComplete: false)
```
```swift
/// Stalls and missed deadlines so far. It never goes down.
var count: Int { counts.withLock { $0.abandoned } }
```

The comment in `startNextJob` is wrong: work that has returned holds no thread and is still counted. Copying from a stick uses the same counter as the checks.

**Input:** a failing stick or slow disk on which three imports stall for 30 s each and then come back. Three slow pages in three PDFs do the same.

**Proof (verified, stall time lowered to 0.3 s):** three imports ended with `sourceStalled`. All three reads then returned (`abandoned 3 of which returned 3`). The next import, a good one-page PDF read without delay, got red "Checking this file took too long. Test it before the show." and no safe-mode copy. It was never opened for a check.

**What happens:** for the rest of the run every new file is red, with a text that is not true, and has no safe-mode copy. Only a restart of the app helps, which is not possible during a show.

**Against the accepted limits:** the rule is recorded as being about abandoned *threads*. The code counts events.

**Smallest fix:** let the number that `startNextJob` reads go down when work abandoned by a stall or deadline returns. `droppedCount` cannot simply be subtracted, because it also counts late answers of cancelled work, which were never in `count`.

## Minor

### 5. One PowerPoint deck can pass the limit of three abandoned threads

**Where:** `PresenterLibrary/PPTXCheck.swift:238-247`

```swift
let results = await videoCheck(file, videoLimits, abandoned)
...
if results.contains(.checkTimeout) {
    if videoLimits.openSeconds < limits.openSeconds {
        add(Self.partlyChecked)
        break
    }
    isTimedOut = true
}
```

After a video that hangs, the loop goes on to the next one. The limit of three is read only before a check starts.

**Input:** a deck with ten embedded videos, each of which hangs AVFoundation.

**Proof (verified with a video check that never answers, times lowered 1:100):** `abandoned 10 of limit 3` from one deck. I have no real movie that hangs AVFoundation, so the input itself is not proven. `AssetWriter` stops at its first timeout.

**Smallest fix:** leave the loop at the first `checkTimeout`, with `pptx.partly-checked` for the videos not looked at.

### 6. A 3 KB PDF leaves a thread at full load until the app quits

**Where:** `PresenterPlayers/PDFPageSource.swift:17`, used by the library through `AssetWriter.player`

```swift
private let queue = DispatchSerialQueue(label: "app.presenter.players.pdf", qos: .userInitiated,
```

**Input:** one page whose nested forms each draw the next one ten times, 12 levels deep: about 10^12 drawings.

**Proof (verified, opening limit lowered to 5 s):** a file of 3,019 bytes gave red `check.timeout`, as intended. In the 10 s **after** the check had ended, the process used 10.0 s of processor time, so one core stays busy. Three such files keep three cores busy.

**Against the accepted limits:** that the thread is given up is recorded. Risk 5 adds "Utility priority should be enough", but this thread runs in the queue of the show's own PDF player, at `.userInitiated`. What it does to a running show was not measured.

**Smallest fix:** make the player that the library uses for checks run at `.utility`. Ending the thread needs the helper process (issue 61); add this case there.

## Claim in C9: overlapping entries are covered by the declared total

**It holds for our reader (verified).** I built an archive of 300 stored entries, each of which holds all the following ones whole: 1.0 MB on disk, 301 MB declared. The reader counted all 301 MB. With the free allowance lowered from 1 GB to 100 MB it refused the file as `unpacksTooLarge`, by the 200-times rule. Reading one entry gives exactly its declared bytes. Archives that lie about their sizes remain for PowerPoint, as recorded (issue 63).

## Files without a finding of their own

| File | What was checked |
|---|---|
| `ZipReader.swift` | Offsets, ZIP64 fields, end-record search, names, link and encryption flags: read. Overlap: probed. Its tests already cover false fields, cuts, bombs and 2,000 mutations |
| `XMLScan.swift` | 15 shapes at 19 to 31 MB: one long text, comment, CDATA, instruction or name, 6 million character references, 999 attributes a tag, 990 namespaces, 4.9 million elements, depth 250. Slowest 4.7 s; longest time without a `tick` 0.44 s, against a stall limit of 30 s |
| `PPTXInspector.swift` | Cycles, target resolution, EMU range, group arithmetic, loops over slides and relationships: read, all bounded by the limits |
| `FontCatalogue.swift` | Reads only system and PowerPoint folders. A font from a deck is never loaded; names are cleaned and cut before they are shown |
| `BoxWalker.swift`, `ImageCheck.swift` | Offsets read. JPEG scan of 200 MB of `FF 00`: 1.0 s; of `FF FF`: 0.3 s. At the 1 GB limit that is about 5 s of the 20 s allowed |
| `SourceInspector.swift`, `FileCopier.swift` | Links, aliases, special files, change between look and open (`O_NOFOLLOW_ANY`, then `fstat` against the first look), modes, clean-up after a late thread: read |
| `LibraryStore.swift`, `LibraryPaths.swift` | Every move and deletion uses a name made from an id or a number and counts from an open folder that is no link: read |
| `LibraryRecord.swift` | Probed: seven paths that leave the folder or are malformed are refused; 15 MB of nested brackets give `damaged` in 2 ms; largest allowed counts decode without a trap |
| `PageCheck.swift`, notes half | The drawing is cut to the slide half before the picture exists. `setPDFNotes` gives up the old copy in the same write, and a check for the old setting is never published: read |
| `EntryProcessor.swift` | Every call has a deadline or watchdog; see 3 for the sum of them |
| `SafeModeManifest.swift` | Eight names meant to leave the folder, with `..`, a combining mark after `/`, and percent escapes: all refused (probed) |
| `PagedPlayer.imageFiles(in:)` | Regular files only, so a planted link is skipped: read |

Also probed: PDFs with a false page count (up to 2,147,483,647), a page tree that contains itself, and an absurd page size are `file.damaged` at once. A playlist renamed to `.mp4` or `.mov` does not open in AVFoundation, and `.m3u8` is not accepted as a video.

## Not checked

- **Deletion with hostile content, by running it.** A probe with a very deep folder and a link to `/` in `staging` was blocked by the permission system before it ran, and I did not replace it. The confinement of deletions is therefore read, not run by me; `plantedLinksAreNeverFollowed` in the existing tests covers planted links.
- **Quarantine mark (Risk 3).** Whether PowerPoint or Keynote on macOS treat a file differently without it. That needs the apps; it stays open for S3. Macros and links are reported amber either way.
- Memory of ImageIO with hostile TIFF, GIF, PSD or camera files, and of PDFKit with hostile pictures or fonts (Risk 1).
- A movie that really hangs AVFoundation, and whether any probe file stops playback in a running show.
- The package's own test suite was not run; only my probes were.
- macOS 14 and 15.
